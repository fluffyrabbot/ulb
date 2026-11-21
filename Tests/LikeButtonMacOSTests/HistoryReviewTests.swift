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

        try pressKey("r", modifiers: .command, in: window)
        try await settle(window)
        #expect(history.isReviewing)
        #expect(reviewedText(of: history) == "note 3")

        // A number moves the item and goes on, and Command-Z takes the move back and
        // shows its item again.
        try pressKey("2", in: window)
        #expect(reviewedText(of: history) == "note 2")
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[1].id, reactions[0].id, reactions[0].id, reactions[0].id])
        try pressKey("z", modifiers: .command, in: window)
        #expect(reviewedText(of: history) == "note 3")
        #expect(history.visibleItems.map(\.reactionIdentifier) == Array(repeating: reactions[0].id, count: 4))

        // An arrow keeps the item; Delete removes it and shows the one that followed.
        try pressKey("2", in: window)
        try pressKey(.rightArrow, in: window)
        #expect(reviewedText(of: history) == "note 1")
        try pressKey(.delete, in: window)
        #expect(reviewedText(of: history) == "note 0")
        // Command-Z puts the removed item back and shows it.
        try pressKey("z", modifiers: .command, in: window)
        #expect(reviewedText(of: history) == "note 1")
        #expect(history.visibleItems.count == 4)
        try pressKey(.delete, in: window)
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

    /// A drawing of the items' side of the window, written to `LIKE_BUTTON_RENDER_DIRECTORY` when that is set.
    private func render(_ history: History, size: NSSize, named name: String) async throws -> NSBitmapImageRep {
        let hosting = NSHostingView(rootView: HistoryContent(history: history).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["LIKE_BUTTON_RENDER_DIRECTORY"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "\(name).png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        }
        return bitmap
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
        let image = try #require(history.items.first)
        _ = await history.thumbnails.thumbnail(of: temporary.store.fileURL(of: image), side: ThumbnailView.reviewSide, scale: 2)

        history.beginReview()
        let wide = NSSize(width: 770, height: 520)
        // In the grid the picture fills a cell; in a review it fills the window's height.
        let large = try await render(history, size: wide, named: "review-image")
        history.endReview()
        _ = await history.thumbnails.thumbnail(of: temporary.store.fileURL(of: image), side: ThumbnailView.side, scale: 2)
        let grid = try await render(history, size: wide, named: "review-grid")
        #expect(redPixelCount(in: grid) > 0)
        #expect(redPixelCount(in: large) > 3 * redPixelCount(in: grid))

        history.beginReview()
        history.review(by: 1)
        _ = try await render(history, size: wide, named: "review-link")
        history.review(by: 1)
        _ = try await render(history, size: wide, named: "review-text")
        // Beside the sidebar at the window's narrowest, with nine reactions.
        for index in 0..<4 { _ = try temporary.store.addReaction(emoji: nil, title: "Added \(index)", icon: Reaction.standard[0].icon) }
        history.catalog.reload()
        #expect(history.reactions.count == 9)
        _ = try await render(history, size: NSSize(width: 430, height: 380), named: "review-narrow")
        try history.moveReviewedItem(to: reactions[0].id)
        try history.removeReviewedItem()
        try history.removeReviewedItem()
        try history.removeReviewedItem()
        #expect(history.reviewedItem == nil)
        _ = try await render(history, size: wide, named: "review-nothing-left")
    }

    /// The pull-down buttons in a window, which a menu in the header is.
    private func popUpButtons(in window: NSWindow) throws -> [NSPopUpButton] {
        var buttons: [NSPopUpButton] = []
        func collect(_ view: NSView) {
            if let button = view as? NSPopUpButton { buttons.append(button) }
            view.subviews.forEach(collect)
        }
        collect(try #require(window.contentView))
        return buttons
    }

    /// The menu's items are made only when a person opens it, so a test cannot choose
    /// one; what it can hold the header to is that the menu is there, in the grid and
    /// in a review, and that the grid follows the grouping.
    @Test func theHeaderHasOneMenuAndTheGridFollowsTheGrouping() async throws {
        let (temporary, history, window) = try await historyInAWindow()
        #expect(try popUpButtons(in: window).count == 1)
        history.grouping = .application
        history.beginReview()
        try await settle(window)
        #expect(try popUpButtons(in: window).count == 1)
        #expect(history.visibleGroups().map(\.title) == ["Clipboard"])
        #expect(try temporary.store.items().count == 4)
    }

    @Test func groupedBySiteTheGridHeadsEachSiteAndTheHeaderFitsItsNarrowestWidth() async throws {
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
        _ = try await render(history, size: NSSize(width: 770, height: 620), named: "grouping-site")
        history.grouping = .application
        history.section = .reaction(reactions[3].id)
        _ = try await render(history, size: NSSize(width: 430, height: 300), named: "grouping-narrow")
        #expect(history.visibleGroups().map(\.title) == ["No Application Recorded"])
    }
}
