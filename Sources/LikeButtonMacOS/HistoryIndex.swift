import Foundation
import LikeButtonCore

/// Precomputed indexes over the items of a store snapshot so sidebar counts, sources,
/// sessions, and searches avoid scanning and sorting on every UI render.
struct HistoryIndex: Sendable {
    let items: [Item]
    /// Every item except external reaction records that were filed under a button reaction.
    let listedItems: [Item]
    let countsByReaction: [String: Int]
    let countsByKind: [ItemKind: Int]
    let sites: [HistorySite]
    let siteCounts: [String: Int]
    let sessionsByID: [Item.ID: DateInterval]
    let searchableTextByID: [Item.ID: String]

    static let empty = HistoryIndex(items: [], externalReactionIDs: [])

    init(items: [Item], externalReactionIDs: Set<String>) {
        self.items = items
        let listed = ExternalReaction.withoutFiledRecords(items) { externalReactionIDs.contains($0.reactionIdentifier) }
        self.listedItems = listed

        var reactionCounts: [String: Int] = [:]
        var searchable: [Item.ID: String] = [:]
        searchable.reserveCapacity(items.count)
        for item in items {
            reactionCounts[item.reactionIdentifier, default: 0] += 1
            if searchable[item.id] == nil {
                searchable[item.id] = Self.searchableText(of: item)
            }
        }
        self.countsByReaction = reactionCounts
        self.searchableTextByID = searchable

        var kindCounts: [ItemKind: Int] = [:]
        var siteCounts: [String: Int] = [:]
        for item in listed {
            kindCounts[History.kind(of: item), default: 0] += 1
            if let site = HistoryGrouping.site(of: item) {
                siteCounts[site, default: 0] += 1
            }
        }
        self.countsByKind = kindCounts
        self.siteCounts = siteCounts
        self.sites = siteCounts.map { HistorySite(name: $0.key, itemCount: $0.value) }
            .sorted { $0.itemCount != $1.itemCount ? $0.itemCount > $1.itemCount : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        self.sessionsByID = HistoryGrouping.sessions(of: items)
    }

    func count(in section: HistorySection, groups: [ReactionGroup]) -> Int {
        switch section {
        case .all: listedItems.count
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
        case .reaction(let identifier): return items.filter { $0.reactionIdentifier == identifier }
        case .group(let identifier):
            let members = Set(groups.first { $0.id == identifier }?.members ?? [])
            return items.filter { members.contains($0.reactionIdentifier) }
        case .kind(let kind): return listedItems.filter { History.kind(of: $0) == kind }
        case .site(let site): return listedItems.filter { HistoryGrouping.site(of: $0) == site }
        }
    }

    static func searchableText(of item: Item) -> String {
        var parts = [item.id, item.provenance.title, item.provenance.pageTitle, item.provenance.application?.name]
        parts += [item.provenance.sourceURL?.absoluteString, item.provenance.pageURL?.absoluteString]
        switch item.payload {
        case .link(let url): parts.append(url.absoluteString)
        case .text(let text): parts.append(text)
        case .image, .file: break
        }
        return parts.compactMap { $0 }.joined(separator: "\n")
    }
}
