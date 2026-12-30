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
        (String(localized: "Any time", bundle: .module), nil),
        (String(localized: "Past 24 hours", bundle: .module), 1),
        (String(localized: "Past 7 days", bundle: .module), 7),
        (String(localized: "Past 30 days", bundle: .module), 30),
        (String(localized: "Past 90 days", bundle: .module), 90),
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
                Text(request.existingID == nil ? String(localized: "New Smart Search", bundle: .module) : String(localized: "Edit Smart Search", bundle: .module))
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()
            Form {
                if request.existingID == nil {
                    Section(String(localized: "Starter Templates", bundle: .module)) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(SavedSmartSearch.starterTemplates(reactions: allReactions)) { template in
                                    Button {
                                        applyTemplate(template)
                                    } label: {
                                        Label(template.localizedTemplateName, systemImage: template.symbolName)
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

                Section(String(localized: "Identity", bundle: .module)) {
                    TextField(String(localized: "Name", bundle: .module), text: $name, prompt: Text(String(localized: "Saved This Week", bundle: .module)))
                    Picker(String(localized: "Icon", bundle: .module), selection: $symbolName) {
                        ForEach(SavedSmartSearch.availableSymbolNames, id: \.self) { symbol in
                            Label(symbol, systemImage: symbol).tag(symbol)
                        }
                    }
                }

                Section(String(localized: "Search & Order", bundle: .module)) {
                    TextField(String(localized: "Words", bundle: .module, comment: "The words to search for"), text: $searchText, prompt: Text(String(localized: "Optional keywords or topic", bundle: .module)))
                    Picker(String(localized: "Order", bundle: .module, comment: "How results are sorted"), selection: $ranking) {
                        Text(String(localized: "Newest First", bundle: .module)).tag(QueryRanking.newestFirst)
                        Text(String(localized: "Best Matches", bundle: .module)).tag(QueryRanking.relevance)
                    }
                }

                Section(String(localized: "Filters", bundle: .module)) {
                    Picker(String(localized: "Reaction", bundle: .module), selection: $reactionIdentifier) {
                        Text(String(localized: "Any Reaction", bundle: .module)).tag(Optional<ReactionID>.none)
                        ForEach(allReactions) { reaction in
                            Text(history.catalog.menuTitle(of: reaction)).tag(Optional(reaction.id))
                        }
                    }
                    Picker(String(localized: "Kind", bundle: .module), selection: $kind) {
                        Text(String(localized: "Any Kind", bundle: .module)).tag(Optional<ItemKind>.none)
                        ForEach(ItemKind.allCases, id: \.self) { itemKind in
                            Label(itemKind.title, systemImage: itemKind.symbolName).tag(Optional(itemKind))
                        }
                    }
                    TextField(String(localized: "Site", bundle: .module), text: $site, prompt: Text(String(localized: "github.com, x.com, etc.", bundle: .module)))
                    Picker(String(localized: "Saved", bundle: .module), selection: $recentDays) {
                        ForEach(Self.recencyOptions, id: \.days) { option in
                            Text(option.label).tag(option.days)
                        }
                    }
                    Picker(String(localized: "Extracted Text", bundle: .module), selection: $requiredEnrichmentStage) {
                        Text(String(localized: "Any", bundle: .module)).tag(Optional<IndexedTextStage>.none)
                        Text(String(localized: "Has Image or PDF Text (OCR)", bundle: .module)).tag(Optional(IndexedTextStage.ocr))
                        Text(String(localized: "Has Extracted Link Text", bundle: .module)).tag(Optional(IndexedTextStage.linkMarkdown))
                        if history.features.isMediaTranscriptionAvailable || requiredEnrichmentStage == .transcript {
                            Text(String(localized: "Has Audio/Video Transcript", bundle: .module)).tag(Optional(IndexedTextStage.transcript))
                        }
                    }
                    Toggle(String(localized: "Offline Markdown snapshots only", bundle: .module), isOn: $offlineSnapshotsOnly)
                    Toggle(String(localized: "Products only", bundle: .module), isOn: $productsOnly)
                    if productsOnly {
                        TextField(String(localized: "Maximum Price", bundle: .module), text: $maximumPriceText, prompt: Text(String(localized: "e.g. 100", bundle: .module, comment: "Example of a maximum price")))
                    }
                }
                if history.features.isVisualIntelligenceAvailable || !visualFilter.isEmpty {
                    Section(String(localized: "Visual Filters", bundle: .module)) {
                        Picker(String(localized: "Aspect Ratio", bundle: .module), selection: $visualFilter.aspectRatio) {
                            Text(String(localized: "Any", bundle: .module)).tag(Optional<AspectRatioCategory>.none)
                            ForEach(AspectRatioCategory.allCases, id: \.self) { category in
                                Text(category.localizedTitle).tag(Optional(category))
                            }
                        }
                        TextField(
                            String(localized: "Scene Label", bundle: .module),
                            text: Binding(
                                get: { visualFilter.sceneLabel ?? "" },
                                set: {
                                    let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                                    visualFilter.sceneLabel = trimmed.isEmpty ? nil : trimmed
                                }
                            ),
                            prompt: Text(String(localized: "e.g. architecture, beach, document", bundle: .module))
                        )
                        if let hex = visualFilter.targetColorHex {
                            HStack {
                                Text(String(localized: "Color", bundle: .module))
                                Spacer()
                                Text(hex)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Button(String(localized: "Clear", bundle: .module)) { visualFilter.targetColorHex = nil }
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
                    Button(String(localized: "Delete", bundle: .module), role: .destructive) {
                        history.deleteSmartSearch(id: existingID)
                        dismiss()
                    }
                }
                Spacer()
                Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "Save", bundle: .module)) {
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
        name = template.localizedTemplateName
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
