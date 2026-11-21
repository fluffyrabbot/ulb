import AppKit
import SwiftUI
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// How large the grid draws its items: the size itself, where it is kept, what it
/// changes in the grid, and the keys that change it.
@MainActor
@Suite struct HistoryItemSizeTests {
    private let reactions = Reaction.standard
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A store of two links liked on X and a note, the links under the first reaction
    /// and the note under the second, newest last.
    private func storeOfLinksAndANote() throws -> TemporaryStore {
        let temporary = try TemporaryStore()
        let saves: [(Capture, Int)] = [
            (Capture(content: .link(URL(string: "https://x.com/nasa/status/1")!), title: "NASA on X"), 0),
            (Capture(content: .link(URL(string: "https://x.com/someone/status/2")!)), 0),
            (Capture(content: .text("cherry cake"), pageURL: URL(string: "https://www.example.com/recipes")), 1),
        ]
        for (index, (capture, reaction)) in saves.enumerated() {
            try temporary.store.save(capture, reaction: reactions[reaction], method: .browserExtension, date: start.addingTimeInterval(Double(index) * 60))
        }
        return temporary
    }

    @Test func aSizeIsKeptWithinItsRangeAndStepsToWholeSteps() {
        #expect(HistoryItemSize(10).width == 80)
        #expect(HistoryItemSize(1000).width == 240)
        #expect(HistoryItemSize(.nan) == .standard)
        #expect(HistoryItemSize(.infinity) == .standard)
        #expect(HistoryItemSize.standard.width == 160)

        // A step goes to the next whole step, from a size between steps as from one on a step.
        #expect(HistoryItemSize(160).larger.width == 180)
        #expect(HistoryItemSize(147).larger.width == 160)
        #expect(HistoryItemSize(160).smaller.width == 140)
        #expect(HistoryItemSize(147).smaller.width == 140)
        // And no further than either end.
        #expect(HistoryItemSize(240).larger.width == 240)
        #expect(HistoryItemSize(80).smaller.width == 80)
        #expect(HistoryItemSize(240).isLargest && !HistoryItemSize(239).isLargest)
        #expect(HistoryItemSize(80).isSmallest && !HistoryItemSize(81).isSmallest)
    }

    @Test func aCellHasItsCaptionFromTheThresholdUpAndIsSquareBelowIt() {
        let captioned = HistoryItemSize(HistoryItemSize.captionThreshold)
        let bare = HistoryItemSize(HistoryItemSize.captionThreshold - 1)
        #expect(captioned.showsCaptions && captioned.previewAspectRatio == 4 / 3)
        #expect(!bare.showsCaptions && bare.previewAspectRatio == 1)
        #expect(HistoryItemSize.standard.showsCaptions, "the standard grid is the grid as it was")
        #expect(HistoryItemSize(110).spacing == 12)
        #expect(HistoryItemSize(109).spacing == 8)
    }

    @Test func smallerItemsMakeMoreColumns() {
        // Beside the sidebar of the narrowest window, the grid is some 430 points wide.
        #expect(HistoryContent.columnCount(width: 430) == 2)
        #expect(HistoryContent.columnCount(width: 430, itemSize: .standard) == 2)
        #expect(HistoryContent.columnCount(width: 430, itemSize: HistoryItemSize(80)) == 4)
        #expect(HistoryContent.columnCount(width: 430, itemSize: HistoryItemSize(240)) == 1)
        #expect(HistoryContent.columnCount(width: 50, itemSize: HistoryItemSize(80)) == 1)
    }

    @Test func theSizeIsKeptForTheNextLaunch() throws {
        let temporary = try TemporaryStore()
        let (preferences, removePreferences) = try temporaryPreferences()
        defer { removePreferences() }
        let history = History(store: temporary.store, preferences: preferences)
        #expect(history.itemSize == .standard)
        history.itemSize = HistoryItemSize(96)
        #expect(History(store: temporary.store, preferences: preferences).itemSize.width == 96)

        // A number out of range reads as the nearest size, and anything else as the standard.
        preferences.defaults.set(5000.0, forKey: Preferences.historyItemSizeKey)
        #expect(History(store: temporary.store, preferences: preferences).itemSize.width == 240)
        preferences.defaults.set("large", forKey: Preferences.historyItemSizeKey)
        #expect(History(store: temporary.store, preferences: preferences).itemSize == .standard)
        // With no preferences, as the tests make a history, nothing is kept.
        #expect(History(store: temporary.store).itemSize == .standard)
    }

    @Test func aCellIsMarkedWithItsReactionOnlyWhereTheItemsShownAreUnderSeveral() throws {
        let temporary = try storeOfLinksAndANote()
        let history = History(store: temporary.store)
        #expect(history.showsSeveralReactions)
        history.section = .reaction(reactions[0].id)
        #expect(!history.showsSeveralReactions)
        history.section = .all
        history.searchText = "cherry"
        #expect(!history.showsSeveralReactions, "what a search finds may be under one")
        history.searchText = "nothing like this"
        #expect(!history.showsSeveralReactions)
    }

    @Test func theLineUnderTheGridSaysWhatACaptionWouldWhereThereIsNone() throws {
        let temporary = try storeOfLinksAndANote()
        let history = History(store: temporary.store)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        calendar.locale = Locale(identifier: "en_US")
        let note = try #require(history.items.first { $0.payload == .text("cherry cake") })
        let now = start.addingTimeInterval(3600)
        #expect(history.details(of: note, now: now, calendar: calendar)
            == "cherry cake · \(reactions[1].title) · example.com · \(History.savedText(of: note.captureDate, now: now, calendar: calendar))")

        #expect(history.selectionSummary(showingCaptions: false) == "")
        history.select(note.id)
        #expect(history.selectionSummary(showingCaptions: false) == history.details(of: note))
        #expect(history.selectionSummary(showingCaptions: true) == "1 selected")
        history.selectAll()
        #expect(history.selectionSummary(showingCaptions: false) == "3 selected")
        #expect(history.selectionSummary(showingCaptions: true) == "3 selected")
    }

    @Test func aLinksSiteTileGrowsWithTheCellWithinItsBounds() {
        #expect(ItemCell.siteTileSide(for: HistoryItemSize(80)) == 27)
        #expect(ItemCell.siteTileSide(for: .standard) == 53)
        #expect(ItemCell.siteTileSide(for: HistoryItemSize(240)) == 56)
    }

    @Test func commandPlusAndMinusChangeTheSizeOnceAPressAndOnlyInTheGrid() async throws {
        let temporary = try storeOfLinksAndANote()
        let history = History(store: temporary.store)
        let window = HistoryWindow(history: history)
        window.setContentSize(NSSize(width: 960, height: 520))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        try pressKey("=", modifiers: .command, in: window)
        #expect(history.itemSize.width == 180)
        try pressKey("+", modifiers: [.command, .shift], in: window)
        #expect(history.itemSize.width == 200)
        for _ in 0..<10 { try pressKey("-", modifiers: .command, in: window) }
        #expect(history.itemSize.width == 80)

        history.layout = .list
        try pressKey("=", modifiers: .command, in: window)
        #expect(history.itemSize.width == 80, "the list has no item size")
        history.layout = .grid
        history.beginReview()
        try pressKey("=", modifiers: .command, in: window)
        #expect(history.itemSize.width == 80, "a review draws one item as large as it can")
        history.endReview()
        _ = temporary
    }

    @Test func smallItemsFitMoreColumnsInTheWindowAndDrawLinksAsTheirSitesTile() async throws {
        let temporary = try storeOfLinksAndANote()
        let history = History(store: temporary.store)
        history.itemSize = HistoryItemSize(80)
        let bitmap = try await render(history, size: NSSize(width: 430, height: 360), named: "history-small-items")
        #expect(history.columnCount == 4)
        // x.com's tile is blue, as the sidebar draws it, and nothing else here is.
        #expect(SiteTile.colors[SiteTile.colorIndex(of: "x.com")] == .blue)
        #expect(bluePixelCount(in: bitmap) > 20)

        history.itemSize = .standard
        _ = try await render(history, size: NSSize(width: 430, height: 360), named: "history-standard-items")
        #expect(history.columnCount == 2)
    }

    /// How many pixels of the grid in a drawing are a saturated blue, counted on a
    /// coarse grid. The line under the grid is left out: its slider is the accent colour.
    private func bluePixelCount(in bitmap: NSBitmapImageRep) -> Int {
        var count = 0
        let gridHeight = bitmap.pixelsHigh - Int(40 * Double(bitmap.pixelsHigh) / 360)
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
            for y in stride(from: 0, to: gridHeight, by: 2) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.blueComponent > 0.7 && color.redComponent < 0.35 && color.greenComponent < 0.65 { count += 1 }
            }
        }
        return count
    }
}
