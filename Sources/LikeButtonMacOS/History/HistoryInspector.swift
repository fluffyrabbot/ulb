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
        case .semantic: String(localized: "Similar", bundle: .module)
        case .visual: String(localized: "Visual match", bundle: .module)
        case .nearDuplicate: String(localized: "Near duplicate", bundle: .module)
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
            return String(localized: "Indexed first \(inspected) of \(total) pages — later pages weren’t searched.", bundle: .module)
        }
        return String(localized: "Indexed up to the page limit — later pages weren’t searched.", bundle: .module)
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
                Text(String(localized: "Inspector", bundle: .module))
                    .font(.headline)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Hide Inspector (Command-I)", bundle: .module))
                .accessibilityLabel(String(localized: "Hide Inspector", bundle: .module))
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
                                    title: String(localized: "Text in Image", bundle: .module),
                                    fullText: ocrText,
                                    copyLabel: String(localized: "Copy Image Text", bundle: .module),
                                    accessibilityID: "inspector-ocr-text"
                                )
                            }
                            if isCurrentItemLoaded, let linkText = enrichment.linkText {
                                extractedTextSection(
                                    title: String(localized: "Linked Page Text", bundle: .module),
                                    fullText: linkText,
                                    copyLabel: String(localized: "Copy Linked Page Text", bundle: .module),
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
                    Label(String(localized: "No Selection", bundle: .module), systemImage: "info.circle")
                } description: {
                    Text(String(localized: "Select an item to inspect its details, extracted text, and related saves.", bundle: .module))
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
                Text(verbatim: "·")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Text(History.kind(of: item).singularTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !history.capabilities(for: item.id).allowsWrite {
                Label(String(localized: "Read-only external library (zero writes)", bundle: .module), systemImage: "lock.doc")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("inspector-readonly-library-badge")
            }
            if history.isOfflineSnapshot(item) {
                Label(String(localized: "Durable offline Markdown snapshot", bundle: .module), systemImage: "doc.richtext")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("inspector-offline-snapshot-badge")
            }
            if history.isDataless(item) {
                Label(String(localized: "Stored in cloud — not downloaded or searched locally", bundle: .module), systemImage: "icloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("inspector-cloud-only-notice")
            }
            HStack(spacing: 6) {
                Button(String(localized: "Open", bundle: .module, comment: "Verb")) { HistoryActions.open([item], in: history) }
                Button(String(localized: "Finder", bundle: .module)) { HistoryActions.showInFinder([item], in: history) }
                if history.features.isMarkdownExportAvailable,
                   let reaction = history.reaction(of: item) {
                    Button(String(localized: "Markdown", bundle: .module)) {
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
                    .help(String(localized: "Copy as Markdown", bundle: .module))
                }
            }
            .controlSize(.small)
            if case .link = item.payload, history.features.isLinkSnapshottingAvailable {
                if let snapshot = history.offlineSnapshot(for: item) {
                    HStack(spacing: 6) {
                        Label(String(localized: "Offline copy saved", bundle: .module), systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(String(localized: "Show", bundle: .module)) {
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
                                Text(String(localized: "Saving Offline Snapshot…", bundle: .module))
                            }
                        } else {
                            Label(String(localized: "Save Offline Snapshot", bundle: .module), systemImage: "arrow.down.doc")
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
                    Text(String(localized: "Matched in \(badge.label.lowercased())", bundle: .module))
                } else {
                    Text(String(localized: "Search Match", bundle: .module))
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
                Text(count == 1 ? String(localized: "Compare 1 Near Duplicate…", bundle: .module) : String(localized: "Compare \(count) Near Duplicates…", bundle: .module))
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
            Text(String(localized: "Details", bundle: .module))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            detailRow(String(localized: "Saved", bundle: .module), History.savedText(of: item.captureDate))
            if let bytes = history.byteCount(of: item) {
                detailRow(String(localized: "Size", bundle: .module), ItemFormatter.formatByteCount(Int64(bytes)))
            }
            if let site = HistoryGrouping.site(of: item) {
                detailRow(String(localized: "Site", bundle: .module), site)
            }
            if let app = HistoryGrouping.application(of: item) {
                detailRow(String(localized: "App", bundle: .module, comment: "The application an item came from"), app)
            }
            ForEach(ItemFormatter.productMetadataItems(of: item)) { productField in
                detailRow(productField.label, productField.value)
            }
            if let pageURL = item.provenance.pageURL {
                linkRow(String(localized: "Page", bundle: .module, comment: "The address of the page an item was on"), url: pageURL)
            }
            if let sourceURL = item.provenance.sourceURL, sourceURL != item.provenance.pageURL {
                linkRow(String(localized: "Source", bundle: .module, comment: "Where an item came from"), url: sourceURL)
            }
            if case .link(let targetURL) = item.payload,
               targetURL != item.provenance.pageURL,
               targetURL != item.provenance.sourceURL {
                linkRow(String(localized: "Address", bundle: .module, comment: "A web address"), url: targetURL)
            }
            if !item.finderTags.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Finder Tags", bundle: .module))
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
                    Text(String(localized: "Sidecar (\(sidecar.format.displayName))", bundle: .module))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                    Text(String(localized: "Read-only overlay from \(sidecar.sidecarFileName)", bundle: .module))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    if let title = sidecar.title { detailRow(String(localized: "Title", bundle: .module), title) }
                    if let author = sidecar.author { detailRow(String(localized: "Author", bundle: .module), author) }
                    if let extractor = sidecar.extractor { detailRow(String(localized: "Source", bundle: .module), extractor) }
                    if let webpage = sidecar.webpageURL { linkRow(String(localized: "Webpage", bundle: .module), url: webpage) }
                    if !sidecar.tags.isEmpty {
                        detailRow(String(localized: "Tags", bundle: .module), sidecar.tags.prefix(12).joined(separator: ", "))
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
                    linkRow(String(localized: "Media", bundle: .module), url: address)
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
