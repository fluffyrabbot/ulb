import AppKit
import SwiftUI
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// What an external reaction's record holds, in the history: among everything else,
/// and under its own reaction.
@MainActor
@Suite struct HistoryExternalReactionTests {
    private let reactions = Reaction.standard
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func post(_ number: Int) -> ExternalReaction.Subject {
        ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/\(number)")!, key: "\(number)")
    }

    /// Two notes saved from pages, twenty minutes apart, and three likes on X given in
    /// the minutes between and after them.
    private func storeOfNotesAndLikes() throws -> TemporaryStore {
        let temporary = try TemporaryStore()
        try temporary.store.save(
            Capture(content: .text("first note"), pageURL: URL(string: "https://example.com/a")), reaction: reactions[0],
            method: .browserExtension, date: start
        )
        try temporary.store.save(
            Capture(content: .text("second note"), pageURL: URL(string: "https://x.com/NASA/status/9")), reaction: reactions[1],
            method: .browserExtension, date: start.addingTimeInterval(20 * 60)
        )
        for (index, minutes) in [10.0, 40.0, 100.0].enumerated() {
            try temporary.store.record(
                .likeOnX, givenTo: post(index + 1), title: "NASA on X: \"\(["Launch", "Orbit", "Landing"][index])\"",
                pageURL: URL(string: "https://x.com/home"), pageTitle: "Home / X", date: start.addingTimeInterval(minutes * 60)
            )
        }
        return temporary
    }

    private func titles(_ items: [Item]) -> [String] {
        items.map { History.title(of: $0) }
    }

    @Test func theCatalogKeepsAnExternalReactionApartFromTheReactionsOfTheButton() async throws {
        let temporary = try storeOfNotesAndLikes()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        #expect(catalog.reactions == reactions)
        #expect(catalog.buttonReactions == reactions)
        #expect(catalog.externalReactions.map(\.id) == ["x-like"])
        #expect(catalog.reaction("x-like")?.title == "Liked on X")
        // Its items are counted with the rest when the store is read.
        let history = History(store: temporary.store, catalog: catalog)
        await history.waitUntilShown()
        #expect(catalog.itemCounts["x-like"] == 3)

        // One made while the application runs is read with the rest.
        try temporary.store.removeReaction("x-like")
        catalog.reload()
        #expect(catalog.externalReactions.isEmpty)
        var changes = 0
        catalog.observe { changes += 1 }
        try temporary.store.record(.likeOnX, givenTo: post(1), date: start)
        catalog.reload()
        #expect(catalog.externalReactions.map(\.id) == ["x-like"])
        #expect(catalog.reactions == reactions)
        #expect(changes == 1)
        // Its title is taken, though it is not on the button.
        #expect(catalog.problem(emoji: nil, title: "liked on x", of: reactions[0]) == .duplicateTitle("Liked on X"))
    }

    @Test func whatWasLikedIsInTheHistoryAsWhatWasSavedIsAndUnderItsOwnReaction() async throws {
        let temporary = try storeOfNotesAndLikes()
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        #expect(history.items.count == 5)
        // Newest first, the likes among the notes by when each was given.
        #expect(titles(history.items(in: .all)) == [
            "NASA on X: \"Landing\"", "NASA on X: \"Orbit\"", "second note", "NASA on X: \"Launch\"", "first note",
        ])
        #expect(history.count(in: .kind(.links)) == 3)
        #expect(history.count(in: .kind(.text)) == 2)
        // A like is of the site it was given on, as a save is of the page it was made on.
        #expect(history.sites == [HistorySite(name: "x.com", itemCount: 4), HistorySite(name: "example.com", itemCount: 1)])

        history.section = .reaction("x-like")
        await history.waitUntilShown()
        // A link is called by what it links to, not by the page it was found on.
        #expect(titles(history.visibleItems) == ["NASA on X: \"Landing\"", "NASA on X: \"Orbit\"", "NASA on X: \"Launch\""])
        history.searchText = "nasa orbit"
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == ["NASA on X: \"Orbit\""])
        history.searchText = "home"
        await history.waitUntilShown()
        #expect(history.visibleItems.count == 3, "the page a like was given on is searched too")
    }

    /// A like recorded while the history is open, as the browser's host does it from
    /// another process: reading the store again shows it, and its reaction with it.
    @Test func aLikeRecordedWhileTheHistoryIsOpenIsShownWhenTheStoreIsReadAgain() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.save(Capture(content: .text("a note")), reaction: reactions[0], method: .drop, date: start)
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(store: temporary.store, catalog: catalog)
        await history.waitUntilShown()
        #expect(catalog.externalReactions.isEmpty)
        #expect(history.count(in: .all) == 1)

        try temporary.store.record(.likeOnX, givenTo: post(1), title: "NASA on X: \"Launch\"", date: start.addingTimeInterval(60))
        // What the application does when the store's folder changes or the host says it
        // stored something: its session reads the store for the history and the catalog.
        history.reload()
        await history.waitUntilShown()
        #expect(catalog.externalReactions.map(\.id) == ["x-like"])
        #expect(titles(history.items(in: .all)) == ["NASA on X: \"Launch\"", "a note"])
        #expect(history.count(in: .reaction("x-like")) == 1)
        #expect(history.reaction(of: history.items[0])?.title == "Liked on X")

        // Taken back on X, it leaves the history the same way.
        #expect(try temporary.store.withdraw(.likeOnX, from: post(1)) == 1)
        history.reload()
        await history.waitUntilShown()
        #expect(titles(history.items(in: .all)) == ["a note"])
    }

    @Test func aSittingIsOfWhatWasSavedAndWhatWasLikedAlike() async throws {
        let temporary = try storeOfNotesAndLikes()
        let history = History(store: temporary.store)
        history.grouping = .session
        await history.waitUntilShown()
        // At 0, 10, 20 and 40 minutes: one sitting. The like at a hundred is another.
        #expect(history.visibleGroups.map(\.items.count) == [1, 4])

        history.section = .reaction("x-like")
        await history.waitUntilShown()
        // The same sittings, of which the record shows its own items.
        #expect(history.visibleGroups.map(\.items.count) == [1, 2])
    }

    /// Filed under a reaction of the button, a record is copied there: the record still
    /// holds every like and is still withdrawn when the like is taken back on X, the copy
    /// is the person's own and stays, and everything but the record's section shows the
    /// copy alone, so the thing filed is shown once.
    @Test func aRecordFiledUnderAReactionOfTheButtonIsCopiedThereAndShownOnce() async throws {
        let temporary = try storeOfNotesAndLikes()
        let history = History(store: temporary.store)
        history.section = .reaction("x-like")
        await history.waitUntilShown()
        let liked = try #require(history.visibleItems.last)
        history.selection = [liked.id]
        try await history.move([liked], to: "star")
        #expect(history.count(in: .reaction("x-like")) == 3)
        #expect(history.count(in: .reaction("star")) == 1)
        // The record stays selected, where the window still shows it.
        #expect(history.selection == [liked.id])
        let copy = try #require(history.items(in: .reaction("star")).first)
        #expect(copy.payload == liked.payload)
        #expect(copy.provenance == liked.provenance)
        #expect(copy.captureDate == liked.captureDate)
        #expect((copy.id.rawValue as NSString).lastPathComponent == (liked.id.rawValue as NSString).lastPathComponent)

        // Shown once among all items, its kind and its site: as the copy.
        #expect(history.count(in: .all) == 5)
        #expect(history.items(in: .all).contains(copy))
        #expect(!history.items(in: .all).contains(liked))
        #expect(history.count(in: .kind(.links)) == 3)
        #expect(history.sites == [HistorySite(name: "x.com", itemCount: 4), HistorySite(name: "example.com", itemCount: 1)])
        #expect(history.undoTitle == "Undo Copy to Favorite")

        // Taking the like back on X withdraws the record and leaves the copy.
        #expect(try temporary.store.withdraw(.likeOnX, from: post(1)) == 1)
        history.reload()
        await history.waitUntilShown()
        #expect(history.count(in: .reaction("x-like")) == 2)
        #expect(history.items(in: .all).contains { $0.id == copy.id })
    }

    /// Undo takes the copy back to the Trash, and the record is shown among all items again.
    @Test func undoTakesBackTheCopyOfARecordAndRedoPutsItBack() async throws {
        let temporary = try storeOfNotesAndLikes()
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        let liked = try #require(history.items(in: .reaction("x-like")).last)
        try await history.move([liked], to: "star")
        try await history.undo()
        #expect(history.count(in: .reaction("star")) == 0)
        #expect(history.count(in: .reaction("x-like")) == 3)
        #expect(history.items(in: .all).contains(liked))
        try await history.redo()
        #expect(history.count(in: .reaction("star")) == 1)
        #expect(!history.items(in: .all).contains(liked))
        #expect(history.count(in: .all) == 5)
    }

    /// An item saved by hand and a record filed together are one command: the item moves,
    /// the record is copied, and one Undo takes back both.
    @Test func anItemAndARecordFiledTogetherAreMovedAndCopiedAndTakenBackAsOne() async throws {
        let temporary = try storeOfNotesAndLikes()
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        let note = try #require(history.items(in: .reaction(reactions[0].id)).first)
        let liked = try #require(history.items(in: .reaction("x-like")).first)
        try await history.move([note, liked], to: "star")
        #expect(history.count(in: .reaction(reactions[0].id)) == 0)
        #expect(history.count(in: .reaction("x-like")) == 3)
        #expect(history.count(in: .reaction("star")) == 2)
        #expect(history.undoTitle == "Undo Move of 2 Items to Favorite")
        try await history.undo()
        #expect(history.count(in: .reaction(reactions[0].id)) == 1)
        #expect(history.count(in: .reaction("star")) == 0)
        #expect(history.count(in: .reaction("x-like")) == 3)
        #expect(history.undoTitle == nil)
    }

    /// In a review of the record, a number files the item and goes on to the next, which
    /// the record still holds; the numbers are the places on the button, which the
    /// record has none of.
    @Test func aNumberInAReviewOfTheRecordCopiesTheItemAndGoesOn() async throws {
        let temporary = try storeOfNotesAndLikes()
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        history.beginReview(of: .reaction("x-like"))
        await history.waitUntilShown()
        let first = try #require(history.reviewedItem)
        try await history.moveReviewedItem(to: "star")
        #expect(history.reviewedItem != first)
        #expect(history.reviewedItem == history.visibleItems[1])
        #expect(history.count(in: .reaction("x-like")) == 3)
        #expect(history.count(in: .reaction("star")) == 1)
        #expect(HistoryContent.reaction(numbered: "6", among: history.reactions) == nil)
        #expect(history.reactions.map(\.id) == reactions.map(\.id))
    }

    /// The store's copy: the record and its date go with it, and it never replaces a file.
    @Test func aCopyKeepsItsRecordAndTakesTheFirstFreeName() throws {
        let temporary = try storeOfNotesAndLikes()
        let liked = try #require(try temporary.store.items().first { $0.reactionIdentifier == "x-like" })
        let first = try temporary.store.copy(liked, to: "star")
        let second = try temporary.store.copy(liked, to: "star")
        #expect(first.provenance == liked.provenance && second.provenance == liked.provenance)
        #expect(first.captureDate == liked.captureDate)
        let name = (liked.id.rawValue as NSString).lastPathComponent as NSString
        #expect((second.id.rawValue as NSString).lastPathComponent == "\(name.deletingPathExtension) 2.\(name.pathExtension)")
        #expect(try temporary.store.items().filter { $0.reactionIdentifier == "x-like" }.count == 3)
    }

    @Test func aLinkIsCalledByItsOwnTitleAndAnythingElseByItsPages() {
        func item(_ payload: Item.Payload, _ provenance: Provenance) -> Item {
            Item(id: "❤️ Love/2026-11-20 18.40 name.webloc", reactionIdentifier: "heart", payload: payload, provenance: provenance, captureDate: start)
        }
        let both = Provenance(method: .externalReaction, title: "NASA on X", pageTitle: "Home / X")
        #expect(History.title(of: item(.link(post(1).address), both)) == "NASA on X")
        #expect(History.title(of: item(.link(post(1).address), Provenance(method: .browserExtension, pageTitle: "Home / X"))) == "Home / X")
        #expect(History.title(of: item(.image(fileName: "a.png"), both)) == "Home / X")
        #expect(History.title(of: item(.link(post(1).address), Provenance(method: .drop))) == "name")
    }

    /// The sidebar with the record's section, drawn for inspection.
    @Test func theSidebarListsTheRecordUnderItsOwnHeading() async throws {
        let temporary = try storeOfNotesAndLikes()
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        let hosting = NSHostingView(rootView: HistorySidebar(history: history).frame(width: 220, height: 520))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 520), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["LIKE_BUTTON_RENDER_DIRECTORY"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "history-sidebar-given-elsewhere.png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        }
        #expect(history.catalog.externalReactions.count == 1)
        #expect(history.count(in: .reaction("x-like")) == 3)
    }
}
