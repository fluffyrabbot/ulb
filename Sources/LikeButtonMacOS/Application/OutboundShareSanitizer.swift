// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import SafeFetch

/// Sanitized, ready-to-send outbound Discord webhook batch produced by `OutboundShareSanitizer`.
struct PreparedOutboundShare: Sendable, Equatable {
    let payloads: [DiscordWebhookPayload]
    let containsDirectMessageItem: Bool
}

/// Unified outbound privacy sanitizer for Discord webhook uploads, captions, links, and digests:
/// 1. Reads local media via `FileAvailability.readLocalFileWithoutMaterializing` (never faulting
///    cloud-evicted `SF_DATALESS` files).
/// 2. Losslessly strips ULB provenance chunks (`ImageMetadata.strippingULBRecord`) from PNG and
///    JPEG bytes before upload so private DM permalinks, titles, and source apps never leave the
///    machine hidden inside image files.
/// 3. Redacts `file://` paths, `userinfo@` URLs, Discord webhook URLs, and signed Discord CDN
///    attachment tokens (`ex`, `is`, `hm`) from captions and links.
enum OutboundShareSanitizer: Sendable {
    /// Prepares a single archived `Item` for outbound Discord webhook delivery.
    static func prepareSingleItem(_ item: Item, in store: ItemStore) throws -> PreparedOutboundShare {
        let containsDM = isDirectMessageItem(item)
        let safeURL = SessionDigestFormatter.safeOutboundURL(for: item)

        switch item.payload {
        case .image(let fileName):
            let fileURL = store.fileURL(of: item)
            do {
                let rawBytes = try FileAvailability.readLocalFileWithoutMaterializing(
                    fileURL,
                    maximumBytes: DiscordWebhookClient.maximumFileBytes
                )
                let cleanBytes = ImageMetadata.strippingULBRecord(from: rawBytes)
                let mimeType = mimeTypeForFileName(fileName, bytes: cleanBytes)
                let caption = mediaCaption(for: item, safeURL: safeURL)
                let attachment = DiscordWebhookPayload.Attachment(
                    fileName: cleanFileName(fileName),
                    mimeType: mimeType,
                    data: cleanBytes
                )
                return PreparedOutboundShare(
                    payloads: [DiscordWebhookPayload(content: caption, attachments: [attachment])],
                    containsDirectMessageItem: containsDM
                )
            } catch LocalFileReadError.fileTooLarge(let maximumBytes) {
                if let safeURL {
                    let caption = linkCaption(for: item, destination: safeURL)
                    return PreparedOutboundShare(
                        payloads: [DiscordWebhookPayload(content: caption)],
                        containsDirectMessageItem: containsDM
                    )
                }
                throw LocalFileReadError.fileTooLarge(maximumBytes: maximumBytes)
            }

        case .file(let fileName):
            let fileURL = store.fileURL(of: item)
            do {
                let rawBytes = try FileAvailability.readLocalFileWithoutMaterializing(
                    fileURL,
                    maximumBytes: DiscordWebhookClient.maximumFileBytes
                )
                let cleanBytes = ImageMetadata.strippingULBRecord(from: rawBytes)
                let mimeType = mimeTypeForFileName(fileName, bytes: cleanBytes)
                let caption = mediaCaption(for: item, safeURL: safeURL)
                let attachment = DiscordWebhookPayload.Attachment(
                    fileName: cleanFileName(fileName),
                    mimeType: mimeType,
                    data: cleanBytes
                )
                return PreparedOutboundShare(
                    payloads: [DiscordWebhookPayload(content: caption, attachments: [attachment])],
                    containsDirectMessageItem: containsDM
                )
            } catch LocalFileReadError.fileTooLarge(let maximumBytes) {
                if let safeURL {
                    let caption = linkCaption(for: item, destination: safeURL)
                    return PreparedOutboundShare(
                        payloads: [DiscordWebhookPayload(content: caption)],
                        containsDirectMessageItem: containsDM
                    )
                }
                throw LocalFileReadError.fileTooLarge(maximumBytes: maximumBytes)
            }

        case .link(let destination):
            if let safeDestination = SessionDigestFormatter.sanitizeOutboundURL(destination) ?? safeURL {
                let caption = linkCaption(for: item, destination: safeDestination)
                return PreparedOutboundShare(
                    payloads: [DiscordWebhookPayload(content: caption)],
                    containsDirectMessageItem: containsDM
                )
            }
            let title = cleanTitle(for: item) ?? "Saved link"
            return PreparedOutboundShare(
                payloads: [DiscordWebhookPayload(content: title)],
                containsDirectMessageItem: containsDM
            )

        case .text(let previewText):
            let fullText = (store.fullText(of: item) ?? previewText).trimmingCharacters(in: .whitespacesAndNewlines)
            var lines: [String] = []
            if let title = cleanTitle(for: item), !fullText.hasPrefix(title) {
                lines.append("**\(title)**")
            }
            if !fullText.isEmpty {
                lines.append(fullText)
            }
            if let safeURL {
                lines.append("<\(safeURL.absoluteString)>")
            }
            let combined = String(lines.joined(separator: "\n").prefix(DiscordWebhookWireEncoder.maximumContentLength))
            return PreparedOutboundShare(
                payloads: [DiscordWebhookPayload(content: combined.isEmpty ? "Saved note" : combined)],
                containsDirectMessageItem: containsDM
            )
        }
    }

    /// Wraps a `DiscordSittingDigest` (formatted with `.webhook` target) into sequential webhook payloads.
    static func prepareSittingDigest(_ digest: DiscordSittingDigest) -> PreparedOutboundShare {
        PreparedOutboundShare(
            payloads: digest.parts.map { DiscordWebhookPayload(content: $0) },
            containsDirectMessageItem: digest.containsDirectMessageItem
        )
    }

    // MARK: - Formatting Helpers

    private static func isDirectMessageItem(_ item: Item) -> Bool {
        if case .link(let url) = item.payload, DiscordAddress.message(from: url)?.isDirectMessage == true {
            return true
        }
        return [item.provenance.pageURL, item.provenance.sourceURL]
            .compactMap { $0 }
            .contains { DiscordAddress.message(from: $0)?.isDirectMessage == true }
    }

    private static func mediaCaption(for item: Item, safeURL: URL?) -> String? {
        var segments: [String] = []
        if let title = cleanTitle(for: item) {
            segments.append(title)
        }
        if let product = formattedProduct(item.provenance.product) {
            segments.append(product)
        }
        if let safeURL {
            // Angle-bracket source URL alongside uploaded media so Discord doesn't emit a duplicate embed.
            segments.append("<\(safeURL.absoluteString)>")
        }
        guard !segments.isEmpty else { return nil }
        return String(segments.joined(separator: " — ").prefix(DiscordWebhookWireEncoder.maximumContentLength))
    }

    private static func linkCaption(for item: Item, destination: URL) -> String {
        var lines: [String] = []
        var headerParts: [String] = []
        if let title = cleanTitle(for: item) {
            headerParts.append("**\(title)**")
        }
        if let product = formattedProduct(item.provenance.product) {
            headerParts.append(product)
        }
        if !headerParts.isEmpty {
            lines.append(headerParts.joined(separator: " — "))
        }
        lines.append(destination.absoluteString)
        return String(lines.joined(separator: "\n").prefix(DiscordWebhookWireEncoder.maximumContentLength))
    }

    private static func cleanTitle(for item: Item) -> String? {
        let candidate = item.provenance.title ?? item.provenance.pageTitle
        guard let raw = candidate?
            .components(separatedBy: .whitespacesAndNewlines)
            .filter({ !$0.isEmpty })
            .joined(separator: " "),
              !raw.isEmpty
        else { return nil }
        return String(raw.prefix(160))
    }

    private static func formattedProduct(_ product: ProductSnapshot?) -> String? {
        guard let product = product?.sanitized() else { return nil }
        var segments: [String] = []
        if let price = product.price, !price.isEmpty {
            if let currency = product.currency, !currency.isEmpty, !price.contains(currency) {
                segments.append("\(price) \(currency)")
            } else {
                segments.append(price)
            }
        }
        if let brand = product.brand, !brand.isEmpty {
            segments.append(brand)
        }
        if let merchant = product.merchant, !merchant.isEmpty,
           merchant.caseInsensitiveCompare(product.brand ?? "") != .orderedSame
        {
            segments.append(merchant)
        }
        return segments.isEmpty ? nil : segments.joined(separator: " · ")
    }

    private static func cleanFileName(_ fileName: String) -> String {
        let base = URL(fileURLWithPath: fileName).lastPathComponent
        let pattern = /^\d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2}\s+/
        if let match = base.firstMatch(of: pattern) {
            let remainder = String(base[match.range.upperBound...])
            if !remainder.isEmpty { return remainder }
        }
        return base
    }

    private static func mimeTypeForFileName(_ fileName: String, bytes: Data) -> String {
        if let typeID = ImageFormat.typeIdentifier(ofFileStartingWith: bytes) {
            switch typeID {
            case "public.png": return "image/png"
            case "public.jpeg": return "image/jpeg"
            case "com.compuserve.gif": return "image/gif"
            case "org.webmproject.webp": return "image/webp"
            default: break
            }
        }
        switch URL(fileURLWithPath: fileName).pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "webm": return "video/webm"
        case "pdf": return "application/pdf"
        case "txt": return "text/plain"
        default: return "application/octet-stream"
        }
    }
}
