// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import Observation
import SwiftUI

/// A pane of the Settings window.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, button, reactions, browser, recording, rates, storage, archive, indexing

    var id: String { rawValue }

    /// The ideal width of each detail pane.
    static let width: CGFloat = 540
    /// The width of the Settings sidebar column, wide enough for every label without truncation.
    static let sidebarWidth: CGFloat = 210
    /// The default window width: sidebar + divider + detail pane.
    static let windowWidth: CGFloat = sidebarWidth + 1 + width
    /// Minimum resizable content size so controls never clip.
    static let minimumSize = NSSize(width: 660, height: 440)

    /// Keep the Settings window comfortably inside a laptop display without vertical sprawl.
    @MainActor static var maximumHeight: CGFloat {
        max(440, (NSScreen.main?.visibleFrame.height ?? 800) - 140)
    }

    @MainActor static var defaultHeight: CGFloat {
        min(540, maximumHeight)
    }

    static func visiblePanes(isLicensed: Bool) -> [SettingsPane] {
        SettingsGroup.allCases.flatMap { $0.panes(showingIndexing: isLicensed) }
    }

    var title: String {
        switch self {
        case .general: String(localized: "General", bundle: .module)
        case .button: String(localized: "Button & Clipboard", bundle: .module)
        case .reactions: String(localized: "Reactions", bundle: .module)
        case .browser: String(localized: "Browser", bundle: .module)
        case .recording: String(localized: "Site Recording", bundle: .module)
        case .rates: String(localized: "Rates", bundle: .module, comment: "How often a reaction is given: a settings pane")
        case .storage: String(localized: "Storage & Custody", bundle: .module)
        case .archive: String(localized: "Import & Export", bundle: .module)
        case .indexing: String(localized: "Search & Indexing", bundle: .module)
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .button: "cursorarrow.click.2"
        case .reactions: "face.smiling"
        case .browser: "globe"
        case .recording: "record.circle"
        case .rates: "chart.xyaxis.line"
        case .storage: "externaldrive"
        case .archive: "arrow.up.arrow.down"
        case .indexing: "magnifyingglass"
        }
    }
}

/// Visual sidebar groupings for the Settings window.
enum SettingsGroup: String, CaseIterable, Identifiable {
    case application, browser, archive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .application: String(localized: "Application", bundle: .module)
        case .browser: String(localized: "Browser", bundle: .module)
        case .archive: String(localized: "Archive", bundle: .module)
        }
    }

    func panes(showingIndexing: Bool) -> [SettingsPane] {
        switch self {
        case .application: [.general, .button, .reactions]
        case .browser: [.browser, .recording, .rates]
        case .archive: showingIndexing ? [.storage, .archive, .indexing] : [.storage, .archive]
        }
    }
}

@MainActor
@Observable
final class SettingsNavigation {
    var selectedPane: SettingsPane = .general
}

/// The window the application's settings live in: a stable, resizable macOS sidebar
/// window with focused, vertically compact panes grouped by Application, Browser, and Archive.
final class SettingsWindow: NSWindow {
    private let navigation = SettingsNavigation()
    private let loginItemController: LoginItemController
    private let updateController: UpdateController
    private let browserConnection: BrowserConnection
    private let rates: ReactionRateModel
    private let features: ProFeatures
    private let desktop: Desktop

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
        features: ProFeatures = ProFeatures(capabilities: .openSource),
        archiveController: ArchiveSettingsController? = nil,
        discordWebhooks: DiscordWebhookController? = nil,
        registrationStatus: (() -> BrowserIntegration.RegistrationStatus)? = nil,
        isClipboardShortcutAvailable: Bool = true,
        desktop: Desktop = .live,
        chooseReactions: @escaping () -> Void = {},
        showGettingStarted: (() -> Void)? = nil,
        unregisterFromBrowsers: @escaping () throws -> BrowserIntegration.Installation = { try BrowserIntegration.uninstall() },
        registerWithBrowsers: @escaping () throws -> BrowserIntegration.Installation
    ) {
        self.desktop = desktop
        self.features = features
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
            features: features
        )
        let discordWebhooks = discordWebhooks ?? DiscordWebhookController(settings: settings)
        self.loginItemController = loginItemController
        self.updateController = updateController
        self.browserConnection = browserConnection
        self.rates = rates

        let initialSize = NSSize(width: SettingsPane.windowWidth, height: SettingsPane.defaultHeight)
        super.init(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        title = SettingsPane.general.title
        contentMinSize = SettingsPane.minimumSize

        let rootView = SettingsWindowView(
            navigation: navigation,
            catalog: catalog,
            clickController: clickController,
            buttonOrientation: buttonOrientation,
            clipboardOrigin: clipboardOrigin,
            storeLocation: storeLocation,
            browserConnection: browserConnection,
            recordingController: recordingController,
            captureBar: captureBar,
            rates: rates,
            loginItemController: loginItemController,
            updateController: updateController,
            features: features,
            archiveController: archiveController,
            discordWebhooks: discordWebhooks,
            isClipboardShortcutAvailable: isClipboardShortcutAvailable,
            chooseReactions: chooseReactions,
            showGettingStarted: showGettingStarted,
            onSelectPane: { [weak self] selected in
                self?.didSelectPane(selected)
            }
        )
        .environment(\.desktop, desktop)

        let hosting = NSHostingController(rootView: rootView)
        // Never let a pane's ScrollView or Form resize the Settings window frame.
        hosting.sizingOptions = []
        contentViewController = hosting
        setContentSize(initialSize)
        center()
    }

    /// The pane shown.
    var pane: SettingsPane {
        get { navigation.selectedPane }
        set {
            let resolved: SettingsPane = (newValue == .indexing && !features.isLicensed) ? .archive : newValue
            if navigation.selectedPane != resolved {
                navigation.selectedPane = resolved
            }
            didSelectPane(resolved)
        }
    }

    /// Visible panes currently shown in the sidebar for the active license state.
    var visiblePanes: [SettingsPane] {
        SettingsPane.visiblePanes(isLicensed: features.isLicensed)
    }

    private func didSelectPane(_ selected: SettingsPane) {
        title = selected.title
        // A pane shown is not a field chosen: a reaction's name selected unasked would be
        // replaced by whatever was typed next.
        makeFirstResponder(nil)
        switch selected {
        case .general:
            loginItemController.refresh()
        case .browser:
            browserConnection.inspectRegistration()
        case .rates:
            rates.reload()
        default:
            break
        }
    }
}

private struct SettingsWindowView: View {
    @Bindable var navigation: SettingsNavigation
    let catalog: ReactionCatalog
    let clickController: ClickController
    let buttonOrientation: OrientationController
    let clipboardOrigin: ClipboardOriginController
    let storeLocation: StoreLocationController
    let browserConnection: BrowserConnection
    let recordingController: RecordingController
    let captureBar: CaptureBarController
    let rates: ReactionRateModel
    let loginItemController: LoginItemController
    let updateController: UpdateController
    var features: ProFeatures
    let archiveController: ArchiveSettingsController
    let discordWebhooks: DiscordWebhookController
    let isClipboardShortcutAvailable: Bool
    let chooseReactions: () -> Void
    let showGettingStarted: (() -> Void)?
    let onSelectPane: (SettingsPane) -> Void

    @FocusState private var focusedSidebarPane: SettingsPane?

    private var visiblePanes: [SettingsPane] {
        SettingsPane.visiblePanes(isLicensed: features.isLicensed)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: SettingsPane.sidebarWidth)
                .frame(maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: navigation.selectedPane) { _, next in
            onSelectPane(next)
        }
        .onChange(of: features.isLicensed) { _, licensed in
            if !licensed && navigation.selectedPane == .indexing {
                navigation.selectedPane = .archive
            }
        }
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(SettingsGroup.allCases) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 2)
                        ForEach(group.panes(showingIndexing: features.isLicensed)) { pane in
                            sidebarRow(for: pane)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func sidebarRow(for pane: SettingsPane) -> some View {
        let isSelected = navigation.selectedPane == pane
        let showsAttention = pane == .recording && recordingController.showsNotice
        return Button {
            navigation.selectedPane = pane
        } label: {
            HStack(spacing: 8) {
                Image(systemName: pane.symbolName)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                Text(pane.title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if showsAttention {
                    Circle()
                        .fill(isSelected ? Color.white : Color.accentColor)
                        .frame(width: 7, height: 7)
                        .accessibilityLabel(String(localized: "Recording notice pending", bundle: .module))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? Color.accentColor : Color.clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .focused($focusedSidebarPane, equals: pane)
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            let panes = visiblePanes
            guard let index = panes.firstIndex(of: pane) else { return .ignored }
            let nextIndex = index + (press.key == .upArrow ? -1 : 1)
            guard panes.indices.contains(nextIndex) else { return .ignored }
            let target = panes[nextIndex]
            navigation.selectedPane = target
            focusedSidebarPane = target
            return .handled
        }
        .accessibilityLabel(pane.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var detail: some View {
        switch navigation.selectedPane {
        case .general:
            GeneralSettingsView(
                storeLocation: storeLocation,
                loginItem: loginItemController,
                updates: updateController,
                features: features,
                showGettingStarted: showGettingStarted
            )
        case .button:
            ButtonClipboardSettingsView(
                catalog: catalog,
                clickController: clickController,
                buttonOrientation: buttonOrientation,
                clipboardOrigin: clipboardOrigin,
                isClipboardShortcutAvailable: isClipboardShortcutAvailable
            )
        case .reactions:
            ReactionsView(
                catalog: catalog,
                webhooks: discordWebhooks,
                chooseReactions: chooseReactions,
                fillsHeight: true
            )
        case .browser:
            BrowserSettingsView(
                connection: browserConnection,
                captureBar: captureBar
            )
        case .recording:
            SiteRecordingSettingsView(recording: recordingController, catalog: catalog)
        case .rates:
            RatesSettingsView(recording: recordingController, rates: rates)
        case .storage:
            StorageCustodyView(
                storeProvider: { catalog.store },
                settings: catalog.settings,
                onRebuildCatalogCache: { catalog.session.requestReload(preparing: false) }
            )
        case .archive:
            ArchiveSettingsView(controller: archiveController)
        case .indexing:
            SearchIndexingSettingsView(controller: archiveController)
        }
    }
}
