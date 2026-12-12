// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonApplicationInterface
import LikeButtonCore
import Observation
import SwiftUI

@MainActor
@Observable
final class GettingStartedState {
    var isReturningUser = false
    var offeredProfile: ArchiveProfile? {
        didSet { offerRevision &+= 1 }
    }
    fileprivate private(set) var offerRevision = 0
    private var selection: (profile: ArchiveProfile, session: StoreSession, offerRevision: Int)?
    @ObservationIgnored private(set) var application: Task<Void, Never>?

    var pendingProfile: ArchiveProfile? { selection?.profile }

    func selectedProfileID(using controller: ArchiveProfileController?) -> String? {
        pendingProfile?.id ?? controller?.lastAppliedProfileID
    }

    init(offeredProfile: ArchiveProfile? = nil) {
        self.offeredProfile = offeredProfile
    }

    /// Highlight immediately. Never interrupt a folder edit, but keep only the latest
    /// choice waiting behind it. Closing the window doesn't cancel an accepted click.
    func select(_ profile: ArchiveProfile, using controller: ArchiveProfileController) {
        selection = (profile, controller.catalog.session, offerRevision)
        guard application == nil else { return }
        application = Task {
            defer {
                selection = nil
                application = nil
            }
            while let current = selection, current.session === controller.catalog.session {
                let applied = await controller.apply(current.profile)
                guard selection?.session === current.session, pendingProfile?.id == current.profile.id else { continue }
                // Opening another link, even to the same setup, is a new preview.
                if applied, current.offerRevision == offerRevision { offeredProfile = nil }
                break
            }
        }
    }
}

/// The window shown at the first launch, and again from the menu or Settings:
/// choosing a starting setup, adaptive capture/recall steps, browser connection,
/// recording controls, where items are kept, starting at login, and the permissions in
/// System Settings the build's capabilities need.
final class GettingStartedWindow: NSWindow {
    static let menuTitle = "Getting Started…"
    let state: GettingStartedState

    /// - Parameter chooseReactions: edits individual reactions in Settings.
    init(
        catalog: ReactionCatalog,
        chooseReactions: @escaping () -> Void,
        connection: BrowserConnection,
        recording: RecordingController,
        storeLocation: StoreLocationController,
        loginItem: LoginItemController? = nil,
        permissions: [SettingsPermissionController] = [],
        profileController: ArchiveProfileController? = nil,
        offeredProfile: ArchiveProfile? = nil,
        showSettings: ((SettingsPane) -> Void)? = nil,
        showHistory: (() -> Void)? = nil,
        mcpCommand: String? = nil
    ) {
        let state = GettingStartedState(offeredProfile: offeredProfile)
        state.isReturningUser = profileController?.preferences.hasShownGettingStarted == true
        self.state = state
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: GettingStartedView.width, height: 540),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        title = "Getting Started"
        isReleasedWhenClosed = false
        let view = GettingStartedView(
            catalog: catalog,
            chooseReactions: chooseReactions,
            connection: connection,
            recording: recording,
            storeLocation: storeLocation,
            loginItem: loginItem ?? LoginItemController(),
            permissions: permissions,
            profileController: profileController,
            state: state,
            showSettings: showSettings,
            showHistory: showHistory,
            mcpCommand: mcpCommand
        ) { [weak self] in
            self?.close()
        }
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]
        contentViewController = hosting
        // Centred at the height the steps take, not the height the window was made with.
        setContentSize(hosting.view.fittingSize)
        center()
    }

    func reopen(offering profile: ArchiveProfile?) {
        state.isReturningUser = true
        if let profile { state.offeredProfile = profile }
    }
}

struct GettingStartedView: View {
    static let width: CGFloat = 560

    let catalog: ReactionCatalog
    let chooseReactions: () -> Void
    @Bindable var connection: BrowserConnection
    @Bindable var recording: RecordingController
    let storeLocation: StoreLocationController
    @Bindable var loginItem: LoginItemController
    let permissions: [SettingsPermissionController]
    let profileController: ArchiveProfileController?
    @Bindable var state: GettingStartedState
    let showSettings: ((SettingsPane) -> Void)?
    let showHistory: (() -> Void)?
    let mcpCommand: String?
    let done: () -> Void

    @State private var slowProfileID: String?
    @FocusState private var focusedProfileID: String?
    @State private var copiedMCPCommand = false
    @State private var copiedMCPJSON = false

    /// What the window says the application is for, under its name.
    static let summary = "Everything you like, kept as ordinary files you own."

    /// Leave room for the title bar and keep the controls in reach on a laptop.
    static func contentHeight(visibleHeight: CGFloat) -> CGFloat {
        min(760, max(440, visibleHeight - 56))
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    steps
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                        .id("setup-top")
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: state.offerRevision) {
                    // A link is a new preview, even if it offers the same setup.
                    // Applying a card or dismissing an offer leaves the scroll alone.
                    if state.offeredProfile != nil { scroll.scrollTo("setup-top", anchor: .top) }
                }
            }
            Divider()
            SiteRecordingControls(recording: recording)
                .disabled(state.pendingProfile != nil)
                .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            Divider()
            localSave
        }
        .frame(width: Self.width, height: Self.contentHeight(visibleHeight: NSScreen.main?.visibleFrame.height ?? 800))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
            for permission in permissions { permission.refresh() }
        }
    }

    /// This stays in view while the user explores setups. The menu and a
    /// setup can both change the current visibility of the floating button.
    private var localSave: some View {
        let visible = recording.preferences.isButtonVisible
        return VStack(alignment: .leading, spacing: 5) {
            Label(visible ? "Save a file" : "Save from the clipboard", systemImage: visible ? "hand.draw" : "doc.on.clipboard")
                .font(.headline)
            Text(catalog.countsLoaded && catalog.reactions.isEmpty
                 ? "Choose a setup or edit your reactions before saving."
                 : LocalSave.instruction(buttonVisible: visible))
                .lineLimit(2, reservesSpace: true)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if let showHistory {
                    Button(LocalSave.historyTitle, action: showHistory)
                }
                Button(StoreLocationController.finderTitle) { storeLocation.showInFinder() }
                    .disabled(storeLocation.isMoving)
                Spacer()
                // Done only closes the window. A recording choice is separate.
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
                    .disabled(state.pendingProfile != nil)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 42, height: 42)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.isReturningUser ? "Your current setup" : "Welcome to Universal Like Button")
                        .font(.title2.weight(.semibold))
                    Text(state.isReturningUser
                         ? "We found your archive and preferences. Nothing changes until you choose."
                         : Self.summary)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let offered = state.offeredProfile {
                offeredBanner(for: offered)
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Choose a setup (optional)").font(.headline)
                    Spacer()
                    Button("Edit Reactions…") { chooseReactions() }
                        .help("Change individual reactions without applying a setup.")
                        .disabled(state.pendingProfile != nil)
                }
                Text("Click a card to change your button, site recording and History right away. Your files and custom folders stay in place.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                setupStatus
                profileGrid
            }
            Divider()
            ForEach(followUpSteps, id: \.self) { step in
                followUpStep(step)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Offered Profile Banner

    private func offeredBanner(for profile: ArchiveProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Setup offered from a link: \(profile.title)")
                .font(.headline)
            Text(profile.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let preview = profileController?.previewSummary(for: profile) {
                Text(preview)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Apply \(profile.title)") {
                    if let profileController { state.select(profile, using: profileController) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(profileController == nil)
                Button("Dismiss") {
                    state.offeredProfile = nil
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - Profile Grid

    private var setupStatus: some View {
        let message = statusMessage
        return HStack(spacing: 8) {
            Text(message)
                .font(.caption)
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.secondary)
                .help(message)
                .accessibilityLabel(message)
            if state.pendingProfile == nil, let profileController, let retry = profileController.retryProfile {
                Button("Retry") { state.select(retry, using: profileController) }
                    .controlSize(.small)
                    .accessibilityLabel("Retry " + retry.title)
            }
        }
        .task(id: state.pendingProfile?.id) {
            slowProfileID = nil
            guard let id = state.pendingProfile?.id else { return }
            do {
                try await Task.sleep(for: .milliseconds(200))
                if !Task.isCancelled { slowProfileID = id }
            } catch {}
        }
    }

    private var statusMessage: String {
        if let pending = state.pendingProfile, slowProfileID == pending.id {
            return "Applying \(pending.title)…"
        }
        if let outcome = profileController?.lastOutcome { return outcome }
        if let profile = profileController?.activeProfile { return "Last applied setup · \(profile.title)" }
        return "Edit Reactions lets you change individual reactions without applying a setup."
    }

    private var profileGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(ArchiveProfile.all) { profile in
                profileCard(profile)
            }
        }
    }

    private func profileCard(_ profile: ArchiveProfile) -> some View {
        let isSelected = state.selectedProfileID(using: profileController) == profile.id
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button {
            if let profileController { state.select(profile, using: profileController) }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(profile.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .font(.subheadline)
                        .opacity(isSelected ? 1 : 0)
                        .accessibilityHidden(true)
                }
                HStack(spacing: 4) {
                    ForEach(profile.reactionSet.entries) { entry in
                        let face = Self.face(of: entry.reaction, style: profile.symbolStyle)
                        Image(nsImage: ReactionArtwork.image(of: face, side: 16))
                            .accessibilityHidden(true)
                    }
                }
                Text(profile.behaviorSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.045), in: shape)
            .overlay {
                if isSelected {
                    shape.strokeBorder(Color.accentColor, lineWidth: 1.5)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(profileController == nil)
        .focused($focusedProfileID, equals: profile.id)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            guard let index = ArchiveProfile.all.firstIndex(of: profile) else { return .ignored }
            let offset = switch press.key {
            case .leftArrow: -1
            case .rightArrow: 1
            case .upArrow: -2
            default: 2
            }
            let next = index + offset
            guard ArchiveProfile.all.indices.contains(next) else { return .ignored }
            focusedProfileID = ArchiveProfile.all[next].id
            return .handled
        }
        .accessibilityLabel(profile.title)
        .accessibilityValue(isSelected ? (state.pendingProfile == nil ? "Last applied setup" : "Applying") : "")
        .accessibilityHint("\(profile.behaviorSummary). Applies these settings immediately.")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static func face(of reaction: Reaction, style: SymbolStyle) -> ReactionFace {
        if style == .emoji, let emoji = reaction.emoji { return .emoji(emoji) }
        return .icon(reaction.icon)
    }

    // MARK: - Steps After the Starting Setup

    private var followUpSteps: [GettingStartedStep] {
        Self.followUpSteps(for: emphasis, offering: permissions)
    }

    /// The steps after the first: those the starting setup's emphasis puts there, then
    /// starting at login, then each permission the build offers now.
    static func followUpSteps(
        for emphasis: OnboardingEmphasis?,
        offering permissions: [SettingsPermissionController]
    ) -> [GettingStartedStep] {
        setupSteps(for: emphasis)
            + [.startAtLogin]
            + permissions.filter(\.isOffered).map { .permission(id: $0.permission.id) }
    }

    private var emphasis: OnboardingEmphasis? { profileController?.activeProfile?.onboardingEmphasis }

    /// Keep the optional browser and archive controls in the same place as
    /// the setup changes. The developer setup also offers the local MCP command.
    static func setupSteps(for emphasis: OnboardingEmphasis?) -> [GettingStartedStep] {
        (emphasis == .modelContextServer ? [.assistant] : []) + [.browser, .location]
    }

    @ViewBuilder
    private func followUpStep(_ step: GettingStartedStep) -> some View {
        switch step {
        case .assistant:
            mcpStep()
        case .browser:
            browserStep()
        case .location:
            locationStep()
        case .startAtLogin:
            startAtLoginStep()
        case .permission(let id):
            if let permission = permissions.first(where: { $0.permission.id == id }) {
                permissionStep(permission)
            }
        }
    }

    private func browserStep() -> some View {
        SetupOption(title: "Browser saving (optional)") {
            BrowserConnectionView(connection: connection, showsAdvancedControls: false)
            if emphasis == .shoppingWishlists {
                Text("With the extension, right-click a product page to save a price and a link. Checkout and payment pages are excluded.")
                    .foregroundStyle(.secondary)
            }
            if let showSettings {
                Button("Browser Settings…") { showSettings(.browser) }
                    .disabled(state.pendingProfile != nil)
            }
        }
    }

    private func mcpStep() -> some View {
        let command = mcpCommand ?? Self.mcpCLICommand()
        let jsonConfig = Self.mcpServersJSON(executablePath: Self.executablePath(from: mcpCommand))
        return SetupOption(title: "Connect your AI assistant") {
            Text("Point Claude Desktop, Claude Code or Cursor to your local folder over stdio MCP (`serve-mcp`). Control-Option-Command-L saves the clipboard under your first reaction with provenance.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                Text("Claude Code")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text(command)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    Button(copiedMCPCommand ? "Copied" : "Copy Command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                        copiedMCPCommand = true
                    }
                }
                Text("Claude Desktop / Cursor (`mcpServers`)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 8) {
                    Text(jsonConfig)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    Button(copiedMCPJSON ? "Copied" : "Copy JSON") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(jsonConfig, forType: .string)
                        copiedMCPJSON = true
                    }
                }
            }
        }
    }

    private func startAtLoginStep() -> some View {
        SetupOption(title: "Start at login (optional)") {
            LoginItemControls(loginItem: loginItem)
        }
    }

    private func permissionStep(_ permission: SettingsPermissionController) -> some View {
        SetupOption(title: permission.permission.title) {
            Text(permission.permission.purpose)
                .foregroundStyle(.secondary)
            switch permission.standing {
            case .granted:
                Label {
                    Text("Allowed")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
                }
            case .unrequested:
                Button(permission.permission.requestTitle) {
                    Task { await permission.request() }
                }
                .disabled(permission.isRequesting)
            case .refused:
                Text(permission.instruction)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Open System Settings") { permission.openSystemSettings() }
            case .restricted:
                Text("This Mac’s configuration does not allow it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func locationStep() -> some View {
        SetupOption(title: StoreLocationController.folderTitle) {
            Text(verbatim: storeLocation.displayedPath)
                .textSelection(.enabled)
                .foregroundStyle(.secondary)
            switch emphasis {
            case .browserAndImport:
                Text("Import bookmarks, likes or stars from an exported file.")
            case .clipboardAndReview:
                Text("In History, press Command-R to review the items you saved.")
            case .visualCapture:
                Text("In History, group images by site to see where you found them.")
            default:
                EmptyView()
            }
            if let showSettings {
                HStack {
                    Button("General Settings…") { showSettings(.general) }
                    Button(SettingsPane.archive.title + "…") { showSettings(.archive) }
                }
                .disabled(storeLocation.isMoving || state.pendingProfile != nil)
            }
        }
    }

    static func defaultMCPExecutablePath(executablePath: String? = Bundle.main.executablePath) -> String {
        if let executablePath, !executablePath.isEmpty {
            return executablePath
        }
        return "/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button"
    }

    static func mcpCLICommand(executablePath: String? = Bundle.main.executablePath) -> String {
        "claude mcp add universal-like-button -- \"\(defaultMCPExecutablePath(executablePath: executablePath))\" serve-mcp"
    }

    static func mcpServersJSON(executablePath: String? = Bundle.main.executablePath) -> String {
        let payload: [String: Any] = [
            "mcpServers": [
                "universal-like-button": [
                    "command": defaultMCPExecutablePath(executablePath: executablePath),
                    "args": ["serve-mcp"],
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ),
            let text = String(data: data, encoding: .utf8)
        else {
            return ""
        }
        return text
    }

    private static func executablePath(from customCommand: String?) -> String? {
        guard let customCommand else { return Bundle.main.executablePath }
        let trimmed = customCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\""),
           let closingQuote = trimmed.dropFirst().firstIndex(of: "\"") {
            return String(trimmed[trimmed.index(after: trimmed.startIndex)..<closingQuote])
        }
        if let firstToken = trimmed.split(whereSeparator: \.isWhitespace).first {
            return String(firstToken)
        }
        return Bundle.main.executablePath
    }
}

/// A step of the Getting Started window after the choice of a starting setup.
enum GettingStartedStep: Hashable {
    /// Connecting an AI assistant over the Model Context Protocol.
    case assistant
    case browser
    /// Where the items are kept.
    case location
    case startAtLogin
    /// A permission in System Settings the build offers, by its identifier.
    case permission(id: String)
}

/// The first save works without any of these optional details.
private struct SetupOption<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                content
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
        } label: {
            Text(title).font(.headline)
        }
    }
}
