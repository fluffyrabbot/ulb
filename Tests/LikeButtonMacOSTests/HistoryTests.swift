import AppKit
import Foundation
import os
import SwiftUI
import Testing
import UniformTypeIdentifiers
import LikeButtonApplicationInterface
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

    @Test func sectionsHoldEachReactionAndEachKind() async throws {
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
        await history.waitUntilShown()
        #expect(history.count(in: .all) == 5)
        #expect(history.count(in: .reaction(reactions[1].id)) == 2)
        #expect(history.count(in: .reaction(reactions[4].id)) == 0)
        for kind in ItemKind.allCases {
            #expect(history.count(in: .kind(kind)) == 1, "\(kind)")
        }
        history.section = .kind(.videos)
        await history.waitUntilShown()
        #expect(history.visibleItems.first?.id.rawValue.hasSuffix(" clip.mp4") == true)
    }

    @Test func aSearchNeedsEveryWordSomewhereInTheItem() async throws {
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
        await history.waitUntilShown()
        #expect(history.visibleItems.count == 1)
        history.searchText = "andromeda MERGING"
        await history.waitUntilShown()
        #expect(texts(history.visibleItems) == ["Andromeda is merging"])
        history.searchText = "andromeda nasa"
        await history.waitUntilShown()
        #expect(history.visibleItems.isEmpty)
        history.searchText = "imgur.com"
        await history.waitUntilShown()
        #expect(history.visibleItems.map(\.payload) == [.link(URL(string: "https://imgur.com/gallery/x")!)])
        history.searchText = "   "
        await history.waitUntilShown()
        #expect(history.visibleItems.count == 3)
        // A search is within the chosen section.
        history.section = .reaction(reactions[0].id)
        history.searchText = "nasa"
        await history.waitUntilShown()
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

    @Test func itemsAreGroupedByTheDayTheyWereSaved() async throws {
        let temporary = try TemporaryStore()
        for (offset, text) in [(0.0, "first day"), (60, "first day later"), (86_400 * 3, "another day")] {
            try temporary.store.save(Capture(content: .text(text)), reaction: reactions[0], method: .drop, date: start.addingTimeInterval(offset))
        }
        let now = start.addingTimeInterval(86_400 * 3)
        let history = History(store: temporary.store, currentDate: { now })
        await history.waitUntilShown()
        let days = history.visibleGroups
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
    private func storeOfOrigins(calendar: Calendar = .current, now: Date = Date()) throws -> (TemporaryStore, History) {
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
        return (temporary, History(store: temporary.store, calendar: calendar, currentDate: { now }))
    }

    @Test func groupedBySiteOrApplicationEachOriginsItemsAreTogetherNewestOriginFirst() async throws {
        let (temporary, history) = try storeOfOrigins()
        await history.waitUntilShown()
        let byDay = history.visibleItems
        #expect(history.grouping == .day && history.visibleGroups.count == 4)

        history.grouping = .site
        await history.waitUntilShown()
        var groups = history.visibleGroups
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
        await history.waitUntilShown()
        #expect(history.reviewPosition.map { [$0.place, $0.count] } == [3, 7])
        history.endReview()

        history.grouping = .application
        await history.waitUntilShown()
        groups = history.visibleGroups
        #expect(groups.map(\.title) == ["Clipboard", "Safari", "Chromium", "No Application Recorded"])
        #expect(groups.map { $0.items.count } == [2, 2, 2, 1])
        #expect(Set(groups.map(\.id)).count == 4)

        // A search and a section narrow what is gathered.
        history.searchText = "nasa"
        history.grouping = .site
        await history.waitUntilShown()
        #expect(history.visibleGroups.map(\.title) == ["x.com"])
        #expect(texts(history.visibleItems) == ["x middle", "x oldest"])
        history.searchText = ""
        history.section = .reaction(reactions[3].id)
        await history.waitUntilShown()
        #expect(history.visibleGroups.map(\.title) == ["example.com"])
        #expect(try temporary.store.items().count == 7)
    }

    @Test func groupedByWeekOrMonthTheItemsStayInTheOrderTheyWereSaved() async throws {
        let now = start.addingTimeInterval(86_400 * 41)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        calendar.firstWeekday = 1
        let (temporary, history) = try storeOfOrigins(calendar: calendar, now: now)
        await history.waitUntilShown()
        let byDay = history.visibleItems

        history.grouping = .week
        await history.waitUntilShown()
        #expect(history.visibleItems == byDay)
        let weeks = history.visibleGroups
        #expect(weeks.map(\.title) == ["This Week", "Week of January 24", "Week of January 10"])
        #expect(weeks.map { $0.items.count } == [3, 1, 3])
        history.grouping = .month
        await history.waitUntilShown()
        let months = history.visibleGroups
        #expect(months.map(\.title) == ["This Month", "Last Month"])
        #expect(months.map { $0.items.count } == [3, 4])
        #expect(months.flatMap(\.items) == byDay)
        #expect(try temporary.store.items().count == 7)
    }

    @Test func theGroupingIsKeptForTheNextLaunch() async throws {
        let temporary = try TemporaryStore()
        let (preferences, removePreferences) = try temporaryPreferences()
        defer { removePreferences() }
        let history = History(store: temporary.store, preferences: preferences)
        await history.waitUntilShown()
        #expect(history.grouping == .day)
        history.grouping = .site
        await history.waitUntilShown()
        #expect(History(store: temporary.store, preferences: preferences).grouping == .site)
        // A value this version does not know reads as the day.
        preferences.defaults.set("fortnight", forKey: Preferences.historyGroupingKey)
        #expect(History(store: temporary.store, preferences: preferences).grouping == .day)
        // With no preferences, as the tests make a history, nothing is kept.
        #expect(History(store: temporary.store).grouping == .day)
    }

    @Test func clicksSelectAloneToggleWithCommandAndRunWithShift() async throws {
        let (temporary, history) = try storeOfNotes(5)
        await history.waitUntilShown()
        defer { withExtendedLifetime(temporary) {} }
        await history.waitUntilShown()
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
        await history.waitUntilShown()
        #expect(history.selection.isEmpty)
    }

    @Test func arrowsMoveOnePlaceOrOneRowAndStopAtTheEnds() async throws {
        let (temporary, history) = try storeOfNotes(7)
        await history.waitUntilShown()
        defer { withExtendedLifetime(temporary) {} }
        await history.waitUntilShown()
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

    @Test func upAndDownFollowEachDaysOwnRows() async throws {
        let temporary = try TemporaryStore()
        // Two days: the newer holds two items, the older three.
        for (offset, text) in [(0.0, "old a"), (60, "old b"), (120, "old c"), (86_400 * 2, "new a"), (86_400 * 2 + 60, "new b")] {
            try temporary.store.save(Capture(content: .text(text)), reaction: reactions[0], method: .drop, date: start.addingTimeInterval(offset))
        }
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        history.columnCount = 3
        let order = history.visibleItems.map(\.id)
        #expect(texts(history.visibleItems) == ["new b", "new a", "old c", "old b", "old a"])
        history.select(order[1])
        // From the newer day's second cell, Down reaches the older day's second cell.
        #expect(history.moveSelection(vertically: 1) == order[3])
        #expect(history.moveSelection(vertically: -1) == order[1])
    }

    @Test func movingToTheTrashSelectsTheItemThatFollowed() async throws {
        let (temporary, history) = try storeOfNotes(4)
        await history.waitUntilShown()
        let order = history.visibleItems.map(\.id)
        history.select(order[1])
        history.select(order[2], extending: true)
        try await history.remove(history.selectedItems)
        #expect(history.visibleItems.map(\.id) == [order[0], order[3]])
        #expect(history.selection == [order[3]])
        // With nothing after, the item before is selected.
        try await history.remove(history.selectedItems)
        #expect(history.selection == [order[0]])
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.directory.appending(path: "Trash").path(percentEncoded: false)).count == 3)
    }

    @Test func itemsMovedToAnotherReactionStaySelectedWhereTheyAreStillShown() async throws {
        let (temporary, history) = try storeOfNotes(4)
        await history.waitUntilShown()
        let before = history.visibleItems
        history.select(before[1].id)
        history.select(before[2].id, extending: true)
        try await history.move(history.selectedItems, to: reactions[1].id)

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
        try await history.move([history.visibleItems[1]], to: reactions[1].id)
        #expect(history.undoableChanges.count == recorded)
    }

    @Test func itemsMovedOutOfTheShownReactionLeaveTheItemThatFollowedSelected() async throws {
        let (temporary, history) = try storeOfNotes(4)
        history.section = .reaction(reactions[0].id)
        await history.waitUntilShown()
        let order = history.visibleItems.map(\.id)
        history.select(order[1])
        try await history.move(history.selectedItems, to: reactions[2].id)
        #expect(history.visibleItems.map(\.id) == [order[0], order[2], order[3]])
        #expect(history.selection == [order[2]])
        // With nothing after, the item before is selected.
        history.select(order[3])
        try await history.move(history.selectedItems, to: reactions[2].id)
        #expect(history.selection == [order[2]])
        history.section = .reaction(reactions[2].id)
        await history.waitUntilShown()
        #expect(texts(history.visibleItems) == ["note 2", "note 0"])
        #expect(try temporary.store.items().count == 4)
    }

    @Test func undoTakesBackTheLatestMoveAndRedoMakesItAgain() async throws {
        let (temporary, history) = try storeOfNotes(3)
        await history.waitUntilShown()
        let before = history.visibleItems
        try await history.move([before[0], before[1]], to: reactions[1].id)
        try await history.move([history.visibleItems[0]], to: reactions[2].id)
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[2].id, reactions[1].id, reactions[0].id])

        try await history.undo()
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[1].id, reactions[1].id, reactions[0].id])
        #expect(texts(history.selectedItems) == ["note 2"])
        try await history.undo()
        #expect(history.visibleItems == before)
        #expect(texts(history.selectedItems) == ["note 2", "note 1"])
        // Nothing is left to take back.
        try await history.undo()
        #expect(history.visibleItems == before)

        try await history.redo()
        try await history.redo()
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[2].id, reactions[1].id, reactions[0].id])
        // A new move leaves nothing to make again.
        try await history.undo()
        try await history.move([history.visibleItems[2]], to: reactions[3].id)
        #expect(history.redoableChanges.isEmpty)
        #expect(try temporary.store.items() == history.items)
    }

    @Test func undoSkipsAnItemChangedInTheFinder() async throws {
        let (temporary, history) = try storeOfNotes(3)
        await history.waitUntilShown()
        try await history.move(Array(history.visibleItems.prefix(2)), to: reactions[1].id)
        // Renamed in the Finder since: it is no longer where the move put it.
        let renamed = temporary.store.fileURL(of: history.visibleItems[0])
        try FileManager.default.moveItem(at: renamed, to: renamed.deletingLastPathComponent().appending(path: "renamed.txt"))
        history.reload()
        await history.waitUntilShown()
        try await history.undo()
        #expect(texts(history.items(in: .reaction(reactions[1].id))) == ["note 2"])
        #expect(texts(history.items(in: .reaction(reactions[0].id))) == ["note 1", "note 0"])
    }

    private func trashedNames(of temporary: TemporaryStore) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: temporary.directory.appending(path: "Trash").path(percentEncoded: false))) ?? []).sorted()
    }

    @Test func undoPutsRemovedItemsBackSelectedAndRedoRemovesThemAgain() async throws {
        let (temporary, history) = try storeOfNotes(4)
        await history.waitUntilShown()
        let before = history.visibleItems
        history.select(before[1].id)
        history.select(before[2].id, extending: true)
        try await history.remove(history.selectedItems)
        #expect(texts(history.visibleItems) == ["note 3", "note 0"])
        #expect(trashedNames(of: temporary).count == 2)

        try await history.undo()
        // The same items in the same places, and nothing of them left in the Trash.
        #expect(history.visibleItems == before)
        #expect(history.selection == [before[1].id, before[2].id])
        #expect(trashedNames(of: temporary).isEmpty)
        #expect(try temporary.store.items() == before)

        try await history.redo()
        #expect(texts(history.visibleItems) == ["note 3", "note 0"])
        #expect(history.selection == [before[3].id])
        #expect(trashedNames(of: temporary).count == 2)
        try await history.undo()
        #expect(history.visibleItems == before)
        // Nothing is left to take back.
        try await history.undo()
        #expect(history.visibleItems == before)
    }

    @Test func undoTakesBackMovesAndRemovalsInTheOrderTheyWereMade() async throws {
        let (temporary, history) = try storeOfNotes(3)
        await history.waitUntilShown()
        let before = history.visibleItems
        try await history.move([before[0]], to: reactions[1].id)
        try await history.remove([history.visibleItems[1]])
        try await history.move([history.visibleItems[1]], to: reactions[2].id)
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[1].id, reactions[2].id])

        try await history.undo()
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[1].id, reactions[0].id])
        try await history.undo()
        #expect(texts(history.visibleItems) == ["note 2", "note 1", "note 0"])
        #expect(texts(history.selectedItems) == ["note 1"])
        try await history.undo()
        #expect(history.visibleItems == before)
        #expect(history.undoableChanges.isEmpty && history.redoableChanges.count == 3)
        try await history.redo()
        try await history.redo()
        try await history.redo()
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[1].id, reactions[2].id])
        #expect(trashedNames(of: temporary).count == 1)

        // Put back while only its reaction is shown, an item that went there is not selected in passing.
        history.section = .reaction(reactions[2].id)
        await history.waitUntilShown()
        try await history.undo()
        try await history.undo()
        #expect(texts(history.visibleItems).isEmpty && history.selection.isEmpty)
        #expect(try temporary.store.items().count == 3)
    }

    @Test func aRemovalTheTrashNoLongerHoldsIsSkippedAndOneItKeepsNoPlaceForEndsUndo() async throws {
        let (temporary, history) = try storeOfNotes(3)
        await history.waitUntilShown()
        try await history.move([history.visibleItems[0]], to: reactions[1].id)
        try await history.remove([history.visibleItems[2]])
        // The Trash emptied since.
        try FileManager.default.removeItem(at: temporary.directory.appending(path: "Trash"))
        try await history.undo()
        #expect(texts(history.visibleItems) == ["note 2", "note 1"])
        #expect(history.redoableChanges.isEmpty)
        // The move before it is still there to take back.
        try await history.undo()
        #expect(history.visibleItems.map(\.reactionIdentifier) == [reactions[0].id, reactions[0].id])

        // A Trash that does not say where it keeps a file, as the Recycle Bin does not:
        // the removal cannot be taken back, and nothing made before it either.
        let silent = ItemStore(rootDirectory: temporary.store.rootDirectory, moveToTrash: { file in
            try FileManager.default.removeItem(at: file)
            return nil
        })
        let other = History(store: silent)
        await other.waitUntilShown()
        try await other.move([other.visibleItems[0]], to: reactions[1].id)
        #expect(other.undoableChanges.count == 1)
        try await other.remove([other.visibleItems[1]])
        #expect(other.undoableChanges.isEmpty && other.redoableChanges.isEmpty)
        try await other.undo()
        #expect(other.visibleItems.map(\.reactionIdentifier) == [reactions[1].id])
    }

    @Test func aReviewStartsAtTheSelectedItemElseTheFirstAndStopsAtEitherEnd() async throws {
        let (temporary, history) = try storeOfNotes(4)
        await history.waitUntilShown()
        let order = history.visibleItems.map(\.id)
        #expect(!history.isReviewing)
        history.beginReview()
        await history.waitUntilShown()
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
        await history.waitUntilShown()
        #expect(!history.isReviewing && history.selection == [order[2]])
        history.select(order[1])
        history.select(order[2], extending: true)
        history.beginReview()
        await history.waitUntilShown()
        #expect(history.selection == [order[1]])
        // Up and down, and Shift, as Quick Look passes them on: one item, never a run.
        #expect(history.moveSelection(vertically: 1, extending: true) == order[2])
        #expect(history.selection == [order[2]])
        #expect(history.moveSelection(by: -1, extending: true) == order[1])
        #expect(history.selection == [order[1]])
        #expect(try temporary.store.items().count == 4)
    }

    @Test func inAReviewAMoveOrARemovalShowsTheItemThatFollowed() async throws {
        let (temporary, history) = try storeOfNotes(5)
        await history.waitUntilShown()
        history.beginReview()
        await history.waitUntilShown()
        // Among all items the moved item is still shown, and the review steps past it.
        try await history.moveReviewedItem(to: reactions[1].id)
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 3"])
        #expect(history.visibleItems.map(\.reactionIdentifier).prefix(2) == [reactions[1].id, reactions[0].id])
        // The reaction it is under already keeps it there and goes on.
        try await history.moveReviewedItem(to: reactions[0].id)
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 2"])
        #expect(history.undoableChanges.count == 1)
        try await history.removeReviewedItem()
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 1"])
        #expect(texts(history.visibleItems) == ["note 4", "note 3", "note 1", "note 0"])
        // Undo shows the item it put back.
        try await history.moveReviewedItem(to: reactions[2].id)
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 0"])
        try await history.undo()
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 1"])

        // Under one reaction a moved item leaves, and the one that followed is shown;
        // after the last, the one before; and then there is nothing left.
        history.section = .reaction(reactions[0].id)
        await history.waitUntilShown()
        #expect(texts(history.visibleItems) == ["note 3", "note 1", "note 0"])
        history.review(by: 1)
        try await history.moveReviewedItem(to: reactions[3].id)
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 0"])
        try await history.moveReviewedItem(to: reactions[3].id)
        #expect(texts([history.reviewedItem].compactMap { $0 }) == ["note 3"])
        try await history.moveReviewedItem(to: reactions[3].id)
        #expect(history.reviewedItem == nil && history.reviewPosition == nil)
        try await history.moveReviewedItem(to: reactions[3].id)
        try await history.removeReviewedItem()
        #expect(try temporary.store.items().count == 4)
    }

    @Test func aDragCarriesTheSelectionWhenItStartsInItElseTheOneItem() async throws {
        let (temporary, history) = try storeOfNotes(3)
        await history.waitUntilShown()
        let items = history.visibleItems
        history.select(items[0].id)
        history.select(items[1].id, toggling: true)
        #expect(history.items(inDraggedItemsData: history.draggedItemsData(startingAt: items[1])) == [items[0], items[1]])
        #expect(history.items(inDraggedItemsData: history.draggedItemsData(startingAt: items[2])) == [items[2]])
        // An item gone since the drag began is not among them, and other data holds none.
        let dragged = history.draggedItemsData(startingAt: items[1])
        try await history.remove([items[0]])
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

    @Test func aMenuActsOnTheSelectionWhenItsCellIsInItElseOnItsCellAlone() async throws {
        let (temporary, history) = try storeOfNotes(3)
        await history.waitUntilShown()
        defer { withExtendedLifetime(temporary) {} }
        await history.waitUntilShown()
        let items = history.visibleItems
        history.select(items[0].id)
        history.select(items[1].id, toggling: true)
        #expect(history.targets(of: items[1]).map(\.id) == [items[0].id, items[1].id])
        #expect(history.targets(of: items[2]).map(\.id) == [items[2].id])
    }

    @Test func aSelectionKeepsWhatStillExistsAfterTheFolderChanges() async throws {
        let (temporary, history) = try storeOfNotes(2)
        await history.waitUntilShown()
        let items = history.visibleItems
        history.selectAll()
        try FileManager.default.removeItem(at: temporary.store.fileURL(of: items[0]))
        history.reload()
        await history.waitUntilShown()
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

    // MARK: - Pro Capabilities, Incremental Index, and Discovery UI

    private final class MutableEnrichmentReader: EnrichmentReading {
        private let state = OSAllocatedUnfairLock<(ocr: [ItemID: String], link: [ItemID: String])>(initialState: ([:], [:]))

        func setOCR(_ text: String?, for itemID: ItemID) {
            state.withLock { $0.ocr[itemID] = text }
        }

        func setLink(_ text: String?, for itemID: ItemID) {
            state.withLock { $0.link[itemID] = text }
        }

        func ocrText(for itemID: ItemID) -> String? {
            state.withLock { $0.ocr[itemID] }
        }

        func linkText(for itemID: ItemID) -> String? {
            state.withLock { $0.link[itemID] }
        }

        func matchingItemIDs(forWords words: [String]) -> Set<ItemID> {
            matchingItemIDs(forWords: words, stage: .ocr)
        }

        func matchingItemIDs(forWords words: [String], stage: IndexedTextStage) -> Set<ItemID> {
            let foldedWords = words.map { SearchTextFolding.fold($0) }.filter { !$0.isEmpty }
            guard !foldedWords.isEmpty else { return [] }
            return state.withLock { current in
                let source = stage == .ocr ? current.ocr : current.link
                var matches: Set<ItemID> = []
                for (id, text) in source {
                    let folded = SearchTextFolding.fold(text)
                    if foldedWords.allSatisfy({ folded.contains($0) }) {
                        matches.insert(id)
                    }
                }
                return matches
            }
        }
    }

    /// What a private build adds to the window is known to it only as commands: each is
    /// shown where it is placed for as long as it is available, and what it has the
    /// window present or review leaves when the license no longer allows it.
    @Test func addedCommandsAreShownWherePlacedWhileAvailableAndWhatTheyBeginLeavesWithTheLicense() async throws {
        let temporary = try TemporaryStore()
        let note = try temporary.store.save(
            Capture(content: .text("Old words"), title: "Old Note"), reaction: reactions[0], method: .clipboard, date: start
        )
        let license = MutableLicenseProvider(isConfigured: true, status: .licensed(edition: "pro", email: nil))
        let isUnlocked: @MainActor @Sendable () -> Bool = { license.status != .unlicensed }
        let additions = HistoryWindowAdditions(commands: [
            HistoryCommand(
                id: "added-sheet", title: "Added", systemImage: "star", help: "Presents what is added",
                placement: .toolbar, keyEquivalent: "k",
                isAvailable: { _ in isUnlocked() },
                perform: { window in window.present(HistorySheet(whileAvailable: isUnlocked) { Text("Added sheet") }) }
            ),
            HistoryCommand(
                id: "added-review", title: "Review Again…", systemImage: "clock", placement: .reviewMenu,
                isAvailable: { _ in isUnlocked() },
                perform: { window in
                    window.beginReview(
                        rediscovering: [RediscoverEntry(itemID: note.id, ageDays: 40, score: 1, reason: "Not seen in 40 days")],
                        whileAvailable: isUnlocked
                    )
                }
            ),
            HistoryCommand(
                id: "added-never", title: "Never", systemImage: "xmark", placement: .vaultsMenu,
                isAvailable: { _ in false }, perform: { _ in }
            ),
        ])
        let history = History(
            store: temporary.store,
            catalog: ReactionCatalog(store: temporary.store, settings: temporary.settings),
            license: license,
            additions: additions
        )
        await history.waitForQuery()

        #expect(history.commands(at: .toolbar).map(\.id) == ["added-sheet"])
        #expect(history.commands(at: .reviewMenu).map(\.id) == ["added-review"])
        #expect(history.commands(at: .vaultsMenu).isEmpty)
        #expect(history.command(forKeyEquivalent: "k")?.id == "added-sheet")
        #expect(history.command(forKeyEquivalent: "j") == nil)

        // Command with the command's key performs it in the window.
        let window = HistoryWindow(history: history)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let commandK = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40
        ))
        #expect(window.performKeyEquivalent(with: commandK))
        for _ in 0..<50 where history.activeSheet == nil { await Task.yield() }
        guard case .added(let sheet) = history.activeSheet else {
            Issue.record("The command's sheet is not presented.")
            return
        }
        #expect(sheet.isAvailable())

        // The review an added command begins is of the items it names, each with why.
        history.activeSheet = nil
        await history.commands(at: .reviewMenu)[0].perform(history)
        await history.waitForQuery()
        #expect(history.isReviewing)
        #expect(history.section == .rediscover)
        #expect(history.count(in: .rediscover) == 1)
        #expect(history.reviewedItem?.id == note.id)
        #expect(history.rediscoverReason(for: note.id) == "Not seen in 40 days")

        // Without the license no command is shown, and what the commands began is gone.
        await history.commands(at: .toolbar)[0].perform(history)
        #expect(history.activeSheet != nil)
        license.setStatus(.unlicensed)
        for _ in 0..<50 where history.features.licenseStatus != .unlicensed { await Task.yield() }
        #expect(history.commands(at: .toolbar).isEmpty)
        #expect(history.commands(at: .reviewMenu).isEmpty)
        #expect(history.command(forKeyEquivalent: "k") == nil)
        #expect(history.activeSheet == nil)
        #expect(history.rediscoverEntries.isEmpty)
        #expect(!history.isReviewing)
        #expect(history.section == .all)
        #expect(!window.performKeyEquivalent(with: commandK))
    }

    private final class MutableLicenseProvider: LicenseProviding {
        let isConfigured: Bool
        private struct State: Sendable {
            var status: LicenseStatus
            var observers: [UUID: @Sendable (LicenseStatus) -> Void] = [:]
            var removedTokens: [UUID] = []
        }
        private let state: OSAllocatedUnfairLock<State>

        init(isConfigured: Bool, status: LicenseStatus) {
            self.isConfigured = isConfigured
            self.state = OSAllocatedUnfairLock(initialState: State(status: status))
        }

        var status: LicenseStatus {
            state.withLock(\.status)
        }

        var removedTokens: [UUID] {
            state.withLock(\.removedTokens)
        }

        func setStatus(_ newStatus: LicenseStatus) {
            let observers = state.withLock { state -> [@Sendable (LicenseStatus) -> Void] in
                state.status = newStatus
                return Array(state.observers.values)
            }
            for observer in observers {
                observer(newStatus)
            }
        }

        func addStatusObserver(_ observer: @escaping @Sendable (LicenseStatus) -> Void) -> UUID {
            let token = UUID()
            state.withLock { $0.observers[token] = observer }
            return token
        }

        func removeStatusObserver(_ id: UUID) {
            state.withLock { state in
                state.observers.removeValue(forKey: id)
                state.removedTokens.append(id)
            }
        }
    }

    private final class MutableStoreIndexer: StoreIndexing {
        private struct State: Sendable {
            var status: StoreIndexStatus
            var observers: [UUID: @Sendable (StoreIndexStatus) -> Void] = [:]
            var removedTokens: [UUID] = []
        }
        private let state: OSAllocatedUnfairLock<State>

        init(status: StoreIndexStatus = .idle) {
            self.state = OSAllocatedUnfairLock(initialState: State(status: status))
        }

        var currentStatus: StoreIndexStatus {
            get async { state.withLock(\.status) }
        }

        var removedTokens: [UUID] {
            state.withLock(\.removedTokens)
        }

        func setStatus(_ newStatus: StoreIndexStatus) {
            let observers = state.withLock { state -> [@Sendable (StoreIndexStatus) -> Void] in
                state.status = newStatus
                return Array(state.observers.values)
            }
            for observer in observers {
                observer(newStatus)
            }
        }

        func update(_ snapshot: StoreSnapshot, of store: ItemStore) async throws {}
        func pause() async {}
        func resume() async {}
        func stop() async {}

        func addStatusObserver(_ observer: @escaping @Sendable (StoreIndexStatus) -> Void) -> UUID {
            let token = UUID()
            state.withLock { $0.observers[token] = observer }
            return token
        }

        func removeStatusObserver(_ id: UUID) {
            state.withLock { state in
                state.observers.removeValue(forKey: id)
                state.removedTokens.append(id)
            }
        }
    }

    private func renderContent(_ history: History, size: NSSize = NSSize(width: 680, height: 480)) async throws -> NSBitmapImageRep {
        let hosting = NSHostingView(rootView: HistoryContent(history: history).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        // The items' side asks for the shown items again when it appears.
        await history.waitUntilShown()
        try await Task.sleep(for: .milliseconds(250))
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        return bitmap
    }

    /// Counts pixels that differ between two equal-sized bitmaps within a vertical pixel row range (0 = top).
    private func differingPixels(_ one: NSBitmapImageRep, _ other: NSBitmapImageRep, rows: Range<Int>? = nil) -> Int {
        let rowRange = rows ?? (0..<one.pixelsHigh)
        var count = 0
        for y in rowRange {
            for x in 0..<one.pixelsWide where one.colorAt(x: x, y: y) != other.colorAt(x: x, y: y) {
                count += 1
            }
        }
        return count
    }

    @Test func unlicensedSearchDiscoveryNoteAppearsAcrossGridListAndZeroHitOnlyWhenEligible() async throws {
        let temporary = try TemporaryStore()
        let photo = temporary.directory.appending(path: "receipt.png")
        try imageData(.png).write(to: photo)
        let savedPhoto = try temporary.store.save(
            Capture(content: .file(photo), pageTitle: "Grocery Receipt"),
            reaction: reactions[0],
            method: .drop,
            date: start
        )
        try temporary.store.save(
            Capture(content: .text("Plain note")),
            reaction: reactions[0],
            method: .clipboard,
            date: start.addingTimeInterval(60)
        )

        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        #expect(HistoryContent.unlicensedSearchNote == "Text inside saved images, PDFs, and links is searchable with Pro.")

        let unlicensed = MutableLicenseProvider(isConfigured: true, status: .unlicensed)
        let licensed = MutableLicenseProvider(isConfigured: true, status: .licensed(edition: "Pro", email: "pro@example.com"))
        let openSource = MutableLicenseProvider(isConfigured: false, status: .openSource)
        let unconfiguredUnlicensed = MutableLicenseProvider(isConfigured: false, status: .unlicensed)

        let history = History(store: temporary.store, catalog: catalog, license: unlicensed)
        await history.waitUntilShown()
        let licensedHistory = History(store: temporary.store, catalog: catalog, license: licensed)
        await licensedHistory.waitUntilShown()
        let openHistory = History(store: temporary.store, catalog: catalog, license: openSource)
        await openHistory.waitUntilShown()
        let unconfiguredHistory = History(store: temporary.store, catalog: catalog, license: unconfiguredUnlicensed)
        await unconfiguredHistory.waitUntilShown()
        #expect(history.items.count == 2 && savedPhoto.reactionIdentifier == reactions[0].id)
        for instance in [history, licensedHistory, openHistory, unconfiguredHistory] {
            _ = await instance.thumbnails.thumbnail(
                of: temporary.store.fileURL(of: savedPhoto), side: ThumbnailView.side, scale: 2
            )
            _ = await instance.thumbnails.thumbnail(
                of: temporary.store.fileURL(of: savedPhoto), side: ThumbnailView.rowSide, scale: 2
            )
        }

        // Empty search text -> hidden.
        #expect(!HistoryContent(history: history).showsUnlicensedSearchNote)

        // .grid with matching search hit -> visible only for configured + unlicensed.
        for instance in [history, licensedHistory, openHistory, unconfiguredHistory] {
            instance.layout = .grid
            instance.searchText = "Grocery"
            await instance.waitUntilShown()
            #expect(instance.visibleItems.count == 1)
        }
        #expect(HistoryContent(history: history).showsUnlicensedSearchNote)
        #expect(!HistoryContent(history: licensedHistory).showsUnlicensedSearchNote)
        #expect(!HistoryContent(history: openHistory).showsUnlicensedSearchNote)
        #expect(!HistoryContent(history: unconfiguredHistory).showsUnlicensedSearchNote)

        let gridUnlicensed = try await renderContent(history)
        let gridLicensed = try await renderContent(licensedHistory)
        let gridOpenSource = try await renderContent(openHistory)
        let gridUnconfigured = try await renderContent(unconfiguredHistory)
        let footerBand = (gridUnlicensed.pixelsHigh - Int(60 * CGFloat(gridUnlicensed.pixelsHigh) / 480))..<gridUnlicensed.pixelsHigh
        #expect(differingPixels(gridUnlicensed, gridLicensed, rows: footerBand) > 100)
        #expect(differingPixels(gridLicensed, gridOpenSource) == 0)
        #expect(differingPixels(gridLicensed, gridUnconfigured) == 0)

        // .list with matching search hit -> visible only for configured + unlicensed.
        for instance in [history, licensedHistory, openHistory] {
            instance.layout = .list
            await instance.waitUntilShown()
        }
        #expect(HistoryContent(history: history).showsUnlicensedSearchNote)
        let listUnlicensed = try await renderContent(history)
        let listLicensed = try await renderContent(licensedHistory)
        let listOpenSource = try await renderContent(openHistory)
        #expect(differingPixels(listUnlicensed, listLicensed, rows: footerBand) > 100)
        #expect(differingPixels(listLicensed, listOpenSource) == 0)

        // Zero-hit search (ContentUnavailableView.search) -> visible only for configured + unlicensed.
        for instance in [history, licensedHistory, openHistory] {
            instance.searchText = "nonexistent-needle"
            await instance.waitUntilShown()
            #expect(instance.visibleItems.isEmpty)
        }
        #expect(HistoryContent(history: history).showsUnlicensedSearchNote)
        let emptyUnlicensed = try await renderContent(history)
        let emptyLicensed = try await renderContent(licensedHistory)
        let emptyOpenSource = try await renderContent(openHistory)
        #expect(differingPixels(emptyUnlicensed, emptyLicensed, rows: footerBand) > 100)
        #expect(differingPixels(emptyLicensed, emptyOpenSource) == 0)

        // Live license activation hides the footer note immediately.
        unlicensed.setStatus(.licensed(edition: "Pro", email: "pro@example.com"))
        #expect(history.features.licenseStatus == .licensed(edition: "Pro", email: "pro@example.com"))
        #expect(!HistoryContent(history: history).showsUnlicensedSearchNote)
        let emptyAfterActivation = try await renderContent(history)
        #expect(differingPixels(emptyAfterActivation, emptyLicensed) == 0)
    }

    @Test func unlicensedSearchDiscoveryNoteChecksForImagesLinksOrPDFsOnly() async throws {
        // Store with only text and a video (not image/link/PDF) -> hidden.
        let textAndVideoTemp = try TemporaryStore()
        let video = textAndVideoTemp.directory.appending(path: "clip.mp4")
        try Data([0, 0, 0, 0x18]).write(to: video)
        try textAndVideoTemp.store.save(Capture(content: .file(video)), reaction: reactions[0], method: .drop, date: start)
        try textAndVideoTemp.store.save(Capture(content: .text("text note")), reaction: reactions[0], method: .clipboard, date: start)

        let unlicensed = MutableLicenseProvider(isConfigured: true, status: .unlicensed)
        let licensed = MutableLicenseProvider(isConfigured: true, status: .licensed(edition: "Pro", email: nil))
        let textVideoCatalog = ReactionCatalog(store: textAndVideoTemp.store, settings: textAndVideoTemp.settings)
        let textVideoHistory = History(store: textAndVideoTemp.store, catalog: textVideoCatalog, license: unlicensed)
        await textVideoHistory.waitUntilShown()
        let textVideoLicensed = History(store: textAndVideoTemp.store, catalog: textVideoCatalog, license: licensed)
        await textVideoLicensed.waitUntilShown()
        textVideoHistory.searchText = "missing"
        await textVideoHistory.waitUntilShown()
        textVideoLicensed.searchText = "missing"
        await textVideoLicensed.waitUntilShown()
        #expect(!textVideoHistory.contents.hasEnrichableMedia)
        #expect(!HistoryContent(history: textVideoHistory).showsUnlicensedSearchNote)
        #expect(differingPixels(try await renderContent(textVideoHistory), try await renderContent(textVideoLicensed)) == 0)

        // Store with a PDF only -> shown when searching while unlicensed.
        let pdfTemp = try TemporaryStore()
        let pdf = pdfTemp.directory.appending(path: "manual.PDF")
        try Data("%PDF-1.4".utf8).write(to: pdf)
        let savedPDF = try pdfTemp.store.save(Capture(content: .file(pdf)), reaction: reactions[0], method: .drop, date: start)
        let pdfCatalog = ReactionCatalog(store: pdfTemp.store, settings: pdfTemp.settings)
        let pdfHistory = History(store: pdfTemp.store, catalog: pdfCatalog, license: unlicensed)
        await pdfHistory.waitUntilShown()
        let pdfLicensed = History(store: pdfTemp.store, catalog: pdfCatalog, license: licensed)
        await pdfLicensed.waitUntilShown()
        pdfHistory.searchText = "manual"
        await pdfHistory.waitUntilShown()
        pdfLicensed.searchText = "manual"
        await pdfLicensed.waitUntilShown()
        #expect(pdfHistory.contents.hasEnrichableMedia)
        #expect(HistoryContent(history: pdfHistory).showsUnlicensedSearchNote)
        #expect(differingPixels(try await renderContent(pdfHistory), try await renderContent(pdfLicensed)) > 100)

        // Removing the PDF clears hasEnrichableMedia and hides the note.
        try await pdfHistory.remove([savedPDF])
        #expect(!pdfHistory.contents.hasEnrichableMedia)
        #expect(!HistoryContent(history: pdfHistory).showsUnlicensedSearchNote)

        // Store with a link only -> shown when searching while unlicensed.
        let linkTemp = try TemporaryStore()
        try linkTemp.store.save(
            Capture(content: .link(URL(string: "https://example.com/guide")!)),
            reaction: reactions[0],
            method: .drop,
            date: start
        )
        let linkCatalog = ReactionCatalog(store: linkTemp.store, settings: linkTemp.settings)
        let linkHistory = History(store: linkTemp.store, catalog: linkCatalog, license: unlicensed)
        await linkHistory.waitUntilShown()
        let linkLicensed = History(store: linkTemp.store, catalog: linkCatalog, license: licensed)
        await linkLicensed.waitUntilShown()
        linkHistory.searchText = "guide"
        await linkHistory.waitUntilShown()
        linkLicensed.searchText = "guide"
        await linkLicensed.waitUntilShown()
        #expect(linkHistory.contents.hasEnrichableMedia)
        #expect(HistoryContent(history: linkHistory).showsUnlicensedSearchNote)
        #expect(differingPixels(try await renderContent(linkHistory), try await renderContent(linkLicensed)) > 100)
    }

    @Test func indexingProgressIndicatorRendersAcrossLayoutsWithoutLayoutJump() async throws {
        let (temporary, _) = try storeOfNotes(2)
        let indexer = MutableStoreIndexer(
            status: StoreIndexStatus(
                isIndexing: true,
                catalogItemCount: 5,
                ocrIndexedCount: 2,
                pendingOCRCount: 3,
                linkIndexedCount: 0,
                pendingLinkCount: 0
            )
        )
        let history = History(
            store: temporary.store,
            catalog: ReactionCatalog(store: temporary.store, settings: temporary.settings),
            indexing: indexer
        )
        await history.waitUntilShown()
        for _ in 0..<50 where !history.indexStatus.isIndexing {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(HistoryContent.indexingProgressText(for: history.indexStatus) == "Indexing 2/5…")

        // In .grid, HistoryGridBar renders the progress without shifting the grid above it.
        history.layout = .grid
        await history.waitUntilShown()
        let gridIndexing = try await renderContent(history)
        // In .list, IndexingStatusPill renders as an overlay without shifting list rows.
        history.layout = .list
        await history.waitUntilShown()
        let listIndexing = try await renderContent(history)

        indexer.setStatus(
            StoreIndexStatus(
                isIndexing: false,
                catalogItemCount: 5,
                ocrIndexedCount: 5,
                pendingOCRCount: 0,
                linkIndexedCount: 0,
                pendingLinkCount: 0
            )
        )
        #expect(HistoryContent.indexingProgressText(for: history.indexStatus) == nil)
        #expect(HistoryContent.indexingProgressText(for: StoreIndexStatus(isIndexing: true)) == "Indexing…")

        let listIdle = try await renderContent(history)
        history.layout = .grid
        await history.waitUntilShown()
        let gridIdle = try await renderContent(history)

        let scale = CGFloat(gridIdle.pixelsHigh) / 480
        let gridUpperBody = 0..<Int(400 * scale)
        let gridBarBand = Int(440 * scale)..<gridIdle.pixelsHigh
        #expect(differingPixels(gridIndexing, gridIdle, rows: gridUpperBody) == 0, "grid cells must not jump")
        #expect(differingPixels(gridIndexing, gridIdle, rows: gridBarBand) > 20, "grid bar shows indexing indicator")

        let listUpperRows = 0..<Int(360 * scale)
        let listBottomCorner = Int(400 * scale)..<listIdle.pixelsHigh
        #expect(differingPixels(listIndexing, listIdle, rows: listUpperRows) == 0, "list rows must not jump")
        #expect(differingPixels(listIndexing, listIdle, rows: listBottomCorner) > 20, "list overlay shows indexing pill")
    }

    @Test func historyQueryInvalidatesOnEnrichmentGenerationAndLiveObservers() async throws {
        let temporary = try TemporaryStore()
        let photo = temporary.directory.appending(path: "invoice.png")
        try imageData(.png).write(to: photo)
        let saved = try temporary.store.save(
            Capture(content: .file(photo)),
            reaction: reactions[0],
            method: .drop,
            date: start
        )
        let enrichment = MutableEnrichmentReader()
        let license = MutableLicenseProvider(isConfigured: true, status: .unlicensed)
        let indexer = MutableStoreIndexer()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)

        // Direct HistoryQuery cache invalidation when enrichmentGeneration changes.
        let contents = HistoryContents(store: temporary.store, catalog: catalog)
        let snapshot = temporary.store.snapshot(preparing: false)
        contents.apply(snapshot, index: HistoryIndex(items: snapshot.items, externalReactionIDs: []))
        var query = HistoryQuery(enrichment: enrichment)

        #expect(query.evaluate(queryInput(
            contents: contents, section: .all, searchText: "total",
            layout: .grid, grouping: .day, sort: .newestFirst,
            enrichmentGeneration: 0
        )).items.isEmpty)

        enrichment.setOCR("Invoice total $99", for: saved.id)
        // Same enrichmentGeneration=0 serves cached empty result.
        #expect(query.evaluate(queryInput(
            contents: contents, section: .all, searchText: "total",
            layout: .grid, grouping: .day, sort: .newestFirst,
            enrichmentGeneration: 0
        )).items.isEmpty)
        // Bumping enrichmentGeneration invalidates query cache immediately.
        #expect(query.evaluate(queryInput(
            contents: contents, section: .all, searchText: "total",
            layout: .grid, grouping: .day, sort: .newestFirst,
            enrichmentGeneration: 1
        )).ids == [saved.id])

        // Live History observer updates bump enrichmentGeneration and refresh visibleItems.
        let liveEnrichment = MutableEnrichmentReader()
        do {
            let activeHistory = History(
                store: temporary.store,
                catalog: catalog,
                enrichment: liveEnrichment,
                license: license,
                indexing: indexer
            )
            activeHistory.searchText = "quarterly"
            await activeHistory.waitUntilShown()
            #expect(activeHistory.visibleItems.isEmpty)
            #expect(activeHistory.enrichmentGeneration == 0)

            liveEnrichment.setOCR("Quarterly report", for: saved.id)
            // Toggling isIndexing without indexed count change updates status without bumping enrichmentGeneration.
            indexer.setStatus(StoreIndexStatus(isIndexing: true, catalogItemCount: 1, ocrIndexedCount: 0, pendingOCRCount: 1))
            #expect(activeHistory.indexStatus.isIndexing)
            #expect(activeHistory.enrichmentGeneration == 0)

            // Indexing count change bumps enrichmentGeneration and refreshes search results live.
            indexer.setStatus(StoreIndexStatus(isIndexing: false, catalogItemCount: 1, ocrIndexedCount: 1, pendingOCRCount: 0))
            #expect(activeHistory.enrichmentGeneration == 1)
            await activeHistory.waitUntilShown()
            #expect(activeHistory.visibleItems.map(\.id) == [saved.id])

            // License activation bumps enrichmentGeneration too.
            license.setStatus(.licensed(edition: "Pro", email: "user@example.com"))
            #expect(activeHistory.features.licenseStatus == .licensed(edition: "Pro", email: "user@example.com"))
            #expect(activeHistory.enrichmentGeneration == 2)

            // Link indexed count change also bumps enrichmentGeneration.
            indexer.setStatus(StoreIndexStatus(isIndexing: false, catalogItemCount: 1, ocrIndexedCount: 1, linkIndexedCount: 1))
            #expect(activeHistory.enrichmentGeneration == 3)
        }

        // Deinit cleans up observer registrations.
        #expect(license.removedTokens.count == 1)
        #expect(indexer.removedTokens.count == 1)
    }

    @Test func incrementalHistoryContentsApplyingMatchesFullHistoryIndexParity() throws {
        let temporary = try TemporaryStore()
        let externalRecord = Item(
            id: "x-like/2027-01-15 00.00 post.webloc",
            reactionIdentifier: "x-like",
            payload: .link(URL(string: "https://x.com/NASA/status/1")!),
            provenance: Provenance(
                method: .externalReaction,
                externalReaction: ExternalReaction.likeOnX.rawValue,
                pageURL: URL(string: "https://x.com/NASA/status/1"),
                pageTitle: "NASA on X"
            ),
            captureDate: start
        )
        let sessionItem1 = Item(
            id: "like/2027-01-15 00.05 first.txt",
            reactionIdentifier: "like",
            payload: .text("Café résumé first"),
            provenance: Provenance(method: .clipboard, pageURL: URL(string: "https://www.Example.com/one")),
            captureDate: start.addingTimeInterval(5 * 60)
        )
        let sessionItem2 = Item(
            id: "like/2027-01-15 00.25 second.pdf",
            reactionIdentifier: "like",
            payload: .file(fileName: "second.pdf"),
            provenance: Provenance(method: .drop, title: "Second Report"),
            captureDate: start.addingTimeInterval(25 * 60)
        )
        let sessionItem3 = Item(
            id: "star/2027-01-15 00.45 third.png",
            reactionIdentifier: "star",
            payload: .image(fileName: "third.png"),
            provenance: Provenance(method: .browserExtension, pageURL: URL(string: "https://x.com/post")),
            captureDate: start.addingTimeInterval(45 * 60)
        )
        let archivedItem = Item(
            id: "heart/2027-01-15 02.00 imported.webloc",
            reactionIdentifier: "heart",
            payload: .link(URL(string: "https://swift.org")!),
            provenance: Provenance(method: .archiveImport, title: "Swift.org"),
            captureDate: start.addingTimeInterval(120 * 60)
        )

        let externalReaction = Reaction(
            id: "x-like",
            emoji: "🤍",
            title: "Liked on X",
            icon: ReactionIcon(name: "brand-x", tint: .gray),
            folderName: "x-like",
            externalIdentifier: ExternalReaction.likeOnX.rawValue
        )
        let groups = [ReactionGroup(id: "g-social", members: ["x-like", "star"])]
        let initialItems = [archivedItem, sessionItem3, sessionItem2, sessionItem1, externalRecord]
        let snapshot = StoreSnapshot(
            reactions: reactions + [externalReaction],
            groups: groups,
            items: initialItems
        )
        let initialIndex = HistoryIndex(items: initialItems, externalReactionIDs: ["x-like"])
        // The catalog shows the reading as the session gives it one.
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        catalog.apply(snapshot, counts: initialIndex.countsByReaction)
        let contents = HistoryContents(store: temporary.store, catalog: catalog)
        contents.apply(snapshot, index: initialIndex)

        func assertParity(file: StaticString = #filePath, line: UInt = #line) {
            let actual = contents.index
            let expected = HistoryIndex(items: actual.items, externalReactionIDs: actual.externalReactionIDs)
            #expect(actual.items == expected.items)
            #expect(actual.listedItems == expected.listedItems)
            #expect(actual.itemsByID == expected.itemsByID)
            #expect(actual.countsByReaction == expected.countsByReaction)
            #expect(actual.subjectKeysByID == expected.subjectKeysByID)
            #expect(actual.subjectCounts == expected.subjectCounts)
            #expect(actual.countsByKind == expected.countsByKind)
            #expect(actual.sites == expected.sites)
            #expect(actual.siteCounts == expected.siteCounts)
            #expect(actual.sessionsByID == expected.sessionsByID)
            #expect(actual.searchableTextByID == expected.searchableTextByID)
            #expect(actual.foldedSearchableTextByID == expected.foldedSearchableTextByID)
            #expect(actual.titlesByID == expected.titlesByID)

            let sections: [HistorySection] = [
                .all,
                .reaction("like"),
                .reaction("star"),
                .reaction("x-like"),
                .group("g-social"),
                .kind(.images),
                .kind(.links),
                .kind(.text),
                .kind(.files),
                .site("x.com"),
                .site("example.com"),
                .site("swift.org"),
            ]
            for section in sections {
                #expect(actual.items(in: section, groups: groups) == expected.items(in: section, groups: groups))
                #expect(actual.count(in: section, groups: groups) == expected.count(in: section, groups: groups))
            }
        }

        assertParity()

        // 1. Move an item between reactions (1-to-1 session remap path).
        let movedSessionItem1 = Item(
            id: "star/2027-01-15 00.05 first.txt",
            reactionIdentifier: "star",
            payload: sessionItem1.payload,
            provenance: sessionItem1.provenance,
            captureDate: sessionItem1.captureDate
        )
        contents.applying(removedIDs: [sessionItem1.id], addedItems: [movedSessionItem1])
        assertParity()

        // 2. Remove middle bridge item (splits the 0..45 min session into two sessions).
        contents.applying(removedIDs: [sessionItem2.id], addedItems: [])
        assertParity()

        // 3. Re-add PDF item (merges sessions back together & restores pdfItemCount).
        contents.applying(removedIDs: [], addedItems: [sessionItem2])
        #expect(contents.hasEnrichableMedia)
        assertParity()

        // 4. File an external reaction record into a button reaction (hides external record from listedItems).
        let filedCopy = Item(
            id: "star/2027-01-15 00.00 post.webloc",
            reactionIdentifier: "star",
            payload: externalRecord.payload,
            provenance: externalRecord.provenance,
            captureDate: externalRecord.captureDate
        )
        contents.applying(removedIDs: [], addedItems: [filedCopy])
        #expect(!contents.listedItems.contains(externalRecord))
        assertParity()

        // 5. Undo the filed copy (reveals external record again).
        contents.applying(removedIDs: [filedCopy.id], addedItems: [])
        #expect(contents.listedItems.contains(externalRecord))
        assertParity()
    }

    @Test func aSwitchedStoreIsReadOffTheMainThreadAndAnEarlierStoresReadingIsNotShown() async throws {
        let storeA = try TemporaryStore()
        let storeB = try TemporaryStore()
        let storeC = try TemporaryStore()

        try storeA.store.save(Capture(content: .text("in A")), reaction: reactions[0], method: .drop, date: start)
        for index in 0..<8 {
            try storeB.store.save(
                Capture(content: .text("in B \(index)")),
                reaction: reactions[0],
                method: .drop,
                date: start.addingTimeInterval(Double(index))
            )
        }
        try storeC.store.save(Capture(content: .text("in C")), reaction: reactions[1], method: .drop, date: start)

        let history = History(store: storeA.store)
        await history.waitUntilShown()
        #expect(texts(history.items) == ["in A"])

        // Rapidly switch A -> B -> C; B's scan must never overwrite C.
        history.switchStore(to: storeB.store)
        let sessionB = history.session
        #expect(history.items.isEmpty)
        history.switchStore(to: storeC.store)
        #expect(history.store.rootDirectory == storeC.store.rootDirectory)
        await sessionB.waitUntilIdle()
        await history.waitUntilShown()
        #expect(history.store.rootDirectory == storeC.store.rootDirectory)
        #expect(texts(history.items) == ["in C"])
    }

    @Test func searchRankingSwitchesBetweenNewestFirstAndRelevanceAndInvalidatesQueryCache() async throws {
        let temporary = try TemporaryStore()
        // Oldest item matches title, pageTitle, URL, and body -> highest relevance score.
        let oldestStrongest = try temporary.store.save(
            Capture(
                content: .text("aurora notes"),
                title: "Aurora",
                pageURL: URL(string: "https://older.example/aurora"),
                pageTitle: "Aurora Guide"
            ),
            reaction: reactions[0],
            method: .drop,
            date: start
        )
        // Middle item matches pageTitle and body -> medium relevance score.
        let middleMedium = try temporary.store.save(
            Capture(
                content: .text("aurora photography"),
                pageURL: URL(string: "https://middle.example/photo"),
                pageTitle: "Aurora"
            ),
            reaction: reactions[0],
            method: .drop,
            date: start.addingTimeInterval(86_400)
        )
        // Newest item mentions the term only once in body -> lowest relevance score, but newest.
        let newestWeakest = try temporary.store.save(
            Capture(
                content: .text("mentions aurora once in passing"),
                pageURL: URL(string: "https://newest.example/post")
            ),
            reaction: reactions[0],
            method: .drop,
            date: start.addingTimeInterval(86_400 * 2)
        )

        let history = History(store: temporary.store)
        await history.waitUntilShown()
        #expect(history.searchRanking == .newestFirst)
        history.layout = .grid
        history.searchText = "aurora"
        await history.waitUntilShown()

        // Default `.newestFirst` orders newest to oldest.
        #expect(history.visibleItems.map(\.id) == [newestWeakest.id, middleMedium.id, oldestStrongest.id])

        // Switching to `.relevance` invalidates HistoryQuery cache and preserves relevance order in grid.
        history.searchRanking = .relevance
        await history.waitUntilShown()
        #expect(history.visibleItems.map(\.id) == [oldestStrongest.id, middleMedium.id, newestWeakest.id])
        #expect(history.visibleGroups.flatMap(\.items).map(\.id) == [oldestStrongest.id, middleMedium.id, newestWeakest.id])

        // Even with origin grouping (.site), active relevance search preserves relevance order in grid.
        history.grouping = .site
        await history.waitUntilShown()
        #expect(history.visibleItems.map(\.id) == [oldestStrongest.id, middleMedium.id, newestWeakest.id])
        #expect(history.visibleGroups.flatMap(\.items).map(\.id) == [oldestStrongest.id, middleMedium.id, newestWeakest.id])

        // Switching back to `.newestFirst` restores newest-first site grouping immediately.
        history.searchRanking = .newestFirst
        await history.waitUntilShown()
        #expect(history.visibleItems.map(\.id) == [newestWeakest.id, middleMedium.id, oldestStrongest.id])
        #expect(history.visibleGroups.map(\.title) == ["newest.example", "middle.example", "older.example"])

        // Direct HistoryQuery cache invalidation when only searchRanking changes.
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let contents = HistoryContents(store: temporary.store, catalog: catalog)
        let snapshot = temporary.store.snapshot(preparing: false)
        contents.apply(snapshot, index: HistoryIndex(items: snapshot.items, externalReactionIDs: []))
        var query = HistoryQuery()

        let newestOrder = query.evaluate(queryInput(
            contents: contents, section: .all, searchText: "aurora",
            searchRanking: .newestFirst, layout: .grid, grouping: .day, sort: .newestFirst
        )).items
        let relevanceOrder = query.evaluate(queryInput(
            contents: contents, section: .all, searchText: "aurora",
            searchRanking: .relevance, layout: .grid, grouping: .day, sort: .newestFirst
        )).items
        #expect(newestOrder.map(\.id) == [newestWeakest.id, middleMedium.id, oldestStrongest.id])
        #expect(relevanceOrder.map(\.id) == [oldestStrongest.id, middleMedium.id, newestWeakest.id])
    }
    private func queryInput(
        contents: HistoryContents, section: HistorySection, searchText: String,
        searchRanking: QueryRanking = .newestFirst, layout: HistoryLayout,
        grouping: HistoryGrouping, sort: HistorySort, enrichmentGeneration: Int = 0
    ) -> HistoryQuery.Input {
        HistoryQuery.Input(
            sessionID: querySessionID, generation: contents.generation, index: contents.index,
            store: contents.store, fileSizes: contents.fileSizes, reactions: contents.reactions,
            groups: contents.catalog.groups, section: section, searchText: searchText, searchRanking: searchRanking,
            layout: layout, grouping: grouping, sort: sort, enrichmentGeneration: enrichmentGeneration,
            now: start, calendar: .current
        )
    }

    private var querySessionID: UUID { UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)) }

}
