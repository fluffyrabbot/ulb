// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import AVFoundation
import LikeButtonCore
import SwiftUI

/// Inline Review media preview with on-demand `AVPlayer` playback and click-to-seek transcript cues.
/// Never faults cloud-evicted (`SF_DATALESS`) files or auto-plays silently without user intent.
struct ReviewMediaPlayerView: View {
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
                                    isPlayingAudioVideo ? String(localized: "Pause", bundle: .module) : String(localized: "Play", bundle: .module),
                                    systemImage: isPlayingAudioVideo ? "pause.fill" : "play.fill"
                                )
                            }
                            .controlSize(.small)
                            Text(TranscriptCue.formatTimestamp(currentPlaybackSeconds))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(String(localized: "Stop", bundle: .module)) {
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
                                file: history.fileURL(of: item),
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
                            ? String(localized: "\(History.title(of: item)), stored in iCloud, download locally to play", bundle: .module)
                            : String(localized: "Play \(History.title(of: item))", bundle: .module)
                    )
                    .help(history.isDataless(item)
                        ? String(localized: "Stored in iCloud — download locally to play", bundle: .module)
                        : String(localized: "Play inside Review", bundle: .module))
                }
            }
            if !transcriptCues.isEmpty {
                ReviewTranscriptCueStrip(
                    title: String(localized: "Transcript & Keyframes", bundle: .module),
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
        let fileURL = history.fileURL(of: item)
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

struct ReviewTranscriptCueStrip: View {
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
                        TranscriptCueRow(cue: cue, compact: false) {
                            onSelectTimestamp(cue.startSeconds)
                        }
                    }
                }
            }
            .frame(maxHeight: 150)
        }
        .accessibilityIdentifier("review-transcript-cues")
    }
}
