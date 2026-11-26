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

    func apply(_ snapshot: StoreSnapshot, index precomputedIndex: HistoryIndex) {
        index = precomputedIndex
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
        let replacedIDs = removedIDs.union(addedItems.map(\.id))
        var nextItems = index.items.filter { !replacedIDs.contains($0.id) }
        nextItems.append(contentsOf: addedItems)
        nextItems.sort { ($0.captureDate, $0.id) > ($1.captureDate, $1.id) }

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

        let externalIDs = index.externalReactionIDs.union(catalog.externalReactions.map(\.id))
        index = HistoryIndex(items: nextItems, externalReactionIDs: externalIDs)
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
