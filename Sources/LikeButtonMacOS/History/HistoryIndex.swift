// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// Precomputed indexes over the items of a store snapshot so sidebar counts, sources,
/// sessions, and searches avoid scanning and sorting on every UI render.
struct HistoryIndex: Sendable {
    let items: [Item]
    let externalReactionIDs: Set<ReactionID>
    /// Every item except external reaction records that were filed under a button reaction.
    let listedItems: [Item]
    let itemsByID: [Item.ID: Item]
    let countsByReaction: [ReactionID: Int]
    let countsByKind: [ItemKind: Int]
    let productCount: Int
    let sites: [HistorySite]
    let siteCounts: [String: Int]
    let sessionsByID: [Item.ID: DateInterval]
    let searchableTextByID: [Item.ID: String]
    let foldedSearchableTextByID: [Item.ID: String]
    let titlesByID: [Item.ID: String]

    static let empty = HistoryIndex(items: [], externalReactionIDs: [])

    init(
        items: [Item],
        externalReactionIDs: Set<ReactionID>,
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
        byID.reserveCapacity(items.count)
        searchable.reserveCapacity(items.count)
        foldedSearchable.reserveCapacity(items.count)
        titles.reserveCapacity(items.count)
        for item in items {
            reactionCounts[item.reactionIdentifier, default: 0] += 1
            if byID[item.id] == nil {
                byID[item.id] = item
                let raw = precomputedSearchableTextByID[item.id] ?? Self.searchableText(of: item)
                searchable[item.id] = raw
                foldedSearchable[item.id] = precomputedFoldedSearchableTextByID[item.id] ?? Self.foldForSearch(raw)
                titles[item.id] = History.title(of: item)
            }
        }
        self.itemsByID = byID
        self.countsByReaction = reactionCounts
        self.searchableTextByID = searchable
        self.foldedSearchableTextByID = foldedSearchable
        self.titlesByID = titles

        var kindCounts: [ItemKind: Int] = [:]
        var products = 0
        var siteCounts: [String: Int] = [:]
        for item in listed {
            kindCounts[History.kind(of: item), default: 0] += 1
            if item.isProduct { products += 1 }
            if let site = HistoryGrouping.site(of: item) {
                siteCounts[site, default: 0] += 1
            }
        }
        self.countsByKind = kindCounts
        self.productCount = products
        self.siteCounts = siteCounts
        self.sites = siteCounts.map { HistorySite(name: $0.key, itemCount: $0.value) }
            .sorted { $0.itemCount != $1.itemCount ? $0.itemCount > $1.itemCount : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        self.sessionsByID = SessionClustering.sessions(of: items)
    }

    func count(in section: HistorySection, groups: [ReactionGroup]) -> Int {
        switch section {
        case .all: listedItems.count
        case .products: productCount
        case .reaction(let identifier): countsByReaction[identifier] ?? 0
        case .group(let identifier):
            groups.first { $0.id == identifier }?.members.reduce(0) { $0 + (countsByReaction[$1] ?? 0) } ?? 0
        case .kind(let kind): countsByKind[kind] ?? 0
        case .site(let site): siteCounts[site] ?? 0
        }
    }

    func items(in section: HistorySection, groups: [ReactionGroup]) -> [Item] {
        switch section {
        case .all: return listedItems
        case .products: return listedItems.filter(\.isProduct)
        case .reaction(let identifier): return items.filter { $0.reactionIdentifier == identifier }
        case .group(let identifier):
            let members = Set(groups.first { $0.id == identifier }?.members ?? [])
            return items.filter { members.contains($0.reactionIdentifier) }
        case .kind(let kind): return listedItems.filter { History.kind(of: $0) == kind }
        case .site(let site): return listedItems.filter { HistoryGrouping.site(of: $0) == site }
        }
    }

    static func searchableText(of item: Item) -> String {
        item.searchableText
    }

    static func foldForSearch(_ text: String) -> String {
        SearchTextFolding.fold(text)
    }
}
