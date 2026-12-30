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

    @Environment(\.desktop) private var desktop
    @State private var licenseController: LicenseController
    @State private var isConfirmingDeactivation = false

    init(
        storeLocation: StoreLocationController,
        loginItem: LoginItemController,
        updates: UpdateController,
        features: ProFeatures,
        showGettingStarted: (() -> Void)? = nil
    ) {
        self.storeLocation = storeLocation
        self.loginItem = loginItem
        self.updates = updates
        self.features = features
        self.showGettingStarted = showGettingStarted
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
                            Button(String(localized: "Change…", bundle: .module)) { storeLocation.chooseFolder() }
                        }
                    }
                } label: {
                    Text(String(localized: "Saved items", bundle: .module))
                    Text(storeLocation.isMoving ? String(localized: "Moving your items…", bundle: .module) : storeLocation.displayedPath)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if storeLocation.isInGuardedFolder {
                    Text(String(localized: "macOS may ask once to let your browser use this folder, the first time it saves there.", bundle: .module))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section(String(localized: "Application", bundle: .module)) {
                LoginItemControls(loginItem: loginItem)
                LabeledContent {
                    HStack(spacing: 12) {
                        Toggle(String(localized: "Automatic", bundle: .module), isOn: $updates.automaticallyChecksForUpdates)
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
                                Button(String(localized: "Buy Pro…", bundle: .module)) {
                                    desktop.openURL(Self.proPageAddress)
                                }
                                Button(String(localized: "Activate License…", bundle: .module)) {
                                    licenseController.beginActivation()
                                }
                            }
                        case .licensed:
                            HStack(spacing: 8) {
                                Button(String(localized: "Change Key…", bundle: .module)) {
                                    licenseController.beginActivation()
                                }
                                Button(String(localized: "Deactivate", bundle: .module)) {
                                    isConfirmingDeactivation = true
                                }
                            }
                        }
                    } label: {
                        Text(String(localized: "License", bundle: .module))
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
            Section(String(localized: "This app", bundle: .module)) {
                LabeledContent {
                    Button(String(localized: "Reveal App in Finder", bundle: .module)) { desktop.revealInFinder([app.url]) }
                } label: {
                    Text(String(localized: "Universal Like Button \(app.versionAndBuild)", bundle: .module))
                    Text(verbatim: app.url.path(percentEncoded: false))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let showGettingStarted {
                    LabeledContent {
                        Button(GettingStartedWindow.menuTitle, action: showGettingStarted)
                    } label: {
                        Text(String(localized: "Setup options", bundle: .module))
                        Text(String(localized: "Opening Getting Started keeps your current settings.", bundle: .module))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $licenseController.isShowingActivationSheet) {
            LicenseActivationSheet(controller: licenseController)
        }
        .alert(String(localized: "Deactivate License?", bundle: .module), isPresented: $isConfirmingDeactivation) {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            Button(String(localized: "Deactivate", bundle: .module), role: .destructive) {
                licenseController.deactivate()
            }
        } message: {
            Text(String(localized: "Pro features on this Mac will stop until you activate a license again. Your saved files and folders will not be changed.", bundle: .module))
        }
    }

    static func licenseStatusLabel(_ status: LicenseStatus) -> String {
        switch status {
        case .openSource: String(localized: "Open Source", bundle: .module)
        case .unlicensed: String(localized: "Not activated", bundle: .module)
        case .licensed(let edition, let email):
            if let email, !email.isEmpty { "\(edition) · \(email)" } else { edition }
        }
    }
}

private struct LicenseActivationSheet: View {
    @Bindable var controller: LicenseController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Activate Pro License", bundle: .module))
                .font(.headline)
            Text(String(localized: "Paste the license key from your purchase confirmation. Verification happens offline on this Mac.", bundle: .module))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField("ULB1…" as String, text: $controller.keyInput, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(.caption.monospaced())
                .lineLimit(3...5)
                .accessibilityLabel(String(localized: "License key", bundle: .module))

            HStack {
                Button(String(localized: "Paste from Clipboard", bundle: .module)) {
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
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                    controller.cancelActivation()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button(String(localized: "Activate", bundle: .module)) {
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
            return String(localized: "Valid \(edition) license for \(email).", bundle: .module)
        }
        return String(localized: "Valid \(edition) license.", bundle: .module)
    }
}
