// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost

extension History {
    // MARK: - Selection

    /// The selected items, in the order the window shows them.
    var selectedItems: [Item] {
        guard !selection.isEmpty else { return [] }
        let result = queryOutput
        return selection.compactMap { result.indexByID[$0] }.sorted().map { result.items[$0] }
    }

    /// Selects an item as a click does: alone; added or removed with Command; or the
    /// run from the anchor to it with Shift.
    func select(_ identifier: Item.ID, toggling: Bool = false, extending: Bool = false) {
        if !isApplyingProgrammaticReveal { pendingRevealItemID = nil }
        selectionState.select(identifier, in: visibleItemIDs, indexByID: visibleIndexByID, toggling: toggling, extending: extending)
    }

    func selectAll() {
        selectionState.selectAll(in: visibleItemIDs)
    }

    /// Moves the selection by `offset` places in the order shown, as an arrow key does:
    /// one place for Left and Right, a row for Up and Down, stopping at either end. With
    /// `extending`, the run from the anchor grows or shrinks instead. Returns the item
    /// moved to.
    @discardableResult
    func moveSelection(by offset: Int, extending: Bool = false) -> Item.ID? {
        // A review shows one item, so nothing is added to the selection during one.
        selectionState.move(by: offset, in: visibleItemIDs, indexByID: visibleIndexByID, extending: extending && !isReviewing)
    }

    /// Moves the selection a row up (`direction` -1) or down (1) as the window lays the
    /// items out: rows of `columnCount` under each group's heading. It keeps its column,
    /// or takes the last item of a shorter row. Returns the item moved to.
    @discardableResult
    func moveSelection(vertically direction: Int, extending: Bool = false) -> Item.ID? {
        // A review has no rows, and a list one item to a row: up and down are the item
        // before and the item after.
        let extending = extending && !isReviewing
        if isReviewing || layout == .list {
            return selectionState.move(by: direction, in: visibleItemIDs, indexByID: visibleIndexByID, extending: extending)
        }
        let result = queryOutput
        return selectionState.moveVertically(
            direction, columns: max(columnCount, 1), ranges: result.groupRanges,
            order: result.ids, indexByID: result.indexByID, extending: extending
        )
    }

    // MARK: - Acting on Items

    /// The items an action from a cell's menu acts on: the selection when the cell is in
    /// it, as in the Finder, else the cell's item alone.
    func targets(of item: Item) -> [Item] {
        selection.contains(item.id) ? selectedItems : [item]
    }

    /// What opening an item opens: a link's address, or the item's file.
    func openableURL(of item: Item) -> URL {
        contents.openableURL(of: item)
    }

    /// Cached file URL resolution using the scan's frozen mounted-root snapshot (zero `root-bindings.json` reads).
    func fileURL(of item: Item) -> URL {
        contents.fileURL(of: item)
    }

    /// Cached root capabilities using the scan's frozen mounted-root snapshot.
    func capabilities(for itemID: ItemID) -> RootCapabilities {
        contents.capabilities(for: itemID)
    }

    /// Whether `item` resides in a root whose capabilities permit destructive mutations (Trash/Move).
    func canDelete(_ item: Item) -> Bool {
        contents.capabilities(for: item.id).allowsDestructiveMutation
    }

    /// Items eligible for a default Move to Trash action on `items`:
    /// - Never includes items in read-only mounted `library` roots.
    /// - `SubjectStack` is strictly visual: default Delete targets only the selected save's
    ///   writable files (`stack.coverSave`), never silently sweeping other saves in other
    ///   reactions, read-only mounted library items, or hand-placed sibling files.
    func removableItems(for items: [Item]) -> [Item] {
        let stacks = queryOutput.stacksByCoverID
        var seen: Set<Item.ID> = []
        var result: [Item] = []
        for item in items {
            let candidates: [Item]
            if let stack = stacks[item.id] {
                candidates = stack.coverSave.filter { canDelete($0) }
            } else {
                candidates = canDelete(item) ? [item] : []
            }
            for candidate in candidates where seen.insert(candidate.id).inserted {
                result.append(candidate)
            }
        }
        return result
    }

    /// Moves writable items to the Trash.
    func remove(_ items: [Item]) async throws {
        let targets = removableItems(for: items)
        if targets.isEmpty, let readOnly = items.first(where: { !canDelete($0) }) {
            throw RootOperationError.readOnlyRoot(
                bindingID: ItemLocator(itemID: readOnly.id)?.bindingID,
                operation: "trash items"
            )
        }
        try await performMutation(targets.map { .trash($0) })
    }

    func remove(_ item: Item) async throws { try await remove([item]) }

    /// Moves items to a reaction. The cell of a stack takes the save it shows, with
    /// every file of that save: the subject's other saves stay under their reactions.
    /// Records of external reactions and read-only library items are copied rather than moved.
    func move(_ items: [Item], to reactionIdentifier: ReactionID) async throws {
        let copiesRecords = catalog.reaction(reactionIdentifier)?.isExternal != true
        let stacks = queryOutput.stacksByCoverID
        var seen: Set<Item.ID> = []
        let moved = items.flatMap { stacks[$0.id]?.coverSave ?? [$0] }.filter { seen.insert($0.id).inserted }
        let operations: [HistoryMutationWorker.Operation] = moved.compactMap { item in
            let isReadOnly = !canDelete(item)
            guard isReadOnly || item.reactionIdentifier != reactionIdentifier else { return nil }
            return (isReadOnly || (copiesRecords && isRecord(item)))
                ? .copy(item, reactionIdentifier)
                : .move(item, reactionIdentifier)
        }
        try await performMutation(operations)
    }

    /// Whether an item is the record of a reaction given on a site: one filed under the
    /// reaction that holds that record.
    func isRecord(_ item: Item) -> Bool { contents.isRecord(item) }

    // MARK: - Undo & Serialized Mutations

    /// What Undo would take back, as a menu would name the command: the latest move
    /// or removal, with the reaction moved to and, of more than one item, how many.
    /// Nil when there is nothing to take back.
    var undoTitle: String? {
        undoStack.undoTitle { catalog.reaction($0)?.title }
    }

    /// Tooltip clarifying local-only undo semantics when Discord webhooks are configured.
    var undoHelpText: String {
        guard let title = undoTitle else { return String(localized: "Nothing to undo", bundle: .module) }
        if webhooks?.destinations.isEmpty == false {
            return String(localized: "\(title) (Command-Z) — Local only; Discord messages already sent are not deleted.", bundle: .module)
        }
        return String(localized: "\(title) (Command-Z)", bundle: .module)
    }

    func undo() async throws {
        try await reverseMutation(undo: true)
    }

    func redo() async throws {
        try await reverseMutation(undo: false)
    }

    private func reverseMutation(undo: Bool) async throws {
        guard !isMutating else { throw MutationInProgress() }
        guard let change = undo ? undoStack.popUndo() : undoStack.popRedo() else { return }
        let steps = change.reversalSteps
        try await performMutation(steps.map(\.operation), skippingMissing: true) { result in
            if result.hasIrreversibleRemoval { self.undoStack.clear() }
            if let reverse = Change.combining(result.inverses) {
                if undo { self.undoStack.pushRedo(reverse) } else { self.undoStack.pushUndo(reverse) }
            }
            if let remaining = Change.combining(steps.dropFirst(result.completedCount).map(\.original).reversed()) {
                if undo { self.undoStack.pushUndo(remaining) } else { self.undoStack.pushRedo(remaining) }
            }
        }
    }

    func enqueueUserMutation(_ change: @escaping @MainActor () async throws -> Void) {
        let sessionID = self.sessionID
        let previous = userMutationTask
        userMutationTask = Task {
            await previous?.value
            guard !Task.isCancelled, self.sessionID == sessionID else { return }
            do {
                try await change()
            } catch {
                desktop.presentError(error)
            }
            if self.sessionID == sessionID { desktop.reloadQuickLook() }
        }
    }

    func waitForUserMutation() async {
        await userMutationTask?.value
    }

    struct MutationInProgress: LocalizedError {
        var errorDescription: String? { String(localized: "Wait for the current History change to finish.", bundle: .module) }
    }

    func performMutation(
        _ operations: [HistoryMutationWorker.Operation],
        skippingMissing: Bool = false,
        record: ((HistoryMutationWorker.Result) -> Void)? = nil
    ) async throws {
        guard !operations.isEmpty else { return }
        try beginMutation()
        let sessionID = self.sessionID
        let originalSection = section
        let order = visibleItemIDs
        defer {
            if self.sessionID == sessionID {
                endMutation(of: sessionID)
                reload()
            }
        }

        let result = await mutationWorker.run(operations, skippingMissing: skippingMissing)
        guard self.sessionID == sessionID else { return }
        if !result.trashedItemUUIDs.isEmpty {
            let activeStore = self.store
            receiptLogProvider(activeStore.rootDirectory)?.scrub(
                itemUUIDs: Set(result.trashedItemUUIDs),
                storeID: activeStore.identity,
                sessionKey: NativeMessagingHost.storePath(of: activeStore.rootDirectory)
            )
        }
        applyOptimisticMutation(
            removedIDs: result.removedIDs, addedItems: result.addedItems,
            addedFileSizes: result.fileSizes, addedModificationDates: result.modificationDates
        )
        if let record {
            record(result)
        } else {
            if result.hasIrreversibleRemoval { undoStack.clear() }
            undoStack.record(Change.combining(result.inverses))
        }

        await waitForQuery()
        guard self.sessionID == sessionID else { return }
        if originalSection == section {
            let current = visibleItemIDs
            if !selectionState.selectShown(among: result.addedItems.map(\.id), in: current),
               !selectionState.selectShown(among: result.copiedIDs, in: current) {
                selectionState.selectNeighbour(of: Array(result.removedIDs), in: order, remaining: Set(current))
            }
        }
        if let error = result.error { throw error }
    }

    /// Serialize folder edits with commands from History. A scan that began
    /// before the edit must not put the previous folders back on the button.
    func performStoreMutation<Value: Sendable>(
        sessionID expectedSessionID: UUID?,
        _ work: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        try await runSerializedMutation(sessionID: expectedSessionID) {
            try self.beginMutation()
            let currentSession = self.sessionID
            defer { self.endMutation(of: currentSession) }
            return try await work()
        }
    }

    func changeStore<Value: Sendable>(
        sessionID expectedSessionID: UUID?,
        _ work: @escaping @Sendable (ItemStore) async throws -> Value,
        reloadingWhere changed: @escaping @Sendable (Value) -> Bool
    ) async throws -> Value {
        try await performStoreMutation(sessionID: expectedSessionID) {
            let activeStore = self.store
            let currentSession = self.sessionID
            let value = try await Task.detached(priority: .userInitiated) {
                try await work(activeStore)
            }.value
            if self.sessionID == currentSession, changed(value) {
                self.reload()
            }
            return value
        }
    }

    /// Runs a serialized mutation on the user mutation queue and awaits its completion/error.
    func runSerializedMutation<Value: Sendable>(
        sessionID expectedSessionID: UUID? = nil,
        _ work: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        let targetSession = expectedSessionID ?? sessionID
        let previous = userMutationTask
        let task = Task<Value, any Error> { @MainActor in
            await previous?.value
            try Task.checkCancellation()
            guard self.sessionID == targetSession else { throw CancellationError() }
            let value = try await work()
            if self.sessionID == targetSession { self.desktop.reloadQuickLook() }
            return value
        }
        userMutationTask = Task { _ = try? await task.value }
        return try await task.value
    }

    /// Keeps `keeperID` (plus any other non-trashed copies) and moves `trashIDs` to the Trash
    /// through the serialized user mutation queue (undoable via Command-Z).
    func keepDuplicateAndTrashOthers(
        keeping keeperID: Item.ID,
        trashing trashIDs: [Item.ID],
        sessionID expectedSessionID: UUID? = nil
    ) async throws {
        try await runSerializedMutation(sessionID: expectedSessionID) {
            let itemsByID = self.index.itemsByID
            guard itemsByID[keeperID] != nil else { return }
            let protectedIDs: Set<Item.ID> = [keeperID]
            var seen = protectedIDs
            let directTargets = trashIDs.compactMap { id -> Item? in
                guard seen.insert(id).inserted else { return nil }
                return itemsByID[id]
            }
            guard !directTargets.isEmpty else { return }
            let trashSet = Set(directTargets.map(\.id))
            let expanded = self.removableItems(for: directTargets).filter { item in
                item.id != keeperID && (trashSet.contains(item.id) || !self.isRecord(item))
            }
            var dedupedSeen: Set<Item.ID> = [keeperID]
            let finalTargets = expanded.filter { dedupedSeen.insert($0.id).inserted }
            guard !finalTargets.isEmpty else { return }
            try await self.performMutation(finalTargets.map { .trash($0) })
        }
    }

    /// Runs cluster-scoped copy-on-write storage sharing on the serialized mutation queue.
    func shareDuplicateStorage(
        of items: [Item],
        sessionID expectedSessionID: UUID? = nil
    ) async throws -> StorageSharingReport {
        try await changeStore(
            sessionID: expectedSessionID,
            { try $0.shareStorage(of: items) },
            reloadingWhere: { $0.sharedFileCount > 0 }
        )
    }
}
