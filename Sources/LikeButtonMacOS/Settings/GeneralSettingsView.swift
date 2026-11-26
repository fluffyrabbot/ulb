import AppKit
import LikeButtonCore
import Observation
import SwiftUI

/// Observes `LicenseProviding` status updates and coordinates offline license preview,
/// activation, and deactivation without logging raw keys or emails.
@MainActor
@Observable
final class LicenseController {
    @ObservationIgnored let license: any LicenseProviding
    @ObservationIgnored private let indexing: any StoreIndexing
    @ObservationIgnored private nonisolated(unsafe) var observerID: UUID?

    private(set) var status: LicenseStatus
    var isShowingActivationSheet = false
    var keyInput = "" {
        didSet {
            if keyInput != oldValue {
                refreshPreview()
            }
        }
    }
    private(set) var previewedStatus: LicenseStatus?
    private(set) var activationError: String?
    private(set) var deactivationError: String?

    init(
        license: any LicenseProviding,
        indexing: any StoreIndexing = NoOpStoreIndexer(),
        observeOnInit: Bool = true
    ) {
        self.license = license
        self.indexing = indexing
        self.status = license.status
        if observeOnInit {
            startObserving()
        }
    }

    deinit {
        if let observerID {
            license.removeStatusObserver(observerID)
        }
    }

    var canActivate: Bool {
        if case .licensed = previewedStatus { return true }
        return false
    }

    func startObserving() {
        status = license.status
        guard observerID == nil else { return }
        observerID = license.addStatusObserver { [weak self] nextStatus in
            deliverToMainActor {
                self?.status = nextStatus
            }
        }
    }

    func stopObserving() {
        guard let observerID else { return }
        license.removeStatusObserver(observerID)
        self.observerID = nil
    }

    func beginActivation() {
        keyInput = ""
        previewedStatus = nil
        activationError = nil
        deactivationError = nil
        isShowingActivationSheet = true
    }

    func cancelActivation() {
        isShowingActivationSheet = false
        keyInput = ""
        previewedStatus = nil
        activationError = nil
    }

    func pasteKeyFromPasteboard(_ pasteboard: NSPasteboard = .general) {
        guard let pasted = pasteboard.string(forType: .string) else { return }
        keyInput = pasted
    }

    func refreshPreview() {
        let trimmed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            previewedStatus = nil
            activationError = nil
            return
        }
        do {
            previewedStatus = try license.preview(key: trimmed)
            activationError = nil
        } catch {
            previewedStatus = nil
            activationError = error.localizedDescription
        }
    }

    @discardableResult
    func activate() -> Bool {
        let trimmed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        activationError = nil
        do {
            let activated = try license.activate(key: trimmed)
            status = activated
            isShowingActivationSheet = false
            keyInput = ""
            previewedStatus = nil
            let indexing = self.indexing
            Task { await indexing.refreshPolicy() }
            return true
        } catch {
            activationError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func deactivate() -> Bool {
        deactivationError = nil
        do {
            try license.deactivate()
            status = license.status
            let indexing = self.indexing
            Task { await indexing.refreshPolicy() }
            return true
        } catch {
            deactivationError = error.localizedDescription
            return false
        }
    }
}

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
    var license: any LicenseProviding = NoOpLicenseProvider()
    var indexing: any StoreIndexing = NoOpStoreIndexer()
    /// Whether the system let the application have the keys that save the clipboard.
    var isClipboardShortcutAvailable = true
    var showGettingStarted: (() -> Void)? = nil

    @Environment(\.desktop) private var desktop
    @State private var licenseController: LicenseController
    @State private var isConfirmingDeactivation = false

    init(
        catalog: ReactionCatalog,
        clickController: ClickController,
        buttonOrientation: OrientationController,
        reactionBarOrientation: OrientationController,
        clipboardOrigin: ClipboardOriginController,
        storeLocation: StoreLocationController,
        loginItem: LoginItemController,
        updates: UpdateController,
        license: any LicenseProviding = NoOpLicenseProvider(),
        indexing: any StoreIndexing = NoOpStoreIndexer(),
        isClipboardShortcutAvailable: Bool = true,
        showGettingStarted: (() -> Void)? = nil
    ) {
        self.catalog = catalog
        self.clickController = clickController
        self.buttonOrientation = buttonOrientation
        self.reactionBarOrientation = reactionBarOrientation
        self.clipboardOrigin = clipboardOrigin
        self.storeLocation = storeLocation
        self.loginItem = loginItem
        self.updates = updates
        self.license = license
        self.indexing = indexing
        self.isClipboardShortcutAvailable = isClipboardShortcutAvailable
        self.showGettingStarted = showGettingStarted
        _licenseController = State(initialValue: LicenseController(license: license, indexing: indexing, observeOnInit: false))
    }

    static let proPageAddress: URL = {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "ULBProURL") as? String,
           let url = URL(string: configured.trimmingCharacters(in: .whitespacesAndNewlines)),
           url.scheme?.lowercased() == "https",
           let host = url.host,
           !host.isEmpty {
            return url
        }
        return URL(string: "https://fluffyrabbot.github.io/ulb/#pro")!
    }()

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
                if license.isConfigured {
                    LabeledContent {
                        switch licenseController.status {
                        case .openSource:
                            EmptyView()
                        case .unlicensed:
                            HStack(spacing: 8) {
                                Button("Buy Pro…") {
                                    desktop.openURL(Self.proPageAddress)
                                }
                                Button("Activate License…") {
                                    licenseController.beginActivation()
                                }
                            }
                        case .licensed:
                            Button("Deactivate") {
                                isConfirmingDeactivation = true
                            }
                        }
                    } label: {
                        Text("License")
                        Text(Self.licenseStatusLabel(licenseController.status))
                    }
                    if let error = licenseController.deactivationError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let showGettingStarted {
                    LabeledContent {
                        Button("Choose Setup…") { showGettingStarted() }
                    } label: {
                        Text("Starting setup")
                        Text("Apply a one-click archival preset without removing saved items.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsPane.width)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { licenseController.startObserving() }
        .onDisappear { licenseController.stopObserving() }
        .sheet(isPresented: $licenseController.isShowingActivationSheet) {
            LicenseActivationSheet(controller: licenseController)
        }
        .alert("Deactivate License?", isPresented: $isConfirmingDeactivation) {
            Button("Cancel", role: .cancel) {}
            Button("Deactivate", role: .destructive) {
                licenseController.deactivate()
            }
        } message: {
            Text("Pro recall features on this Mac will stop until you activate a license again. Your saved files and folders will not be changed.")
        }
    }

    static func licenseStatusLabel(_ status: LicenseStatus) -> String {
        switch status {
        case .openSource: "Open Source"
        case .unlicensed: "Not activated"
        case .licensed(let edition, let email):
            if let email, !email.isEmpty { "\(edition) · \(email)" } else { edition }
        }
    }
}

private struct LicenseActivationSheet: View {
    @Bindable var controller: LicenseController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Activate Pro License")
                .font(.headline)
            Text("Paste the license key from your purchase confirmation. Verification happens offline on this Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField("ULB1…", text: $controller.keyInput, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(.caption.monospaced())
                .lineLimit(3...5)

            HStack {
                Button("Paste from Clipboard") {
                    controller.pasteKeyFromPasteboard()
                }
                Spacer()
            }

            if case .licensed(let edition, let email) = controller.previewedStatus {
                Label {
                    Text(Self.previewDescription(edition: edition, email: email))
                        .font(.callout)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
                .fixedSize(horizontal: false, vertical: true)
            } else if let error = controller.activationError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Cancel", role: .cancel) {
                    controller.cancelActivation()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Activate") {
                    controller.activate()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!controller.canActivate)
            }
        }
        .padding(20)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func previewDescription(edition: String, email: String?) -> String {
        if let email, !email.isEmpty {
            return "Valid \(edition) license for \(email)."
        }
        return "Valid \(edition) license."
    }
}
