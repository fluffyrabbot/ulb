// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// The Browser pane: browser extension setup/registration and the unified pointer capture bar.
/// Site-by-site reaction recording lives in `SiteRecordingSettingsView`.
struct BrowserSettingsView: View {
    @Bindable var connection: BrowserConnection
    @Bindable var captureBar: CaptureBarController
    @State private var isShowingCaptureBarSheet = false

    /// What the pane says of the records it has switches for.
    static let recordNote = String(localized: "Each one is filed in the history as a copy of what you reacted to, its pictures and videos or its words, or else as a link. Taking one back moves it to the Trash. Nothing is recorded in a private window. The extension’s toolbar button has the same switches.", bundle: .module)
    /// What stands over the sites, each with the gestures recorded on it.
    static let sitesTitle = String(localized: "On Each Site", bundle: .module)
    /// What the switch over every record is called, here and in the menu.
    static let recordingTitle = String(localized: "Record Reactions Given on Sites", bundle: .module)
    static let discordTriggerEmojiChoices = ["🔖", "⭐", "📌", "📎", "❤️", "🔥"]

    static func siteCaption(for site: ExternalReaction.Site) -> String? {
        switch site {
        case .reddit:
            String(localized: "Upvotes and saves work on both www.reddit.com and old.reddit.com.", bundle: .module)
        default:
            nil
        }
    }

    /// What a site's row says when the browser's checks have not found a control there
    /// the record can use.
    static func notFoundCaption(_ evidence: SiteNotFound.Evidence, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let components = DateComponents(year: evidence.since.year, month: evidence.since.month, day: evidence.since.day)
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(.abbreviated)
        let since = calendar.date(from: components).map { $0.formatted(style) } ?? evidence.since.description
        return evidence.postsFound
            ? String(localized: "Buttons not found since \(since). The site may have changed, so reactions given there may not be recorded.", bundle: .module)
            : String(localized: "Posts not found since \(since). The site may have changed, so reactions given there may not be recorded.", bundle: .module)
    }

    static func noticeText(for choice: RecordingChoice) -> String {
        let active = Set(choice.recorded.map(\.gesture))
        let gestures = ExternalReaction.Gesture.allCases.filter(active.contains)
            .map { $0.localizedRecordTitle.lowercased() }.formatted(.list(type: .and))
        let sites = choice.recordedSites.map(\.name).formatted(.list(type: .and))
        return String(localized: "With the browser extension, History keeps your \(gestures) on \(sites).", bundle: .module)
    }

    init(
        connection: BrowserConnection,
        captureBar: CaptureBarController
    ) {
        self.connection = connection
        self.captureBar = captureBar
    }

    private var targetsAndRulesSummary: String {
        let enabledCount = CaptureBarConfiguration.TargetFamily.allCases.filter { captureBar.isTargetEnabled($0) }.count
        let targetText = enabledCount == 1 ? String(localized: "1 target type", bundle: .module) : String(localized: "\(enabledCount) target types", bundle: .module)
        if captureBar.hostRules.isEmpty { return targetText }
        let ruleText = captureBar.hostRules.count == 1 ? String(localized: "1 site rule", bundle: .module) : String(localized: "\(captureBar.hostRules.count) site rules", bundle: .module)
        return "\(targetText) · \(ruleText)"
    }

    var body: some View {
        Form {
            Section(String(localized: "Extension Connection", bundle: .module)) {
                BrowserConnectionView(connection: connection, showsAdvancedControls: true)
            }
            Section(String(localized: "Pointer Capture Bar", bundle: .module)) {
                Picker(String(localized: "Show on", bundle: .module), selection: $captureBar.siteScope) {
                    ForEach(CaptureBarConfiguration.SiteScope.allCases, id: \.self) {
                        Text($0.title).tag($0)
                    }
                }
                Picker(String(localized: "Open for", bundle: .module), selection: $captureBar.availability) {
                    ForEach(CaptureBarConfiguration.Availability.allCases, id: \.self) {
                        Text($0.title).tag($0)
                    }
                }
                .disabled(captureBar.siteScope == .disabled)
                Picker(String(localized: "Layout", bundle: .module), selection: $captureBar.orientation) {
                    ForEach(Orientation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(captureBar.siteScope == .disabled)
                Picker(String(localized: "Option key", bundle: .module), selection: $captureBar.modifierBehavior) {
                    ForEach(CaptureBarConfiguration.ModifierBehavior.allCases, id: \.self) {
                        Text($0.title).tag($0)
                    }
                }
                .disabled(captureBar.siteScope == .disabled)
                LabeledContent {
                    Button(String(localized: "Targets & Site Rules…", bundle: .module)) { isShowingCaptureBarSheet = true }
                        .disabled(captureBar.siteScope == .disabled)
                } label: {
                    Text(String(localized: "Fine-tuning", bundle: .module))
                    Text(targetsAndRulesSummary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $isShowingCaptureBarSheet) {
            CaptureBarSettingsSheet(captureBar: captureBar)
        }
    }
}

/// Configuration sheet for fine-tuning pointer capture targets and per-host exclusions/overrides.
private struct CaptureBarSettingsSheet: View {
    @Bindable var captureBar: CaptureBarController
    @Environment(\.dismiss) private var dismiss
    @State private var newHostInput = ""

    private func targetBinding(_ target: CaptureBarConfiguration.TargetFamily) -> Binding<Bool> {
        Binding { captureBar.isTargetEnabled(target) } set: { captureBar.setTarget(target, enabled: $0) }
    }

    private var sortedHostRules: [(host: String, policy: CaptureBarConfiguration.HostPolicy)] {
        captureBar.hostRules.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    private var normalizedNewHost: String? {
        CaptureBarConfiguration.normalizeHost(newHostInput)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(String(localized: "Capture Targets", bundle: .module)) {
                    ForEach(CaptureBarConfiguration.TargetFamily.allCases, id: \.self) { target in
                        Toggle(target.title, isOn: targetBinding(target))
                            .toggleStyle(.checkbox)
                    }
                    .disabled(captureBar.siteScope == .disabled)
                }
                Section {
                    HStack(spacing: 8) {
                        TextField(String(localized: "Host (e.g. figma.com)", bundle: .module), text: $newHostInput)
                            .textFieldStyle(.roundedBorder)
                        Button(String(localized: "Hide", bundle: .module, comment: "Verb: hide the bar on a site")) {
                            if let host = normalizedNewHost, captureBar.setHostPolicy(.excluded, for: host) {
                                newHostInput = ""
                            }
                        }
                        .disabled(normalizedNewHost == nil)
                        Button(String(localized: "Allow", bundle: .module, comment: "Verb: show the bar on a site")) {
                            if let host = normalizedNewHost, captureBar.setHostPolicy(.included, for: host) {
                                newHostInput = ""
                            }
                        }
                        .disabled(normalizedNewHost == nil)
                    }
                    ForEach(sortedHostRules, id: \.host) { entry in
                        HStack {
                            Text(entry.host)
                            Text(entry.policy == .excluded ? String(localized: "Hidden", bundle: .module) : String(localized: "Allowed", bundle: .module))
                                .foregroundStyle(.secondary)
                                .font(.caption)
                            Spacer()
                            Button(String(localized: "Reset", bundle: .module)) {
                                captureBar.setHostPolicy(nil, for: entry.host)
                            }
                            .buttonStyle(.link)
                        }
                    }
                } header: {
                    Text(String(localized: "Site Rules", bundle: .module))
                } footer: {
                    Text(String(localized: "Interactive editors such as Figma, Google Docs, and Miro are excluded by default; add a host as Allowed to override.", bundle: .module))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button(String(localized: "Done", bundle: .module)) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Answering the notice and leaving Getting Started are separate actions.
/// The same controls in either window use the choice on disk, even after
/// applying a setup that records on just some sites.
struct SiteRecordingControls: View {
    @Bindable var recording: RecordingController

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if recording.showsNotice {
                HStack {
                    Label(String(localized: "Site recording is on", bundle: .module), systemImage: "info.circle")
                        .font(.headline)
                    Spacer()
                    Button(String(localized: "Don’t Record", bundle: .module)) { recording.isRecording = false }
                    Button(String(localized: "Keep Recording", bundle: .module)) { recording.keepRecording() }
                }
                Text(BrowserSettingsView.noticeText(for: recording.choice))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Toggle(isOn: $recording.isRecording) {
                    Text(BrowserSettingsView.recordingTitle)
                    Text(String(localized: "Save reactions you give with a site’s own controls. Turning this off keeps your individual site choices.", bundle: .module))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let error = recording.recordingError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Safari is bundled. Only Chromium browsers require host registration.
struct BrowserConnectionView: View {
    let connection: BrowserConnection
    let showsAdvancedControls: Bool
    @State private var isChromiumExpanded = false

    private var collapsesChromium: Bool {
        !showsAdvancedControls && BrowserConnection.storeListingAddress == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "Safari").fontWeight(.medium)
                Spacer(minLength: 8)
                Button(String(localized: "Open Safari Settings…", bundle: .module)) {
                    connection.openSafariSettings()
                }
                .controlSize(.small)
            }
            Text(BrowserConnection.safariInstructions)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let safariError = connection.safariSettingsError {
                Label(safariError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Label(connection.connectionMessage, systemImage: connection.isConnected ? "clock.badge.checkmark" : "clock")
                .font(.callout)
                .foregroundStyle(connection.isConnected ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            if collapsesChromium {
                DisclosureGroup(String(localized: "Other browsers (Chromium)", bundle: .module), isExpanded: $isChromiumExpanded) {
                    chromiumSection
                        .padding(.top, 4)
                }
                .font(.callout)
            } else {
                Text(String(localized: "Chromium browsers", bundle: .module)).fontWeight(.medium)
                chromiumSection
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            connection.inspectRegistration()
            connection.beginObservingContacts()
        }
        .onDisappear { connection.endObservingContacts() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            connection.inspectRegistration()
            connection.contactDidChangeElsewhere()
        }
    }

    @ViewBuilder private var chromiumSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let status = connection.registration {
                HStack(alignment: .firstTextBaseline) {
                    Text(status.message).frame(maxWidth: .infinity, alignment: .leading)
                    if let action = status.action {
                        Button(action.title) { connection.registerWithBrowsers(for: status) }
                    }
                }
                ForEach(status.otherPaths, id: \.self) { path in
                    Text(verbatim: path).font(.caption.monospaced()).textSelection(.enabled)
                }
                if let error = connection.registrationError {
                    Label(error, systemImage: "exclamationmark.triangle")
                }
                if showsAdvancedControls && status.canUnregister {
                    Button(String(localized: "Unregister", bundle: .module)) { connection.unregisterFromBrowsers(for: status) }
                        .controlSize(.small)
                }
            }
            if BrowserConnection.storeListingAddress == nil || !connection.isConnected {
                Text(connection.installationMessage)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if BrowserConnection.storeListingAddress != nil {
                    Button(String(localized: "Open the Chrome Web Store", bundle: .module)) { connection.openStoreListing() }
                }
            }
        }
    }
}
