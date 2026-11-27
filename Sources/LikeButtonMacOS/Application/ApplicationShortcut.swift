// SPDX-License-Identifier: GPL-3.0-only

import AppKit

/// A key the application answers in whichever of its windows has the keyboard. Other
/// applications carry these in their main menu; this one, which lives in the menu bar,
/// has none.
enum ApplicationShortcut: Equatable {
    /// Command-Comma.
    case showSettings
    /// Command-W.
    case closeWindow
    /// A key of the Edit menu, which a text being edited answers.
    case edit(TextEdit)

    /// What the Edit menu does to a text being edited.
    enum TextEdit: Equatable, CaseIterable {
        /// Command-Z.
        case undo
        /// Shift-Command-Z.
        case redo
        /// Command-X.
        case cut
        /// Command-C.
        case copy
        /// Command-V.
        case paste
        /// Command-A.
        case selectAll

        /// The message the Edit menu sends for it; nil for the two an undo manager
        /// carries out.
        var action: Selector? {
            switch self {
            case .undo, .redo: nil
            case .cut: #selector(NSText.cut(_:))
            case .copy: #selector(NSText.copy(_:))
            case .paste: #selector(NSText.paste(_:))
            case .selectAll: #selector(NSText.selectAll(_:))
            }
        }
    }

    /// The shortcut a key event is; nil for any other event.
    init?(_ event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        let key = event.charactersIgnoringModifiers?.lowercased()
        switch (event.shortcutModifiers, key) {
        case (.command, ","): self = .showSettings
        case (.command, "w"): self = .closeWindow
        case (.command, "z"): self = .edit(.undo)
        case ([.command, .shift], "z"): self = .edit(.redo)
        case (.command, "x"): self = .edit(.cut)
        case (.command, "c"): self = .edit(.copy)
        case (.command, "v"): self = .edit(.paste)
        case (.command, "a"): self = .edit(.selectAll)
        default: return nil
        }
    }
}

extension NSWindow {
    /// Carries out an edit on the text being edited in the window, as the Edit menu
    /// would. False when no text is being edited, which leaves the key to whatever
    /// else answers it: in the history, Command-A selects every item and Command-Z
    /// takes back a move.
    func perform(_ edit: ApplicationShortcut.TextEdit) -> Bool {
        guard let text = firstResponder as? NSText else { return false }
        switch edit {
        case .undo:
            if let manager = text.undoManager, manager.canUndo { manager.undo() }
        case .redo:
            if let manager = text.undoManager, manager.canRedo { manager.redo() }
        case .cut, .copy, .paste, .selectAll:
            if let action = edit.action { text.tryToPerform(action, with: nil) }
        }
        // With nothing to take back, the key is still the text's and no one else's.
        return true
    }
}

extension NSEvent {
    /// The modifier keys held that tell one shortcut from another: not Caps Lock, and
    /// not the marks the keyboard puts on arrow and function keys.
    var shortcutModifiers: NSEvent.ModifierFlags {
        modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
    }
}
