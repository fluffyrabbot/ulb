// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

struct HistoryQuery {
    struct Input: Sendable {
        let sessionID: UUID
        let generation: Int
        let index: HistoryIndex
        let store: ItemStore
        let fileSizes: [Item.ID: Int]
        let reactions: [Reaction]
        let groups: [ReactionGroup]
        let savedSmartSearches: [SavedSmartSearch]
        let rediscoverItemIDs: [Item.ID]
        let pendingMediaItemIDs: Set<Item.ID>
        let section: HistorySection
        let searchText: String
        let visualFilter: VisualFilter?
        let entityFilter: EntityFilter?
        let searchRanking: QueryRanking
        let layout: HistoryLayout
        let grouping: HistoryGrouping
        let sort: HistorySort
        let listSortOverridesRelevance: Bool
        let enrichmentGeneration: Int
        /// The moment the items are gathered against, as "Today" or "This Week".
        let now: Date
        let calendar: Calendar

        init(
            sessionID: UUID,
            generation: Int,
            index: HistoryIndex,
            store: ItemStore,
            fileSizes: [Item.ID: Int],
            reactions: [Reaction],
            groups: [ReactionGroup],
            savedSmartSearches: [SavedSmartSearch] = [],
            rediscoverItemIDs: [Item.ID] = [],
            pendingMediaItemIDs: Set<Item.ID> = [],
            section: HistorySection,
            searchText: String,
            visualFilter: VisualFilter? = nil,
            entityFilter: EntityFilter? = nil,
            searchRanking: QueryRanking,
            layout: HistoryLayout,
            grouping: HistoryGrouping,
            sort: HistorySort,
            listSortOverridesRelevance: Bool = false,
            enrichmentGeneration: Int,
            now: Date,
            calendar: Calendar
        ) {
            self.sessionID = sessionID
            self.generation = generation
            self.index = index
            self.store = store
            self.fileSizes = fileSizes
            self.reactions = reactions
            self.groups = groups
            self.savedSmartSearches = savedSmartSearches
            self.rediscoverItemIDs = rediscoverItemIDs
            self.pendingMediaItemIDs = pendingMediaItemIDs
            self.section = section
            self.searchText = searchText
            self.visualFilter = visualFilter?.isEmpty == false ? visualFilter : nil
            self.entityFilter = entityFilter?.isEmpty == false ? entityFilter : nil
            self.searchRanking = searchRanking
            self.layout = layout
            self.grouping = grouping
            self.sort = sort
            self.listSortOverridesRelevance = listSortOverridesRelevance
            self.enrichmentGeneration = enrichmentGeneration
            self.now = now
            self.calendar = calendar
        }
    }

    struct Output: Sendable {
        let layout: HistoryLayout
        let grouping: HistoryGrouping

        static let empty = Output(
            layout: .grid, grouping: .day,
            items: [], stacksByCoverID: [:], coverByMemberID: [:], matchesByID: [:], groups: [], ids: [], indexByID: [:],
            groupRanges: [], smartSearchCounts: [:], hasProducts: false, showsSeveralReactions: false, isOrderedByRelevance: false
        )
        /// What each cell shows, in the order shown: one item for each subject among those
        /// the section and the search give.
        let items: [Item]
        /// Every cell that stands for more than one item, by the item it shows.
        let stacksByCoverID: [Item.ID: SubjectStack]
        /// Reverse index from every stacked member item ID to its visible stack cover ID.
        let coverByMemberID: [Item.ID: Item.ID]
        /// Match reasons and centered excerpts for the active search query, keyed by visible item ID.
        let matchesByID: [Item.ID: SearchMatchDetail]
        let groups: [HistoryGroup]
        let ids: [Item.ID]
        let indexByID: [Item.ID: Int]
        let groupRanges: [Range<Int>]
        /// Subject counts for each configured saved smart search, computed off-main alongside the query.
        let smartSearchCounts: [UUID: Int]
        let hasProducts: Bool
        let showsSeveralReactions: Bool
        let isOrderedByRelevance: Bool
    }

    private struct Key: Equatable {
        let sessionID: UUID
        let generation: Int
        let enrichmentGeneration: Int
        let section: HistorySection
        let searchText: String
        let visualFilter: VisualFilter?
        let entityFilter: EntityFilter?
        let searchRanking: QueryRanking
        let layout: HistoryLayout
        let grouping: HistoryGrouping
        let sort: HistorySort
        let listSortOverridesRelevance: Bool
        let reactionIDs: [ReactionID]
        let groups: [ReactionGroup]
        let savedSmartSearches: [SavedSmartSearch]
        let rediscoverItemIDs: [Item.ID]
        let pendingMediaItemIDs: Set<Item.ID>
        let day: Date
        let calendar: Calendar
    }

    private struct SmartSearchCountsKey: Equatable {
        let sessionID: UUID
        let generation: Int
        let enrichmentGeneration: Int
        let reactionIDs: [ReactionID]
        let groups: [ReactionGroup]
        let savedSmartSearches: [SavedSmartSearch]
        let day: Date
        let calendar: Calendar
    }

    private let enrichment: any EnrichmentReading
    private let semantic: any SemanticScoring
    private let entities: any EntityProviding
    private var key: Key?
    private var output = Output.empty
    private var searchSnapshot: StoreSnapshot?
    private var searchGeneration: Int?
    private var searchSessionID: UUID?
    private var smartSearchCountsKey: SmartSearchCountsKey?
    private var cachedSmartSearchCounts: [UUID: Int] = [:]

    init(
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        semantic: any SemanticScoring = NoOpSemanticScorer(),
        entities: any EntityProviding = NoOpEntityProvider()
    ) {
        self.enrichment = enrichment
        self.semantic = semantic
        self.entities = entities
    }

    mutating func evaluate(_ input: Input) -> Output {
        let now = input.now
        let calendar = input.calendar
        let key = Key(
            sessionID: input.sessionID, generation: input.generation, enrichmentGeneration: input.enrichmentGeneration,
            section: input.section, searchText: input.searchText, visualFilter: input.visualFilter,
            entityFilter: input.entityFilter,
            searchRanking: input.searchRanking, layout: input.layout,
            grouping: input.grouping, sort: input.sort, listSortOverridesRelevance: input.listSortOverridesRelevance,
            reactionIDs: input.reactions.map(\.id), groups: input.groups,
            savedSmartSearches: input.savedSmartSearches,
            rediscoverItemIDs: input.rediscoverItemIDs,
            pendingMediaItemIDs: input.pendingMediaItemIDs,
            day: calendar.startOfDay(for: now), calendar: calendar
        )
        guard self.key != key else { return output }
        let index = input.index
        if searchSessionID != input.sessionID {
            searchSnapshot = nil
        } else if searchGeneration != input.generation, let snapshot = searchSnapshot,
                  snapshot.items != index.items
                    || snapshot.fileSizes != input.fileSizes
                    || snapshot.rawSearchTextByID != index.searchableTextByID
                    || snapshot.foldedSearchTextByID != index.foldedSearchableTextByID
                    || Set(snapshot.reactions.filter(\.isExternal).map(\.id)) != index.externalReactionIDs {
            searchSnapshot = nil
        }
        searchGeneration = input.generation
        searchSessionID = input.sessionID
        let words = input.searchText.split(whereSeparator: \.isWhitespace).map(String.init)
        let queryService = QueryService(store: input.store, enrichment: enrichment, semantic: semantic, entities: entities)

        func resolvedSnapshot() -> StoreSnapshot {
            if let existing = searchSnapshot { return existing }
            let created = StoreSnapshot(
                reactions: input.reactions, groups: input.groups, items: index.items,
                fileSizes: input.fileSizes, rawSearchTextByID: index.searchableTextByID,
                foldedSearchTextByID: index.foldedSearchableTextByID, bodyStore: input.store
            )
            searchSnapshot = created
            return created
        }

        let matching: [Item]
        var rawMatchesByID: [Item.ID: SearchMatchDetail] = [:]
        let effectiveRanking: QueryRanking
        let hasEffectiveWords: Bool
        if case .rediscover = input.section {
            let deckItems = input.rediscoverItemIDs.compactMap { index.itemsByID[$0] }
            if words.isEmpty && (input.visualFilter?.isEmpty ?? true) && (input.entityFilter?.isEmpty ?? true) {
                matching = deckItems
                effectiveRanking = input.searchRanking
                hasEffectiveWords = false
            } else {
                let query = ItemQuery(words: words, visualFilter: input.visualFilter, entityFilter: input.entityFilter)
                effectiveRanking = input.searchRanking
                hasEffectiveWords = !words.isEmpty
                let queryResult = queryService.execute(query, in: resolvedSnapshot(), ranking: effectiveRanking)
                let matchedIDs = Set(queryResult.matches.map(\.item.id))
                matching = deckItems.filter { matchedIDs.contains($0.id) }
                if hasEffectiveWords {
                    rawMatchesByID.reserveCapacity(queryResult.matches.count)
                    for match in queryResult.matches where matchedIDs.contains(match.item.id) {
                        rawMatchesByID[match.item.id] = SearchMatchDetail(from: match)
                    }
                }
            }
        } else if case .smartSearch(let smartSearchID) = input.section {
            if let saved = input.savedSmartSearches.first(where: { $0.id == smartSearchID }) {
                var query = saved.makeItemQuery(additionalWords: words, now: now, calendar: calendar)
                query.visualFilter = Self.mergedVisualFilter(base: query.visualFilter, overlay: input.visualFilter)
                query.entityFilter = Self.mergedEntityFilter(base: query.entityFilter, overlay: input.entityFilter)
                hasEffectiveWords = !query.words.isEmpty
                effectiveRanking = words.isEmpty ? saved.ranking : input.searchRanking
                let queryResult = queryService.execute(query, in: resolvedSnapshot(), ranking: effectiveRanking)
                matching = queryResult.matches.map(\.item)
                if hasEffectiveWords {
                    rawMatchesByID.reserveCapacity(queryResult.matches.count)
                    for match in queryResult.matches {
                        rawMatchesByID[match.item.id] = SearchMatchDetail(from: match)
                    }
                }
            } else {
                matching = []
                effectiveRanking = input.searchRanking
                hasEffectiveWords = !words.isEmpty
            }
        } else if words.isEmpty && (input.visualFilter?.isEmpty ?? true) && (input.entityFilter?.isEmpty ?? true) {
            matching = index.items(
                in: input.section, groups: input.groups, pendingMediaItemIDs: input.pendingMediaItemIDs
            )
            effectiveRanking = input.searchRanking
            hasEffectiveWords = false
        } else {
            var query = ItemQuery(words: words, visualFilter: input.visualFilter, entityFilter: input.entityFilter)
            switch input.section {
            case .all, .incomplete: break
            case .products: query.productsOnly = true
            case .reaction(let id): query.reactionIdentifier = id
            case .group(let id): query.reactionIdentifiers = Set(input.groups.first { $0.id == id }?.members ?? [])
            case .kind(let kind): query.kind = kind
            case .site(let site): query.site = site
            case .smartSearch, .rediscover: break
            }
            effectiveRanking = input.searchRanking
            hasEffectiveWords = !words.isEmpty
            let queryResult = queryService.execute(query, in: resolvedSnapshot(), ranking: effectiveRanking)
            let filteredMatches: [QueryMatch]
            if case .incomplete = input.section {
                filteredMatches = queryResult.matches.filter {
                    $0.item.hasIncompleteMedia || input.pendingMediaItemIDs.contains($0.item.id)
                }
            } else {
                filteredMatches = queryResult.matches
            }
            matching = filteredMatches.map(\.item)
            if hasEffectiveWords {
                rawMatchesByID.reserveCapacity(filteredMatches.count)
                for match in filteredMatches {
                    rawMatchesByID[match.item.id] = SearchMatchDetail(from: match)
                }
            }
        }

        let countsKey = SmartSearchCountsKey(
            sessionID: input.sessionID,
            generation: input.generation,
            enrichmentGeneration: input.enrichmentGeneration,
            reactionIDs: key.reactionIDs,
            groups: input.groups,
            savedSmartSearches: input.savedSmartSearches,
            day: key.day,
            calendar: calendar
        )
        let smartSearchCounts: [UUID: Int]
        if smartSearchCountsKey == countsKey {
            smartSearchCounts = cachedSmartSearchCounts
        } else if input.savedSmartSearches.isEmpty {
            smartSearchCounts = [:]
            smartSearchCountsKey = countsKey
            cachedSmartSearchCounts = [:]
        } else {
            let snapshot = resolvedSnapshot()
            var computed: [UUID: Int] = [:]
            computed.reserveCapacity(input.savedSmartSearches.count)
            for saved in input.savedSmartSearches {
                let savedQuery = saved.makeItemQuery(now: now, calendar: calendar)
                let savedItems = queryService.items(matching: savedQuery, in: snapshot)
                var subjects: Set<SubjectKey> = []
                subjects.reserveCapacity(savedItems.count)
                for item in savedItems {
                    subjects.insert(index.subjectKey(of: item))
                }
                computed[saved.id] = subjects.count
            }
            smartSearchCounts = computed
            smartSearchCountsKey = countsKey
            cachedSmartSearchCounts = computed
        }

        // Every save of one subject is one cell, placed where the subject first comes.
        let (covers, stacksByCoverID) = SubjectStack.cells(of: matching, subjectKey: index.subjectKey(of:))
        var coverByMemberID: [Item.ID: Item.ID] = [:]
        for (coverID, stack) in stacksByCoverID {
            for member in stack.items {
                coverByMemberID[member.id] = coverID
            }
        }
        var matchesByID: [Item.ID: SearchMatchDetail] = [:]
        if !rawMatchesByID.isEmpty {
            matchesByID.reserveCapacity(covers.count)
            for cover in covers {
                if let stack = stacksByCoverID[cover.id] {
                    var combined: SearchMatchDetail?
                    for member in stack.items {
                        if let detail = rawMatchesByID[member.id] {
                            combined = combined.map { $0.merged(with: detail) } ?? detail
                        }
                    }
                    if let combined { matchesByID[cover.id] = combined }
                } else if let detail = rawMatchesByID[cover.id] {
                    matchesByID[cover.id] = detail
                }
            }
        }
        let groups: [HistoryGroup]
        let items: [Item]
        let isOrderedByRelevance: Bool
        if case .rediscover = input.section {
            groups = (input.layout == .list || covers.isEmpty)
                ? []
                : [HistoryGroup(id: "rediscover", title: String(localized: "Rediscover", bundle: .module), items: covers)]
            items = covers
            isOrderedByRelevance = false
        } else if input.layout == .list {
            groups = []
            if effectiveRanking == .relevance && hasEffectiveWords && !input.listSortOverridesRelevance {
                items = covers
                isOrderedByRelevance = true
            } else {
                items = sorted(covers, contents: input, sort: input.sort)
                isOrderedByRelevance = false
            }
        } else if effectiveRanking == .relevance && hasEffectiveWords {
            groups = covers.isEmpty ? [] : [HistoryGroup(id: "relevance", title: String(localized: "Best Matches", bundle: .module), items: covers)]
            items = covers
            isOrderedByRelevance = true
        } else {
            groups = input.grouping.groups(of: covers, sessions: index.sessionsByID, now: now, calendar: calendar)
            items = groups.flatMap(\.items)
            isOrderedByRelevance = false
        }
        var end = 0
        let ranges = groups.map { group in
            let start = end
            end += group.items.count
            return start..<end
        }
        let ids = items.map(\.id)
        let firstReaction = matching.first?.reactionIdentifier
        output = Output(
            layout: input.layout, grouping: input.grouping,
            items: items, stacksByCoverID: stacksByCoverID, coverByMemberID: coverByMemberID, matchesByID: matchesByID,
            groups: groups, ids: ids,
            indexByID: Dictionary(ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first }),
            groupRanges: ranges, smartSearchCounts: smartSearchCounts, hasProducts: items.contains(where: \.isProduct),
            showsSeveralReactions: matching.contains { $0.reactionIdentifier != firstReaction },
            isOrderedByRelevance: isOrderedByRelevance
        )
        self.key = key
        return output
    }

    /// Items, given newest first, in the list's order. Items that are equal in the
    /// column sorted by stay newest first, and those with nothing in it come last
    /// whichever way the column is sorted.
    private func sorted(_ items: [Item], contents: Input, sort: HistorySort) -> [Item] {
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
            return ordered(items, ascending: sort.isAscending, by: Self.compare) { contents.fileSizes[$0.id] }
        }
    }

    private static func mergedVisualFilter(base: VisualFilter?, overlay: VisualFilter?) -> VisualFilter? {
        let left = base?.isEmpty == false ? base : nil
        let right = overlay?.isEmpty == false ? overlay : nil
        switch (left, right) {
        case (nil, nil): return nil
        case (let first?, nil): return first
        case (nil, let second?): return second
        case (let first?, let second?):
            func maxOptional(_ lhs: Int?, _ rhs: Int?) -> Int? {
                switch (lhs, rhs) {
                case (nil, nil): nil
                case (let a?, nil): a
                case (nil, let b?): b
                case (let a?, let b?): max(a, b)
                }
            }
            let combined = VisualFilter(
                targetColorHex: second.targetColorHex ?? first.targetColorHex,
                maximumColorDistance: second.targetColorHex != nil ? second.maximumColorDistance : first.maximumColorDistance,
                sceneLabel: second.sceneLabel ?? first.sceneLabel,
                aspectRatio: second.aspectRatio ?? first.aspectRatio,
                minimumPixelWidth: maxOptional(first.minimumPixelWidth, second.minimumPixelWidth),
                minimumPixelHeight: maxOptional(first.minimumPixelHeight, second.minimumPixelHeight)
            )
            return combined.isEmpty ? nil : combined
        }
    }

    private static func mergedEntityFilter(base: EntityFilter?, overlay: EntityFilter?) -> EntityFilter? {
        let left = base?.isEmpty == false ? base : nil
        let right = overlay?.isEmpty == false ? overlay : nil
        switch (left, right) {
        case (nil, nil): return nil
        case (let first?, nil): return first
        case (nil, let second?): return second
        case (let first?, let second?):
            let combined = EntityFilter(
                kind: second.kind ?? first.kind,
                value: second.value ?? first.value
            )
            return combined.isEmpty ? nil : combined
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

actor HistoryQueryWorker {
    private var query: HistoryQuery

    init(
        enrichment: any EnrichmentReading,
        semantic: any SemanticScoring = NoOpSemanticScorer(),
        entities: any EntityProviding = NoOpEntityProvider()
    ) {
        query = HistoryQuery(enrichment: enrichment, semantic: semantic, entities: entities)
    }

    func evaluate(_ input: HistoryQuery.Input) -> HistoryQuery.Output? {
        guard !Task.isCancelled else { return nil }
        return query.evaluate(input)
    }
}
