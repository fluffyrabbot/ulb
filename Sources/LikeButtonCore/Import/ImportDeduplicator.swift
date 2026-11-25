import Foundation

/// Cross-folder deduplicator checking external `(ExternalReaction, Subject.key)` records
/// across all reaction folders plus canonicalized URLs stripped of tracking parameters.
public struct ImportDeduplicator: Sendable {
    private static let trackingQueryNames: Set<String> = [
        "fbclid", "gclid", "dclid", "mc_cid", "mc_eid", "ref_src", "ref_url", "igshid",
    ]

    private var seenExternalKeys: [ExternalReaction: Set<String>] = [:]
    private var seenCanonicalURLs: Set<String> = []

    public init(store: ItemStore) {
        self.seenExternalKeys = store.existingExternalSubjectKeys()
        for item in (try? store.items()) ?? [] {
            recordURLs(from: item)
        }
    }

    public init(snapshot: StoreSnapshot) {
        for item in snapshot.items {
            if let raw = item.provenance.externalReaction,
               let external = ExternalReaction(rawValue: raw)
            {
                if case .link(let url) = item.payload, let key = external.subject(at: url)?.key {
                    seenExternalKeys[external, default: []].insert(key)
                } else if let pageURL = item.provenance.pageURL, let key = external.subject(at: pageURL)?.key {
                    seenExternalKeys[external, default: []].insert(key)
                }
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
        if let external = entry.externalReaction, let key = entry.subjectKey {
            if let keys = seenExternalKeys[external], keys.contains(key) {
                return true
            }
            // Bluesky subject keys may use `<did>/<rkey>` or `<handle>/<rkey>`. Match rkey too if a matching record is present.
            if (external == .likeOnBluesky || external == .saveOnBluesky),
               let rkey = key.split(separator: "/").last,
               let keys = seenExternalKeys[external],
               keys.contains(where: { $0.hasSuffix("/\(rkey)") })
            {
                return true
            }
        }
        return seenCanonicalURLs.contains(entry.canonicalURL)
    }

    public mutating func markImported(_ entry: ImportedEntry) {
        if let external = entry.externalReaction, let key = entry.subjectKey {
            seenExternalKeys[external, default: []].insert(key)
        }
        seenCanonicalURLs.insert(entry.canonicalURL)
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
