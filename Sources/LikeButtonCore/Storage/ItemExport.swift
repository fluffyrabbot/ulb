// SPDX-License-Identifier: MIT

import Foundation

/// The whole store written as JSON Lines: one item's description to a line, newest first.
public enum ItemExport {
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
        enrichment: any EnrichmentReading = NoOpEnrichmentReader()
    ) throws -> Int {
        try writeDetailed(store, to: output, enrichment: enrichment).exportedCount
    }

    /// Streams a description of every item in the store line-by-line to `output` and
    /// returns full accounting of exported items, skipped items, unreadable folders, and
    /// incomplete roots.
    @discardableResult
    public static func writeDetailed(
        _ store: ItemStore,
        to output: FileHandle,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader()
    ) throws -> Report {
        let snapshot = store.snapshot()
        let reactions = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let texts = snapshot.items.isEmpty ? [:] : enrichment.bulkTexts(for: snapshot.items.map(\.id))
        var exportedCount = 0
        var skippedCount = 0
        for item in snapshot.items {
            guard let reaction = reactions[item.reactionIdentifier],
                  let line = encodedLine(
                      item: item,
                      reaction: reaction,
                      snapshot: snapshot,
                      store: store,
                      texts: texts[item.id]
                  )
            else {
                skippedCount += 1
                continue
            }
            try output.write(contentsOf: line)
            exportedCount += 1
        }
        return Report(
            exportedCount: exportedCount,
            skippedCount: skippedCount,
            unreadableFolders: snapshot.unreadableFolders,
            incompleteRoots: snapshot.rootCoverages.filter { !$0.isComplete },
            ambiguousItemCount: snapshot.ambiguousItemIDs.count
        )
    }

    /// The lines of an export of a snapshot, each ending in a line feed.
    public static func lines(
        of snapshot: StoreSnapshot,
        store: ItemStore,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader()
    ) -> [Data] {
        let reactions = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let texts = snapshot.items.isEmpty ? [:] : enrichment.bulkTexts(for: snapshot.items.map(\.id))
        return snapshot.items.compactMap { item in
            guard let reaction = reactions[item.reactionIdentifier] else { return nil }
            return encodedLine(
                item: item,
                reaction: reaction,
                snapshot: snapshot,
                store: store,
                texts: texts[item.id]
            )
        }
    }

    private static func encodedLine(
        item: Item,
        reaction: Reaction,
        snapshot: StoreSnapshot,
        store: ItemStore,
        texts: EnrichmentTexts?
    ) -> Data? {
        guard (try? store.itemRepository.validatedFileURL(of: item)) != nil else { return nil }
        let ocrText = texts?.ocrText.flatMap { $0.isEmpty ? nil : $0 }
        let extractedLinkText = texts?.linkText.flatMap { $0.isEmpty ? nil : $0 }
        let transcriptText = texts?.transcriptText.flatMap { $0.isEmpty ? nil : $0 }
        let description = ItemDescription(
            item: item,
            reaction: reaction,
            store: store,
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
