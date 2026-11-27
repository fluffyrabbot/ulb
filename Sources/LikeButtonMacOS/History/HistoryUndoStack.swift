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
