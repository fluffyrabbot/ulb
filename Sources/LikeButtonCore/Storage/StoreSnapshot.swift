// SPDX-License-Identifier: MIT

import Foundation

/// A single-pass view of the store's reactions, reaction groups, items, and file metadata.
public struct StoreSnapshot: Sendable, Equatable {
    private final class QueryCache: @unchecked Sendable {
        private let lock = NSLock()
        private var cached: SearchIndex?
        private var filedIDs: Set<ItemID>?

        func filedRecordIDs(items: [Item], externalReactionIDs: Set<ReactionID>) -> Set<ItemID> {
            lock.withLock {
                if let filedIDs { return filedIDs }
                let ids = ExternalReaction.filedRecordIDs(in: items, externalReactionIDs: externalReactionIDs)
                filedIDs = ids
                return ids
            }
        }

        func index(
            items: [Item],
            fileSizes: [ItemID: Int],
            rawSearchTextByID: [ItemID: String],
            foldedSearchTextByID: [ItemID: String],
            identity: UUID,
            bodyStore: ItemStore?
        ) -> SearchIndex {
            lock.withLock {
                if let cached { return cached }
                let built = SearchIndex(
                    items: items,
                    fileSizes: fileSizes,
                    rawTextByID: rawSearchTextByID,
                    foldedTextByID: foldedSearchTextByID,
                    snapshotID: identity,
                    bodyStore: bodyStore
                )
                cached = built
                return built
            }
        }
    }

    public let reactions: [Reaction]
    public let groups: [ReactionGroup]
    public let items: [Item]
    /// Size in bytes of each non-directory item file read during the snapshot.
    public let fileSizes: [ItemID: Int]
    /// Content modification date of each item file read during the snapshot.
    public let modificationDates: [ItemID: Date]
    /// Item identifiers whose underlying file is currently evicted/dataless in cloud storage.
    public let datalessItems: Set<ItemID>

    /// Precomputed raw searchable text for items read from the stat-validated cache.
    public let rawSearchTextByID: [ItemID: String]
    /// Precomputed folded searchable text for items read from the stat-validated cache.
    public let foldedSearchTextByID: [ItemID: String]
    /// What the files hold, for the items a digest was taken of. Empty unless the snapshot
    /// was asked to take digests (see `ItemStore.snapshot(preparing:digestingContent:)`).
    public let contentDigests: [ItemID: ContentDigest]
    /// Each folder of the store that is there and could not be read, by name, with why in
    /// the system's words, as when its permissions keep the application out. Its items are
    /// missing from `items`, not gone. The store's own folder is named by an empty string.
    public let unreadableFolders: [String: String]
    /// Explicit per-root scan completeness statuses (primary store plus any mounted roots).
    public let rootCoverages: [RootCoverage]
    /// Item IDs excluded from unique lookup/export/mutation due to case- or Unicode-equivalent collisions.
    public let ambiguousItemIDs: Set<ItemID>

    /// Whether every configured root and folder in this snapshot completed cleanly without truncation or collisions.
    public var isComplete: Bool {
        unreadableFolders.isEmpty
            && ambiguousItemIDs.isEmpty
            && rootCoverages.allSatisfy(\.isComplete)
    }

    private let queryCache = QueryCache()
    let externalReactionIDs: Set<ReactionID>
    let identity = UUID()
    private let bodyStore: ItemStore?

    public init(
        reactions: [Reaction],
        groups: [ReactionGroup],
        items: [Item],
        fileSizes: [ItemID: Int] = [:],
        modificationDates: [ItemID: Date] = [:],
        datalessItems: Set<ItemID> = [],
        rawSearchTextByID: [ItemID: String] = [:],
        foldedSearchTextByID: [ItemID: String] = [:],
        contentDigests: [ItemID: ContentDigest] = [:],
        unreadableFolders: [String: String] = [:],
        rootCoverages: [RootCoverage]? = nil,
        ambiguousItemIDs: Set<ItemID> = []
    ) {
        self.init(
            reactions: reactions, groups: groups, items: items, fileSizes: fileSizes,
            modificationDates: modificationDates, datalessItems: datalessItems,
            rawSearchTextByID: rawSearchTextByID, foldedSearchTextByID: foldedSearchTextByID,
            contentDigests: contentDigests, unreadableFolders: unreadableFolders,
            rootCoverages: rootCoverages, ambiguousItemIDs: ambiguousItemIDs, bodyStore: nil
        )
    }

    package init(
        reactions: [Reaction],
        groups: [ReactionGroup],
        items: [Item],
        fileSizes: [ItemID: Int] = [:],
        modificationDates: [ItemID: Date] = [:],
        datalessItems: Set<ItemID> = [],
        rawSearchTextByID: [ItemID: String] = [:],
        foldedSearchTextByID: [ItemID: String] = [:],
        contentDigests: [ItemID: ContentDigest] = [:],
        unreadableFolders: [String: String] = [:],
        rootCoverages: [RootCoverage]? = nil,
        ambiguousItemIDs: Set<ItemID> = [],
        bodyStore: ItemStore?
    ) {
        self.reactions = reactions
        self.externalReactionIDs = Set(reactions.lazy.filter(\.isExternal).map(\.id))
        self.groups = groups
        self.items = items
        self.fileSizes = fileSizes
        self.modificationDates = modificationDates
        self.datalessItems = datalessItems
        self.rawSearchTextByID = rawSearchTextByID
        self.foldedSearchTextByID = foldedSearchTextByID
        self.contentDigests = contentDigests
        self.unreadableFolders = unreadableFolders
        self.rootCoverages = rootCoverages ?? [
            RootCoverage(
                bindingID: nil,
                bindingGeneration: 0,
                kind: .primary,
                status: unreadableFolders.isEmpty ? .current : .failed,
                reason: unreadableFolders.values.sorted().first
            )
        ]
        self.ambiguousItemIDs = ambiguousItemIDs
        self.bodyStore = bodyStore
    }

    /// Lazily constructed trigram search index shared across queries on this snapshot.
    public var searchIndex: SearchIndex {
        queryCache.index(
            items: items,
            fileSizes: fileSizes,
            rawSearchTextByID: rawSearchTextByID,
            foldedSearchTextByID: foldedSearchTextByID,
            identity: identity,
            bodyStore: bodyStore
        )
    }

    var filedRecordIDs: Set<ItemID> {
        queryCache.filedRecordIDs(items: items, externalReactionIDs: externalReactionIDs)
    }

    public static func == (lhs: StoreSnapshot, rhs: StoreSnapshot) -> Bool {
        lhs.reactions == rhs.reactions
            && lhs.groups == rhs.groups
            && lhs.items == rhs.items
            && lhs.fileSizes == rhs.fileSizes
            && lhs.modificationDates == rhs.modificationDates
            && lhs.datalessItems == rhs.datalessItems
            && lhs.contentDigests == rhs.contentDigests
            && lhs.unreadableFolders == rhs.unreadableFolders
            && lhs.rootCoverages == rhs.rootCoverages
            && lhs.ambiguousItemIDs == rhs.ambiguousItemIDs
    }

    /// What each item is of (see `SubjectKey`).
    public var subjectKeys: [ItemID: SubjectKey] {
        Dictionary(items.map { ($0.id, SubjectKey(of: $0, contentDigest: contentDigests[$0.id])) }) { first, _ in first }
    }
}

extension ItemStore {
    /// Reads the store's reactions, reaction groups, items, and file metadata in one pass.
    ///
    /// With `digestingContent`, the snapshot also says what the files hold, which tells
    /// two saves of one picture or file apart from two different ones. That reads every
    /// picture, and every other file as large as another, the first time each is seen.
    public func snapshot(preparing: Bool = false, digestingContent: Bool = false) -> StoreSnapshot {
        let reactions = preparing ? ((try? prepareReactions()) ?? self.reactions()) : self.reactions()
        let groups = reactionGroups(among: reactions)
        var unreadableFolders: [String: String] = [:]
        // A store has a reaction once it is prepared, so none may mean its folder cannot be read.
        if reactions.isEmpty {
            do {
                _ = try FileManager.default.listVisibleDirectoryEntries(of: rootDirectory)
            } catch {
                unreadableFolders[""] = ItemRepository.reason(error)
            }
        }
        var mountedCoverages: [RootCoverage] = []
        var primaryTruncatedCount = 0
        let entries = itemRepository.readEntries(
            for: reactions,
            unreadableFolders: &unreadableFolders,
            mountedRootCoverages: &mountedCoverages,
            primaryTruncatedCount: &primaryTruncatedCount
        )
        var detector = CanonicalCollisionDetector<Int>()
        for (index, entry) in entries.enumerated() {
            detector.insert(id: entry.item.id, value: index)
        }
        let detected = detector.finalize()

        var items: [Item] = []
        items.reserveCapacity(entries.count)
        var fileSizes: [ItemID: Int] = [:]
        fileSizes.reserveCapacity(entries.count)
        var modificationDates: [ItemID: Date] = [:]
        modificationDates.reserveCapacity(entries.count)
        var datalessItems: Set<ItemID> = []
        var rawSearchTextByID: [ItemID: String] = [:]
        rawSearchTextByID.reserveCapacity(entries.count)
        var foldedSearchTextByID: [ItemID: String] = [:]
        foldedSearchTextByID.reserveCapacity(entries.count)
        for entry in entries where !detected.ambiguousIDs.contains(entry.item.id) {
            let id = entry.item.id
            items.append(entry.item)
            if let fileSize = entry.fileSize { fileSizes[id] = fileSize }
            if let modificationDate = entry.modificationDate { modificationDates[id] = modificationDate }
            if entry.isDataless { datalessItems.insert(id) }
            rawSearchTextByID[id] = entry.rawSearchableText
            foldedSearchTextByID[id] = entry.foldedSearchableText
        }
        let primaryStatus: RootCoverageStatus
        let primaryReason: String?
        if !unreadableFolders.isEmpty {
            primaryStatus = .failed
            primaryReason = unreadableFolders.values.sorted().first
        } else if primaryTruncatedCount > 0 {
            primaryStatus = .truncated
            primaryReason = "Stopped at maximum folder depth (\(DirectoryWalker.defaultMaxDepth)); \(primaryTruncatedCount) deeper subfolder(s) were not scanned."
        } else {
            primaryStatus = .current
            primaryReason = nil
        }
        let primaryCoverage = RootCoverage(
            bindingID: nil,
            bindingGeneration: 0,
            kind: .primary,
            status: primaryStatus,
            reason: primaryReason,
            truncatedEntryCount: primaryTruncatedCount
        )
        return StoreSnapshot(
            reactions: reactions,
            groups: groups,
            items: items,
            fileSizes: fileSizes,
            modificationDates: modificationDates,
            datalessItems: datalessItems,
            rawSearchTextByID: rawSearchTextByID,
            foldedSearchTextByID: foldedSearchTextByID,
            contentDigests: digestingContent ? itemRepository.contentDigests() : [:],
            unreadableFolders: unreadableFolders,
            rootCoverages: [primaryCoverage] + mountedCoverages,
            ambiguousItemIDs: detected.ambiguousIDs,
            bodyStore: self
        )
    }
}
