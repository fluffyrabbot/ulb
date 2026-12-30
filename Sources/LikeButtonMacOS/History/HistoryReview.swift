// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

/// The history as a review shows it: one item, as large as the window allows, and
/// under it what the item is, the reactions it can be moved to and the way to the
/// items before and after. The keys are the window's (see `HistoryContent`); every
/// control here does what one of them does.
struct HistoryReview: View {
    let history: History

    var body: some View {
        if let item = history.reviewedItem {
            VStack(spacing: 0) {
                if history.section == .rediscover {
                    HStack(spacing: 8) {
                        Label(String(localized: "Rediscover", bundle: .module), systemImage: "sparkles.rectangle.stack")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        if let reason = history.rediscoverReason(for: item.id) {
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(.quaternary.opacity(0.28))
                    Divider()
                }
                // Of a stack, the file stepped to.
                let file = history.reviewedFile ?? item
                ReviewPreview(item: file, history: history)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // An item's own preview, not the one before it scaled into its place.
                    .id(file.id)
                Divider()
                ReviewControls(item: item, history: history)
            }
        } else if history.isQueryPending {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !history.searchText.isEmpty {
            ContentUnavailableView.search(text: history.searchText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label(String(localized: "Nothing left to review", bundle: .module), systemImage: "checkmark.circle")
            } description: {
                Text(String(localized: "Every item here has been moved or removed.", bundle: .module))
            } actions: {
                // The keys still answer here; these say so.
                Button(String(localized: "Done", bundle: .module)) { history.endReview() }
                    .help(String(localized: "Go back to all the items (Escape)", bundle: .module))
                if let undoTitle = history.undoTitle {
                    Button(undoTitle) { HistoryActions.undo(in: history) }
                        .help(history.undoHelpText)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// An item as large as its place allows: a file's picture, a link's address, or the text.
struct ReviewPreview: View {
    let item: Item
    let history: History
    @State private var loadedFullText: String?
    @State private var loadedLinkText: String?
    @State private var loadedTranscriptCues: [TranscriptCue] = []
    @State private var parsedLinkDocument: ParsedMarkdownDocument?
    @State private var parsedSnapshotDocument: ParsedMarkdownDocument?
    @State private var loadedLinkItemKey: String?
    @State private var showsRawLinkCard = false
    @State private var showsRawSnapshotText = false
    @State private var isSavingSnapshot = false

    var body: some View {
        switch item.payload {
        case .image:
            thumbnail
        case .file(let fileName):
            if AudioFormat.isTranscribableMedia(fileName: fileName) {
                ReviewMediaPlayerView(item: item, fileName: fileName, history: history)
            } else {
                thumbnail
            }
        case .link(let url):
            let currentItemKey = "\(item.id)|\(history.sessionID)"
            let existingSnapshot = history.offlineSnapshot(for: item)
            Group {
                if loadedLinkItemKey == currentItemKey,
                   let linkText = loadedLinkText,
                   let document = parsedLinkDocument,
                   !document.blocks.isEmpty,
                   !showsRawLinkCard {
                    ReviewLinkReaderView(
                        headerTitle: url.host() ?? url.absoluteString,
                        isOfflineSnapshot: false,
                        document: document,
                        snapshotState: history.features.isLinkSnapshottingAvailable
                            ? (isSavingSnapshot ? .saving : (existingSnapshot != nil ? .saved : .available))
                            : .hidden,
                        onSaveSnapshot: { saveOfflineSnapshot() },
                        onOpenLink: { history.desktop.openURL(url) },
                        onCopyText: { HistoryActions.copyText(linkText) },
                        alternateToggleTitle: String(localized: "Link Card", bundle: .module),
                        onToggleAlternate: { showsRawLinkCard = true }
                    )
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "link").font(.system(size: 44)).foregroundStyle(.secondary)
                        Text(url.host() ?? url.absoluteString).font(.title2.weight(.semibold))
                        Text(url.absoluteString)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .multilineTextAlignment(.center)
                            .truncationMode(.middle)
                        HStack(spacing: 8) {
                            if loadedLinkItemKey == currentItemKey, parsedLinkDocument != nil {
                                Button(String(localized: "Show Extracted Page Text", bundle: .module)) {
                                    showsRawLinkCard = false
                                }
                            }
                            if history.features.isLinkSnapshottingAvailable {
                                if let existingSnapshot {
                                    Button(String(localized: "Show Offline Copy", bundle: .module)) {
                                        history.revealItem(existingSnapshot.id)
                                    }
                                } else {
                                    Button(isSavingSnapshot ? String(localized: "Saving Snapshot…", bundle: .module) : String(localized: "Save Offline Snapshot", bundle: .module)) {
                                        saveOfflineSnapshot()
                                    }
                                    .disabled(isSavingSnapshot)
                                }
                            }
                        }
                        .controlSize(.small)
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: 520)
                    if loadedLinkItemKey == currentItemKey, !loadedTranscriptCues.isEmpty {
                        ReviewTranscriptCueStrip(
                            title: String(localized: "Chapters & Captions", bundle: .module),
                            cues: loadedTranscriptCues
                        ) { seconds in
                            history.seekMedia(item: item, to: seconds)
                        }
                        .frame(maxWidth: 560)
                        .padding(.top, 12)
                    }
                }
            }
            .task(id: "\(item.id)|\(history.sessionID)|\(history.enrichmentGeneration)") {
                let targetKey = "\(item.id)|\(history.sessionID)"
                let switchingItem = loadedLinkItemKey != targetKey
                if switchingItem {
                    loadedLinkText = nil
                    loadedTranscriptCues = []
                    parsedLinkDocument = nil
                    showsRawLinkCard = false
                    loadedLinkItemKey = nil
                }
                let detail = await history.loadEnrichment(for: item.id)
                guard !Task.isCancelled else { return }
                loadedTranscriptCues = detail.transcriptCues
                let nextText = detail.linkText
                if !switchingItem && nextText == loadedLinkText {
                    loadedLinkItemKey = targetKey
                    return
                }
                let parsed: ParsedMarkdownDocument?
                if let nextText, !nextText.isEmpty {
                    parsed = await Task.detached(priority: .userInitiated) {
                        ReadableMarkdownParser.parseDocument(nextText)
                    }.value
                } else {
                    parsed = nil
                }
                guard !Task.isCancelled else { return }
                loadedLinkText = nextText
                parsedLinkDocument = parsed
                loadedLinkItemKey = targetKey
            }
        case .text(let preview):
            let displayText = loadedFullText ?? preview
            Group {
                if history.isOfflineSnapshot(item),
                   let document = parsedSnapshotDocument,
                   !document.blocks.isEmpty,
                   !showsRawSnapshotText {
                    let sourceURL = item.provenance.sourceURL ?? item.provenance.pageURL
                    ReviewLinkReaderView(
                        headerTitle: sourceURL?.host() ?? History.title(of: item),
                        isOfflineSnapshot: true,
                        document: document,
                        snapshotState: .hidden,
                        onSaveSnapshot: {},
                        onOpenLink: sourceURL.map { url in { history.desktop.openURL(url) } },
                        onCopyText: { HistoryActions.copyText(displayText) },
                        alternateToggleTitle: String(localized: "Raw Markdown", bundle: .module),
                        onToggleAlternate: { showsRawSnapshotText = true }
                    )
                } else {
                    VStack(spacing: 8) {
                        if history.isOfflineSnapshot(item), parsedSnapshotDocument != nil {
                            HStack {
                                Spacer()
                                Button(String(localized: "Formatted View", bundle: .module)) {
                                    showsRawSnapshotText = false
                                }
                                .controlSize(.small)
                            }
                            .frame(maxWidth: Self.sheetWidth)
                        }
                        // In the middle when all of it can be seen at once, as a picture is; a
                        // text longer than that is read from its beginning.
                        ViewThatFits(in: .vertical) {
                            Self.sheet(of: displayText)
                            ScrollView { Self.sheet(of: displayText).frame(maxWidth: .infinity) }
                        }
                    }
                }
            }
            .task(id: "\(item.id)|\(preview.utf8.count)|\(history.modificationDate(of: item)?.timeIntervalSince1970 ?? 0)") {
                loadedFullText = nil
                parsedSnapshotDocument = nil
                showsRawSnapshotText = false
                let store = history.store
                let currentItem = item
                let isSnapshot = history.isOfflineSnapshot(currentItem)
                let needsFullLoad = (history.byteCount(of: currentItem) ?? Int.max) > preview.utf8.count
                let resolvedText: String
                if needsFullLoad {
                    let full = await Task.detached(priority: .userInitiated) { store.fullText(of: currentItem) }.value
                    guard !Task.isCancelled else { return }
                    loadedFullText = full
                    resolvedText = full ?? preview
                } else {
                    resolvedText = preview
                }
                if isSnapshot {
                    let parsed = await Task.detached(priority: .userInitiated) {
                        let body = ReadableMarkdownParser.strippingYAMLFrontmatter(resolvedText)
                        return ReadableMarkdownParser.parseDocument(body)
                    }.value
                    guard !Task.isCancelled else { return }
                    parsedSnapshotDocument = parsed
                }
            }
        }
    }

    private func saveOfflineSnapshot() {
        guard !isSavingSnapshot else { return }
        isSavingSnapshot = true
        let target = item
        Task { @MainActor in
            defer { isSavingSnapshot = false }
            await history.saveOfflineSnapshotPresentingErrors(of: target)
        }
    }

    /// The width of the widest sheet, about as many letters to a line as are read
    /// with ease, and the height of the shortest, so a word or two is still a note.
    static let sheetWidth: CGFloat = 620
    static let sheetMinimumHeight: CGFloat = 160

    /// A text on a sheet of its own, as its cell in the grid is, with the text
    /// beginning at the sheet's top corner: without one, a short text was a few words
    /// at the edge of an empty window.
    static func sheet(of text: String) -> some View {
        Text(text)
            .font(.title3)
            .lineSpacing(4)
            .padding(24)
            .frame(maxWidth: sheetWidth, minHeight: sheetMinimumHeight, alignment: .topLeading)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var thumbnail: some View {
        ThumbnailView(
            file: history.fileURL(of: item), loader: history.thumbnails, fills: false,
            side: ThumbnailView.reviewSide, modified: history.modificationDate(of: item),
            isDataless: history.isDataless(item),
            bindingID: ItemLocator(itemID: item.id)?.bindingID
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
