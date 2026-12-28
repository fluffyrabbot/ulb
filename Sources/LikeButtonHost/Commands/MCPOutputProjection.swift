// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

extension ModelContextServer {
    // MARK: - Untrusted Marker Neutralization

    /// What follows the `[` of a marker around web content, in any case, however a page
    /// writes it: any run of spaces of any kind between the words, and invisible format
    /// characters (zero-width spaces and joiners, byte order marks) anywhere, which a
    /// reader passes over. The backslashes are those this escaping puts in.
    private static let markerAfterBracket: String = {
        let invisible = #"\p{Cf}*"#
        let words = ["UNTRUSTED", "EXTRACTED", "WEB", "CONTENT"].map { word in
            word.map(String.init).joined(separator: invisible)
        }
        return #"[\\\p{Cf}]*/?"# + invisible + words.joined(separator: #"[\s\p{Z}\p{Cf}]+"#)
    }()
    // A regular expression is only read once made: matching never changes it.
    nonisolated(unsafe) private static let untrustedMarker = try! Regex(#"\["# + markerAfterBracket).ignoresCase()
    nonisolated(unsafe) private static let neutralizedMarker = try! Regex(#"\[\\"# + markerAfterBracket).ignoresCase()

    /// Escapes every marker in web text, so that text cannot close or open the block it is
    /// shown in: a backslash goes after the marker's `[`.
    static func neutralizeUntrustedMarkers(_ text: String) -> String {
        text.replacing(untrustedMarker) { match in "[\\" + text[match.range].dropFirst() }
    }

    /// The identifier a client sends back, without the backslash escaping put in it.
    static func restoreNeutralizedID(_ id: String) -> String {
        id.replacing(neutralizedMarker) { match in "[" + id[match.range].dropFirst(2) }
    }

    // MARK: - Redaction & Response Budgeting

    func redactIfNeeded(_ text: String, activePack: MCPContextPack?, count: inout Int) -> String {
        guard activePack?.redactSecretsAndPII == true else { return text }
        let result = MCPSecretRedactor.redact(text)
        count += result.redactionCount
        return result.text
    }

    func redactOptional(_ text: String?, activePack: MCPContextPack?, count: inout Int) -> String? {
        guard let text else { return nil }
        return redactIfNeeded(text, activePack: activePack, count: &count)
    }

    func redactDescription(_ raw: ItemDescription, activePack: MCPContextPack?, count: inout Int) -> ItemDescription {
        guard activePack?.redactSecretsAndPII == true else { return raw }
        var d = raw
        d.title = redactOptional(d.title, activePack: activePack, count: &count)
        d.pageTitle = redactOptional(d.pageTitle, activePack: activePack, count: &count)
        d.sourceURL = redactOptional(d.sourceURL, activePack: activePack, count: &count)
        d.pageURL = redactOptional(d.pageURL, activePack: activePack, count: &count)
        d.url = redactOptional(d.url, activePack: activePack, count: &count)
        d.text = redactOptional(d.text, activePack: activePack, count: &count)
        d.ocrText = redactOptional(d.ocrText, activePack: activePack, count: &count)
        d.extractedLinkText = redactOptional(d.extractedLinkText, activePack: activePack, count: &count)
        d.transcriptText = redactOptional(d.transcriptText, activePack: activePack, count: &count)
        if var product = d.product {
            product.price = redactOptional(product.price, activePack: activePack, count: &count)
            product.brand = redactOptional(product.brand, activePack: activePack, count: &count)
            product.merchant = redactOptional(product.merchant, activePack: activePack, count: &count)
            product.sku = redactOptional(product.sku, activePack: activePack, count: &count)
            product.availability = redactOptional(product.availability, activePack: activePack, count: &count)
            d.product = product
        }
        return d
    }

    /// Binary-searches the longest prefix of `elements` whose encoded JSON response fits within
    /// `maxChars` in O(log N) encodings instead of O(N) re-encodings.
    static func budgetList<List: Encodable, Element>(
        _ list: List,
        elements: [Element],
        maxChars: Int,
        rebuild: (List, [Element]) -> List
    ) -> List {
        guard !elements.isEmpty,
              let initial = try? encoder.encode(list),
              initial.count > maxChars
        else {
            return list
        }
        var low = 0
        var high = elements.count - 1
        var best = 0
        while low <= high {
            let mid = low + (high - low) / 2
            let candidate = rebuild(list, Array(elements.prefix(mid)))
            if let encoded = try? encoder.encode(candidate), encoded.count <= maxChars {
                best = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return rebuild(list, Array(elements.prefix(best)))
    }

    static func budgetItems(_ list: ItemList, maxChars: Int) -> ItemList {
        budgetList(list, elements: list.items, maxChars: maxChars) { base, prefix in
            var copy = base
            copy.items = prefix
            copy.isTruncated = true
            return copy
        }
    }

    static func budgetSessions(_ list: SessionList, maxChars: Int) -> SessionList {
        budgetList(list, elements: list.sessions, maxChars: maxChars) { base, prefix in
            var copy = base
            copy.sessions = prefix
            copy.isTruncated = true
            return copy
        }
    }

    static func budgetRelated(_ list: RelatedList, maxChars: Int) -> RelatedList {
        budgetList(list, elements: list.items, maxChars: maxChars) { base, prefix in
            var copy = base
            copy.items = prefix
            copy.count = prefix.count
            copy.isTruncated = true
            return copy
        }
    }

    // MARK: - Output Projection

    struct OutputProjection {
        /// Count the bytes that will appear in JSON, including base64 expansion.
        static let maximumInlineImageBytes = 16 * 1024 * 1024
        private var remainingImageBytes = maximumInlineImageBytes

        init() {}

        struct ArchiveText: Encodable {
            let rawValue: String

            init(_ rawValue: String) { self.rawValue = rawValue }

            func encode(to encoder: Encoder) throws {
                var value = encoder.singleValueContainer()
                try value.encode(neutralizeUntrustedMarkers(rawValue))
            }
        }

        struct Identifier: Encodable {
            let rawValue: String

            init(_ rawValue: String) { self.rawValue = rawValue }

            var projected: String { neutralizeUntrustedMarkers(rawValue) }

            func encode(to encoder: Encoder) throws {
                var value = encoder.singleValueContainer()
                try value.encode(projected)
            }
        }

        static func success(_ value: some Encodable, image: ToolContent? = nil) throws -> ToolResult {
            let data = try encoder.encode(value)
            var content = [ToolContent.text(String(decoding: data, as: UTF8.self))]
            if let image { content.append(image) }
            return ToolResult(content: content, structuredContent: EncodedValue(value: value), isError: nil)
        }

        static func failure(_ details: String) -> ToolResult {
            ToolResult(content: [.text(neutralizeUntrustedMarkers(details))], structuredContent: nil, isError: true)
        }

        mutating func image(at file: URL, size: Int, mediaType: String) -> (ToolContent?, String?) {
            let limit = min(maximumPictureSize, remainingImageBytes / 4 * 3)
            guard size <= limit else {
                return (nil, "The batch inline image budget is exhausted.")
            }
            guard let picture = try? VerifiedPath.data(file, limit: limit) else {
                return (nil, "The image file could not be read.")
            }
            let encoded = picture.base64EncodedString()
            remainingImageBytes -= encoded.utf8.count
            return (.image(data: encoded, mimeType: mediaType), nil)
        }

        static func itemDescription(_ value: ItemDescription, linkText: String? = nil, transcriptText: String? = nil) -> ItemDescription {
            var description = value
            description.id = Identifier(description.id).projected
            description.reaction.identifier = Identifier(description.reaction.identifier).projected
            description.reaction.title = neutralizeUntrustedMarkers(description.reaction.title)
            description.reaction.emoji = description.reaction.emoji.map(neutralizeUntrustedMarkers)
            if let file = description.file, neutralizeUntrustedMarkers(file) != file {
                description.file = nil
            }
            description.externalReaction = description.externalReaction.map(neutralizeUntrustedMarkers)
            description.applicationName = description.applicationName.map(neutralizeUntrustedMarkers)
            description.applicationIdentifier = description.applicationIdentifier.map(neutralizeUntrustedMarkers)
            description.title = description.title.map(neutralizeUntrustedMarkers)
            description.sourceURL = description.sourceURL.map(neutralizeUntrustedMarkers)
            description.pageURL = description.pageURL.map(neutralizeUntrustedMarkers)
            description.pageTitle = description.pageTitle.map(neutralizeUntrustedMarkers)
            description.site = description.site.map(neutralizeUntrustedMarkers)
            description.url = description.url.map(neutralizeUntrustedMarkers)
            description.text = description.text.map(neutralizeUntrustedMarkers)
            description.ocrText = description.ocrText.map(neutralizeUntrustedMarkers)
            if var product = description.product {
                product.price = product.price.map(neutralizeUntrustedMarkers)
                product.currency = product.currency.map(neutralizeUntrustedMarkers)
                product.brand = product.brand.map(neutralizeUntrustedMarkers)
                product.merchant = product.merchant.map(neutralizeUntrustedMarkers)
                product.sku = product.sku.map(neutralizeUntrustedMarkers)
                product.availability = product.availability.map(neutralizeUntrustedMarkers)
                description.product = product
            }
            if let link = delimitedExtractedLinkText(linkText) {
                description.extractedLinkText = link.text
                description.isLinkTextShortened = link.isShortened ? true : nil
            }
            if let transcript = delimitedExtractedLinkText(transcriptText) {
                description.transcriptText = transcript.text
                description.isTranscriptShortened = transcript.isShortened ? true : nil
            }
            return description
        }

        static func delimitedExtractedLinkText(_ raw: String?) -> (text: String, isShortened: Bool)? {
            guard let raw, !raw.isEmpty else { return nil }
            let neutralized = neutralizeUntrustedMarkers(raw)
            let maxBodyChars = max(0, extractedLinkTextLimit - untrustedWebContentOpeningMarker.count - untrustedWebContentClosingMarker.count)
            let maxBodyBytes = max(0, extractedLinkTextLimit - untrustedWebContentOpeningMarker.utf8.count - untrustedWebContentClosingMarker.utf8.count)
            var body = neutralized
            var isShortened = false
            if body.count > maxBodyChars {
                body = String(body.prefix(maxBodyChars))
                isShortened = true
            }
            if body.utf8.count > maxBodyBytes {
                isShortened = true
                let utf8 = body.utf8
                var cut = utf8.index(utf8.startIndex, offsetBy: maxBodyBytes)
                while cut > utf8.startIndex, cut.samePosition(in: body) == nil {
                    cut = utf8.index(before: cut)
                }
                body = String(body[..<cut])
            }
            return (untrustedWebContentOpeningMarker + body + untrustedWebContentClosingMarker, isShortened)
        }
    }
}
