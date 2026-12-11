import AppKit
import SwiftUI
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// A review as the history's window gives it: started, gone through and ended from the
/// keyboard, and drawn for each kind of item.
@MainActor
@Suite struct HistoryReviewTests {
    private let reactions = Reaction.standard
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func nearDuplicatesUseTheSnapshotIncludingDatalessItems() throws {
        struct ClusterScorer: SemanticScoring {
            let isAvailable = true
            let clusters: [[ItemID]]

            func nearDuplicateClusters(maximumDistance: Int) -> [[ItemID]] {
                #expect(maximumDistance == 6)
                return clusters
            }
        }

        let temporary = try TemporaryStore()
        let reaction = reactions[0]
        func image(_ name: String) -> Item {
            Item(
                id: ItemID("like/\(name).png"), reactionIdentifier: reaction.id,
                payload: .image(fileName: "\(name).png"), provenance: Provenance(method: .drop), captureDate: start
            )
        }
        let source = image("source")
        let duplicate = image("duplicate")
        let staleID = ItemID("like/missing.png")
        let snapshot = StoreSnapshot(
            reactions: [reaction], groups: [], items: [source, duplicate], datalessItems: [duplicate.id]
        )
        let (settings, cleanup) = try temporaryHostSettings()
        defer { cleanup() }
        let catalog = ReactionCatalog(store: temporary.store, settings: settings)
        let scorer = ClusterScorer(clusters: [[source.id, duplicate.id, staleID, duplicate.id]])
        // What the history shows until the store is read: the snapshot, whatever the store holds.
        let history = History(store: temporary.store, catalog: catalog, snapshot: snapshot, semantic: scorer)
        #expect(history.nearDuplicateItemIDs(for: source.id) == [duplicate.id])
        #expect(history.nearDuplicateItemIDs(for: staleID).isEmpty)
        #expect(History(store: temporary.store, snapshot: snapshot).nearDuplicateItemIDs(for: source.id).isEmpty)
    }

    /// A store of four notes under the first reaction and its history in the history's
    /// window, laid out but never shown.
    private func historyInAWindow() async throws -> (TemporaryStore, History, HistoryWindow) {
        let temporary = try TemporaryStore()
        for index in 0..<4 {
            try temporary.store.save(
                Capture(content: .text("note \(index)")), reaction: reactions[0], method: .clipboard,
                date: start.addingTimeInterval(Double(index) * 60)
            )
        }
        let history = History(store: temporary.store)
        let window = HistoryWindow(history: history)
        window.setContentSize(NSSize(width: 760, height: 520))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        return (temporary, history, window)
    }

    /// Lets the window draw what a key changed, as it does between two keys of a person's.
    private func settle(_ window: NSWindow) async throws {
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
    }

    private func reviewedText(of history: History) -> String? {
        if case .text(let text) = history.reviewedItem?.payload { text } else { nil }
    }

    @Test func aReviewIsGoneThroughFromTheKeyboard() async throws {
        let (temporary, history, window) = try await historyInAWindow()
        await history.waitUntilShown()

        try pressKey("r", modifiers: .command, in: window)
        try await settle(window)
        #expect(history.isReviewing)
        #expect(reviewedText(of: history) == "note 3")

        // A number moves the item and goes on, and Command-Z takes the move back and
        // shows its item again.
        try pressKey("2", in: window)
        await history.waitForUserMutation()
        #expect(reviewedText(of: history) == "note 2")
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[1].id, reactions[0].id, reactions[0].id, reactions[0].id])
        try pressKey("z", modifiers: .command, in: window)
        await history.waitForUserMutation()
        #expect(reviewedText(of: history) == "note 3")
        #expect(history.visibleItems.map(\.reactionIdentifier) == Array(repeating: reactions[0].id, count: 4))

        // An arrow keeps the item; Delete removes it and shows the one that followed.
        try pressKey("2", in: window)
        await history.waitForUserMutation()
        try pressKey(.rightArrow, in: window)
        #expect(reviewedText(of: history) == "note 1")
        try pressKey(.delete, in: window)
        await history.waitForUserMutation()
        #expect(reviewedText(of: history) == "note 0")
        // Command-Z puts the removed item back and shows it.
        try pressKey("z", modifiers: .command, in: window)
        await history.waitForUserMutation()
        #expect(reviewedText(of: history) == "note 1")
        #expect(history.visibleItems.count == 4)
        try pressKey(.delete, in: window)
        await history.waitForUserMutation()
        #expect(reviewedText(of: history) == "note 0")
        try pressKey(.leftArrow, in: window)
        #expect(reviewedText(of: history) == "note 2")
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[1].id, reactions[0].id, reactions[0].id])
        #expect(try temporary.store.items() == history.items)

        // Escape ends the review, and the grid has the keyboard again with that item selected.
        try pressKey(.escape, in: window)
        try await settle(window)
        #expect(!history.isReviewing)
        #expect(history.selectedItems.map(\.payload) == [.text("note 2")])
        try pressKey(.rightArrow, in: window)
        #expect(history.selectedItems.map(\.payload) == [.text("note 0")])
        try pressKey(.rightArrow, modifiers: .shift, in: window)
        #expect(history.selection.count == 1, "there is no item after the last")
        try pressKey(.leftArrow, modifiers: .shift, in: window)
        #expect(history.selection.count == 2, "outside a review Shift selects a run again")
    }

    @Test func aReviewIsBegunAtAnItemOrOfASection() async throws {
        let (temporary, history, _) = try await historyInAWindow()
        await history.waitUntilShown()
        try await history.move([history.visibleItems[3]], to: reactions[2].id)
        #expect(try temporary.store.items().count == 4)

        history.beginReview(at: history.visibleItems[2])
        await history.waitUntilShown()
        #expect(history.isReviewing)
        #expect(reviewedText(of: history) == "note 1")
        #expect(history.reviewPosition?.place == 3)
        history.endReview()
        await history.waitUntilShown()

        // Of a section it starts at the section's first item, whatever was selected.
        history.beginReview(of: .reaction(reactions[0].id))
        await history.waitUntilShown()
        #expect(history.isReviewing)
        #expect(history.section == .reaction(reactions[0].id))
        #expect(reviewedText(of: history) == "note 3")
        #expect(history.reviewPosition?.count == 3)
        history.endReview()
        await history.waitUntilShown()

        // Of the section already shown too.
        history.select(history.visibleItems[2].id)
        history.beginReview(of: .reaction(reactions[0].id))
        await history.waitUntilShown()
        #expect(reviewedText(of: history) == "note 3")
    }

    /// Every view of a kind in a view, itself included.
    private func views<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
        ((view as? Kind).map { [$0] } ?? []) + view.subviews.flatMap { views(kind, in: $0) }
    }

    /// A review begun from a menu of the sidebar's leaves the keyboard with the
    /// sidebar, where no number would answer an item.
    @Test func aReviewBegunFromTheSidebarAnswersTheKeyboard() async throws {
        // The store lasts as long as its holder: let go, a move would find no folder.
        let (temporary, history, window) = try await historyInAWindow()
        await history.waitUntilShown()
        defer { withExtendedLifetime(temporary) {} }
        let frame = try #require(window.contentView?.superview)
        let sidebar = try #require(views(NSOutlineView.self, in: frame).first)
        #expect(window.makeFirstResponder(sidebar))

        history.beginReview(of: .reaction(reactions[0].id))
        await history.waitUntilShown()
        try await settle(window)
        try pressKey("2", in: window)
        await history.waitForUserMutation()
        #expect(reviewedText(of: history) == "note 2")
        #expect(history.items.filter { $0.reactionIdentifier == reactions[1].id }.count == 1)

        try pressKey(.escape, in: window)
        try await settle(window)
        #expect(!history.isReviewing)
    }

    @Test func undoIsNamedByWhatItWouldTakeBack() async throws {
        let (temporary, history, _) = try await historyInAWindow()
        await history.waitUntilShown()
        defer { withExtendedLifetime(temporary) {} }
        #expect(history.undoTitle == nil)

        try await history.move([history.visibleItems[0]], to: reactions[1].id)
        #expect(history.undoTitle == "Undo Move to Love")
        try await history.move(Array(history.visibleItems[1...2]), to: reactions[2].id)
        #expect(history.undoTitle == "Undo Move of 2 Items to Favorite")
        try await history.remove([history.visibleItems[3]])
        #expect(history.undoTitle == "Undo Move to Trash")

        // Taken back, the change before it is the one Undo would take back next.
        try await history.undo()
        #expect(history.undoTitle == "Undo Move of 2 Items to Favorite")
        try await history.redo()
        #expect(history.undoTitle == "Undo Move to Trash")
        try await history.undo()
        try await history.undo()
        try await history.undo()
        #expect(history.undoTitle == nil)
    }

    @Test func theLegendNamesTheKeysThatAnswerAnItemAndUndoWhileThereIsSomethingToTakeBack() {
        #expect(ReviewKey.legend(undoTitle: nil, isBrief: false).map(\.symbol) == ["→", "←", "⌫", "space", "↩", "esc"])
        #expect(ReviewKey.legend(undoTitle: nil, isBrief: false).map(\.title) == ["Keep", "Back", "Trash", "Quick Look", "Open", "Done"])

        let brief = ReviewKey.legend(undoTitle: "Undo Move to Love", isBrief: true)
        #expect(brief.map(\.symbol) == ["→", "←", "⌫", "⌘Z", "esc"])
        #expect(brief.map(\.title) == ["Keep", "Back", "Trash", "Undo Move to Love", "Done"])
        #expect(Set(brief.map(\.id)).count == brief.count)
    }

    /// How many pixels of a bitmap are the red of the test image, counted on a coarse grid.
    private func redPixelCount(in bitmap: NSBitmapImageRep) -> Int {
        var count = 0
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                // Quick Look's thumbnail is colour managed, so the red is not exactly pure.
                if color.redComponent > 0.75 && color.greenComponent < 0.35 && color.blueComponent < 0.35 { count += 1 }
            }
        }
        return count
    }

    @Test func aReviewDrawsEachKindOfItemLargeAndFitsItsNarrowestWidth() async throws {
        let temporary = try TemporaryStore()
        let picture = temporary.directory.appending(path: "red.png")
        try imageData(.png).write(to: picture)
        try temporary.store.save(Capture(content: .text("A note to keep.\nIts second line.")), reaction: reactions[3], method: .clipboard, date: start)
        try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/an/article")!), title: "An article"),
            reaction: reactions[3], method: .browserExtension, date: start.addingTimeInterval(60)
        )
        try temporary.store.save(
            Capture(content: .file(picture), pageURL: URL(string: "https://x.com/NASA/status/1"), pageTitle: "NASA on X"),
            reaction: reactions[1], method: .browserExtension, date: start.addingTimeInterval(120)
        )
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        let image = try #require(history.items.first)
        _ = await history.thumbnails.thumbnail(of: temporary.store.fileURL(of: image), side: ThumbnailView.reviewSide, scale: 2)

        history.beginReview()
        await history.waitUntilShown()
        let wide = NSSize(width: 770, height: 520)
        // In the grid the picture fills a cell; in a review it fills the window's height.
        let large = try await render(history, size: wide, named: "review-image")
        history.endReview()
        await history.waitUntilShown()
        _ = await history.thumbnails.thumbnail(of: temporary.store.fileURL(of: image), side: ThumbnailView.side, scale: 2)
        let grid = try await render(history, size: wide, named: "review-grid")
        #expect(redPixelCount(in: grid) > 0)
        #expect(redPixelCount(in: large) > 3 * redPixelCount(in: grid))

        history.beginReview()
        await history.waitUntilShown()
        history.review(by: 1)
        _ = try await render(history, size: wide, named: "review-link")
        history.review(by: 1)
        let text = try await render(history, size: wide, named: "review-text")
        // A short text is on a sheet in the middle of its place, as a picture is, not
        // a few words at the edge of an empty window: there is sheet well below and
        // to the right of the words, and none in the corner.
        let scale = CGFloat(text.pixelsWide) / wide.width
        func isDrawn(atX x: CGFloat, y: CGFloat) -> Bool {
            (text.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? 0) > 0.03
        }
        #expect(isDrawn(atX: wide.width / 2 + 200, y: 240))
        #expect(isDrawn(atX: wide.width / 2 - 200, y: 240))
        #expect(!isDrawn(atX: 30, y: 30))
        #expect(!isDrawn(atX: wide.width - 30, y: 240))
        // Beside the sidebar at the window's narrowest, with nine reactions.
        for index in 0..<4 { _ = try temporary.store.addReaction(emoji: nil, title: "Added \(index)", icon: Reaction.standard[0].icon) }
        history.reload()
        await history.waitUntilShown()
        #expect(history.reactions.count == 9)
        _ = try await render(history, size: NSSize(width: 430, height: 380), named: "review-narrow")
        try await history.moveReviewedItem(to: reactions[0].id)
        try await history.removeReviewedItem()
        try await history.removeReviewedItem()
        try await history.removeReviewedItem()
        #expect(history.reviewedItem == nil)
        _ = try await render(history, size: wide, named: "review-nothing-left")
    }

    /// The pull-down buttons in a window and its toolbar, which the menu of layouts is.
    private func popUpButtons(in window: NSWindow) throws -> [NSPopUpButton] {
        var buttons: [NSPopUpButton] = []
        func collect(_ view: NSView) {
            if let button = view as? NSPopUpButton { buttons.append(button) }
            view.subviews.forEach(collect)
        }
        // The frame around the content holds the title bar, and so the toolbar.
        collect(try #require(window.contentView?.superview))
        return buttons
    }

    /// The menu's items are made only when a person opens it, so a test cannot choose
    /// one; what it can hold the toolbar to is that the menu is there, in the grid and
    /// in a review, and that the grid follows the grouping.
    @Test func theToolbarHasOneMenuAndTheGridFollowsTheGrouping() async throws {
        let (temporary, history, window) = try await historyInAWindow()
        await history.waitUntilShown()
        #expect(try popUpButtons(in: window).count == 1)
        history.grouping = .application
        await history.waitUntilShown()
        history.beginReview()
        await history.waitUntilShown()
        try await settle(window)
        #expect(try popUpButtons(in: window).count == 1)
        #expect(history.visibleGroups.map(\.title) == ["Clipboard"])
        #expect(try temporary.store.items().count == 4)
    }

    @Test func groupedBySiteTheGridHeadsEachSiteAndIsDrawnAtItsNarrowestWidth() async throws {
        let temporary = try TemporaryStore()
        let pages = ["https://x.com/NASA/status/1", "https://x.com/ESA/status/2", "https://example.com/article", nil]
        for (index, page) in pages.enumerated() {
            try temporary.store.save(
                Capture(content: .text("note \(index)"), pageURL: page.flatMap { URL(string: $0) }), reaction: reactions[index],
                method: .browserExtension, date: start.addingTimeInterval(Double(index) * 86_400)
            )
        }
        let history = History(store: temporary.store)
        history.grouping = .site
        await history.waitUntilShown()
        _ = try await render(history, size: NSSize(width: 770, height: 620), named: "grouping-site")
        history.grouping = .application
        history.section = .reaction(reactions[3].id)
        await history.waitUntilShown()
        _ = try await render(history, size: NSSize(width: 430, height: 300), named: "grouping-narrow")
        #expect(history.visibleGroups.map(\.title) == ["No Application Recorded"])
    }

    @Test func captionFollowsOriginAndRelativeDayFormatting() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        let now = DateComponents(calendar: calendar, timeZone: calendar.timeZone, year: 2027, month: 1, day: 15, hour: 18, minute: 0).date!
        let today = now.addingTimeInterval(-3600)
        let yesterday = now.addingTimeInterval(-86_400)
        let threeDaysAgo = now.addingTimeInterval(-3 * 86_400)
        let app = SourceApplication(identifier: "com.apple.Safari", name: "Safari")

        let onPage = Item(
            id: "like/1.png", reactionIdentifier: "like", payload: .image(fileName: "1.png"),
            provenance: Provenance(method: .browserExtension, application: app, pageURL: URL(string: "https://www.Example.com/post")),
            captureDate: today
        )
        #expect(ReviewControls.caption(of: onPage, now: now, calendar: calendar) == "example.com · \(History.savedText(of: today, now: now, calendar: calendar))")
        #expect(ReviewControls.caption(of: onPage, now: now, calendar: calendar).hasPrefix("example.com · Today, "))

        let link = Item(
            id: "like/example.webloc", reactionIdentifier: "like", payload: .link(URL(string: "https://www.example.org/a")!),
            provenance: Provenance(method: .drop),
            captureDate: yesterday
        )
        #expect(ReviewControls.caption(of: link, now: now, calendar: calendar).hasPrefix("example.org · Yesterday, "))

        let clipboard = Item(
            id: "like/note.txt", reactionIdentifier: "like", payload: .text("hello"),
            provenance: Provenance(method: .clipboard),
            captureDate: threeDaysAgo
        )
        #expect(ReviewControls.caption(of: clipboard, now: now, calendar: calendar).hasPrefix("Clipboard · Tuesday, "))

        let fromApp = Item(
            id: "like/doc.pdf", reactionIdentifier: "like", payload: .file(fileName: "doc.pdf"),
            provenance: Provenance(method: .drop, application: app),
            captureDate: threeDaysAgo
        )
        #expect(ReviewControls.caption(of: fromApp, now: now, calendar: calendar).hasPrefix("Safari · Tuesday, "))
    }
}
