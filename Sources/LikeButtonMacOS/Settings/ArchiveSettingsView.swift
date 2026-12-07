// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI
import UniformTypeIdentifiers

/// The Import & Export pane: personal archive import, Markdown/Obsidian export, and
/// opt-in content indexing controls.
struct ArchiveSettingsView: View {
    @Bindable var controller: ArchiveSettingsController
    private let externalLicense: (any LicenseProviding)?
    @State private var observedExternalStatus: LicenseStatus?
    @State private var externalObserverID: UUID?

    init(controller: ArchiveSettingsController, license: (any LicenseProviding)? = nil) {
        self.controller = controller
        self.externalLicense = license
    }

    private var effectiveLicenseConfigured: Bool {
        controller.license.isConfigured || (externalLicense?.isConfigured ?? false)
    }

    private var effectiveLicenseStatus: LicenseStatus {
        if controller.license.isConfigured {
            return controller.licenseStatus
        }
        return observedExternalStatus ?? externalLicense?.status ?? controller.licenseStatus
    }

    private var isLicensed: Bool {
        if case .licensed = effectiveLicenseStatus { return true }
        return false
    }

    var body: some View {
        Form {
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

            if controller.markdownExport.isAvailable || (effectiveLicenseConfigured && effectiveLicenseStatus == .unlicensed) {
                Section("Markdown & Obsidian Export") {
                    if controller.markdownExport.isAvailable {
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
                    } else {
                        Text("Markdown and Obsidian export, on-device OCR search, and opt-in saved link search unlock with a Pro license in Settings → General.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if effectiveLicenseConfigured && isLicensed {
                Section("Search & Indexing") {
                    LabeledContent {
                        Text(controller.ocrIndexSummary)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } label: {
                        Text("Images and PDFs")
                        Text("Processed locally on this Mac using Apple Vision OCR. Never accesses the network.")
                    }

                    Toggle(isOn: $controller.linkIndexingEnabled) {
                        Text("Index saved links and GitHub READMEs")
                        Text("Reads saved web pages and GitHub READMEs locally for search. Off by default; never runs unless turned on and licensed.")
                    }

                    if controller.linkIndexingEnabled {
                        Toggle(isOn: $controller.autoSaveLinkSnapshots) {
                            Text("Save offline Markdown copies automatically")
                            Text("Writes a plain .md snapshot beside newly indexed links inside your reaction folders so saved pages remain readable if the original URL dies or caches clear.")
                        }
                    }

                    if controller.linkIndexingEnabled || controller.indexStatus.linkIndexedCount > 0 || controller.indexStatus.pendingLinkCount > 0 {
                        LabeledContent {
                            Text(controller.linkIndexSummary)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        } label: {
                            Text("Saved links")
                        }
                    }

                    if controller.indexStatus.isIndexing {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Updating search index in background…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if controller.backlogRescue.isAvailable {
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
                    Text("For X Bookmarks, Bluesky Saved, and Reddit Saved, open the page in Chrome or Safari and start Scroll Rescue from the toolbar popup or page HUD.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsPane.width)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            guard !controller.license.isConfigured, let externalLicense else { return }
            observedExternalStatus = externalLicense.status
            if externalObserverID == nil {
                externalObserverID = externalLicense.addStatusObserver { nextStatus in
                    deliverToMainActor {
                        observedExternalStatus = nextStatus
                    }
                }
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
        .onDisappear {
            if let externalObserverID, let externalLicense {
                externalLicense.removeStatusObserver(externalObserverID)
            }
            externalObserverID = nil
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
