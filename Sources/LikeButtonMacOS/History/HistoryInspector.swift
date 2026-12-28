// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

/// A related item resolved against the active store snapshot.
struct ResolvedRelatedItem: Identifiable, Equatable, Sendable {
    let item: Item
    let score: Double
    let reason: RelatedItemReason

    var id: Item.ID { item.id }

    var reasonTitle: String {
        switch reason {
        case .semantic: "Similar"
        case .visual: "Visual match"
        case .nearDuplicate: "Near duplicate"
        }
    }

    var reasonSymbolName: String {
        switch reason {
        case .semantic: "sparkles"
        case .visual: "photo.on.rectangle"
        case .nearDuplicate: "square.on.square"
        }
    }
}

/// Extracted Pro text and timestamped cues loaded off the main actor for the Inspector and Review views.
struct ItemEnrichmentDetail: Equatable, Sendable {
    static let empty = ItemEnrichmentDetail(ocrText: nil, linkText: nil, transcriptText: nil, transcriptCues: [], coverage: nil)

    let ocrText: String?
    let linkText: String?
    let transcriptText: String?
    let transcriptCues: [TranscriptCue]
    let coverage: EnrichmentCoverage?

    init(
        ocrText: String?,
        linkText: String?,
        transcriptText: String? = nil,
        transcriptCues: [TranscriptCue] = [],
        coverage: EnrichmentCoverage? = nil
    ) {
        self.ocrText = ocrText
        self.linkText = linkText
        self.transcriptText = transcriptText
        self.transcriptCues = transcriptCues
        self.coverage = coverage
    }
}

/// Trailing inspector panel surfacing provenance, extracted OCR/link text, related items, and duplicate triggers.
struct ItemInspectorView: View {
    @Bindable var history: History
    var panelWidth: CGFloat = ItemInspectorView.width
    let onClose: () -> Void

    @State private var loadedForID: Item.ID?
    @State private var enrichment: ItemEnrichmentDetail = .empty
    @State private var visualMetadata: VisualMetadata?
    @State private var entitySummary: ItemEntitySummary = .empty
    @State private var priceHistory: ProductPriceHistory?
    @State var related: [ResolvedRelatedItem] = []
    @State private var nearDuplicateCount = 0
    @State private var inertWebExtraction: InertWebExtraction?
    @State var isLoading = false
    @State private var isSavingSnapshot = false

    static let width: CGFloat = 290
    static let relatedSectionID = "inspector-related-items"
    static let previewCharacterLimit = 2_400

    static func coverageNoticeText(for coverage: EnrichmentCoverage) -> String? {
        guard coverage.isTruncated else { return nil }
        if let inspected = coverage.pagesInspected, let total = coverage.pagesTotal, inspected < total {
            return "Indexed first \(inspected) of \(total) pages — later pages weren’t searched."
        }
        return "Indexed up to the page limit — later pages weren’t searched."
    }

    private func searchMatch(for item: Item) -> SearchMatchDetail? {
        if let direct = history.searchMatch(for: item.id) { return direct }
        if history.isReviewing, let cover = history.reviewedItem {
            return history.searchMatch(for: cover.id)
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Inspector")
                    .font(.headline)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Hide Inspector (Command-I)")
                .accessibilityLabel("Hide Inspector")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
            if let item = history.inspectedItem {
                let isCurrentItemLoaded = loadedForID == item.id
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            headerSection(for: item)
                            if isCurrentItemLoaded,
                               let coverage = enrichment.coverage,
                               let coverageNotice = Self.coverageNoticeText(for: coverage)
                            {
                                Label(coverageNotice, systemImage: "doc.text.magnifyingglass")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("inspector-coverage-notice")
                            }
                            if let match = searchMatch(for: item), match.hasPresentation {
                                searchMatchSection(match)
                            }
                            if isCurrentItemLoaded, nearDuplicateCount > 0 {
                                nearDuplicatesSection(for: item, count: nearDuplicateCount)
                            }
                            metadataSection(for: item)
                            if isCurrentItemLoaded, let inertWebExtraction {
                                inertWebPreviewSection(inertWebExtraction)
                            }
                            if isCurrentItemLoaded, history.features.isEntityExtractionAvailable, item.isProduct {
                                productPriceHistorySection(for: item, priceHistory: priceHistory)
                            }
                            if isCurrentItemLoaded, history.features.isEntityExtractionAvailable,
                               let bibliography = entitySummary.bibliography
                            {
                                pdfBibliographySection(bibliography)
                            }
                            if isCurrentItemLoaded, history.features.isEntityExtractionAvailable,
                               !entitySummary.entities.isEmpty
                            {
                                extractedEntitiesSection(entitySummary.entities)
                            }
                            if isCurrentItemLoaded, history.features.isVisualIntelligenceAvailable, let visualMetadata {
                                visualDetailsSection(visualMetadata)
                            }
                            if isCurrentItemLoaded, let ocrText = enrichment.ocrText {
                                extractedTextSection(
                                    title: "Text in Image",
                                    fullText: ocrText,
                                    copyLabel: "Copy Image Text",
                                    accessibilityID: "inspector-ocr-text"
                                )
                            }
                            if isCurrentItemLoaded, let linkText = enrichment.linkText {
                                extractedTextSection(
                                    title: "Linked Page Text",
                                    fullText: linkText,
                                    copyLabel: "Copy Linked Page Text",
                                    accessibilityID: "inspector-link-text"
                                )
                            }
                            if isCurrentItemLoaded,
                               enrichment.transcriptText != nil || !enrichment.transcriptCues.isEmpty {
                                transcriptSection(
                                    for: item,
                                    fullText: enrichment.transcriptText,
                                    cues: enrichment.transcriptCues
                                )
                            }
                            if history.features.isSemanticSearchAvailable {
                                relatedItemsSection(isLoaded: isCurrentItemLoaded)
                                    .id(Self.relatedSectionID)
                            }
                        }
                        .padding(12)
                    }
                    .onChange(of: history.inspectorScrollTarget) { _, target in
                        guard let target else { return }
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(target, anchor: .top)
                        }
                        history.inspectorScrollTarget = nil
                    }
                    .onAppear {
                        if let target = history.inspectorScrollTarget {
                            proxy.scrollTo(target, anchor: .top)
                            history.inspectorScrollTarget = nil
                        }
                    }
                }
                .task(id: "\(item.id)|\(history.sessionID)|\(history.enrichmentGeneration)") {
                    let switchingItems = loadedForID != item.id
                    if switchingItems {
                        enrichment = .empty
                        visualMetadata = nil
                        entitySummary = .empty
                        priceHistory = nil
                        related = []
                        nearDuplicateCount = 0
                        inertWebExtraction = nil
                        loadedForID = nil
                    }
                    isLoading = true
                    defer {
                        if loadedForID == item.id || switchingItems {
                            isLoading = false
                        }
                    }
                    // Debounce rapid keyboard arrow stepping so detached SQLite reads do not pile up.
                    if switchingItems {
                        try? await Task.sleep(for: .milliseconds(90))
                        guard !Task.isCancelled else { return }
                    }
                    let itemID = item.id
                    guard let payload = await history.loadInspectorPayload(for: item),
                          !Task.isCancelled,
                          history.inspectedItem?.id == itemID
                    else { return }
                    enrichment = payload.enrichment
                    visualMetadata = payload.visualMetadata
                    entitySummary = payload.entitySummary
                    priceHistory = payload.priceHistory
                    related = payload.related
                    nearDuplicateCount = payload.nearDuplicateCount
                    inertWebExtraction = payload.inertWebExtraction
                    loadedForID = itemID
                }
            } else {
                ContentUnavailableView {
                    Label("No Selection", systemImage: "info.circle")
                } description: {
                    Text("Select an item to inspect its details, extracted text, and related saves.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: panelWidth)
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history-inspector")
    }

    private func headerSection(for item: Item) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(History.title(of: item))
                .font(.subheadline.weight(.semibold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                if let reaction = history.reaction(of: item) {
                    ReactionFaceView(catalog: history.catalog, reaction: reaction, side: 14)
                    Text(reaction.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text("·")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Text(History.kind(of: item).singularTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !history.capabilities(for: item.id).allowsWrite {
                Label("Read-only external library (zero writes)", systemImage: "lock.doc")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("inspector-readonly-library-badge")
            }
            if history.isOfflineSnapshot(item) {
                Label("Durable offline Markdown snapshot", systemImage: "doc.richtext")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("inspector-offline-snapshot-badge")
            }
            if history.isDataless(item) {
                Label("Stored in cloud — not downloaded or searched locally", systemImage: "icloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("inspector-cloud-only-notice")
            }
            HStack(spacing: 6) {
                Button("Open") { HistoryActions.open([item], in: history) }
                Button("Finder") { HistoryActions.showInFinder([item], in: history) }
                if history.features.isMarkdownExportAvailable,
                   let reaction = history.reaction(of: item) {
                    Button("Markdown") {
                        let exporter = history.markdownExport
                        let store = history.store
                        let enrichmentReader = history.enrichment
                        Task.detached(priority: .userInitiated) {
                            guard let markdown = exporter.markdown(
                                for: item,
                                reaction: reaction,
                                store: store,
                                enrichment: enrichmentReader
                            ) else { return }
                            await MainActor.run {
                                HistoryActions.copyText(markdown)
                            }
                        }
                    }
                    .help("Copy as Markdown")
                }
            }
            .controlSize(.small)
            if case .link = item.payload, history.features.isLinkSnapshottingAvailable {
                if let snapshot = history.offlineSnapshot(for: item) {
                    HStack(spacing: 6) {
                        Label("Offline copy saved", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Show") {
                            history.revealItem(snapshot.id)
                        }
                        .controlSize(.small)
                    }
                    .accessibilityIdentifier("inspector-offline-copy-saved")
                } else {
                    Button {
                        guard !isSavingSnapshot else { return }
                        isSavingSnapshot = true
                        Task { @MainActor in
                            defer { isSavingSnapshot = false }
                            await history.saveOfflineSnapshotPresentingErrors(of: item)
                        }
                    } label: {
                        if isSavingSnapshot {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text("Saving Offline Snapshot…")
                            }
                        } else {
                            Label("Save Offline Snapshot", systemImage: "arrow.down.doc")
                        }
                    }
                    .controlSize(.small)
                    .disabled(isSavingSnapshot)
                    .accessibilityIdentifier("inspector-save-offline-snapshot")
                }
            }
        }
    }

    private func searchMatchSection(_ match: SearchMatchDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                if let badge = match.primaryBadge {
                    Image(systemName: badge.symbolName)
                        .imageScale(.small)
                    Text("Matched in \(badge.label.lowercased())")
                } else {
                    Text("Search Match")
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            if let snippet = match.primarySnippet {
                Text(snippet)
                    .font(.caption)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func nearDuplicatesSection(for item: Item, count: Int) -> some View {
        Button {
            history.beginDuplicateComparison(for: item)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.on.square")
                    .imageScale(.small)
                Text(count == 1 ? "Compare 1 Near Duplicate…" : "Compare \(count) Near Duplicates…")
                    .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .foregroundStyle(.tertiary)
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("inspector-compare-duplicates")
    }

    private func metadataSection(for item: Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Details")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            detailRow("Saved", History.savedText(of: item.captureDate))
            if let bytes = history.byteCount(of: item) {
                detailRow("Size", ItemFormatter.formatByteCount(Int64(bytes)))
            }
            if let site = HistoryGrouping.site(of: item) {
                detailRow("Site", site)
            }
            if let app = HistoryGrouping.application(of: item) {
                detailRow("App", app)
            }
            ForEach(ItemFormatter.productMetadataItems(of: item)) { productField in
                detailRow(productField.label, productField.value)
            }
            if let pageURL = item.provenance.pageURL {
                linkRow("Page", url: pageURL)
            }
            if let sourceURL = item.provenance.sourceURL, sourceURL != item.provenance.pageURL {
                linkRow("Source", url: sourceURL)
            }
            if case .link(let targetURL) = item.payload,
               targetURL != item.provenance.pageURL,
               targetURL != item.provenance.sourceURL {
                linkRow("Address", url: targetURL)
            }
            if !item.finderTags.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Finder Tags")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                    Text(item.finderTags.joined(separator: " · "))
                        .font(.caption)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("inspector-finder-tags")
            }
            if let sidecar = item.sidecar {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sidecar (\(sidecar.format.displayName))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                    Text("Read-only overlay from \(sidecar.sidecarFileName)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    if let title = sidecar.title { detailRow("Title", title) }
                    if let author = sidecar.author { detailRow("Author", author) }
                    if let extractor = sidecar.extractor { detailRow("Source", extractor) }
                    if let webpage = sidecar.webpageURL { linkRow("Webpage", url: webpage) }
                    if !sidecar.tags.isEmpty {
                        detailRow("Tags", sidecar.tags.prefix(12).joined(separator: ", "))
                    }
                    if let summary = sidecar.summary, !summary.isEmpty {
                        Text(String(summary.prefix(400)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityIdentifier("inspector-sidecar-overlay")
            }
            if let note = ItemFormatter.mediaNotFetchedNote(of: item) {
                Label(note, systemImage: ItemFormatter.mediaNotFetchedSymbolName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                ForEach(item.provenance.mediaNotFetched ?? [], id: \.self) { address in
                    linkRow("Media", url: address)
                }
            }
        }
    }

    func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .leading)
            Text(value)
                .font(.caption)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func linkRow(_ label: String, url: URL) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .leading)
            Button {
                history.desktop.openURL(url)
            } label: {
                Text(url.absoluteString)
                    .font(.caption)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
            }
            .buttonStyle(.link)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
