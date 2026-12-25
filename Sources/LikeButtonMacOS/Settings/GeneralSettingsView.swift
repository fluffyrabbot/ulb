// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import Observation
import SwiftUI

/// Previews, activates and deactivates an offline license without logging raw keys or
/// emails. The license's status is the features' own, which this asks them to read again
/// after it activates or deactivates one.
@MainActor
@Observable
final class LicenseController {
    @ObservationIgnored let features: ProFeatures
    private var license: any LicenseProviding { features.capabilities.license }

    /// The license the build holds, as the pane shows it.
    var status: LicenseStatus { features.licenseStatus }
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

    init(features: ProFeatures) {
        self.features = features
    }

    var canActivate: Bool {
        if case .licensed = previewedStatus { return true }
        return false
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
            _ = try license.activate(key: trimmed)
            features.readLicenseStatus()
            isShowingActivationSheet = false
            keyInput = ""
            previewedStatus = nil
            let indexing = features.capabilities.indexing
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
            features.readLicenseStatus()
            let indexing = features.capabilities.indexing
            Task { await indexing.refreshPolicy() }
            return true
        } catch {
            deactivationError = error.localizedDescription
            return false
        }
    }
}

/// The General pane: the archive folder, startup, software updates, Pro license, and
/// information about this running copy and Getting Started.
struct GeneralSettingsView: View {
    @Bindable var storeLocation: StoreLocationController
    @Bindable var loginItem: LoginItemController
    @Bindable var updates: UpdateController
    var features: ProFeatures
    private let app = RunningApplication()
    var showGettingStarted: (() -> Void)? = nil
    var storeProvider: (() -> ItemStore)? = nil
    var settings: HostSettingsStore? = nil
    var onRebuildCatalogCache: (() -> Void)? = nil

    @Environment(\.desktop) private var desktop
    @State private var licenseController: LicenseController
    @State private var isConfirmingDeactivation = false
    @State private var isShowingStorageCustody = false

    init(
        storeLocation: StoreLocationController,
        loginItem: LoginItemController,
        updates: UpdateController,
        features: ProFeatures,
        showGettingStarted: (() -> Void)? = nil,
        storeProvider: (() -> ItemStore)? = nil,
        settings: HostSettingsStore? = nil,
        onRebuildCatalogCache: (() -> Void)? = nil
    ) {
        self.storeLocation = storeLocation
        self.loginItem = loginItem
        self.updates = updates
        self.features = features
        self.showGettingStarted = showGettingStarted
        self.storeProvider = storeProvider
        self.settings = settings
        self.onRebuildCatalogCache = onRebuildCatalogCache
        _licenseController = State(initialValue: LicenseController(features: features))
    }

    static let proPageAddress: URL = {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "ULBProURL") as? String,
           let url = URL(string: configured.trimmingCharacters(in: .whitespacesAndNewlines)),
           url.scheme?.lowercased() == "https",
           let host = url.host,
           !host.isEmpty {
            return url
        }
        return URL(string: "https://memorysynchub.com/universal-like-button/#pro")!
    }()

    var body: some View {
        Form {
            Section(StoreLocationController.folderTitle) {
                LabeledContent {
                    if storeLocation.isMoving {
                        ProgressView().controlSize(.small)
                    } else {
                        HStack(spacing: 8) {
                            Button(StoreLocationController.finderTitle) { storeLocation.showInFinder() }
                            Button("Change…") { storeLocation.chooseFolder() }
                        }
                    }
                } label: {
                    Text("Saved items")
                    Text(storeLocation.isMoving ? "Moving your items…" : storeLocation.displayedPath)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if storeLocation.isInGuardedFolder {
                    Text("macOS may ask once to let your browser use this folder, the first time it saves there.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if storeProvider != nil, settings != nil {
                    LabeledContent {
                        Button("Storage & Custody…") { isShowingStorageCustody = true }
                    } label: {
                        Text("Where everything lives")
                        Text("Inspect canonical folders, durable configuration, rebuildable caches, and provenance health.")
                    }
                }
            }
            Section("Application") {
                LoginItemControls(loginItem: loginItem)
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
                if features.isLicenseConfigured {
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
                            HStack(spacing: 8) {
                                Button("Change Key…") {
                                    licenseController.beginActivation()
                                }
                                Button("Deactivate") {
                                    isConfirmingDeactivation = true
                                }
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
            }
            Section("This app") {
                LabeledContent {
                    Button("Reveal App in Finder") { desktop.revealInFinder([app.url]) }
                } label: {
                    Text("Universal Like Button \(app.versionAndBuild)")
                    Text(verbatim: app.url.path(percentEncoded: false))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let showGettingStarted {
                    LabeledContent {
                        Button(GettingStartedWindow.menuTitle, action: showGettingStarted)
                    } label: {
                        Text("Setup options")
                        Text("Opening Getting Started keeps your current settings.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $licenseController.isShowingActivationSheet) {
            LicenseActivationSheet(controller: licenseController)
        }
        .sheet(isPresented: $isShowingStorageCustody) {
            if let storeProvider, let settings {
                StorageCustodyView(
                    storeProvider: storeProvider,
                    settings: settings,
                    onRebuildCatalogCache: onRebuildCatalogCache
                )
            }
        }
        .alert("Deactivate License?", isPresented: $isConfirmingDeactivation) {
            Button("Cancel", role: .cancel) {}
            Button("Deactivate", role: .destructive) {
                licenseController.deactivate()
            }
        } message: {
            Text("Pro features on this Mac will stop until you activate a license again. Your saved files and folders will not be changed.")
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
                .accessibilityLabel("License key")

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
