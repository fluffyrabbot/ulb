// SPDX-License-Identifier: MIT

import Foundation

/// A validated `http` or `https` web address with a non-empty host.
public struct WebURL: Hashable, Codable, Sendable, CustomStringConvertible {
    public let url: URL
    public let scheme: String
    public let host: String

    /// The lowercased host without a leading `"www."`.
    public var normalizedSite: String {
        Self.normalizeSiteHost(host)
    }

    public var description: String {
        url.absoluteString
    }

    public init?(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host()?.lowercased(), !host.isEmpty
        else { return nil }
        self.url = url
        self.scheme = scheme
        self.host = host
    }

    public init?(string: String, maximumByteLength: Int? = nil, trimWhitespace: Bool = false) {
        let candidate = trimWhitespace ? string.trimmingCharacters(in: .whitespacesAndNewlines) : string
        guard candidate.rangeOfCharacter(from: .controlCharacters) == nil, !candidate.isEmpty else { return nil }
        if trimWhitespace, candidate.contains(where: \.isWhitespace) { return nil }
        if let maximumByteLength, candidate.utf8.count > maximumByteLength { return nil }
        guard let url = URL(string: candidate) else { return nil }
        self.init(url)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = Self(string: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected an http or https URL with a host.")
        }
        self = parsed
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(url.absoluteString)
    }

    /// Lowercases a host name, removes trailing DNS root dots, and removes a leading `"www."`.
    public static func normalizeSiteHost(_ host: String) -> String {
        var lower = host.lowercased()
        while lower.hasSuffix(".") { lower.removeLast() }
        return self.host(lower, withoutPrefixes: ["www."])
    }

    /// Resolves common host aliases (such as `twitter.com` → `x.com`, `youtu.be` → `youtube.com`,
    /// `old.reddit.com` / `redd.it` → `reddit.com`, country Pinterest domains → `pinterest.com`,
    /// and `discordapp.com` → `discord.com`) to a single canonical site host for CLI filters and grouping.
    public static func canonicalSiteHost(_ rawHost: String) -> String {
        let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateHost: String
        if let parsed = URL(string: trimmed)?.host(), !parsed.isEmpty {
            candidateHost = parsed
        } else {
            candidateHost = trimmed
        }
        let normalized = normalizeSiteHost(candidateHost)
        let strippedMobile = host(normalized, withoutPrefixes: ["mobile.", "m."])
        switch strippedMobile {
        case "twitter.com", "x.com":
            return "x.com"
        case "youtu.be", "youtube.com", "music.youtube.com", "youtube-nocookie.com":
            return "youtube.com"
        case "redd.it", "reddit.com", "old.reddit.com", "new.reddit.com", "np.reddit.com", "sh.reddit.com":
            return "reddit.com"
        case "discordapp.com", "discord.com":
            return "discord.com"
        case "facebook.com", "mbasic.facebook.com":
            return "facebook.com"
        case "instagram.com":
            return "instagram.com"
        case "tiktok.com", "vm.tiktok.com":
            return "tiktok.com"
        default:
            var labels = strippedMobile.split(separator: ".").map(String.init)
            if labels.count >= 2, labels[0] == "pinterest" {
                labels.removeFirst()
                if ExternalSiteDescriptor.endingsOfPinterest.contains(labels.joined(separator: ".")) {
                    return "pinterest.com"
                }
            }
            return normalized
        }
    }

    /// Removes the first matching prefix from a lowercased host name.
    public static func host(_ host: String, withoutPrefixes prefixes: [String]) -> String {
        for prefix in prefixes where host.hasPrefix(prefix) {
            return String(host.dropFirst(prefix.count))
        }
        return host
    }
}
