// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// A pane of the Settings window.
enum SettingsPane: String, CaseIterable {
    case general, reactions, browser, rates, archive

    /// The width of every pane, so the window keeps its width from one to the next.
    static let width: CGFloat = 540

    var title: String {
        switch self {
        case .general: "General"
        case .reactions: "Reactions"
        case .browser: "Browser"
        case .rates: "Rates"
        case .archive: "Import & Export"
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .reactions: "face.smiling"
        case .browser: "globe"
        case .rates: "chart.xyaxis.line"
        case .archive: "arrow.up.arrow.down"
        }
    }
}

/// The window the application's settings are in, one pane to each kind: what the
/// button does and how reactions are drawn, the reactions themselves, and the
/// connection to the browsers with what is recorded of what is done in them, and the
/// rates of reactions given to the posts seen. The panes are chosen in the toolbar, as in the system's
/// own applications; the window is titled by the pane shown and as tall as it needs.
final class SettingsWindow: NSWindow {
    private let panes = PaneController()
    private let loginItemController: LoginItemController
    private let updateController: UpdateController
    private let desktop: Desktop

    /// - Parameters:
    ///   - storeLocation: the store's folder and the change of it; nil for one over the
    ///     folder the application would open with.
    ///   - browserConnection: the registration with the browsers and the extension's
    ///     connection; nil for one that registers with `registerWithBrowsers`.
    ///   - recordingController: which external reactions are recorded; nil for one
    ///     over the preferences the click controller keeps its setting in.
    ///   - buttonOrientation: whether the button opens in a row or a column; nil for
    ///     one over the preferences the click controller keeps its setting in.
    ///   - captureBar: unified pointer capture bar configuration shared with the browser
    ///     extension; nil for one over the host settings store.
    ///   - clipboardOrigin: whether the origin of the clipboard is noted; nil for one
    ///     over those same preferences.
    ///   - rates: the counts the Rates pane shows; nil for those in the file the
    ///     browser's host adds to.
    ///   - loginItemController: manages Start at Login; nil for the system login item.
    ///   - updateController: manages app updates; nil for an unconfigured controller.
    ///   - registrationStatus: inspects existing browser host manifests when the
    ///     Browser pane appears; nil to leave registration status unread until clicked.
    ///   - isClipboardShortcutAvailable: whether the system let the application have
    ///     the keys that save the clipboard; the General pane says so where it did not.
    ///   - desktop: what the panes ask the desktop for, as showing the store in the
    ///     Finder; every pane's view reads it from its environment.
    ///   - chooseReactions: opens the choosing of the button's reactions, which the
    ///     Reactions pane leads to.
    ///   - registerWithBrowsers: registers the application with the browsers in use
    ///     and says which, as `BrowserIntegration.install` does.
    init(
        catalog: ReactionCatalog,
        clickController: ClickController,
        storeLocation: StoreLocationController? = nil,
        browserConnection: BrowserConnection? = nil,
        recordingController: RecordingController? = nil,
        buttonOrientation: OrientationController? = nil,
        captureBar: CaptureBarController? = nil,
        clipboardOrigin: ClipboardOriginController? = nil,
        rates: ReactionRateModel? = nil,
        loginItemController: LoginItemController? = nil,
        updateController: UpdateController? = nil,
        license: any LicenseProviding = NoOpLicenseProvider(),
        archiveController: ArchiveSettingsController? = nil,
        discordWebhooks: DiscordWebhookController? = nil,
        registrationStatus: (() -> BrowserIntegration.RegistrationStatus)? = nil,
        isClipboardShortcutAvailable: Bool = true,
        desktop: Desktop = .live,
        chooseReactions: @escaping () -> Void = {},
        showGettingStarted: (() -> Void)? = nil,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        semantic: any SemanticScoring = NoOpSemanticScorer(),
        indexing: any StoreIndexing = NoOpStoreIndexer(),
        markdownExport: any MarkdownExporting = NoOpMarkdownExporter(),
        backlogRescue: any BacklogRescuing = NoOpBacklogRescuer(),
        unregisterFromBrowsers: @escaping () throws -> BrowserIntegration.Installation = { try BrowserIntegration.uninstall() },
        registerWithBrowsers: @escaping () throws -> BrowserIntegration.Installation
    ) {
        self.desktop = desktop
        let settings = catalog.settings
        let recordingController = recordingController ?? RecordingController(settings: settings, preferences: clickController.preferences)
        let buttonOrientation = buttonOrientation ?? OrientationController.button(clickController.preferences)
        let captureBar = captureBar ?? CaptureBarController(settings: settings)
        let clipboardOrigin = clipboardOrigin ?? ClipboardOriginController(settings: settings)
        let storeLocation = storeLocation ?? StoreLocationController(directory: catalog.store.rootDirectory, setting: StoreLocationSetting(settings: settings))
        let browserConnection = browserConnection
            ?? BrowserConnection(settings: settings, registrationStatus: registrationStatus, unregister: unregisterFromBrowsers, register: registerWithBrowsers)
        let rates = rates ?? ReactionRateModel(file: .located(in: BrowserIntegration.supportDirectory()))
        let loginItemController = loginItemController ?? LoginItemController()
        let updateController = updateController ?? UpdateController()
        let archiveController = archiveController ?? ArchiveSettingsController(
            storeProvider: { catalog.store },
            settings: settings,
            enrichment: enrichment,
            semantic: semantic,
            indexing: indexing,
            markdownExport: markdownExport,
            backlogRescue: backlogRescue,
            license: license
        )
        let discordWebhooks = discordWebhooks ?? DiscordWebhookController(settings: settings)
        self.loginItemController = loginItemController
        self.updateController = updateController
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: SettingsPane.width, height: 300),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        toolbarStyle = .preference
        panes.tabStyle = .toolbar
        panes.onSelectPane = { [weak loginItemController] selected in
            if selected == .general { loginItemController?.refresh() }
        }
        for pane in SettingsPane.allCases {
            let controller: NSViewController
            switch pane {
            case .general:
                controller = hosting(
                    GeneralSettingsView(
                        catalog: catalog,
                        clickController: clickController,
                        buttonOrientation: buttonOrientation,
                        clipboardOrigin: clipboardOrigin,
                        storeLocation: storeLocation,
                        loginItem: loginItemController,
                        updates: updateController,
                        license: license,
                        indexing: indexing,
                        isClipboardShortcutAvailable: isClipboardShortcutAvailable,
                        showGettingStarted: showGettingStarted
                    ),
                    as: pane
                )
            case .reactions:
                controller = hosting(
                    ReactionsView(catalog: catalog, webhooks: discordWebhooks, chooseReactions: chooseReactions),
                    as: pane
                )
            case .browser:
                controller = hosting(
                    BrowserSettingsView(
                        recording: recordingController,
                        connection: browserConnection,
                        captureBar: captureBar
                    ),
                    as: pane
                )
            case .rates:
                controller = hosting(RatesSettingsView(recording: recordingController, rates: rates), as: pane)
            case .archive:
                controller = hosting(
                    ArchiveSettingsView(
                        controller: archiveController,
                        license: archiveController.license.isConfigured ? nil : license
                    ),
                    as: pane
                )
            }
            let item = NSTabViewItem(viewController: controller)
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.symbolName, accessibilityDescription: nil)
            panes.addTabViewItem(item)
        }
        contentViewController = panes
        panes.fitWindowToSelectedPane(animating: false)
        center()
    }

    /// The pane shown.
    var pane: SettingsPane {
        get { SettingsPane.allCases[panes.selectedTabViewItemIndex] }
        set {
            guard let index = SettingsPane.allCases.firstIndex(of: newValue) else { return }
            panes.selectedTabViewItemIndex = index
        }
    }

    /// A pane's view in a controller. A pane that comes to need another height, as the
    /// reactions do when one is added, takes the window with it.
    private func hosting(_ view: some View, as pane: SettingsPane) -> NSViewController {
        NSHostingController(rootView: view.environment(\.desktop, desktop).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak panes] height in
            panes?.fitWindow(to: pane, ofHeight: height)
        })
    }

    /// Shows the panes and keeps the window titled by the one shown and as tall as it.
    private final class PaneController: NSTabViewController {
        var onSelectPane: ((SettingsPane) -> Void)?

        override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
            super.tabView(tabView, didSelect: tabViewItem)
            fitWindowToSelectedPane(animating: view.window?.isVisible == true)
            releaseKeyboard()
            if SettingsPane.allCases.indices.contains(selectedTabViewItemIndex) {
                onSelectPane?(SettingsPane.allCases[selectedTabViewItemIndex])
            }
        }

        override func viewDidAppear() {
            super.viewDidAppear()
            releaseKeyboard()
        }

        /// Takes the keyboard from whatever the window gave it to on its own. A pane
        /// shown is not a field chosen: a reaction's name selected unasked would be
        /// replaced by whatever was typed next.
        private func releaseKeyboard() {
            view.window?.makeFirstResponder(nil)
        }

        /// Makes the window as tall as a pane has come to be, if it is the pane shown.
        func fitWindow(to pane: SettingsPane, ofHeight height: CGFloat) {
            guard SettingsPane.allCases.firstIndex(of: pane) == selectedTabViewItemIndex, height > 0 else { return }
            fitWindowToSelectedPane(animating: false, height: height)
        }

        /// Titles the window by the pane shown and makes it the pane's size, leaving
        /// its title bar where it is: the window grows and shrinks at the bottom.
        ///
        /// - Parameter height: the height the pane has come to be; nil to ask its view
        ///   what it needs, as when the pane has only now been chosen.
        func fitWindowToSelectedPane(animating: Bool, height: CGFloat? = nil) {
            guard let window = view.window, tabViewItems.indices.contains(selectedTabViewItemIndex) else { return }
            let item = tabViewItems[selectedTabViewItemIndex]
            window.title = item.label
            guard let pane = item.viewController else { return }
            pane.view.layoutSubtreeIfNeeded()
            let size = NSSize(width: SettingsPane.width, height: max(height ?? pane.view.fittingSize.height, 1))
            var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
            frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
            window.setFrame(frame, display: true, animate: animating)
        }
    }
}
