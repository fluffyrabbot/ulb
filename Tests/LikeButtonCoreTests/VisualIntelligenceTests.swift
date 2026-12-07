// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct VisualIntelligenceTests {
    @Test func colorSwatchOKLabRoundTripsAndMeasuresPerceptualDistance() throws {
        let samples: [(Double, Double, Double, String)] = [
            (0.0, 0.0, 0.0, "#000000"),
            (1.0, 1.0, 1.0, "#FFFFFF"),
            (220.0 / 255.0, 38.0 / 255.0, 38.0 / 255.0, "#DC2626"),
            (37.0 / 255.0, 99.0 / 255.0, 235.0 / 255.0, "#2563EB"),
            (13.0 / 255.0, 148.0 / 255.0, 136.0 / 255.0, "#0D9488"),
        ]
        for (r, g, b, expectedHex) in samples {
            let swatch = ColorSwatch.fromSRGB(red: r, green: g, blue: b, coverage: 0.6)
            #expect(swatch.hex == expectedHex)
            let roundTripped = ColorSwatch.fromOKLab(l: swatch.oklabL, a: swatch.oklabA, b: swatch.oklabB, coverage: 0.6)
            #expect(swatch.oklabDistance(to: roundTripped) < 0.005)
            #expect(roundTripped.hex == expectedHex)
        }

        #expect(ColorSwatch.normalizeHex("3366aa") == "#3366AA")
        #expect(ColorSwatch.normalizeHex(" #aBcDeF ") == "#ABCDEF")
        #expect(ColorSwatch.normalizeHex("#12345") == nil)
        #expect(ColorSwatch.normalizeHex("#GGGGGG") == nil)

        let royalBlue = try #require(ColorSwatch.fromHex("#2563EB"))
        let skyBlue = try #require(ColorSwatch.fromHex("#3B82F6"))
        let brightOrange = try #require(ColorSwatch.fromHex("#EA580C"))
        #expect(royalBlue.oklabDistance(to: skyBlue) < 0.12)
        #expect(royalBlue.oklabDistance(to: brightOrange) > 0.30)
    }

    @Test func aspectRatioClassificationAndVisualFilterMatching() throws {
        #expect(AspectRatioCategory.classify(width: 800, height: 1200) == .portrait)
        #expect(AspectRatioCategory.classify(width: 1000, height: 1000) == .square)
        #expect(AspectRatioCategory.classify(width: 1100, height: 1000) == .square)
        #expect(AspectRatioCategory.classify(width: 1920, height: 1080) == .landscape)
        #expect(AspectRatioCategory.classify(width: 0, height: 1080) == nil)

        let blueSwatch = try #require(ColorSwatch.fromHex("#2563EB", coverage: 0.72))
        let tinyRedAccent = try #require(ColorSwatch.fromHex("#DC2626", coverage: 0.02))
        let metadata = VisualMetadata(
            pixelWidth: 2560,
            pixelHeight: 1440,
            dominantColors: [blueSwatch, tinyRedAccent],
            sceneLabels: ["architecture", "skyline"]
        )

        #expect(metadata.aspectRatioCategory == .landscape)
        #expect(VisualFilter(targetColorHex: "#3B82F6").matches(metadata))
        // Tiny 2% accent swatch must not satisfy dominant color filter (< 5% coverage).
        #expect(!VisualFilter(targetColorHex: "#DC2626").matches(metadata))
        #expect(VisualFilter(sceneLabel: "Arch").matches(metadata))
        #expect(!VisualFilter(sceneLabel: "forest").matches(metadata))
        #expect(VisualFilter(aspectRatio: .landscape, minimumPixelWidth: 2048, minimumPixelHeight: 1080).matches(metadata))
        #expect(!VisualFilter(aspectRatio: .portrait).matches(metadata))
        #expect(!VisualFilter(minimumPixelWidth: 3840).matches(metadata))
    }

    @Test func savedSmartSearchAndQueryServiceSupportVisualFilter() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let blueHero = try temporary.store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47, 1]), typeIdentifier: "public.png"), title: "Coastal Sunset"),
            reaction: like, method: .drop, date: date
        )
        let redCard = try temporary.store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47, 2]), typeIdentifier: "public.png"), title: "Coastal Poster"),
            reaction: like, method: .drop, date: date.addingTimeInterval(10)
        )
        let snapshot = temporary.store.snapshot()

        let visual = VisualFilter(targetColorHex: "#2563EB", sceneLabel: "ocean", aspectRatio: .landscape, minimumPixelWidth: 1920)
        let saved = SavedSmartSearch(name: "Wide Blue Ocean", kind: .images, visualFilter: visual).sanitized()
        let encoded = try JSONEncoder().encode(saved)
        let decoded = try JSONDecoder().decode(SavedSmartSearch.self, from: encoded)
        #expect(decoded.visualFilter == visual)

        // Legacy saved search JSON without visualFilter continues to decode cleanly.
        let legacyJSON = """
            {"id":"00000000-0000-0000-0000-000000000001","name":"Legacy","symbolName":"star","searchText":"coastal","ranking":"newestFirst","productsOnly":false,"offlineSnapshotsOnly":false}
            """
        let legacy = try JSONDecoder().decode(SavedSmartSearch.self, from: Data(legacyJSON.utf8))
        #expect(legacy.visualFilter == nil)

        struct StubVisualScorer: SemanticScoring {
            let isAvailable = true
            let isVisualIntelligenceAvailable = true
            let metadataByID: [ItemID: VisualMetadata]

            func semanticScores(for query: String, limit: Int) -> [SemanticScore] { [] }
            func relatedItems(to itemID: ItemID, limit: Int) -> [RelatedItemMatch] { [] }
            func visualMetadata(for itemID: ItemID) -> VisualMetadata? { metadataByID[itemID] }
            func matchingVisualItemIDs(for filter: VisualFilter) -> Set<ItemID> {
                Set(metadataByID.compactMap { id, meta in filter.matches(meta) ? id : nil })
            }
        }

        let scorer = StubVisualScorer(metadataByID: [
            blueHero.id: VisualMetadata(
                pixelWidth: 2560, pixelHeight: 1440,
                dominantColors: [try #require(ColorSwatch.fromHex("#2563EB", coverage: 0.8))],
                sceneLabels: ["ocean", "beach"]
            ),
            redCard.id: VisualMetadata(
                pixelWidth: 800, pixelHeight: 1200,
                dominantColors: [try #require(ColorSwatch.fromHex("#DC2626", coverage: 0.9))],
                sceneLabels: ["poster"]
            ),
        ])

        let service = QueryService(store: temporary.store, semantic: scorer)
        let query = saved.makeItemQuery(additionalWords: ["coastal"])
        let result = service.execute(query, in: snapshot)
        #expect(result.matches.map(\.item.id) == [blueHero.id])

        // Open-source / NoOpSemanticScorer returns empty when visualFilter is requested.
        let openSourceService = QueryService(store: temporary.store, semantic: NoOpSemanticScorer())
        #expect(openSourceService.execute(query, in: snapshot).matches.isEmpty)
    }
}
