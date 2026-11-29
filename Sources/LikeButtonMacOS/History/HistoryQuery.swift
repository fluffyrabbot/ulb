// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// The items the window shows, worked out from the contents: those of the section that
/// match the search, in the order and under the headings asked for. The latest answer
/// is kept until what it was worked out from changes.
@MainActor
final class HistoryQuery {
    private struct QueryCache {
        struct Key: Equatable {
            let generation: Int
            let enrichmentGeneration: Int
            let licenseStatus: LicenseStatus
            let section: HistorySection
            let searchText: String
            let searchRanking: QueryRanking
            let layout: HistoryLayout
            let grouping: HistoryGrouping
            let sort: HistorySort
            let reactionIDs: [ReactionID]
            let groups: [ReactionGroup]
        }

        struct GroupsKey: Equatable {
            let queryKey: Key
            let dayStart: Date
            let calendarIdentifier: Calendar.Identifier
            let timeZoneIdentifier: String
            let localeIdentifier: String?
            let firstWeekday: Int
            let minimumDaysInFirstWeek: Int
        }

        var key: Key?
        var matchingItems: [Item] = []
        var visibleItems: [Item] = []
        var originGroups: [HistoryGroup]? = nil
        var showsSeveralReactions = false
        var groupsKey: GroupsKey?
        var visibleGroups: [HistoryGroup] = []
    }

    private let enrichment: any EnrichmentReading
    private var cache = QueryCache()
    private var cachedSearchIndexGeneration: Int?
    private var cachedSearchIndex: SearchIndex?

    init(enrichment: any EnrichmentReading = NoOpEnrichmentReader()) {
        self.enrichment = enrichment
    }

    func invalidate() {
        cache = QueryCache()
        cachedSearchIndexGeneration = nil
        cachedSearchIndex = nil
    }

    func visibleItems(
        contents: HistoryContents,
        section: HistorySection,
        searchText: String,
        searchRanking: QueryRanking = .newestFirst,
        layout: HistoryLayout,
        grouping: HistoryGrouping,
        sort: HistorySort,
        enrichmentGeneration: Int = 0,
        licenseStatus: LicenseStatus = .openSource
    ) -> [Item] {
        _ = ensureCache(
            contents: contents, section: section, searchText: searchText,
            searchRanking: searchRanking, layout: layout, grouping: grouping, sort: sort,
            enrichmentGeneration: enrichmentGeneration, licenseStatus: licenseStatus
        )
        return cache.visibleItems
    }

    func showsSeveralReactions(
        contents: HistoryContents,
        section: HistorySection,
        searchText: String,
        searchRanking: QueryRanking = .newestFirst,
        layout: HistoryLayout,
        grouping: HistoryGrouping,
        sort: HistorySort,
        enrichmentGeneration: Int = 0,
        licenseStatus: LicenseStatus = .openSource
    ) -> Bool {
        _ = ensureCache(
            contents: contents, section: section, searchText: searchText,
            searchRanking: searchRanking, layout: layout, grouping: grouping, sort: sort,
            enrichmentGeneration: enrichmentGeneration, licenseStatus: licenseStatus
        )
        return cache.showsSeveralReactions
    }

    func visibleGroups(
        contents: HistoryContents,
        section: HistorySection,
        searchText: String,
        searchRanking: QueryRanking = .newestFirst,
        layout: HistoryLayout,
        grouping: HistoryGrouping,
        sort: HistorySort,
        enrichmentGeneration: Int = 0,
        licenseStatus: LicenseStatus = .openSource,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [HistoryGroup] {
        let key = ensureCache(
            contents: contents, section: section, searchText: searchText,
            searchRanking: searchRanking, layout: layout, grouping: grouping, sort: sort,
            enrichmentGeneration: enrichmentGeneration, licenseStatus: licenseStatus
        )
        let groupsKey = QueryCache.GroupsKey(
            queryKey: key,
            dayStart: calendar.startOfDay(for: now),
            calendarIdentifier: calendar.identifier,
            timeZoneIdentifier: calendar.timeZone.identifier,
            localeIdentifier: calendar.locale?.identifier,
            firstWeekday: calendar.firstWeekday,
            minimumDaysInFirstWeek: calendar.minimumDaysInFirstWeek
        )
        if cache.groupsKey == groupsKey {
            return cache.visibleGroups
        }
        let groups: [HistoryGroup]
        if preservesRelevanceOrder(for: key) {
            groups = cache.matchingItems.isEmpty
                ? []
                : [HistoryGroup(id: "relevance", title: "Best Matches", items: cache.matchingItems)]
        } else if !key.grouping.isByTime, let cachedOriginGroups = cache.originGroups {
            groups = cachedOriginGroups
        } else {
            groups = key.grouping.groups(
                of: cache.matchingItems, sessions: contents.index.sessionsByID, now: now, calendar: calendar
            )
            if !key.grouping.isByTime {
                cache.originGroups = groups
            }
        }
        cache.groupsKey = groupsKey
        cache.visibleGroups = groups
        return groups
    }

    func searchableText(of item: Item, contents: HistoryContents) -> String {
        contents.index.searchableTextByID[item.id] ?? HistoryIndex.searchableText(of: item)
    }

    private func preservesRelevanceOrder(for key: QueryCache.Key) -> Bool {
        key.layout == .grid
            && key.searchRanking == .relevance
            && !key.searchText.split(whereSeparator: \.isWhitespace).isEmpty
    }

    private func ensureCache(
        contents: HistoryContents,
        section: HistorySection,
        searchText: String,
        searchRanking: QueryRanking,
        layout: HistoryLayout,
        grouping: HistoryGrouping,
        sort: HistorySort,
        enrichmentGeneration: Int,
        licenseStatus: LicenseStatus
    ) -> QueryCache.Key {
        let key = QueryCache.Key(
            generation: contents.generation,
            enrichmentGeneration: enrichmentGeneration,
            licenseStatus: licenseStatus,
            section: section,
            searchText: searchText,
            searchRanking: searchRanking,
            layout: layout,
            grouping: grouping,
            sort: sort,
            reactionIDs: contents.reactions.map(\.id),
            groups: contents.catalog.groups
        )
        guard cache.key != key else { return key }

        let index = contents.index
        let words = key.searchText.split(whereSeparator: \.isWhitespace).map(String.init)
        let matching: [Item]
        if words.isEmpty {
            matching = index.items(in: key.section, groups: key.groups)
        } else {
            var sectionQuery = ItemQuery(words: words)
            switch key.section {
            case .all:
                break
            case .products:
                sectionQuery.productsOnly = true
            case .reaction(let identifier):
                sectionQuery.reactionIdentifier = identifier
            case .group(let identifier):
                let members = key.groups.first { $0.id == identifier }?.members ?? []
                sectionQuery.reactionIdentifiers = Set(members)
            case .kind(let kind):
                sectionQuery.kind = kind
            case .site(let site):
                sectionQuery.site = site
            }
            let searchIndex: SearchIndex
            if cachedSearchIndexGeneration == contents.generation, let existing = cachedSearchIndex {
                searchIndex = existing
            } else {
                let built = SearchIndex(
                    items: index.items,
                    fileSizes: contents.fileSizes,
                    rawTextByID: index.searchableTextByID,
                    foldedTextByID: index.foldedSearchableTextByID
                )
                cachedSearchIndexGeneration = contents.generation
                cachedSearchIndex = built
                searchIndex = built
            }
            let result = QueryService(store: contents.store, enrichment: enrichment).execute(
                sectionQuery,
                among: index.items,
                externalReactionIDs: index.externalReactionIDs,
                fileSizes: contents.fileSizes,
                prefoldedSearchTextByID: index.foldedSearchableTextByID,
                rawSearchTextByID: index.searchableTextByID,
                searchIndex: searchIndex,
                ranking: key.searchRanking
            )
            matching = result.matches.map(\.item)
        }

        let visible: [Item]
        let originGroups: [HistoryGroup]?
        switch key.layout {
        case .grid:
            if key.searchRanking == .relevance && !words.isEmpty {
                visible = matching
                originGroups = nil
            } else if key.grouping.isByTime {
                visible = matching
                originGroups = nil
            } else {
                let groups = key.grouping.groups(of: matching, sessions: index.sessionsByID)
                originGroups = groups
                visible = groups.flatMap(\.items)
            }
        case .list:
            originGroups = nil
            visible = sorted(matching, contents: contents, sort: key.sort)
        }

        let several: Bool
        if let first = visible.first?.reactionIdentifier {
            several = visible.contains { $0.reactionIdentifier != first }
        } else {
            several = false
        }

        cache.key = key
        cache.matchingItems = matching
        cache.visibleItems = visible
        cache.originGroups = originGroups
        cache.showsSeveralReactions = several
        cache.groupsKey = nil
        cache.visibleGroups = []
        return key
    }

    /// Items, given newest first, in the list's order. Items that are equal in the
    /// column sorted by stay newest first, and those with nothing in it come last
    /// whichever way the column is sorted.
    private func sorted(_ items: [Item], contents: HistoryContents, sort: HistorySort) -> [Item] {
        switch sort.column {
        case .title:
            return ordered(items, ascending: sort.isAscending, by: Self.compareText) {
                contents.index.titlesByID[$0.id] ?? ItemFormatter.title(of: $0)
            }
        case .price:
            return ordered(items, ascending: sort.isAscending, tieBreakNewestFirst: true, by: Self.compare) {
                $0.provenance.product?.priceAmount
            }
        case .reaction:
            // In the order of the button, which is the order the sidebar lists them in.
            let orderByReaction = Dictionary(
                contents.reactions.enumerated().map { ($0.element.id, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )
            return ordered(items, ascending: sort.isAscending, by: Self.compare) { orderByReaction[$0.reactionIdentifier] }
        case .kind:
            let orderByKind = Dictionary(
                uniqueKeysWithValues: ItemKind.allCases.enumerated().map { ($0.element, $0.offset) }
            )
            return ordered(items, ascending: sort.isAscending, by: Self.compare) { orderByKind[ItemFormatter.kind(of: $0)] }
        case .site:
            return ordered(items, ascending: sort.isAscending, by: Self.compareText) { HistoryGrouping.site(of: $0) }
        case .application:
            return ordered(items, ascending: sort.isAscending, by: Self.compareText) { HistoryGrouping.application(of: $0) }
        case .date:
            return sort.isAscending ? items.reversed() : items
        case .size:
            return ordered(items, ascending: sort.isAscending, by: Self.compare) { contents.byteCount(of: $0) }
        }
    }

    private static func compare<Value: Comparable>(_ one: Value, _ other: Value) -> ComparisonResult {
        one < other ? .orderedAscending : one > other ? .orderedDescending : .orderedSame
    }

    /// Text as the Finder orders it: without regard to case, and a 2 before a 10.
    private static func compareText(_ one: String, _ other: String) -> ComparisonResult {
        one.localizedStandardCompare(other)
    }

    /// Items in the order of a value each has or lacks, the way the list is sorted.
    private func ordered<Value>(
        _ items: [Item],
        ascending isAscending: Bool,
        tieBreakNewestFirst: Bool = false,
        by compare: (Value, Value) -> ComparisonResult,
        _ value: (Item) -> Value?
    ) -> [Item] {
        let ascending: ComparisonResult = isAscending ? .orderedAscending : .orderedDescending
        return items.enumerated().map { (place: $0.offset, item: $0.element, value: value($0.element)) }
            .sorted { one, other in
                switch (one.value, other.value) {
                case (nil, nil):
                    if tieBreakNewestFirst && one.item.captureDate != other.item.captureDate {
                        return one.item.captureDate > other.item.captureDate
                    }
                    return one.place < other.place
                case (nil, _): return false
                case (_, nil): return true
                case (let left?, let right?):
                    let result = compare(left, right)
                    if result == .orderedSame {
                        if tieBreakNewestFirst && one.item.captureDate != other.item.captureDate {
                            return one.item.captureDate > other.item.captureDate
                        }
                        return one.place < other.place
                    }
                    return result == ascending
                }
            }
            .map(\.item)
    }
}
