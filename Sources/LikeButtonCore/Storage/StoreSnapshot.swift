// SPDX-License-Identifier: MIT

import Foundation

/// A single-pass view of the store's reactions, reaction groups, items, and file metadata.
public struct StoreSnapshot: Sendable, Equatable {
    private final class LazySearchIndexBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cached: SearchIndex?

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

    private let searchIndexBox = LazySearchIndexBox()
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
        foldedSearchTextByID: [ItemID: String] = [:]
    ) {
        self.init(
            reactions: reactions, groups: groups, items: items, fileSizes: fileSizes,
            modificationDates: modificationDates, datalessItems: datalessItems,
            rawSearchTextByID: rawSearchTextByID, foldedSearchTextByID: foldedSearchTextByID,
            bodyStore: nil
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
        bodyStore: ItemStore?
    ) {
        self.reactions = reactions
        self.groups = groups
        self.items = items
        self.fileSizes = fileSizes
        self.modificationDates = modificationDates
        self.datalessItems = datalessItems
        self.rawSearchTextByID = rawSearchTextByID
        self.foldedSearchTextByID = foldedSearchTextByID
        self.bodyStore = bodyStore
    }

    /// Lazily constructed trigram search index shared across queries on this snapshot.
    public var searchIndex: SearchIndex {
        searchIndexBox.index(
            items: items,
            fileSizes: fileSizes,
            rawSearchTextByID: rawSearchTextByID,
            foldedSearchTextByID: foldedSearchTextByID,
            identity: identity,
            bodyStore: bodyStore
        )
    }

    public static func == (lhs: StoreSnapshot, rhs: StoreSnapshot) -> Bool {
        lhs.reactions == rhs.reactions
            && lhs.groups == rhs.groups
            && lhs.items == rhs.items
            && lhs.fileSizes == rhs.fileSizes
            && lhs.modificationDates == rhs.modificationDates
            && lhs.datalessItems == rhs.datalessItems
    }
}

extension ItemStore {
    /// Reads the store's reactions, reaction groups, items, and file metadata in one pass.
    public func snapshot(preparing: Bool = false) -> StoreSnapshot {
        let reactions = preparing ? ((try? prepareReactions()) ?? self.reactions()) : self.reactions()
        let groups = reactionGroups(among: reactions)
        let entries = itemRepository.readEntries(for: reactions)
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
        for entry in entries {
            let id = entry.item.id
            items.append(entry.item)
            if let fileSize = entry.fileSize { fileSizes[id] = fileSize }
            if let modificationDate = entry.modificationDate { modificationDates[id] = modificationDate }
            if entry.isDataless { datalessItems.insert(id) }
            rawSearchTextByID[id] = entry.rawSearchableText
            foldedSearchTextByID[id] = entry.foldedSearchableText
        }
        return StoreSnapshot(
            reactions: reactions,
            groups: groups,
            items: items,
            fileSizes: fileSizes,
            modificationDates: modificationDates,
            datalessItems: datalessItems,
            rawSearchTextByID: rawSearchTextByID,
            foldedSearchTextByID: foldedSearchTextByID,
            bodyStore: self
        )
    }
}
