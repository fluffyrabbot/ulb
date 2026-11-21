import AppKit
import SwiftUI
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// What an external reaction's record holds, in the history: under its own reaction,
/// and apart from what a person saved.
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

    @Test func theCatalogKeepsAnExternalReactionApartFromTheReactionsOfTheButton() throws {
        let temporary = try storeOfNotesAndLikes()
        let catalog = ReactionCatalog(store: temporary.store)
        #expect(catalog.reactions == reactions)
        #expect(catalog.buttonReactions == reactions)
        #expect(catalog.externalReactions.map(\.id) == ["x-like"])
        #expect(catalog.reaction("x-like")?.title == "Liked on X")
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

    @Test func whatWasLikedIsShownUnderItsOwnReactionAndNowhereAmongWhatWasSaved() throws {
        let temporary = try storeOfNotesAndLikes()
        let history = History(store: temporary.store)
        #expect(history.items.count == 5)
        #expect(titles(history.items(in: .all)) == ["second note", "first note"])
        #expect(history.count(in: .kind(.links)) == 0)
        #expect(history.count(in: .kind(.text)) == 2)
        // The sites are those of the saved items: the three likes add nothing to x.com.
        #expect(history.sites == [HistorySite(name: "example.com", itemCount: 1), HistorySite(name: "x.com", itemCount: 1)])
        #expect(history.count(in: .site("x.com")) == 1)

        history.section = .reaction("x-like")
        // A link is called by what it links to, not by the page it was found on.
        #expect(titles(history.visibleItems) == ["NASA on X: \"Landing\"", "NASA on X: \"Orbit\"", "NASA on X: \"Launch\""])
        history.searchText = "nasa orbit"
        #expect(titles(history.visibleItems) == ["NASA on X: \"Orbit\""])
        history.searchText = "home"
        #expect(history.visibleItems.count == 3, "the page a like was given on is searched too")
    }

    @Test func sessionsOfSavingAreNotJoinedByLikesAndTheRecordHasSittingsOfItsOwn() throws {
        let temporary = try storeOfNotesAndLikes()
        let history = History(store: temporary.store)
        history.grouping = .session
        // The notes are twenty minutes apart: one sitting, which the like between them is no part of.
        #expect(history.visibleGroups().map(\.items.count) == [2])

        history.section = .reaction("x-like")
        // The likes are at ten, forty and a hundred minutes: the first two are thirty
        // minutes apart, which is one sitting, and the third is another.
        #expect(history.visibleGroups().map(\.items.count) == [1, 2])
    }

    @Test func anItemMovedToAReactionOfTheButtonIsSavedAsAnyOtherAndNoNumberMovesIntoTheRecord() throws {
        let temporary = try storeOfNotesAndLikes()
        let history = History(store: temporary.store)
        history.section = .reaction("x-like")
        let liked = try #require(history.visibleItems.last)
        try history.move([liked], to: "star")
        #expect(history.count(in: .reaction("x-like")) == 2)
        #expect(history.count(in: .all) == 3)
        #expect(history.count(in: .kind(.links)) == 1)
        #expect(history.sites.first == HistorySite(name: "x.com", itemCount: 2))
        // Taking the like back on X leaves the item a person moved.
        #expect(try temporary.store.withdraw(.likeOnX, from: post(1)) == 0)

        // The numbers are the places on the button, which the record has none of.
        #expect(HistoryContent.reaction(numbered: "6", among: history.reactions) == nil)
        #expect(history.reactions.map(\.id) == reactions.map(\.id))

        try history.undo()
        #expect(history.count(in: .reaction("x-like")) == 3)
        #expect(history.count(in: .all) == 2)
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
