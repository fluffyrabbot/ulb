// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonApplicationInterface
import LikeButtonCore
import SwiftUI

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

            GettingStartedProfileSection(
                state: state,
                profileController: profileController,
                chooseReactions: chooseReactions
            )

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
                GettingStartedMCPCard(mcpCommand: mcpCommand)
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
                    if state.saveSampleItemHandler != nil {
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
}

/// Compact grouped card used on Steps 1–3 of Getting Started.
struct SetupCard<Content: View>: View {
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
