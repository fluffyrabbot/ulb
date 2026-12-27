// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// Tracks undoable and redoable item moves, copies, removals, and restorations.
struct HistoryUndoStack: Equatable, Sendable {
    /// One item's move to another reaction, as taking it back needs it.
    struct Move: Equatable, Sendable {
        /// The item where it is now.
        let item: Item
        let previousReactionIdentifier: ReactionID
    }

    /// One item's removal, as putting it back needs it.
    struct Removal: Equatable, Sendable {
        /// The item as it was before it was removed.
        let item: Item
        /// Where the Trash keeps its file.
        let trashed: URL
    }

    /// What one command changed, as taking it back needs it.
    enum Change: Equatable, Sendable {
        /// Items moved to another reaction; taken back by moving each to the one it left.
        case moves([Move])
        /// Items moved to the Trash; taken back by putting each back from there.
        case removals([Removal])
        /// Items put back from the Trash; taken back by removing them again.
        case restorations([Item])
        /// Copies of records filed under another reaction; taken back by moving the
        /// copies to the Trash.
        case copies([Item])
        /// What one command changed in more than one way, as moving some items and
        /// copying records; taken back together, the latest first.
        indirect case several([Change])
    }

    private(set) var undoableChanges: [Change] = []
    private(set) var redoableChanges: [Change] = []
    /// Inverses targeting an item on a currently offline mounted root, preserved cleanly
    /// until the root reconnects rather than discarded or misapplied.
    private(set) var pendingOfflineReversals: [Change] = []
    /// Last-known physical file version per item ID recorded during rebasing so reversal can
    /// verify occurrence identity before reversing a migrated item.
    private(set) var expectedFileVersions: [ItemID: PhysicalFileVersion] = [:]

    /// Keeps a change a command made for Undo. A new change leaves nothing to make again.
    mutating func record(_ change: Change?) {
        guard let change else { return }
        undoableChanges.append(change)
        redoableChanges = []
    }

    /// Rebases all undo, redo, and pending offline entries across old-to-new `OccurrenceMapping`s
    /// (emitted by migration or cross-root relocation) while recording expected destination file
    /// versions for occurrence-identity verification before reversal.
    mutating func rebase(using mappings: [OccurrenceMapping]) {
        guard !mappings.isEmpty else { return }
        let byOldID = Dictionary(
            mappings.map { ($0.oldLocator.itemID, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        for mapping in mappings {
            if let version = mapping.newFileVersion {
                expectedFileVersions[mapping.newLocator.itemID] = version
            }
        }
        undoableChanges = undoableChanges.map { $0.rebased(using: byOldID) }
        redoableChanges = redoableChanges.map { $0.rebased(using: byOldID) }
        pendingOfflineReversals = pendingOfflineReversals.map { $0.rebased(using: byOldID) }
    }

    /// Preserves an undo change whose target root is currently offline so it is neither lost nor
    /// blindly executed against a missing mount.
    mutating func deferOfflineReversal(_ change: Change) {
        pendingOfflineReversals.append(change)
    }

    /// Verifies that `item` still matches its rebased physical occurrence identity before reversal.
    func verifiesOccurrenceIdentity(
        of item: Item,
        currentVersion: PhysicalFileVersion?
    ) -> Bool {
        guard let expected = expectedFileVersions[item.id] else { return true }
        guard let currentVersion else { return false }
        return expected.matchesContentIdentity(of: currentVersion)
    }

    /// Reclaims deferred offline reversals whose roots are now available back onto the undo stack.
    mutating func reclaimAvailableOfflineReversals(isRootAvailable: (Item) -> Bool) -> Int {
        guard !pendingOfflineReversals.isEmpty else { return 0 }
        var stillOffline: [Change] = []
        var reclaimed = 0
        for change in pendingOfflineReversals {
            if change.referencedItems.allSatisfy(isRootAvailable) {
                undoableChanges.append(change)
                reclaimed += 1
            } else {
                stillOffline.append(change)
            }
        }
        pendingOfflineReversals = stillOffline
        return reclaimed
    }

    mutating func popUndo() -> Change? {
        undoableChanges.popLast()
    }

    mutating func pushRedo(_ change: Change) {
        redoableChanges.append(change)
    }

    mutating func popRedo() -> Change? {
        redoableChanges.popLast()
    }

    mutating func pushUndo(_ change: Change) {
        undoableChanges.append(change)
    }

    mutating func clear() {
        undoableChanges = []
        redoableChanges = []
        pendingOfflineReversals = []
        expectedFileVersions = [:]
    }

    /// What Undo would take back, as a menu would name the command; nil when empty.
    func undoTitle(reactionTitle: (ReactionID) -> String?) -> String? {
        guard let latest = undoableChanges.last else { return nil }
        func counted(_ count: Int) -> String { count == 1 ? "" : " of \(count) Items" }
        func filed(_ verb: String, _ items: [Item]) -> String {
            let destinations = Set(items.map(\.reactionIdentifier))
            let reaction = destinations.count == 1 ? destinations.first.flatMap(reactionTitle) : nil
            return "Undo \(verb)\(counted(items.count))" + (reaction.map { " to \($0)" } ?? "")
        }
        switch latest {
        case .moves(let moves):
            return filed("Move", moves.map(\.item))
        case .removals(let removals):
            return "Undo Move\(counted(removals.count)) to Trash"
        case .restorations(let items):
            return "Undo Put Back\(counted(items.count))"
        case .copies(let items):
            return filed("Copy", items)
        case .several(let changes):
            // Only a filing changes things in more than one way: moves and copies, named as a move.
            let items = changes.flatMap { change -> [Item] in
                switch change {
                case .moves(let moves): moves.map(\.item)
                case .copies(let items): items
                case .removals, .restorations, .several: []
                }
            }
            return filed("Move", items)
        }
    }
}

extension HistoryUndoStack.Change {
    static func combining(_ changes: [Self]) -> Self? {
        let combined = changes.chunkedByKind()
        return combined.count > 1 ? .several(combined) : combined.first
    }

    fileprivate enum Kind { case moves, removals, copies, restorations, several }

    fileprivate var kind: Kind {
        switch self {
        case .moves: .moves
        case .removals: .removals
        case .copies: .copies
        case .restorations: .restorations
        case .several: .several
        }
    }

    var reversalSteps: [(operation: HistoryMutationWorker.Operation, original: Self)] {
        switch self {
        case .moves(let moves):
            moves.reversed().map { (.move($0.item, $0.previousReactionIdentifier), .moves([$0])) }
        case .removals(let removals):
            removals.reversed().map { (.restore($0), .removals([$0])) }
        case .restorations(let items):
            items.reversed().map { (.trash($0), .restorations([$0])) }
        case .copies(let items):
            items.reversed().map { (.trash($0), .copies([$0])) }
        case .several(let changes):
            changes.reversed().flatMap(\.reversalSteps)
        }
    }

    var referencedItems: [Item] {
        switch self {
        case .moves(let moves): moves.map(\.item)
        case .removals(let removals): removals.map(\.item)
        case .restorations(let items), .copies(let items): items
        case .several(let changes): changes.flatMap(\.referencedItems)
        }
    }

    func rebased(using mappingsByOldID: [ItemID: OccurrenceMapping]) -> Self {
        func rebaseItem(_ item: Item) -> Item {
            guard let mapping = mappingsByOldID[item.id] else { return item }
            return Item(
                id: mapping.newLocator.itemID,
                reactionIdentifier: item.reactionIdentifier,
                payload: item.payload,
                provenance: item.provenance,
                captureDate: item.captureDate,
                sidecar: item.sidecar,
                finderTags: item.finderTags
            )
        }
        switch self {
        case .moves(let moves):
            return .moves(moves.map { .init(item: rebaseItem($0.item), previousReactionIdentifier: $0.previousReactionIdentifier) })
        case .removals(let removals):
            return .removals(removals.map { .init(item: rebaseItem($0.item), trashed: $0.trashed) })
        case .restorations(let items):
            return .restorations(items.map(rebaseItem))
        case .copies(let items):
            return .copies(items.map(rebaseItem))
        case .several(let changes):
            return .several(changes.map { $0.rebased(using: mappingsByOldID) })
        }
    }
}


private extension Array where Element == HistoryUndoStack.Change {
    func chunkedByKind() -> Self {
        var result: Self = []
        var start = startIndex
        while start < endIndex {
            let kind = self[start].kind
            var end = start + 1
            while end < endIndex, self[end].kind == kind { end += 1 }
            let run = self[start..<end]
            switch kind {
            case .moves:
                result.append(.moves(run.flatMap { change -> [HistoryUndoStack.Move] in
                    if case .moves(let moves) = change { return moves }
                    return []
                }))
            case .removals:
                result.append(.removals(run.flatMap { change -> [HistoryUndoStack.Removal] in
                    if case .removals(let removals) = change { return removals }
                    return []
                }))
            case .copies:
                result.append(.copies(run.flatMap { change -> [Item] in
                    if case .copies(let items) = change { return items }
                    return []
                }))
            case .restorations:
                result.append(.restorations(run.flatMap { change -> [Item] in
                    if case .restorations(let items) = change { return items }
                    return []
                }))
            case .several:
                result.append(contentsOf: run)
            }
            start = end
        }
        return result
    }
}
