// SPDX-License-Identifier: MIT

import Foundation

/// The whole store written as JSON Lines: one item's description to a line, newest first.
public enum ItemExport {
    /// Optional export filter applied to JSONL streaming exports.
    public struct Filter: Sendable, Equatable {
        /// Restrict export to items with incomplete media (`hasIncompleteMedia`) or
        /// pending retry jobs in `pendingItemIDs`.
        public var incompleteOnly: Bool
        /// Restrict export to link items (`.link` payload — e.g. `.webloc`/`.url` files
        /// ready to pipe into external downloaders such as `yt-dlp` or `gallery-dl`).
        public var linkOnly: Bool
        /// Restrict export to items matching this site host using canonical host aliases
        /// (`twitter.com` ≡ `x.com`, `youtu.be` ≡ `youtube.com`, `old.reddit.com` ≡ `reddit.com`).
        public var site: String?
        /// Item IDs currently queued for background media completion (honored when `incompleteOnly` is true).
        public var pendingItemIDs: Set<ItemID>
        /// Whether items from mounted external `library` roots are included in JSONL export (`true` by default).
        public var includeMountedRoots: Bool

        public var isEmpty: Bool {
            !incompleteOnly && !linkOnly && site == nil && includeMountedRoots
        }

        public init(
            incompleteOnly: Bool = false,
            linkOnly: Bool = false,
            site: String? = nil,
            pendingItemIDs: Set<ItemID> = [],
            includeMountedRoots: Bool = true
        ) {
            self.incompleteOnly = incompleteOnly
            self.linkOnly = linkOnly
            self.site = site?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true ? nil : site
            self.pendingItemIDs = pendingItemIDs
            self.includeMountedRoots = includeMountedRoots
        }

        public func matches(_ item: Item) -> Bool {
            if !includeMountedRoots, ItemLocator(itemID: item.id)?.isMounted == true {
                return false
            }
            if incompleteOnly {
                guard item.hasIncompleteMedia || pendingItemIDs.contains(item.id) else { return false }
            }
            if linkOnly {
                guard case .link = item.payload else { return false }
            }
            if let site {
                let targetCanonical = WebURL.canonicalSiteHost(site)
                let itemCanonical = item.site.map(WebURL.canonicalSiteHost)
                let sidecarCanonical = item.sidecar?.webpageURL.flatMap(Item.site(of:)).map(WebURL.canonicalSiteHost)
                guard itemCanonical == targetCanonical || sidecarCanonical == targetCanonical else {
                    return false
                }
            }
            return true
        }
    }

    /// Complete accounting of an export pass so scripts and CLI callers never mistake a
    /// partial or unreadable export for a complete one.
    public struct Report: Sendable, Equatable {
        public let exportedCount: Int
        public let skippedCount: Int
        public let unreadableFolders: [String: String]
        public let incompleteRoots: [RootCoverage]
        public let ambiguousItemCount: Int

        public var isComplete: Bool {
            skippedCount == 0
                && unreadableFolders.isEmpty
                && incompleteRoots.isEmpty
                && ambiguousItemCount == 0
        }

        public init(
            exportedCount: Int,
            skippedCount: Int,
            unreadableFolders: [String: String],
            incompleteRoots: [RootCoverage],
            ambiguousItemCount: Int = 0
        ) {
            self.exportedCount = exportedCount
            self.skippedCount = skippedCount
            self.unreadableFolders = unreadableFolders
            self.incompleteRoots = incompleteRoots
            self.ambiguousItemCount = ambiguousItemCount
        }
    }

    /// Streams a description of every item in the store line-by-line to `output`.
    /// Returns how many items were written.
    @discardableResult
    public static func write(
        _ store: ItemStore,
        to output: FileHandle,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        filter: Filter = .init()
    ) throws -> Int {
        try writeDetailed(store, to: output, enrichment: enrichment, filter: filter).exportedCount
    }

    /// Streams a description of every matching item in the store line-by-line to `output` and
    /// returns full accounting of exported items, skipped items, unreadable folders, and
    /// incomplete roots.
    @discardableResult
    public static func writeDetailed(
        _ store: ItemStore,
        to output: FileHandle,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        filter: Filter = .init()
    ) throws -> Report {
        let snapshot = store.snapshot()
        let reactions = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let matchingItems = filter.isEmpty ? snapshot.items : snapshot.items.filter(filter.matches)
        let texts = matchingItems.isEmpty ? [:] : enrichment.bulkTexts(for: matchingItems.map(\.id))
        let authSnapshot = store.rootAuthorizationSnapshot()
        var exportedCount = 0
        var skippedCount = 0
        for item in matchingItems {
            guard let reaction = reactions[item.reactionIdentifier],
                  let line = encodedLine(
                      item: item,
                      reaction: reaction,
                      snapshot: snapshot,
                      store: store,
                      authSnapshot: authSnapshot,
                      texts: texts[item.id]
                  )
            else {
                skippedCount += 1
                continue
            }
            try output.write(contentsOf: line)
            exportedCount += 1
        }
        let relevantIncompleteRoots = snapshot.rootCoverages.filter { coverage in
            guard !coverage.isComplete else { return false }
            return filter.includeMountedRoots || coverage.bindingID == nil
        }
        return Report(
            exportedCount: exportedCount,
            skippedCount: skippedCount,
            unreadableFolders: snapshot.unreadableFolders,
            incompleteRoots: relevantIncompleteRoots,
            ambiguousItemCount: snapshot.ambiguousItemIDs.count
        )
    }

    /// The lines of an export of a snapshot, each ending in a line feed.
    public static func lines(
        of snapshot: StoreSnapshot,
        store: ItemStore,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        filter: Filter = .init()
    ) -> [Data] {
        let reactions = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let matchingItems = filter.isEmpty ? snapshot.items : snapshot.items.filter(filter.matches)
        let texts = matchingItems.isEmpty ? [:] : enrichment.bulkTexts(for: matchingItems.map(\.id))
        let authSnapshot = store.rootAuthorizationSnapshot()
        return matchingItems.compactMap { item in
            guard let reaction = reactions[item.reactionIdentifier] else { return nil }
            return encodedLine(
                item: item,
                reaction: reaction,
                snapshot: snapshot,
                store: store,
                authSnapshot: authSnapshot,
                texts: texts[item.id]
            )
        }
    }

    private static func encodedLine(
        item: Item,
        reaction: Reaction,
        snapshot: StoreSnapshot,
        store: ItemStore,
        authSnapshot: RootAuthorization.Snapshot,
        texts: EnrichmentTexts?
    ) -> Data? {
        guard let validatedURL = try? store.itemRepository.validatedFileURL(of: item, authSnapshot: authSnapshot) else {
            return nil
        }
        let ocrText = texts?.ocrText.flatMap { $0.isEmpty ? nil : $0 }
        let extractedLinkText = texts?.linkText.flatMap { $0.isEmpty ? nil : $0 }
        let transcriptText = texts?.transcriptText.flatMap { $0.isEmpty ? nil : $0 }
        let description = ItemDescription(
            item: item,
            reaction: reaction,
            store: store,
            prevalidatedFileURL: validatedURL,
            fileSize: snapshot.fileSizes[item.id],
            ocrText: ocrText,
            extractedLinkText: extractedLinkText,
            transcriptText: transcriptText
        )
        guard var line = try? encoder.encode(description) else { return nil }
        line.append(0x0A)
        return line
    }

    /// Keys in order and no slash escaped, so a line reads the same each time and its
    /// addresses as they are.
    static let encoder = StoreCodec.exportEncoder
}
