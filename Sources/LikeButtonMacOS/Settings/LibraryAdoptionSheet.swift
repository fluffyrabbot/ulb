// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// Non-destructive Folder Adoption Wizard for mounting an existing external directory tree
/// (or disjoint logical projections of its subfolders and loose top-level files) as a
/// read-only `library` root.
///
/// Guarantees zero writes and zero dotfiles into the selected folder.
struct LibraryAdoptionSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case entireTree = "Entire folder tree"
        case selectedProjections = "Selected subfolders & top-level files"
        var id: String { rawValue }
    }

    enum BucketTarget: Hashable {
        case existing(ReactionID)
        case newArchiveBucket
    }

    let store: ItemStore
    let bindingStore: RootBindingStore
    let onAdopted: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedDirectory: URL?
    @State private var preview: FolderAdoptionPreview?
    @State private var isScanning = false
    @State private var mode: Mode = .entireTree
    @State private var entireTreeTarget: BucketTarget = .newArchiveBucket
    @State private var includeTopLevelFiles = false
    @State private var topLevelTarget: BucketTarget = .newArchiveBucket
    @State private var selectedSubfolders: Set<String> = []
    @State private var subfolderTargets: [String: BucketTarget] = [:]
    @State private var maxDepth: Int = DirectoryWalker.defaultMaxDepth
    @State private var allowUnscopedLocalMCP = false
    @State private var errorMessage: String?
    @State private var nonExternalReactions: [Reaction] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Adopt Existing Folder (Read-Only Library)")
                        .font(.headline)
                    Text("Universal Like Button writes zero bytes and zero dotfiles into adopted library folders.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            Form {
                Section("Folder to Adopt") {
                    LabeledContent {
                        Button("Choose Folder…") { chooseFolder() }
                            .accessibilityLabel("Choose existing folder to adopt as read-only library")
                    } label: {
                        Text(selectedDirectory?.lastPathComponent ?? "No folder selected")
                        if let selectedDirectory {
                            Text(verbatim: selectedDirectory.path(percentEncoded: false))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Pick an existing archive, NAS share, Obsidian vault, or gallery-dl / yt-dlp folder.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if isScanning {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Inspecting folder layout (read-only)…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let preview {
                    Section("Logical Projections") {
                        Picker("Mount mode", selection: $mode) {
                            ForEach(Mode.allCases) { option in
                                Text(option.rawValue).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)

                        if mode == .entireTree {
                            targetPicker(label: "Show items in", selection: $entireTreeTarget)
                        } else {
                            if preview.topLevelFileCount > 0 {
                                HStack {
                                    Toggle(
                                        "Top-level files only (\(preview.topLevelFileCount))",
                                        isOn: $includeTopLevelFiles
                                    )
                                    Spacer()
                                    if includeTopLevelFiles {
                                        targetMenu(
                                            accessibilityLabel: "Destination bucket for top-level files",
                                            selection: $topLevelTarget
                                        )
                                    }
                                }
                            }
                            if preview.subfolders.isEmpty {
                                Text("No subfolders found inside this folder.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(preview.subfolders) { sub in
                                    HStack {
                                        Toggle(isOn: Binding(
                                            get: { selectedSubfolders.contains(sub.name) },
                                            set: { checked in
                                                if checked {
                                                    selectedSubfolders.insert(sub.name)
                                                    if subfolderTargets[sub.name] == nil {
                                                        subfolderTargets[sub.name] = .newArchiveBucket
                                                    }
                                                } else {
                                                    selectedSubfolders.remove(sub.name)
                                                }
                                            }
                                        )) {
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(sub.name)
                                                Text(
                                                    sub.hasNestedSubfolders
                                                        ? "\(sub.directFileCount) direct files + nested folders"
                                                        : "\(sub.directFileCount) direct files"
                                                )
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        if selectedSubfolders.contains(sub.name) {
                                            targetMenu(
                                                accessibilityLabel: "Destination bucket for subfolder \(sub.name)",
                                                selection: Binding(
                                                    get: { subfolderTargets[sub.name] ?? .newArchiveBucket },
                                                    set: { subfolderTargets[sub.name] = $0 }
                                                )
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Section("Scanning & Privacy Boundaries") {
                        Stepper("Maximum folder depth: \(maxDepth)", value: $maxDepth, in: 1...16)
                        Text("Folders deeper than \(maxDepth) levels are reported as truncated rather than silently skipped.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Toggle("Allow unscoped local MCP (serve-mcp) to read this library", isOn: $allowUnscopedLocalMCP)
                        Text("Off by default. Existing Context Packs never auto-expand to newly adopted folders.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.callout)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Adopt Read-Only Library") { adopt() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAdopt)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 480, idealHeight: 520)
        .onAppear {
            if nonExternalReactions.isEmpty {
                nonExternalReactions = store.reactions().filter { !$0.isExternal }
            }
        }
    }

    private var canAdopt: Bool {
        guard preview != nil, !isScanning else { return false }
        switch mode {
        case .entireTree:
            return true
        case .selectedProjections:
            return includeTopLevelFiles || !selectedSubfolders.isEmpty
        }
    }

    private func targetPicker(label: String, selection: Binding<BucketTarget>) -> some View {
        Picker(label, selection: selection) {
            Text("New Archive-Only Bucket").tag(BucketTarget.newArchiveBucket)
            Divider()
            ForEach(nonExternalReactions) { reaction in
                Text(reaction.title).tag(BucketTarget.existing(reaction.id))
            }
        }
    }

    private func targetMenu(accessibilityLabel: String, selection: Binding<BucketTarget>) -> some View {
        Picker(accessibilityLabel, selection: selection) {
            Text("New Archive Bucket").tag(BucketTarget.newArchiveBucket)
            Divider()
            ForEach(nonExternalReactions) { reaction in
                Text(reaction.title).tag(BucketTarget.existing(reaction.id))
            }
        }
        .labelsHidden()
        .accessibilityLabel(accessibilityLabel)
        .frame(minWidth: 160, maxWidth: 200)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Inspect"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selectedDirectory = url
        errorMessage = nil
        preview = nil
        isScanning = true
        Task.detached(priority: .userInitiated) {
            let result = Result { try RootBindingStore.previewDirectory(url) }
            await MainActor.run {
                self.isScanning = false
                switch result {
                case .success(let inspected):
                    self.preview = inspected
                    self.selectedSubfolders = []
                    self.subfolderTargets = [:]
                    self.includeTopLevelFiles = inspected.topLevelFileCount > 0 && inspected.subfolders.isEmpty
                    self.mode = inspected.subfolders.isEmpty ? .entireTree : .selectedProjections
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func adopt() {
        guard let preview else { return }
        errorMessage = nil
        var createdReactionIDs: [ReactionID] = []
        do {
            try store.establishIdentity()
            guard let storeID = store.identity else {
                throw RootBindingError.storeIdentityRequired
            }

            // Build planned scopes first and validate root/overlap/disjointness BEFORE creating
            // any new Archive-Only folders so rejected plans never leak empty folders in the store.
            struct PlannedProjection {
                let scope: LibraryProjectionScope
                let target: BucketTarget
                let suggestedTitle: String
                let label: String
            }
            var planned: [PlannedProjection] = []
            switch mode {
            case .entireTree:
                planned.append(PlannedProjection(
                    scope: .entireTree,
                    target: entireTreeTarget,
                    suggestedTitle: preview.rootDirectory.lastPathComponent,
                    label: preview.rootDirectory.lastPathComponent
                ))
            case .selectedProjections:
                if includeTopLevelFiles {
                    planned.append(PlannedProjection(
                        scope: .topLevelFilesOnly,
                        target: topLevelTarget,
                        suggestedTitle: "\(preview.rootDirectory.lastPathComponent) Files",
                        label: "Top-level files"
                    ))
                }
                for name in selectedSubfolders.sorted() {
                    planned.append(PlannedProjection(
                        scope: .subdirectory(relativeComponents: [name]),
                        target: subfolderTargets[name] ?? .newArchiveBucket,
                        suggestedTitle: name,
                        label: name
                    ))
                }
            }

            let validationProjections = planned.enumerated().map { index, plan in
                let placeholderID: ReactionID = switch plan.target {
                case .existing(let id): id
                case .newArchiveBucket: ReactionID("__planned-bucket-\(index)")
                }
                return LibraryProjection(scope: plan.scope, reactionID: placeholderID, label: plan.label)
            }
            try bindingStore.validateLibraryAttachment(
                directory: preview.rootDirectory,
                to: storeID,
                primaryStoreDirectory: store.rootDirectory,
                projections: validationProjections
            )

            func resolveReactionID(for target: BucketTarget, suggestedTitle: String) throws -> ReactionID {
                switch target {
                case .existing(let reactionID):
                    return reactionID
                case .newArchiveBucket:
                    let existingTitles = Set(store.reactions().map { $0.title.lowercased() })
                    let base = suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "Adopted Library"
                        : suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    var title = base
                    var suffix = 2
                    while existingTitles.contains(title.lowercased()) {
                        title = "\(base) \(suffix)"
                        suffix += 1
                    }
                    let created = try store.addReaction(
                        emoji: "🗂️",
                        title: title,
                        icon: ReactionIcon(name: "folder", tint: .blue),
                        archiveOnly: true
                    )
                    createdReactionIDs.append(created.id)
                    return created.id
                }
            }

            var projections: [LibraryProjection] = []
            for plan in planned {
                let reactionID = try resolveReactionID(for: plan.target, suggestedTitle: plan.suggestedTitle)
                projections.append(LibraryProjection(
                    scope: plan.scope,
                    reactionID: reactionID,
                    label: plan.label
                ))
            }

            _ = try bindingStore.attachLibrary(
                directory: preview.rootDirectory,
                to: storeID,
                primaryStoreDirectory: store.rootDirectory,
                projections: projections,
                maxDepth: maxDepth,
                allowUnscopedLocalMCP: allowUnscopedLocalMCP
            )
            onAdopted()
            dismiss()
        } catch {
            // Roll back any newly created empty Archive-Only buckets if attachment failed late.
            for id in createdReactionIDs.reversed() {
                try? store.removeReaction(id)
            }
            errorMessage = error.localizedDescription
        }
    }
}
