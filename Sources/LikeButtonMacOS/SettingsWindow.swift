import AppKit
import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// A pane of the Settings window.
enum SettingsPane: String, CaseIterable {
    case general, reactions, browser, rates

    /// The width of every pane, so the window keeps its width from one to the next.
    static let width: CGFloat = 540

    var title: String {
        switch self {
        case .general: "General"
        case .reactions: "Reactions"
        case .browser: "Browser"
        case .rates: "Rates"
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .reactions: "face.smiling"
        case .browser: "globe"
        case .rates: "chart.xyaxis.line"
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

    /// - Parameters:
    ///   - storeLocation: the store's folder and the change of it; nil for one over the
    ///     folder the application would open with.
    ///   - browserConnection: the registration with the browsers and the extension's
    ///     connection; nil for one that registers with `registerWithBrowsers`.
    ///   - recordingController: which external reactions are recorded; nil for one
    ///     over the preferences the click controller keeps its setting in.
    ///   - buttonOrientation: whether the button opens in a row or a column; nil for
    ///     one over the preferences the click controller keeps its setting in.
    ///   - reactionBarOrientation: whether the reaction bar in the browser is laid out
    ///     in a row or a column; nil for one over those same preferences.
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
        reactionBarOrientation: OrientationController? = nil,
        clipboardOrigin: ClipboardOriginController? = nil,
        rates: ReactionRateModel? = nil,
        loginItemController: LoginItemController? = nil,
        updateController: UpdateController? = nil,
        registrationStatus: (() -> BrowserIntegration.RegistrationStatus)? = nil,
        isClipboardShortcutAvailable: Bool = true,
        chooseReactions: @escaping () -> Void = {},
        registerWithBrowsers: @escaping () throws -> BrowserIntegration.Installation
    ) {
        let settings = catalog.settings
        let recordingController = recordingController ?? RecordingController(settings: settings, preferences: clickController.preferences)
        let buttonOrientation = buttonOrientation ?? OrientationController.button(clickController.preferences)
        let reactionBarOrientation = reactionBarOrientation ?? OrientationController.reactionBar(settings)
        let clipboardOrigin = clipboardOrigin ?? ClipboardOriginController(settings: settings)
        let storeLocation = storeLocation ?? StoreLocationController(directory: catalog.store.rootDirectory, setting: StoreLocationSetting(settings: settings))
        let browserConnection = browserConnection
            ?? BrowserConnection(settings: settings, register: registerWithBrowsers)
        let rates = rates ?? ReactionRateModel(file: .located(in: BrowserIntegration.supportDirectory()))
        let loginItemController = loginItemController ?? LoginItemController()
        let updateController = updateController ?? UpdateController()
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
                        reactionBarOrientation: reactionBarOrientation,
                        clipboardOrigin: clipboardOrigin,
                        storeLocation: storeLocation,
                        loginItem: loginItemController,
                        updates: updateController,
                        isClipboardShortcutAvailable: isClipboardShortcutAvailable
                    ),
                    as: pane
                )
            case .reactions:
                controller = hosting(ReactionsView(catalog: catalog, chooseReactions: chooseReactions), as: pane)
            case .browser:
                controller = hosting(
                    BrowserSettingsView(
                        recording: recordingController,
                        connection: browserConnection,
                        registrationStatus: registrationStatus
                    ),
                    as: pane
                )
            case .rates:
                controller = hosting(RatesSettingsView(recording: recordingController, rates: rates), as: pane)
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
        NSHostingController(rootView: view.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak panes] height in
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

// MARK: - General

/// The General pane: what a click on the button does, whether it and the reaction bar
/// in the browser open in a row or a column, how reactions are drawn, the keys that
/// save the clipboard, whether it is noted where the clipboard came from, and the
/// folder the items are kept in.
struct GeneralSettingsView: View {
    @Bindable var catalog: ReactionCatalog
    @Bindable var clickController: ClickController
    @Bindable var buttonOrientation: OrientationController
    @Bindable var reactionBarOrientation: OrientationController
    @Bindable var clipboardOrigin: ClipboardOriginController
    @Bindable var storeLocation: StoreLocationController
    @Bindable var loginItem: LoginItemController
    @Bindable var updates: UpdateController
    /// Whether the system let the application have the keys that save the clipboard.
    var isClipboardShortcutAvailable = true

    /// What the pane says of the reaction bar in the browser.
    static let reactionBarNote = "Beside the pointer when you right-click in the browser. The extension’s toolbar button has the same choice."

    /// What the pane says of noting where the clipboard came from.
    static let clipboardOriginNote = "A clipboard you save then says which application it was copied in, and which page where the browser extension can read the site. Nothing you copy is read or kept until you save it."

    /// The keys that save the clipboard under the first reaction, as a menu writes them.
    static let clipboardShortcutTitle = "⌃⌥⌘L"

    /// What the pane says of those keys: what they do, or, when the system did not let
    /// the application have them, that they do nothing here and what does it in their place.
    /// It names no cause: the system gives no reason, and another application that has
    /// the same keys is not one, since a press then reaches both.
    static func clipboardShortcutNote(isAvailable: Bool) -> String {
        isAvailable
            ? "Under the first reaction, from any application."
            : "The system refused these keys, so they do nothing here. Save Clipboard As in the menu bar item saves it all the same."
    }

    var body: some View {
        Form {
            Section("Button") {
                Picker("Clicking the button", selection: $clickController.clickAction) {
                    ForEach(ClickAction.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("The button opens", selection: $buttonOrientation.orientation) {
                    ForEach(Orientation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker(selection: $reactionBarOrientation.orientation) {
                    ForEach(Orientation.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    Text("The reaction bar opens")
                    Text(Self.reactionBarNote)
                }
                .pickerStyle(.segmented)
                Picker(selection: $catalog.symbolStyle) {
                    ForEach(SymbolStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    Text("Show reactions as")
                    Text("On the button, in the menus, in the history and in the browser.")
                }
                .pickerStyle(.segmented)
                LabeledContent {
                    Text(Self.clipboardShortcutTitle)
                        .accessibilityLabel("Control-Option-Command-L")
                        .foregroundStyle(isClipboardShortcutAvailable ? .primary : .secondary)
                } label: {
                    Text("Save the clipboard")
                    Text(Self.clipboardShortcutNote(isAvailable: isClipboardShortcutAvailable))
                }
                Toggle(isOn: $clipboardOrigin.isNoting) {
                    Text("Note where copies come from")
                    Text(Self.clipboardOriginNote)
                }
            }
            Section("Items") {
                LabeledContent {
                    if storeLocation.isMoving {
                        ProgressView().controlSize(.small)
                    } else {
                        HStack(spacing: 8) {
                            Button("Show in Finder") { storeLocation.showInFinder() }
                            Button("Change…") { storeLocation.chooseFolder() }
                        }
                    }
                } label: {
                    Text("Kept in")
                    Text(storeLocation.isMoving ? "Moving your items…" : storeLocation.displayedPath)
                        .textSelection(.enabled)
                }
                if storeLocation.isInGuardedFolder {
                    Text("macOS may ask once to let your browser use this folder, the first time it saves there.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section("Application") {
                Toggle(isOn: $loginItem.isEnabled) {
                    Text("Start at login")
                    Text("Opens the floating button when you sign in.")
                }
                if let note = loginItem.statusNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if loginItem.needsSystemSettingsApproval {
                    Button("Open Login Items…") { loginItem.openSystemSettings() }
                }
                LabeledContent {
                    HStack(spacing: 12) {
                        Toggle("Automatic", isOn: $updates.automaticallyChecksForUpdates)
                            .toggleStyle(.checkbox)
                            .disabled(!updates.isConfigured || !updates.isStarted)
                        Button(updates.settingsActionTitle) { updates.checkForUpdates() }
                            .disabled(!updates.canCheckForUpdates)
                    }
                } label: {
                    Text(updates.settingsRowTitle)
                    Text(updates.statusNote)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsPane.width)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Browser

/// What registering the application with the browsers came to, as the Browser pane
/// says it.
enum BrowserRegistrationOutcome: Equatable {
    /// Registered with the named browsers.
    case registered([String])
    case noBrowserFound
    /// Existing manifests point to another copy of the application.
    case registeredElsewhere([String])
    /// Existing manifests point to this copy, but lack a newly added extension origin.
    case outdatedOrigins([String])
    /// The reason it could not be done.
    case failed(String)

    /// Registers and says what came of it.
    init(registering register: () throws -> BrowserIntegration.Installation) {
        do {
            let names = try register().browserNames
            self = names.isEmpty ? .noBrowserFound : .registered(names)
        } catch {
            self = .failed(error.localizedDescription)
        }
    }

    init?(status: BrowserIntegration.RegistrationStatus) {
        switch status {
        case .registered(let names):
            self = .registered(names)
        case .partiallyRegistered(let registered, _):
            self = .registered(registered)
        case .registeredElsewhere(let names, _, _):
            self = .registeredElsewhere(names)
        case .outdatedOrigins(let names):
            self = .outdatedOrigins(names)
        case .notRegistered, .noBrowserFound:
            return nil
        }
    }

    var message: String {
        switch self {
        case .registered(let names): "Registered with \(names.formatted(.list(type: .and)))."
        case .noBrowserFound: "No supported browser was found."
        case .registeredElsewhere: "Registered to another copy of the application. Click Register to use this copy."
        case .outdatedOrigins: "Browser registration is out of date. Click Register to update it."
        case .failed(let reason): "The application could not be registered: \(reason)"
        }
    }

    /// Whether the application is now registered with a browser.
    var isRegistered: Bool {
        if case .registered = self { true } else { false }
    }
}

/// The Browser pane: registering the application with the browsers, what is left to
/// do in the browser itself, and what is recorded of the reactions given on sites.
struct BrowserSettingsView: View {
    @Bindable var recording: RecordingController
    @Bindable var connection: BrowserConnection
    let registrationStatus: (() -> BrowserIntegration.RegistrationStatus)?

    /// What the pane says of the records it has switches for.
    static let recordNote = "Each one is filed in the history as a copy of what you reacted to, its pictures and videos or its words, or else as a link. Taking one back moves it to the Trash. Nothing is recorded in a private window. The extension’s toolbar button has the same switches."

    /// What stands over the sites, each with the gestures recorded on it.
    static let sitesTitle = "On Each Site"

    /// What the switch over every record is called, here and in the menu.
    static let recordingTitle = "Record Reactions Given on Sites"

    /// The notice a person answers once: everything is recorded unless they say not,
    /// so they are told, where the browser is connected, and given the way out.
    static let noticeTitle = "Reactions you give on sites are recorded"
    static var noticeText: String {
        let gestures = ExternalReaction.Gesture.allCases.map { $0.recordTitle.lowercased() }.formatted(.list(type: .and))
        let sites = ExternalReaction.Site.allCases.map(\.name).formatted(.list(type: .and))
        return "The \(gestures) you give on \(sites) are filed in the history as you give them. Turn that off here or in the menu bar at any time."
    }

    init(
        recording: RecordingController,
        connection: BrowserConnection,
        registrationStatus: (() -> BrowserIntegration.RegistrationStatus)? = nil
    ) {
        self.recording = recording
        self.connection = connection
        self.registrationStatus = registrationStatus
    }

    /// An external reaction's own switch, as a toggle reads and sets it.
    private func includes(_ external: ExternalReaction) -> Binding<Bool> {
        Binding { recording.includes(external) } set: { recording.setIncluded(external, $0) }
    }

    private var notice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(Self.noticeTitle).fontWeight(.semibold)
            } icon: {
                Image(systemName: "info.circle.fill").foregroundStyle(Color.accentColor)
            }
            Text(Self.noticeText)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Don’t Record") { recording.isRecording = false }
                Button("Keep Recording") { recording.keepRecording() }
            }
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Button("Register") { connection.registerWithBrowsers() }
                } label: {
                    Text("Register with browsers")
                    Text("Lets the browser extension save through this application. Google Chrome, Brave, Chromium and Microsoft Edge are supported. Registration updates automatically if the application is moved.")
                }
                if let registration = connection.registration {
                    RegistrationLabel(registration: registration)
                }
                // Then, in the browser: the extension, and word of it once it is there.
                ExtensionInstallationView(connection: connection)
            }
            Section {
                if recording.showsNotice { notice }
                Toggle(isOn: $recording.isRecording) {
                    Text(Self.recordingTitle)
                    Text("What you give with a site’s own control. Off, nothing is recorded, and each choice below stays as it is.")
                }
            }
            // A row for each site, with a switch for each gesture given on it. One
            // section to a site made a pane taller than a screen once there were six.
            Section {
                ForEach(ExternalReaction.Site.allCases, id: \.self) { site in
                    LabeledContent(site.name) {
                        HStack(spacing: 16) {
                            ForEach(ExternalReaction.reactions(on: site), id: \.self) { external in
                                Toggle(external.gesture.recordTitle, isOn: includes(external))
                                    .toggleStyle(.checkbox)
                                    .accessibilityLabel(external.recordTitle)
                            }
                        }
                    }
                }
                .disabled(!recording.isRecording)
            } header: {
                Text(Self.sitesTitle)
            } footer: {
                Text(Self.recordNote)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsPane.width)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            if let registrationStatus, let status = BrowserRegistrationOutcome(status: registrationStatus()) {
                connection.registration = status
            }
            connection.contactDidChangeElsewhere()
        }
    }
}

/// What a registration with the browsers came to, with a mark of whether it is done.
struct RegistrationLabel: View {
    let registration: BrowserRegistrationOutcome

    var body: some View {
        Label {
            Text(registration.message)
        } icon: {
            Image(systemName: registration.isRegistered ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(registration.isRegistered ? Color.green : Color.yellow)
        }
    }
}

/// How the extension is got, until it has reached the application, and whether it has.
struct ExtensionInstallationView: View {
    @Bindable var connection: BrowserConnection

    var body: some View {
        // Read again every half minute, so "connected" lapses as the contact ages.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            VStack(alignment: .leading, spacing: 10) {
                if !connection.isConnected {
                    Text(connection.installationMessage)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if BrowserConnection.storeListingAddress != nil {
                        Button("Open the Chrome Web Store") { connection.openStoreListing() }
                    }
                }
                Label {
                    Text(connection.connectionMessage)
                } icon: {
                    Image(systemName: connection.isConnected ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(connection.isConnected ? Color.green : Color.secondary)
                }
            }
        }
    }
}
