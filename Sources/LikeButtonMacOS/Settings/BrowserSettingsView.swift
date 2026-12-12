// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// The Browser pane: registering the application with the browsers, configuring the
/// pointer capture bar, and choosing what is recorded of reactions given on sites.
struct BrowserSettingsView: View {
    @Bindable var recording: RecordingController
    @Bindable var connection: BrowserConnection
    @Bindable var captureBar: CaptureBarController
    @State private var isShowingCaptureBarSheet = false
    @State private var isShowingDiscordOptionsSheet = false

    /// What the pane says of the records it has switches for.
    static let recordNote = "Each one is filed in the history as a copy of what you reacted to, its pictures and videos or its words, or else as a link. Taking one back moves it to the Trash. Nothing is recorded in a private window. The extension’s toolbar button has the same switches."
    /// What stands over the sites, each with the gestures recorded on it.
    static let sitesTitle = "On Each Site"
    /// What the switch over every record is called, here and in the menu.
    static let recordingTitle = "Record Reactions Given on Sites"
    /// The notice a person answers once: everything is recorded unless they say not,
    /// so they are told, where the browser is connected, and given the way out.
    static let noticeTitle = "Reactions you give on sites are recorded"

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

    private func rowCaption(for site: ExternalReaction.Site) -> String? {
        if site == .discord {
            let dmState = recording.discordIncludeDirectMessages ? "DMs included" : "DMs excluded"
            return "Trigger emoji: \(recording.discordSaveEmoji) · \(dmState)"
        }
        return Self.siteCaption(for: site)
    }

    static var noticeText: String {
        let gestures = ExternalReaction.Gesture.allCases.map { $0.recordTitle.lowercased() }.formatted(.list(type: .and))
        let sites = ExternalReaction.Site.allCases.map(\.name).formatted(.list(type: .and))
        return "The \(gestures) you give on \(sites) are filed in the history as you give them. Turn that off here or in the menu bar at any time."
    }

    init(
        recording: RecordingController,
        connection: BrowserConnection,
        captureBar: CaptureBarController
    ) {
        self.recording = recording
        self.connection = connection
        self.captureBar = captureBar
    }

    /// An external reaction's own switch, as a toggle reads and sets it.
    private func includes(_ external: ExternalReaction) -> Binding<Bool> {
        Binding { recording.includes(external) } set: { recording.setIncluded(external, $0) }
    }

    private var notice: some View {
        VStack(alignment: .leading, spacing: 5) {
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
                BrowserConnectionView(connection: connection, showsAdvancedControls: true)
                LabeledContent {
                    HStack(spacing: 8) {
                        Picker("Show on", selection: $captureBar.siteScope) {
                            ForEach(CaptureBarConfiguration.SiteScope.allCases, id: \.self) {
                                Text($0.title).tag($0)
                            }
                        }
                        .labelsHidden()
                        Button("Customize…") { isShowingCaptureBarSheet = true }
                    }
                } label: {
                    Text("Pointer capture bar")
                    Text(captureBar.summary)
                }
            }
            Section {
                if recording.showsNotice { notice }
                SiteRecordingToggle(recording: recording)
            }
            // Compact rows for all seven sites inside one grouped form row so the pane
            // fits comfortably on small displays even while the initial notice is visible.
            Section {
                VStack(spacing: 6) {
                    let sites = ExternalReaction.Site.allCases
                    let notFound = Dictionary(uniqueKeysWithValues: recording.sitesNotFound.map { ($0.site, $0.evidence) })
                    ForEach(Array(sites.enumerated()), id: \.element) { index, site in
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(site.name)
                                if let caption = rowCaption(for: site) {
                                    Text(caption)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if let evidence = notFound[site] {
                                    Label {
                                        Text(Self.notFoundCaption(evidence))
                                            .fixedSize(horizontal: false, vertical: true)
                                    } icon: {
                                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            HStack(spacing: 12) {
                                if site == .discord {
                                    Button("Options…") { isShowingDiscordOptionsSheet = true }
                                        .controlSize(.small)
                                        .disabled(!recording.includes(.saveOnDiscord))
                                }
                                ForEach(ExternalReaction.reactions(on: site), id: \.self) { external in
                                    Toggle(external.gesture.recordTitle, isOn: includes(external))
                                        .toggleStyle(.checkbox)
                                        .accessibilityLabel(external.recordTitle)
                                        .accessibilityHint(external == .saveOnReddit ? "Records post saves on both www.reddit.com and old.reddit.com." : "")
                                }
                            }
                        }
                        if index + 1 < sites.count {
                            Divider()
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
        .frame(maxHeight: min(780, SettingsPane.maximumHeight))
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $isShowingCaptureBarSheet) {
            CaptureBarSettingsSheet(captureBar: captureBar)
        }
        .sheet(isPresented: $isShowingDiscordOptionsSheet) {
            DiscordRecordingOptionsSheet(recording: recording)
        }
    }
}

/// Configuration sheet for Discord Web trigger-emoji saving and DM exclusion.
private struct DiscordRecordingOptionsSheet: View {
    @Bindable var recording: RecordingController
    @Environment(\.dismiss) private var dismiss

    private var emojiChoices: [String] {
        BrowserSettingsView.discordTriggerEmojiChoices.contains(recording.discordSaveEmoji)
            ? BrowserSettingsView.discordTriggerEmojiChoices
            : [recording.discordSaveEmoji] + BrowserSettingsView.discordTriggerEmojiChoices
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Trigger emoji", selection: $recording.discordSaveEmoji) {
                        ForEach(emojiChoices, id: \.self) { emoji in
                            Text(emoji).tag(emoji)
                        }
                    }
                    Toggle(isOn: $recording.discordIncludeDirectMessages) {
                        Text("Include Discord direct messages")
                        Text("Excluded by default so private DMs are not captured automatically or noted in clipboard origin.")
                    }
                } header: {
                    Text("Discord Web")
                } footer: {
                    Text("Clicking the trigger emoji adds a visible reaction on Discord. Changing the trigger emoji affects future clicks only.")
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
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Full configuration sheet for the unified browser pointer capture bar.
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
                }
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

/// The same choice as the menu bar command, including the per-site defaults
/// that are kept when the main switch is off.
struct SiteRecordingToggle: View {
    @Bindable var recording: RecordingController

    var body: some View {
        Toggle(isOn: $recording.isRecording) {
            Text(BrowserSettingsView.recordingTitle)
            Text("Save reactions you give with a site’s own controls. Turning this off keeps your individual site choices.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let error = recording.recordingError {
            Label(error, systemImage: "exclamationmark.triangle")
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Safari is bundled. Only Chromium browsers require host registration.
struct BrowserConnectionView: View {
    let connection: BrowserConnection
    let showsAdvancedControls: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Safari").fontWeight(.medium)
            Text(BrowserConnection.safariInstructions).foregroundStyle(.secondary)
            Divider()
            Text("Chromium browsers").fontWeight(.medium)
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
                Text(connection.installationMessage).foregroundStyle(.secondary)
                if BrowserConnection.storeListingAddress != nil {
                    Button("Open the Chrome Web Store") { connection.openStoreListing() }
                }
            }
            Divider()
            Label(connection.connectionMessage, systemImage: connection.isConnected ? "clock.badge.checkmark" : "clock")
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
}
