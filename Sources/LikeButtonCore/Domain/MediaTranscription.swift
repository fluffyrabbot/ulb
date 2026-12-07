// SPDX-License-Identifier: MIT

import Foundation

/// Recognises common local audio file extensions supported by on-device transcription.
public enum AudioFormat: Sendable {
    public static let knownExtensions: Set<String> = [
        "m4a", "mp3", "wav", "aiff", "aif", "caf", "aac", "flac", "ogg", "opus", "oga", "m4b", "wma",
    ]

    public static func isAudio(filenameExtension rawExtension: String) -> Bool {
        let ext = rawExtension.lowercased()
        guard !ext.isEmpty else { return false }
        return knownExtensions.contains(ext)
    }

    public static func isAudio(fileName: String) -> Bool {
        isAudio(filenameExtension: (fileName as NSString).pathExtension)
    }

    /// Whether a file name is a local audio or video file eligible for media transcription / keyframe OCR.
    public static func isTranscribableMedia(fileName: String) -> Bool {
        VideoFormat.isVideo(fileName: fileName) || isAudio(fileName: fileName)
    }
}

/// Origin of a timestamped transcript cue stored in the rebuildable enrichment cache.
public enum TranscriptCueSource: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case speech
    case keyframeOCR = "keyframe_ocr"
    case youtubeCaption = "youtube_caption"
    case youtubeChapter = "youtube_chapter"

    public var title: String {
        switch self {
        case .speech: "Speech"
        case .keyframeOCR: "On-screen text"
        case .youtubeCaption: "Caption"
        case .youtubeChapter: "Chapter"
        }
    }
}

/// A single timestamped spoken segment, keyframe OCR capture, or YouTube caption/chapter cue.
public struct TranscriptCue: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var startSeconds: Double
    public var endSeconds: Double?
    public var text: String
    public var source: TranscriptCueSource

    public var id: String {
        let startMs = Int((max(0, startSeconds) * 1000).rounded())
        return "\(source.rawValue)-\(startMs)-\(text)"
    }

    public init(
        startSeconds: Double,
        endSeconds: Double? = nil,
        text: String,
        source: TranscriptCueSource
    ) {
        let clampedStart = startSeconds.isFinite ? max(0, startSeconds) : 0
        self.startSeconds = clampedStart
        if let endSeconds, endSeconds.isFinite, endSeconds >= clampedStart {
            self.endSeconds = endSeconds
        } else {
            self.endSeconds = nil
        }
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = source
    }

    public var formattedTimestamp: String {
        Self.formatTimestamp(startSeconds)
    }

    public static func formatTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds.rounded(.down) : 0))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

/// Batched derived enrichment text fields loaded for an item without N+1 queries.
public struct EnrichmentTexts: Sendable, Equatable {
    public var ocrText: String?
    public var linkText: String?
    public var transcriptText: String?

    public init(
        ocrText: String? = nil,
        linkText: String? = nil,
        transcriptText: String? = nil
    ) {
        self.ocrText = ocrText
        self.linkText = linkText
        self.transcriptText = transcriptText
    }

    public var isEmpty: Bool {
        (ocrText?.isEmpty ?? true) && (linkText?.isEmpty ?? true) && (transcriptText?.isEmpty ?? true)
    }
}

/// Pure URL parser and timestamp-link builder for YouTube videos.
public enum YouTubeURL: Sendable {
    private static let allowedHosts: Set<String> = [
        "youtube.com",
        "www.youtube.com",
        "m.youtube.com",
        "music.youtube.com",
        "youtu.be",
        "www.youtu.be",
    ]

    /// Extracts a validated 11-character YouTube video identifier from a watch, short, embed, live, or `youtu.be` URL.
    public static func videoID(from url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host()?.lowercased(), allowedHosts.contains(host),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }

        let segments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        let candidate: String?
        if host == "youtu.be" || host == "www.youtu.be" {
            candidate = segments.first
        } else if segments.first == "watch" {
            candidate = components.queryItems?.first(where: { $0.name == "v" })?.value
        } else if segments.count >= 2, ["shorts", "embed", "live", "v"].contains(segments[0].lowercased()) {
            candidate = segments[1]
        } else {
            candidate = nil
        }

        guard let candidate, isValidVideoID(candidate) else { return nil }
        return candidate
    }

    public static func isValidVideoID(_ raw: String) -> Bool {
        guard raw.count == 11 else { return false }
        return raw.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) ||
                (scalar.value >= 65 && scalar.value <= 90) ||
                (scalar.value >= 97 && scalar.value <= 122) ||
                scalar == "-" || scalar == "_"
        }
    }

    /// Canonical HTTPS watch URL optionally positioned at `startSeconds`.
    public static func watchURL(videoID: String, startSeconds: Double? = nil) -> URL? {
        guard isValidVideoID(videoID) else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/watch"
        var queryItems = [URLQueryItem(name: "v", value: videoID)]
        if let startSeconds, startSeconds.isFinite, startSeconds >= 1 {
            queryItems.append(URLQueryItem(name: "t", value: "\(Int(startSeconds.rounded(.down)))s"))
        }
        components.queryItems = queryItems
        return components.url
    }

    /// Builds a timestamped seek URL for any recognized YouTube video URL.
    public static func timestampURL(for url: URL, seconds: Double) -> URL? {
        guard let id = videoID(from: url) else { return nil }
        return watchURL(videoID: id, startSeconds: seconds)
    }
}
