import AppKit

/// A key the application answers in whichever of its windows has the keyboard. Other
/// applications carry these in their main menu; this one, which lives in the menu bar,
/// has none.
enum ApplicationShortcut: Equatable {
    /// Command-Comma.
    case showSettings
    /// Command-W.
    case closeWindow

    /// The shortcut a key event is; nil for any other event.
    init?(_ event: NSEvent) {
        guard event.type == .keyDown, event.shortcutModifiers == .command else { return nil }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case ",": self = .showSettings
        case "w": self = .closeWindow
        default: return nil
        }
    }
}

extension NSEvent {
    /// The modifier keys held that tell one shortcut from another: not Caps Lock, and
    /// not the marks the keyboard puts on arrow and function keys.
    var shortcutModifiers: NSEvent.ModifierFlags {
        modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
    }
}
