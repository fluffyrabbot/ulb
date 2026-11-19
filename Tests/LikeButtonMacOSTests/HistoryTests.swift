import Foundation
import Testing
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
        return (temporary, History(store: temporary.store, reactions: reactions))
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

        let history = History(store: temporary.store, reactions: reactions)
        #expect(history.count(in: .all) == 5)
        #expect(history.count(in: .reaction(reactions[1].id)) == 2)
        #expect(history.count(in: .reaction(reactions[4].id)) == 0)
        for kind in ItemKind.allCases {
            #expect(history.count(in: .kind(kind)) == 1, "\(kind)")
        }
        history.section = .kind(.videos)
        #expect(history.visibleItems.first?.id.hasSuffix(" clip.mp4") == true)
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
        let history = History(store: temporary.store, reactions: reactions)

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
        #expect(History.dayTitle(of: day(0), now: now, calendar: calendar) == "Today")
        #expect(History.dayTitle(of: day(1), now: now, calendar: calendar) == "Yesterday")
        #expect(History.dayTitle(of: day(2), now: now, calendar: calendar) == "Wednesday")
        #expect(History.dayTitle(of: day(6), now: now, calendar: calendar) == "Saturday")
        #expect(History.dayTitle(of: day(7), now: now, calendar: calendar) == "January 8")
        #expect(History.dayTitle(of: day(30), now: now, calendar: calendar) == "December 16, 2026")
    }

    @Test func itemsAreGroupedByTheDayTheyWereSaved() throws {
        let temporary = try TemporaryStore()
        for (offset, text) in [(0.0, "first day"), (60, "first day later"), (86_400 * 3, "another day")] {
            try temporary.store.save(Capture(content: .text(text)), reaction: reactions[0], method: .drop, date: start.addingTimeInterval(offset))
        }
        let history = History(store: temporary.store, reactions: reactions)
        let days = history.visibleDays(now: start.addingTimeInterval(86_400 * 3))
        #expect(days.map(\.title) == ["Today", days[1].title])
        #expect(days.map { texts($0.items) } == [["another day"], ["first day later", "first day"]])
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
        let history = History(store: temporary.store, reactions: reactions)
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
}
