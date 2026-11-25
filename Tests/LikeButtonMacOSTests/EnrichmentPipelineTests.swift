import AppKit
import Foundation
import os
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct EnrichmentPipelineTests {
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func renderedTextPNG(_ text: String) throws -> Data {
        let width = 700
        let height = 180
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        let attributed = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.boldSystemFont(ofSize: 42),
                .foregroundColor: NSColor.black,
            ]
        )
        attributed.draw(at: NSPoint(x: 36, y: 64))
        NSGraphicsContext.restoreGraphicsState()
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test func visionOCRProviderRecognizesRenderedTextInPNG() async throws {
        let temporary = try TemporaryStore()
        let png = try renderedTextPNG("Quarterly Budget 2027")
        let item = try temporary.store.save(
            Capture(content: .image(png, typeIdentifier: "public.png")),
            reaction: like, method: .drop, date: start
        )
        let extracted = try await VisionOCRProvider().recognizeText(at: temporary.store.fileURL(of: item))
        let folded = SearchTextFolding.fold(extracted ?? "")
        #expect(folded.contains("quarterly"))
        #expect(folded.contains("budget"))
        #expect(folded.contains("2027"))
    }

    @Test func enrichmentPipelineIndexesReusesAcrossMovesAndDrivesHistoryGating() async throws {
        final class CountingOCRProvider: OCRProviding, @unchecked Sendable {
            let isAvailable = true
            private let count = OSAllocatedUnfairLock(initialState: 0)
            var callCount: Int {
                count.withLock { $0 }
            }

            func recognizeText(at fileURL: URL) async throws -> String? {
                count.withLock { $0 += 1 }
                return "Blueprint Receipt 9042"
            }
        }

        final class FlagBox: @unchecked Sendable {
            var value = false
        }

        let temporary = try TemporaryStore()
        let png = try renderedTextPNG("Receipt 9042")
        let item = try temporary.store.save(
            Capture(content: .image(png, typeIdentifier: "public.png")),
            reaction: like, method: .drop, date: start
        )

        let dbURL = temporary.directory.appending(path: "cache/enrichment.sqlite")
        let countingOCR = CountingOCRProvider()
        let pipeline = try EnrichmentPipeline(store: temporary.store, databaseURL: dbURL, ocr: countingOCR)

        await pipeline.syncAndEnqueue(snapshot: temporary.store.snapshot())
        await pipeline.waitUntilIdle()
        #expect(countingOCR.callCount == 1)

        // Store root stays clean of sqlite files.
        let storeFiles = try FileManager.default.contentsOfDirectory(atPath: temporary.store.rootDirectory.path(percentEncoded: false))
        #expect(!storeFiles.contains { $0.contains(".sqlite") })

        // Same-volume move transfers hash/enrichment without invoking OCR again.
        let moved = try temporary.store.move(item, to: love.id)
        await pipeline.syncAndEnqueue(snapshot: temporary.store.snapshot())
        await pipeline.waitUntilIdle()
        #expect(countingOCR.callCount == 1)

        let unlocked = FlagBox()
        let reader = GatedEnrichmentReader(store: pipeline.enrichmentStore) { unlocked.value }
        let history = History(
            store: temporary.store,
            catalog: ReactionCatalog(store: temporary.store, settings: temporary.settings),
            snapshot: temporary.store.snapshot(),
            enrichment: reader
        )
        history.searchText = "9042"
        #expect(history.visibleItems.isEmpty)
        #expect(history.proOnlyOCRMatchCount == 1)

        unlocked.value = true
        // Changing searchText forces query re-evaluation with unlocked reader.
        history.searchText = "blueprint 9042"
        #expect(history.visibleItems.map(\.id) == [moved.id])
        #expect(history.proOnlyOCRMatchCount == 0)

        await pipeline.stop()
    }
}
