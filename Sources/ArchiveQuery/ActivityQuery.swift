// SPDX-License-Identifier: MIT

import BrowserHistory
import Foundation
import LikeButtonCore

/// Saving a page and capturing something from that page are different relationships.
public struct RelatedSaves: Equatable, Sendable {
    public private(set) var sameSubject: [ItemID] = []
    public private(set) var capturedFromPage: [ItemID] = []

    fileprivate mutating func add(_ id: ItemID, sameSubject: Bool) {
        if sameSubject { self.sameSubject.append(id) }
        else { capturedFromPage.append(id) }
    }
}

public enum Activity: Equatable, Sendable {
    case saved(Item)
    case visited(Visit, RelatedSaves)
}

/// One query owns one immutable set of saves. Visits are paged from disk. Only
/// rows actually emitted advance either cursor, even when all timestamps tie.
public struct ActivityQuery: Sendable {
    private let archive: VisitArchive
    private let search: String
    private let subject: SubjectKey?
    private let saves: [Item]
    private let relationships: [SubjectKey: RelatedSaves]
    private var revision: [String]?
    private var saveIndex = 0
    private var visitPosition: VisitPosition?

    public init(
        snapshot: StoreSnapshot, archive: VisitArchive, search: String = "", subject: SubjectKey? = nil
    ) throws {
        guard search.count <= 512 else { throw HistoryError.invalidQuery }
        self.archive = archive
        self.search = search
        self.subject = subject
        let needle = SearchTextFolding.fold(search, locale: nil)
        var relationships: [SubjectKey: RelatedSaves] = [:]
        var saves: [Item] = []
        for item in snapshot.items.sorted(by: {
            if $0.captureDate == $1.captureDate { return $0.id < $1.id }
            return $0.captureDate > $1.captureDate
        }) {
            let primary = SubjectKey(of: item, contentDigest: snapshot.contentDigests[item.id])
            let page = item.provenance.pageURL.flatMap { Visit.subject(for: $0.absoluteString) }
            relationships[primary, default: RelatedSaves()].add(item.id, sameSubject: true)
            if let page, page != primary {
                relationships[page, default: RelatedSaves()].add(item.id, sameSubject: false)
            }
            if let subject, subject != primary && subject != page { continue }
            if !needle.isEmpty && !SearchTextFolding.fold(item.searchableText, locale: nil).contains(needle) { continue }
            saves.append(item)
        }
        self.saves = saves
        self.relationships = relationships
    }

    public mutating func nextPage(limit: Int = 50) throws -> [Activity] {
        let result = try archive.visitPage(
            search: search, subject: subject, after: visitPosition, limit: limit, revision: revision
        )
        revision = result.revision
        let visits = result.visits
        var visitIndex = 0
        var page: [Activity] = []
        while page.count < limit {
            let visit = visitIndex < visits.count ? visits[visitIndex] : nil
            if saveIndex < saves.count {
                let save = saves[saveIndex]
                let time = (save.captureDate.timeIntervalSince1970 * 1_000_000).rounded()
                if visit.map({ time >= Double($0.unixMicroseconds) }) ?? true {
                    page.append(.saved(save))
                    saveIndex += 1
                    continue
                }
            }
            guard let visit else { break }
            let related = visit.subject.flatMap { relationships[$0] } ?? RelatedSaves()
            page.append(.visited(visit, related))
            visitPosition = visit.position
            visitIndex += 1
        }
        return page
    }
}
