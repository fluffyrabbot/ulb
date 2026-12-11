// SPDX-License-Identifier: MIT

import Foundation

public enum HistoryError: LocalizedError, Equatable {
    case invalidProfile, invalidDatabase, invalidArchive, limit, conflictingVisit, invalidQuery
    case database(String)
    case duplicateProfile, indexPending, archiveChanged, reactionFolder

    public var errorDescription: String? {
        switch self {
        case .archiveChanged: "The archive changed while reading. Restart the query."
        case .reactionFolder: "Choose a visit archive outside the reaction store."
        case .indexPending: "The snapshot was saved. Reopen the archive to finish indexing it."
        case .duplicateProfile: "These database bytes have already been imported under a different profile."
        case .invalidProfile: "Choose a stable browser profile label with letters or numbers and at most 128 characters."
        case .invalidDatabase: "The copied database has an unsupported schema or invalid visit."
        case .invalidArchive: "The visit archive is incomplete or has been modified."
        case .limit: "The history snapshot exceeds the import limits."
        case .conflictingVisit: "An existing visit ID has different details. Check the browser profile label."
        case .invalidQuery: "Choose a page size from 1 to 1000 and a search of at most 512 characters."
        case .database(let message): "SQLite: \(message)"
        }
    }
}

public enum BrowserFamily: String, Codable, Sendable, CaseIterable {
    case chromium, firefox = "gecko", safari
}

public struct BrowserProfile: Equatable, Codable, Sendable {
    public let family: BrowserFamily
    public let label: String
    public var key: String { "browser-profile/v1:\(family.rawValue):\(label.lowercased())" }

    init(family: BrowserFamily, label: String) throws {
        let normalized = label.precomposedStringWithCompatibilityMapping
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard normalized.utf16.count <= 128,
              normalized.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }),
              !normalized.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw HistoryError.invalidProfile }
        self.family = family
        self.label = normalized
    }
}

/// A navigation retains its original address and exact time even when several
/// different addresses resolve to the same saved subject.
public struct Visit: Equatable, Sendable {
    public let profile: BrowserProfile
    public let nativeID: Int64
    public let address: String
    public let title: String?
    public let unixMicroseconds: Int64
    public let kind: Int64?
    public var position: VisitPosition {
        VisitPosition(unixMicroseconds: unixMicroseconds, profileKey: profile.key, nativeID: nativeID)
    }
}

/// Exclusive keyset cursor. Order is descending in all three fields.
public struct VisitPosition: Equatable, Sendable {
    public let unixMicroseconds: Int64
    public let profileKey: String
    public let nativeID: Int64
}

public struct ImportReport: Equatable, Sendable {
    public let profile: BrowserProfile
    public let fingerprint: String
    public let inserted: Int
    public let reused: Int
    public let duplicate: Bool
}

/// On disk, large integers are decimal strings so a JavaScript reader keeps every bit.
struct VisitRecord: Codable {
    let nativeID: String
    let address: String
    let title: String?
    let unixMicroseconds: String
    let kind: Int64?

    static let internalSchemes: Set<String> = [
        "chrome", "chrome-extension", "edge", "brave", "vivaldi", "opera",
        "about", "file", "moz-extension", "resource", "place",
    ]

    var isInternal: Bool {
        guard let colon = address.firstIndex(of: ":") else { return false }
        return Self.internalSchemes.contains(address[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    func validated() throws -> (id: Int64, time: Int64) {
        guard let id = Int64(nativeID), id >= 0, String(id) == nativeID,
              let time = Int64(unixMicroseconds), (0...8_640_000_000_000_000_000).contains(time),
              String(time) == unixMicroseconds, !address.isEmpty, !address.utf8.contains(0),
              title?.utf8.contains(0) != true,
              (-9_007_199_254_740_991...9_007_199_254_740_991).contains(kind ?? 0)
        else { throw HistoryError.invalidDatabase }
        guard address.utf8.count <= 65536, (title?.utf8.count ?? 0) <= 16384 else { throw HistoryError.limit }
        return (id, time)
    }
}
