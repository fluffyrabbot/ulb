// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// What registering the application with the browsers came to, as the Browser pane
/// says it.
enum BrowserRegistrationOutcome: Equatable {
    /// Registered with the named browsers.
    case registered([String])
    /// Unregistered from the named browsers.
    case unregistered([String])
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

    /// Removes existing native messaging registrations and says what came of it.
    init(unregistering unregister: () throws -> BrowserIntegration.Installation) {
        do {
            self = .unregistered(try unregister().browserNames)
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
        case .unregistered(let names):
            names.isEmpty ? "Not registered with any browser." : "Unregistered from \(names.formatted(.list(type: .and)))."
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

/// The Browser pane: registering the application with the browsers, configuring the
/// pointer capture bar, and choosing what is recorded of reactions given on sites.
struct BrowserSettingsView: View {
    @Bindable var recording: RecordingController
    @Bindable var connection: BrowserConnection
    @Bindable var captureBar: CaptureBarController
    let registrationStatus: (() -> BrowserIntegration.RegistrationStatus)?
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
        captureBar: CaptureBarController,
        registrationStatus: (() -> BrowserIntegration.RegistrationStatus)? = nil
    ) {
        self.recording = recording
        self.connection = connection
        self.captureBar = captureBar
        self.registrationStatus = registrationStatus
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
                LabeledContent {
                    HStack(spacing: 8) {
                        if connection.registration?.isRegistered == true {
                            Button("Unregister") { connection.unregisterFromBrowsers() }
                        }
                        Button("Register") { connection.registerWithBrowsers() }
                    }
                } label: {
                    Text("Register with browsers")
                    Text("Lets the extension save through this app in Chrome, Brave, Chromium, and Edge.")
                }
                if let registration = connection.registration {
                    RegistrationLabel(registration: registration)
                }
                // Then, in the browser: the extension, and word of it once it is there.
                ExtensionInstallationView(connection: connection)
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
                Toggle(isOn: $recording.isRecording) {
                    Text(Self.recordingTitle)
                    Text("What you give with a site’s own control. Off, nothing is recorded, and each choice below stays as it is.")
                }
            }
            // Compact rows for all seven sites inside one grouped form row so the pane
            // fits comfortably on small displays even while the initial notice is visible.
            Section {
                VStack(spacing: 6) {
                    let sites = ExternalReaction.Site.allCases
                    ForEach(Array(sites.enumerated()), id: \.element) { index, site in
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(site.name)
                                if let caption = rowCaption(for: site) {
                                    Text(caption)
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
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            if let registrationStatus, let status = BrowserRegistrationOutcome(status: registrationStatus()) {
                connection.registration = status
            }
            connection.contactDidChangeElsewhere()
        }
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

/// What a registration with the browsers came to, with a mark of whether it is done.
struct RegistrationLabel: View {
    let registration: BrowserRegistrationOutcome

    private var symbolName: String {
        switch registration {
        case .registered: "checkmark.circle.fill"
        case .unregistered: "minus.circle"
        default: "exclamationmark.triangle.fill"
        }
    }

    private var symbolColor: Color {
        switch registration {
        case .registered: .green
        case .unregistered: .secondary
        default: .yellow
        }
    }

    var body: some View {
        Label {
            Text(registration.message)
        } icon: {
            Image(systemName: symbolName)
                .foregroundStyle(symbolColor)
        }
    }
}

/// How the extension is got, until it has reached the application, and whether it has.
struct ExtensionInstallationView: View {
    @Bindable var connection: BrowserConnection

    var body: some View {
        // Read again every half minute, so "connected" lapses as the contact ages.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            VStack(alignment: .leading, spacing: 4) {
                if !connection.isConnected {
                    Text(connection.installationMessage)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Label {
                        Text(connection.connectionMessage)
                    } icon: {
                        Image(systemName: connection.isConnected ? "checkmark.circle.fill" : "circle.dashed")
                            .foregroundStyle(connection.isConnected ? Color.green : Color.secondary)
                    }
                    if !connection.isConnected, BrowserConnection.storeListingAddress != nil {
                        Spacer()
                        Button("Open the Chrome Web Store") { connection.openStoreListing() }
                    }
                }
            }
        }
    }
}
