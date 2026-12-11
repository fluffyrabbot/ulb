import AppKit
import SwiftUI
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// Reactions shown together in the sidebar: a row dropped on another makes a group of
/// the two, the group shows what each holds, and its menu parts them again.
@MainActor
@Suite struct HistoryReactionGroupTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A store of one note and five recorded reactions: two likes on X and one on
    /// Bluesky, a bookmark on X and a star on GitHub, a minute apart in that order.
    private func storeOfReactions() throws -> TemporaryStore {
        let temporary = try TemporaryStore()
        try temporary.store.save(Capture(content: .text("a note")), reaction: Reaction.standard[0], method: .clipboard, date: start)
        let given: [(ExternalReaction, String)] = [
            (.likeOnX, "https://x.com/NASA/status/1"), (.likeOnX, "https://x.com/NASA/status/2"),
            (.likeOnBluesky, "https://bsky.app/profile/nasa.gov/post/3abc"), (.bookmarkOnX, "https://x.com/NASA/status/3"),
            (.starOnGitHub, "https://github.com/swiftlang/swift"),
        ]
        for (index, (external, address)) in given.enumerated() {
            let subject = try #require(external.subject(at: URL(string: address)!))
            try temporary.store.record(external, givenTo: subject, title: "Given \(index + 1)", date: start.addingTimeInterval(Double(index + 1) * 60))
        }
        return temporary
    }

    private func titles(_ items: [Item]) -> [String] {
        items.map { History.title(of: $0) }
    }

    /// The sidebar by itself in a window, laid out but never shown.
    private func sidebar(of history: History, height: CGFloat = 560) async throws -> (NSWindow, NSView) {
        let size = NSSize(width: 230, height: height)
        let hosting = NSHostingView(rootView: HistorySidebar(history: history).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        return (window, hosting)
    }

    /// The rows that take a drop, from the top: the button's reactions, then what is
    /// listed under Given Elsewhere.
    private func dropDestinations(in window: NSWindow) throws -> [NSView] {
        var destinations: [NSView] = []
        func collect(_ view: NSView) {
            if view.registeredDraggedTypes.contains(NSPasteboard.PasteboardType("public.data")) {
                destinations.append(view)
            }
            view.subviews.forEach(collect)
        }
        collect(try #require(window.contentView))
        return destinations.sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }

    /// The rows that take a drop once the sidebar has laid out as many as expected,
    /// which it does a moment after what it lists changes; as they are when it has not.
    private func dropDestinations(in window: NSWindow, count: Int) async throws -> [NSView] {
        for _ in 0..<40 {
            if try dropDestinations(in: window).count == count { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return try dropDestinations(in: window)
    }

    /// Waits for what a drop does after it returns: the data is read, and the change made, a moment later.
    private func wait(until isDone: () -> Bool) async throws {
        for _ in 0..<40 where !isDone() { try await Task.sleep(for: .milliseconds(100)) }
    }

    /// Drops data of the given type on a view, as a drag session does. Returns whether it was taken.
    private func drop(_ data: Data, ofType type: String, on view: NSView, in window: NSWindow) async throws -> Bool {
        let pasteboard = temporaryPasteboard([(NSPasteboard.PasteboardType(type), data)])
        defer { pasteboard.releaseGlobally() }
        let frame = view.convert(view.bounds, to: nil)
        let drag = DragStub(pasteboard: pasteboard, location: NSPoint(x: frame.midX, y: frame.midY), window: window)
        let destination: any NSDraggingDestination = view
        _ = destination.draggingEntered?(drag)
        _ = destination.draggingUpdated?(drag)
        let taken = destination.performDragOperation?(drag) ?? false
        try await Task.sleep(for: .milliseconds(300))
        return taken
    }

    private func render(_ view: NSView, named name: String) throws -> NSBitmapImageRep {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["LIKE_BUTTON_RENDER_DIRECTORY"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "\(name).png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        }
        return bitmap
    }

    @Test func aGroupIsListedWhereTheFirstOfItsReactionsWasAndShowsWhatEachHolds() async throws {
        let temporary = try storeOfReactions()
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        let listed = history.catalog.externalReactions.map(\.id)
        #expect(Set(listed) == ["x-like", "bluesky-like", "x-bookmark", "github-star"])
        #expect(history.externalReactionEntries.map(\.id) == listed.map { .reaction($0) })

        try history.groupReactions(["bluesky-like"], with: "x-like")
        await history.waitUntilShown()
        let group = try #require(history.catalog.groups.first)
        let entries = history.externalReactionEntries
        // One row for the two, where the first of them in the list was, and the others as before.
        let place = try #require(listed.firstIndex { ["x-like", "bluesky-like"].contains($0) })
        #expect(entries.count == 3 && entries[place].id == .group(group.id))
        #expect(entries.map(\.id).filter { $0 != .group(group.id) } == listed.filter { !["x-like", "bluesky-like"].contains($0) }.map { .reaction($0) })
        #expect(entries[place].title == "Likes")
        #expect(entries[place].reactionIdentifiers == ["x-like", "bluesky-like"])

        // The group shows what both hold, newest first, and each still shows its own.
        #expect(history.count(in: .group(group.id)) == 3)
        history.section = .group(group.id)
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == ["Given 3", "Given 2", "Given 1"])
        #expect(history.visibleItems.map(\.reactionIdentifier) == ["bluesky-like", "x-like", "x-like"])
        #expect(history.count(in: .reaction("x-like")) == 2 && history.count(in: .reaction("bluesky-like")) == 1)
        #expect(history.count(in: .all) == 6)
        // A search looks through the group as through any section.
        history.searchText = "bsky.app"
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == ["Given 3"])
    }

    /// Whether the list drags each of its rows, from the top, as reactions of the sidebar.
    private func listDragsReactions(in window: NSWindow) throws -> [Bool] {
        var outlines: [NSOutlineView] = []
        func collect(_ view: NSView) {
            if let outline = view as? NSOutlineView { outlines.append(outline) }
            view.subviews.forEach(collect)
        }
        collect(try #require(window.contentView))
        let outline = try #require(outlines.first)
        let source = try #require(outline.dataSource)
        let type = NSPasteboard.PasteboardType(History.draggedReactionsType.identifier)
        return (0..<outline.numberOfRows).map { row in
            guard let item = outline.item(atRow: row),
                  let writer = source.outlineView?(outline, pasteboardWriterForItem: item)
            else { return false }
            return writer.writableTypes(for: NSPasteboard(name: .drag)).contains(type)
        }
    }

    /// The list itself drags a row given elsewhere, so that a click on one still chooses
    /// it: a drag of SwiftUI's own over a row of a list takes the click from the list.
    @Test func theListDragsEachRowGivenElsewhereAndNoOther() async throws {
        let temporary = try storeOfReactions()
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        try history.groupReactions(["bluesky-like"], with: "x-like")
        await history.waitUntilShown()
        let (window, _) = try await sidebar(of: history)
        let dragged = try listDragsReactions(in: window)
        // A row for the group and one for each of the other two given elsewhere, one after
        // another below the button's reactions; nothing else.
        #expect(dragged.filter { $0 }.count == history.externalReactionEntries.count)
        #expect(history.externalReactionEntries.count == 3)
        let first = try #require(dragged.firstIndex(of: true))
        #expect(dragged[first..<(first + 3)].allSatisfy { $0 })
        #expect(first > history.reactions.count)
    }

    @Test func aRowDroppedOnAnotherShowsTheTwoTogetherAndTheMenuPartsThem() async throws {
        let temporary = try storeOfReactions()
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        let (window, _) = try await sidebar(of: history)
        let type = History.draggedReactionsType.identifier
        let external = history.catalog.externalReactions.map(\.id)
        let buttonCount = history.reactions.count

        // Every reaction of the button and every one given elsewhere has a row that takes a drop.
        var rows = try dropDestinations(in: window)
        #expect(rows.count == buttonCount + external.count)
        func row(of identifier: ExternalReactionEntry.EntryID) throws -> NSView {
            rows[buttonCount + (try #require(history.externalReactionEntries.firstIndex { $0.id == identifier }))]
        }

        // The likes on Bluesky dropped on the likes on X.
        #expect(try await drop(history.draggedReactionsData(["bluesky-like"]), ofType: type, on: try row(of: .reaction("x-like")), in: window))
        try await wait { !history.catalog.groups.isEmpty }
        let likes = try #require(history.catalog.groups.first)
        #expect(likes.members == ["x-like", "bluesky-like"])
        #expect(temporary.store.reactionGroups() == [likes])
        // Closed, the group is one row where there were two.
        rows = try await dropDestinations(in: window, count: buttonCount + external.count - 1)
        #expect(rows.count == buttonCount + external.count - 1)

        // The bookmarks on X dropped on the group's row join it.
        #expect(try await drop(history.draggedReactionsData(["x-bookmark"]), ofType: type, on: try row(of: .group(likes.id)), in: window))
        try await wait { history.catalog.groups.first?.members.count == 3 }
        #expect(history.catalog.groups.map(\.members) == [["x-like", "bluesky-like", "x-bookmark"]])
        #expect(history.entry(ofGroup: likes.id)?.title == "Liked on X and 2 more")

        // A row of the button's reactions takes no row, and a row here takes no item:
        // an item is filed where it was given.
        rows = try await dropDestinations(in: window, count: buttonCount + external.count - 2)
        #expect(rows.count == buttonCount + external.count - 2)
        #expect(try await !drop(history.draggedReactionsData(["github-star"]), ofType: type, on: rows[0], in: window))
        let note = try #require(history.items.first { $0.reactionIdentifier == Reaction.standard[0].id })
        #expect(try await !drop(history.draggedItemsData(startingAt: note), ofType: History.draggedItemsType.identifier, on: try row(of: .reaction("github-star")), in: window))
        #expect(history.catalog.groups.map(\.members) == [["x-like", "bluesky-like", "x-bookmark"]])
        #expect(try temporary.store.items().first { $0.id == note.id }?.reactionIdentifier == Reaction.standard[0].id)

        // Data that names no such reaction groups nothing.
        #expect(try await drop(Data(#"["heart","nothing"]"#.utf8), ofType: type, on: try row(of: .reaction("github-star")), in: window))
        #expect(history.catalog.groups.map(\.members) == [["x-like", "bluesky-like", "x-bookmark"]])

        // The menu takes one out, and parts the rest.
        HistoryActions.removeReactionFromGroup(try #require(history.catalog.reaction("x-bookmark")), in: history)
        await history.waitUntilShown()
        #expect(history.catalog.groups.map(\.members) == [["x-like", "bluesky-like"]])
        HistoryActions.removeReactionGroup(likes, in: history)
        await history.waitUntilShown()
        #expect(history.catalog.groups.isEmpty && temporary.store.reactionGroups().isEmpty)
        #expect(try await dropDestinations(in: window, count: buttonCount + external.count).count == buttonCount + external.count)
        // Nothing was moved by any of it.
        #expect(try temporary.store.items().count == 6)
        #expect(history.count(in: .reaction("x-like")) == 2)
    }

    @Test func theWindowGoesOnShowingWhatItShowedWhenAGroupIsMadeJoinedOrParted() async throws {
        let temporary = try storeOfReactions()
        let history = History(store: temporary.store)
        await history.waitUntilShown()

        // The reaction shown stays shown when it joins a group.
        history.section = .reaction("bluesky-like")
        await history.waitUntilShown()
        HistoryActions.groupReactions(["bluesky-like"], with: "x-like", in: history)
        await history.waitUntilShown()
        #expect(history.section == .reaction("bluesky-like"))
        let likes = try #require(history.catalog.groups.first)

        // A group shown that is dropped on another row gives way to the group it joins.
        history.section = .group(likes.id)
        await history.waitUntilShown()
        HistoryActions.groupReactions(likes.members, with: "github-star", in: history)
        await history.waitUntilShown()
        let joined = try #require(history.catalog.groups.first)
        #expect(history.catalog.groups.count == 1 && joined.id != likes.id)
        #expect(joined.members == ["github-star", "x-like", "bluesky-like"])
        #expect(history.section == .group(joined.id))
        #expect(history.visibleItems.count == 4)

        // Taking one out of a group of three leaves the group shown.
        HistoryActions.removeReactionFromGroup(try #require(history.catalog.reaction("github-star")), in: history)
        await history.waitUntilShown()
        #expect(history.section == .group(joined.id))
        // Taking one out of a group of two leaves no group: the other is shown.
        HistoryActions.removeReactionFromGroup(try #require(history.catalog.reaction("x-like")), in: history)
        await history.waitUntilShown()
        #expect(history.catalog.groups.isEmpty)
        #expect(history.section == .reaction("bluesky-like"))

        // A group parted shows the first of its reactions.
        HistoryActions.groupReactions(["x-bookmark"], with: "x-like", in: history)
        await history.waitUntilShown()
        let onX = try #require(history.catalog.groups.first)
        #expect(history.entry(ofGroup: onX.id)?.title == "X")
        history.section = .group(onX.id)
        await history.waitUntilShown()
        HistoryActions.removeReactionGroup(onX, in: history)
        await history.waitUntilShown()
        #expect(history.section == .reaction("x-like"))

        // A group parted by another copy of the application is no section when the store is read again.
        HistoryActions.groupReactions(["x-bookmark"], with: "x-like", in: history)
        await history.waitUntilShown()
        let again = try #require(history.catalog.groups.first)
        history.section = .group(again.id)
        await history.waitUntilShown()
        try ItemStore(rootDirectory: temporary.store.rootDirectory).removeReactionGroup(again.id)
        history.catalog.reload()
        history.reload()
        await history.waitUntilShown()
        #expect(history.section == .all)
    }

    @Test func aGroupIsDrawnAsOneRowWithItsReactionsUnderItWhenOneOfThemIsShown() async throws {
        let temporary = try storeOfReactions()
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        let buttonCount = history.reactions.count
        let (window, hosting) = try await sidebar(of: history)
        let apart = try render(hosting, named: "history-groups-apart")

        try history.groupReactions(["bluesky-like"], with: "x-like")
        await history.waitUntilShown()
        let group = try #require(history.catalog.groups.first)
        history.section = .group(group.id)
        await history.waitUntilShown()
        try await Task.sleep(for: .milliseconds(400))
        let closed = try render(hosting, named: "history-groups-closed")
        // Two rows became one.
        #expect(try await dropDestinations(in: window, count: buttonCount + 3).count == buttonCount + 3)

        // Showing one of its reactions opens the group: the row of what is shown is never out of sight.
        history.section = .reaction("bluesky-like")
        await history.waitUntilShown()
        try await Task.sleep(for: .milliseconds(600))
        let open = try render(hosting, named: "history-groups-open")
        #expect(try await dropDestinations(in: window, count: buttonCount + 3 + 2).count == buttonCount + 3 + 2)

        func differs(_ one: NSBitmapImageRep, _ other: NSBitmapImageRep) -> Bool {
            one.representation(using: .png, properties: [:]) != other.representation(using: .png, properties: [:])
        }
        #expect(differs(apart, closed) && differs(closed, open))
    }

    @Test func aGroupWithNothingInItSaysHowSomethingComesToBeThere() throws {
        let notice = EmptySectionNotice(of: .group("group-a"), reaction: { _ in nil })
        #expect(notice.title == "Nothing in this group yet")
        #expect(notice.folderReaction == nil)
    }
}
