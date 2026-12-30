// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

extension ItemInspectorView {
    func inertWebPreviewSection(_ extraction: InertWebExtraction) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(String(localized: "Inert Text Preview", bundle: .module))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !extraction.plainText.isEmpty {
                    Button(String(localized: "Copy", bundle: .module, comment: "Verb")) {
                        HistoryActions.copyText(extraction.plainText)
                    }
                    .controlSize(.mini)
                    .accessibilityLabel(String(localized: "Copy Inert Web Text", bundle: .module))
                }
            }
            Label(String(localized: "Previewed as inert text — scripts and external assets blocked", bundle: .module), systemImage: "shield.lefthalf.filled")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if extraction.omittedResourceCount > 0 {
                Text(extraction.omittedResourceCount == 1
                    ? String(localized: "1 external or active resource omitted", bundle: .module)
                    : String(localized: "\(extraction.omittedResourceCount) external or active resources omitted", bundle: .module))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if let title = extraction.title, !title.isEmpty {
                detailRow(String(localized: "Document", bundle: .module), title)
            }
            if let sourceURL = extraction.sourceURL {
                linkRow(String(localized: "Archived", bundle: .module), url: sourceURL)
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
                    Text(String(localized: "Showing bounded inert preview · Copy copies extracted text", bundle: .module))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            } else {
                Text(String(localized: "No readable text content found after stripping active scripts and markup.", bundle: .module))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityIdentifier("inspector-inert-web-preview")
    }

    func productPriceHistorySection(for item: Item, priceHistory: ProductPriceHistory?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Price Tracking", bundle: .module))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let latest = priceHistory?.latestObservation {
                let currency = WishlistFolderTotal.resolvedCurrency(
                    explicit: latest.currency ?? item.provenance.product?.currency,
                    displayPrice: latest.price
                )
                detailRow(String(localized: "Latest", bundle: .module), latest.price)
                if let delta = priceHistory?.priceDelta(from: item.provenance.product?.priceAmount) {
                    detailRow(String(localized: "Change", bundle: .module), ProductComparisonSheet.formattedDelta(delta, currency: currency))
                }
                if let availability = latest.availability {
                    detailRow(String(localized: "Status", bundle: .module), availability)
                }
                detailRow(String(localized: "Checked", bundle: .module), History.savedText(of: latest.observedAt))
            } else {
                Text(String(localized: "Not manually refreshed yet.", bundle: .module))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Button {
                history.beginProductComparison(initialReactionID: item.reactionIdentifier)
            } label: {
                Label(String(localized: "Compare Products…", bundle: .module), systemImage: "chart.bar.doc.horizontal")
            }
            .controlSize(.small)
            .accessibilityIdentifier("inspector-compare-products")
        }
        .accessibilityIdentifier("inspector-price-history")
    }

    func pdfBibliographySection(_ bibliography: PDFBibliography) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "PDF Bibliography", bundle: .module))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let title = bibliography.title {
                detailRow(String(localized: "Title", bundle: .module), title)
            }
            if !bibliography.authors.isEmpty {
                detailRow(String(localized: "Authors", bundle: .module), bibliography.authors.joined(separator: ", "))
            }
            if bibliography.pageCount > 0 {
                detailRow(String(localized: "Pages", bundle: .module), "\(bibliography.pageCount)")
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

    func extractedEntitiesSection(_ entities: [ExtractedEntity]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Extracted Entities", bundle: .module))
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
                        .help(String(localized: "Filter by \(entity.kind.localizedTitle): \(entity.value)", bundle: .module))

                        if let openableURL = entity.openableURL {
                            Button {
                                history.desktop.openURL(openableURL)
                            } label: {
                                Image(systemName: "arrow.up.right.square")
                                    .imageScale(.small)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(String(localized: "Open \(openableURL.absoluteString)", bundle: .module))
                            .accessibilityLabel(String(localized: "Open \(entity.value)", bundle: .module))
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("inspector-extracted-entities")
    }

    func visualDetailsSection(_ metadata: VisualMetadata) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Visual Details", bundle: .module))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if metadata.pixelWidth > 0, metadata.pixelHeight > 0 {
                detailRow(
                    String(localized: "Dimensions", bundle: .module),
                    "\(metadata.pixelWidth) × \(metadata.pixelHeight) · \(metadata.aspectRatioCategory.localizedTitle)"
                )
            }
            if !metadata.dominantColors.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Palette", bundle: .module))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        ForEach(metadata.dominantColors, id: \.hex) { swatch in
                            let rgb = swatch.srgbComponents
                            let isSelected = history.visualFilter.targetColorHex == swatch.hex
                            ColorSwatchButton(
                                red: rgb.red,
                                green: rgb.green,
                                blue: rgb.blue,
                                isSelected: isSelected,
                                diameter: 22,
                                helpText: String(localized: "Filter by \(swatch.hex) (\(Int((swatch.coverage * 100).rounded()))%)", bundle: .module),
                                accessibilityLabelText: String(localized: "Filter by color \(swatch.hex)", bundle: .module)
                            ) {
                                history.visualFilter.targetColorHex = isSelected ? nil : swatch.hex
                            }
                        }
                    }
                }
            }
            if !metadata.sceneLabels.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Scenes", bundle: .module))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(metadata.sceneLabels, id: \.self) { label in
                                let isSelected = history.visualFilter.sceneLabel?.caseInsensitiveCompare(label) == .orderedSame
                                Button {
                                    history.visualFilter.sceneLabel = isSelected ? nil : label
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
                                .help(String(localized: "Filter by scene '\(label)'", bundle: .module))
                            }
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("inspector-visual-details")
    }

    @ViewBuilder
    func transcriptSection(
        for item: Item,
        fullText: String?,
        cues: [TranscriptCue]
    ) -> some View {
        if cues.isEmpty, let fullText {
            extractedTextSection(
                title: String(localized: "Transcript", bundle: .module),
                fullText: fullText,
                copyLabel: String(localized: "Copy Transcript", bundle: .module),
                accessibilityID: "inspector-transcript-text"
            )
        } else {
            let copyPayload = fullText ?? cues.map { "[\($0.formattedTimestamp)] \($0.text)" }.joined(separator: "\n")
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(String(localized: "Transcript", bundle: .module))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(String(localized: "Copy", bundle: .module)) {
                        HistoryActions.copyText(copyPayload)
                    }
                    .controlSize(.mini)
                    .accessibilityLabel(String(localized: "Copy Transcript", bundle: .module))
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(cues.prefix(40).enumerated()), id: \.offset) { _, cue in
                        TranscriptCueRow(cue: cue, compact: true) {
                            history.seekMedia(item: item, to: cue.startSeconds)
                        }
                    }
                }
                if cues.count > 40 {
                    Text(String(localized: "Showing first 40 of \(cues.count) cues · Copy copies full transcript", bundle: .module))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .accessibilityIdentifier("inspector-transcript-cues")
        }
    }

    func extractedTextSection(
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
                Button(String(localized: "Copy", bundle: .module)) {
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
                Text(String(localized: "Showing preview · Copy copies full text", bundle: .module))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    func relatedItemsSection(isLoaded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(String(localized: "Related Items", bundle: .module))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if isLoading || !isLoaded {
                    ProgressView().controlSize(.mini)
                }
            }
            if isLoaded, related.isEmpty {
                Text(history.indexStatus.isIndexing
                    ? String(localized: "Indexing is still running — related items will appear once indexed.", bundle: .module)
                    : String(localized: "No related items found in this store.", bundle: .module))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else if isLoaded {
                ForEach(related) { match in
                    Button {
                        history.revealItem(match.item.id)
                    } label: {
                        HStack(spacing: 8) {
                            CompactItemThumbnail(
                                item: match.item,
                                history: history,
                                cornerRadius: 4,
                                usesBackgroundForFallback: true
                            )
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
                                        Text(verbatim: "·")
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
                    .accessibilityLabel(Text(verbatim: "\(History.title(of: match.item)), \(match.reasonTitle)"))
                }
            }
        }
        .accessibilityIdentifier(Self.relatedSectionID)
    }
}
