// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost

/// Errors raised when importing a Discord custom emoji URL as reaction artwork.
enum DiscordEmojiArtworkError: Error, LocalizedError, Equatable {
    case invalidEmojiURL
    case fileTooLarge
    case invalidImageOrDimensions
    case downloadFailed

    var errorDescription: String? {
        switch self {
        case .invalidEmojiURL:
            String(localized: "Enter a Discord custom emoji URL (https://cdn.discordapp.com/emojis/<id>.png, .webp, or .gif).", bundle: .module)
        case .fileTooLarge:
            String(localized: "The Discord custom emoji exceeds the 5 MiB size limit.", bundle: .module)
        case .invalidImageOrDimensions:
            String(localized: "The downloaded Discord emoji is not a valid image within 4096×4096 pixels.", bundle: .module)
        case .downloadFailed:
            String(localized: "The Discord custom emoji could not be downloaded.", bundle: .module)
        }
    }
}

/// Fetches a validated Discord custom emoji (`cdn.discordapp.com/emojis/<id>.{png,webp,gif}`)
/// under a strict 5 MiB streaming cap, validates decoded dimensions (≤ 4096×4096), and renders
/// frame 0 into a fresh local PNG via `ReactionArtwork` for `ReactionCatalog.setPicture`.
enum DiscordEmojiArtwork: Sendable {
    typealias FetchEmoji = @Sendable (DiscordCustomEmoji) async -> MediaDownloadResult

    static func fetchPNGData(
        from rawURLString: String,
        fetch: FetchEmoji = { await MediaDownloader.downloadDiscordEmoji($0) }
    ) async throws -> Data {
        let trimmed = rawURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            throw DiscordEmojiArtworkError.invalidEmojiURL
        }
        return try await fetchPNGData(from: url, fetch: fetch)
    }

    static func fetchPNGData(
        from url: URL,
        fetch: FetchEmoji = { await MediaDownloader.downloadDiscordEmoji($0) }
    ) async throws -> Data {
        guard let emoji = DiscordAddress.customEmoji(from: url) else {
            throw DiscordEmojiArtworkError.invalidEmojiURL
        }
        switch await fetch(emoji) {
        case .downloaded(.image(let bytes, _)):
            guard let png = ReactionArtwork.pictureData(
                from: bytes,
                side: ReactionArtwork.pictureSide,
                maximumPixelDimension: ReactionArtwork.maximumPixelDimension
            ) else {
                throw DiscordEmojiArtworkError.invalidImageOrDimensions
            }
            return png
        case .sizeExceeded:
            throw DiscordEmojiArtworkError.fileTooLarge
        case .invalidFormat:
            throw DiscordEmojiArtworkError.invalidImageOrDimensions
        case .downloaded(.video), .httpError, .expired, .policyRejected, .cancelled, .transportError:
            throw DiscordEmojiArtworkError.downloadFailed
        }
    }
}
