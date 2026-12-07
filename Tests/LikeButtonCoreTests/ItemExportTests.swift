import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct ItemExportTests {
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private final class BulkRecordingEnrichmentReader: EnrichmentReading, @unchecked Sendable {
        private let lock = NSLock()
        private let texts: [ItemID: EnrichmentTexts]
        private var recordedBulkCalls: [[ItemID]] = []
        private var singleReadCount = 0

        init(texts: [ItemID: EnrichmentTexts]) {
            self.texts = texts
        }

        var bulkCalls: [[ItemID]] {
            lock.withLock { recordedBulkCalls }
        }

        var singleReads: Int {
            lock.withLock { singleReadCount }
        }

        func ocrText(for itemID: ItemID) -> String? {
            lock.withLock { singleReadCount += 1 }
            return texts[itemID]?.ocrText
        }

        func linkText(for itemID: ItemID) -> String? {
            lock.withLock { singleReadCount += 1 }
            return texts[itemID]?.linkText
        }

        func transcriptText(for itemID: ItemID) -> String? {
            lock.withLock { singleReadCount += 1 }
            return texts[itemID]?.transcriptText
        }

        func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { [] }

        func bulkTexts(for itemIDs: [ItemID]) -> [ItemID: EnrichmentTexts] {
            lock.withLock { recordedBulkCalls.append(itemIDs) }
            var result: [ItemID: EnrichmentTexts] = [:]
            for itemID in itemIDs {
                if let entry = texts[itemID] {
                    result[itemID] = entry
                }
            }
            return result
        }
    }

    @Test func linesAndWriteFetchEnrichmentInBulkAndEmitOCRAndLinkText() throws {
        let temporary = try TemporaryStore()
        let imageItem = try temporary.store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), typeIdentifier: "public.png")),
            reaction: like,
            method: .drop,
            date: date
        )
        let linkItem = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/guide")!), title: "Guide"),
            reaction: love,
            method: .browserExtension,
            date: date.addingTimeInterval(60)
        )
        let plainTextItem = try temporary.store.save(
            Capture(content: .text("plain note")),
            reaction: like,
            method: .clipboard,
            date: date.addingTimeInterval(120)
        )

        let reader = BulkRecordingEnrichmentReader(texts: [
            imageItem.id: EnrichmentTexts(ocrText: "Receipt total $42.00"),
            linkItem.id: EnrichmentTexts(linkText: "# Guide\nExtracted page body", transcriptText: "[00:05] Spoken walkthrough"),
            plainTextItem.id: EnrichmentTexts(ocrText: "", linkText: "", transcriptText: ""),
        ])

        let snapshot = temporary.store.snapshot()
        let lines = ItemExport.lines(of: snapshot, store: temporary.store, enrichment: reader)
        #expect(lines.count == 3)
        #expect(reader.bulkCalls.count == 1)
        #expect(Set(reader.bulkCalls[0]) == [imageItem.id, linkItem.id, plainTextItem.id])
        #expect(reader.singleReads == 0)

        let descriptions = try lines.map { try JSONDecoder().decode(ItemDescription.self, from: $0) }
        let byID = Dictionary(uniqueKeysWithValues: descriptions.map { ($0.id, $0) })
        #expect(byID[imageItem.id.rawValue]?.ocrText == "Receipt total $42.00")
        #expect(byID[imageItem.id.rawValue]?.extractedLinkText == nil)
        #expect(byID[imageItem.id.rawValue]?.transcriptText == nil)
        #expect(byID[linkItem.id.rawValue]?.ocrText == nil)
        #expect(byID[linkItem.id.rawValue]?.extractedLinkText == "# Guide\nExtracted page body")
        #expect(byID[linkItem.id.rawValue]?.transcriptText == "[00:05] Spoken walkthrough")
        #expect(byID[plainTextItem.id.rawValue]?.ocrText == nil)
        #expect(byID[plainTextItem.id.rawValue]?.extractedLinkText == nil)
        #expect(byID[plainTextItem.id.rawValue]?.transcriptText == nil)

        let pipe = Pipe()
        let writtenCount = try ItemExport.write(temporary.store, to: pipe.fileHandleForWriting, enrichment: reader)
        try pipe.fileHandleForWriting.close()
        #expect(writtenCount == 3)
        #expect(reader.bulkCalls.count == 2)
        #expect(reader.singleReads == 0)

        let outputData = try pipe.fileHandleForReading.readToEnd() ?? Data()
        let writtenLines = outputData.split(separator: 0x0A)
        #expect(writtenLines.count == 3)
        let writtenDescriptions = try writtenLines.map { try JSONDecoder().decode(ItemDescription.self, from: Data($0)) }
        let writtenByID = Dictionary(uniqueKeysWithValues: writtenDescriptions.map { ($0.id, $0) })
        #expect(writtenByID[imageItem.id.rawValue]?.ocrText == "Receipt total $42.00")
        #expect(writtenByID[linkItem.id.rawValue]?.extractedLinkText == "# Guide\nExtracted page body")
    }

    @Test func emptyStoreExportSkipsBulkLookupAndDefaultNoOpOmitsEnrichment() throws {
        let temporary = try TemporaryStore()
        let reader = BulkRecordingEnrichmentReader(texts: [:])
        #expect(ItemExport.lines(of: temporary.store.snapshot(), store: temporary.store, enrichment: reader).isEmpty)
        #expect(reader.bulkCalls.isEmpty)

        let textItem = try temporary.store.save(Capture(content: .text("hello")), reaction: like, method: .drop, date: date)
        let defaultLines = ItemExport.lines(of: temporary.store.snapshot(), store: temporary.store)
        #expect(defaultLines.count == 1)
        let decoded = try JSONDecoder().decode(ItemDescription.self, from: defaultLines[0])
        #expect(decoded.id == textItem.id.rawValue)
        #expect(decoded.ocrText == nil)
        #expect(decoded.extractedLinkText == nil)
    }
}
