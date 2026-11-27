// SPDX-License-Identifier: MIT

import Foundation

/// Cross-folder deduplicator checking external `(ExternalReaction, Subject.key)` records
/// across all reaction folders plus canonicalized bookmark URLs stripped of tracking parameters.
public struct ImportDeduplicator: Sendable {
    private static let trackingQueryNames: Set<String> = [
        "fbclid", "gclid", "dclid", "mc_cid", "mc_eid", "ref_src", "ref_url", "igshid",
    ]

    private var seenExternalKeys: [ExternalReaction: Set<String>] = [:]
    private var seenCanonicalURLs: Set<String> = []

    public init(store: ItemStore) throws {
        for item in try store.items() {
            if let recorded = ExternalReaction.recordedSubject(of: item) {
                seenExternalKeys[recorded.reaction, default: []].insert(recorded.subject.key)
            }
            recordURLs(from: item)
        }
    }

    private mutating func recordURLs(from item: Item) {
        if case .link(let url) = item.payload {
            seenCanonicalURLs.insert(Self.canonicalURLString(for: url))
        }
        if let pageURL = item.provenance.pageURL {
            seenCanonicalURLs.insert(Self.canonicalURLString(for: pageURL))
        }
        if let sourceURL = item.provenance.sourceURL {
            seenCanonicalURLs.insert(Self.canonicalURLString(for: sourceURL))
        }
    }

    public func isDuplicate(_ entry: ImportedEntry) -> Bool {
        if let external = entry.external {
            guard let keys = seenExternalKeys[external.reaction] else { return false }
            if keys.contains(external.subject.key) { return true }
            if external.reaction.site == .bluesky {
                return keys.contains { external.reaction.matchesSubjectKey($0, external.subject.key) }
            }
            return false
        }
        return seenCanonicalURLs.contains(entry.canonicalURL)
    }

    public mutating func markImported(_ entry: ImportedEntry) {
        if let external = entry.external {
            seenExternalKeys[external.reaction, default: []].insert(external.subject.key)
        } else {
            seenCanonicalURLs.insert(entry.canonicalURL)
        }
    }

    /// Canonicalizes HTTP(S) URLs for deduplication: lowercases scheme & host, strips leading `www.`,
    /// removes tracking query parameters (`utm_*`, `fbclid`, etc.), sorts remaining query items,
    /// and removes trailing slashes on non-root paths.
    public static func canonicalURLString(for url: URL) -> String {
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
                return !name.hasPrefix("utm_") && !trackingQueryNames.contains(name)
            }
            .sorted { ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "") }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        components.fragment = nil
        return components.string ?? url.absoluteString
    }
}
