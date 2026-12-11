// SPDX-License-Identifier: MIT

import Foundation
import SQLite3

// Foundation can change /private/var to /var when a directory first appears.
// Normalize only Darwin's system aliases so cache keys remain stable and SQLite
// can use NOFOLLOW for every user-controlled path component.
func physicalPath(_ path: String) -> String {
    path.hasPrefix("/var/") || path.hasPrefix("/tmp/") || path.hasPrefix("/etc/") ? "/private" + path : path
}

/// A connection and its statements stay inside a single synchronous archive operation.
final class Database {
    let handle: OpaquePointer

    init(path: String = ":memory:") throws {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(physicalPath(path), &database, flags, nil) == SQLITE_OK, let database else {
            sqlite3_close(database)
            throw HistoryError.database("Could not open the history database.")
        }
        handle = database
    }

    deinit { sqlite3_close(handle) }

    func check(_ result: Int32) throws {
        guard result == SQLITE_OK else {
            throw HistoryError.database(String(cString: sqlite3_errmsg(handle)))
        }
    }

    func execute(_ sql: String) throws {
        try check(sqlite3_exec(handle, sql, nil, nil, nil))
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            if sqlite3_get_autocommit(handle) == 0 { try execute("ROLLBACK") }
            throw error
        }
    }

    func prepare(_ sql: String) throws -> Statement {
        try Statement(database: self, sql: sql)
    }
}

enum Value {
    case text(String), number(Int64), null
}

final class Statement {
    private let database: Database
    private let handle: OpaquePointer

    init(database: Database, sql: String) throws {
        self.database = database
        var statement: OpaquePointer?
        try database.check(sqlite3_prepare_v2(database.handle, sql, -1, &statement, nil))
        guard let statement else { throw HistoryError.invalidDatabase }
        handle = statement
    }

    deinit { sqlite3_finalize(handle) }

    func bind(_ parameters: [Value]) throws {
        try database.check(sqlite3_reset(handle))
        precondition(sqlite3_bind_parameter_count(handle) == parameters.count)
        for (index, value) in parameters.enumerated() {
            let column = Int32(index + 1)
            switch value {
            case .text(let text):
                let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                try database.check(sqlite3_bind_text(handle, column, text, Int32(text.utf8.count), copy))
            case .number(let number):
                try database.check(sqlite3_bind_int64(handle, column, number))
            case .null:
                try database.check(sqlite3_bind_null(handle, column))
            }
        }
    }

    func next() throws -> Bool {
        switch sqlite3_step(handle) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        case let error: throw HistoryError.database(String(cString: sqlite3_errstr(error)))
        }
    }

    func run(_ parameters: [Value]) throws {
        try bind(parameters)
        guard try !next() else { throw HistoryError.invalidDatabase }
    }

    func type(_ column: Int32) -> Int32 { sqlite3_column_type(handle, column) }

    func integer(_ column: Int32) throws -> Int64 {
        guard type(column) == SQLITE_INTEGER else { throw HistoryError.invalidDatabase }
        return sqlite3_column_int64(handle, column)
    }

    func real(_ column: Int32) throws -> Double {
        guard [SQLITE_FLOAT, SQLITE_INTEGER].contains(type(column)) else { throw HistoryError.invalidDatabase }
        return sqlite3_column_double(handle, column)
    }

    func text(_ column: Int32, limit: Int = 65536) throws -> String {
        guard type(column) == SQLITE_TEXT, let pointer = sqlite3_column_text(handle, column) else {
            throw HistoryError.invalidDatabase
        }
        let count = Int(sqlite3_column_bytes(handle, column))
        guard count <= limit else { throw HistoryError.limit }
        let bytes = UnsafeBufferPointer(start: pointer, count: count)
        guard let value = String(bytes: bytes, encoding: .utf8), !value.utf8.contains(0) else {
            throw HistoryError.invalidDatabase
        }
        return value
    }
}
