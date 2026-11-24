import Foundation
import Testing
import UniformTypeIdentifiers
import LikeButtonCore
@testable import LikeButtonMacOS

/// The history's sections, search, days and selection, without drawing anything.
@MainActor
@Suite struct HistoryTests {
    private let reactions = Reaction.standard
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A store of `count` text items under the first reaction, a minute apart, newest last saved.
    private func storeOfNotes(_ count: Int) throws -> (TemporaryStore, History) {
        let temporary = try TemporaryStore()
        for index in 0..<count {
            try temporary.store.save(
                Capture(content: .text("note \(index)")), reaction: reactions[0], method: .clipboard,
                date: start.addingTimeInterval(Double(index) * 60)
            )
        }
        return (temporary, History(store: temporary.store))
    }

    private func texts(_ items: [Item]) -> [String] {
        items.map { if case .text(let text) = $0.payload { text } else { "?" } }
    }

    @Test func sectionsHoldEachReactionAndEachKind() throws {
        let temporary = try TemporaryStore()
        let video = temporary.directory.appending(path: "clip.mp4")
        let document = temporary.directory.appending(path: "report.pdf")
        try Data([0, 0, 0, 0x18]).write(to: video)
        try Data([1]).write(to: document)
        try temporary.store.save(Capture(content: .file(video)), reaction: reactions[1], method: .drop, date: start)
        try temporary.store.save(Capture(content: .file(document)), reaction: reactions[1], method: .drop, date: start)
        try temporary.store.save(Capture(content: .image(Data([1]), typeIdentifier: "public.png")), reaction: reactions[2], method: .drop, date: start)
        try temporary.store.save(Capture(content: .link(URL(string: "https://example.com")!)), reaction: reactions[3], method: .drop, date: start)
        try temporary.store.save(Capture(content: .text("words")), reaction: reactions[0], method: .drop, date: start)

        let history = History(store: temporary.store)
        #expect(history.count(in: .all) == 5)
        #expect(history.count(in: .reaction(reactions[1].id)) == 2)
        #expect(history.count(in: .reaction(reactions[4].id)) == 0)
        for kind in ItemKind.allCases {
            #expect(history.count(in: .kind(kind)) == 1, "\(kind)")
        }
        history.section = .kind(.videos)
        #expect(history.visibleItems.first?.id.rawValue.hasSuffix(" clip.mp4") == true)
    }

    @Test func aSearchNeedsEveryWordSomewhereInTheItem() throws {
        let temporary = try TemporaryStore()
        try temporary.store.save(
            Capture(content: .image(Data([1]), typeIdentifier: "public.png"), sourceURL: URL(string: "https://pbs.twimg.com/a.png"),
                    pageURL: URL(string: "https://x.com/NASA/status/1"), pageTitle: "NASA on X"),
            reaction: reactions[1], method: .browserExtension, date: start
        )
        try temporary.store.save(Capture(content: .text("Andromeda is merging")), reaction: reactions[0], method: .clipboard, date: start)
        try temporary.store.save(Capture(content: .link(URL(string: "https://imgur.com/gallery/x")!)), reaction: reactions[3], method: .drop, date: start)
        let history = History(store: temporary.store)

        history.searchText = "nasa"
        #expect(history.visibleItems.count == 1)
        history.searchText = "andromeda MERGING"
        #expect(texts(history.visibleItems) == ["Andromeda is merging"])
        history.searchText = "andromeda nasa"
        #expect(history.visibleItems.isEmpty)
        history.searchText = "imgur.com"
        #expect(history.visibleItems.map(\.payload) == [.link(URL(string: "https://imgur.com/gallery/x")!)])
        history.searchText = "   "
        #expect(history.visibleItems.count == 3)
        // A search is within the chosen section.
        history.section = .reaction(reactions[0].id)
        history.searchText = "nasa"
        #expect(history.visibleItems.isEmpty)
    }

    @Test func daysAreHeadedTodayYesterdayAWeekdayThenADate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        let now = Date(timeIntervalSince1970: 1_800_000_000)  // Friday, 15 January 2027
        let day = { (offset: Int) in now.addingTimeInterval(Double(-offset) * 86_400) }
        #expect(HistoryGrouping.day.title(ofSpanStarting: day(0), now: now, calendar: calendar) == "Today")
        #expect(HistoryGrouping.day.title(ofSpanStarting: day(1), now: now, calendar: calendar) == "Yesterday")
        #expect(HistoryGrouping.day.title(ofSpanStarting: day(2), now: now, calendar: calendar) == "Wednesday")
        #expect(HistoryGrouping.day.title(ofSpanStarting: day(6), now: now, calendar: calendar) == "Saturday")
        #expect(HistoryGrouping.day.title(ofSpanStarting: day(7), now: now, calendar: calendar) == "January 8")
        #expect(HistoryGrouping.day.title(ofSpanStarting: day(30), now: now, calendar: calendar) == "December 16, 2026")
    }

    @Test func itemsAreGroupedByTheDayTheyWereSaved() throws {
        let temporary = try TemporaryStore()
        for (offset, text) in [(0.0, "first day"), (60, "first day later"), (86_400 * 3, "another day")] {
            try temporary.store.save(Capture(content: .text(text)), reaction: reactions[0], method: .drop, date: start.addingTimeInterval(offset))
        }
        let history = History(store: temporary.store)
        let days = history.visibleGroups(now: start.addingTimeInterval(86_400 * 3))
        #expect(days.map(\.title) == ["Today", days[1].title])
        #expect(days.map { texts($0.items) } == [["another day"], ["first day later", "first day"]])
    }

    @Test func weeksAndMonthsAreHeadedThisLastThenByDateOrName() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        calendar.firstWeekday = 1
        let now = Date(timeIntervalSince1970: 1_800_000_000)  // Friday, 15 January 2027
        let start = { (grouping: HistoryGrouping, daysAgo: Int) -> String in
            let date = now.addingTimeInterval(Double(-daysAgo) * 86_400)
            let component: Calendar.Component = grouping == .week ? .weekOfYear : .month
            return grouping.title(ofSpanStarting: calendar.dateInterval(of: component, for: date)!.start, now: now, calendar: calendar)
        }
        // The week began on Sunday the 10th.
        #expect(start(.week, 0) == "This Week")
        #expect(start(.week, 5) == "This Week")
        #expect(start(.week, 6) == "Last Week")
        #expect(start(.week, 13) == "Week of December 27, 2026")
        #expect(start(.week, 400) == "Week of December 7, 2025")
        #expect(start(.month, 14) == "This Month")
        #expect(start(.month, 15) == "Last Month")
        #expect(start(.month, 50) == "November 2026")
        // Later in the year, an earlier month of it is named without the year.
        let july = now.addingTimeInterval(180 * 86_400)
        let march = calendar.dateInterval(of: .month, for: now.addingTimeInterval(60 * 86_400))!.start
        #expect(HistoryGrouping.month.title(ofSpanStarting: march, now: july, calendar: calendar) == "March")
    }

    /// Three saved from X on two days, one from another site, a link and two with no address.
    private func storeOfOrigins() throws -> (TemporaryStore, History) {
        let temporary = try TemporaryStore()
        let safari = SourceApplication(identifier: "com.apple.Safari", name: "Safari")
        let chromium = SourceApplication(identifier: "org.chromium.Chromium", name: "Chromium")
        let saves: [(String, URL?, URL?, Provenance.Method, SourceApplication?, Double)] = [
            ("x oldest", URL(string: "https://pbs.twimg.com/a.png"), URL(string: "https://x.com/NASA/status/1"), .browserExtension, chromium, 0),
            ("clipboard note", nil, nil, .clipboard, nil, 60),
            ("example page", nil, URL(string: "https://www.Example.com/page"), .drop, safari, 86_400),
            ("x middle", URL(string: "https://pbs.twimg.com/b.png"), URL(string: "https://x.com/NASA/status/2"), .browserExtension, chromium, 86_400 * 9),
            ("x newest", nil, URL(string: "https://x.com/ESA/status/3"), .drop, safari, 86_400 * 40),
            ("dropped file text", nil, nil, .drop, nil, 86_400 * 40 + 60),
        ]
        for (text, source, page, method, application, offset) in saves {
            try temporary.store.save(
                Capture(content: .text(text), sourceURL: source, pageURL: page), reaction: reactions[0], method: method,
                application: application, date: start.addingTimeInterval(offset)
            )
        }
        try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/article")!)), reaction: reactions[3], method: .clipboard,
            date: start.addingTimeInterval(86_400 * 40 + 120)
        )
        return (temporary, History(store: temporary.store))
    }

    @Test func groupedBySiteOrApplicationEachOriginsItemsAreTogetherNewestOriginFirst() throws {
        let (temporary, history) = try storeOfOrigins()
        let byDay = history.visibleItems
        #expect(history.grouping == .day && history.visibleGroups().count == 4)

        history.grouping = .site
        var groups = history.visibleGroups()
        // A link is under the site it leads to; `www.` and capitals make no other site;
        // an image is under the site of its page, not of the server holding its file.
        #expect(groups.map(\.title) == ["example.com", "x.com", "No Web Address"])
        #expect(groups.map { $0.items.count } == [2, 3, 2])
        #expect(texts(groups[1].items) == ["x newest", "x middle", "x oldest"])
        #expect(texts(groups[2].items) == ["dropped file text", "clipboard note"])
        // The order shown is the order the selection, the keys and a review go by.
        #expect(history.visibleItems == groups.flatMap(\.items))
        #expect(history.visibleItems != byDay && Set(history.visibleItems.map(\.id)) == Set(byDay.map(\.id)))
        history.select(groups[0].items[1].id)
        #expect(history.moveSelection(by: 1) == groups[1].items[0].id)
        history.beginReview()
        #expect(history.reviewPosition.map { [$0.place, $0.count] } == [3, 7])
        history.endReview()

        history.grouping = .application
        groups = history.visibleGroups()
        #expect(groups.map(\.title) == ["Clipboard", "Safari", "Chromium", "No Application Recorded"])
        #expect(groups.map { $0.items.count } == [2, 2, 2, 1])
        #expect(Set(groups.map(\.id)).count == 4)

        // A search and a section narrow what is gathered.
        history.searchText = "nasa"
        history.grouping = .site
        #expect(history.visibleGroups().map(\.title) == ["x.com"])
        #expect(texts(history.visibleItems) == ["x middle", "x oldest"])
        history.searchText = ""
        history.section = .reaction(reactions[3].id)
        #expect(history.visibleGroups().map(\.title) == ["example.com"])
        #expect(try temporary.store.items().count == 7)
    }

    @Test func groupedByWeekOrMonthTheItemsStayInTheOrderTheyWereSaved() throws {
        let (temporary, history) = try storeOfOrigins()
        let byDay = history.visibleItems
        let now = start.addingTimeInterval(86_400 * 41)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        calendar.firstWeekday = 1

        history.grouping = .week
        #expect(history.visibleItems == byDay)
        let weeks = history.visibleGroups(now: now, calendar: calendar)
        #expect(weeks.map(\.title) == ["This Week", "Week of January 24", "Week of January 10"])
        #expect(weeks.map { $0.items.count } == [3, 1, 3])
        history.grouping = .month
        let months = history.visibleGroups(now: now, calendar: calendar)
        #expect(months.map(\.title) == ["This Month", "Last Month"])
        #expect(months.map { $0.items.count } == [3, 4])
        #expect(months.flatMap(\.items) == byDay)
        #expect(try temporary.store.items().count == 7)
    }

    @Test func theGroupingIsKeptForTheNextLaunch() throws {
        let temporary = try TemporaryStore()
        let (preferences, removePreferences) = try temporaryPreferences()
        defer { removePreferences() }
        let history = History(store: temporary.store, preferences: preferences)
        #expect(history.grouping == .day)
        history.grouping = .site
        #expect(History(store: temporary.store, preferences: preferences).grouping == .site)
        // A value this version does not know reads as the day.
        preferences.defaults.set("fortnight", forKey: Preferences.historyGroupingKey)
        #expect(History(store: temporary.store, preferences: preferences).grouping == .day)
        // With no preferences, as the tests make a history, nothing is kept.
        #expect(History(store: temporary.store).grouping == .day)
    }

    @Test func clicksSelectAloneToggleWithCommandAndRunWithShift() throws {
        let (_, history) = try storeOfNotes(5)
        let order = history.visibleItems.map(\.id)
        history.select(order[1])
        #expect(history.selection == [order[1]])
        history.select(order[3], toggling: true)
        #expect(history.selection == [order[1], order[3]])
        // Shift runs from the item last clicked, as in the Finder.
        history.select(order[0], extending: true)
        #expect(history.selection == Set(order[0...3]))
        history.select(order[2], toggling: true)
        #expect(history.selection == [order[0], order[1], order[3]])
        history.selectAll()
        #expect(history.selection == Set(order))
        // Another section starts with nothing selected.
        history.section = .kind(.text)
        #expect(history.selection.isEmpty)
    }

    @Test func arrowsMoveOnePlaceOrOneRowAndStopAtTheEnds() throws {
        let (_, history) = try storeOfNotes(7)
        history.columnCount = 3
        let order = history.visibleItems.map(\.id)
        // With nothing selected, Right starts at the first item and Left at the last.
        #expect(history.moveSelection(by: 1) == order[0])
        history.selection = []
        #expect(history.moveSelection(by: -1) == order[6])

        history.select(order[1])
        #expect(history.moveSelection(vertically: 1) == order[4])
        // The last row holds one item: Down from the middle column takes it.
        #expect(history.moveSelection(vertically: 1) == order[6])
        #expect(history.moveSelection(vertically: 1) == order[6])
        #expect(history.moveSelection(vertically: -1) == order[3])
        #expect(history.moveSelection(by: -10) == order[0])
        #expect(history.selection == [order[0]])

        // Shift grows the run from where it started, and shrinks it back.
        history.moveSelection(by: 1, extending: true)
        history.moveSelection(by: 1, extending: true)
        #expect(history.selection == Set(order[0...2]))
        history.moveSelection(by: -1, extending: true)
        #expect(history.selection == Set(order[0...1]))
    }

    @Test func upAndDownFollowEachDaysOwnRows() throws {
        let temporary = try TemporaryStore()
        // Two days: the newer holds two items, the older three.
        for (offset, text) in [(0.0, "old a"), (60, "old b"), (120, "old c"), (86_400 * 2, "new a"), (86_400 * 2 + 60, "new b")] {
            try temporary.store.save(Capture(content: .text(text)), reaction: reactions[0], method: .drop, date: start.addingTimeInterval(offset))
        }
        let history = History(store: temporary.store)
        history.columnCount = 3
        let order = history.visibleItems.map(\.id)
        #expect(texts(history.visibleItems) == ["new b", "new a", "old c", "old b", "old a"])
        history.select(order[1])
        // From the newer day's second cell, Down reaches the older day's second cell.
        #expect(history.moveSelection(vertically: 1) == order[3])
        #expect(history.moveSelection(vertically: -1) == order[1])
    }

    @Test func movingToTheTrashSelectsTheItemThatFollowed() throws {
        let (temporary, history) = try storeOfNotes(4)
        let order = history.visibleItems.map(\.id)
        history.select(order[1])
        history.select(order[2], extending: true)
        try history.remove(history.selectedItems)
        #expect(history.visibleItems.map(\.id) == [order[0], order[3]])
        #expect(history.selection == [order[3]])
        // With nothing after, the item before is selected.
        try history.remove(history.selectedItems)
        #expect(history.selection == [order[0]])
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.directory.appending(path: "Trash").path(percentEncoded: false)).count == 3)
    }

    @Test func itemsMovedToAnotherReactionStaySelectedWhereTheyAreStillShown() throws {
        let (temporary, history) = try storeOfNotes(4)
        let before = history.visibleItems
        history.select(before[1].id)
        history.select(before[2].id, extending: true)
        try history.move(history.selectedItems, to: reactions[1].id)

        // The same items in the same places, on the days they were saved.
        #expect(texts(history.visibleItems) == texts(before))
        #expect(history.visibleItems.map(\.captureDate) == before.map(\.captureDate))
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[0].id, reactions[1].id, reactions[1].id, reactions[0].id])
        #expect(texts(history.selectedItems) == ["note 2", "note 1"])
        #expect(history.count(in: .reaction(reactions[0].id)) == 2)
        #expect(history.count(in: .reaction(reactions[1].id)) == 2)
        #expect(try temporary.store.items() == history.items)
        // The arrow keys go on from the moved items.
        #expect(history.moveSelection(by: 1) == history.visibleItems[2].id)
        // An item already under the reaction is left alone, and nothing is recorded for Undo.
        let recorded = history.undoableChanges.count
        try history.move([history.visibleItems[1]], to: reactions[1].id)
        #expect(history.undoableChanges.count == recorded)
    }

    @Test func itemsMovedOutOfTheShownReactionLeaveTheItemThatFollowedSelected() throws {
        let (temporary, history) = try storeOfNotes(4)
        history.section = .reaction(reactions[0].id)
        let order = history.visibleItems.map(\.id)
        history.select(order[1])
        try history.move(history.selectedItems, to: reactions[2].id)
        #expect(history.visibleItems.map(\.id) == [order[0], order[2], order[3]])
        #expect(history.selection == [order[2]])
        // With nothing after, the item before is selected.
        history.select(order[3])
        try history.move(history.selectedItems, to: reactions[2].id)
        #expect(history.selection == [order[2]])
        history.section = .reaction(reactions[2].id)
        #expect(texts(history.visibleItems) == ["note 2", "note 0"])
        #expect(try temporary.store.items().count == 4)
    }

    @Test func undoTakesBackTheLatestMoveAndRedoMakesItAgain() throws {
        let (temporary, history) = try storeOfNotes(3)
        let before = history.visibleItems
        try history.move([before[0], before[1]], to: reactions[1].id)
        try history.move([history.visibleItems[0]], to: reactions[2].id)
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[2].id, reactions[1].id, reactions[0].id])

        try history.undo()
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[1].id, reactions[1].id, reactions[0].id])
        #expect(texts(history.selectedItems) == ["note 2"])
        try history.undo()
        #expect(history.visibleItems == before)
        #expect(texts(history.selectedItems) == ["note 2", "note 1"])
        // Nothing is left to take back.
        try history.undo()
        #expect(history.visibleItems == before)

        try history.redo()
        try history.redo()
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[2].id, reactions[1].id, reactions[0].id])
        // A new move leaves nothing to make again.
        try history.undo()
        try history.move([history.visibleItems[2]], to: reactions[3].id)
        #expect(history.redoableChanges.isEmpty)
        #expect(try temporary.store.items() == history.items)
    }

    @Test func undoSkipsAnItemChangedInTheFinder() throws {
        let (temporary, history) = try storeOfNotes(3)
        try history.move(Array(history.visibleItems.prefix(2)), to: reactions[1].id)
        // Renamed in the Finder since: it is no longer where the move put it.
        let renamed = temporary.store.fileURL(of: history.visibleItems[0])
        try FileManager.default.moveItem(at: renamed, to: renamed.deletingLastPathComponent().appending(path: "renamed.txt"))
        history.reload()
        try history.undo()
        #expect(texts(history.items(in: .reaction(reactions[1].id))) == ["note 2"])
        #expect(texts(history.items(in: .reaction(reactions[0].id))) == ["note 1", "note 0"])
    }

    private func trashedNames(of temporary: TemporaryStore) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: temporary.directory.appending(path: "Trash").path(percentEncoded: false))) ?? []).sorted()
    }

    @Test func undoPutsRemovedItemsBackSelectedAndRedoRemovesThemAgain() throws {
        let (temporary, history) = try storeOfNotes(4)
        let before = history.visibleItems
        history.select(before[1].id)
        history.select(before[2].id, extending: true)
        try history.remove(history.selectedItems)
        #expect(texts(history.visibleItems) == ["note 3", "note 0"])
        #expect(trashedNames(of: temporary).count == 2)

        try history.undo()
        // The same items in the same places, and nothing of them left in the Trash.
        #expect(history.visibleItems == before)
        #expect(history.selection == [before[1].id, before[2].id])
        #expect(trashedNames(of: temporary).isEmpty)
        #expect(try temporary.store.items() == before)

        try history.redo()
        #expect(texts(history.visibleItems) == ["note 3", "note 0"])
        #expect(history.selection == [before[3].id])
        #expect(trashedNames(of: temporary).count == 2)
        try history.undo()
        #expect(history.visibleItems == before)
        // Nothing is left to take back.
        try history.undo()
        #expect(history.visibleItems == before)
    }

    @Test func undoTakesBackMovesAndRemovalsInTheOrderTheyWereMade() throws {
        let (temporary, history) = try storeOfNotes(3)
        let before = history.visibleItems
        try history.move([before[0]], to: reactions[1].id)
        try history.remove([history.visibleItems[1]])
        try history.move([history.visibleItems[1]], to: reactions[2].id)
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[1].id, reactions[2].id])

        try history.undo()
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[1].id, reactions[0].id])
        try history.undo()
        #expect(texts(history.visibleItems) == ["note 2", "note 1", "note 0"])
        #expect(texts(history.selectedItems) == ["note 1"])
        try history.undo()
        #expect(history.visibleItems == before)
        #expect(history.undoableChanges.isEmpty && history.redoableChanges.count == 3)
        try history.redo()
        try history.redo()
        try history.redo()
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[1].id, reactions[2].id])
        #expect(trashedNames(of: temporary).count == 1)

        // Put back while only its reaction is shown, an item that went there is not selected in passing.
        history.section = .reaction(reactions[2].id)
        try history.undo()
        try history.undo()
        #expect(texts(history.visibleItems).isEmpty && history.selection.isEmpty)
        #expect(try temporary.store.items().count == 3)
    }

    @Test func aRemovalTheTrashNoLongerHoldsIsSkippedAndOneItKeepsNoPlaceForEndsUndo() throws {
        let (temporary, history) = try storeOfNotes(3)
        try history.move([history.visibleItems[0]], to: reactions[1].id)
        try history.remove([history.visibleItems[2]])
        // The Trash emptied since.
        try FileManager.default.removeItem(at: temporary.directory.appending(path: "Trash"))
        try history.undo()
        #expect(texts(history.visibleItems) == ["note 2", "note 1"])
        #expect(history.redoableChanges.isEmpty)
        // The move before it is still there to take back.
        try history.undo()
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[0].id, reactions[0].id])

        // A Trash that does not say where it keeps a file, as the Recycle Bin does not:
        // the removal cannot be taken back, and nothing made before it either.
        let silent = ItemStore(rootDirectory: temporary.store.rootDirectory, moveToTrash: { file in
            try FileManager.default.removeItem(at: file)
            return nil
        })
        let other = History(store: silent)
        try other.move([other.visibleItems[0]], to: reactions[1].id)
        #expect(other.undoableChanges.count == 1)
        try other.remove([other.visibleItems[1]])
        #expect(other.undoableChanges.isEmpty && other.redoableChanges.isEmpty)
        try other.undo()
        #expect(other.visibleItems.map(\.reactionIdentifier) == [reactions[1].id])
    }

    @Test func aReviewStartsAtTheSelectedItemElseTheFirstAndStopsAtEitherEnd() throws {
        let (temporary, history) = try storeOfNotes(4)
        let order = history.visibleItems.map(\.id)
        #expect(!history.isReviewing)
        history.beginReview()
        #expect(history.isReviewing)
        #expect(history.reviewedItem?.id == order[0])
        #expect(history.selection == [order[0]])
        #expect(history.reviewPosition.map { [$0.place, $0.count] } == [1, 4])
        history.review(by: -1)
        #expect(history.reviewedItem?.id == order[0])
        for _ in 0..<5 { history.review(by: 1) }
        #expect(history.reviewPosition.map { [$0.place, $0.count] } == [4, 4])
        // The item a review ends on stays selected, and the next review starts there.
        history.review(by: -1)
        history.endReview()
        #expect(!history.isReviewing && history.selection == [order[2]])
        history.select(order[1])
        history.select(order[2], extending: true)
        history.beginReview()
        #expect(history.selection == [order[1]])
        // Up and down, and Shift, as Quick Look passes them on: one item, never a run.
        #expect(history.moveSelection(vertically: 1, extending: true) == order[2])
        #expect(history.selection == [order[2]])
        #expect(history.moveSelection(by: -1, extending: true) == order[1])
        #expect(history.selection == [order[1]])
        #expect(try temporary.store.items().count == 4)
    }

    @Test func inAReviewAMoveOrARemovalShowsTheItemThatFollowed() throws {
        let (temporary, history) = try storeOfNotes(5)
        history.beginReview()
        // Among all items the moved item is still shown, and the review steps past it.
        try history.moveReviewedItem(to: reactions[1].id)
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 3"])
        #expect(history.visibleItems.map(\.reactionIdentifier).prefix(2) == [reactions[1].id, reactions[0].id])
        // The reaction it is under already keeps it there and goes on.
        try history.moveReviewedItem(to: reactions[0].id)
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 2"])
        #expect(history.undoableChanges.count == 1)
        try history.removeReviewedItem()
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 1"])
        #expect(texts(history.visibleItems) == ["note 4", "note 3", "note 1", "note 0"])
        // Undo shows the item it put back.
        try history.moveReviewedItem(to: reactions[2].id)
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 0"])
        try history.undo()
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 1"])

        // Under one reaction a moved item leaves, and the one that followed is shown;
        // after the last, the one before; and then there is nothing left.
        history.section = .reaction(reactions[0].id)
        #expect(texts(history.visibleItems) == ["note 3", "note 1", "note 0"])
        history.review(by: 1)
        try history.moveReviewedItem(to: reactions[3].id)
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 0"])
        try history.moveReviewedItem(to: reactions[3].id)
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 3"])
        try history.moveReviewedItem(to: reactions[3].id)
        #expect(history.reviewedItem == nil && history.reviewPosition == nil)
        try history.moveReviewedItem(to: reactions[3].id)
        try history.removeReviewedItem()
        #expect(try temporary.store.items().count == 4)
    }

    @Test func aDragCarriesTheSelectionWhenItStartsInItElseTheOneItem() throws {
        let (temporary, history) = try storeOfNotes(3)
        let items = history.visibleItems
        history.select(items[0].id)
        history.select(items[1].id, toggling: true)
        #expect(history.items(inDraggedItemsData: history.draggedItemsData(startingAt: items[1])) == [items[0], items[1]])
        #expect(history.items(inDraggedItemsData: history.draggedItemsData(startingAt: items[2])) == [items[2]])
        // An item gone since the drag began is not among them, and other data holds none.
        let dragged = history.draggedItemsData(startingAt: items[1])
        try history.remove([items[0]])
        #expect(history.items(inDraggedItemsData: dragged) == [items[1]])
        #expect(history.items(inDraggedItemsData: Data("not a list".utf8)).isEmpty)
        // The type is one the system knows in any process, and no file's own.
        #expect(UTType(History.draggedItemsType.identifier) == History.draggedItemsType)
        #expect(History.draggedItemsType.isDynamic && History.draggedItemsType.conforms(to: .data))
        #expect(try temporary.store.items() == [items[1], items[2]])
    }

    @Test func aDigitNamesTheReactionInThatPlaceOnTheButton() {
        #expect(HistoryContent.reaction(numbered: "1", among: reactions) == reactions[0])
        #expect(HistoryContent.reaction(numbered: "5", among: reactions) == reactions[4])
        for other in ["0", "6", "12", "a", "", "!"] {
            #expect(HistoryContent.reaction(numbered: other, among: reactions) == nil, "\(other)")
        }
    }

    @Test func aMenuActsOnTheSelectionWhenItsCellIsInItElseOnItsCellAlone() throws {
        let (_, history) = try storeOfNotes(3)
        let items = history.visibleItems
        history.select(items[0].id)
        history.select(items[1].id, toggling: true)
        #expect(history.targets(of: items[1]).map(\.id) == [items[0].id, items[1].id])
        #expect(history.targets(of: items[2]).map(\.id) == [items[2].id])
    }

    @Test func aSelectionKeepsWhatStillExistsAfterTheFolderChanges() throws {
        let (temporary, history) = try storeOfNotes(2)
        let items = history.visibleItems
        history.selectAll()
        try FileManager.default.removeItem(at: temporary.store.fileURL(of: items[0]))
        history.reload()
        #expect(history.selection == [items[1].id])
    }

    @Test func anItemIsCalledByItsTitleOrItsNameWithoutDateAndExtension() throws {
        let temporary = try TemporaryStore()
        let titled = try temporary.store.save(
            Capture(content: .image(Data([1]), typeIdentifier: "public.png"), pageTitle: "NASA on X"), reaction: reactions[0], method: .drop, date: start
        )
        let document = temporary.directory.appending(path: "Quarterly report.pdf")
        try Data([1]).write(to: document)
        let untitled = try temporary.store.save(Capture(content: .file(document)), reaction: reactions[0], method: .drop, date: start)
        #expect(History.title(of: titled) == "NASA on X")
        #expect(History.title(of: untitled) == "Quarterly report")
    }

    /// An item of the grid with the given name on disk, as the store would read it.
    private func item(named name: String, _ payload: Item.Payload, _ provenance: Provenance = Provenance(method: .drop)) -> Item {
        Item(id: ItemID("like/2027-01-15 00.00 \(name)"), reactionIdentifier: "like", payload: payload, provenance: provenance, captureDate: start)
    }

    @Test func aCellNamesAnItemOnlyWhereItsPreviewDoesNot() {
        let sentence = "A sentence worth keeping.\nAnd a second line."
        // A text's name is its first line, which its preview shows.
        #expect(ItemCell.title(under: item(named: "A sentence worth keeping..txt", .text(sentence))) == nil)
        #expect(ItemCell.title(under: item(named: "x.txt", .text(sentence), Provenance(method: .drop, title: "A sentence worth keeping."))) == nil)
        #expect(ItemCell.title(under: item(named: "x.txt", .text(sentence), Provenance(method: .drop, pageTitle: "NASA on X"))) == "NASA on X")

        // An untitled link's name is its host, which its preview shows.
        let address = URL(string: "https://Example.com/article")!
        #expect(ItemCell.title(under: item(named: "example.com.webloc", .link(address))) == nil)
        #expect(ItemCell.title(under: item(named: "x.webloc", .link(address), Provenance(method: .drop, title: "An article"))) == "An article")

        // A picture's preview says nothing of its name.
        #expect(ItemCell.title(under: item(named: "photo.png", .image(fileName: "photo.png"))) == "photo")
        #expect(ItemCell.title(under: item(named: "Quarterly report.pdf", .file(fileName: "Quarterly report.pdf"))) == "Quarterly report")
    }

    @Test func aCellSaysWhereAnItemCameFromOnlyAsFarAsNothingNearerDoes() {
        let safari = SourceApplication(identifier: "com.apple.Safari", name: "Safari")
        let post = Provenance(method: .browserExtension, application: safari, pageURL: URL(string: "https://www.X.com/NASA/status/1"))
        let photo = item(named: "photo.png", .image(fileName: "photo.png"), post)
        #expect(ItemCell.origin(of: photo, under: .day) == "x.com")
        #expect(ItemCell.origin(of: photo, under: .site) == "Safari", "the heading names the site")
        #expect(ItemCell.origin(of: photo, under: .application) == "x.com")

        // A link's preview names the site it leads to.
        let address = URL(string: "https://www.example.com/article")!
        let link = item(named: "example.com.webloc", .link(address), Provenance(method: .drop, application: safari))
        #expect(ItemCell.origin(of: link, under: .day) == "Safari")
        #expect(ItemCell.origin(of: link, under: .application) == nil)
        let linkOnAPage = item(
            named: "example.com.webloc", .link(address),
            Provenance(method: .browserExtension, application: safari, pageURL: URL(string: "https://news.example/today"))
        )
        #expect(ItemCell.origin(of: linkOnAPage, under: .day) == "news.example")
        #expect(ItemCell.origin(of: linkOnAPage, under: .site) == "Safari")

        #expect(ItemCell.origin(of: item(named: "note.txt", .text("note")), under: .day) == nil)
    }
}
