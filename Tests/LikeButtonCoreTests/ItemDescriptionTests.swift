import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct ItemDescriptionTests {
    let like = Reaction.standard[0]
    let love = Reaction.standard[1]
    let date = Date(timeIntervalSince1970: 1_800_000_000.25)

    @Test func describesTextWithItsWordsAndProvenance() throws {
        let temporary = try TemporaryStore()
        let application = SourceApplication(identifier: "com.apple.Safari", name: "Safari")
        let item = try temporary.store.save(
            Capture(content: .text("A passage\nworth keeping"), sourceURL: URL(string: "https://www.example.com/a/b"), pageTitle: "Page"),
            reaction: like, method: .clipboard, application: application, date: date
        )
        let description = ItemDescription(item: item, reaction: like, store: temporary.store, fileSize: 23)
        #expect(description.id == item.id.rawValue)
        #expect(description.file == temporary.store.fileURL(of: item).nativePath)
        #expect(description.reaction == .init(like))
        #expect(description.kind == "text")
        #expect(description.captureDate == "2027-01-15T08:00:00.250Z")
        #expect(description.method == "clipboard")
        #expect(description.applicationName == "Safari")
        #expect(description.applicationIdentifier == "com.apple.Safari")
        #expect(description.sourceURL == "https://www.example.com/a/b")
        #expect(description.pageTitle == "Page")
        #expect(description.site == "example.com")
        #expect(description.text == "A passage\nworth keeping")
        #expect(description.isTextShortened == nil)
        #expect(description.url == nil)
        #expect(description.fileSize == 23)
    }

    @Test func shortensTextOnlyWhereALimitIsGivenAndPassed() throws {
        let temporary = try TemporaryStore()
        let item = try temporary.store.save(Capture(content: .text("abcdef")), reaction: like, method: .drop, date: date)
        let shortened = ItemDescription(item: item, reaction: like, store: temporary.store, fileSize: nil, textLimit: 4)
        #expect(shortened.text == "abcd")
        #expect(shortened.isTextShortened == true)
        let whole = ItemDescription(item: item, reaction: like, store: temporary.store, fileSize: nil, textLimit: 6)
        #expect(whole.text == "abcdef")
        #expect(whole.isTextShortened == nil)
    }

    @Test func encodesOCRAndExtractedLinkTextWithOptionalLimitAndOmitsNilFields() throws {
        let temporary = try TemporaryStore()
        let link = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/article")!), title: "Article"),
            reaction: like,
            method: .browserExtension,
            date: date
        )

        let baseline = ItemDescription(item: link, reaction: like, store: temporary.store, fileSize: nil)
        #expect(baseline.ocrText == nil)
        #expect(baseline.extractedLinkText == nil)
        #expect(baseline.isLinkTextShortened == nil)
        let baselineData = try JSONEncoder().encode(baseline)
        let baselineJSON = try #require(try JSONSerialization.jsonObject(with: baselineData) as? [String: Any])
        #expect(baselineJSON["ocrText"] == nil)
        #expect(baselineJSON["extractedLinkText"] == nil)
        #expect(baselineJSON["isLinkTextShortened"] == nil)

        let wholeLink = ItemDescription(
            item: link,
            reaction: like,
            store: temporary.store,
            fileSize: nil,
            ocrText: "ocr words",
            extractedLinkText: "abcdef",
            linkTextLimit: 6
        )
        #expect(wholeLink.ocrText == "ocr words")
        #expect(wholeLink.extractedLinkText == "abcdef")
        #expect(wholeLink.isLinkTextShortened == nil)

        let shortenedLink = ItemDescription(
            item: link,
            reaction: like,
            store: temporary.store,
            fileSize: nil,
            ocrText: "ocr words",
            extractedLinkText: "abcdef",
            linkTextLimit: 4
        )
        #expect(shortenedLink.extractedLinkText == "abcd")
        #expect(shortenedLink.isLinkTextShortened == true)

        let encoded = try JSONEncoder().encode(shortenedLink)
        let decoded = try JSONDecoder().decode(ItemDescription.self, from: encoded)
        #expect(decoded == shortenedLink)
    }

    @Test func describesALinkByItsAddressAndARecordByItsExternalReaction() throws {
        let temporary = try TemporaryStore()
        let link = try temporary.store.save(
            Capture(content: .link(URL(string: "https://github.com/apple/swift")!), title: "Swift"), reaction: love, method: .browserExtension, date: date
        )
        let linkDescription = ItemDescription(item: link, reaction: love, store: temporary.store, fileSize: nil)
        #expect(linkDescription.kind == "link")
        #expect(linkDescription.url == "https://github.com/apple/swift")
        #expect(linkDescription.title == "Swift")
        #expect(linkDescription.site == "github.com")

        let post = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/1")!, key: "1")
        let record = try #require(try temporary.store.record(.likeOnX, givenTo: post, date: date).first)
        let reaction = try #require(temporary.store.reactions().first { $0.id == record.reactionIdentifier })
        let recordDescription = ItemDescription(item: record, reaction: reaction, store: temporary.store, fileSize: nil)
        #expect(recordDescription.externalReaction == "x-like")
        #expect(recordDescription.reaction.isExternal)
        #expect(recordDescription.method == "external-reaction")
    }

    @Test func kindIsNamedOnceForEachKind() {
        #expect(ItemKind.allCases.map(\.name) == ["image", "video", "link", "text", "file"])
        for kind in ItemKind.allCases { #expect(ItemKind(name: kind.name) == kind) }
        #expect(ItemKind(name: "images") == nil)
    }

    // MARK: - Query

    @Test func queryMatchesEveryWordWhateverItsCaseAndAccents() throws {
        let temporary = try TemporaryStore()
        let cafe = try temporary.store.save(Capture(content: .text("Le Café de Flore")), reaction: like, method: .drop, date: date)
        _ = try temporary.store.save(Capture(content: .text("Le Dôme")), reaction: like, method: .drop, date: date.addingTimeInterval(1))
        let snapshot = temporary.store.snapshot()
        #expect(ItemQuery(words: ["cafe", "FLORE"]).items(of: snapshot).map(\.id) == [cafe.id])
        #expect(ItemQuery(words: ["le"]).items(of: snapshot).count == 2)
        #expect(ItemQuery(words: ["cafe", "dome"]).items(of: snapshot).isEmpty)
    }

    @Test func queryNarrowsByReactionKindSiteAndDates() throws {
        let temporary = try TemporaryStore()
        let early = try temporary.store.save(
            Capture(content: .link(URL(string: "https://www.youtube.com/watch?v=1")!)), reaction: like, method: .drop, date: date
        )
        let later = try temporary.store.save(
            Capture(content: .text("words"), pageURL: URL(string: "https://bsky.app/profile/a")), reaction: love, method: .drop,
            date: date.addingTimeInterval(3600)
        )
        let snapshot = temporary.store.snapshot()
        #expect(ItemQuery().items(of: snapshot).map(\.id) == [later.id, early.id])
        #expect(ItemQuery(reactionIdentifier: love.id).items(of: snapshot).map(\.id) == [later.id])
        #expect(ItemQuery(kind: .links).items(of: snapshot).map(\.id) == [early.id])
        #expect(ItemQuery(site: "WWW.YouTube.com").items(of: snapshot).map(\.id) == [early.id])
        #expect(ItemQuery(earliestDate: date.addingTimeInterval(1)).items(of: snapshot).map(\.id) == [later.id])
        #expect(ItemQuery(dateLimit: date.addingTimeInterval(3600)).items(of: snapshot).map(\.id) == [early.id])
    }

    @Test func queryOfNoReactionGivesAFiledRecordOnceAndAReactionItsOwn() throws {
        let temporary = try TemporaryStore()
        let post = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/1")!, key: "1")
        let record = try #require(try temporary.store.record(.likeOnX, givenTo: post, date: date).first)
        let copy = try temporary.store.copy(record, to: like.id)
        let snapshot = temporary.store.snapshot()
        #expect(ItemQuery().items(of: snapshot).map(\.id) == [copy.id])
        #expect(ItemQuery(reactionIdentifier: record.reactionIdentifier).items(of: snapshot).map(\.id) == [record.id])
    }

    // MARK: - Export

    @Test func exportWritesOneLineOfJSONForEachFileNewestFirst() throws {
        let temporary = try TemporaryStore()
        let first = try temporary.store.save(Capture(content: .text("first")), reaction: like, method: .drop, date: date)
        let second = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/x/y")!)), reaction: love, method: .drop, date: date.addingTimeInterval(60)
        )
        let post = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/1")!, key: "1")
        let record = try #require(try temporary.store.record(.likeOnX, givenTo: post, date: date.addingTimeInterval(120)).first)
        let copy = try temporary.store.copy(record, to: like.id)

        let lines = ItemExport.lines(of: temporary.store.snapshot(), store: temporary.store)
        #expect(lines.allSatisfy { $0.last == 0x0A && $0.dropLast().contains(0x0A) == false })
        let descriptions = try lines.map { try JSONDecoder().decode(ItemDescription.self, from: $0) }
        // Every file is a line, the record and its copy too.
        #expect(Set(descriptions.map(\.id)) == Set([first, second, record, copy].map(\.id.rawValue)))
        #expect(descriptions.map(\.captureDate).sorted(by: >) == descriptions.map(\.captureDate))
        let text = String(decoding: lines.joined(), as: UTF8.self)
        #expect(text.contains(#""url":"https://example.com/x/y""#))
        #expect(!text.contains(#"\/"#))
    }

    @Test func exportWritesToAFileHandleAndCountsTheItems() throws {
        let temporary = try TemporaryStore()
        _ = try temporary.store.save(Capture(content: .text("one")), reaction: like, method: .drop, date: date)
        _ = try temporary.store.save(Capture(content: .text("two")), reaction: like, method: .drop, date: date)
        let file = temporary.directory.appending(path: "export.jsonl")
        FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        let count = try ItemExport.write(temporary.store, to: handle)
        try handle.close()
        #expect(count == 2)
        let written = try String(contentsOf: file, encoding: .utf8)
        #expect(written.split(separator: "\n").count == 2)
    }
}
