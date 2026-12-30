// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import Observation

/// What a click on a reaction of the button does.
enum ClickAction: String, CaseIterable {
    case showHistory = "show-history"
    case saveClipboard = "save-clipboard"

    /// The action's name in the settings, completing "Clicking the button".
    var title: String {
        switch self {
        case .showHistory: String(localized: "Opens History", bundle: .module)
        case .saveClipboard: String(localized: "Saves the clipboard", bundle: .module)
        }
    }

    /// The button's tool tip while this action is chosen.
    var buttonToolTip: String {
        switch self {
        case .showHistory: String(localized: "Drop content on a reaction to save it. Click a reaction to open its history.", bundle: .module)
        case .saveClipboard: String(localized: "Drop content on a reaction to save it. Click a reaction to save the clipboard.", bundle: .module)
        }
    }
}

/// Carries out a click on a reaction of the button, as the person's setting says, and
/// is where that setting is changed.
@MainActor
@Observable
final class ClickController {
    let preferences: Preferences
    let captureController: CaptureController
    /// The clipboard a click saves.
    let pasteboard: NSPasteboard
    private let setting: ObservableSetting<ClickAction>

    /// Opens the history at the clicked reaction.
    @ObservationIgnored var showHistory: (Reaction) -> Void = { _ in }
    /// Tells the person what a request to save the clipboard came to.
    @ObservationIgnored var showClipboardSaveOutcome: (ClipboardSaveOutcome, Reaction) -> Void = { _, _ in }
    /// Told what a click does from now on, when the person chooses it here.
    var clickActionDidChange: (ClickAction) -> Void {
        get { setting.onChange }
        set { setting.onChange = newValue }
    }

    /// What a click does. It is kept in the preferences and read from them at each
    /// click, so nothing here can disagree with them.
    var clickAction: ClickAction {
        get { setting.value }
        set { setting.value = newValue }
    }

    init(preferences: Preferences, captureController: CaptureController, pasteboard: NSPasteboard = .general) {
        self.preferences = preferences
        self.captureController = captureController
        self.pasteboard = pasteboard
        self.setting = ObservableSetting(
            read: { preferences.clickAction },
            write: { preferences.clickAction = $0 }
        )
    }

    func click(on reaction: Reaction) {
        switch clickAction {
        case .showHistory:
            showHistory(reaction)
        case .saveClipboard:
            showClipboardSaveOutcome(captureController.saveClipboard(pasteboard, under: reaction), reaction)
        }
    }
}
