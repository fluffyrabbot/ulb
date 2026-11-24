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
            let section: HistorySection
            let searchText: String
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
        var showsSeveralReactions = false
        var groupsKey: GroupsKey?
        var visibleGroups: [HistoryGroup] = []
    }

    private var cache = QueryCache()

    func invalidate() {
        cache = QueryCache()
    }

    func visibleItems(
        contents: HistoryContents,
        section: HistorySection,
        searchText: String,
        layout: HistoryLayout,
        grouping: HistoryGrouping,
        sort: HistorySort
    ) -> [Item] {
        _ = ensureCache(
            contents: contents, section: section, searchText: searchText,
            layout: layout, grouping: grouping, sort: sort
        )
        return cache.visibleItems
    }

    func showsSeveralReactions(
        contents: HistoryContents,
        section: HistorySection,
        searchText: String,
        layout: HistoryLayout,
        grouping: HistoryGrouping,
        sort: HistorySort
    ) -> Bool {
        _ = ensureCache(
            contents: contents, section: section, searchText: searchText,
            layout: layout, grouping: grouping, sort: sort
        )
        return cache.showsSeveralReactions
    }

    func visibleGroups(
        contents: HistoryContents,
        section: HistorySection,
        searchText: String,
        layout: HistoryLayout,
        grouping: HistoryGrouping,
        sort: HistorySort,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [HistoryGroup] {
        let key = ensureCache(
            contents: contents, section: section, searchText: searchText,
            layout: layout, grouping: grouping, sort: sort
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
        let groups = key.grouping.groups(
            of: cache.matchingItems, sessions: contents.index.sessionsByID, now: now, calendar: calendar
        )
        cache.groupsKey = groupsKey
        cache.visibleGroups = groups
        return groups
    }

    func searchableText(of item: Item, contents: HistoryContents) -> String {
        contents.index.searchableTextByID[item.id] ?? HistoryIndex.searchableText(of: item)
    }

    private func ensureCache(
        contents: HistoryContents,
        section: HistorySection,
        searchText: String,
        layout: HistoryLayout,
        grouping: HistoryGrouping,
        sort: HistorySort
    ) -> QueryCache.Key {
        let key = QueryCache.Key(
            generation: contents.generation,
            section: section,
            searchText: searchText,
            layout: layout,
            grouping: grouping,
            sort: sort,
            reactionIDs: contents.reactions.map(\.id),
            groups: contents.catalog.groups
        )
        guard cache.key != key else { return key }

        let index = contents.index
        let words = key.searchText.split(whereSeparator: \.isWhitespace)
        let foldedWords = words.map { HistoryIndex.foldForSearch(String($0)) }
        let inSection = index.items(in: key.section, groups: key.groups)
        let matching: [Item]
        if foldedWords.isEmpty {
            matching = inSection
        } else {
            matching = inSection.filter { item in
                let foldedText = index.foldedSearchableTextByID[item.id]
                    ?? HistoryIndex.foldForSearch(index.searchableTextByID[item.id] ?? HistoryIndex.searchableText(of: item))
                if foldedWords.allSatisfy({ foldedText.contains($0) }) {
                    return true
                }
                if case .text(let preview) = item.payload,
                   (contents.byteCount(of: item) ?? 0) > preview.utf8.count,
                   let fullText = contents.store.fullText(of: item) {
                    let combined = (index.searchableTextByID[item.id] ?? HistoryIndex.searchableText(of: item)) + "\n" + fullText
                    let fullFolded = HistoryIndex.foldForSearch(combined)
                    return foldedWords.allSatisfy { fullFolded.contains($0) }
                }
                return false
            }
        }

        let visible: [Item]
        switch key.layout {
        case .grid:
            if key.grouping.isByTime {
                visible = matching
            } else {
                visible = key.grouping.groups(of: matching, sessions: index.sessionsByID).flatMap(\.items)
            }
        case .list:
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
        _ items: [Item], ascending isAscending: Bool, by compare: (Value, Value) -> ComparisonResult, _ value: (Item) -> Value?
    ) -> [Item] {
        let ascending: ComparisonResult = isAscending ? .orderedAscending : .orderedDescending
        return items.enumerated().map { (place: $0.offset, item: $0.element, value: value($0.element)) }
            .sorted { one, other in
                switch (one.value, other.value) {
                case (nil, nil): return one.place < other.place
                case (nil, _): return false
                case (_, nil): return true
                case (let left?, let right?):
                    let result = compare(left, right)
                    return result == .orderedSame ? one.place < other.place : result == ascending
                }
            }
            .map(\.item)
    }
}
