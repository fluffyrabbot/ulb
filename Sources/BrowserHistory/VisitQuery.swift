// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
import SQLite3

public extension Visit {
    var subject: SubjectKey? { Self.subject(for: address) }

    static func subject(for address: String) -> SubjectKey? {
        guard let web = WebURL(string: address), web.url.user == nil, web.url.password == nil else { return nil }
        return SubjectKey(page: web.url)
    }
}

extension SubjectKey {
    var lookupKey: String? {
        switch self {
        case .named(let site, let key): "site:\(site.rawValue):\(key)"
        case .address(let address): "address:\(address)"
        case .item, .content: nil
        }
    }
}

public struct VisitSummary: Equatable, Sendable {
    public let count: Int
    public let firstMicroseconds: Int64
    public let lastMicroseconds: Int64
}

public extension VisitArchive {
    func summary(for subject: SubjectKey) throws -> VisitSummary? {
        guard let key = subject.lookupKey else { return nil }
        return try withIndex { database, _ in
            let result = try database.prepare("SELECT count(*),min(time_us),max(time_us) FROM visits WHERE subject=?")
            try result.bind([.text(key)])
            guard try result.next(), try result.integer(0) > 0 else { return nil }
            return try VisitSummary(count: Int(result.integer(0)), firstMicroseconds: result.integer(1),
                                    lastMicroseconds: result.integer(2))
        }
    }

    func visits(
        search: String = "", subject: SubjectKey? = nil, after: VisitPosition? = nil, limit: Int = 50
    ) throws -> [Visit] {
        try visitPage(search: search, subject: subject, after: after, limit: limit, revision: nil).visits
    }

    package func visitPage(
        search: String, subject: SubjectKey?, after: VisitPosition?, limit: Int, revision: [String]?
    ) throws -> (visits: [Visit], revision: [String]) {
        guard (1...1000).contains(limit), search.count <= 512 else { throw HistoryError.invalidQuery }
        var conditions: [String] = []
        var values: [Value] = []
        if let subject {
            guard let key = subject.lookupKey else { return ([], []) }
            conditions.append("subject=?")
            values.append(.text(key))
        }
        if let after {
            conditions.append("(time_us,profile,native_id)<(?,?,?)")
            values += [.number(after.unixMicroseconds), .text(after.profileKey), .number(after.nativeID)]
        }
        if !search.isEmpty {
            conditions.append("instr(search_text,?)>0")
            values.append(.text(SearchTextFolding.fold(search, locale: nil)))
        }
        let predicate = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        return try withIndex { database, current in
            if let revision, revision != current { throw HistoryError.archiveChanged }
            let query = try database.prepare("""
                SELECT family,label,native_id,address,title,time_us,kind FROM visits \(predicate)
                ORDER BY time_us DESC,profile DESC,native_id DESC LIMIT ?
                """)
            try query.bind(values + [.number(Int64(limit))])
            struct ProfileCacheKey: Hashable {
                let family: BrowserFamily
                let label: String
            }
            var profileCache: [ProfileCacheKey: BrowserProfile] = [:]
            var visits: [Visit] = []
            while try query.next() {
                guard let family = try BrowserFamily(rawValue: query.text(0)) else { throw HistoryError.invalidArchive }
                let label = try query.text(1)
                let key = ProfileCacheKey(family: family, label: label)
                let profile: BrowserProfile
                if let cached = profileCache[key] {
                    profile = cached
                } else {
                    let created = try BrowserProfile(family: family, label: label)
                    profileCache[key] = created
                    profile = created
                }
                visits.append(try Visit(
                    profile: profile, nativeID: query.integer(2),
                    address: query.text(3), title: query.type(4) == SQLITE_NULL ? nil : query.text(4),
                    unixMicroseconds: query.integer(5), kind: query.type(6) == SQLITE_NULL ? nil : query.integer(6)
                ))
            }
            return (visits, current)
        }
    }
}
