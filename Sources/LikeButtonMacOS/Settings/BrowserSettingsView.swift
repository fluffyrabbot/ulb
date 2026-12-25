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
    static let recordNote = "Each one is filed in the history as a copy of what you reacted to, its pictures and videos or its words, or else as a link. Taking one back moves it to the Trash. Nothing is recorded in a private window. The extension’s toolbar button has the same switches."
    /// What stands over the sites, each with the gestures recorded on it.
    static let sitesTitle = "On Each Site"
    /// What the switch over every record is called, here and in the menu.
    static let recordingTitle = "Record Reactions Given on Sites"
    static let discordTriggerEmojiChoices = ["🔖", "⭐", "📌", "📎", "❤️", "🔥"]

    static func siteCaption(for site: ExternalReaction.Site) -> String? {
        switch site {
        case .reddit:
            "Upvotes and saves work on both www.reddit.com and old.reddit.com."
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
        let what = evidence.postsFound ? "Buttons" : "Posts"
        return "\(what) not found since \(since). The site may have changed, so reactions given there may not be recorded."
    }

    static func noticeText(for choice: RecordingChoice) -> String {
        let active = Set(choice.recorded.map(\.gesture))
        let gestures = ExternalReaction.Gesture.allCases.filter(active.contains)
            .map { $0.recordTitle.lowercased() }.formatted(.list(type: .and))
        let sites = choice.recordedSites.map(\.name).formatted(.list(type: .and))
        return "With the browser extension, History keeps your \(gestures) on \(sites)."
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
        let targetText = enabledCount == 1 ? "1 target type" : "\(enabledCount) target types"
        if captureBar.hostRules.isEmpty { return targetText }
        let ruleText = captureBar.hostRules.count == 1 ? "1 site rule" : "\(captureBar.hostRules.count) site rules"
        return "\(targetText) · \(ruleText)"
    }

    var body: some View {
        Form {
            Section("Extension Connection") {
                BrowserConnectionView(connection: connection, showsAdvancedControls: true)
            }
            Section("Pointer Capture Bar") {
                Picker("Show on", selection: $captureBar.siteScope) {
                    ForEach(CaptureBarConfiguration.SiteScope.allCases, id: \.self) {
                        Text($0.title).tag($0)
                    }
                }
                Picker("Open for", selection: $captureBar.availability) {
                    ForEach(CaptureBarConfiguration.Availability.allCases, id: \.self) {
                        Text($0.title).tag($0)
                    }
                }
                .disabled(captureBar.siteScope == .disabled)
                Picker("Layout", selection: $captureBar.orientation) {
                    ForEach(Orientation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(captureBar.siteScope == .disabled)
                Picker("Option key", selection: $captureBar.modifierBehavior) {
                    ForEach(CaptureBarConfiguration.ModifierBehavior.allCases, id: \.self) {
                        Text($0.title).tag($0)
                    }
                }
                .disabled(captureBar.siteScope == .disabled)
                LabeledContent {
                    Button("Targets & Site Rules…") { isShowingCaptureBarSheet = true }
                        .disabled(captureBar.siteScope == .disabled)
                } label: {
                    Text("Fine-tuning")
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
                Section("Capture Targets") {
                    ForEach(CaptureBarConfiguration.TargetFamily.allCases, id: \.self) { target in
                        Toggle(target.title, isOn: targetBinding(target))
                            .toggleStyle(.checkbox)
                    }
                    .disabled(captureBar.siteScope == .disabled)
                }
                Section {
                    HStack(spacing: 8) {
                        TextField("Host (e.g. figma.com)", text: $newHostInput)
                            .textFieldStyle(.roundedBorder)
                        Button("Hide") {
                            if let host = normalizedNewHost, captureBar.setHostPolicy(.excluded, for: host) {
                                newHostInput = ""
                            }
                        }
                        .disabled(normalizedNewHost == nil)
                        Button("Allow") {
                            if let host = normalizedNewHost, captureBar.setHostPolicy(.included, for: host) {
                                newHostInput = ""
                            }
                        }
                        .disabled(normalizedNewHost == nil)
                    }
                    ForEach(sortedHostRules, id: \.host) { entry in
                        HStack {
                            Text(entry.host)
                            Text(entry.policy == .excluded ? "Hidden" : "Allowed")
                                .foregroundStyle(.secondary)
                                .font(.caption)
                            Spacer()
                            Button("Reset") {
                                captureBar.setHostPolicy(nil, for: entry.host)
                            }
                            .buttonStyle(.link)
                        }
                    }
                } header: {
                    Text("Site Rules")
                } footer: {
                    Text("Interactive editors such as Figma, Google Docs, and Miro are excluded by default; add a host as Allowed to override.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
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
                    Label("Site recording is on", systemImage: "info.circle")
                        .font(.headline)
                    Spacer()
                    Button("Don’t Record") { recording.isRecording = false }
                    Button("Keep Recording") { recording.keepRecording() }
                }
                Text(BrowserSettingsView.noticeText(for: recording.choice))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Toggle(isOn: $recording.isRecording) {
                    Text(BrowserSettingsView.recordingTitle)
                    Text("Save reactions you give with a site’s own controls. Turning this off keeps your individual site choices.")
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
                Text("Safari").fontWeight(.medium)
                Spacer(minLength: 8)
                Button("Open Safari Settings…") {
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
                DisclosureGroup("Other browsers (Chromium)", isExpanded: $isChromiumExpanded) {
                    chromiumSection
                        .padding(.top, 4)
                }
                .font(.callout)
            } else {
                Text("Chromium browsers").fontWeight(.medium)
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
                        Button(action.rawValue) { connection.registerWithBrowsers(for: status) }
                    }
                }
                ForEach(status.otherPaths, id: \.self) { path in
                    Text(verbatim: path).font(.caption.monospaced()).textSelection(.enabled)
                }
                if let error = connection.registrationError {
                    Label(error, systemImage: "exclamationmark.triangle")
                }
                if showsAdvancedControls && status.canUnregister {
                    Button("Unregister") { connection.unregisterFromBrowsers(for: status) }
                        .controlSize(.small)
                }
            }
            if BrowserConnection.storeListingAddress == nil || !connection.isConnected {
                Text(connection.installationMessage)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if BrowserConnection.storeListingAddress != nil {
                    Button("Open the Chrome Web Store") { connection.openStoreListing() }
                }
            }
        }
    }
}
