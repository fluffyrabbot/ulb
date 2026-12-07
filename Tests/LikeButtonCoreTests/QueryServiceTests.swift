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
    }

    private struct DualStageEnrichmentReader: EnrichmentReading {
        let ocrByID: [Item.ID: String]
        let linkByID: [Item.ID: String]

        func ocrText(for itemID: Item.ID) -> String? {
            ocrByID[itemID]
        }

        func linkText(for itemID: Item.ID) -> String? {
            linkByID[itemID]
        }

        func matchingItemIDs(forWords words: [String]) -> Set<Item.ID> {
            matchingItemIDs(forWords: words, stage: .ocr)
        }

        func matchingItemIDs(forWords words: [String], stage: IndexedTextStage) -> Set<Item.ID> {
            let folded = words.map { SearchTextFolding.fold($0) }.filter { !$0.isEmpty }
            guard !folded.isEmpty else { return [] }
            let source: [ItemID: String] = switch stage {
            case .ocr: ocrByID
            case .linkMarkdown: linkByID
            case .transcript: [:]
            }
            return Set(source.compactMap { itemID, text in
                let foldedText = SearchTextFolding.fold(text)
                return folded.allSatisfy({ foldedText.contains($0) }) ? itemID : nil
            })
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

    @Test func textFoundInAPictureMatchesThatItemWithinTheQuerysScope() throws {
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
            ocrByID: [imageLike.id: "Scanned invoice receipt #42", imageStar.id: "Invoice for the boat"]
        )
        let service = QueryService(store: temporary.store, enrichment: enrichment)
        let snapshot = temporary.store.snapshot()

        let allMatches = service.execute(ItemQuery(words: ["invoice"]), in: snapshot)
        #expect(Set(allMatches.matches.map(\.item.id)) == [imageLike.id, imageStar.id])
        let likeMatch = try #require(allMatches.matches.first { $0.item.id == imageLike.id })
        #expect(likeMatch.matchedFields == [.ocr])
        #expect(likeMatch.snippets[.ocr] == "Scanned invoice receipt #42")

        // A query held to one reaction finds only that reaction's pictures.
        let scoped = service.execute(ItemQuery(words: ["invoice"], reactionIdentifier: star.id), in: snapshot)
        #expect(scoped.matches.map(\.item.id) == [imageStar.id])
        let none = service.execute(ItemQuery(words: ["invoice"], reactionIdentifier: love.id), in: snapshot)
        #expect(none.matches.isEmpty)

        // Cross-field multi-word query: reaction folder name ("Star" / "Favorite") or filename + OCR word ("boat").
        let crossField = service.execute(ItemQuery(words: ["favorite", "boat"]), in: snapshot)
        #expect(crossField.matches.map(\.item.id) == [imageStar.id])
        _ = imageLove
    }

    @Test func linkMarkdownMatchesOCREmptyLinksAndCrossFieldQueries() throws {
        let temporary = try TemporaryStore()
        let nilOCRLink = try temporary.store.save(
            Capture(content: .link(URL(string: "https://swift.org/concurrency")!), title: "Swift Guide"),
            reaction: like, method: .browserExtension, date: start
        )
        let emptyOCRLink = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.org/rust-book")!), title: "Systems Note"),
            reaction: love, method: .browserExtension, date: start.addingTimeInterval(60)
        )
        let hybridImage = try temporary.store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47]), typeIdentifier: "public.png"), title: "Diagram"),
            reaction: star, method: .drop, date: start.addingTimeInterval(120)
        )

        let enrichment = DualStageEnrichmentReader(
            ocrByID: [emptyOCRLink.id: "", hybridImage.id: "Actor mailbox diagram"],
            linkByID: [
                nilOCRLink.id: "Structured concurrency with task groups and actors.",
                emptyOCRLink.id: "Ownership and borrowing semantics explained clearly.",
                hybridImage.id: "Linked specification notes on isolation.",
            ]
        )
        let service = QueryService(store: temporary.store, enrichment: enrichment)
        let snapshot = temporary.store.snapshot()

        // Link with nil OCR matches `.linkMarkdown` without dropping hit.
        let concurrencyHits = service.execute(ItemQuery(words: ["task", "groups"]), in: snapshot)
        #expect(concurrencyHits.matches.map(\.item.id) == [nilOCRLink.id])
        let nilMatch = try #require(concurrencyHits.matches.first)
        #expect(nilMatch.matchedFields == [.linkText])
        #expect(nilMatch.snippets[.linkText]?.contains("task groups") == true)
        #expect(nilMatch.snippets[.ocr] == nil)

        // Link with empty OCR string `""` still matches `.linkMarkdown`.
        let borrowingHits = service.execute(ItemQuery(words: ["borrowing"]), in: snapshot)
        #expect(borrowingHits.matches.map(\.item.id) == [emptyOCRLink.id])
        let emptyMatch = try #require(borrowingHits.matches.first)
        #expect(emptyMatch.matchedFields == [.linkText])
        #expect(emptyMatch.snippets[.linkText]?.contains("borrowing") == true)

        // Cross-field query across title (`Guide`) and link markdown (`actors`).
        let titleAndLink = service.execute(ItemQuery(words: ["guide", "actors"]), in: snapshot)
        #expect(titleAndLink.matches.map(\.item.id) == [nilOCRLink.id])
        let crossMatch = try #require(titleAndLink.matches.first)
        #expect(crossMatch.matchedFields.isSuperset(of: [.title, .linkText]))
        #expect(crossMatch.snippets[.linkText]?.contains("actors") == true)

        // Cross-field query across URL (`concurrency`) and link markdown (`actors`).
        let urlAndLink = service.execute(ItemQuery(words: ["concurrency", "actors"]), in: snapshot)
        #expect(urlAndLink.matches.map(\.item.id) == [nilOCRLink.id])
        let urlCrossMatch = try #require(urlAndLink.matches.first)
        #expect(urlCrossMatch.matchedFields == [.url, .linkText])
        #expect(urlCrossMatch.snippets[.linkText]?.contains("actors") == true)

        // Cross-field query across OCR (`mailbox`) and link markdown (`isolation`).
        let ocrAndLink = service.execute(ItemQuery(words: ["mailbox", "isolation"]), in: snapshot)
        #expect(ocrAndLink.matches.map(\.item.id) == [hybridImage.id])
        let hybridMatch = try #require(ocrAndLink.matches.first)
        #expect(hybridMatch.matchedFields == [.ocr, .linkText])
        #expect(hybridMatch.snippets[.ocr]?.contains("mailbox") == true)
        #expect(hybridMatch.snippets[.linkText]?.contains("isolation") == true)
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
