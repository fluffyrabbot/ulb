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

    /// Keeps a change a command made for Undo. A new change leaves nothing to make again.
    mutating func record(_ change: Change?) {
        guard let change else { return }
        undoableChanges.append(change)
        redoableChanges = []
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
    }

    /// What Undo would take back, as a menu would name the command; nil when empty.
    func undoTitle(reactionTitle: (ReactionID) -> String?) -> String? {
        guard let latest = undoableChanges.last else { return nil }
        func destination(of items: [Item]) -> String? {
            let destinations = Set(items.map(\.reactionIdentifier))
            return destinations.count == 1 ? destinations.first.flatMap(reactionTitle) : nil
        }
        func moved(_ items: [Item]) -> String {
            switch (items.count, destination(of: items)) {
            case (1, let reaction?): String(localized: "Undo Move to \(reaction)", bundle: .module)
            case (1, nil): String(localized: "Undo Move", bundle: .module)
            case (let count, let reaction?): String(localized: "Undo Move of \(count) Items to \(reaction)", bundle: .module)
            case (let count, nil): String(localized: "Undo Move of \(count) Items", bundle: .module)
            }
        }
        func copied(_ items: [Item]) -> String {
            switch (items.count, destination(of: items)) {
            case (1, let reaction?): String(localized: "Undo Copy to \(reaction)", bundle: .module)
            case (1, nil): String(localized: "Undo Copy", bundle: .module)
            case (let count, let reaction?): String(localized: "Undo Copy of \(count) Items to \(reaction)", bundle: .module)
            case (let count, nil): String(localized: "Undo Copy of \(count) Items", bundle: .module)
            }
        }
        switch latest {
        case .moves(let moves):
            return moved(moves.map(\.item))
        case .removals(let removals):
            return removals.count == 1 ? String(localized: "Undo Move to Trash", bundle: .module) : String(localized: "Undo Move of \(removals.count) Items to Trash", bundle: .module)
        case .restorations(let items):
            return items.count == 1 ? String(localized: "Undo Put Back", bundle: .module) : String(localized: "Undo Put Back of \(items.count) Items", bundle: .module)
        case .copies(let items):
            return copied(items)
        case .several(let changes):
            // Only a filing changes things in more than one way: moves and copies, named as a move.
            let items = changes.flatMap { change -> [Item] in
                switch change {
                case .moves(let moves): moves.map(\.item)
                case .copies(let items): items
                case .removals, .restorations, .several: []
                }
            }
            return moved(items)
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
