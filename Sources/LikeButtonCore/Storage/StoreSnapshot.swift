// SPDX-License-Identifier: MIT

import Foundation

/// A single-pass view of the store's reactions, reaction groups, items, and file metadata.
public struct StoreSnapshot: Sendable, Equatable {
    public let reactions: [Reaction]
    public let groups: [ReactionGroup]
    public let items: [Item]
    /// Size in bytes of each non-directory item file read during the snapshot.
    public let fileSizes: [ItemID: Int]
    /// Content modification date of each item file read during the snapshot.
    public let modificationDates: [ItemID: Date]
    /// Item identifiers whose underlying file is currently evicted/dataless in cloud storage.
    public let datalessItems: Set<ItemID>

    public init(
        reactions: [Reaction],
        groups: [ReactionGroup],
        items: [Item],
        fileSizes: [ItemID: Int] = [:],
        modificationDates: [ItemID: Date] = [:],
        datalessItems: Set<ItemID> = []
    ) {
        self.reactions = reactions
        self.groups = groups
        self.items = items
        self.fileSizes = fileSizes
        self.modificationDates = modificationDates
        self.datalessItems = datalessItems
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
        var modificationDates: [ItemID: Date] = [:]
        var datalessItems: Set<ItemID> = []
        for entry in entries {
            items.append(entry.item)
            if let fileSize = entry.fileSize { fileSizes[entry.item.id] = fileSize }
            if let modificationDate = entry.modificationDate { modificationDates[entry.item.id] = modificationDate }
            if entry.isDataless { datalessItems.insert(entry.item.id) }
        }
        return StoreSnapshot(
            reactions: reactions,
            groups: groups,
            items: items,
            fileSizes: fileSizes,
            modificationDates: modificationDates,
            datalessItems: datalessItems
        )
    }
}
