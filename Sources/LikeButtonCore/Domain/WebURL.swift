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

    /// Lowercases a host name and removes a leading `"www."`.
    public static func normalizeSiteHost(_ host: String) -> String {
        self.host(host.lowercased(), withoutPrefixes: ["www."])
    }

    /// Removes the first matching prefix from a lowercased host name.
    public static func host(_ host: String, withoutPrefixes prefixes: [String]) -> String {
        for prefix in prefixes where host.hasPrefix(prefix) {
            return String(host.dropFirst(prefix.count))
        }
        return host
    }
}
