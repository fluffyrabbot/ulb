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
    /// The sizes, modification dates, and cloud-evicted status read in the latest store snapshot.
    @ObservationIgnored private(set) var fileSizes: [Item.ID: Int] = [:]
    @ObservationIgnored private(set) var modificationDates: [Item.ID: Date] = [:]
    @ObservationIgnored private(set) var datalessItems: Set<Item.ID> = []
    /// Frozen mounted-root bindings captured alongside the latest snapshot so cell rendering,
    /// hover details, and destructive-mutation checks avoid reading `root-bindings.json` per item.
    @ObservationIgnored private(set) var rootAuthorizationSnapshot: RootAuthorization.Snapshot
    /// The folders of the store that could not be read when it was last read, and why.
    private(set) var unreadableFolders: [String: String] = [:]
    /// Per-root coverage statuses from the latest snapshot (primary + mounted external libraries).
    private(set) var rootCoverages: [RootCoverage] = []
    /// Item IDs that collided under canonical filename normalization in the latest snapshot.
    private(set) var ambiguousItemIDs: Set<ItemID> = []

    /// Mounted or primary roots whose latest scan was offline, denied, replaced, truncated, or failed.
    var incompleteRootCoverages: [RootCoverage] {
        rootCoverages.filter { !$0.isComplete }
    }

    init(store: ItemStore, catalog: ReactionCatalog) {
        self.store = store
        self.catalog = catalog
        self.rootAuthorizationSnapshot = store.rootAuthorizationSnapshot()
    }

    func setStore(_ store: ItemStore) {
        self.store = store
        self.rootAuthorizationSnapshot = store.rootAuthorizationSnapshot()
    }

    var mountedBindingsByID: [RootBindingID: MountedRootBinding] {
        rootAuthorizationSnapshot.bindingsByID
    }

    func capabilities(for itemID: ItemID) -> RootCapabilities {
        rootAuthorizationSnapshot.capabilities(for: itemID)
    }

    func fileURL(of item: Item) -> URL {
        store.fileURL(of: item, authSnapshot: rootAuthorizationSnapshot)
    }

    var reactions: [Reaction] { catalog.reactions }
    var items: [Item] { index.items }
    var listedItems: [Item] { index.listedItems }
    var sites: [HistorySite] { index.sites }

    /// Number of items currently stored as cloud-only placeholders (`SF_DATALESS`).
    /// Reads `generation` so SwiftUI observes snapshot updates without per-mutation tracking.
    var cloudOnlyItemCount: Int {
        _ = generation
        return datalessItems.count
    }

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

    func apply(
        _ snapshot: StoreSnapshot,
        index precomputedIndex: HistoryIndex,
        pdfItemCount: Int? = nil,
        rootAuthorizationSnapshot: RootAuthorization.Snapshot? = nil
    ) {
        index = precomputedIndex
        self.pdfItemCount = pdfItemCount ?? (precomputedIndex.countsByKind[.files, default: 0] > 0
            ? precomputedIndex.listedItems.count(where: Self.isPDF)
            : 0)
        if let rootAuthorizationSnapshot {
            self.rootAuthorizationSnapshot = rootAuthorizationSnapshot
        } else {
            self.rootAuthorizationSnapshot = store.rootAuthorizationSnapshot()
        }
        generation &+= 1
        fileSizes = snapshot.fileSizes
        modificationDates = snapshot.modificationDates
        datalessItems = snapshot.datalessItems
        if unreadableFolders != snapshot.unreadableFolders { unreadableFolders = snapshot.unreadableFolders }
        if rootCoverages != snapshot.rootCoverages { rootCoverages = snapshot.rootCoverages }
        if ambiguousItemIDs != snapshot.ambiguousItemIDs { ambiguousItemIDs = snapshot.ambiguousItemIDs }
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
            datalessItems.remove(id)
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

    func isDataless(_ item: Item) -> Bool {
        datalessItems.contains(item.id)
    }

    func openableURL(of item: Item) -> URL {
        if case .link(let url) = item.payload { return url }
        return fileURL(of: item)
    }

    func isRecord(_ item: Item) -> Bool {
        catalog.reaction(item.reactionIdentifier)?.isExternal == true
    }

    func reaction(of item: Item) -> Reaction? {
        catalog.reaction(item.reactionIdentifier)
    }
}

private extension HistoryIndex {
    /// What a file that left its place is known by where it turns up again: its name and
    /// when it was saved, which a move, a copy and a return from the Trash all keep.
    struct RemovedFile: Hashable {
        let fileName: String
        let captureDate: Date

        init(of item: Item) {
            fileName = (item.id.rawValue as NSString).lastPathComponent
            captureDate = item.captureDate
        }
    }

    struct IncrementalUpdate {
        let index: HistoryIndex
        let usedIncrementalMediaCounts: Bool
        let pdfListedDelta: Int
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
        var digests = contentDigestsByID
        var subjects = subjectKeysByID
        var offlineSnapshots = offlineSnapshotsByKey
        var removedOfflineSnapshotKeys: Set<OfflineSnapshotKey> = []
        // A file moved or copied holds what it held: its digest goes with its name and date.
        var digestsOfRemoved: [RemovedFile: ContentDigest] = [:]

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
                subjects.removeValue(forKey: id)
                if let snapshotKey = Self.offlineSnapshotKey(for: removed),
                   offlineSnapshots[snapshotKey]?.id == id
                {
                    offlineSnapshots.removeValue(forKey: snapshotKey)
                    removedOfflineSnapshotKeys.insert(snapshotKey)
                }
                if let digest = digests.removeValue(forKey: id) {
                    digestsOfRemoved[RemovedFile(of: removed)] = digest
                }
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
                let digest = digestsOfRemoved[RemovedFile(of: item)]
                digests[item.id] = digest
                subjects[item.id] = SubjectKey(of: item, contentDigest: digest)
                if let snapshotKey = Self.offlineSnapshotKey(for: item) {
                    if let existing = offlineSnapshots[snapshotKey] {
                        if (item.captureDate, item.id) > (existing.captureDate, existing.id) {
                            offlineSnapshots[snapshotKey] = item
                        }
                    } else {
                        offlineSnapshots[snapshotKey] = item
                    }
                    removedOfflineSnapshotKeys.remove(snapshotKey)
                }
            }
        }
        if !removedOfflineSnapshotKeys.isEmpty {
            for item in nextItems {
                guard let snapshotKey = Self.offlineSnapshotKey(for: item),
                      removedOfflineSnapshotKeys.contains(snapshotKey),
                      offlineSnapshots[snapshotKey] == nil
                else { continue }
                offlineSnapshots[snapshotKey] = item
                removedOfflineSnapshotKeys.remove(snapshotKey)
                if removedOfflineSnapshotKeys.isEmpty { break }
            }
        }

        let externalUnchanged = nextExternalIDs == externalReactionIDs
        let touchesExternalRecord = removedItems.contains { $0.provenance.externalReaction != nil }
            || sortedAdded.contains { $0.provenance.externalReaction != nil }

        let nextListed: [Item]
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
            pdfListedDelta = sortedAdded.count(where: HistoryContents.isPDF) - removedItems.count(where: HistoryContents.isPDF)
        } else {
            usedIncrementalMediaCounts = false
            nextListed = ExternalReaction.withoutFiledRecords(nextItems) { nextExternalIDs.contains($0.reactionIdentifier) }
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
            contentDigestsByID: digests,
            subjectKeysByID: subjects,
            previousSites: sites,
            previousSiteCounts: siteCounts,
            sessionsByID: nextSessions,
            searchableTextByID: searchable,
            foldedSearchableTextByID: foldedSearchable,
            titlesByID: titles,
            offlineSnapshotsByKey: offlineSnapshots
        )
        return IncrementalUpdate(
            index: updatedIndex,
            usedIncrementalMediaCounts: usedIncrementalMediaCounts,
            pdfListedDelta: pdfListedDelta
        )
    }
}
