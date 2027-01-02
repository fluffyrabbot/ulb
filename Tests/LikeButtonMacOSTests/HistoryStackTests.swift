import AppKit
import Testing
import LikeButtonCore
@testable import LikeButtonHost
@testable import LikeButtonMacOS

/// Every save of one subject shown as one cell: what the cell stands for, what a section
/// is said to hold, and what the commands on a cell act on.
@MainActor
@Suite struct HistoryStackTests {
    private let reactions = Reaction.standard
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let post = URL(string: "https://x.com/someone/status/1234567890")!

    /// A store of one post kept twice and one note: the post's four pictures under the
    /// first reaction at one moment, a link to the post under the second an hour later,
    /// and the note under the first a day before.
    private func storeOfAPostKeptTwice() throws -> (TemporaryStore, History) {
        let temporary = try TemporaryStore()
        for number in 1...4 {
            try temporary.store.save(
                Capture(content: .image(Data([UInt8(number)]), typeIdentifier: "public.png"), title: "photo", pageURL: post),
                reaction: reactions[0], method: .browserExtension, date: start
            )
        }
        try temporary.store.save(
            Capture(content: .link(post), title: "thread"), reaction: reactions[1], method: .browserExtension,
            date: start.addingTimeInterval(3600)
        )
        try temporary.store.save(
            Capture(content: .text("note")), reaction: reactions[0], method: .clipboard, date: start.addingTimeInterval(-86400)
        )
        return (temporary, History(store: temporary.store))
    }

    private func item(_ id: String, reaction: ReactionID, at offset: TimeInterval) -> Item {
        Item(
            id: ItemID(rawValue: id), reactionIdentifier: reaction, payload: .image(fileName: (id as NSString).lastPathComponent),
            provenance: Provenance(method: .drop), captureDate: start.addingTimeInterval(offset)
        )
    }

    @Test func itemsOfOneSubjectAreOneCellWhereTheSubjectFirstComes() {
        let newest = item("star/c.png", reaction: "star", at: 300)
        let single = item("like/single.png", reaction: "like", at: 200)
        let second = item("like/Post 2.jpg", reaction: "like", at: 100)
        let tenth = item("like/Post 10.jpg", reaction: "like", at: 100)
        let first = item("like/Post.jpg", reaction: "like", at: 100)
        let subjects: [Item.ID: SubjectKey] = [
            newest.id: .address("a"), second.id: .address("a"), tenth.id: .address("a"), first.id: .address("a"),
        ]
        let (covers, stacks) = SubjectStack.cells(of: [single, tenth, newest, second, first]) { subjects[$0.id] ?? .item($0.id) }

        // The cells are in the order their subjects first come; a stack shows its newest save.
        #expect(covers == [single, newest])
        #expect(Array(stacks.keys) == [newest.id])
        let stack = stacks[newest.id]
        // The newest save first, and a save's files as their names count: 1, 2, 10.
        #expect(stack?.items == [newest, first, second, tenth])
        #expect(stack?.saveCount == 2)
        #expect(stack?.reactionIdentifiers == ["star", "like"])
        #expect(stack?.coverSave == [newest])
        #expect(stack?.summary == "4 files in 2 saves")

        // Nothing to gather gives the items back as they came.
        let apart = SubjectStack.cells(of: [single, newest]) { .item($0.id) }
        #expect(apart.covers == [single, newest] && apart.stacksByCoverID.isEmpty)
        #expect(SubjectStack(of: [single]) == nil)
        #expect(SubjectStack(of: [first, second])?.summary == "2 files")
        #expect(SubjectStack(of: [newest, first])?.summary == "Saved 2 times")
    }

    @Test func aPostKeptTwiceIsOneCellAndASectionHoldsAsManyAsItShows() async throws {
        let (temporary, history) = try storeOfAPostKeptTwice()
        await history.waitUntilShown()
        #expect(try temporary.store.items().count == 6)
        #expect(history.visibleItems.count == 2)
        let cover = try #require(history.visibleItems.first)
        #expect(cover.payload == .link(post))
        let stack = try #require(history.stack(of: cover))
        #expect(stack.items.count == 5 && stack.saveCount == 2)
        #expect(stack.items.dropFirst().map(\.reactionIdentifier) == Array(repeating: reactions[0].id, count: 4))
        #expect(stack.summary == "5 files in 2 saves")
        #expect(history.reactions(markingCellOf: cover).map(\.id) == [reactions[1].id, reactions[0].id])
        #expect(history.details(of: cover).hasSuffix(" · 5 files in 2 saves"))
        #expect(history.stackedItems(of: history.visibleItems).count == 6)
        // The note is a cell by itself.
        let note = try #require(history.visibleItems.last)
        #expect(history.stack(of: note) == nil)
        #expect(history.reactions(markingCellOf: note).map(\.id) == [reactions[0].id])
        #expect(!history.details(of: note).contains("files"))

        let sections: [HistorySection] = [
            .all, .reaction(reactions[0].id), .reaction(reactions[1].id), .kind(.images), .kind(.links), .kind(.text), .site("x.com"),
        ]
        for section in sections {
            history.section = section
            await history.waitUntilShown()
            #expect(history.count(in: section) == history.visibleItems.count, "\(section)")
        }
        #expect(history.count(in: .all) == 2)
        #expect(history.count(in: .site("x.com")) == 1)

        // Under one reaction a cell stands for the saves under it: here the four pictures of one save.
        history.section = .reaction(reactions[0].id)
        await history.waitUntilShown()
        #expect(history.visibleItems.count == 2)
        let firstPicture = try #require(history.visibleItems.first)
        let pictures = try #require(history.stack(of: firstPicture))
        #expect(pictures.summary == "4 files" && pictures.reactionIdentifiers == [reactions[0].id])
        history.section = .reaction(reactions[1].id)
        await history.waitUntilShown()
        #expect(history.visibleItems.map(\.payload) == [.link(post)])
        #expect(history.visibleItems.allSatisfy { history.stack(of: $0) == nil })
    }

    @Test func aSearchStacksOnlyWhatItFinds() async throws {
        let (temporary, history) = try storeOfAPostKeptTwice()
        history.searchText = "thread"
        await history.waitUntilShown()
        #expect(history.visibleItems.map(\.payload) == [.link(post)])
        let found = try #require(history.visibleItems.first)
        #expect(history.stack(of: found) == nil)
        #expect(HistoryActions.moveToTrashTitle(of: [found], in: history) == "Move to Trash")
        #expect(try temporary.store.items().count == 6)
    }

    @Test func aPictureSavedAgainIsOneCellByWhatItHolds() async throws {
        let temporary = try TemporaryStore()
        let picture = imageData(.png)
        try temporary.store.save(
            Capture(content: .image(picture, typeIdentifier: "public.png")), reaction: reactions[0], method: .drop, date: start
        )
        try temporary.store.save(
            Capture(content: .image(picture, typeIdentifier: "public.png")), reaction: reactions[2], method: .drop,
            date: start.addingTimeInterval(60)
        )
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        #expect(history.visibleItems.count == 1 && history.count(in: .all) == 1)
        let cover = try #require(history.visibleItems.first)
        #expect(cover.reactionIdentifier == reactions[2].id)
        #expect(history.stack(of: cover)?.summary == "Saved 2 times")
        #expect(history.reactions(markingCellOf: cover).map(\.id) == [reactions[2].id, reactions[0].id])
        // Each save is still a file of its own under its own reaction.
        #expect(Set(try temporary.store.items().map(\.reactionIdentifier)) == [reactions[0].id, reactions[2].id])
        history.section = .reaction(reactions[0].id)
        await history.waitUntilShown()
        #expect(history.visibleItems.count == 1)
        #expect(history.visibleItems.allSatisfy { history.stack(of: $0) == nil })
    }

    @Test func theTrashTakesOnlyTheCoverSaveOfACellAndUndoBringsItBack() async throws {
        let (temporary, history) = try storeOfAPostKeptTwice()
        await history.waitUntilShown()
        let cover = try #require(history.visibleItems.first)
        let note = try #require(history.visibleItems.last)
        // SubjectStack is strictly visual: default Delete targets only the cover save (1 link),
        // leaving the other save's 4 pictures in reactions[0] untouched.
        #expect(HistoryActions.moveToTrashTitle(of: [cover], in: history) == "Move to Trash")
        #expect(HistoryActions.moveToTrashTitle(of: [cover, note], in: history) == "Move to Trash")
        #expect(HistoryActions.moveToTrashTitle(of: [note], in: history) == "Move to Trash")

        history.select(cover.id)
        try await history.remove(history.selectedItems)
        #expect(try temporary.store.items().count == 5)
        let trash = temporary.directory.appending(path: "Trash").path(percentEncoded: false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash).count == 1)

        try await history.undo()
        #expect(try temporary.store.items().count == 6)
        #expect(history.visibleItems.count == 2)
        let restored = try #require(history.visibleItems.first)
        #expect(history.stack(of: restored)?.items.count == 5)
        #expect(history.selection == [restored.id])

        // Stepping to a specific file inside a stack in Review and deleting removes ONLY that file.
        history.beginReview()
        await history.waitUntilShown()
        #expect(history.reviewFile(by: 1))
        let steppedFile = try #require(history.reviewedFile)
        #expect(steppedFile.id != restored.id)
        try await history.removeReviewedItem()
        let remainingAfterReviewDelete = try temporary.store.items()
        #expect(remainingAfterReviewDelete.count == 5)
        #expect(!remainingAfterReviewDelete.contains(where: { $0.id == steppedFile.id }))
        #expect(remainingAfterReviewDelete.contains(where: { $0.id == restored.id }))
    }

    @Test func movingACellMovesTheSaveItShowsWithEveryFileOfIt() async throws {
        let (temporary, history) = try storeOfAPostKeptTwice()
        await history.waitUntilShown()
        let cover = try #require(history.visibleItems.first)
        try await history.move([cover], to: reactions[3].id)
        // The link went; the pictures of the other save stayed where they were.
        var kept = try temporary.store.items()
        #expect(kept.count == 6)
        #expect(kept.filter { $0.payload == .link(post) }.map(\.reactionIdentifier) == [reactions[3].id])
        #expect(kept.count { $0.reactionIdentifier == reactions[0].id } == 5)
        #expect(history.visibleItems.count == 2)
        let moved = try #require(history.visibleItems.first)
        #expect(moved.reactionIdentifier == reactions[3].id)
        #expect(history.stack(of: moved)?.items.count == 5)
        #expect(history.selection == [moved.id])

        // Under their reaction the pictures are the save shown, and all four go together.
        history.section = .reaction(reactions[0].id)
        await history.waitUntilShown()
        let pictures = try #require(history.visibleItems.first)
        #expect(history.stack(of: pictures)?.items.count == 4)
        try await history.move([pictures], to: reactions[2].id)
        kept = try temporary.store.items()
        #expect(kept.count == 6)
        #expect(kept.count { $0.reactionIdentifier == reactions[2].id } == 4)
        #expect(kept.filter { $0.reactionIdentifier == reactions[0].id }.map(\.payload) == [.text("note")])
        // One Undo puts all four back.
        try await history.undo()
        #expect(try temporary.store.items().count { $0.reactionIdentifier == reactions[0].id } == 5)
    }

    @Test func aReviewStepsThroughTheFilesOfACell() async throws {
        let (temporary, history) = try storeOfAPostKeptTwice()
        await history.waitUntilShown()
        let cover = try #require(history.visibleItems.first)
        let stack = try #require(history.stack(of: cover))
        history.beginReview()
        await history.waitUntilShown()
        #expect(history.reviewedItem == cover && history.reviewedFile == cover)
        #expect(history.reviewedFiles == stack.items)
        #expect(history.reviewedFilePosition.map { [$0.place, $0.count] } == [1, 5])
        #expect(history.reviewFile(by: 1))
        #expect(history.reviewedFile == stack.items[1])
        // The cell reviewed and selected is still the one cell.
        #expect(history.reviewedItem == cover && history.selection == [cover.id])
        #expect(history.reviewPosition.map { [$0.place, $0.count] } == [1, 2])
        for _ in 0..<9 { history.reviewFile(by: 1) }
        #expect(history.reviewedFilePosition.map { [$0.place, $0.count] } == [5, 5])
        for _ in 0..<9 { history.reviewFile(by: -1) }
        #expect(history.reviewedFilePosition.map { [$0.place, $0.count] } == [1, 5])

        // An item that is no stack has no files to step through.
        history.reviewFile(by: 2)
        history.review(by: 1)
        #expect(history.reviewedFile == history.visibleItems.last)
        #expect(history.reviewedFiles.count == 1 && history.reviewedFilePosition == nil)
        #expect(!history.reviewFile(by: 1))
        #expect(try temporary.store.items().count == 6)

        // The file shown is told by its place, its reaction and when it was saved.
        let saved = History.savedText(of: stack.items[1].captureDate)
        #expect(ReviewControls.fileCaption(of: stack.items[1], place: 2, count: 5, reactionTitle: reactions[0].title)
            == "File 2 of 5 · \(reactions[0].title) · \(saved)")
        #expect(ReviewControls.fileCaption(of: stack.items[1], place: 2, count: 5, reactionTitle: nil) == "File 2 of 5 · \(saved)")

        let keys = ReviewKey.legend(undoTitle: nil, isBrief: false, hasFiles: true)
        #expect(keys.map(\.symbol) == ["→", "←", "⌫", "↑↓", "space", "↩", "esc"])
        #expect(keys.map(\.title) == ["Keep", "Back", "Trash", "Files", "Quick Look", "Open", "Done"])
        #expect(Set(keys.map(\.id)).count == keys.count)
    }

    @Test func reviewDiscordSendTargetsTheSteppedToFileInAStack() async throws {
        let (temporary, _) = try storeOfAPostKeptTwice()
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let webhooks = DiscordWebhookController(settings: settings) { _, _ in
            .unsent(reason: "test")
        }
        let history = History(
            store: temporary.store,
            catalog: ReactionCatalog(store: temporary.store, settings: settings),
            webhooks: webhooks
        )
        await history.waitUntilShown()
        let cover = try #require(history.visibleItems.first)
        let stack = try #require(history.stack(of: cover))
        history.beginReview()
        await history.waitUntilShown()
        #expect(history.reviewFile(by: 1))
        #expect(history.reviewedFile == stack.items[1])

        #expect(history.beginDiscordSendForReviewedFile())
        #expect(history.pendingDiscordSend?.content == DiscordSendRequest.Content.items([stack.items[1]]))
    }

    @Test func historyGroupingKeepsHashAndHashbangRoutesSeparateAndStacksTrackingVariants() async throws {
        let temporary = try TemporaryStore()
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let addresses = [
            "https://shop.example/#/a",
            "https://www.shop.example/?utm_source=feed#/a?fbclid=xyz",
            "https://shop.example/#/b",
            "https://shop.example/#!/a",
            "https://shop.example/#!/b",
        ]
        for (idx, raw) in addresses.enumerated() {
            let url = try #require(URL(string: raw))
            _ = try temporary.store.save(
                Capture(content: .link(url), title: "Item \(idx)"),
                reaction: reactions[idx % 2],
                method: .archiveImport,
                date: baseDate.addingTimeInterval(Double(idx) * 10)
            )
        }
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let history = History(store: temporary.store, catalog: ReactionCatalog(store: temporary.store, settings: settings))
        await history.waitUntilShown()
        // Five saves across four distinct SPA routes: `#/a` + tracked `#/a` stack into one cell;
        // `#/b`, `#!/a`, and `#!/b` each remain separate cells.
        #expect(history.visibleItems.count == 4)
        let index = HistoryIndex(items: try temporary.store.items(), externalReactionIDs: [])
        #expect(index.count(in: .all, groups: []) == 4)
        let routeACover = try #require(history.visibleItems.first { index.subjectKey(of: $0) == .address("https://shop.example/#/a") })
        #expect(history.stack(of: routeACover)?.items.count == 2)
    }
}
