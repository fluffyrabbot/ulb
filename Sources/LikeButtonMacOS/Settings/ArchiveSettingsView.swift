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
        case .importArchive: String(localized: "Import", bundle: .module)
        case .exportMarkdown: String(localized: "Markdown Export", bundle: .module)
        case .backfill: String(localized: "Account Backfill", bundle: .module)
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
                Picker(String(localized: "Archive tool", bundle: .module), selection: $selectedSection) {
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
                        Section(String(localized: "Pro Tools", bundle: .module)) {
                            Text(String(localized: "Markdown and Obsidian export, on-device OCR search, and opt-in saved link search unlock with a Pro license in Settings → General.", bundle: .module))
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
        Section(String(localized: "Personal Archive Import", bundle: .module)) {
            Picker(String(localized: "Format", bundle: .module), selection: $controller.selectedFormat) {
                ForEach(ArchiveImportFormat.allCases) { format in
                    Text(format.localizedTitle).tag(format)
                }
            }
            if controller.selectedFormat == .bookmarksHTML || controller.selectedFormat == .discordArchiveJSON {
                Picker(String(localized: "Destination", bundle: .module), selection: $controller.selectedTargetReactionID) {
                    Text(String(localized: "Default reaction", bundle: .module)).tag(Optional<ReactionID>.none)
                    ForEach(controller.availableDestinationReactions, id: \.id) { reaction in
                        Text(reaction.title).tag(Optional(reaction.id))
                    }
                }
            }
            LabeledContent {
                HStack(spacing: 8) {
                    Button(controller.selectedFormat.acceptsDirectories ? String(localized: "Choose File or Folder…", bundle: .module) : String(localized: "Choose File…", bundle: .module)) {
                        chooseArchiveFile()
                    }
                    .disabled(controller.isImporting)
                    Button(String(localized: "Import", bundle: .module)) {
                        Task { await controller.runImport() }
                    }
                    .disabled(controller.selectedFileURL == nil || controller.isImporting)
                }
            } label: {
                Text(controller.selectedFormat.acceptsDirectories ? String(localized: "Source file or folder", bundle: .module) : String(localized: "Source file", bundle: .module))
                Text(controller.selectedFileURL?.lastPathComponent ?? String(localized: "No file chosen", bundle: .module))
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
        Section(String(localized: "Markdown & Obsidian Export", bundle: .module)) {
            LabeledContent {
                HStack(spacing: 8) {
                    Button(String(localized: "Choose Folder…", bundle: .module)) {
                        chooseExportDestination()
                    }
                    .disabled(controller.isExporting)
                    Button(String(localized: "Export to Markdown…", bundle: .module)) {
                        Task { await controller.runMarkdownExport() }
                    }
                    .disabled(controller.exportDestinationURL == nil || controller.isExporting)
                }
            } label: {
                Text(String(localized: "Destination folder", bundle: .module))
                Text(controller.exportDestinationURL?.path(percentEncoded: false) ?? String(localized: "No folder chosen", bundle: .module))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Picker(String(localized: "Media files", bundle: .module), selection: $controller.exportMediaMode) {
                ForEach(MarkdownExportMediaMode.allCases, id: \.self) { mode in
                    Text(mode.localizedTitle).tag(mode)
                }
            }
            .disabled(controller.isExporting)
            Picker(String(localized: "Note filename", bundle: .module), selection: $controller.exportFileNameTemplate) {
                Text(String(localized: "Original filename", bundle: .module)).tag("")
                Text(String(localized: "YYYY-MM-DD Title", bundle: .module)).tag("{{date}} {{slug}}")
                Text(String(localized: "Site - Title", bundle: .module)).tag("{{site}} - {{slug}}")
                Text(String(localized: "Reaction - Title", bundle: .module)).tag("{{reaction}} - {{slug}}")
                Text(String(localized: "YYYY-MM-DD Reaction - Title", bundle: .module)).tag("{{date}} {{reaction}} - {{slug}}")
            }
            .disabled(controller.isExporting)
            Toggle(String(localized: "Organize into reaction folders", bundle: .module), isOn: $controller.exportReactionSubfolders)
                .disabled(controller.isExporting)
            Toggle(String(localized: "Include related [[wikilinks]]", bundle: .module), isOn: $controller.exportRelatedWikilinks)
                .disabled(controller.isExporting)
            Toggle(String(localized: "Preserve my notes on re-export", bundle: .module), isOn: $controller.exportIncrementalManagedBlocks)
                .disabled(controller.isExporting)
            if controller.isExporting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(String(localized: "Exporting items to Markdown…", bundle: .module))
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
        Section(String(localized: "Account Backfill", bundle: .module)) {
            Picker(String(localized: "Source", bundle: .module), selection: $controller.selectedBackfillSource) {
                ForEach(BacklogBackfillSource.allCases) { source in
                    Text(source.localizedTitle).tag(source)
                }
            }
            .disabled(controller.isRunningBackfill)

            TextField(
                controller.selectedBackfillSource.localizedIdentifierLabel,
                text: $controller.backfillAccountIdentifier,
                prompt: Text(controller.selectedBackfillSource.localizedIdentifierPlaceholder)
            )
            .disabled(controller.isRunningBackfill)

            LabeledContent {
                HStack(spacing: 8) {
                    SecureField(
                        controller.hasStoredBackfillToken ? String(localized: "Token saved in Keychain", bundle: .module) : String(localized: "Paste token", bundle: .module),
                        text: $controller.backfillTokenInput
                    )
                    .frame(minWidth: 140)
                    .disabled(controller.isRunningBackfill)
                    Button(String(localized: "Save", bundle: .module)) {
                        controller.saveBackfillToken()
                    }
                    .disabled(controller.isRunningBackfill || controller.backfillTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if controller.hasStoredBackfillToken {
                        Button(String(localized: "Remove", bundle: .module)) {
                            controller.removeBackfillToken()
                        }
                        .disabled(controller.isRunningBackfill)
                    }
                }
            } label: {
                Text(controller.selectedBackfillSource.tokenLabel)
                Text(String(localized: "Stored only in your macOS login Keychain; never written to store folders or settings.", bundle: .module))
            }

            LabeledContent {
                HStack(spacing: 8) {
                    Button(String(localized: "Preview", bundle: .module)) {
                        Task { await controller.runBackfill(dryRun: true) }
                    }
                    .disabled(controller.isRunningBackfill)
                    Button(String(localized: "Sync Now", bundle: .module)) {
                        Task { await controller.runBackfill(dryRun: false) }
                    }
                    .disabled(controller.isRunningBackfill)
                }
            } label: {
                Text(String(localized: "Fetch history", bundle: .module))
                Text(String(localized: "Deduplicates against items already saved in your folders.", bundle: .module))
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
            Text(String(localized: "For X Bookmarks, Bluesky Saved, and Reddit Saved, open the page in Chrome or Safari and start Scroll Rescue from the toolbar popup or the on-page panel.", bundle: .module))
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
        panel.prompt = String(localized: "Choose", bundle: .module)
        panel.message = String(localized: "Choose a folder to write Markdown files into.", bundle: .module)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        controller.selectExportDestination(url)
    }
}
