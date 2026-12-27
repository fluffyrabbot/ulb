// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonApplicationInterface
import LikeButtonCore
import Observation
import SwiftUI

/// The three compact pages of the Getting Started window.
enum GettingStartedPage: Int, CaseIterable, Identifiable, Hashable {
    case setup = 0
    case browser = 1
    case finish = 2

    var id: Int { rawValue }

    var stepNumber: Int { rawValue + 1 }

    var title: String {
        switch self {
        case .setup: "Setup"
        case .browser: "Browser"
        case .finish: "Start Saving"
        }
    }

    var next: GettingStartedPage? {
        GettingStartedPage(rawValue: rawValue + 1)
    }

    var previous: GettingStartedPage? {
        GettingStartedPage(rawValue: rawValue - 1)
    }
}

struct SampleSaveConfirmation: Equatable, Sendable {
    let reactionTitle: String
    let fileURL: URL

    var fileName: String { fileURL.lastPathComponent }
}

@MainActor
@Observable
final class GettingStartedState {
    var page: GettingStartedPage = .setup
    var isReturningUser = false
    var savedSample: SampleSaveConfirmation?
    var sampleSaveError: String?
    @ObservationIgnored var saveSampleItemHandler: (@MainActor () throws -> SampleSaveConfirmation)?
    @ObservationIgnored var revealFileHandler: (@MainActor (URL) -> Void)?

    @discardableResult
    func saveSampleItem() -> SampleSaveConfirmation? {
        guard let saveSampleItemHandler else { return nil }
        sampleSaveError = nil
        do {
            let confirmation = try saveSampleItemHandler()
            savedSample = confirmation
            return confirmation
        } catch {
            sampleSaveError = "Couldn’t save a sample item. \(error.localizedDescription)"
            return nil
        }
    }

    func revealSavedSample(fallback: () -> Void = {}) {
        guard let fileURL = savedSample?.fileURL, let revealFileHandler else {
            fallback()
            return
        }
        revealFileHandler(fileURL)
    }
    var offeredProfile: ArchiveProfile? {
        didSet {
            offerRevision &+= 1
            if offeredProfile != nil { page = .setup }
        }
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

/// The window shown at the first launch, and again from the menu or Settings, broken into
/// three compact steps: starting setup, browser & site recording, and archive/system/first save.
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
        saveSampleItem: (@MainActor () throws -> SampleSaveConfirmation)? = nil,
        revealFile: (@MainActor (URL) -> Void)? = nil,
        mcpCommand: String? = nil
    ) {
        let state = GettingStartedState(offeredProfile: offeredProfile)
        state.isReturningUser = profileController?.preferences.hasShownGettingStarted == true
        state.saveSampleItemHandler = saveSampleItem
        state.revealFileHandler = revealFile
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
            saveSampleItem: saveSampleItem,
            revealFile: revealFile,
            mcpCommand: mcpCommand
        ) { [weak self] in
            self?.close()
        }
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]
        contentViewController = hosting
        setContentSize(hosting.view.fittingSize)
        center()
    }

    func reopen(offering profile: ArchiveProfile?) {
        state.isReturningUser = true
        state.page = .setup
        if let profile { state.offeredProfile = profile }
    }
}

struct GettingStartedView: View {
    static let width: CGFloat = 600
    static let customReactionsFocusID = "__custom_reactions__"

    private enum MCPSnippetFormat: String, CaseIterable, Identifiable {
        case cli
        case json

        var id: String { rawValue }
        var title: String {
            switch self {
            case .cli: "Claude Code"
            case .json: "Claude Desktop / Cursor"
            }
        }
    }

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
    let saveSampleItem: (@MainActor () throws -> SampleSaveConfirmation)?
    let revealFile: (@MainActor (URL) -> Void)?
    let mcpCommand: String?
    let done: () -> Void

    @State private var slowProfileID: String?
    @FocusState private var focusedProfileID: String?
    @State private var mcpFormat: MCPSnippetFormat = .cli
    @State private var copiedMCPCommand = false
    @State private var copiedMCPJSON = false
    @State private var isShowingAdoptSheet = false
    @State private var adoptedNotice: String?

    /// What the window says the application is for, under its name.
    static let summary = "Everything you like, kept as ordinary files you own."

    /// Keep the multi-step window compact and well inside any laptop display.
    static func contentHeight(visibleHeight: CGFloat) -> CGFloat {
        min(560, max(440, visibleHeight - 64))
    }

    var body: some View {
        VStack(spacing: 0) {
            stepBar
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    pageContent
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .id("setup-top")
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: state.offerRevision) {
                    if state.offeredProfile != nil { scroll.scrollTo("setup-top", anchor: .top) }
                }
                .onChange(of: state.page) {
                    scroll.scrollTo("setup-top", anchor: .top)
                }
            }
            Divider()
            footerBar
        }
        .frame(width: Self.width, height: Self.contentHeight(visibleHeight: NSScreen.main?.visibleFrame.height ?? 800))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
            for permission in permissions { permission.refresh() }
        }
        .sheet(isPresented: $isShowingAdoptSheet) {
            LibraryAdoptionSheet(
                store: catalog.store,
                bindingStore: .defaultStore()
            ) {
                adoptedNotice = "Adopted folder read-only — your files stay untouched."
                catalog.session.requestReload(preparing: true)
            }
        }
    }

    // MARK: - Top Step Bar

    private var stepBar: some View {
        HStack(spacing: 8) {
            ForEach(Array(GettingStartedPage.allCases.enumerated()), id: \.element) { index, page in
                let isSelected = state.page == page
                let showsNoticeDot = page == .browser && recording.showsNotice
                Button {
                    state.page = page
                } label: {
                    HStack(spacing: 6) {
                        Text("\(page.stepNumber)")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .frame(width: 18, height: 18)
                            .foregroundStyle(isSelected ? Color.white : Color.secondary)
                            .background(
                                isSelected ? Color.accentColor : Color.primary.opacity(0.08),
                                in: Circle()
                            )
                        Text(page.title)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        if showsNoticeDot {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 6, height: 6)
                                .accessibilityLabel("Recording notice pending")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        isSelected ? Color.accentColor.opacity(0.12) : Color.clear,
                        in: Capsule()
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Step \(page.stepNumber): \(page.title)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])

                if index + 1 < GettingStartedPage.allCases.count {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
    }

    // MARK: - Active Page

    @ViewBuilder private var pageContent: some View {
        switch state.page {
        case .setup:
            setupPage
        case .browser:
            browserPage
        case .finish:
            finishPage
        }
    }

    // MARK: - Step 1: Starting Setup

    private var setupPage: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.isReturningUser ? "Your current setup" : "Welcome to Universal Like Button")
                        .font(.title3.weight(.semibold))
                    Text(state.isReturningUser
                         ? "We found your archive and preferences. Nothing changes until you choose."
                         : Self.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let offered = state.offeredProfile {
                offeredBanner(for: offered)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Choose a starting setup (optional)")
                    .font(.headline)
                Text("Click a card to update your button, site recording and History right away. Your files and custom folders stay in place.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                setupStatus
                profileGrid
            }

            existingArchiveCard
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var existingArchiveCard: some View {
        SetupCard(title: "Already have an archive?", systemImage: "folder.badge.gearshape") {
            Text("Adopt an existing folder read-only (zero bytes written), import bookmarks or likes, or point to a store folder you already keep.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let adoptedNotice {
                Label(adoptedNotice, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            HStack(spacing: 8) {
                Button("Adopt Existing Folder…") {
                    isShowingAdoptSheet = true
                }
                .accessibilityIdentifier("getting-started-adopt-folder-button")
                if let showSettings {
                    Button("Import Bookmarks / Likes…") {
                        showSettings(.archive)
                    }
                    Button("Choose Store Folder…") {
                        showSettings(.general)
                    }
                }
            }
            .controlSize(.small)
            .disabled(state.pendingProfile != nil || storeLocation.isMoving)
        }
    }

    // MARK: - Step 2: Browser & Site Recording

    private var browserPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Browser & Site Recording")
                    .font(.title3.weight(.semibold))
                Text("Connect Safari or Chromium, and choose whether reactions you give on sites are archived automatically.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SetupCard(title: "Connect Safari (recommended)") {
                BrowserConnectionView(connection: connection, showsAdvancedControls: false)
                if emphasis == .shoppingWishlists {
                    Text("With the extension, right-click a product page to save a price and a link. Checkout and payment pages are excluded.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let showSettings {
                    HStack {
                        Spacer()
                        Button("Browser Settings…") { showSettings(.browser) }
                            .controlSize(.small)
                            .disabled(state.pendingProfile != nil)
                    }
                }
            }

            SetupCard(title: nil) {
                SiteRecordingControls(recording: recording)
                    .disabled(state.pendingProfile != nil)
                if let showSettings {
                    HStack {
                        Spacer()
                        Button("Site Recording Settings…") { showSettings(.recording) }
                            .controlSize(.small)
                            .disabled(state.pendingProfile != nil)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Step 3: Archive, System & First Save

    private var finishPage: some View {
        let offeredPermissions = permissions.filter(\.isOffered)
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Archive & First Save")
                    .font(.title3.weight(.semibold))
                Text("Your saves live as ordinary Finder folders. Try a save right away or adjust system options below.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            localSaveCard
            locationCard
            if emphasis == .modelContextServer {
                mcpCard
            }
            systemCard(offeredPermissions: offeredPermissions)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var localSaveCard: some View {
        let visible = recording.preferences.isButtonVisible
        let hasReactions = !catalog.countsLoaded || !catalog.reactions.isEmpty
        return SetupCard(
            title: visible ? "Save a file" : "Save from the clipboard",
            systemImage: visible ? "hand.draw" : "doc.on.clipboard"
        ) {
            Text(!hasReactions
                 ? "Choose a setup or edit your reactions before saving."
                 : LocalSave.instruction(buttonVisible: visible))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let confirmation = state.savedSample {
                VStack(alignment: .leading, spacing: 6) {
                    Label {
                        Text("Saved “\(confirmation.fileName)” to \(confirmation.reactionTitle)/")
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.green)
                    }
                    HStack(spacing: 8) {
                        Button(StoreLocationController.finderTitle) {
                            state.revealSavedSample { storeLocation.showInFinder() }
                        }
                        .disabled(storeLocation.isMoving)
                        if let showHistory {
                            Button("Open History", action: showHistory)
                        }
                    }
                    .controlSize(.small)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.green.opacity(0.25), lineWidth: 1)
                )
            } else {
                HStack(spacing: 8) {
                    if state.saveSampleItemHandler != nil || saveSampleItem != nil {
                        Button("Save a Sample Item") {
                            state.saveSampleItem()
                        }
                        .disabled(!hasReactions || state.pendingProfile != nil || storeLocation.isMoving)
                    }
                    if let showHistory {
                        Button(LocalSave.historyTitle, action: showHistory)
                    }
                    Button(StoreLocationController.finderTitle) { storeLocation.showInFinder() }
                        .disabled(storeLocation.isMoving)
                }
            }
            if let sampleError = state.sampleSaveError {
                Label(sampleError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var locationCard: some View {
        SetupCard(title: StoreLocationController.folderTitle, systemImage: "folder") {
            Text(verbatim: storeLocation.displayedPath)
                .font(.callout)
                .textSelection(.enabled)
                .foregroundStyle(.secondary)
            switch emphasis {
            case .browserAndImport:
                Text("Import bookmarks, likes or stars from an exported file.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .clipboardAndReview:
                Text("In History, press Command-R to review the items you saved.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .visualCapture:
                Text("In History, group images by site to see where you found them.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            default:
                EmptyView()
            }
            if let showSettings {
                HStack(spacing: 8) {
                    Button("General Settings…") { showSettings(.general) }
                    Button(SettingsPane.archive.title + "…") { showSettings(.archive) }
                }
                .controlSize(.small)
                .disabled(storeLocation.isMoving || state.pendingProfile != nil)
            }
        }
    }

    private var mcpCard: some View {
        let command = mcpCommand ?? Self.mcpCLICommand()
        let jsonConfig = Self.mcpServersJSON(executablePath: Self.executablePath(from: mcpCommand))
        return SetupCard(title: "Connect your AI assistant", systemImage: "terminal") {
            Text("Point Claude Desktop, Claude Code or Cursor to your local folder over stdio MCP (`serve-mcp`). Control-Option-Command-L saves the clipboard under your first reaction with provenance.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Picker("Client", selection: $mcpFormat) {
                ForEach(MCPSnippetFormat.allCases) { format in
                    Text(format.title).tag(format)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            switch mcpFormat {
            case .cli:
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
                    .controlSize(.small)
                    .task(id: copiedMCPCommand) {
                        guard copiedMCPCommand else { return }
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        copiedMCPCommand = false
                    }
                }
            case .json:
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
                    .controlSize(.small)
                    .task(id: copiedMCPJSON) {
                        guard copiedMCPJSON else { return }
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        copiedMCPJSON = false
                    }
                }
            }
        }
    }

    private func systemCard(offeredPermissions: [SettingsPermissionController]) -> some View {
        SetupCard(title: "System (optional)", systemImage: "gearshape") {
            LoginItemControls(loginItem: loginItem)
            ForEach(offeredPermissions, id: \.permission.id) { permission in
                Divider()
                permissionRow(permission)
            }
        }
    }

    private func permissionRow(_ permission: SettingsPermissionController) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(permission.permission.title)
                .font(.subheadline.weight(.medium))
            Text(permission.permission.purpose)
                .font(.caption)
                .foregroundStyle(.secondary)
            switch permission.standing {
            case .granted:
                Label {
                    Text("Allowed")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
                }
                .font(.callout)
            case .unrequested:
                Button(permission.permission.requestTitle) {
                    Task { await permission.request() }
                }
                .controlSize(.small)
                .disabled(permission.isRequesting)
            case .refused:
                Text(permission.instruction)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Open System Settings") { permission.openSystemSettings() }
                    .controlSize(.small)
            case .restricted:
                Text("This Mac’s configuration does not allow it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Footer Navigation

    private var footerBar: some View {
        HStack(spacing: 10) {
            if state.page.previous != nil {
                Button("Back") {
                    if let previous = state.page.previous {
                        state.page = previous
                    }
                }
            }
            Spacer()
            if state.page.next != nil {
                // Done only closes the window. A recording choice is separate.
                Button("Done", action: done)
                    .disabled(state.pendingProfile != nil)
            }
            Button(state.page.next != nil ? "Continue" : "Done") {
                if let next = state.page.next {
                    state.page = next
                } else {
                    done()
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(state.pendingProfile != nil)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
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
                .lineLimit(1)
                .truncationMode(.tail)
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
        return "You can change any individual setting later in Settings."
    }

    private var profileGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 7) {
            ForEach(ArchiveProfile.all) { profile in
                profileCard(profile)
            }
            customReactionsCard
        }
    }

    private var profileGridFocusIDs: [String] {
        ArchiveProfile.all.map(\.id) + [Self.customReactionsFocusID]
    }

    private func handleProfileGridKey(_ press: KeyPress, at focusID: String) -> KeyPress.Result {
        let ids = profileGridFocusIDs
        guard let index = ids.firstIndex(of: focusID) else { return .ignored }
        let offset = switch press.key {
        case .leftArrow: -1
        case .rightArrow: 1
        case .upArrow: -2
        default: 2
        }
        let next = index + offset
        guard ids.indices.contains(next) else { return .ignored }
        focusedProfileID = ids[next]
        return .handled
    }

    private var customReactionsCard: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button {
            chooseReactions()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.subheadline)
                        .foregroundStyle(Color.accentColor)
                    Text("Edit Reactions…")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                Text("Change individual reactions in Settings without applying a preset.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.primary.opacity(0.025), in: shape)
            .overlay(
                shape.strokeBorder(Color.primary.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(state.pendingProfile != nil)
        .focused($focusedProfileID, equals: Self.customReactionsFocusID)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            handleProfileGridKey(press, at: Self.customReactionsFocusID)
        }
        .help("Change individual reactions without applying a setup.")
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
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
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
            handleProfileGridKey(press, at: profile.id)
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

    // MARK: - Follow-up Step Ordering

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

/// Compact grouped card used on Steps 2 and 3 of Getting Started.
private struct SetupCard<Content: View>: View {
    let title: String?
    var systemImage: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                        .font(.headline)
                } else {
                    Text(title)
                        .font(.headline)
                }
            }
            content
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}
