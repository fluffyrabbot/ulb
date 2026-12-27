// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import AVFoundation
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
                        Label("Rediscover", systemImage: "sparkles.rectangle.stack")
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
                Label("Nothing left to review", systemImage: "checkmark.circle")
            } description: {
                Text("Every item here has been moved or removed.")
            } actions: {
                // The keys still answer here; these say so.
                Button("Done") { history.endReview() }
                    .help("Go back to all the items (Escape)")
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
                        alternateToggleTitle: "Link Card",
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
                                Button("Show Extracted Page Text") {
                                    showsRawLinkCard = false
                                }
                            }
                            if history.features.isLinkSnapshottingAvailable {
                                if let existingSnapshot {
                                    Button("Show Offline Copy") {
                                        history.revealItem(existingSnapshot.id)
                                    }
                                } else {
                                    Button(isSavingSnapshot ? "Saving Snapshot…" : "Save Offline Snapshot") {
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
                            title: "Chapters & Captions",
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
                        alternateToggleTitle: "Raw Markdown",
                        onToggleAlternate: { showsRawSnapshotText = true }
                    )
                } else {
                    VStack(spacing: 8) {
                        if history.isOfflineSnapshot(item), parsedSnapshotDocument != nil {
                            HStack {
                                Spacer()
                                Button("Formatted View") {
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
            file: history.store.fileURL(of: item), loader: history.thumbnails, fills: false,
            side: ThumbnailView.reviewSide, modified: history.modificationDate(of: item),
            isDataless: history.isDataless(item),
            bindingID: ItemLocator(itemID: item.id)?.bindingID
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Inline Review media preview with on-demand `AVPlayer` playback and click-to-seek transcript cues.
/// Never faults cloud-evicted (`SF_DATALESS`) files or auto-plays silently without user intent.
private struct ReviewMediaPlayerView: View {
    let item: Item
    let fileName: String
    let history: History

    @State private var player: AVPlayer?
    @State private var isPlayingAudioVideo = false
    @State private var currentPlaybackSeconds: Double = 0
    @State private var transcriptCues: [TranscriptCue] = []
    @State private var loadedItemKey: String?

    private var isVideo: Bool { History.isVideo(fileName: fileName) }

    var body: some View {
        VStack(spacing: 12) {
            Group {
                if let player {
                    VStack(spacing: 8) {
                        if isVideo {
                            ReviewAVPlayerSurface(player: player)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            VStack(spacing: 10) {
                                Image(systemName: isPlayingAudioVideo ? "waveform.circle.fill" : "waveform.circle")
                                    .font(.system(size: 52))
                                    .foregroundStyle(Color.accentColor)
                                Text(History.title(of: item))
                                    .font(.headline)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                            }
                            .padding(24)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        }
                        HStack(spacing: 10) {
                            Button {
                                if isPlayingAudioVideo {
                                    player.pause()
                                    isPlayingAudioVideo = false
                                } else {
                                    player.play()
                                    isPlayingAudioVideo = true
                                }
                            } label: {
                                Label(
                                    isPlayingAudioVideo ? "Pause" : "Play",
                                    systemImage: isPlayingAudioVideo ? "pause.fill" : "play.fill"
                                )
                            }
                            .controlSize(.small)
                            Text(TranscriptCue.formatTimestamp(currentPlaybackSeconds))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Stop") {
                                stopPlayback()
                            }
                            .controlSize(.small)
                        }
                        .frame(maxWidth: 480)
                    }
                    .accessibilityIdentifier("review-media-player")
                } else {
                    ZStack {
                        if isVideo {
                            ThumbnailView(
                                file: history.store.fileURL(of: item),
                                loader: history.thumbnails,
                                fills: false,
                                side: ThumbnailView.reviewSide,
                                modified: history.modificationDate(of: item),
                                isDataless: history.isDataless(item),
                                bindingID: ItemLocator(itemID: item.id)?.bindingID
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            VideoPlayBadge(size: 56, shadowRadius: 3)
                        } else {
                            VStack(spacing: 10) {
                                Image(systemName: "waveform.circle.fill")
                                    .font(.system(size: 52))
                                    .foregroundStyle(.secondary)
                                Text(History.title(of: item))
                                    .font(.headline)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                            }
                            .padding(24)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        startPlayback(at: nil)
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(
                        history.isDataless(item)
                            ? "\(History.title(of: item)), stored in iCloud, download locally to play"
                            : "Play \(History.title(of: item))"
                    )
                    .help(history.isDataless(item)
                        ? "Stored in iCloud — download locally to play"
                        : "Play inside Review")
                }
            }
            if !transcriptCues.isEmpty {
                ReviewTranscriptCueStrip(
                    title: "Transcript & Keyframes",
                    cues: transcriptCues
                ) { seconds in
                    startPlayback(at: seconds)
                }
                .frame(maxWidth: 680)
            }
        }
        .task(id: "\(item.id)|\(history.sessionID)|\(history.enrichmentGeneration)") {
            let key = "\(item.id)|\(history.sessionID)"
            if loadedItemKey != key {
                stopPlayback()
                transcriptCues = []
                loadedItemKey = nil
            }
            let detail = await history.loadEnrichment(for: item.id)
            guard !Task.isCancelled else { return }
            transcriptCues = detail.transcriptCues
            loadedItemKey = key
            consumePendingSeekIfMatching()
        }
        .onChange(of: history.pendingMediaSeek) { _, _ in
            consumePendingSeekIfMatching()
        }
        .onDisappear {
            stopPlayback()
        }
    }

    private func consumePendingSeekIfMatching() {
        guard let request = history.pendingMediaSeek, request.itemID == item.id else { return }
        history.pendingMediaSeek = nil
        startPlayback(at: request.seconds)
    }

    private func startPlayback(at seconds: Double?) {
        guard !history.isDataless(item) else { return }
        let fileURL = history.store.fileURL(of: item)
        let activePlayer: AVPlayer
        if let existing = player {
            activePlayer = existing
        } else {
            let created = AVPlayer(url: fileURL)
            player = created
            activePlayer = created
        }
        if let seconds {
            let clamped = max(0, seconds)
            currentPlaybackSeconds = clamped
            let target = CMTime(seconds: clamped, preferredTimescale: 600)
            activePlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        activePlayer.play()
        isPlayingAudioVideo = true
    }

    private func stopPlayback() {
        player?.pause()
        player = nil
        isPlayingAudioVideo = false
        currentPlaybackSeconds = 0
    }
}

private struct ReviewAVPlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ nsView: PlayerLayerView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
    }

    final class PlayerLayerView: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer = CALayer()
            playerLayer.videoGravity = .resizeAspect
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layout() {
            super.layout()
            playerLayer.frame = bounds
        }
    }
}

private struct ReviewTranscriptCueStrip: View {
    let title: String
    let cues: [TranscriptCue]
    let onSelectTimestamp: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(cues.prefix(60).enumerated()), id: \.offset) { _, cue in
                        Button {
                            onSelectTimestamp(cue.startSeconds)
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Text(cue.formattedTimestamp)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                                if cue.source == .youtubeChapter || cue.source == .keyframeOCR {
                                    Text(cue.source.title)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                Text(SearchMatchDetail.sanitizeDisplayText(cue.text))
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(2)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .help("Jump to \(cue.formattedTimestamp)")
                    }
                }
            }
            .frame(maxHeight: 150)
        }
        .accessibilityIdentifier("review-transcript-cues")
    }
}

/// What a review shows under its item: the item's name and origin, the steps to the
/// items before and after, a button for each reaction and the one that removes.
struct ReviewControls: View {
    let item: Item
    let history: History

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(History.title(of: item)).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(caption).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if let stack = history.stack(of: item), let position = history.reviewedFilePosition,
                       let file = history.reviewedFile {
                        HStack(spacing: 6) {
                            Label(stack.summary, systemImage: "square.stack").fixedSize()
                            // Which file is shown: saves of one picture look the same.
                            Text(Self.fileCaption(
                                of: file, place: position.place, count: position.count,
                                reactionTitle: history.reaction(of: file)?.title
                            ))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            Button { history.reviewFile(by: -1) } label: { Image(systemName: "chevron.up") }
                                .help("The file before (Up Arrow)")
                                .accessibilityLabel("Previous File")
                                .disabled(position.place == 1)
                            Button { history.reviewFile(by: 1) } label: { Image(systemName: "chevron.down") }
                                .help("The file after (Down Arrow)")
                                .accessibilityLabel("Next File")
                                .disabled(position.place == position.count)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                    }
                    let duplicateCount = history.nearDuplicateItemIDs(for: item.id).count
                    if duplicateCount > 0 {
                        Button {
                            history.beginDuplicateComparison(for: item)
                        } label: {
                            Label(
                                duplicateCount == 1 ? "1 near duplicate…" : "\(duplicateCount) near duplicates…",
                                systemImage: "square.on.square"
                            )
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help("Compare near duplicates")
                        .accessibilityIdentifier("review-compare-duplicates")
                    }
                }
                Spacer(minLength: 8)
                if history.webhooks != nil {
                    Button {
                        history.beginDiscordSendForReviewedFile()
                    } label: {
                        Image(systemName: "paperplane")
                    }
                    .help("Send to Discord… (Shift-Command-D)")
                    .accessibilityLabel("Send to Discord")
                }
                Button { HistoryActions.undo(in: history) } label: { Image(systemName: "arrow.uturn.backward") }
                    .help(history.undoHelpText)
                    .accessibilityLabel(history.undoTitle ?? "Undo")
                    .disabled(history.undoTitle == nil)
                let deleteTarget = history.reviewedFile ?? item
                let canDeleteReviewed = history.canDelete(deleteTarget)
                Button(role: .destructive) {
                    HistoryActions.removeReviewedItem(in: history)
                } label: {
                    Image(systemName: "trash")
                }
                .help(canDeleteReviewed ? "Move to Trash (Delete)" : "Read-only library item cannot be moved to Trash")
                .accessibilityLabel("Move to Trash")
                .disabled(!canDeleteReviewed)
                .padding(.trailing, 12)
                Button { history.review(by: -1) } label: { Image(systemName: "chevron.left") }
                    .help("The item before (Left Arrow)")
                    .accessibilityLabel("Previous Item")
                    .disabled(history.reviewPosition?.place == 1)
                Button { history.review(by: 1) } label: { Image(systemName: "chevron.right") }
                    .help("Keep this item and go on (Right Arrow)")
                    .accessibilityLabel("Next Item")
                    .disabled(history.reviewPosition.map { $0.place == $0.count } ?? true)
            }
            let productFields = ItemFormatter.productMetadataItems(of: item)
            if !productFields.isEmpty {
                ProductMetadataStrip(items: productFields)
            }
            // With their names where there is room for every one, else by face alone:
            // nine fit that way beside the sidebar at the window's narrowest.
            ViewThatFits(in: .horizontal) {
                reactionButtons(titled: true)
                reactionButtons(titled: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Every key where there is room, else those that answer an item, else none:
            // the buttons above say the same to a pointer.
            ViewThatFits(in: .horizontal) {
                let hasFiles = history.stack(of: item) != nil
                ReviewKeyLegend(keys: ReviewKey.legend(undoTitle: history.undoTitle, isBrief: false, hasFiles: hasFiles))
                ReviewKeyLegend(keys: ReviewKey.legend(undoTitle: history.undoTitle, isBrief: true, hasFiles: hasFiles))
                Color.clear.frame(height: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func reactionButtons(titled: Bool) -> some View {
        HStack(spacing: titled ? 6 : 4) {
            ForEach(Array(history.buttonReactions.enumerated()), id: \.element.id) { index, reaction in
                ReviewReactionButton(
                    reaction: reaction, number: index + 1, isTitled: titled,
                    isCurrent: reaction.id == item.reactionIdentifier, history: history
                )
            }
            if !history.archiveOnlyReactions.isEmpty {
                ReviewArchiveBucketsButton(item: item, history: history, isTitled: titled)
            }
        }
    }

    /// Where the item came from and when it was saved, matching the grid and list rules.
    static func caption(of item: Item, now: Date = Date(), calendar: Calendar = .current) -> String {
        let origin = HistoryGrouping.site(of: item) ?? HistoryGrouping.application(of: item)
        let saved = History.savedText(of: item.captureDate, now: now, calendar: calendar)
        return [origin, saved].compactMap { $0 }.joined(separator: " · ")
    }

    private var caption: String {
        Self.caption(of: item)
    }

    /// What is said of the file of a stack a review shows: its place among the stack's
    /// files, the reaction it is under and when it was saved.
    static func fileCaption(
        of file: Item, place: Int, count: Int, reactionTitle: String?, now: Date = Date(), calendar: Calendar = .current
    ) -> String {
        let saved = History.savedText(of: file.captureDate, now: now, calendar: calendar)
        return ["File \(place) of \(count)", reactionTitle, saved].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A key a review answers, beyond the numbers that name the reactions, as the legend
/// under the reactions shows it. What each does is `HistoryContent`'s to carry out.
struct ReviewKey: Equatable, Identifiable {
    /// The key as a menu writes it.
    let symbol: String
    /// The key in words, for those who are read the screen.
    let name: String
    /// What the key does.
    let title: String

    var id: String { symbol }

    static let keep = ReviewKey(symbol: "→", name: "Right Arrow", title: "Keep")
    static let back = ReviewKey(symbol: "←", name: "Left Arrow", title: "Back")
    static let remove = ReviewKey(symbol: "⌫", name: "Delete", title: "Trash")
    static let files = ReviewKey(symbol: "↑↓", name: "Up and Down Arrows", title: "Files")
    static let quickLook = ReviewKey(symbol: "space", name: "Space", title: "Quick Look")
    static let open = ReviewKey(symbol: "↩", name: "Return", title: "Open")
    static let done = ReviewKey(symbol: "esc", name: "Escape", title: "Done")

    static func undo(titled title: String) -> ReviewKey {
        ReviewKey(symbol: "⌘Z", name: "Command-Z", title: title)
    }

    /// The keys the legend shows: those that answer an item, the pair that goes through
    /// the files of a stack while one is shown, and Undo while there is something to take
    /// back, named by what it is. Brief, it leaves out the two that only look at the item.
    static func legend(undoTitle: String?, isBrief: Bool, hasFiles: Bool = false) -> [ReviewKey] {
        var keys = [keep, back, remove]
        if hasFiles { keys.append(files) }
        if !isBrief { keys += [quickLook, open] }
        if let undoTitle { keys.append(undo(titled: undoTitle)) }
        keys.append(done)
        return keys
    }
}

/// The keys of a review in a line, each on a key cap before what it does.
struct ReviewKeyLegend: View {
    let keys: [ReviewKey]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(keys) { key in
                HStack(spacing: 4) {
                    Text(key.symbol)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 4)
                        .frame(minWidth: 18, minHeight: 16)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.3), lineWidth: 0.5))
                    Text(key.title).font(.caption)
                }
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(key.name): \(key.title)")
            }
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Keys")
    }
}

/// One reaction in a review: the number key that names it, its face and, where there
/// is room, its name. The reaction the item is under is marked; pressing it keeps the
/// item there and goes on.
struct ReviewReactionButton: View {
    let reaction: Reaction
    let number: Int
    let isTitled: Bool
    let isCurrent: Bool
    let history: History

    var body: some View {
        Button {
            HistoryActions.moveReviewedItem(to: reaction, in: history)
        } label: {
            HStack(spacing: isTitled ? 5 : 4) {
                Text("\(number)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                ReactionFaceView(catalog: history.catalog, reaction: reaction, side: 16)
                if isTitled { Text(reaction.title).lineLimit(1).fixedSize() }
            }
            .padding(.horizontal, isTitled ? 8 : 6)
            .padding(.vertical, 5)
            .background(isCurrent ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isCurrent ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(isCurrent ? "Keep under \(reaction.title) and go on (\(number))" : "Move to \(reaction.title) and go on (\(number))")
        .accessibilityLabel(isCurrent ? "Keep under \(reaction.title)" : "Move to \(reaction.title)")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// Compact "More…" trigger beside the 1–9 pinned reaction buttons in Review, opening the
/// searchable filing popover for Archive-Only buckets (also reachable via `⌘⇧M`).
private struct ReviewArchiveBucketsButton: View {
    let item: Item
    let history: History
    let isTitled: Bool
    @State private var isPresented = false

    private var isInArchiveBucket: Bool {
        history.archiveOnlyReactions.contains { $0.id == item.reactionIdentifier }
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "archivebox")
                    .font(.caption)
                if isTitled {
                    Text("More…")
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, isTitled ? 8 : 6)
            .padding(.vertical, 5)
            .background(isInArchiveBucket ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isInArchiveBucket ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help("File into an Archive-Only bucket (Command-Shift-M)")
        .accessibilityLabel("File into Archive-Only bucket")
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            FileToBucketPopover(
                history: history,
                targetItems: [item],
                isReviewMode: true
            ) {
                isPresented = false
            }
        }
    }
}

/// Compact capsule strip showing captured product metadata in Review.
private struct ProductMetadataStrip: View {
    let items: [ItemFormatter.ProductMetadataField]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items) { field in
                    HStack(spacing: 4) {
                        Text(field.label)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(field.value)
                            .font(.caption.weight(.medium).monospacedDigit())
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.1), in: Capsule())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(field.label): \(field.value)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Offline Markdown reader sheet shown inside Review for extracted `link_markdown` and durable `.md` snapshots.
struct ReviewLinkReaderView: View {
    enum SnapshotButtonState: Equatable {
        case hidden
        case available
        case saving
        case saved
    }

    let headerTitle: String
    let isOfflineSnapshot: Bool
    let document: ParsedMarkdownDocument
    let snapshotState: SnapshotButtonState
    let onSaveSnapshot: () -> Void
    let onOpenLink: (() -> Void)?
    let onCopyText: () -> Void
    let alternateToggleTitle: String
    let onToggleAlternate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: isOfflineSnapshot ? "doc.richtext" : "doc.text")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(headerTitle)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if isOfflineSnapshot {
                    Text("Offline Snapshot")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                }
                Spacer(minLength: 8)
                switch snapshotState {
                case .hidden:
                    EmptyView()
                case .available:
                    Button("Save Snapshot", action: onSaveSnapshot)
                        .accessibilityIdentifier("review-save-offline-snapshot")
                case .saving:
                    ProgressView()
                        .controlSize(.small)
                case .saved:
                    Label("Offline Copy Saved", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("review-offline-snapshot-saved")
                }
                Button("Copy Text", action: onCopyText)
                if let onOpenLink {
                    Button(isOfflineSnapshot ? "Open Original" : "Open Link", action: onOpenLink)
                }
                Button(alternateToggleTitle, action: onToggleAlternate)
            }
            .controlSize(.small)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(document.blocks) { block in
                        blockView(block)
                    }
                    if document.isTruncated {
                        Text("Showing preview — use Copy Text or Open Link for the full page.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)
                            .accessibilityIdentifier("review-link-reader-truncated")
                    }
                }
                .textSelection(.enabled)
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: 720, maxHeight: .infinity)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
        .accessibilityIdentifier("review-link-reader")
    }

    @ViewBuilder
    private func blockView(_ block: ReadableMarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text, _):
            Text(text)
                .font(level <= 1 ? .title2.weight(.bold) : level == 2 ? .title3.weight(.semibold) : .headline)
                .padding(.top, level <= 2 ? 6 : 2)
        case .paragraph(let text, _):
            Text(text)
                .font(.body)
                .lineSpacing(4)
        case .code(let language, let text, _):
            VStack(alignment: .leading, spacing: 4) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(text)
                        .font(.callout.monospaced())
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        case .quote(let text, _):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.secondary.opacity(0.5))
                    .frame(width: 3)
                Text(text)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
            }
            .padding(.vertical, 2)
        case .bullet(let level, let text, _):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•")
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.body)
                    .lineSpacing(3)
            }
            .padding(.leading, CGFloat(level) * 14)
        case .divider:
            Divider()
                .padding(.vertical, 4)
        }
    }
}
