// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

/// Presentation request for creating or editing a `SavedSmartSearch`.
struct SmartSearchEditRequest: Identifiable, Sendable {
    let id = UUID()
    let existingID: UUID?
    let initialDraft: SavedSmartSearch
}

/// Modal editor for creating or editing a saved smart search pinned to the History sidebar.
struct SmartSearchEditorSheet: View {
    let request: SmartSearchEditRequest
    @Bindable var history: History
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var symbolName: String
    @State private var searchText: String
    @State private var ranking: QueryRanking
    @State private var reactionIdentifier: ReactionID?
    @State private var kind: ItemKind?
    @State private var site: String
    @State private var recentDays: Int?
    @State private var productsOnly: Bool
    @State private var maximumPriceText: String
    @State private var requiredEnrichmentStage: IndexedTextStage?
    @State private var offlineSnapshotsOnly: Bool
    @State private var visualFilter: VisualFilter

    private static let recencyOptions: [(label: String, days: Int?)] = [
        ("Any time", nil),
        ("Past 24 hours", 1),
        ("Past 7 days", 7),
        ("Past 30 days", 30),
        ("Past 90 days", 90),
    ]

    init(request: SmartSearchEditRequest, history: History) {
        self.request = request
        self.history = history
        let draft = request.initialDraft
        _name = State(initialValue: draft.name)
        _symbolName = State(initialValue: draft.symbolName)
        _searchText = State(initialValue: draft.searchText)
        _ranking = State(initialValue: draft.ranking)
        _reactionIdentifier = State(initialValue: draft.reactionIdentifier)
        _kind = State(initialValue: draft.kind)
        _site = State(initialValue: draft.site ?? "")
        _recentDays = State(initialValue: draft.recentDays)
        _productsOnly = State(initialValue: draft.productsOnly)
        _maximumPriceText = State(initialValue: draft.maximumPriceAmount.map { "\($0)" } ?? "")
        _requiredEnrichmentStage = State(initialValue: draft.requiredEnrichmentStage)
        _offlineSnapshotsOnly = State(initialValue: draft.offlineSnapshotsOnly)
        _visualFilter = State(initialValue: draft.visualFilter ?? VisualFilter())
    }

    private var allReactions: [Reaction] {
        history.reactions + history.catalog.externalReactions
    }

    private var parsedMaximumPrice: Decimal? {
        let trimmed = maximumPriceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return ProductSnapshot.parsePriceAmount(trimmed)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(request.existingID == nil ? "New Smart Search" : "Edit Smart Search")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()
            Form {
                if request.existingID == nil {
                    Section("Starter Templates") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(SavedSmartSearch.starterTemplates(reactions: allReactions)) { template in
                                    Button {
                                        applyTemplate(template)
                                    } label: {
                                        Label(template.name, systemImage: template.symbolName)
                                            .font(.caption)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("Identity") {
                    TextField("Name", text: $name, prompt: Text("Saved This Week"))
                    Picker("Icon", selection: $symbolName) {
                        ForEach(SavedSmartSearch.availableSymbolNames, id: \.self) { symbol in
                            Label(symbol, systemImage: symbol).tag(symbol)
                        }
                    }
                }

                Section("Search & Order") {
                    TextField("Words", text: $searchText, prompt: Text("Optional keywords or topic"))
                    Picker("Order", selection: $ranking) {
                        Text("Newest First").tag(QueryRanking.newestFirst)
                        Text("Best Matches").tag(QueryRanking.relevance)
                    }
                }

                Section("Filters") {
                    Picker("Reaction", selection: $reactionIdentifier) {
                        Text("Any Reaction").tag(Optional<ReactionID>.none)
                        ForEach(allReactions) { reaction in
                            Text(history.catalog.menuTitle(of: reaction)).tag(Optional(reaction.id))
                        }
                    }
                    Picker("Kind", selection: $kind) {
                        Text("Any Kind").tag(Optional<ItemKind>.none)
                        ForEach(ItemKind.allCases, id: \.self) { itemKind in
                            Label(itemKind.title, systemImage: itemKind.symbolName).tag(Optional(itemKind))
                        }
                    }
                    TextField("Site", text: $site, prompt: Text("github.com, x.com, etc."))
                    Picker("Saved", selection: $recentDays) {
                        ForEach(Self.recencyOptions, id: \.days) { option in
                            Text(option.label).tag(option.days)
                        }
                    }
                    Picker("Extracted Text", selection: $requiredEnrichmentStage) {
                        Text("Any").tag(Optional<IndexedTextStage>.none)
                        Text("Has Image or PDF Text (OCR)").tag(Optional(IndexedTextStage.ocr))
                        Text("Has Extracted Link Text").tag(Optional(IndexedTextStage.linkMarkdown))
                        if history.features.isMediaTranscriptionAvailable || requiredEnrichmentStage == .transcript {
                            Text("Has Audio/Video Transcript").tag(Optional(IndexedTextStage.transcript))
                        }
                    }
                    Toggle("Offline Markdown snapshots only", isOn: $offlineSnapshotsOnly)
                    Toggle("Products only", isOn: $productsOnly)
                    if productsOnly {
                        TextField("Maximum Price", text: $maximumPriceText, prompt: Text("e.g. 100"))
                    }
                }
                if history.features.isVisualIntelligenceAvailable || !visualFilter.isEmpty {
                    Section("Visual Filters") {
                        Picker("Aspect Ratio", selection: $visualFilter.aspectRatio) {
                            Text("Any").tag(Optional<AspectRatioCategory>.none)
                            ForEach(AspectRatioCategory.allCases, id: \.self) { category in
                                Text(category.title).tag(Optional(category))
                            }
                        }
                        TextField(
                            "Scene Label",
                            text: Binding(
                                get: { visualFilter.sceneLabel ?? "" },
                                set: {
                                    let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                                    visualFilter.sceneLabel = trimmed.isEmpty ? nil : trimmed
                                }
                            ),
                            prompt: Text("e.g. architecture, beach, document")
                        )
                        if let hex = visualFilter.targetColorHex {
                            HStack {
                                Text("Color")
                                Spacer()
                                Text(hex)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Button("Clear") { visualFilter.targetColorHex = nil }
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let existingID = request.existingID {
                    Button("Delete", role: .destructive) {
                        history.deleteSmartSearch(id: existingID)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    let saved = SavedSmartSearch(
                        id: request.existingID ?? request.initialDraft.id,
                        name: name,
                        symbolName: symbolName,
                        searchText: searchText,
                        ranking: ranking,
                        reactionIdentifier: reactionIdentifier,
                        kind: kind,
                        site: site.isEmpty ? nil : site,
                        productsOnly: productsOnly,
                        maximumPriceAmount: productsOnly ? parsedMaximumPrice : nil,
                        recentDays: recentDays,
                        requiredEnrichmentStage: requiredEnrichmentStage,
                        offlineSnapshotsOnly: offlineSnapshotsOnly,
                        visualFilter: visualFilter.isEmpty ? nil : visualFilter
                    ).sanitized()
                    history.saveSmartSearch(saved)
                    history.section = .smartSearch(saved.id)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 460, height: 520)
        .accessibilityIdentifier("smart-search-editor-sheet")
    }

    private func applyTemplate(_ template: SavedSmartSearch) {
        name = template.name
        symbolName = template.symbolName
        searchText = template.searchText
        ranking = template.ranking
        reactionIdentifier = template.reactionIdentifier
        kind = template.kind
        site = template.site ?? ""
        recentDays = template.recentDays
        productsOnly = template.productsOnly
        maximumPriceText = template.maximumPriceAmount.map { "\($0)" } ?? ""
        requiredEnrichmentStage = template.requiredEnrichmentStage
        offlineSnapshotsOnly = template.offlineSnapshotsOnly
        visualFilter = template.visualFilter ?? VisualFilter()
    }
}
