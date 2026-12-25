// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

actor HistoryMutationWorker {
    enum Operation: Sendable {
        case move(Item, ReactionID)
        case copy(Item, ReactionID)
        case trash(Item)
        case restore(HistoryUndoStack.Removal)

        var source: Item {
            switch self {
            case .move(let item, _), .copy(let item, _), .trash(let item): item
            case .restore(let removal): removal.item
            }
        }
    }

    struct Result: Sendable {
        var removedIDs: Set<Item.ID> = []
        var addedItems: [Item] = []
        var fileSizes: [Item.ID: Int] = [:]
        var modificationDates: [Item.ID: Date] = [:]
        var copiedIDs: [Item.ID] = []
        var trashedItemUUIDs: [UUID] = []
        var inverses: [HistoryUndoStack.Change] = []
        var completedCount = 0
        var hasIrreversibleRemoval = false
        var error: (any Error)?
    }

    private let store: ItemStore

    init(store: ItemStore) {
        self.store = store
    }

    func run(_ operations: [Operation], skippingMissing: Bool) -> Result {
        var result = Result()
        for operation in operations {
            do {
                if skippingMissing {
                    let source = switch operation {
                    case .restore(let removal): removal.trashed
                    default: store.fileURL(of: operation.source)
                    }
                    if try !source.checkResourceIsReachable() {
                        result.completedCount += 1
                        continue
                    }
                }
                let added: Item?
                switch operation {
                case .move(let item, let destination):
                    let moved = try store.move(item, to: destination)
                    result.removedIDs.insert(item.id)
                    result.inverses.append(.moves([.init(item: moved, previousReactionIdentifier: item.reactionIdentifier)]))
                    added = moved
                case .copy(let item, let destination):
                    let copy = try store.copy(item, to: destination)
                    result.copiedIDs.append(item.id)
                    result.inverses.append(.copies([copy]))
                    added = copy
                case .trash(let item):
                    let itemUUID = store.itemUUID(of: item)
                    let trashed = try store.remove(item)
                    result.removedIDs.insert(item.id)
                    if let itemUUID { result.trashedItemUUIDs.append(itemUUID) }
                    if let trashed {
                        result.inverses.append(.removals([.init(item: item, trashed: trashed)]))
                    } else {
                        result.hasIrreversibleRemoval = true
                    }
                    added = nil
                case .restore(let removal):
                    let restored = try store.restore(removal.item, from: removal.trashed)
                    result.inverses.append(.restorations([restored]))
                    added = restored
                }
                if let added {
                    result.addedItems.append(added)
                    let values = try? store.fileURL(of: added).resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                    if values?.isDirectory != true { result.fileSizes[added.id] = values?.fileSize }
                    result.modificationDates[added.id] = values?.contentModificationDate
                }
                result.completedCount += 1
            } catch StoreError.fileNotFound where skippingMissing {
                result.completedCount += 1
            } catch let error as CocoaError where skippingMissing && [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
                result.completedCount += 1
            } catch {
                result.error = error
                break
            }
        }
        return result
    }
}
