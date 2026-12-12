// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
import SQLite3

/// One complete JSON Lines document per imported snapshot. The path and SQLite
/// cache are deliberately independent of any reaction store.
public struct VisitArchive: Sendable {
    public let directory: URL
    public let indexFile: URL

    public init(directory: URL) throws {
        let caches = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        self.init(directory: directory, cache: caches.appending(path: "UniversalLikeButton/BrowserHistory"))
    }

    init(directory: URL, cache: URL) {
        self.directory = directory.standardizedFileURL
        let key = ContentDigest(of: Data(physicalPath(self.directory.path).utf8))
        indexFile = cache.appending(path: "v1-\(key).sqlite")
    }

    public func importSnapshot(from file: URL, profileLabel: String) throws -> ImportReport {
        let source = try BrowserSnapshot(file: file)
        let profile = try BrowserProfile(family: source.family, label: profileLabel)
        let header = Header(version: 1, profile: profile, fingerprint: source.fingerprint)
        return try withIndex { database, _ in
            let prior = try database.prepare("SELECT profile, observations FROM imports WHERE fingerprint=?")
            try prior.bind([.text(header.fingerprint)])
            if try prior.next() {
                guard try prior.text(0) == profile.key else { throw HistoryError.duplicateProfile }
                return ImportReport(profile: profile, fingerprint: header.fingerprint, inserted: 0,
                                    reused: Int(try prior.integer(1)), duplicate: true)
            }
            let last = try database.prepare("SELECT coalesce(max(sequence),0) FROM imports")
            guard try last.next() else { throw HistoryError.invalidArchive }
            let sequence = try last.integer(0) + 1
            guard sequence < 10_000_000_000_000_000 else { throw HistoryError.invalidArchive }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
            var document = try encoder.encode(header)
            document.append(10)
            let writer = try VisitWriter(database: database, profile: profile, sequence: sequence)
            var published = false
            do {
                try database.transaction {
                    try source.read { record in
                        try writer.append(record)
                        document.append(try encoder.encode(record))
                        document.append(10)
                    }
                    let name = String(format: "%016lld", sequence) + "-\(ContentDigest(of: document)).jsonl"
                    let destination = directory.appending(path: name)
                    guard !FileManager.default.fileExists(atPath: destination.nativePath) else { throw HistoryError.invalidArchive }
                    try VerifiedPath.write(document, to: destination)
                    published = true
                    try writer.finish(header, file: destination)
                }
            } catch where published {
                throw HistoryError.indexPending
            }
            return ImportReport(profile: profile, fingerprint: header.fingerprint, inserted: writer.inserted,
                                reused: writer.count - writer.inserted, duplicate: false)
        }
    }

    /// All readers and writers reconcile the committed files before using the index.
    /// If a process died after publishing a file, the next reader replays it.
    func withIndex<T>(_ body: (Database, [String]) throws -> T) throws -> T {
        // A nested archive could expose private visits as ordinary saved items.
        var ancestor = directory
        while ancestor.pathComponents.count > 1 {
            for marker in [".reaction.json", ".store.lock", ".reaction-order"] {
                if FileManager.default.fileExists(atPath: ancestor.appending(path: marker).nativePath) {
                    throw HistoryError.reactionFolder
                }
            }
            ancestor.deleteLastPathComponent()
        }
        return try FileLock.withLock(at: directory.appending(path: ".history.lock")) {
            try VerifiedPath.ensureDirectory(indexFile.deletingLastPathComponent(), create: true)
            let database = try Database(path: indexFile.nativePath)
            try database.execute("""
                PRAGMA trusted_schema=OFF;
                PRAGMA secure_delete=ON;
                CREATE TABLE IF NOT EXISTS imports(
                    sequence INTEGER PRIMARY KEY, fingerprint TEXT NOT NULL UNIQUE, profile TEXT NOT NULL,
                    observations INTEGER NOT NULL, signature TEXT NOT NULL
                ) STRICT;
                CREATE TABLE IF NOT EXISTS visits(
                    profile TEXT NOT NULL, native_id INTEGER NOT NULL, family TEXT NOT NULL, label TEXT NOT NULL,
                    address TEXT NOT NULL, title TEXT, time_us INTEGER NOT NULL, kind INTEGER, sequence INTEGER NOT NULL,
                    subject TEXT, search_text TEXT NOT NULL,
                    PRIMARY KEY(profile, native_id)
                ) STRICT;
                CREATE INDEX IF NOT EXISTS subjects ON visits(subject,time_us,profile,native_id);
                CREATE INDEX IF NOT EXISTS chronology ON visits(time_us,profile,native_id);
                """)
            // A visit's subject is kept as its key. When what a key holds changes, every
            // visit is read again from the archive's files.
            let keptRule = try { () throws -> Int64 in
                let version = try database.prepare("PRAGMA user_version")
                return try version.next() ? version.integer(0) : 0
            }()
            if keptRule != Int64(SubjectKey.ruleVersion) {
                try database.transaction {
                    try database.execute("DELETE FROM imports; DELETE FROM visits; PRAGMA user_version = \(SubjectKey.ruleVersion)")
                }
            }
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            let cached = try database.prepare("SELECT signature FROM imports ORDER BY sequence")
            var signatures: [String] = []
            while try cached.next() { signatures.append(try cached.text(0)) }
            let current = try files.map(signature)
            if current != signatures {
                try database.transaction {
                    let incremental = current.starts(with: signatures)
                    if !incremental { try database.execute("DELETE FROM imports; DELETE FROM visits") }
                    for file in files.dropFirst(incremental ? signatures.count : 0) {
                        try restore(file, into: database)
                    }
                }
            }
            return try body(database, current)
        }
    }

    private func restore(_ file: URL, into database: Database) throws {
        let bytes = try VerifiedPath.localData(file, limit: 256 * 1024 * 1024)
        let name = file.lastPathComponent
        guard let sequence = Int64(name.prefix(16)), sequence > 0, sequence < 10_000_000_000_000_000,
              name == String(format: "%016lld", sequence) + "-\(ContentDigest(of: bytes)).jsonl",
              bytes.last == 10 else { throw HistoryError.invalidArchive }
        let decoder = JSONDecoder()
        var start = bytes.startIndex
        func nextLine() throws -> Data {
            guard let end = bytes[start...].firstIndex(of: 10), end - start <= 512 * 1024 else {
                throw HistoryError.invalidArchive
            }
            defer { start = end + 1 }
            return bytes[start..<end]
        }
        let header = try decoder.decode(Header.self, from: nextLine())
        guard header.version == 1, header.fingerprint.utf8.count == 64,
              header.fingerprint.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              try BrowserProfile(family: header.profile.family, label: header.profile.label) == header.profile
        else { throw HistoryError.invalidArchive }
        let writer = try VisitWriter(database: database, profile: header.profile, sequence: sequence)
        while start < bytes.endIndex {
            try writer.append(decoder.decode(VisitRecord.self, from: nextLine()))
        }
        try writer.finish(header, file: file)
    }
}

private struct Header: Codable {
    let version: Int
    let profile: BrowserProfile
    let fingerprint: String
}

private func signature(_ file: URL) throws -> String {
    var info = stat()
    guard lstat(file.nativePath, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
        throw HistoryError.invalidArchive
    }
    return "\(file.lastPathComponent):\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
}

/// Only the title may change between observations of an existing navigation.
/// A conflicting ID aborts the whole import. Replaying in sequence preserves title order.
private final class VisitWriter {
    private let database: Database
    private let profile: BrowserProfile
    private let sequence: Int64
    private let insert: Statement
    private let update: Statement
    private var textBytes = 0
    private(set) var count = 0
    private(set) var inserted = 0

    init(database: Database, profile: BrowserProfile, sequence: Int64) throws {
        self.database = database
        self.profile = profile
        self.sequence = sequence
        insert = try database.prepare("""
            INSERT INTO visits(profile,native_id,family,label,address,title,time_us,kind,sequence,subject,search_text)
            VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(profile,native_id) DO NOTHING
            """)
        update = try database.prepare("""
            UPDATE visits SET title=coalesce(?,title), sequence=?, search_text=coalesce(?,search_text)
            WHERE profile=? AND native_id=? AND address=? AND time_us=? AND kind IS ? AND sequence<>?
            """)
    }

    func append(_ record: VisitRecord) throws {
        let (id, time) = try record.validated()
        guard !record.isInternal, (record.kind == nil) == (profile.family == .safari) else {
            throw HistoryError.invalidArchive
        }
        textBytes += record.address.utf8.count + (record.title?.utf8.count ?? 0)
        count += 1
        guard count <= 250_000, textBytes <= 32 * 1024 * 1024 else { throw HistoryError.limit }
        let title = record.title.map(Value.text) ?? .null
        let kind = record.kind.map(Value.number) ?? .null
        let subject = Visit.subject(for: record.address)?.lookupKey.map(Value.text) ?? .null
        let text = Value.text(SearchTextFolding.fold(record.address + "\n" + (record.title ?? ""), locale: nil))
        try insert.run([.text(profile.key), .number(id), .text(profile.family.rawValue), .text(profile.label),
                        .text(record.address), title, .number(time), kind, .number(sequence), subject, text])
        if sqlite3_changes(database.handle) == 1 {
            inserted += 1
        } else {
            try update.run([
                title, .number(sequence), record.title == nil ? .null : text, .text(profile.key),
                .number(id), .text(record.address), .number(time), kind, .number(sequence)
            ])
            guard sqlite3_changes(database.handle) == 1 else { throw HistoryError.conflictingVisit }
        }
    }

    func finish(_ header: Header, file: URL) throws {
        try database.prepare("INSERT INTO imports VALUES(?,?,?,?,?)").run([
            .number(sequence), .text(header.fingerprint), .text(profile.key), .number(Int64(count)), .text(try signature(file))
        ])
    }
}
