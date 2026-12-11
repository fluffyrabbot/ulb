import AppKit
import SwiftUI
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// The history as a list: its columns, its order, and its rows in the history's window.
@MainActor
@Suite struct HistoryListTests {
    private let reactions = Reaction.standard
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// Five items a minute apart, oldest first: three notes of different lengths, a
    /// link and a picture, under three reactions, from two sites and three applications.
    private func storeOfItems() throws -> (TemporaryStore, History) {
        let temporary = try TemporaryStore()
        let safari = SourceApplication(identifier: "com.apple.Safari", name: "Safari")
        let chromium = SourceApplication(identifier: "org.chromium.Chromium", name: "Chromium")
        let picture = temporary.directory.appending(path: "red.png")
        try imageData(.png).write(to: picture)
        let saves: [(String, Capture.Content, Int, URL?, Provenance.Method, SourceApplication?)] = [
            ("banana 10", .text("short"), 0, URL(string: "https://x.com/a"), .browserExtension, chromium),
            ("banana 2", .text(String(repeating: "longer ", count: 6)), 2, nil, .clipboard, nil),
            ("Apple", .link(URL(string: "https://www.example.com/article")!), 1, nil, .drop, safari),
            ("cherry", .text(String(repeating: "longest ", count: 30)), 0, nil, .drop, nil),
            ("Date palm", .file(picture), 1, URL(string: "https://x.com/b"), .browserExtension, chromium),
        ]
        for (index, (title, content, reaction, page, method, application)) in saves.enumerated() {
            try temporary.store.save(
                Capture(content: content, title: title, pageURL: page), reaction: reactions[reaction], method: method,
                application: application, date: start.addingTimeInterval(Double(index) * 60)
            )
        }
        return (temporary, History(store: temporary.store))
    }

    private func titles(_ items: [Item]) -> [String] { items.map(History.title(of:)) }

    @Test func aNarrowerListLeavesOutTheLeastNeededColumnsAndAlwaysShowsTheName() {
        #expect(HistoryColumn.columns(fitting: 2000) == [.title, .reaction, .kind, .site, .application, .date, .size])
        #expect(HistoryColumn.columns(fitting: 847) == [.title, .reaction, .kind, .site, .application, .date, .size])
        #expect(HistoryColumn.columns(fitting: 943, showsPrice: true) == HistoryColumn.allCases)
        #expect(HistoryColumn.columns(fitting: 360, showsPrice: true) == [.title, .price])
        #expect(HistoryColumn.columns(fitting: 846) == [.title, .reaction, .kind, .site, .date, .size])
        #expect(HistoryColumn.columns(fitting: 725) == [.title, .reaction, .kind, .site, .date, .size])
        #expect(HistoryColumn.columns(fitting: 724) == [.title, .reaction, .kind, .site, .date])
        #expect(HistoryColumn.columns(fitting: 600) == [.title, .reaction, .site, .date])
        // The kind would fit here, but not in the place of the site, which is needed more.
        #expect(HistoryColumn.columns(fitting: 510) == [.title, .reaction, .date])
        #expect(HistoryColumn.columns(fitting: 429) == [.title, .reaction, .date])
        #expect(HistoryColumn.columns(fitting: 428) == [.title, .date])
        #expect(HistoryColumn.columns(fitting: 320) == [.title])
        #expect(HistoryColumn.columns(fitting: 0) == [.title])
    }

    @Test func aHeadingSortsItsColumnTheWayPeopleLookFirstAndTheOtherWayTheSecondTime() {
        var sort = HistorySort.newestFirst
        #expect(sort == HistorySort(column: .date, isAscending: false))
        sort = sort.choosing(.date)
        #expect(sort == HistorySort(column: .date, isAscending: true))
        sort = sort.choosing(.title)
        #expect(sort == HistorySort(column: .title, isAscending: true))
        sort = sort.choosing(.title)
        #expect(sort == HistorySort(column: .title, isAscending: false))
        sort = sort.choosing(.size)
        #expect(sort == HistorySort(column: .size, isAscending: false))
        #expect(sort.choosing(.date) == .newestFirst)
        for column in [HistoryColumn.reaction, .kind, .site, .application] {
            #expect(sort.choosing(column).isAscending)
        }
    }

    @Test func theListIsInTheOrderOfItsColumnWithEqualItemsNewestFirstAndEmptyOnesLast() async throws {
        let (temporary, history) = try storeOfItems()
        await history.waitUntilShown()
        let newestFirst = ["Date palm", "cherry", "Apple", "banana 2", "banana 10"]
        #expect(titles(history.visibleItems) == newestFirst)
        // The grid does not go by the list's order.
        history.sort(by: .title)
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == newestFirst)

        history.layout = .list
        await history.waitUntilShown()
        // By name as the Finder orders names: without regard to case, and 2 before 10.
        #expect(titles(history.visibleItems) == ["Apple", "banana 2", "banana 10", "cherry", "Date palm"])
        history.sort(by: .title)
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == ["Date palm", "cherry", "banana 10", "banana 2", "Apple"])

        history.sort(by: .date)
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == newestFirst)
        history.sort(by: .date)
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == newestFirst.reversed())

        // By reaction in the order of the button, the items of one newest first.
        history.sort(by: .reaction)
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == ["cherry", "banana 10", "Date palm", "Apple", "banana 2"])
        history.sort(by: .reaction)
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == ["banana 2", "Date palm", "Apple", "cherry", "banana 10"])

        // By kind in the order of the sidebar: images, links, text.
        history.sort(by: .kind)
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == ["Date palm", "Apple", "cherry", "banana 2", "banana 10"])

        // Items with no site are last whichever way the sites are sorted.
        history.sort(by: .site)
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == ["Apple", "Date palm", "banana 10", "cherry", "banana 2"])
        history.sort(by: .site)
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == ["Date palm", "banana 10", "Apple", "cherry", "banana 2"])

        history.sort(by: .application)
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == ["Date palm", "banana 10", "banana 2", "Apple", "cherry"])

        // By size the largest first.
        history.sort(by: .size)
        await history.waitUntilShown()
        let sizes = try history.visibleItems.map { try #require(history.byteCount(of: $0)) }
        #expect(sizes == sizes.sorted(by: >) && Set(sizes).count == 5)
        let notes = history.visibleItems.filter { History.kind(of: $0) == .text }
        #expect(titles(notes) == ["cherry", "banana 2", "banana 10"])
        history.sort(by: .size)
        await history.waitUntilShown()
        #expect(history.visibleItems.compactMap { history.byteCount(of: $0) } == sizes.reversed())

        // A section and a search narrow the list and keep its order.
        history.sort(by: .title)
        history.section = .reaction(reactions[0].id)
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == ["banana 10", "cherry"])
        history.section = .all
        history.searchText = "banana"
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == ["banana 2", "banana 10"])
        #expect(try temporary.store.items().count == 5)
    }

    @Test func aRowSaysOfItsItemWhatEachColumnHolds() async throws {
        let (temporary, history) = try storeOfItems()
        await history.waitUntilShown()
        let items = Dictionary(uniqueKeysWithValues: history.items.map { (History.title(of: $0), $0) })
        let picture = try #require(items["Date palm"]), note = try #require(items["cherry"]), link = try #require(items["Apple"])
        #expect(history.text(in: .title, of: picture) == "Date palm")
        #expect(history.text(in: .reaction, of: picture) == reactions[1].title)
        #expect(history.text(in: .kind, of: picture) == "Image")
        #expect(history.text(in: .site, of: picture) == "x.com")
        #expect(history.text(in: .application, of: picture) == "Chromium")
        #expect(history.text(in: .date, of: picture) == History.savedText(of: picture.captureDate))
        let size = try #require(history.byteCount(of: picture))
        #expect(size == imageData(.png).count)
        #expect(history.text(in: .size, of: picture) == ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        #expect(history.text(in: .kind, of: note) == "Text")
        #expect(history.text(in: .site, of: note) == nil)
        #expect(history.text(in: .application, of: note) == nil)
        #expect(history.text(in: .kind, of: link) == "Link")
        #expect(history.text(in: .site, of: link) == "example.com")
        // A size is read once and kept until the folder is read again; a file that is
        // gone has none, and the list says so rather than failing.
        #expect(history.byteCount(of: note) == 240)
        #expect(history.byteCount(of: link) != nil)
        try FileManager.default.removeItem(at: temporary.store.fileURL(of: note))
        try FileManager.default.removeItem(at: temporary.store.fileURL(of: link))
        #expect(history.byteCount(of: note) == 240)
        #expect(history.text(in: .size, of: link) != nil)
        history.reload()
        await history.waitUntilShown()
        #expect(history.items.count == 3)
        #expect(history.byteCount(of: note) == nil && history.text(in: .size, of: note) == nil)
    }

    /// The report this guards against: every row gave its date in figures, "11/20/2026,
    /// 7:41 PM", so the items of today were not told at a glance from older ones.
    @Test func theListSaysTodayYesterdayAndTheWeekdaysOfThePastWeekByNameAndAnyOtherDayInFigures() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        calendar.locale = Locale(identifier: "en_US")
        func moment(_ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute)))
        }
        func saved(_ date: Date, now: Date) -> String {
            // The space before AM and PM is a narrow one that does not break.
            History.savedText(of: date, now: now, calendar: calendar).replacingOccurrences(of: "\u{202F}", with: " ")
        }
        let now = try moment(15, 9, 30)
        #expect(saved(try moment(15, 0, 4), now: now) == "Today, 12:04 AM")
        #expect(saved(try moment(15, 9, 30), now: now) == "Today, 9:30 AM")
        // By the day on the calendar, not by twenty-four hours: late yesterday is
        // yesterday though fewer than ten hours ago, and early the day before is not.
        #expect(saved(try moment(14, 23, 59), now: now) == "Yesterday, 11:59 PM")
        #expect(saved(try moment(14, 0, 0), now: now) == "Yesterday, 12:00 AM")
        // Within the past week, by the weekday, as a day's heading names it: the 15th
        // of January 2027 is a Friday.
        #expect(saved(try moment(13, 23, 59), now: now) == "Wednesday, 11:59 PM")
        #expect(saved(try moment(9, 8, 0), now: now) == "Saturday, 8:00 AM")
        // A week ago is on today's weekday, and named by its date.
        #expect(saved(try moment(8, 23, 59), now: now) == "1/8/2027, 11:59 PM")
        // A moment later than now, as a clock set back can leave one, is not today.
        #expect(saved(try moment(16, 8, 0), now: now) == "1/16/2027, 8:00 AM")
        #expect(saved(try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 19, minute: 41))), now: now) == "11/20/2026, 7:41 PM")
    }

    @Test func theSelectionTheKeysAndAReviewGoByTheListsOrder() async throws {
        let (temporary, history) = try storeOfItems()
        history.layout = .list
        await history.waitUntilShown()
        history.sort(by: .title)
        await history.waitUntilShown()
        history.columnCount = 3
        let inOrder = history.visibleItems
        history.select(inOrder[0].id)
        // Down is the next row whatever the grid's width was, and so is right.
        #expect(history.moveSelection(vertically: 1) == inOrder[1].id)
        #expect(history.moveSelection(by: 1) == inOrder[2].id)
        #expect(history.moveSelection(vertically: -1, extending: true) == inOrder[1].id)
        #expect(history.selection == [inOrder[1].id, inOrder[2].id])
        #expect(history.moveSelection(vertically: -1) == inOrder[0].id)
        // There is no row above the first.
        #expect(history.moveSelection(vertically: -1) == inOrder[0].id)
        #expect(history.selection == [inOrder[0].id])

        history.beginReview()
        await history.waitUntilShown()
        #expect(history.reviewedItem == inOrder[0])
        history.review(by: 1)
        #expect(history.reviewedItem == inOrder[1])
        // Moved to another reaction, the item keeps its place by name and the review goes on.
        try await history.moveReviewedItem(to: reactions[3].id)
        #expect(history.reviewedItem.map(History.title(of:)) == "banana 10")
        history.endReview()
        await history.waitUntilShown()
        #expect(titles(history.visibleItems) == titles(inOrder))
        #expect(try temporary.store.items().count == 5)
    }

    @Test func theLayoutAndTheOrderAreKeptForTheNextLaunch() async throws {
        let temporary = try TemporaryStore()
        let (preferences, removePreferences) = try temporaryPreferences()
        defer { removePreferences() }
        let history = History(store: temporary.store, preferences: preferences)
        await history.waitUntilShown()
        #expect(history.layout == .grid && history.sort == .newestFirst)
        history.layout = .list
        await history.waitUntilShown()
        history.sort(by: .site)
        await history.waitUntilShown()
        history.sort(by: .site)
        await history.waitUntilShown()
        let next = History(store: temporary.store, preferences: preferences)
        await next.waitUntilShown()
        #expect(next.layout == .list)
        #expect(next.sort == HistorySort(column: .site, isAscending: false))
        // Values this version does not know read as the grid, newest first.
        preferences.defaults.set("columns", forKey: Preferences.historyLayoutKey)
        preferences.defaults.set("colour", forKey: Preferences.historySortColumnKey)
        let unknown = History(store: temporary.store, preferences: preferences)
        await unknown.waitUntilShown()
        #expect(unknown.layout == .grid && unknown.sort == .newestFirst)
        // With no preferences, as the tests make a history, nothing is kept.
        #expect(History(store: temporary.store).layout == .grid)
    }

    // MARK: - In the window

    /// The history's window with the list in it, laid out but never shown.
    private func listInAWindow() async throws -> (TemporaryStore, History, HistoryWindow) {
        let (temporary, history) = try storeOfItems()
        history.layout = .list
        history.sort(by: .title)
        let window = HistoryWindow(history: history)
        window.setContentSize(NSSize(width: 900, height: 520))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        return (temporary, history, window)
    }

    private func settle(_ window: NSWindow) async throws {
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
    }

    @Test func theKeysActOnTheListsRowsAsOnTheGridsCells() async throws {
        let (temporary, history, window) = try await listInAWindow()
        await history.waitUntilShown()
        try pressKey(.downArrow, in: window)
        #expect(history.selectedItems.map(History.title(of:)) == ["Apple"])
        try pressKey(.downArrow, in: window)
        try pressKey(.downArrow, modifiers: .shift, in: window)
        #expect(Set(history.selectedItems.map(History.title(of:))) == ["banana 2", "banana 10"])
        // A number moves the selected rows to that reaction, and they stay selected.
        try pressKey("4", in: window)
        await history.waitForUserMutation()
        #expect(history.selectedItems.map(\.reactionIdentifier) == [reactions[3].id, reactions[3].id])
        try pressKey("z", modifiers: .command, in: window)
        await history.waitForUserMutation()
        #expect(history.items.filter { $0.reactionIdentifier == reactions[3].id }.isEmpty)
        // Command-Delete removes them, and the row that followed is selected.
        try pressKey(.delete, modifiers: .command, in: window)
        await history.waitForUserMutation()
        #expect(titles(history.visibleItems) == ["Apple", "cherry", "Date palm"])
        #expect(history.selectedItems.map(History.title(of:)) == ["cherry"])
        try pressKey("z", modifiers: .command, in: window)
        await history.waitForUserMutation()
        #expect(titles(history.visibleItems) == ["Apple", "banana 2", "banana 10", "cherry", "Date palm"])
        // Command-R reviews from the selected row on, in the list's order.
        try pressKey(.upArrow, in: window)
        try pressKey("r", modifiers: .command, in: window)
        try await settle(window)
        #expect(history.isReviewing)
        let reviewed = try #require(history.reviewedItem)
        try pressKey(.rightArrow, in: window)
        let order = history.visibleItems
        #expect(history.reviewedItem == order[try #require(order.firstIndex(of: reviewed)) + 1])
        try pressKey(.escape, in: window)
        try await settle(window)
        #expect(!history.isReviewing && history.layout == .list)
        #expect(try temporary.store.items().count == 5)
    }

    /// The context menu the history gives a right-click at a point in the window.
    private func contextMenu(in window: NSWindow, at point: NSPoint) throws -> NSMenu {
        let content = try #require(window.contentView)
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        var view = content.hitTest(content.convert(point, from: nil))
        while let current = view {
            if let menu = current.menu(for: event) {
                menu.delegate?.menuNeedsUpdate?(menu)
                menu.update()
                return menu
            }
            view = current.superview
        }
        throw CocoaError(.featureUnsupported)
    }

    private func hasItemMenu(in window: NSWindow, at point: NSPoint) -> Bool {
        (try? contextMenu(in: window, at: point))?.items.contains { $0.title == "Move to Trash" } == true
    }

    /// A row takes its clicks, its drag and its menu through the one modifier the
    /// grid's cells use, so where the menu answers the others do. No test clicks: a
    /// window that is not on screen takes no mouse press, on a row or on a heading,
    /// and what a heading does is `History.sort(by:)`, tested above.
    @Test func aRowHasTheMenuOfItsItemAcrossItsWholeWidth() async throws {
        let (temporary, history, window) = try await listInAWindow()
        await history.waitUntilShown()
        let size = try #require(window.contentView).bounds.size
        // Down the items' side, the first point with an item's menu is the top of the
        // first row; the middle of the third row is two and a half rows below it.
        let x = size.width - 40
        let top = try #require(stride(from: size.height - 20, to: 0, by: -2).first { hasItemMenu(in: window, at: NSPoint(x: x, y: $0)) })
        let third = top - 2.5 * ItemRow.height
        for x in [size.width - 40, size.width - 300, size.width - 560] {
            #expect(hasItemMenu(in: window, at: NSPoint(x: x, y: third)), "at \(x)")
        }
        let menu = try contextMenu(in: window, at: NSPoint(x: x, y: third))
        let moveTo = try #require(menu.items.first { $0.title == "Move To" }?.submenu)
        #expect(moveTo.items.map(\.title) == history.reactions.map(\.title))
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "Move to Trash" }))
        await history.waitForUserMutation()
        // By name the third row was "banana 10".
        #expect(titles(history.visibleItems) == ["Apple", "banana 2", "cherry", "Date palm"])
        // Below the last row there is no item, and so no menu of one.
        #expect(!hasItemMenu(in: window, at: NSPoint(x: x, y: top - 6 * ItemRow.height)))
        #expect(try temporary.store.items().count == 4)
    }

    @Test func theListIsDrawnWideAndAtTheWindowsNarrowestWidth() async throws {
        let (temporary, history) = try storeOfItems()
        await history.waitUntilShown()
        let picture = try #require(history.items.first)
        _ = await history.thumbnails.thumbnail(of: temporary.store.fileURL(of: picture), side: ThumbnailView.rowSide, scale: 2)
        history.layout = .list
        await history.waitUntilShown()
        history.select(history.visibleItems[1].id)
        let wide = try await render(history, size: NSSize(width: 900, height: 320), named: "list-wide")
        #expect(wide.pixelsWide > 0)
        history.sort(by: .title)
        await history.waitUntilShown()
        _ = try await render(history, size: NSSize(width: 770, height: 320), named: "list-by-name")
        _ = try await render(history, size: NSSize(width: 430, height: 320), named: "list-narrow")
        history.searchText = "nothing has this"
        await history.waitUntilShown()
        _ = try await render(history, size: NSSize(width: 430, height: 320), named: "list-no-match")
        #expect(history.visibleItems.isEmpty)
    }
}
