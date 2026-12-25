// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI
import UniformTypeIdentifiers

/// Sub-sections inside Import & Export when Pro adds Markdown Export or Account Backfill.
enum ArchiveSection: String, CaseIterable, Identifiable {
    case importArchive
    case exportMarkdown
    case backfill

    var id: String { rawValue }

    var title: String {
        switch self {
        case .importArchive: "Import"
        case .exportMarkdown: "Markdown Export"
        case .backfill: "Account Backfill"
        }
    }
}

/// The Import & Export pane: personal archive import, plus tabbed Markdown/Obsidian export
/// and Account Backfill when unlocked by a Pro license. Search & Indexing has its own pane.
struct ArchiveSettingsView: View {
    @Bindable var controller: ArchiveSettingsController
    @State private var selectedSection: ArchiveSection = .importArchive
    private var features: ProFeatures { controller.features }

    init(controller: ArchiveSettingsController) {
        self.controller = controller
    }

    private var availableSections: [ArchiveSection] {
        var sections: [ArchiveSection] = [.importArchive]
        if features.isMarkdownExportAvailable {
            sections.append(.exportMarkdown)
        }
        if features.isBacklogRescueAvailable {
            sections.append(.backfill)
        }
        return sections
    }

    private var effectiveSection: ArchiveSection {
        availableSections.contains(selectedSection) ? selectedSection : .importArchive
    }

    var body: some View {
        VStack(spacing: 0) {
            if availableSections.count > 1 {
                Picker("Archive tool", selection: $selectedSection) {
                    ForEach(availableSections) { section in
                        Text(section.title).tag(section)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                Divider()
            }

            Form {
                switch effectiveSection {
                case .importArchive:
                    importSection
                    if features.isLocked && !features.isMarkdownExportAvailable {
                        Section("Pro Tools") {
                            Text("Markdown and Obsidian export, on-device OCR search, and opt-in saved link search unlock with a Pro license in Settings → General.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                case .exportMarkdown:
                    markdownExportSection
                case .backfill:
                    backfillSection
                }
            }
            .formStyle(.grouped)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: availableSections) { _, sections in
            if !sections.contains(selectedSection) {
                selectedSection = .importArchive
            }
        }
        .onChange(of: controller.selectedTargetReactionID) {
            Task { await controller.previewSelectedArchive() }
        }
        .onChange(of: controller.selectedFormat) {
            if controller.previewReport == nil, controller.lastImportReport == nil {
                Task { await controller.previewSelectedArchive() }
            }
        }
    }

    private var importSection: some View {
        Section("Personal Archive Import") {
            Picker("Format", selection: $controller.selectedFormat) {
                ForEach(ArchiveImportFormat.allCases) { format in
                    Text(format.title).tag(format)
                }
            }
            if controller.selectedFormat == .bookmarksHTML || controller.selectedFormat == .discordArchiveJSON {
                Picker("Destination", selection: $controller.selectedTargetReactionID) {
                    Text("Default reaction").tag(Optional<ReactionID>.none)
                    ForEach(controller.availableDestinationReactions, id: \.id) { reaction in
                        Text(reaction.title).tag(Optional(reaction.id))
                    }
                }
            }
            LabeledContent {
                HStack(spacing: 8) {
                    Button(controller.selectedFormat.acceptsDirectories ? "Choose File or Folder…" : "Choose File…") {
                        chooseArchiveFile()
                    }
                    .disabled(controller.isImporting)
                    Button("Import") {
                        Task { await controller.runImport() }
                    }
                    .disabled(controller.selectedFileURL == nil || controller.isImporting)
                }
            } label: {
                Text(controller.selectedFormat.acceptsDirectories ? "Source file or folder" : "Source file")
                Text(controller.selectedFileURL?.lastPathComponent ?? "No file chosen")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let preview = controller.previewSummary {
                Text(preview)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = controller.previewSourceNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let result = controller.importResultSummary {
                Text(result)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = controller.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var markdownExportSection: some View {
        Section("Markdown & Obsidian Export") {
            LabeledContent {
                HStack(spacing: 8) {
                    Button("Choose Folder…") {
                        chooseExportDestination()
                    }
                    .disabled(controller.isExporting)
                    Button("Export to Markdown…") {
                        Task { await controller.runMarkdownExport() }
                    }
                    .disabled(controller.exportDestinationURL == nil || controller.isExporting)
                }
            } label: {
                Text("Destination folder")
                Text(controller.exportDestinationURL?.path(percentEncoded: false) ?? "No folder chosen")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Picker("Media files", selection: $controller.exportMediaMode) {
                ForEach(MarkdownExportMediaMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .disabled(controller.isExporting)
            Picker("Note filename", selection: $controller.exportFileNameTemplate) {
                Text("Original filename").tag("")
                Text("YYYY-MM-DD Title").tag("{{date}} {{slug}}")
                Text("Site - Title").tag("{{site}} - {{slug}}")
                Text("Reaction - Title").tag("{{reaction}} - {{slug}}")
                Text("YYYY-MM-DD Reaction - Title").tag("{{date}} {{reaction}} - {{slug}}")
            }
            .disabled(controller.isExporting)
            Toggle("Organize into reaction folders", isOn: $controller.exportReactionSubfolders)
                .disabled(controller.isExporting)
            Toggle("Include related [[wikilinks]]", isOn: $controller.exportRelatedWikilinks)
                .disabled(controller.isExporting)
            Toggle("Preserve my notes on re-export", isOn: $controller.exportIncrementalManagedBlocks)
                .disabled(controller.isExporting)
            if controller.isExporting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Exporting items to Markdown…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let result = controller.exportResultSummary {
                Text(result)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = controller.exportError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var backfillSection: some View {
        Section("Account Backfill") {
            Picker("Source", selection: $controller.selectedBackfillSource) {
                ForEach(BacklogBackfillSource.allCases) { source in
                    Text(source.title).tag(source)
                }
            }
            .disabled(controller.isRunningBackfill)

            TextField(
                controller.selectedBackfillSource.identifierLabel,
                text: $controller.backfillAccountIdentifier,
                prompt: Text(controller.selectedBackfillSource.identifierPlaceholder)
            )
            .disabled(controller.isRunningBackfill)

            LabeledContent {
                HStack(spacing: 8) {
                    SecureField(
                        controller.hasStoredBackfillToken ? "Token saved in Keychain" : "Paste token",
                        text: $controller.backfillTokenInput
                    )
                    .frame(minWidth: 140)
                    .disabled(controller.isRunningBackfill)
                    Button("Save") {
                        controller.saveBackfillToken()
                    }
                    .disabled(controller.isRunningBackfill || controller.backfillTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if controller.hasStoredBackfillToken {
                        Button("Remove") {
                            controller.removeBackfillToken()
                        }
                        .disabled(controller.isRunningBackfill)
                    }
                }
            } label: {
                Text(controller.selectedBackfillSource.tokenLabel)
                Text("Stored only in your macOS login Keychain; never written to store folders or settings.")
            }

            LabeledContent {
                HStack(spacing: 8) {
                    Button("Preview") {
                        Task { await controller.runBackfill(dryRun: true) }
                    }
                    .disabled(controller.isRunningBackfill)
                    Button("Sync Now") {
                        Task { await controller.runBackfill(dryRun: false) }
                    }
                    .disabled(controller.isRunningBackfill)
                }
            } label: {
                Text("Fetch history")
                Text("Deduplicates against items already saved in your folders.")
            }

            if controller.isRunningBackfill, let progress = controller.backfillProgressMessage {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(progress)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let tokenStatus = controller.backfillTokenStatusMessage {
                Text(tokenStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let result = controller.backfillResultSummary {
                Text(result)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = controller.backfillError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("For X Bookmarks, Bluesky Saved, and Reddit Saved, open the page in Chrome or Safari and start Scroll Rescue from the toolbar popup or the on-page panel.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chooseArchiveFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = controller.selectedFormat.acceptsDirectories
        panel.allowsMultipleSelection = false
        let types = controller.selectedFormat.acceptedExtensions.compactMap { UTType(filenameExtension: $0) }
        if !types.isEmpty {
            panel.allowedContentTypes = types
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await controller.selectFile(url) }
    }

    private func chooseExportDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose a folder to write Markdown files into."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        controller.selectExportDestination(url)
    }
}
