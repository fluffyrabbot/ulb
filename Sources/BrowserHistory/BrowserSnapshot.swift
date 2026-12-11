// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
import SQLite3

/// Read only the selected bytes, never an attached journal, profile or companion file.
struct BrowserSnapshot {
    let fingerprint: String
    let family: BrowserFamily
    private let database: Database

    init(file: URL) throws {
        let bytes = try VerifiedPath.localData(file, limit: 100 * 1024 * 1024)
        guard bytes.count >= 100, bytes.starts(with: "SQLite format 3\0".utf8) else {
            throw HistoryError.invalidDatabase
        }
        fingerprint = ContentDigest(of: bytes).description
        let database = try Database()
        self.database = database
        let count = Int64(bytes.count)
        guard let allocation = sqlite3_malloc64(UInt64(count)) else { throw HistoryError.limit }
        let buffer = allocation.assumingMemoryBound(to: UInt8.self)
        bytes.copyBytes(to: buffer, count: bytes.count)
        // A standalone, checkpointed WAL image still has WAL format bytes.
        // Deserialize the private copy in rollback mode, without opening a WAL.
        if buffer[18] == 2 && buffer[19] == 2 { buffer[18] = 1; buffer[19] = 1 }
        try database.check(sqlite3_deserialize(
            database.handle, "main", buffer, count, count,
            UInt32(SQLITE_DESERIALIZE_READONLY | SQLITE_DESERIALIZE_FREEONCLOSE)
        ))
        sqlite3_limit(database.handle, SQLITE_LIMIT_ATTACHED, 0)
        sqlite3_limit(database.handle, SQLITE_LIMIT_LENGTH, 100 * 1024 * 1024)
        try database.execute("PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA temp_store=MEMORY")
        let tables = try database.prepare("SELECT name FROM pragma_table_list WHERE schema='main' AND type='table'")
        var names: Set<String> = []
        while try tables.next() { names.insert(try tables.text(0)) }
        let candidates = BrowserFamily.allCases.filter { Set($0.schema.keys).isSubset(of: names) }
        guard candidates.count == 1, let family = candidates.first else { throw HistoryError.invalidDatabase }
        self.family = family
        for (name, required) in family.schema {
            let columns = try database.prepare("SELECT name FROM pragma_table_info(?)")
            try columns.bind([.text(name)])
            var found: Set<String> = []
            while try columns.next() { found.insert(try columns.text(0)) }
            guard required.isSubset(of: found) else { throw HistoryError.invalidDatabase }
        }
    }

    func read(_ accept: (VisitRecord) throws -> Void) throws {
        var deadline = ContinuousClock.now + .seconds(60)
        try withUnsafeMutablePointer(to: &deadline) { end in
            sqlite3_progress_handler(database.handle, 10000, { context in
                let deadline = context!.assumingMemoryBound(to: ContinuousClock.Instant.self).pointee
                return ContinuousClock.now > deadline || Task.isCancelled ? 1 : 0
            }, end)
            defer { sqlite3_progress_handler(database.handle, 0, nil, nil) }
            let check = try database.prepare("PRAGMA quick_check(1)")
            guard try check.next(), try check.text(0) == "ok" else { throw HistoryError.invalidDatabase }
            let rows = try database.prepare(family.selectVisits)
            var decoded = 0
            var textBytes = 0
            var accepted = 0
            while try rows.next() {
                decoded += 1
                guard decoded <= 1_000_000 else { throw HistoryError.limit }
                let record = try VisitRecord(
                    nativeID: String(rows.integer(0)), address: rows.text(1),
                    title: rows.type(2) == SQLITE_NULL ? nil : rows.text(2, limit: 16384),
                    unixMicroseconds: String(family.timestamp(rows)),
                    kind: family == .safari ? nil : rows.integer(4)
                )
                _ = try record.validated()
                textBytes += record.address.utf8.count + (record.title?.utf8.count ?? 0)
                guard textBytes <= 32 * 1024 * 1024 else { throw HistoryError.limit }
                if record.isInternal { continue }
                accepted += 1
                guard accepted <= 250_000 else { throw HistoryError.limit }
                try accept(record)
            }
        }
    }
}

private extension BrowserFamily {
    var schema: [String: Set<String>] {
        switch self {
        case .chromium:
            ["urls": ["id", "url", "title", "visit_count", "last_visit_time"],
             "visits": ["id", "url", "visit_time", "transition"]]
        case .firefox:
            ["moz_places": ["id", "url", "title", "visit_count", "last_visit_date"],
             "moz_historyvisits": ["id", "place_id", "visit_date", "visit_type"]]
        case .safari:
            ["history_items": ["id", "url", "domain_expansion", "visit_count"],
             "history_visits": ["id", "history_item", "visit_time", "title"]]
        }
    }

    var selectVisits: String {
        switch self {
        case .chromium:
            "SELECT v.id,u.url,u.title,v.visit_time,v.transition FROM visits v LEFT JOIN urls u ON u.id=v.url"
        case .firefox:
            "SELECT v.id,p.url,p.title,v.visit_date,v.visit_type FROM moz_historyvisits v LEFT JOIN moz_places p ON p.id=v.place_id"
        case .safari:
            "SELECT v.id,i.url,v.title,v.visit_time FROM history_visits v LEFT JOIN history_items i ON i.id=v.history_item"
        }
    }

    func timestamp(_ row: Statement) throws -> Int64 {
        switch self {
        case .chromium:
            let value = try row.integer(3)
            guard value >= 11_644_473_600_000_000 else { throw HistoryError.invalidDatabase }
            return value - 11_644_473_600_000_000
        case .firefox:
            return try row.integer(3)
        case .safari:
            let seconds = try row.real(3)
            guard seconds >= -978_307_200, seconds < 8_640_000_000_000 else { throw HistoryError.invalidDatabase }
            return Int64((seconds * 1_000_000).rounded()) + 978_307_200_000_000
        }
    }
}
