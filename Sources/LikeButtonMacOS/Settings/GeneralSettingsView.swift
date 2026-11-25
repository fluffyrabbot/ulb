import LikeButtonCore
import SwiftUI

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
    /// Whether the system let the application have the keys that save the clipboard.
    var isClipboardShortcutAvailable = true
    var showGettingStarted: (() -> Void)? = nil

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
                        Text(Self.licenseStatusLabel(license.status))
                            .foregroundStyle(.secondary)
                    } label: {
                        Text("License")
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
    }

    private static func licenseStatusLabel(_ status: LicenseStatus) -> String {
        switch status {
        case .openSource: "Open Source"
        case .unlicensed: "Not activated"
        case .licensed(let edition, let email):
            if let email, !email.isEmpty { "\(edition) · \(email)" } else { edition }
        }
    }
}
