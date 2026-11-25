import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct QueryServiceTests {
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let star = Reaction.standard[2]
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private struct FakeEnrichmentReader: EnrichmentReading {
        let ocrByID: [Item.ID: String]
        let proOnlyIDsByWord: [String: Set<Item.ID>]

        func ocrText(for itemID: Item.ID) -> String? {
            ocrByID[itemID]
        }

        func matchingItemIDs(forWords words: [String]) -> Set<Item.ID> {
            let folded = words.map { SearchTextFolding.fold($0) }.filter { !$0.isEmpty }
            guard !folded.isEmpty else { return [] }
            return Set(ocrByID.compactMap { itemID, text in
                let foldedText = SearchTextFolding.fold(text)
                return folded.allSatisfy({ foldedText.contains($0) }) ? itemID : nil
            })
        }

        func proOnlyOCRMatchCount(forWords words: [String], excluding excludedIDs: Set<Item.ID>) -> Int {
            let folded = words.map { SearchTextFolding.fold($0) }.filter { !$0.isEmpty }
            guard let first = folded.first else { return 0 }
            var intersection = proOnlyIDsByWord[first] ?? []
            for word in folded.dropFirst() {
                intersection.formIntersection(proOnlyIDsByWord[word] ?? [])
            }
            return intersection.subtracting(excludedIDs).count
        }
    }

    @Test func foldsWidthDiacriticsAndCaseUniformly() {
        #expect(SearchTextFolding.fold("ＣＡＦÉ Ｔｅｓｔ") == SearchTextFolding.fold("cafe test"))
    }

    @Test func filtersByReactionSetExclusionsApplicationAndFullText() throws {
        let temporary = try TemporaryStore()
        let safari = SourceApplication(identifier: "com.apple.Safari", name: "Safari")
        let clipboardNote = try temporary.store.save(
            Capture(content: .text("quick clipboard snippet"), pageURL: URL(string: "https://example.com/1")),
            reaction: like, method: .clipboard, date: start
        )
        let prefix = String(repeating: "a ", count: StoreCodec.textPreviewByteLimit)
        let longSafariNote = try temporary.store.save(
            Capture(content: .text("\(prefix)hidden tail phrase"), pageURL: URL(string: "https://swift.org/docs")),
            reaction: love, method: .drop, application: safari, date: start.addingTimeInterval(60)
        )
        let starExcludedSite = try temporary.store.save(
            Capture(content: .text("swift news"), pageURL: URL(string: "https://x.com/post")),
            reaction: star, method: .browserExtension, application: safari, date: start.addingTimeInterval(120)
        )
        let snapshot = temporary.store.snapshot()
        let service = QueryService(store: temporary.store)

        #expect(clipboardNote.sourceApplicationLabel == "Clipboard")
        #expect(longSafariNote.sourceApplicationLabel == "Safari")

        let groupResult = service.execute(
            ItemQuery(reactionIdentifiers: [like.id, love.id]),
            in: snapshot
        )
        #expect(groupResult.matches.map(\.item.id) == [longSafariNote.id, clipboardNote.id])

        let appResult = service.execute(
            ItemQuery(sourceApplication: "CLIPBOARD"),
            in: snapshot
        )
        #expect(appResult.matches.map(\.item.id) == [clipboardNote.id])

        let exclusionResult = service.execute(
            ItemQuery(excludedReactions: [like.id], excludedSites: ["WWW.x.com"]),
            in: snapshot
        )
        #expect(exclusionResult.matches.map(\.item.id) == [longSafariNote.id])

        let longTextResult = service.execute(
            ItemQuery(words: ["tail", "phrase"]),
            in: snapshot
        )
        #expect(longTextResult.totalCount == 1)
        let match = try #require(longTextResult.matches.first)
        #expect(match.item.id == longSafariNote.id)
        #expect(match.matchedFields.contains(.textBody))
        #expect(match.snippets[.textBody]?.contains("hidden tail phrase") == true)
        #expect(starExcludedSite.site == "x.com")
    }

    @Test func enrichmentOCRMatchesAndScopesProOnlyCounts() throws {
        let temporary = try TemporaryStore()
        let imageLike = try temporary.store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47]), typeIdentifier: "public.png")),
            reaction: like, method: .drop, date: start
        )
        let imageLove = try temporary.store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47]), typeIdentifier: "public.png")),
            reaction: love, method: .drop, date: start.addingTimeInterval(60)
        )
        let imageStar = try temporary.store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47]), typeIdentifier: "public.png")),
            reaction: star, method: .drop, date: start.addingTimeInterval(120)
        )

        let enrichment = FakeEnrichmentReader(
            ocrByID: [imageLike.id: "Scanned invoice receipt #42"],
            proOnlyIDsByWord: ["invoice": [imageLove.id, imageStar.id]]
        )
        let service = QueryService(store: temporary.store, enrichment: enrichment)
        let snapshot = temporary.store.snapshot()

        let allMatches = service.execute(ItemQuery(words: ["invoice"]), in: snapshot)
        #expect(allMatches.matches.map(\.item.id) == [imageLike.id])
        #expect(allMatches.matches.first?.matchedFields == [.ocr])
        #expect(allMatches.matches.first?.snippets[.ocr] == "Scanned invoice receipt #42")
        #expect(allMatches.proOnlyMatchCounts[.ocr] == 2)

        // Filtering to `love` must count only love's pro-only match, excluding `star`.
        let scoped = service.execute(ItemQuery(words: ["invoice"], reactionIdentifier: love.id), in: snapshot)
        #expect(scoped.matches.isEmpty)
        #expect(scoped.proOnlyMatchCounts[.ocr] == 1)
    }

    @Test func sessionClusteringGroupsWithinThirtyMinuteGap() throws {
        let temporary = try TemporaryStore()
        let first = try temporary.store.save(Capture(content: .text("1")), reaction: like, method: .drop, date: start)
        let second = try temporary.store.save(Capture(content: .text("2")), reaction: love, method: .drop, date: start.addingTimeInterval(30 * 60))
        let third = try temporary.store.save(Capture(content: .text("3")), reaction: star, method: .drop, date: start.addingTimeInterval(60 * 60 + 1))

        let sessions = SessionClustering.sessions(of: [third, second, first])
        #expect(sessions[first.id] == sessions[second.id])
        #expect(sessions[first.id]?.start == start)
        #expect(sessions[first.id]?.end == start.addingTimeInterval(30 * 60))
        #expect(sessions[third.id] != sessions[first.id])
        #expect(sessions[third.id]?.duration == 0)
    }
}
