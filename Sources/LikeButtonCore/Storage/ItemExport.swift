// SPDX-License-Identifier: MIT

import Foundation

/// The whole store written as JSON Lines: one item's description to a line, newest first.
public enum ItemExport {
    /// Streams a description of every item in the store line-by-line to `output`.
    /// Returns how many items were written.
    @discardableResult
    public static func write(
        _ store: ItemStore,
        to output: FileHandle,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader()
    ) throws -> Int {
        let snapshot = store.snapshot()
        let reactions = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let texts = snapshot.items.isEmpty ? [:] : enrichment.bulkTexts(for: snapshot.items.map(\.id))
        var count = 0
        for item in snapshot.items {
            guard let reaction = reactions[item.reactionIdentifier],
                  let line = encodedLine(
                      item: item,
                      reaction: reaction,
                      snapshot: snapshot,
                      store: store,
                      texts: texts[item.id]
                  )
            else { continue }
            try output.write(contentsOf: line)
            count += 1
        }
        return count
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
