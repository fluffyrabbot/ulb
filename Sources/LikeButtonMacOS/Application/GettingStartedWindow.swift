// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import Observation
import SwiftUI

@MainActor
@Observable
final class GettingStartedState {
    var offeredProfile: ArchiveProfile?

    init(offeredProfile: ArchiveProfile? = nil) {
        self.offeredProfile = offeredProfile
    }
}

/// The window shown at the first launch, and again from the menu or Settings:
/// choosing a starting setup, adaptive capture/recall steps, browser connection,
/// recording controls, and where items are kept.
final class GettingStartedWindow: NSWindow {
    private let state: GettingStartedState

    /// - Parameter chooseReactions: opens the choosing of the button's reactions.
    init(
        catalog: ReactionCatalog,
        chooseReactions: @escaping () -> Void,
        connection: BrowserConnection,
        recording: RecordingController,
        storeLocation: StoreLocationController,
        profileController: ArchiveProfileController? = nil,
        offeredProfile: ArchiveProfile? = nil,
        openArchiveSettings: (() -> Void)? = nil,
        mcpCommand: String? = nil
    ) {
        let state = GettingStartedState(offeredProfile: offeredProfile)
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
            profileController: profileController,
            state: state,
            openArchiveSettings: openArchiveSettings,
            mcpCommand: mcpCommand
        ) { [weak self] in
            self?.close()
        }
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]
        contentViewController = hosting
        center()
    }

    func offer(_ profile: ArchiveProfile) {
        state.offeredProfile = profile
    }
}

struct GettingStartedView: View {
    static let width: CGFloat = 560

    let catalog: ReactionCatalog
    let chooseReactions: () -> Void
    @Bindable var connection: BrowserConnection
    @Bindable var recording: RecordingController
    let storeLocation: StoreLocationController
    let profileController: ArchiveProfileController?
    @Bindable var state: GettingStartedState
    let openArchiveSettings: (() -> Void)?
    let mcpCommand: String?
    let done: () -> Void

    @State private var copiedMCPCommand = false
    @State private var copiedMCPJSON = false

    /// What the window says the application is for, under its name.
    static let summary = "Everything you like, kept as ordinary files you own."

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to Universal Like Button").font(.title2.weight(.semibold))
                    Text(Self.summary).foregroundStyle(.secondary)
                }
            }

            if let offered = state.offeredProfile {
                offeredBanner(for: offered)
            }

            Step(number: 1, title: "Choose a starting setup") {
                profileGrid
                if let outcome = profileController?.lastOutcome {
                    Text(outcome)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    ButtonPreview(catalog: catalog)
                    Button("Customize Reactions…") { chooseReactions() }
                }
            }

            adaptiveFollowUpSteps

            HStack {
                Spacer()
                Button("Done") {
                    // Leaving the switch on, having read what it does, answers the notice.
                    if recording.showsNotice { recording.keepRecording() }
                    done()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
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
                    if profileController?.apply(profile) == true { state.offeredProfile = nil }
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

    private var profileGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(ArchiveProfile.all) { profile in
                profileCard(profile)
            }
        }
    }

    private func profileCard(_ profile: ArchiveProfile) -> some View {
        let isSelected = profileController?.lastAppliedProfileID == profile.id
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button {
            if profileController?.apply(profile) == true { state.offeredProfile = nil }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(profile.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                            .font(.subheadline)
                            .accessibilityHidden(true)
                    }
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
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(9)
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
        .accessibilityLabel(profile.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static func face(of reaction: Reaction, style: SymbolStyle) -> ReactionFace {
        if style == .emoji, let emoji = reaction.emoji { return .emoji(emoji) }
        return .icon(reaction.icon)
    }

    // MARK: - Adaptive Follow-up Steps

    @ViewBuilder
    private var adaptiveFollowUpSteps: some View {
        switch profileController?.activeProfile?.onboardingEmphasis {
        case .manualFolders:
            dragStep(number: 2, description: "Drop an image, a file, a link or text on a reaction to save it there. Click a reaction to open the history; drag the button to move it.")
            locationStep(
                number: 3,
                extraNote: "Site recording is off, and the browser extension is optional for manual right-click saving.",
                showsArchiveImport: Self.showsArchiveImport(for: .manualFolders)
            )
        case .modelContextServer:
            mcpStep(number: 2)
            browserStep(number: 3, showsRecordingToggle: false)
            locationStep(number: 4, extraNote: nil, showsArchiveImport: Self.showsArchiveImport(for: .modelContextServer))
        case .browserAndImport:
            browserStep(number: 2, showsRecordingToggle: true)
            archiveImportStep(number: 3)
            locationStep(number: 4, extraNote: nil, showsArchiveImport: Self.showsArchiveImport(for: .browserAndImport))
        case .clipboardAndReview:
            Step(number: 2, title: "Click to save your clipboard") {
                Text("Clicking a reaction on the button saves the clipboard there with source application and page provenance noted. Press Command-R in the history for Review triage.")
                    .foregroundStyle(.secondary)
            }
            browserStep(number: 3, showsRecordingToggle: false)
            locationStep(number: 4, extraNote: nil, showsArchiveImport: Self.showsArchiveImport(for: .clipboardAndReview))
        case .visualCapture:
            Step(number: 2, title: "Drop images onto the vertical button") {
                Text("The button sits vertically along the edge of your screen; drag images, links or files onto a reaction, or right-click images in the browser. History opens as a compact square grid by site.")
                    .foregroundStyle(.secondary)
            }
            browserStep(number: 3, showsRecordingToggle: false)
            locationStep(number: 4, extraNote: nil, showsArchiveImport: Self.showsArchiveImport(for: .visualCapture))
        case .shoppingWishlists:
            Step(number: 2, title: "Save products from any store") {
                Text("Right-click any product page or press Control-Shift-L to save its photo, price snapshot and clean link. Checkout and payment pages are excluded automatically, and History groups items by store.")
                    .foregroundStyle(.secondary)
            }
            browserStep(number: 3, showsRecordingToggle: false)
            locationStep(number: 4, extraNote: nil, showsArchiveImport: Self.showsArchiveImport(for: .shoppingWishlists))
        case nil, .reactionsAndCard:
            dragStep(number: 2, description: "Drop an image, a file, a link or text on a reaction to save it there. Click a reaction to open the history; drag the button to move it.")
            browserStep(number: 3, showsRecordingToggle: false)
            Step(number: 4, title: "Choose what is recorded") {
                Text(BrowserSettingsView.noticeText)
                    .foregroundStyle(.secondary)
                Toggle(BrowserSettingsView.recordingTitle, isOn: $recording.isRecording)
            }
            locationStep(number: 5, extraNote: nil, showsArchiveImport: Self.showsArchiveImport(for: .reactionsAndCard))
        }
    }

    private func dragStep(number: Int, description: String) -> some View {
        Step(number: number, title: "Drag anything onto the button") {
            Text(description)
                .foregroundStyle(.secondary)
        }
    }

    private func browserStep(number: Int, showsRecordingToggle: Bool) -> some View {
        Step(number: number, title: "Connect your browser") {
            if let registration = connection.registration {
                RegistrationLabel(registration: registration)
            }
            if connection.registration?.isRegistered != true {
                HStack(spacing: 10) {
                    Button("Register with Browsers") { connection.registerWithBrowsers() }
                    if connection.registration == nil || connection.registration == .notRegistered {
                        Text("Writes a local native messaging manifest for browsers you use.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            ExtensionInstallationView(connection: connection)
            if showsRecordingToggle {
                Toggle(BrowserSettingsView.recordingTitle, isOn: $recording.isRecording)
            }
        }
    }

    private func mcpStep(number: Int) -> some View {
        let command = mcpCommand ?? Self.mcpCLICommand()
        let jsonConfig = Self.mcpServersJSON(executablePath: Self.executablePath(from: mcpCommand))
        return Step(number: number, title: "Connect your AI assistant") {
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

    private func archiveImportStep(number: Int) -> some View {
        Step(number: number, title: "Backfill existing likes and stars") {
            Text("Import an X like.js archive, GitHub Stars JSON, Bluesky Likes JSON or browser bookmarks HTML straight into your folders.")
                .foregroundStyle(.secondary)
            if let openArchiveSettings {
                Button("Open Archive Import…") { openArchiveSettings() }
            }
        }
    }

    private func locationStep(number: Int, extraNote: String?, showsArchiveImport: Bool) -> some View {
        Step(number: number, title: "Find your items") {
            Text("They are kept in \(storeLocation.displayedPath), one folder to each reaction.")
                .foregroundStyle(.secondary)
            if let extraNote {
                Text(extraNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Show in Finder") { storeLocation.showInFinder() }
                Button("Change…") { storeLocation.chooseFolder() }
                    .disabled(storeLocation.isMoving)
                if showsArchiveImport, let openArchiveSettings {
                    Button("Archive Import…") { openArchiveSettings() }
                }
            }
        }
    }

    static func showsArchiveImport(for emphasis: OnboardingEmphasis?) -> Bool {
        switch emphasis {
        case .modelContextServer, .clipboardAndReview: true
        default: false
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

/// A numbered step of the Getting Started window.
private struct Step<Content: View>: View {
    let number: Int
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.accentColor))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                content.fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
