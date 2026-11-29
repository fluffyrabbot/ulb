// SPDX-License-Identifier: MIT

import Foundation

/// Raw payload extracted from an OS Share Sheet / `NSItemProvider` batch (including compound
/// shopping-app shares carrying prose + shortlink + preview image).
public struct SharePayload: Sendable, Equatable {
    public var urls: [URL]
    public var text: String?
    public var title: String?
    public var image: Representation?
    public var fileURL: URL?
    public var product: ProductSnapshot?

    public init(
        urls: [URL] = [],
        text: String? = nil,
        title: String? = nil,
        image: Representation? = nil,
        fileURL: URL? = nil,
        product: ProductSnapshot? = nil
    ) {
        self.urls = urls
        self.text = text
        self.title = title
        self.image = image
        self.fileURL = fileURL
        self.product = product
    }
}

/// Output of `SharePayloadNormalizer`, pairing a ready-to-save `Capture` with canonical URL info.
public struct NormalizedShareCapture: Sendable, Equatable {
    public var capture: Capture
    public var resolvedURL: URL?
    public var wasShortlinkResolved: Bool

    public init(capture: Capture, resolvedURL: URL? = nil, wasShortlinkResolved: Bool = false) {
        self.capture = capture
        self.resolvedURL = resolvedURL
        self.wasShortlinkResolved = wasShortlinkResolved
    }
}

/// Normalizes compound mobile Share Sheet payloads (such as Amazon, Etsy, eBay, Shop, Depop,
/// Target, and Safari shares) into a clean `Capture` ready for `ItemStore`.
public enum SharePayloadNormalizer: Sendable {
    private static let maximumTitleLength = 300
    private static let shareBoilerplatePrefixes = [
        "check out this item in my etsy shop",
        "check out this item on etsy",
        "look what i found on etsy",
        "check out this product",
        "check out this item",
        "take a look at this on ebay",
        "take a look at this",
        "i found this on amazon",
        "check this out",
        "shared from",
    ]

    /// Whether normalizing `payload` needs async network resolution for a retail shortlink.
    public static func hasRetailShortlink(in payload: SharePayload) -> Bool {
        guard let initialURL = extractedWebURL(from: payload)?.url else { return false }
        return ProductURLCanonicalizer.isRetailShortlink(initialURL)
    }

    /// Synchronously normalizes `payload` without making network calls.
    public static func normalize(_ payload: SharePayload) -> NormalizedShareCapture? {
        buildCapture(from: payload, resolvedOverride: nil, wasShortlinkResolved: false)
    }

    /// Normalizes `payload`, optionally resolving retail shortlinks (`a.co`, `amzn.to`, `etsy.me`,
    /// `ebay.us`) via `resolveShortlink` before canonicalization. Falls back cleanly to the
    /// original URL when shortlink resolution returns `nil`.
    public static func normalize(
        _ payload: SharePayload,
        resolveShortlink: (@Sendable (URL) async -> URL?)?
    ) async -> NormalizedShareCapture? {
        guard let resolveShortlink,
              let initialURL = extractedWebURL(from: payload)?.url,
              ProductURLCanonicalizer.isRetailShortlink(initialURL)
        else {
            return normalize(payload)
        }
        if let target = await resolveShortlink(initialURL),
           WebURL(target) != nil,
           target.user() == nil,
           target.password() == nil
        {
            let resolved = target != initialURL && !ProductURLCanonicalizer.isRetailShortlink(target)
            return buildCapture(from: payload, resolvedOverride: target, wasShortlinkResolved: resolved)
        }
        return buildCapture(from: payload, resolvedOverride: nil, wasShortlinkResolved: false)
    }

    private static func buildCapture(
        from payload: SharePayload,
        resolvedOverride: URL?,
        wasShortlinkResolved: Bool
    ) -> NormalizedShareCapture? {
        let sanitizedProduct = payload.product?.sanitized()
        let extracted = extractedWebURL(from: payload)
        let canonicalURL = (resolvedOverride ?? extracted?.url).map { ProductURLCanonicalizer.canonicalize($0, stripFragment: false) }
        let explicitTitle = collapsedTitle(payload.title)
        let inferredTitle = explicitTitle ?? cleanedProseTitle(from: payload.text, removing: extracted?.textRange)

        if let fileURL = payload.fileURL, (try? VerifiedPath.validate(fileURL)) != nil {
            let safeSourceURL = canonicalURL.map(DiscordAddress.sanitizingProvenanceURL)
            let capture = Capture(
                content: .file(fileURL.resolvedFilePathURL),
                sourceURL: safeSourceURL,
                title: inferredTitle,
                product: sanitizedProduct
            )
            return NormalizedShareCapture(
                capture: capture,
                resolvedURL: safeSourceURL,
                wasShortlinkResolved: wasShortlinkResolved
            )
        }

        if let image = payload.image,
           !image.data.isEmpty,
           ImageFormat.isImage(typeIdentifier: image.typeIdentifier)
        {
            let safePageURL = canonicalURL.map(DiscordAddress.sanitizingProvenanceURL)
            let capture = Capture(
                content: .image(image.data, typeIdentifier: image.typeIdentifier),
                title: inferredTitle,
                pageURL: safePageURL,
                product: sanitizedProduct
            )
            return NormalizedShareCapture(
                capture: capture,
                resolvedURL: safePageURL,
                wasShortlinkResolved: wasShortlinkResolved
            )
        }

        if let canonicalURL {
            if let discordMessage = DiscordAddress.message(from: canonicalURL) {
                let remainingProse = extractedProseBody(from: payload.text, removing: extracted?.textRange)
                if let remainingProse {
                    let capture = Capture(
                        content: .text(String(remainingProse.prefix(StoreCodec.maximumTextSize))),
                        sourceURL: discordMessage.canonicalURL,
                        title: inferredTitle,
                        pageURL: discordMessage.canonicalURL,
                        product: sanitizedProduct
                    )
                    return NormalizedShareCapture(
                        capture: capture,
                        resolvedURL: discordMessage.canonicalURL,
                        wasShortlinkResolved: wasShortlinkResolved
                    )
                }
                let capture = Capture(
                    content: .link(discordMessage.canonicalURL),
                    title: inferredTitle,
                    pageURL: discordMessage.canonicalURL,
                    product: sanitizedProduct
                )
                return NormalizedShareCapture(
                    capture: capture,
                    resolvedURL: discordMessage.canonicalURL,
                    wasShortlinkResolved: wasShortlinkResolved
                )
            }
            let capture = Capture(
                content: .link(canonicalURL),
                title: inferredTitle,
                product: sanitizedProduct
            )
            return NormalizedShareCapture(
                capture: capture,
                resolvedURL: canonicalURL,
                wasShortlinkResolved: wasShortlinkResolved
            )
        }

        if let rawText = payload.text?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawText.isEmpty
        {
            let capture = Capture(
                content: .text(String(rawText.prefix(StoreCodec.maximumTextSize))),
                title: explicitTitle,
                product: sanitizedProduct
            )
            return NormalizedShareCapture(capture: capture, resolvedURL: nil, wasShortlinkResolved: false)
        }

        return nil
    }

    /// Whether `payload` carries a bare Discord attachment or signed CDN URL (with no accompanying
    /// file or image bytes) that requires async local media download before saving.
    public static func hasDiscordAttachmentLink(in payload: SharePayload) -> Bool {
        guard payload.fileURL == nil, payload.image == nil else { return false }
        guard let url = extractedWebURL(from: payload)?.url else { return false }
        return DiscordAddress.attachment(from: url) != nil || DiscordAddress.containsSignedAttachmentToken(url)
    }

    private static func extractedProseBody(from rawText: String?, removing urlRange: Range<String.Index>?) -> String? {
        guard let rawText else { return nil }
        var body = rawText
        if let urlRange {
            body.removeSubrange(urlRange)
        }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func extractedWebURL(from payload: SharePayload) -> (url: URL, textRange: Range<String.Index>?)? {
        for candidate in payload.urls {
            if WebURL(candidate) != nil, candidate.user() == nil, candidate.password() == nil {
                let textMatch = payload.text.flatMap(firstWebURL(in:))
                return (candidate, textMatch?.range)
            }
        }
        if let text = payload.text, let match = firstWebURL(in: text) {
            return (match.url, match.range)
        }
        return nil
    }

    private static func firstWebURL(in text: String) -> (url: URL, range: Range<String.Index>)? {
        for match in text.matches(of: /https?:\/\/[^\s<>"{}|\\^`\[\]]+/.ignoresCase()) {
            var upper = match.range.upperBound
            let trailingPunctuation = CharacterSet(charactersIn: ".,!?;:)]}>\"'")
            while upper > match.range.lowerBound {
                let prev = text.index(before: upper)
                let slice = String(text[prev..<upper])
                if slice.unicodeScalars.allSatisfy(trailingPunctuation.contains) {
                    upper = prev
                } else {
                    break
                }
            }
            let raw = String(text[match.range.lowerBound..<upper])
            if let url = WebURL(string: raw, maximumByteLength: LinkFile.maximumURLByteLength, trimWhitespace: false)?.url,
               url.user() == nil,
               url.password() == nil
            {
                return (url, match.range.lowerBound..<upper)
            }
        }
        return nil
    }

    private static func cleanedProseTitle(from rawText: String?, removing urlRange: Range<String.Index>?) -> String? {
        guard var working = rawText, !working.isEmpty else { return nil }
        if let urlRange {
            working.removeSubrange(urlRange)
        }
        var collapsed = working
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }

        let lowered = collapsed.lowercased()
        for prefix in shareBoilerplatePrefixes where lowered.hasPrefix(prefix) {
            let afterPrefix = collapsed.index(collapsed.startIndex, offsetBy: prefix.count)
            if afterPrefix == collapsed.endIndex {
                collapsed = ""
            } else {
                let nextScalar = collapsed[afterPrefix].unicodeScalars.first
                if nextScalar == nil || CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":!-—–|")).contains(nextScalar!) {
                    collapsed = String(collapsed[afterPrefix...])
                }
            }
            break
        }

        let trailingTrimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":-—–|•"))
        let leadingTrimSet = trailingTrimSet.union(CharacterSet(charactersIn: "!"))
        collapsed = String(String.UnicodeScalarView(collapsed.unicodeScalars.drop(while: leadingTrimSet.contains)))
            .trimmingCharacters(in: trailingTrimSet)
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(maximumTitleLength))
    }

    private static func collapsedTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(maximumTitleLength))
    }
}
