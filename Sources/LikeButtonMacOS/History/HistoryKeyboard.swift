// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

extension HistoryContent {
    /// Whether a key press is of the Delete key or of Forward Delete. The keyboard
    /// sends Delete as U+007F, which is not the character SwiftUI names `delete`
    /// (U+0008), so a press compared with that name alone is never Delete.
    static func isDelete(_ key: KeyEquivalent) -> Bool {
        key == .delete || key == .deleteForward || key.character == "\u{7F}"
    }

    func respondInReview(to press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .leftArrow: history.review(by: -1)
        case .rightArrow: history.review(by: 1)
        // Through the files of a stack; of an item that is none, to the item before or after.
        case .upArrow: if !history.reviewFile(by: -1) { history.review(by: -1) }
        case .downArrow: if !history.reviewFile(by: 1) { history.review(by: 1) }
        case .space: history.desktop.toggleQuickLook()
        case .return: HistoryActions.open(history.reviewedFile.map { [$0] } ?? [], in: history)
        case .escape: toggleReview()
        default:
            if Self.isDelete(press.key) {
                HistoryActions.removeReviewedItem(in: history)
            } else if press.modifiers.contains(.command) {
                switch press.characters.lowercased() {
                case "m" where press.modifiers.contains(.shift):
                    guard history.reviewedItem != nil else { return .ignored }
                    isShowingFilePopover = true
                case "d" where press.modifiers.contains(.shift):
                    if !history.beginDiscordSendForReviewedFile() {
                        return .ignored
                    }
                case "z" where press.modifiers.contains(.shift): HistoryActions.redo(in: history)
                case "z": HistoryActions.undo(in: history)
                default: return .ignored
                }
            } else if press.modifiers.isDisjoint(with: [.control, .option]),
                      let reaction = Self.reaction(numbered: press.characters, among: history.buttonReactions)
            {
                HistoryActions.moveReviewedItem(to: reaction, in: history)
            } else {
                return .ignored
            }
        }
        history.desktop.reloadQuickLook()
        return .handled
    }

    func respond(to press: KeyPress) -> KeyPress.Result {
        let extending = press.modifiers.contains(.shift)
        if Self.isDelete(press.key) {
            guard press.modifiers.contains(.command) else { return .ignored }
            HistoryActions.moveToTrash(history.selectedItems, in: history)
            return .handled
        }
        let moved: Item.ID?
        switch press.key {
        case .leftArrow: moved = history.moveSelection(by: -1, extending: extending)
        case .rightArrow: moved = history.moveSelection(by: 1, extending: extending)
        case .upArrow: moved = history.moveSelection(vertically: -1, extending: extending)
        case .downArrow: moved = history.moveSelection(vertically: 1, extending: extending)
        case .space:
            history.desktop.toggleQuickLook()
            return .handled
        case .return:
            HistoryActions.open(history.selectedItems, in: history)
            return .handled
        default:
            if press.modifiers.contains(.command) {
                switch press.characters.lowercased() {
                case "a": history.selectAll()
                case "m" where extending:
                    guard !history.selectedItems.isEmpty else { return .ignored }
                    isShowingFilePopover = true
                case "d" where extending:
                    guard history.webhooks != nil, !history.selectedItems.isEmpty else { return .ignored }
                    history.beginDiscordSend(for: history.selectedItems)
                case "z" where extending: HistoryActions.redo(in: history)
                case "z": HistoryActions.undo(in: history)
                default: return .ignored
                }
                return .handled
            }
            // A number moves the selection to the pinned button reaction in that slot (1–9).
            if press.modifiers.isDisjoint(with: [.control, .option]),
               let reaction = Self.reaction(numbered: press.characters, among: history.buttonReactions)
            {
                HistoryActions.move(history.selectedItems, to: reaction, in: history)
                return .handled
            }
            return .ignored
        }
        revealedItem = moved
        history.desktop.reloadQuickLook()
        return .handled
    }

    /// The pinned button reaction a typed digit names: 1 the first, up to 9; Archive-Only
    /// buckets and external reactions never occupy digit shortcuts.
    static func reaction(numbered characters: String, among reactions: [Reaction]) -> Reaction? {
        guard characters.count == 1, let number = Int(characters),
              (1...Reaction.maximumCount).contains(number)
        else { return nil }
        let pinned = Array(reactions.filter(\.isPinnedToButton).prefix(Reaction.maximumCount))
        guard pinned.indices.contains(number - 1) else { return nil }
        return pinned[number - 1]
    }
}
