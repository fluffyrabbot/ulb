// SPDX-License-Identifier: MIT

import Foundation

/// Formatted Discord Markdown digest for a visible saving sitting or item selection.
public struct DiscordSittingDigest: Sendable, Equatable {
    /// Deterministic Discord-sized message chunks, each bounded to `maximumPartLength` characters.
    public let parts: [String]
    /// Exact number of items included in this digest.
    public let itemCount: Int
    /// Whether any included item originates from a Discord Direct Message (`discord.com/channels/@me/...`).
    public let containsDirectMessageItem: Bool

    public init(parts: [String], itemCount: Int, containsDirectMessageItem: Bool) {
        self.parts = parts
        self.itemCount = itemCount
        self.containsDirectMessageItem = containsDirectMessageItem
    }

    public var isEmpty: Bool { parts.isEmpty }
}

/// Formats an exact visible list of `Item` values into Discord-ready Markdown chunks with
/// angle-bracketed URLs (`<url>`), credential/local-path redaction, product metadata, and
/// clipboard mention neutralization (`@everyone`, `@here`, `<@...>`).
public enum SessionDigestFormatter: Sendable {
    public enum DeliveryTarget: Sendable, Equatable {
        /// Clipboard copy where pasted text cannot carry `allowed_mentions`, so mention tokens
        /// inside untrusted titles/labels are neutralized with a zero-width space.
        case clipboard
        /// Webhook delivery where `"allowed_mentions": { "parse": [] }` enforces suppression on the wire.
        case webhook
    }

    /// Default per-message character budget leaving clean headroom under Discord's 2,000-char cap.
    public static let defaultMaximumPartLength = 1_900
    private static let maximumTitleLength = 140
    private static let zeroWidthSpace = "\u{200B}"

    /// Formats `items` (in the exact order supplied by the caller) into one or more Discord chunks.
    public static func format(
        items: [Item],
        heading: String? = nil,
        reactionsByID: [ReactionID: Reaction] = [:],
        target: DeliveryTarget = .clipboard,
        maximumPartLength: Int = defaultMaximumPartLength
    ) -> DiscordSittingDigest {
        guard !items.isEmpty else {
            return DiscordSittingDigest(parts: [], itemCount: 0, containsDirectMessageItem: false)
        }
        let budget = max(200, maximumPartLength)
        let containsDM = items.contains(where: isDirectMessageItem)
        let topReactions = topReactionSummary(for: items, reactionsByID: reactionsByID)
        let baseHeading = formattedBaseHeading(
            heading: heading,
            itemCount: items.count,
            topReactions: topReactions,
            target: target
        )
        let bulletLines = items.map { bulletLine(for: $0, target: target) }

        let singleCandidate = ([baseHeading] + bulletLines).joined(separator: "\n")
        if singleCandidate.count <= budget {
            return DiscordSittingDigest(
                parts: [singleCandidate],
                itemCount: items.count,
                containsDirectMessageItem: containsDM
            )
        }

        // Split into multiple parts, reserving headroom for the `(Part i/N)` suffix.
        let estimatedPartHeaderAllowance = 16
        var rawBuckets: [[String]] = []
        var currentLines: [String] = []
        var currentLength = baseHeading.count + estimatedPartHeaderAllowance

        for line in bulletLines {
            let maxLineLength = max(40, budget - baseHeading.count - estimatedPartHeaderAllowance - 1)
            let boundedLine = truncate(line, to: maxLineLength)
            if !currentLines.isEmpty && currentLength + 1 + boundedLine.count > budget {
                rawBuckets.append(currentLines)
                currentLines = [boundedLine]
                currentLength = baseHeading.count + estimatedPartHeaderAllowance + 1 + boundedLine.count
            } else {
                currentLines.append(boundedLine)
                currentLength += 1 + boundedLine.count
            }
        }
        if !currentLines.isEmpty {
            rawBuckets.append(currentLines)
        }

        let totalParts = rawBuckets.count
        let parts: [String] = rawBuckets.enumerated().map { index, lines in
            let partHeading = "\(baseHeading) (Part \(index + 1)/\(totalParts))"
            let combined = ([partHeading] + lines).joined(separator: "\n")
            return combined.count <= budget ? combined : truncate(combined, to: budget)
        }

        return DiscordSittingDigest(
            parts: parts,
            itemCount: items.count,
            containsDirectMessageItem: containsDM
        )
    }

    /// Neutralizes Discord mention syntax (`@everyone`, `@here`, `<@...>`, `<@&...>`) inside
    /// untrusted text intended for manual clipboard paste by inserting a zero-width space after `@`.
    public static func neutralizeDiscordMentions(in text: String) -> String {
        guard text.contains("@") else { return text }
        var output = ""
        output.reserveCapacity(text.count + 8)
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            let ch = characters[index]
            if ch == "@" {
                let prevIsAngle = index > 0 && characters[index - 1] == "<"
                let isMassMention: Bool
                if prevIsAngle {
                    isMassMention = false
                } else {
                    let probeEnd = min(index + 9, characters.count)
                    let probe = String(characters[index..<probeEnd]).lowercased()
                    isMassMention = probe == "@everyone" || probe.hasPrefix("@here")
                }
                if prevIsAngle || isMassMention {
                    output.append("@")
                    output.append(zeroWidthSpace)
                    index += 1
                    continue
                }
            }
            output.append(ch)
            index += 1
        }
        return output
    }

    /// Returns a safe, credential-free, non-local outbound web URL for `item`, or `nil` when
    /// `item` is local-only or carries only private/signed/credential-bearing URLs.
    public static func safeOutboundURL(for item: Item) -> URL? {
        var candidates: [URL] = []
        if case .link(let url) = item.payload {
            candidates.append(url)
        }
        if let pageURL = item.provenance.pageURL {
            candidates.append(pageURL)
        }
        if let sourceURL = item.provenance.sourceURL {
            candidates.append(sourceURL)
        }
        for candidate in candidates {
            if let safe = sanitizeOutboundURL(candidate) {
                return safe
            }
        }
        return nil
    }

    /// Validates that `url` is an `http`/`https` web URL carrying no userinfo, no Discord webhook
    /// secret path, and no signed Discord CDN attachment token (`ex`/`is`/`hm`).
    public static func sanitizeOutboundURL(_ url: URL) -> URL? {
        guard WebURL(url) != nil,
              url.user() == nil,
              url.password() == nil,
              !DiscordAddress.containsSignedAttachmentToken(url),
              !isDiscordWebhookURL(url)
        else { return nil }
        return DiscordAddress.sanitizingProvenanceURL(url)
    }

    /// Whether `url` points to a Discord webhook endpoint (which embeds a bearer token in its path).
    public static func isDiscordWebhookURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased()
        else { return false }
        let isDiscordHost = host == "discord.com"
            || host.hasSuffix(".discord.com")
            || host == "discordapp.com"
            || host.hasSuffix(".discordapp.com")
        guard isDiscordHost else { return false }
        let parts = components.path.split(separator: "/").map { $0.lowercased() }
        return parts.contains("webhooks")
    }

    // MARK: - Private Formatting Helpers

    private static func isDirectMessageItem(_ item: Item) -> Bool {
        let urls = [item.provenance.pageURL, item.provenance.sourceURL].compactMap { $0 }
        if case .link(let url) = item.payload, DiscordAddress.message(from: url)?.isDirectMessage == true {
            return true
        }
        return urls.contains { DiscordAddress.message(from: $0)?.isDirectMessage == true }
    }

    private static func topReactionSummary(for items: [Item], reactionsByID: [ReactionID: Reaction]) -> String? {
        var counts: [ReactionID: Int] = [:]
        var firstSeenOrder: [ReactionID: Int] = [:]
        for (index, item) in items.enumerated() {
            counts[item.reactionIdentifier, default: 0] += 1
            if firstSeenOrder[item.reactionIdentifier] == nil {
                firstSeenOrder[item.reactionIdentifier] = index
            }
        }
        let sorted = counts.keys.sorted { lhs, rhs in
            let lc = counts[lhs] ?? 0
            let rc = counts[rhs] ?? 0
            if lc != rc { return lc > rc }
            return (firstSeenOrder[lhs] ?? 0) < (firstSeenOrder[rhs] ?? 0)
        }
        let labels: [String] = sorted.prefix(3).compactMap { id in
            guard let reaction = reactionsByID[id] else { return nil }
            if let emoji = reaction.emoji, !emoji.isEmpty {
                return "\(emoji) \(reaction.title)"
            }
            return reaction.title
        }
        return labels.isEmpty ? nil : labels.joined(separator: ", ")
    }

    private static func formattedBaseHeading(
        heading: String?,
        itemCount: Int,
        topReactions: String?,
        target: DeliveryTarget
    ) -> String {
        let countLabel = itemCount == 1 ? "1 item" : "\(itemCount) items"
        let cleanHeading = heading.map(collapseSingleLine).flatMap { $0.isEmpty ? nil : $0 }
        let prefix = if let cleanHeading {
            "**Saved sitting — \(cleanHeading) (\(countLabel))**"
        } else {
            "**Saved items (\(countLabel))**"
        }
        let raw = if let topReactions {
            "\(prefix) · \(topReactions)"
        } else {
            prefix
        }
        return target == .clipboard ? neutralizeDiscordMentions(in: raw) : raw
    }

    private static func bulletLine(for item: Item, target: DeliveryTarget) -> String {
        let rawTitle = itemTitle(for: item)
        let safeTitle = target == .clipboard ? neutralizeDiscordMentions(in: rawTitle) : rawTitle
        let productSegment = formattedProduct(item.provenance.product, target: target)
        let urlSegment = safeOutboundURL(for: item).map { "<\($0.absoluteString)>" }

        var parts = [safeTitle]
        if let productSegment { parts.append(productSegment) }
        if let urlSegment { parts.append(urlSegment) }
        return "- \(parts.joined(separator: " — "))"
    }

    private static func itemTitle(for item: Item) -> String {
        if let title = item.provenance.title.map(collapseSingleLine), !title.isEmpty {
            return truncate(title, to: maximumTitleLength)
        }
        if let pageTitle = item.provenance.pageTitle.map(collapseSingleLine), !pageTitle.isEmpty {
            return truncate(pageTitle, to: maximumTitleLength)
        }
        switch item.payload {
        case .text(let text):
            let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
            let collapsed = collapseSingleLine(firstLine)
            if !collapsed.isEmpty { return truncate(collapsed, to: maximumTitleLength) }
        case .image(let fileName), .file(let fileName):
            let stem = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
            let stripped = stripLeadingTimestampPrefix(from: stem)
            let collapsed = collapseSingleLine(stripped)
            if !collapsed.isEmpty { return truncate(collapsed, to: maximumTitleLength) }
        case .link(let url):
            if let host = url.host(percentEncoded: false), !host.isEmpty {
                return host
            }
        }
        return "Saved item"
    }

    private static func formattedProduct(_ product: ProductSnapshot?, target: DeliveryTarget) -> String? {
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
        if let merchant = product.merchant, !merchant.isEmpty, merchant.caseInsensitiveCompare(product.brand ?? "") != .orderedSame {
            segments.append(merchant)
        }
        guard !segments.isEmpty else { return nil }
        let joined = segments.joined(separator: " · ")
        return target == .clipboard ? neutralizeDiscordMentions(in: joined) : joined
    }

    private static func collapseSingleLine(_ raw: String) -> String {
        raw.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func stripLeadingTimestampPrefix(from stem: String) -> String {
        // Store filenames start with "YYYY-MM-DD HH.MM " (or legacy/test "YYYY-MM-DD HH-MM-SS ").
        let pattern = /^\d{4}-\d{2}-\d{2} \d{2}(?:-\d{2}-\d{2}|\.\d{2})\s+/
        if let match = stem.firstMatch(of: pattern) {
            let remainder = String(stem[match.range.upperBound...])
            return remainder.isEmpty ? stem : remainder
        }
        return stem
    }

    private static func truncate(_ text: String, to limit: Int) -> String {
        guard text.count > limit, limit > 1 else { return text }
        return String(text.prefix(limit - 1)) + "…"
    }
}
