import AppKit
import SwiftUI
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// The history's window: its title and its toolbar, which are the history's own.
@MainActor
@Suite struct HistoryWindowTests {
    private let reactions = Reaction.standard
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A store of three notes, the first two under the first reaction and the third
    /// under the second, and its history in the history's window, laid out but never shown.
    private func historyInAWindow(width: CGFloat = 960) async throws -> (TemporaryStore, History, HistoryWindow) {
        let temporary = try TemporaryStore()
        for (index, text) in ["apple pie", "apple tart", "cherry cake"].enumerated() {
            try temporary.store.save(
                Capture(content: .text(text)), reaction: reactions[index / 2], method: .clipboard,
                date: start.addingTimeInterval(Double(index) * 60)
            )
        }
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        let window = HistoryWindow(history: history)
        window.setContentSize(NSSize(width: width, height: 520))
        try await settle(window)
        return (temporary, history, window)
    }

    /// Lets the window take up what changed, as it does between two acts of a person's.
    private func settle(_ window: NSWindow) async throws {
        for _ in 0..<8 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func theWindowIsTitledByWhatItShowsAndHowMany() async throws {
        let (temporary, history, window) = try await historyInAWindow()
        await history.waitUntilShown()
        defer { withExtendedLifetime(temporary) {} }
        #expect(window.title == "All Items")
        #expect(window.subtitle == "3 items")

        history.section = .reaction(reactions[1].id)
        await history.waitUntilShown()
        try await settle(window)
        #expect(window.title == history.catalog.menuTitle(of: reactions[1]))
        #expect(window.subtitle == "1 item")

        // In a review the count is the place in it.
        history.section = .all
        await history.waitUntilShown()
        history.beginReview()
        await history.waitUntilShown()
        try await settle(window)
        #expect(window.title == "All Items")
        #expect(window.subtitle == "1 of 3")
    }

    @Test func theToolbarHoldsTheSidebarsSwitchTheLayoutsTheReviewAndTheSearch() async throws {
        let (temporary, history, window) = try await historyInAWindow()
        await history.waitUntilShown()
        defer { withExtendedLifetime(temporary) {} }
        let items = try #require(window.toolbar?.items)
        #expect(items.filter { $0 is NSSearchToolbarItem }.count == 1)
        // Beside the sidebar, not over it: the system keeps the items right of this.
        #expect(items.contains { $0 is NSTrackingSeparatorToolbarItem })
        #expect(items.contains { $0.itemIdentifier.rawValue.contains("toggleSidebar") })
        // The layouts and the review, besides those the system gives.
        #expect(items.count >= 5)
        _ = try render(window, named: "window-grid")

        try pressKey("r", modifiers: .command, in: window)
        try await settle(window)
        #expect(history.isReviewing)
        _ = try render(window, named: "window-review")
        try pressKey("r", modifiers: .command, in: window)
        try await settle(window)
        #expect(!history.isReviewing)
    }

    @Test func commandFGoesToTheSearchFieldAndWhatIsTypedThereNarrowsTheItems() async throws {
        let (temporary, history, window) = try await historyInAWindow()
        await history.waitUntilShown()
        defer { withExtendedLifetime(temporary) {} }
        let field = try #require(window.searchField)
        #expect(window.firstResponder !== field.currentEditor())

        try pressKey("f", modifiers: .command, in: window)
        try await settle(window)
        let editor = try #require(field.currentEditor(), "the field is being typed in")
        #expect(window.firstResponder === editor)

        editor.insertText("apple")
        for _ in 0..<40 {
            window.contentView?.layoutSubtreeIfNeeded()
            if history.searchText == "apple" && window.subtitle == "2 items" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(history.searchText == "apple")
        #expect(history.visibleItems.count == 2)
        #expect(window.subtitle == "2 items")

        // Return gives the keyboard back to the items found, where the arrows select.
        try pressKey("\r", keyCode: 36, in: window)
        try await settle(window)
        #expect(field.currentEditor() == nil)
        try pressKey(.rightArrow, in: window)
        #expect(history.selection.count == 1)
    }

    @Test func atItsNarrowestTheWindowStillHasItsToolbar() async throws {
        let (temporary, _, window) = try await historyInAWindow(width: 620)
        defer { withExtendedLifetime(temporary) {} }
        #expect(window.frame.width == 620)
        let items = try #require(window.toolbar?.items)
        #expect(items.contains { $0 is NSSearchToolbarItem })
        _ = try render(window, named: "window-narrow")
    }
}
