// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost

/// Errors raised when an expiring desktop Discord attachment link cannot be rescued locally.
package enum DiscordMediaPreparationError: Error, LocalizedError, Equatable {
    case expiredAttachment
    case attachmentTooLarge
    case unsupportedSignedAttachment
    case downloadFailed

    package var errorDescription: String? {
        switch self {
        case .expiredAttachment:
            "The temporary Discord media link has expired. Copy or drag the media from Discord again."
        case .attachmentTooLarge:
            "The Discord media file exceeds the download size limit and could not be saved."
        case .unsupportedSignedAttachment:
            "This temporary Discord attachment cannot be saved as a durable link. Save or drag the file directly from Discord."
        case .downloadFailed:
            "The media could not be downloaded from its temporary Discord link, so nothing was saved."
        }
    }
}

/// Output of `DiscordMediaPreparation.prepare`, carrying a ready-to-save `Capture` and an
/// optional temporary directory holding a downloaded video file to clean up after commit.
package struct PreparedCapture: Sendable {
    package let capture: Capture
    package let temporaryDirectoryToCleanup: URL?

    package init(capture: Capture, temporaryDirectoryToCleanup: URL? = nil) {
        self.capture = capture
        self.temporaryDirectoryToCleanup = temporaryDirectoryToCleanup
    }

    package func cleanup() {
        guard let temporaryDirectoryToCleanup else { return }
        try? FileManager.default.removeItem(at: temporaryDirectoryToCleanup)
    }
}

/// Shared preparation pipeline invoked by `CaptureController` (drops/clipboard on the Mac) and by
/// `StagedShareBatch` saves (Services on the Mac, the Share extension on iOS) to:
/// 1. Strip ephemeral Discord CDN signature tokens (`ex`, `is`, `hm`) from companion provenance
///    on every capture kind (`.file`, `.image`, `.text`, `.link`).
/// 2. Rescue bare `cdn.discordapp.com` / `media.discordapp.net` attachment links into durable
///    local image or video bytes through `SafeFetch`-backed `MediaDownloader`.
package enum DiscordMediaPreparation: Sendable {
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "avif", "svg",
    ]
    private static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "webm", "mkv",
    ]

    /// Whether `capture` requires async media download (or signed-URL rejection) before saving.
    package static func needsAsyncRescue(_ capture: Capture) -> Bool {
        guard case .link(let url) = capture.content else { return false }
        return DiscordAddress.attachment(from: url) != nil
            || DiscordAddress.containsSignedAttachmentToken(url)
    }

    /// Infers whether a Discord attachment filename represents an image or video, or `nil` for other files.
    package static func inferredMediaKind(for attachment: DiscordAttachment) -> BrowserMedia? {
        let ext = (attachment.fileName as NSString).pathExtension.lowercased()
        if imageExtensions.contains(ext) { return .image }
        if videoExtensions.contains(ext) { return .video }
        return nil
    }

    /// Synchronously strips signed Discord CDN tokens from companion provenance (`sourceURL` and
    /// `pageURL`) and normalizes Discord message permalink `.link` targets.
    package static func sanitizingProvenance(of capture: Capture) -> Capture {
        var sanitized = capture
        sanitized.sourceURL = capture.sourceURL.map(DiscordAddress.sanitizingProvenanceURL)
        sanitized.pageURL = capture.pageURL.map(DiscordAddress.sanitizingProvenanceURL)
        if case .link(let url) = capture.content, let message = DiscordAddress.message(from: url) {
            sanitized.content = .link(message.canonicalURL)
        }
        return sanitized
    }

    /// Prepares `capture` for canonical storage, downloading bare Discord attachment links into
    /// local bytes and refusing to write signed `ex`/`is`/`hm` URLs into `.webloc` files.
    package static func prepare(
        _ capture: Capture,
        downloader: MediaDownloader = .live
    ) async throws -> PreparedCapture {
        guard case .link(let url) = capture.content else {
            return PreparedCapture(capture: sanitizingProvenance(of: capture))
        }

        if let attachment = DiscordAddress.attachment(from: url) {
            let safePageURL = capture.pageURL.flatMap { page -> URL? in
                guard !DiscordAddress.containsSignedAttachmentToken(page) else { return nil }
                return DiscordAddress.sanitizingProvenanceURL(page)
            }

            guard let mediaKind = inferredMediaKind(for: attachment) else {
                if let safePageURL {
                    return PreparedCapture(capture: Capture(
                        content: .link(safePageURL),
                        sourceURL: attachment.durableSourceURL,
                        title: capture.title ?? attachment.fileName,
                        pageURL: safePageURL,
                        pageTitle: capture.pageTitle,
                        product: capture.product
                    ))
                }
                if attachment.hasSignedToken {
                    throw DiscordMediaPreparationError.unsupportedSignedAttachment
                }
                return PreparedCapture(capture: sanitizingProvenance(of: capture))
            }

            let request = BrowserMediaDownload(
                media: mediaKind,
                url: url,
                title: capture.title ?? attachment.fileName,
                pageURL: safePageURL,
                pageTitle: capture.pageTitle,
                externalReaction: nil,
                product: capture.product
            )
            let outcome = await downloader.download(request)
            switch outcome {
            case .downloaded(.image(let data, let typeIdentifier)):
                return PreparedCapture(capture: Capture(
                    content: .image(data, typeIdentifier: typeIdentifier),
                    sourceURL: attachment.durableSourceURL,
                    title: capture.title ?? attachment.fileName,
                    pageURL: safePageURL,
                    pageTitle: capture.pageTitle,
                    product: capture.product
                ))
            case .downloaded(.video(let file)):
                return PreparedCapture(
                    capture: Capture(
                        content: .file(file),
                        sourceURL: attachment.durableSourceURL,
                        title: capture.title ?? attachment.fileName,
                        pageURL: safePageURL,
                        pageTitle: capture.pageTitle,
                        product: capture.product
                    ),
                    temporaryDirectoryToCleanup: file.deletingLastPathComponent()
                )
            case .expired:
                if let safePageURL {
                    return PreparedCapture(capture: fallbackLinkCapture(
                        destination: safePageURL,
                        title: capture.title ?? attachment.fileName,
                        pageTitle: capture.pageTitle,
                        product: capture.product
                    ))
                }
                throw DiscordMediaPreparationError.expiredAttachment
            case .sizeExceeded:
                if let safePageURL {
                    return PreparedCapture(capture: fallbackLinkCapture(
                        destination: safePageURL,
                        title: capture.title ?? attachment.fileName,
                        pageTitle: capture.pageTitle,
                        product: capture.product
                    ))
                }
                throw DiscordMediaPreparationError.attachmentTooLarge
            case .httpError, .invalidFormat, .policyRejected, .cancelled, .transportError:
                if let safePageURL {
                    return PreparedCapture(capture: fallbackLinkCapture(
                        destination: safePageURL,
                        title: capture.title ?? attachment.fileName,
                        pageTitle: capture.pageTitle,
                        product: capture.product
                    ))
                }
                throw DiscordMediaPreparationError.downloadFailed
            }
        }

        if DiscordAddress.containsSignedAttachmentToken(url) {
            if let pageURL = capture.pageURL, !DiscordAddress.containsSignedAttachmentToken(pageURL) {
                let safePageURL = DiscordAddress.sanitizingProvenanceURL(pageURL)
                return PreparedCapture(capture: fallbackLinkCapture(
                    destination: safePageURL,
                    title: capture.title,
                    pageTitle: capture.pageTitle,
                    product: capture.product
                ))
            }
            throw DiscordMediaPreparationError.downloadFailed
        }

        return PreparedCapture(capture: sanitizingProvenance(of: capture))
    }

    private static func fallbackLinkCapture(
        destination: URL,
        title: String?,
        pageTitle: String?,
        product: ProductSnapshot?
    ) -> Capture {
        Capture(
            content: .link(destination),
            sourceURL: destination,
            title: title,
            pageURL: destination,
            pageTitle: pageTitle,
            product: product
        )
    }
}
