// SPDX-License-Identifier: MIT

import ArchiveQuery
import BrowserHistory
import Foundation
import LikeButtonCore

let usage = """
    browser-history import <archive-folder> <profile-label> <database-copy>
    browser-history visits <archive-folder> [--search TEXT] [--subject URL] [--limit N | --all]
    browser-history activity <archive-folder> <reaction-store> [--search TEXT] [--subject URL] [--limit N | --all]

    Choose a separate local archive folder. Import only standalone, checkpointed database copies.
    Reads print JSON Lines, newest first. The default limit is 50. Output contains private browsing data.
    """

enum CommandError: LocalizedError {
    case arguments, separateFolders

    var errorDescription: String? {
        switch self {
        case .arguments: usage
        case .separateFolders: "Choose separate, non-nested visit and reaction folders."
        }
    }
}

func emit(_ fields: [String: Any]) throws {
    var data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
    data.append(10)
    try FileHandle.standardOutput.write(contentsOf: data)
}

func emit(_ activity: Activity) throws {
    switch activity {
    case .saved(let item):
        let milliseconds = item.captureDate.unixMilliseconds
        var fields: [String: Any] = [
            "event": "saved", "item": item.id.rawValue, "reaction": item.reactionIdentifier.rawValue,
            "unixMicroseconds": milliseconds == 0 ? "0" : "\(milliseconds)000",
        ]
        if case .link(let url) = item.payload { fields["address"] = url.absoluteString }
        fields["title"] = item.provenance.title
        try emit(fields)
    case .visited(let visit, let related):
        var fields: [String: Any] = [
            "event": "visited", "address": visit.address, "unixMicroseconds": String(visit.unixMicroseconds),
            "nativeID": String(visit.nativeID), "profile": visit.profile.key,
            "sameSubject": related.sameSubject.map(\.rawValue), "capturedFromPage": related.capturedFromPage.map(\.rawValue),
        ]
        fields["title"] = visit.title
        fields["kind"] = visit.kind
        try emit(fields)
    }
}

func run(_ arguments: [String]) throws {
    var arguments = arguments[...]
    func argument() throws -> String {
        guard let value = arguments.popFirst(), !value.isEmpty else { throw CommandError.arguments }
        return value
    }
    let command = try argument()
    let folder = URL(fileURLWithPath: try argument(), isDirectory: true).standardizedFileURL
    let archive = try VisitArchive(directory: folder)
    if command == "import" {
        let label = try argument()
        let source = URL(fileURLWithPath: try argument())
        guard arguments.isEmpty else { throw CommandError.arguments }
        let result = try archive.importSnapshot(from: source, profileLabel: label)
        try emit(["profile": result.profile.key, "fingerprint": result.fingerprint,
                  "inserted": result.inserted, "reused": result.reused, "duplicate": result.duplicate])
        return
    }
    guard command == "visits" || command == "activity" else { throw CommandError.arguments }
    try VerifiedPath.ensureDirectory(folder)
    var snapshot = StoreSnapshot(reactions: [], groups: [], items: [])
    if command == "activity" {
        let store = URL(fileURLWithPath: try argument(), isDirectory: true).standardizedFileURL
        try VerifiedPath.ensureDirectory(store)
        guard !folder.pathComponents.starts(with: store.pathComponents),
              !store.pathComponents.starts(with: folder.pathComponents),
              PlatformFileIdentity.of(folder) != PlatformFileIdentity.of(store)
        else { throw CommandError.separateFolders }
        snapshot = ItemStore(rootDirectory: store).snapshot()
    }
    var search = ""
    var subject: SubjectKey?
    var limit: Int?
    var all = false
    while !arguments.isEmpty {
        switch try argument() {
        case "--search" where search.isEmpty: search = try argument()
        case "--subject" where subject == nil:
            guard let key = Visit.subject(for: try argument()) else { throw CommandError.arguments }
            subject = key
        case "--limit" where limit == nil && !all:
            guard let value = Int(try argument()), (1...1000).contains(value) else { throw CommandError.arguments }
            limit = value
        case "--all" where limit == nil && !all: all = true
        default: throw CommandError.arguments
        }
    }
    var query = try ActivityQuery(snapshot: snapshot, archive: archive, search: search, subject: subject)
    let size = all ? 500 : limit ?? 50
    while true {
        let page = try query.nextPage(limit: size)
        for entry in page { try emit(entry) }
        if !all || page.count < size { break }
    }
}

if CommandLine.arguments.count == 2 && CommandLine.arguments.last == "--help" {
    print(usage)
} else {
    do {
        try run(Array(CommandLine.arguments.dropFirst()))
    } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(error is CommandError ? 64 : 1)
    }
}
