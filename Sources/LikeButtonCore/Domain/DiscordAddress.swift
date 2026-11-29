// SPDX-License-Identifier: MIT

import Foundation

/// A canonical Discord message permalink (`https://discord.com/channels/<guild_or_@me>/<channel>/<message>`).
public struct DiscordMessage: Sendable, Equatable, Hashable {
    /// Guild snowflake or `"@me"` for Direct Message channels.
    public let guildIdentifier: String
    /// Channel snowflake (17–20 ASCII digits).
    public let channelIdentifier: String
    /// Message snowflake (17–20 ASCII digits).
    public let messageIdentifier: String
    /// Canonical normalized permalink on `https://discord.com`.
    public let canonicalURL: URL

    public var isDirectMessage: Bool {
        guildIdentifier == "@me"
    }

    /// Stable external-reaction subject key (`<channel>/<message>`).
    public var subjectKey: String {
        "\(channelIdentifier)/\(messageIdentifier)"
    }

    /// External-reaction subject backed by `canonicalURL` and `subjectKey`.
    public var subject: ExternalReaction.Subject {
        ExternalReaction.Subject(address: canonicalURL, key: subjectKey)
    }
}

/// A Discord attachment URL (`cdn.discordapp.com` or `media.discordapp.net`) separating
/// memory-only signed fetch candidates from stripped durable provenance.
public struct DiscordAttachment: Sendable, Equatable {
    /// Exact URL issued by Discord (memory-only; retains `ex`, `is`, `hm` and unknown query fields).
    public let issuedURL: URL
    public let channelIdentifier: String
    public let attachmentIdentifier: String
    public let fileName: String
    /// Parsed expiry instant from the hex Unix timestamp in `ex`, if present and valid.
    public let expiryDate: Date?
    /// Whether `issuedURL` carries any Discord signed-CDN query token (`ex`, `is`, or `hm`).
    public let hasSignedToken: Bool
    /// Ordered memory-only fetch candidates: optional full-resolution `cdn.discordapp.com` rewrite
    /// first when issued on `media.discordapp.net`, followed by the exact `issuedURL`.
    public let fetchCandidates: [URL]
    /// Stripped canonical attachment URL suitable strictly for provenance metadata, never as a
    /// clickable shortcut target or retry queue payload.
    public let durableSourceURL: URL

    public func isExpired(at now: Date = Date()) -> Bool {
        guard let expiryDate else { return false }
        return expiryDate <= now
    }
}

/// A validated Discord custom emoji CDN asset (`https://cdn.discordapp.com/emojis/<id>.<ext>`).
public struct DiscordCustomEmoji: Sendable, Equatable, Hashable {
    public let identifier: String
    public let fileExtension: String
    public let canonicalURL: URL
    /// Bounded 128px rendition fetch URL (`?size=128`).
    public let fetchURL: URL
}

/// Parses and sanitizes Discord message permalinks, signed attachment CDN URLs, and custom emoji URLs.
public enum DiscordAddress: Sendable {
    private static let messageHosts: Set<String> = [
        "discord.com",
        "ptb.discord.com",
        "canary.discord.com",
        "discordapp.com",
    ]
    private static let attachmentHosts: Set<String> = [
        "cdn.discordapp.com",
        "media.discordapp.net",
    ]
    private static let signedQueryNames: Set<String> = ["ex", "is", "hm"]
    private static let proxyResizeQueryNames: Set<String> = ["width", "height", "format", "quality"]
    private static let customEmojiExtensions: Set<String> = ["png", "webp", "gif"]

    /// Whether `value` is a valid Discord decimal snowflake (17–20 ASCII digits).
    public static func isValidSnowflake(_ value: String) -> Bool {
        (17...20).contains(value.count) && value.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Whether `url` points to a Discord Direct Message view or message (`discord.com/channels/@me/...`).
    public static func isDirectMessageURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let rawHost = components.host?.lowercased()
        else { return false }
        let normalizedHost = WebURL.host(rawHost, withoutPrefixes: ["www."])
        guard messageHosts.contains(normalizedHost) else { return false }
        let parts = components.path.split(separator: "/").map(String.init)
        return parts.count >= 2 && parts[0] == "channels" && parts[1] == "@me"
    }

    /// Parses a Discord message permalink into its canonical representation.
    public static func message(from url: URL) -> DiscordMessage? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              let rawHost = components.host?.lowercased()
        else { return nil }
        let normalizedHost = WebURL.host(rawHost, withoutPrefixes: ["www."])
        guard messageHosts.contains(normalizedHost) else { return nil }

        let parts = components.path.split(separator: "/").map(String.init)
        guard parts.count == 4, parts[0] == "channels" else { return nil }
        let guild = parts[1]
        let channel = parts[2]
        let message = parts[3]
        guard (guild == "@me" || isValidSnowflake(guild)),
              isValidSnowflake(channel),
              isValidSnowflake(message),
              let canonical = URL(string: "https://discord.com/channels/\(guild)/\(channel)/\(message)")
        else { return nil }

        return DiscordMessage(
            guildIdentifier: guild,
            channelIdentifier: channel,
            messageIdentifier: message,
            canonicalURL: canonical
        )
    }

    /// Parses a Discord attachment CDN URL (`cdn.discordapp.com/attachments/...` or
    /// `media.discordapp.net/attachments/...`).
    public static func attachment(from url: URL) -> DiscordAttachment? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              let host = components.host?.lowercased(),
              attachmentHosts.contains(host)
        else { return nil }

        let parts = components.path.split(separator: "/").map(String.init)
        guard parts.count == 4,
              parts[0] == "attachments",
              isValidSnowflake(parts[1]),
              isValidSnowflake(parts[2]),
              !parts[3].isEmpty,
              parts[3] != ".",
              parts[3] != ".."
        else { return nil }

        let queryItems = components.percentEncodedQueryItems ?? []
        let hasSignedToken = queryItems.contains { signedQueryNames.contains($0.name.lowercased()) }
        let expiryDate = parseExpiryDate(from: queryItems)

        var fetchCandidates: [URL] = []
        if host == "media.discordapp.net" {
            var fullRes = URLComponents()
            fullRes.scheme = "https"
            fullRes.host = "cdn.discordapp.com"
            fullRes.percentEncodedPath = components.percentEncodedPath
            let nonResize = queryItems.filter { !proxyResizeQueryNames.contains($0.name.lowercased()) }
            fullRes.percentEncodedQueryItems = nonResize.isEmpty ? nil : nonResize
            if let synthesized = fullRes.url, synthesized != url {
                fetchCandidates.append(synthesized)
            }
        }
        fetchCandidates.append(url)

        var durable = URLComponents()
        durable.scheme = "https"
        durable.host = "cdn.discordapp.com"
        durable.percentEncodedPath = components.percentEncodedPath
        let stripped = queryItems.filter { item in
            let lower = item.name.lowercased()
            return !signedQueryNames.contains(lower) && !proxyResizeQueryNames.contains(lower)
        }
        durable.percentEncodedQueryItems = stripped.isEmpty ? nil : stripped
        guard let durableSourceURL = durable.url else { return nil }

        return DiscordAttachment(
            issuedURL: url,
            channelIdentifier: parts[1],
            attachmentIdentifier: parts[2],
            fileName: parts[3],
            expiryDate: expiryDate,
            hasSignedToken: hasSignedToken,
            fetchCandidates: fetchCandidates,
            durableSourceURL: durableSourceURL
        )
    }

    /// Parses a Discord custom emoji CDN URL (`https://cdn.discordapp.com/emojis/<id>.<ext>`).
    public static func customEmoji(from url: URL) -> DiscordCustomEmoji? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.host?.lowercased() == "cdn.discordapp.com"
        else { return nil }

        let parts = components.path.split(separator: "/").map(String.init)
        guard parts.count == 2, parts[0] == "emojis" else { return nil }
        let file = parts[1]
        guard let dot = file.lastIndex(of: ".") else { return nil }
        let identifier = String(file[..<dot])
        let ext = String(file[file.index(after: dot)...]).lowercased()
        guard isValidSnowflake(identifier),
              customEmojiExtensions.contains(ext),
              let canonical = URL(string: "https://cdn.discordapp.com/emojis/\(identifier).\(ext)"),
              let fetchURL = URL(string: "https://cdn.discordapp.com/emojis/\(identifier).\(ext)?size=128")
        else { return nil }

        return DiscordCustomEmoji(
            identifier: identifier,
            fileExtension: ext,
            canonicalURL: canonical,
            fetchURL: fetchURL
        )
    }

    /// Whether `url` is a Discord CDN/app URL carrying signed attachment query parameters (`ex`, `is`, or `hm`).
    public static func containsSignedAttachmentToken(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased(),
              isDiscordDomain(host),
              let queryItems = components.percentEncodedQueryItems
        else { return false }
        return queryItems.contains { signedQueryNames.contains($0.name.lowercased()) }
    }

    /// Strips ephemeral Discord CDN signature (`ex`, `is`, `hm`) and proxy resize parameters from
    /// Discord URLs before persisting them as provenance metadata. Non-Discord URLs pass through unchanged.
    public static func sanitizingProvenanceURL(_ url: URL) -> URL {
        if let attachment = attachment(from: url) {
            return attachment.durableSourceURL
        }
        if let message = message(from: url) {
            return message.canonicalURL
        }
        if containsSignedAttachmentToken(url),
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        {
            let filtered = (components.percentEncodedQueryItems ?? []).filter { item in
                let lower = item.name.lowercased()
                return !signedQueryNames.contains(lower) && !proxyResizeQueryNames.contains(lower)
            }
            components.percentEncodedQueryItems = filtered.isEmpty ? nil : filtered
            components.fragment = nil
            return components.url ?? url
        }
        return url
    }

    private static func isDiscordDomain(_ host: String) -> Bool {
        host == "discord.com"
            || host.hasSuffix(".discord.com")
            || host == "discordapp.com"
            || host.hasSuffix(".discordapp.com")
            || host == "discordapp.net"
            || host.hasSuffix(".discordapp.net")
    }

    private static func parseExpiryDate(from queryItems: [URLQueryItem]) -> Date? {
        guard let raw = queryItems.last(where: { $0.name.lowercased() == "ex" })?.value,
              !raw.isEmpty,
              raw.count <= 16,
              raw.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let seconds = UInt64(raw, radix: 16),
              seconds > 0,
              seconds <= UInt64(Int64.max / 1000)
        else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}
