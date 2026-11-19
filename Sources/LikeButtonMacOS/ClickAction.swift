import AppKit
import LikeButtonCore

/// What a click on a reaction of the button does.
enum ClickAction: String, CaseIterable {
    case showHistory = "show-history"
    case saveClipboard = "save-clipboard"

    /// The action's name in the menu, completing "Clicking the Button".
    var menuTitle: String {
        switch self {
        case .showHistory: "Opens the History"
        case .saveClipboard: "Saves the Clipboard"
        }
    }

    /// The button's tool tip while this action is chosen.
    var buttonToolTip: String {
        switch self {
        case .showHistory: "Drop content on a reaction to save it. Click a reaction to open its history."
        case .saveClipboard: "Drop content on a reaction to save it. Click a reaction to save the clipboard."
        }
    }
}

/// Carries out a click on a reaction of the button, as the person's setting says.
@MainActor
final class ClickController {
    let preferences: Preferences
    let captureController: CaptureController
    /// The clipboard a click saves.
    let pasteboard: NSPasteboard

    /// Opens the history at the clicked reaction.
    var showHistory: (Reaction) -> Void = { _ in }
    /// Tells the person what a request to save the clipboard came to.
    var showClipboardSaveOutcome: (ClipboardSaveOutcome, Reaction) -> Void = { _, _ in }

    init(preferences: Preferences, captureController: CaptureController, pasteboard: NSPasteboard = .general) {
        self.preferences = preferences
        self.captureController = captureController
        self.pasteboard = pasteboard
    }

    func click(on reaction: Reaction) {
        switch preferences.clickAction {
        case .showHistory:
            showHistory(reaction)
        case .saveClipboard:
            showClipboardSaveOutcome(captureController.saveClipboard(pasteboard, under: reaction), reaction)
        }
    }
}
