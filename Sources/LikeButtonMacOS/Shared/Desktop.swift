// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import SwiftUI

/// What the application asks of the desktop around it: to open an address, show a
/// file in the Finder, have a picture or a folder chosen, present an error and drive
/// Quick Look. A test gives its own, and sees what was asked.
struct Desktop: Sendable {
    var openURL: @MainActor @Sendable (URL) -> Void
    var revealInFinder: @MainActor @Sendable ([URL]) -> Void
    var choosePicture: @MainActor @Sendable (_ title: String) -> URL?
    var chooseFolder: @MainActor @Sendable (_ startingAt: URL?) -> URL?
    var presentError: @MainActor @Sendable (any Error) -> Void
    var reloadQuickLook: @MainActor @Sendable () -> Void
    var toggleQuickLook: @MainActor @Sendable () -> Void

    init(
        openURL: @escaping @MainActor @Sendable (URL) -> Void = { NSWorkspace.shared.open($0) },
        revealInFinder: @escaping @MainActor @Sendable ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) },
        choosePicture: @escaping @MainActor @Sendable (_ title: String) -> URL? = Self.defaultChoosePicture,
        chooseFolder: @escaping @MainActor @Sendable (_ startingAt: URL?) -> URL? = { StoreFolderPanel.chosenFolder(startingAt: $0) },
        presentError: @escaping @MainActor @Sendable (any Error) -> Void = { NSAlert(error: $0).runModal() },
        reloadQuickLook: @escaping @MainActor @Sendable () -> Void = { QuickLook.reloadIfVisible() },
        toggleQuickLook: @escaping @MainActor @Sendable () -> Void = { QuickLook.toggle() }
    ) {
        self.openURL = openURL
        self.revealInFinder = revealInFinder
        self.choosePicture = choosePicture
        self.chooseFolder = chooseFolder
        self.presentError = presentError
        self.reloadQuickLook = reloadQuickLook
        self.toggleQuickLook = toggleQuickLook
    }

    static let live = Desktop()

    @MainActor
    private static func defaultChoosePicture(for title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose a picture for \(title)", bundle: .module)
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// A view reads the desktop from its environment, where the window that hosts it put
/// the one the application's parts were made with (see `SettingsWindow`).
private struct DesktopKey: EnvironmentKey {
    static let defaultValue = Desktop.live
}

extension EnvironmentValues {
    var desktop: Desktop {
        get { self[DesktopKey.self] }
        set { self[DesktopKey.self] = newValue }
    }
}
