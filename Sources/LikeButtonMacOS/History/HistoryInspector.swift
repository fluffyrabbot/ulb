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
    @State private var related: [ResolvedRelatedItem] = []
    @State private var nearDuplicateCount = 0
    @State private var inertWebExtraction: InertWebExtraction?
    @State private var isLoading = false
    @State private var isSavingSnapshot = false

    static let width: CGFloat = 290
    static let relatedSectionID = "inspector-related-items"
    private static let previewCharacterLimit = 2_400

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
                    let duplicates = history.nearDuplicateItemIDs(for: itemID).count
                    let inertTargetURL: URL? = (PreviewSafety.isExcludedFromSystemPreview(item: item) && !history.isDataless(item))
                        ? history.store.fileURL(of: item)
                        : nil
                    async let loadedEnrichment = history.loadEnrichment(for: itemID)
                    async let loadedVisual = history.loadVisualMetadata(for: itemID)
                    async let loadedEntities = history.loadEntitySummary(for: itemID)
                    async let loadedPriceHistory = item.isProduct ? history.loadPriceHistory(for: item) : nil
                    async let loadedRelated = history.loadRelatedItems(for: itemID, limit: 10)
                    async let loadedInertWeb: InertWebExtraction? = {
                        guard let inertTargetURL else { return nil }
                        return await Task.detached(priority: .userInitiated) {
                            InertWebArchiveExtractor.extract(from: inertTargetURL)
                        }.value
                    }()
                    let (nextEnrichment, nextVisual, nextEntities, nextPriceHistory, nextRelated, nextInertWeb) = await (
                        loadedEnrichment, loadedVisual, loadedEntities, loadedPriceHistory, loadedRelated, loadedInertWeb
                    )
                    guard !Task.isCancelled, history.inspectedItem?.id == itemID else { return }
                    enrichment = nextEnrichment
                    visualMetadata = nextVisual
                    entitySummary = nextEntities
                    priceHistory = nextPriceHistory
                    related = nextRelated
                    nearDuplicateCount = duplicates
                    inertWebExtraction = nextInertWeb
                    loadedForID = itemID
                    if let target = history.inspectorScrollTarget {
                        history.inspectorScrollTarget = target
                    }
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
            if !history.store.capabilities(for: item.id).allowsWrite {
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
                        let target = item
                        let session = history.sessionID
                        Task { @MainActor in
                            defer { isSavingSnapshot = false }
                            do {
                                _ = try await history.saveOfflineSnapshot(of: target, sessionID: session)
                            } catch is CancellationError {
                                return
                            } catch {
                                history.desktop.presentError(error)
                            }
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
                detailRow("Size", ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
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

    private func inertWebPreviewSection(_ extraction: InertWebExtraction) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Inert Text Preview")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !extraction.plainText.isEmpty {
                    Button("Copy") {
                        HistoryActions.copyText(extraction.plainText)
                    }
                    .controlSize(.mini)
                    .accessibilityLabel("Copy Inert Web Text")
                }
            }
            Label("Previewed as inert text — scripts and external assets blocked", systemImage: "shield.lefthalf.filled")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if extraction.omittedResourceCount > 0 {
                Text("\(extraction.omittedResourceCount) external or active \(extraction.omittedResourceCount == 1 ? "resource" : "resources") omitted")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if let title = extraction.title, !title.isEmpty {
                detailRow("Document", title)
            }
            if let sourceURL = extraction.sourceURL {
                linkRow("Archived", url: sourceURL)
            }
            if !extraction.plainText.isEmpty {
                let sanitized = SearchMatchDetail.sanitizeDisplayText(extraction.plainText)
                let prefixSlice = sanitized.prefix(Self.previewCharacterLimit + 1)
                let isTrimmed = prefixSlice.count > Self.previewCharacterLimit
                let previewText = isTrimmed
                    ? String(sanitized.prefix(Self.previewCharacterLimit)) + "…"
                    : String(prefixSlice)
                Text(previewText)
                    .font(.caption)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                if extraction.wasTruncated || isTrimmed {
                    Text("Showing bounded inert preview · Copy copies extracted text")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            } else {
                Text("No readable text content found after stripping active scripts and markup.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityIdentifier("inspector-inert-web-preview")
    }

    private func productPriceHistorySection(for item: Item, priceHistory: ProductPriceHistory?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Price Tracking")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let latest = priceHistory?.latestObservation {
                let currency = WishlistFolderTotal.resolvedCurrency(
                    explicit: latest.currency ?? item.provenance.product?.currency,
                    displayPrice: latest.price
                )
                detailRow("Latest", latest.price)
                if let delta = priceHistory?.priceDelta(from: item.provenance.product?.priceAmount) {
                    detailRow("Change", ProductComparisonSheet.formattedDelta(delta, currency: currency))
                }
                if let availability = latest.availability {
                    detailRow("Status", availability)
                }
                detailRow("Checked", History.savedText(of: latest.observedAt))
            } else {
                Text("Not manually refreshed yet.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Button {
                history.beginProductComparison(initialReactionID: item.reactionIdentifier)
            } label: {
                Label("Compare Products…", systemImage: "chart.bar.doc.horizontal")
            }
            .controlSize(.small)
            .accessibilityIdentifier("inspector-compare-products")
        }
        .accessibilityIdentifier("inspector-price-history")
    }

    private func pdfBibliographySection(_ bibliography: PDFBibliography) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("PDF Bibliography")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let title = bibliography.title {
                detailRow("Title", title)
            }
            if !bibliography.authors.isEmpty {
                detailRow("Authors", bibliography.authors.joined(separator: ", "))
            }
            if bibliography.pageCount > 0 {
                detailRow("Pages", "\(bibliography.pageCount)")
            }
            if let doi = bibliography.doi {
                if let url = EntityKind.doi.actionURL(normalizedValue: doi.lowercased(), displayValue: doi) {
                    linkRow("DOI", url: url)
                } else {
                    detailRow("DOI", doi)
                }
            }
            if let abstract = bibliography.abstract {
                Text(SearchMatchDetail.sanitizeDisplayText(abstract))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .accessibilityIdentifier("inspector-pdf-bibliography")
    }

    private func extractedEntitiesSection(_ entities: [ExtractedEntity]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Extracted Entities")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(entities.prefix(24)) { entity in
                    let isSelected = history.entityFilter.kind == entity.kind
                        && history.entityFilter.value?.caseInsensitiveCompare(entity.value) == .orderedSame
                    HStack(spacing: 4) {
                        Button {
                            history.filterByEntity(entity)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: entity.kind.symbolName)
                                    .imageScale(.small)
                                    .foregroundStyle(.secondary)
                                Text(entity.value)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1),
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("Filter by \(entity.kind.title): \(entity.value)")

                        if let openableURL = entity.openableURL {
                            Button {
                                history.desktop.openURL(openableURL)
                            } label: {
                                Image(systemName: "arrow.up.right.square")
                                    .imageScale(.small)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("Open \(openableURL.absoluteString)")
                            .accessibilityLabel("Open \(entity.value)")
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("inspector-extracted-entities")
    }

    private func visualDetailsSection(_ metadata: VisualMetadata) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Visual Details")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if metadata.pixelWidth > 0, metadata.pixelHeight > 0 {
                detailRow(
                    "Dimensions",
                    "\(metadata.pixelWidth) × \(metadata.pixelHeight) · \(metadata.aspectRatioCategory.title)"
                )
            }
            if !metadata.dominantColors.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Palette")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        ForEach(metadata.dominantColors, id: \.hex) { swatch in
                            let rgb = swatch.srgbComponents
                            let isSelected = history.visualFilter.targetColorHex == swatch.hex
                            Button {
                                if isSelected {
                                    history.visualFilter.targetColorHex = nil
                                } else {
                                    history.visualFilter.targetColorHex = swatch.hex
                                }
                            } label: {
                                Circle()
                                    .fill(Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1))
                                    .frame(width: 22, height: 22)
                                    .overlay {
                                        Circle()
                                            .strokeBorder(
                                                isSelected ? Color.accentColor : Color.primary.opacity(0.2),
                                                lineWidth: isSelected ? 2.5 : 1
                                            )
                                    }
                            }
                            .buttonStyle(.plain)
                            .help("Filter by \(swatch.hex) (\(Int((swatch.coverage * 100).rounded()))%)")
                            .accessibilityLabel("Filter by color \(swatch.hex)")
                        }
                    }
                }
            }
            if !metadata.sceneLabels.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Scenes")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(metadata.sceneLabels, id: \.self) { label in
                                let isSelected = history.visualFilter.sceneLabel?.caseInsensitiveCompare(label) == .orderedSame
                                Button {
                                    if isSelected {
                                        history.visualFilter.sceneLabel = nil
                                    } else {
                                        history.visualFilter.sceneLabel = label
                                    }
                                } label: {
                                    Text(label)
                                        .font(.caption2)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(
                                            isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12),
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                                .help("Filter by scene '\(label)'")
                            }
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("inspector-visual-details")
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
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

    private func linkRow(_ label: String, url: URL) -> some View {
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

    @ViewBuilder
    private func transcriptSection(
        for item: Item,
        fullText: String?,
        cues: [TranscriptCue]
    ) -> some View {
        if cues.isEmpty, let fullText {
            extractedTextSection(
                title: "Transcript",
                fullText: fullText,
                copyLabel: "Copy Transcript",
                accessibilityID: "inspector-transcript-text"
            )
        } else {
            let copyPayload = fullText ?? cues.map { "[\($0.formattedTimestamp)] \($0.text)" }.joined(separator: "\n")
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Transcript")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Copy") {
                        HistoryActions.copyText(copyPayload)
                    }
                    .controlSize(.mini)
                    .accessibilityLabel("Copy Transcript")
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(cues.prefix(40).enumerated()), id: \.offset) { _, cue in
                        Button {
                            history.seekMedia(item: item, to: cue.startSeconds)
                        } label: {
                            HStack(alignment: .top, spacing: 6) {
                                Text(cue.formattedTimestamp)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                                VStack(alignment: .leading, spacing: 1) {
                                    if cue.source == .youtubeChapter || cue.source == .keyframeOCR {
                                        Text(cue.source.title)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(SearchMatchDetail.sanitizeDisplayText(cue.text))
                                        .font(.caption)
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .help("Jump to \(cue.formattedTimestamp)")
                    }
                }
                if cues.count > 40 {
                    Text("Showing first 40 of \(cues.count) cues · Copy copies full transcript")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .accessibilityIdentifier("inspector-transcript-cues")
        }
    }

    private func extractedTextSection(
        title: String,
        fullText: String,
        copyLabel: String,
        accessibilityID: String
    ) -> some View {
        let sanitized = SearchMatchDetail.sanitizeDisplayText(fullText)
        let prefixSlice = sanitized.prefix(Self.previewCharacterLimit + 1)
        let isTruncated = prefixSlice.count > Self.previewCharacterLimit
        let previewText = isTruncated
            ? String(sanitized.prefix(Self.previewCharacterLimit)) + "…"
            : String(prefixSlice)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Copy") {
                    HistoryActions.copyText(fullText)
                }
                .controlSize(.mini)
                .accessibilityLabel(copyLabel)
            }
            Text(previewText)
                .font(.caption)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityIdentifier(accessibilityID)
            if isTruncated {
                Text("Showing preview · Copy copies full text")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func relatedItemsSection(isLoaded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Related Items")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if isLoading || !isLoaded {
                    ProgressView().controlSize(.mini)
                }
            }
            if isLoaded, related.isEmpty {
                Text(history.indexStatus.isIndexing
                    ? "Indexing is still running — related items will appear once indexed."
                    : "No related items found in this store.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else if isLoaded {
                ForEach(related) { match in
                    Button {
                        history.revealItem(match.item.id)
                    } label: {
                        HStack(spacing: 8) {
                            relatedThumbnail(for: match.item)
                                .frame(width: 28, height: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(History.title(of: match.item))
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                HStack(spacing: 4) {
                                    Image(systemName: match.reasonSymbolName)
                                        .imageScale(.small)
                                    Text(match.reasonTitle)
                                    if let reaction = history.reaction(of: match.item) {
                                        Text("·")
                                        Text(reaction.title)
                                            .lineLimit(1)
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(6)
                        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(History.title(of: match.item)), \(match.reasonTitle)")
                }
            }
        }
        .accessibilityIdentifier(Self.relatedSectionID)
    }

    @ViewBuilder
    private func relatedThumbnail(for item: Item) -> some View {
        switch item.payload {
        case .image:
            ThumbnailView(
                file: history.store.fileURL(of: item),
                loader: history.thumbnails,
                fills: true,
                side: ThumbnailView.rowSide,
                modified: history.modificationDate(of: item),
                isDataless: history.isDataless(item),
                bindingID: ItemLocator(itemID: item.id)?.bindingID
            )
            .clipShape(RoundedRectangle(cornerRadius: 4))
        case .file(let fileName):
            ThumbnailView(
                file: history.store.fileURL(of: item),
                loader: history.thumbnails,
                fills: History.isVideo(fileName: fileName),
                side: ThumbnailView.rowSide,
                modified: history.modificationDate(of: item),
                isDataless: history.isDataless(item),
                bindingID: ItemLocator(itemID: item.id)?.bindingID
            )
            .clipShape(RoundedRectangle(cornerRadius: 4))
        case .link, .text:
            Image(systemName: History.kind(of: item).symbolName)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
        }
    }
}
