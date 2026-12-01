// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import Observation

/// What the history holds of the store as it was last read: the items by section, and
/// each item's file size and modification date.
@MainActor
@Observable
final class HistoryContents {
    private(set) var store: ItemStore
    let catalog: ReactionCatalog

    private(set) var index: HistoryIndex = .empty
    private(set) var generation = 0
    private(set) var pdfItemCount = 0
    /// The sizes and modification dates of items' files read in the latest store snapshot.
    @ObservationIgnored private(set) var fileSizes: [Item.ID: Int] = [:]
    @ObservationIgnored private(set) var modificationDates: [Item.ID: Date] = [:]

    init(store: ItemStore, catalog: ReactionCatalog) {
        self.store = store
        self.catalog = catalog
    }

    func setStore(_ store: ItemStore) {
        self.store = store
    }

    var reactions: [Reaction] { catalog.reactions }
    var items: [Item] { index.items }
    var listedItems: [Item] { index.listedItems }
    var sites: [HistorySite] { index.sites }

    /// Whether the store holds any image, link, or PDF file that Pro search indexes.
    var hasEnrichableMedia: Bool {
        index.countsByKind[.images, default: 0] > 0
            || index.countsByKind[.links, default: 0] > 0
            || pdfItemCount > 0
    }

    nonisolated static func isPDF(_ item: Item) -> Bool {
        guard case .file(let fileName) = item.payload else { return false }
        return (fileName as NSString).pathExtension.caseInsensitiveCompare("pdf") == .orderedSame
    }

    func apply(_ snapshot: StoreSnapshot, index precomputedIndex: HistoryIndex, pdfItemCount: Int? = nil) {
        index = precomputedIndex
        self.pdfItemCount = pdfItemCount ?? (precomputedIndex.countsByKind[.files, default: 0] > 0
            ? precomputedIndex.listedItems.count(where: Self.isPDF)
            : 0)
        generation &+= 1
        fileSizes = snapshot.fileSizes
        modificationDates = snapshot.modificationDates
    }

    func applying(
        removedIDs: Set<Item.ID>,
        addedItems: [Item],
        addedFileSizes: [Item.ID: Int] = [:],
        addedModificationDates: [Item.ID: Date] = [:]
    ) {
        for id in removedIDs {
            fileSizes.removeValue(forKey: id)
            modificationDates.removeValue(forKey: id)
        }
        for (id, size) in addedFileSizes {
            fileSizes[id] = size
        }
        for (id, date) in addedModificationDates {
            modificationDates[id] = date
        }

        let previousIndex = index
        let externalIDs = previousIndex.externalReactionIDs.union(catalog.externalReactions.map(\.id))
        let update = previousIndex.applying(
            removedIDs: removedIDs,
            addedItems: addedItems,
            externalReactionIDs: externalIDs
        )
        index = update.index
        if update.usedIncrementalMediaCounts {
            pdfItemCount = max(0, pdfItemCount + update.pdfListedDelta)
        } else {
            pdfItemCount = index.countsByKind[.files, default: 0] > 0
                ? index.listedItems.count(where: Self.isPDF)
                : 0
        }
        generation &+= 1
    }

    func byteCount(of item: Item) -> Int? {
        fileSizes[item.id]
    }

    func modificationDate(of item: Item) -> Date? {
        modificationDates[item.id]
    }

    func openableURL(of item: Item) -> URL {
        if case .link(let url) = item.payload { return url }
        return store.fileURL(of: item)
    }

    func isRecord(_ item: Item) -> Bool {
        catalog.reaction(item.reactionIdentifier)?.isExternal == true
    }

    func reaction(of item: Item) -> Reaction? {
        catalog.reaction(item.reactionIdentifier)
    }
}

private extension HistoryIndex {
    struct IncrementalUpdate {
        let index: HistoryIndex
        let usedIncrementalMediaCounts: Bool
        let pdfListedDelta: Int
    }

    init(
        items: [Item],
        externalReactionIDs: Set<ReactionID>,
        listedItems: [Item],
        itemsByID: [Item.ID: Item],
        countsByReaction: [ReactionID: Int],
        countsByKind: [ItemKind: Int],
        productCount: Int,
        sites: [HistorySite],
        siteCounts: [String: Int],
        sessionsByID: [Item.ID: DateInterval],
        searchableTextByID: [Item.ID: String],
        foldedSearchableTextByID: [Item.ID: String],
        titlesByID: [Item.ID: String]
    ) {
        self.items = items
        self.externalReactionIDs = externalReactionIDs
        self.listedItems = listedItems
        self.itemsByID = itemsByID
        self.countsByReaction = countsByReaction
        self.countsByKind = countsByKind
        self.productCount = productCount
        self.sites = sites
        self.siteCounts = siteCounts
        self.sessionsByID = sessionsByID
        self.searchableTextByID = searchableTextByID
        self.foldedSearchableTextByID = foldedSearchableTextByID
        self.titlesByID = titlesByID
    }

    private static func mergeDescending(
        existing: [Item],
        replacing replacedIDs: Set<Item.ID>,
        inserting sortedAdded: [Item],
        movedDates: Set<Date>
    ) -> (items: [Item], existingWasDescending: Bool, hasArchiveImportAtMovedDate: Bool) {
        var merged: [Item] = []
        merged.reserveCapacity(max(0, existing.count - replacedIDs.count) + sortedAdded.count)
        var existingWasDescending = true
        var previousExisting: Item?
        var addedCursor = 0
        var hasArchiveImportAtMovedDate = false

        for item in existing where !replacedIDs.contains(item.id) {
            if let previousExisting, (previousExisting.captureDate, previousExisting.id) < (item.captureDate, item.id) {
                existingWasDescending = false
            }
            previousExisting = item
            if item.provenance.method == .archiveImport && movedDates.contains(item.captureDate) {
                hasArchiveImportAtMovedDate = true
            }
            while addedCursor < sortedAdded.count,
                  (sortedAdded[addedCursor].captureDate, sortedAdded[addedCursor].id) > (item.captureDate, item.id) {
                merged.append(sortedAdded[addedCursor])
                addedCursor += 1
            }
            merged.append(item)
        }
        while addedCursor < sortedAdded.count {
            merged.append(sortedAdded[addedCursor])
            addedCursor += 1
        }
        if !existingWasDescending {
            merged.sort { ($0.captureDate, $0.id) > ($1.captureDate, $1.id) }
        }
        return (merged, existingWasDescending, hasArchiveImportAtMovedDate)
    }

    func applying(
        removedIDs: Set<Item.ID>,
        addedItems: [Item],
        externalReactionIDs nextExternalIDs: Set<ReactionID>
    ) -> IncrementalUpdate {
        let replacedIDs = removedIDs.union(addedItems.map(\.id))
        let sortedAdded = addedItems.sorted { ($0.captureDate, $0.id) > ($1.captureDate, $1.id) }
        let movedDates = Set(sortedAdded.map(\.captureDate))
        let mergedAll = Self.mergeDescending(
            existing: items,
            replacing: replacedIDs,
            inserting: sortedAdded,
            movedDates: movedDates
        )
        let nextItems = mergedAll.items
        let existingIsDescending = mergedAll.existingWasDescending
        let hasArchiveImportAtMovedDate = mergedAll.hasArchiveImportAtMovedDate

        var byID = itemsByID
        var reactionCounts = countsByReaction
        var searchable = searchableTextByID
        var foldedSearchable = foldedSearchableTextByID
        var titles = titlesByID

        var removedItems: [Item] = []
        removedItems.reserveCapacity(replacedIDs.count)
        for id in replacedIDs {
            if let removed = byID.removeValue(forKey: id) {
                removedItems.append(removed)
                let remaining = (reactionCounts[removed.reactionIdentifier] ?? 0) - 1
                if remaining > 0 {
                    reactionCounts[removed.reactionIdentifier] = remaining
                } else {
                    reactionCounts.removeValue(forKey: removed.reactionIdentifier)
                }
                searchable.removeValue(forKey: id)
                foldedSearchable.removeValue(forKey: id)
                titles.removeValue(forKey: id)
            }
        }
        for item in sortedAdded {
            reactionCounts[item.reactionIdentifier, default: 0] += 1
            if byID[item.id] == nil {
                byID[item.id] = item
                let raw = Self.searchableText(of: item)
                searchable[item.id] = raw
                foldedSearchable[item.id] = Self.foldForSearch(raw)
                titles[item.id] = History.title(of: item)
            }
        }

        let externalUnchanged = nextExternalIDs == externalReactionIDs
        let touchesExternalRecord = removedItems.contains { $0.provenance.externalReaction != nil }
            || sortedAdded.contains { $0.provenance.externalReaction != nil }

        let nextListed: [Item]
        var nextKindCounts: [ItemKind: Int]
        var nextProductCount: Int
        var nextSiteCounts: [String: Int]
        let usedIncrementalMediaCounts: Bool
        var pdfListedDelta = 0

        if externalUnchanged && !touchesExternalRecord {
            usedIncrementalMediaCounts = true
            nextListed = Self.mergeDescending(
                existing: listedItems,
                replacing: replacedIDs,
                inserting: sortedAdded,
                movedDates: []
            ).items

            nextKindCounts = countsByKind
            nextProductCount = productCount
            nextSiteCounts = siteCounts
            for removed in removedItems {
                let kind = History.kind(of: removed)
                let remainingKind = (nextKindCounts[kind] ?? 0) - 1
                if remainingKind > 0 {
                    nextKindCounts[kind] = remainingKind
                } else {
                    nextKindCounts.removeValue(forKey: kind)
                }
                if removed.isProduct { nextProductCount = max(0, nextProductCount - 1) }
                if let site = HistoryGrouping.site(of: removed) {
                    let remainingSite = (nextSiteCounts[site] ?? 0) - 1
                    if remainingSite > 0 {
                        nextSiteCounts[site] = remainingSite
                    } else {
                        nextSiteCounts.removeValue(forKey: site)
                    }
                }
                if HistoryContents.isPDF(removed) { pdfListedDelta -= 1 }
            }
            for added in sortedAdded {
                nextKindCounts[History.kind(of: added), default: 0] += 1
                if added.isProduct { nextProductCount += 1 }
                if let site = HistoryGrouping.site(of: added) {
                    nextSiteCounts[site, default: 0] += 1
                }
                if HistoryContents.isPDF(added) { pdfListedDelta += 1 }
            }
        } else {
            usedIncrementalMediaCounts = false
            nextListed = ExternalReaction.withoutFiledRecords(nextItems) { nextExternalIDs.contains($0.reactionIdentifier) }
            nextKindCounts = [:]
            nextProductCount = 0
            nextSiteCounts = [:]
            for item in nextListed {
                nextKindCounts[History.kind(of: item), default: 0] += 1
                if item.isProduct { nextProductCount += 1 }
                if let site = HistoryGrouping.site(of: item) {
                    nextSiteCounts[site, default: 0] += 1
                }
            }
        }

        let nextSites: [HistorySite]
        if nextSiteCounts == siteCounts {
            nextSites = sites
        } else {
            nextSites = nextSiteCounts.map { HistorySite(name: $0.key, itemCount: $0.value) }
                .sorted { $0.itemCount != $1.itemCount ? $0.itemCount > $1.itemCount : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }

        let nextSessions: [Item.ID: DateInterval]
        if existingIsDescending,
           !hasArchiveImportAtMovedDate,
           !removedItems.isEmpty,
           removedItems.count == sortedAdded.count,
           removedItems.allSatisfy({ $0.provenance.method != .archiveImport }),
           sortedAdded.allSatisfy({ $0.provenance.method != .archiveImport }) {
            let removedSorted = removedItems.sorted { ($0.captureDate, $0.id) > ($1.captureDate, $1.id) }
            if zip(removedSorted, sortedAdded).allSatisfy({ $0.captureDate == $1.captureDate }) {
                var updatedSessions = sessionsByID
                let intervals = removedSorted.map { updatedSessions.removeValue(forKey: $0.id) }
                for (added, interval) in zip(sortedAdded, intervals) {
                    if let interval {
                        updatedSessions[added.id] = interval
                    }
                }
                nextSessions = updatedSessions
            } else {
                nextSessions = SessionClustering.sessions(ofSortedNewestFirst: nextItems)
            }
        } else if existingIsDescending {
            nextSessions = SessionClustering.sessions(ofSortedNewestFirst: nextItems)
        } else {
            nextSessions = SessionClustering.sessions(of: nextItems)
        }

        let updatedIndex = HistoryIndex(
            items: nextItems,
            externalReactionIDs: nextExternalIDs,
            listedItems: nextListed,
            itemsByID: byID,
            countsByReaction: reactionCounts,
            countsByKind: nextKindCounts,
            productCount: nextProductCount,
            sites: nextSites,
            siteCounts: nextSiteCounts,
            sessionsByID: nextSessions,
            searchableTextByID: searchable,
            foldedSearchableTextByID: foldedSearchable,
            titlesByID: titles
        )
        return IncrementalUpdate(
            index: updatedIndex,
            usedIncrementalMediaCounts: usedIncrementalMediaCounts,
            pdfListedDelta: pdfListedDelta
        )
    }
}
