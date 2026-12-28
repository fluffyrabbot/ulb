// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// Precomputed indexes over the items of a store snapshot so sidebar counts, sources,
/// sessions, and searches avoid scanning and sorting on every UI render.
///
/// The history shows every save of one subject as one cell (see `SubjectStack`), so what
/// a section is said to hold is counted in subjects: as many as it shows cells.
struct HistoryIndex: Sendable {
    /// Key for O(1) lookup of durable offline Markdown snapshots by reaction and canonical source URL.
    struct OfflineSnapshotKey: Hashable, Sendable {
        let reactionID: ReactionID
        let canonicalURL: String
    }

    let items: [Item]
    let externalReactionIDs: Set<ReactionID>
    /// Every item except external reaction records that were filed under a button reaction.
    let listedItems: [Item]
    let itemsByID: [Item.ID: Item]
    /// How many files each reaction's folder holds.
    let countsByReaction: [ReactionID: Int]
    /// What each item's file holds, for the items a digest was taken of.
    let contentDigestsByID: [Item.ID: ContentDigest]
    /// What each item is of.
    let subjectKeysByID: [Item.ID: SubjectKey]
    let subjectCounts: SubjectCounts
    let sites: [HistorySite]
    let sessionsByID: [Item.ID: DateInterval]
    let searchableTextByID: [Item.ID: String]
    let foldedSearchableTextByID: [Item.ID: String]
    let titlesByID: [Item.ID: String]
    let offlineSnapshotsByKey: [OfflineSnapshotKey: Item]

    var countsByKind: [ItemKind: Int] { subjectCounts.byKind }
    var productCount: Int { subjectCounts.products }
    var incompleteCount: Int { subjectCounts.incomplete }
    var siteCounts: [String: Int] { subjectCounts.bySite }

    static let empty = HistoryIndex(items: [], externalReactionIDs: [])

    /// How many subjects each section holds.
    struct SubjectCounts: Sendable, Equatable {
        let listed: Int
        let products: Int
        let incomplete: Int
        let byKind: [ItemKind: Int]
        let bySite: [String: Int]
        /// The subjects under each reaction, which a group of reactions counts once each.
        let byReaction: [ReactionID: Set<SubjectKey>]

        init(items: [Item], listedItems: [Item], subjectKeysByID: [Item.ID: SubjectKey]) {
            func subject(of item: Item) -> SubjectKey { subjectKeysByID[item.id] ?? .item(item.id) }
            var byReaction: [ReactionID: Set<SubjectKey>] = [:]
            for item in items {
                byReaction[item.reactionIdentifier, default: []].insert(subject(of: item))
            }
            var listed: Set<SubjectKey> = []
            listed.reserveCapacity(listedItems.count)
            var products: Set<SubjectKey> = []
            var incomplete: Set<SubjectKey> = []
            var byKind: [ItemKind: Set<SubjectKey>] = [:]
            var bySite: [String: Set<SubjectKey>] = [:]
            for item in listedItems {
                let subject = subject(of: item)
                listed.insert(subject)
                byKind[History.kind(of: item), default: []].insert(subject)
                if item.isProduct { products.insert(subject) }
                if item.hasIncompleteMedia { incomplete.insert(subject) }
                if let site = HistoryGrouping.site(of: item) {
                    bySite[site, default: []].insert(subject)
                }
            }
            self.listed = listed.count
            self.products = products.count
            self.incomplete = incomplete.count
            self.byKind = byKind.mapValues(\.count)
            self.bySite = bySite.mapValues(\.count)
            self.byReaction = byReaction
        }
    }

    init(
        items: [Item],
        externalReactionIDs: Set<ReactionID>,
        contentDigests: [Item.ID: ContentDigest] = [:],
        precomputedSearchableTextByID: [Item.ID: String] = [:],
        precomputedFoldedSearchableTextByID: [Item.ID: String] = [:]
    ) {
        self.items = items
        self.externalReactionIDs = externalReactionIDs
        let listed = ExternalReaction.withoutFiledRecords(items) { externalReactionIDs.contains($0.reactionIdentifier) }
        self.listedItems = listed

        var byID: [Item.ID: Item] = [:]
        var reactionCounts: [ReactionID: Int] = [:]
        var searchable: [Item.ID: String] = [:]
        var foldedSearchable: [Item.ID: String] = [:]
        var titles: [Item.ID: String] = [:]
        var digests: [Item.ID: ContentDigest] = [:]
        var subjects: [Item.ID: SubjectKey] = [:]
        var offlineSnapshots: [OfflineSnapshotKey: Item] = [:]
        byID.reserveCapacity(items.count)
        searchable.reserveCapacity(items.count)
        foldedSearchable.reserveCapacity(items.count)
        titles.reserveCapacity(items.count)
        subjects.reserveCapacity(items.count)
        for item in items {
            reactionCounts[item.reactionIdentifier, default: 0] += 1
            if byID[item.id] == nil {
                byID[item.id] = item
                let raw = precomputedSearchableTextByID[item.id] ?? Self.searchableText(of: item)
                searchable[item.id] = raw
                foldedSearchable[item.id] = precomputedFoldedSearchableTextByID[item.id] ?? Self.foldForSearch(raw)
                titles[item.id] = History.title(of: item)
                let digest = contentDigests[item.id]
                digests[item.id] = digest
                subjects[item.id] = SubjectKey(of: item, contentDigest: digest)
                if let snapshotKey = Self.offlineSnapshotKey(for: item), offlineSnapshots[snapshotKey] == nil {
                    offlineSnapshots[snapshotKey] = item
                }
            }
        }
        self.itemsByID = byID
        self.countsByReaction = reactionCounts
        self.searchableTextByID = searchable
        self.foldedSearchableTextByID = foldedSearchable
        self.titlesByID = titles
        self.contentDigestsByID = digests
        self.subjectKeysByID = subjects
        self.offlineSnapshotsByKey = offlineSnapshots

        let counts = SubjectCounts(items: items, listedItems: listed, subjectKeysByID: subjects)
        self.subjectCounts = counts
        self.sites = Self.sites(counted: counts.bySite)
        self.sessionsByID = SessionClustering.sessions(of: items)
    }

    /// For an index made from another by a change to some of its items (see `applying`).
    init(
        items: [Item],
        externalReactionIDs: Set<ReactionID>,
        listedItems: [Item],
        itemsByID: [Item.ID: Item],
        countsByReaction: [ReactionID: Int],
        contentDigestsByID: [Item.ID: ContentDigest],
        subjectKeysByID: [Item.ID: SubjectKey],
        previousSites: [HistorySite],
        previousSiteCounts: [String: Int],
        sessionsByID: [Item.ID: DateInterval],
        searchableTextByID: [Item.ID: String],
        foldedSearchableTextByID: [Item.ID: String],
        titlesByID: [Item.ID: String],
        offlineSnapshotsByKey: [OfflineSnapshotKey: Item]
    ) {
        self.items = items
        self.externalReactionIDs = externalReactionIDs
        self.listedItems = listedItems
        self.itemsByID = itemsByID
        self.countsByReaction = countsByReaction
        self.contentDigestsByID = contentDigestsByID
        self.subjectKeysByID = subjectKeysByID
        let counts = SubjectCounts(items: items, listedItems: listedItems, subjectKeysByID: subjectKeysByID)
        self.subjectCounts = counts
        self.sites = counts.bySite == previousSiteCounts ? previousSites : Self.sites(counted: counts.bySite)
        self.sessionsByID = sessionsByID
        self.searchableTextByID = searchableTextByID
        self.foldedSearchableTextByID = foldedSearchableTextByID
        self.titlesByID = titlesByID
        self.offlineSnapshotsByKey = offlineSnapshotsByKey
    }

    static func offlineSnapshotKey(for item: Item) -> OfflineSnapshotKey? {
        guard item.provenance.method == .offlineSnapshot,
              let url = item.provenance.sourceURL ?? item.provenance.pageURL
        else { return nil }
        return OfflineSnapshotKey(
            reactionID: item.reactionIdentifier,
            canonicalURL: ImportDeduplicator.canonicalURLString(for: url)
        )
    }

    func offlineSnapshot(for item: Item) -> Item? {
        guard case .link(let linkURL) = item.payload else { return nil }
        let key = OfflineSnapshotKey(
            reactionID: item.reactionIdentifier,
            canonicalURL: ImportDeduplicator.canonicalURLString(for: linkURL)
        )
        return offlineSnapshotsByKey[key]
    }

    /// The sites, the one with the most first and those with as many in the order of their names.
    private static func sites(counted counts: [String: Int]) -> [HistorySite] {
        counts.map { HistorySite(name: $0.key, itemCount: $0.value) }
            .sorted { $0.itemCount != $1.itemCount ? $0.itemCount > $1.itemCount : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// What an item is of.
    func subjectKey(of item: Item) -> SubjectKey {
        subjectKeysByID[item.id] ?? SubjectKey(of: item, contentDigest: contentDigestsByID[item.id])
    }

    /// How many subjects a section holds: as many as it shows cells when nothing is searched for.
    func count(in section: HistorySection, groups: [ReactionGroup], pendingMediaItemIDs: Set<Item.ID> = []) -> Int {
        switch section {
        case .all: return subjectCounts.listed
        case .products: return subjectCounts.products
        case .incomplete:
            guard !pendingMediaItemIDs.isEmpty else { return subjectCounts.incomplete }
            var subjects: Set<SubjectKey> = []
            for item in listedItems where item.hasIncompleteMedia || pendingMediaItemIDs.contains(item.id) {
                subjects.insert(subjectKey(of: item))
            }
            return subjects.count
        case .reaction(let identifier): return subjectCounts.byReaction[identifier]?.count ?? 0
        case .group(let identifier):
            let members = groups.first { $0.id == identifier }?.members ?? []
            if members.count == 1, let only = members.first { return subjectCounts.byReaction[only]?.count ?? 0 }
            return members.reduce(into: Set<SubjectKey>()) { $0.formUnion(subjectCounts.byReaction[$1] ?? []) }.count
        case .kind(let kind): return subjectCounts.byKind[kind] ?? 0
        case .site(let site): return subjectCounts.bySite[site] ?? 0
        case .smartSearch, .rediscover: return 0
        }
    }

    func items(in section: HistorySection, groups: [ReactionGroup], pendingMediaItemIDs: Set<Item.ID> = []) -> [Item] {
        switch section {
        case .all: return listedItems
        case .products: return listedItems.filter(\.isProduct)
        case .incomplete:
            return listedItems.filter { $0.hasIncompleteMedia || pendingMediaItemIDs.contains($0.id) }
        case .reaction(let identifier): return items.filter { $0.reactionIdentifier == identifier }
        case .group(let identifier):
            let members = Set(groups.first { $0.id == identifier }?.members ?? [])
            return items.filter { members.contains($0.reactionIdentifier) }
        case .kind(let kind): return listedItems.filter { History.kind(of: $0) == kind }
        case .site(let site): return listedItems.filter { HistoryGrouping.site(of: $0) == site }
        case .smartSearch, .rediscover: return listedItems
        }
    }

    static func searchableText(of item: Item) -> String {
        item.searchableText
    }

    static func foldForSearch(_ text: String) -> String {
        SearchTextFolding.fold(text)
    }
}
