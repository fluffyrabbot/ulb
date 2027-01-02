// SPDX-License-Identifier: MIT

import Foundation

/// Cross-folder deduplicator checking external `(ExternalReaction, Subject.key)` records
/// across all reaction folders plus canonicalized bookmark URLs stripped of tracking parameters.
public struct ImportDeduplicator: Sendable {
    private static let trackingQueryNames: Set<String> = [
        "fbclid", "gclid", "dclid", "mc_cid", "mc_eid", "ref_src", "ref_url", "igshid",
    ]

    private var seenExternalKeys: [ExternalReaction: Set<String>] = [:]
    private var seenBlueskyRkeys: [ExternalReaction: Set<String>] = [:]
    private var seenCanonicalURLs: Set<String> = []
    private var seenDeduplicationKeys: Set<String> = []

    public init(store: ItemStore) throws {
        for item in try store.items() {
            if let recorded = ExternalReaction.recordedSubject(of: item) {
                recordExternal(recorded.reaction, key: recorded.subject.key)
            }
            recordURLs(from: item)
        }
    }

    private mutating func recordExternal(_ reaction: ExternalReaction, key: String) {
        seenExternalKeys[reaction, default: []].insert(key)
        if reaction.site == .bluesky, let rkey = Self.blueskyRkey(of: key) {
            seenBlueskyRkeys[reaction, default: []].insert(rkey)
        }
    }

    private static func blueskyRkey(of key: String) -> String? {
        guard let slash = key.lastIndex(of: "/") else { return nil }
        let suffix = key[key.index(after: slash)...]
        return suffix.isEmpty ? nil : String(suffix)
    }

    private mutating func recordURLs(from item: Item) {
        if case .link(let url) = item.payload {
            record(url: url)
        }
        if let pageURL = item.provenance.pageURL {
            record(url: pageURL)
        }
        if let sourceURL = item.provenance.sourceURL {
            record(url: sourceURL)
        }
    }

    private mutating func record(url: URL) {
        seenCanonicalURLs.insert(Self.canonicalURLString(for: url))
        if let message = DiscordAddress.message(from: url) {
            seenDeduplicationKeys.insert("discord:\(message.subjectKey)")
        }
    }

    public func isDuplicate(_ entry: ImportedEntry) -> Bool {
        if let external = entry.external {
            guard let keys = seenExternalKeys[external.reaction] else { return false }
            if keys.contains(external.subject.key) { return true }
            if external.reaction.site == .bluesky,
               let rkey = Self.blueskyRkey(of: external.subject.key),
               seenBlueskyRkeys[external.reaction]?.contains(rkey) == true
            {
                return true
            }
            return false
        }
        if let key = entry.deduplicationKey, seenDeduplicationKeys.contains(key) {
            return true
        }
        if let pageURL = entry.pageURL {
            if seenCanonicalURLs.contains(Self.canonicalURLString(for: pageURL)) {
                return true
            }
            if let message = DiscordAddress.message(from: pageURL),
               seenDeduplicationKeys.contains("discord:\(message.subjectKey)")
            {
                return true
            }
        }
        if let canonicalURL = entry.canonicalURL {
            return seenCanonicalURLs.contains(canonicalURL)
        }
        return false
    }

    public mutating func markImported(_ entry: ImportedEntry) {
        if let external = entry.external {
            recordExternal(external.reaction, key: external.subject.key)
        } else {
            if let key = entry.deduplicationKey {
                seenDeduplicationKeys.insert(key)
            }
            if let pageURL = entry.pageURL {
                record(url: pageURL)
            }
            if let url = entry.url {
                record(url: url)
            }
        }
    }

    /// Canonicalizes HTTP(S) URLs for deduplication: normalizes Discord message hosts, lowercases
    /// scheme & host, strips leading `www.`, removes tracking query parameters (`utm_*`, `fbclid`,
    /// etc.), sorts remaining query items, and removes trailing slashes on non-root paths.
    public static func canonicalURLString(for url: URL) -> String {
        if let message = DiscordAddress.message(from: url) {
            return message.canonicalURL.absoluteString
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              var host = components.host?.lowercased(),
              !host.isEmpty
        else {
            return url.absoluteString
        }
        if host.hasPrefix("www."), host.count > 4 {
            host = String(host.dropFirst(4))
        }
        components.scheme = scheme
        components.host = host
        if components.path.count > 1 && components.path.hasSuffix("/") {
            components.path = String(components.path.dropLast())
        }
        if let queryItems = components.queryItems {
            let filtered = queryItems.filter { item in
                let name = item.name.lowercased()
                return !name.hasPrefix("utm_") && !name.hasPrefix("ga_") && !trackingQueryNames.contains(name)
            }
            .sorted { ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "") }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        if let fragment = components.percentEncodedFragment, ProductURLCanonicalizer.isHashRoute(fragment) {
            components.percentEncodedFragment = ProductURLCanonicalizer.canonicalizeHashRouteFragment(
                fragment,
                sortQueryItems: true,
                extraTrackingNames: trackingQueryNames
            )
        } else {
            components.percentEncodedFragment = nil
        }
        return components.string ?? url.absoluteString
    }
}
