// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI
import UniformTypeIdentifiers

struct StoreBrowserView: View {
    @State private var model = StoreViewModel()
    @State private var showingFolderPicker = false
    @State private var showingQuickSave = false
    @State private var showingSetupSheet = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            List {
                storeStatusSection
                reactionStripSection
                itemsSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Like Button")
            .searchable(text: $model.searchText, prompt: "Search saved items")
            .refreshable {
                model.reload()
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingSetupSheet = true
                    } label: {
                        Label("Extensions", systemImage: "puzzlepiece.extension")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingQuickSave = true
                    } label: {
                        Label("Save Item", systemImage: "plus")
                    }
                    .disabled(model.buttonReactions.isEmpty)
                }
            }
            .fileImporter(
                isPresented: $showingFolderPicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    model.selectFolder(url)
                }
            }
            .sheet(isPresented: $showingQuickSave) {
                QuickSaveSheet(reactions: model.buttonReactions) { input, title, reaction in
                    let ok = await model.saveQuickCapture(input: input, title: title, to: reaction)
                    return ok ? nil : (model.errorMessage ?? String(localized: "Could not save item."))
                }
            }
            .sheet(isPresented: $showingSetupSheet) {
                SetupInstructionsSheet(
                    folderName: model.folderName,
                    isCustomFolder: model.isCustomFolder,
                    onChooseFolder: {
                        showingSetupSheet = false
                        showingFolderPicker = true
                    },
                    onResetFolder: {
                        model.resetToLocalFolder()
                    }
                )
            }
            .task {
                model.reload()
                model.drainPendingMedia()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    model.drainPendingMedia()
                }
            }
        }
    }

    private var storeStatusSection: some View {
        Section {
            if let reason = model.unavailableBookmarkReason {
                VStack(alignment: .leading, spacing: 10) {
                    Label(
                        "Folder “\(model.unavailableBookmarkName ?? StoreBookmark.defaultFolderName)” Needs Reconnection",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                    Text("\(reason) Saves are paused until you reconnect your folder or choose the on-device folder so nothing is silently written to the wrong place.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button("Reconnect Folder…") {
                            showingFolderPicker = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityLabel("Reconnect saved archive folder")
                        Button("Use On-Device Folder", role: .destructive) {
                            model.resetToLocalFolder()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Switch to on-device archive folder")
                    }
                }
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 12) {
                    Image(systemName: model.isUbiquitous ? "icloud" : "folder")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.folderName)
                            .font(.headline)
                        Text(folderSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Folder") {
                        showingFolderPicker = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Choose archive folder, currently \(model.folderName)")
                }
            }
            if let errorMessage = model.errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            } else if let statusMessage = model.statusMessage {
                Text(statusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var folderSubtitle: String {
        let location = model.isUbiquitous
            ? String(localized: "iCloud Drive folder")
            : (model.isCustomFolder ? String(localized: "Files folder") : String(localized: "On this device"))
        let items = model.totalItemCount == 1
            ? String(localized: "1 item")
            : String(localized: "\(model.totalItemCount) items")
        return "\(location) · \(items)"
    }

    private var reactionStripSection: some View {
        Section("Reactions") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ReactionChip(
                        emoji: nil,
                        title: String(localized: "All"),
                        count: model.totalItemCount,
                        isSelected: model.selectedReactionID == nil
                    ) {
                        model.selectedReactionID = nil
                    }
                    ForEach(model.reactions) { reaction in
                        ReactionChip(
                            emoji: reaction.emoji,
                            title: reaction.title,
                            count: model.reactionCounts[reaction.id] ?? 0,
                            isSelected: model.selectedReactionID == reaction.id
                        ) {
                            model.selectedReactionID = reaction.id
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
        }
    }

    private var itemsSection: some View {
        let items = model.filteredItems
        return Section("Saved Items") {
            if model.isLoading && model.snapshot == nil {
                HStack {
                    ProgressView()
                    Text("Loading folder…")
                        .foregroundStyle(.secondary)
                }
            } else if items.isEmpty {
                ContentUnavailableView(
                    model.searchText.isEmpty ? "No Saved Items" : "No Matching Items",
                    systemImage: "tray",
                    description: Text(
                        model.searchText.isEmpty
                            ? "Use the Share Sheet, Safari Web Extension, or + to save into this folder."
                            : "Try a different search term or reaction filter."
                    )
                )
            } else {
                ForEach(items) { item in
                    ItemRow(
                        item: item,
                        reaction: model.reaction(for: item.reactionIdentifier),
                        onOpenURL: { url in openURL(url) }
                    )
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            model.delete(item)
                        } label: {
                            Label("Trash", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }
}

private struct ReactionChip: View {
    let emoji: String?
    let title: String
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let emoji, !emoji.isEmpty {
                    Text(emoji)
                }
                Text(title)
                    .lineLimit(1)
                Text(count, format: .number)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct ItemRow: View {
    let item: Item
    let reaction: Reaction?
    let onOpenURL: (URL) -> Void

    private var primaryURL: URL? {
        if case .link(let url) = item.payload { return url }
        return item.provenance.pageURL ?? item.provenance.sourceURL
    }

    private var subtitle: String {
        var parts: [String] = []
        if let reaction {
            let label = [reaction.emoji, reaction.title].compactMap { $0 }.joined(separator: " ")
            parts.append(label)
        }
        if let price = item.provenance.product?.price, !price.isEmpty {
            parts.append(price)
        }
        if let site = item.site, !site.isEmpty {
            parts.append(site)
        }
        return parts.joined(separator: " · ")
    }

    private var displayTitle: String {
        if let title = item.provenance.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let pageTitle = item.provenance.pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !pageTitle.isEmpty {
            return pageTitle
        }
        switch item.payload {
        case .link(let url):
            return url.absoluteString
        case .image(let fileName), .file(let fileName):
            return fileName
        case .text(let body):
            let firstLine = body.split(whereSeparator: \.isNewline).first.map(String.init) ?? body
            return firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top) {
                Text(displayTitle)
                    .font(.body)
                    .lineLimit(2)
                Spacer()
                Text(item.captureDate, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if case .text(let bodyText) = item.payload {
                Text(bodyText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let primaryURL {
                HStack(spacing: 14) {
                    Button {
                        onOpenURL(primaryURL)
                    } label: {
                        Label("Open", systemImage: "safari")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    ShareLink(item: primaryURL) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct QuickSaveSheet: View {
    let reactions: [Reaction]
    let onSave: (String, String?, Reaction) async -> String?

    @State private var input = ""
    @State private var title = ""
    @State private var selectedID: ReactionID?
    @State private var isSaving = false
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    private var selectedReaction: Reaction? {
        reactions.first { $0.id == selectedID } ?? reactions.first
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                Section("Content") {
                    TextField("URL or text", text: $input, axis: .vertical)
                        .lineLimit(2...6)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Title (optional)", text: $title)
                }
                Section("Reaction") {
                    Picker("Reaction", selection: Binding(
                        get: { selectedReaction?.id ?? reactions.first?.id ?? ReactionID("") },
                        set: { selectedID = $0 }
                    )) {
                        ForEach(reactions) { reaction in
                            let label = [reaction.emoji, reaction.title].compactMap { $0 }.joined(separator: " ")
                            Text(label).tag(reaction.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            .navigationTitle("Save Item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let reaction = selectedReaction else { return }
                        isSaving = true
                        errorMessage = nil
                        Task {
                            let failure = await onSave(input, title, reaction)
                            isSaving = false
                            if let failure {
                                errorMessage = failure
                            } else {
                                dismiss()
                            }
                        }
                    }
                    .disabled(isSaving || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedReaction == nil)
                }
            }
        }
    }
}

private struct SetupInstructionsSheet: View {
    let folderName: String
    let isCustomFolder: Bool
    let onChooseFolder: () -> Void
    let onResetFolder: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Folder Store") {
                    LabeledContent("Active Folder", value: folderName)
                    Button("Choose iCloud Drive or Files Folder…", action: onChooseFolder)
                    if isCustomFolder {
                        Button("Use On-Device Folder", role: .destructive, action: onResetFolder)
                    }
                }
                Section("Share Sheet") {
                    Text("Share links, images, videos, files, or products from any app and pick Save to Like Button to file them into your reaction folders.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Safari Web Extension") {
                    Text("Open Settings > Apps > Safari > Extensions and enable Universal Like Button for Safari to record reactions and capture items from Safari.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
