import AppKit
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// The history gathered by session: one sitting of saving under one heading.
@MainActor
@Suite struct HistorySessionTests {
    private let reactions = Reaction.standard
    /// Friday 15 January 2027, 08:00 UTC.
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    /// Notes saved so many minutes after the start, under the first reaction or the
    /// second in turn, each named by its minute, in a history gathered against `now`.
    private func storeOfNotes(savedAtMinutes minutes: [Double], now: Date) throws -> (TemporaryStore, History) {
        let temporary = try TemporaryStore()
        for (index, minute) in minutes.enumerated() {
            try temporary.store.save(
                Capture(content: .text("minute \(Int(minute))")), reaction: reactions[index % 2], method: .clipboard,
                date: start.addingTimeInterval(minute * 60)
            )
        }
        let history = History(store: temporary.store, calendar: calendar, currentDate: { now })
        history.grouping = .session
        return (temporary, history)
    }

    private func texts(_ items: [Item]) -> [String] {
        items.map { if case .text(let text) = $0.payload { text } else { "?" } }
    }

    /// A heading with the narrow and unbreakable spaces a time is written with made plain.
    private func plain(_ title: String) -> String {
        String(title.map { $0.isWhitespace ? " " : $0 })
    }

    @Test func aSessionLastsUntilAPauseLongerThanHalfAnHour() async throws {
        // A pause of exactly half an hour is still the same sitting; a minute more is not.
        let now = start.addingTimeInterval(6 * 3600)
        let (temporary, history) = try storeOfNotes(savedAtMinutes: [0, 10, 40, 71, 300], now: now)
        await history.waitUntilShown()
        #expect(HistoryGrouping.sessionPause == 30 * 60)
        let groups = history.visibleGroups
        #expect(groups.map { texts($0.items) } == [["minute 300"], ["minute 71"], ["minute 40", "minute 10", "minute 0"]])
        #expect(groups.map { plain($0.title) } == ["Today, 1:00 PM", "Today, 9:11 AM", "Today, 8:00 – 8:40 AM"])
        #expect(Set(groups.map(\.id)).count == 3)
        // The headings only go over the items as they were saved.
        #expect(texts(history.visibleItems) == ["minute 300", "minute 71", "minute 40", "minute 10", "minute 0"])
        #expect(history.grouping.isByTime && history.grouping.headingStatesItemCount && history.grouping.headingStatesDay)
        #expect(HistoryGrouping.allCases.filter(\.headingStatesItemCount) == [.session, .site, .application])
        #expect(HistoryGrouping.allCases.filter(\.headingStatesDay) == [.session, .day])
        #expect(HistoryGrouping.allCases.filter(\.isByTime) == [.session, .day, .week, .month])

        // Up and Down keep to each session's own rows, as to each day's.
        history.columnCount = 2
        history.select(groups[2].items[0].id)
        #expect(history.moveSelection(vertically: 1) == groups[2].items[2].id)
        #expect(history.moveSelection(vertically: -1) == groups[2].items[0].id)
        #expect(history.moveSelection(vertically: -1) == groups[1].items[0].id)
        #expect(try temporary.store.items().count == 5)
    }

    @Test func aSessionIsTheWholeSittingWhateverPartOfItIsShown() async throws {
        // The first and third are under one reaction and forty minutes apart; the
        // second, under another, makes the three one sitting.
        let now = start.addingTimeInterval(6 * 3600)
        let (temporary, history) = try storeOfNotes(savedAtMinutes: [0, 20, 40, 121], now: now)
        await history.waitUntilShown()
        let all = history.visibleGroups
        #expect(all.map { $0.items.count } == [1, 3])

        history.section = .reaction(reactions[0].id)
        await history.waitUntilShown()
        let first = history.visibleGroups
        #expect(first.map { texts($0.items) } == [["minute 40", "minute 0"]])
        history.section = .reaction(reactions[1].id)
        await history.waitUntilShown()
        let second = history.visibleGroups
        #expect(second.map { texts($0.items) } == [["minute 121"], ["minute 20"]])
        // Each part is headed as the sitting it is of, and is the same group.
        #expect(plain(first[0].title) == "Today, 8:00 – 8:40 AM")
        #expect(second[1].title == first[0].title && second[1].id == first[0].id && first[0].id == all[1].id)
        #expect(plain(second[0].title) == "Today, 10:01 AM")

        history.section = .all
        history.searchText = "minute 40"
        await history.waitUntilShown()
        #expect(history.visibleGroups.map(\.title) == [first[0].title])
        // Gathered on their own, as when no others are given, the items are their own sittings.
        let apart = HistoryGrouping.session.groups(of: history.items(in: .reaction(reactions[0].id)), now: now, calendar: calendar)
        #expect(apart.map { plain($0.title) } == ["Today, 8:40 AM", "Today, 8:00 AM"])
        #expect(try temporary.store.items().count == 4)
    }

    @Test func aSessionIsHeadedByTheDayItBeganAndItsTimes() async throws {
        // From ten to midnight until ten past, and two saves within one minute a week before.
        let now = start.addingTimeInterval(28 * 3600)
        let (temporary, history) = try storeOfNotes(savedAtMinutes: [950, 970, -7 * 1440, -7 * 1440 + 0.5], now: now)
        await history.waitUntilShown()
        let groups = history.visibleGroups
        #expect(groups.map { $0.items.count } == [2, 2])
        #expect(plain(groups[0].title) == "Yesterday, 11:50 PM – 12:10 AM")
        #expect(plain(groups[1].title) == "January 8, 8:00 AM")
        // Later the same session is headed by its weekday, then by its date.
        let later = { (days: Double) in
            plain(HistoryGrouping.session.groups(of: self.history(history), now: now.addingTimeInterval(days * 86_400), calendar: self.calendar)[0].title)
        }
        #expect(later(3) == "Friday, 11:50 PM – 12:10 AM")
        #expect(later(30) == "January 15, 11:50 PM – 12:10 AM")
        #expect(later(400) == "January 15, 2027, 11:50 PM – 12:10 AM")
        #expect(try temporary.store.items().count == 4)
    }

    private func history(_ history: History) -> [Item] { history.items }

    @Test func theGroupingBySessionIsKeptForTheNextLaunch() async throws {
        let temporary = try TemporaryStore()
        let (preferences, removePreferences) = try temporaryPreferences()
        defer { removePreferences() }
        let history = History(store: temporary.store, preferences: preferences)
        await history.waitUntilShown()
        #expect(history.grouping == .day)
        history.grouping = .session
        await history.waitUntilShown()
        #expect(History(store: temporary.store, preferences: preferences).grouping == .session)
    }

    @Test func groupedBySessionTheGridHeadsEachSittingWithItsCount() async throws {
        let now = Date()
        let temporary = try TemporaryStore()
        let minutesAgo: [Double] = [5, 12, 20, 200, 210, 1700, 6000]
        for (index, minutes) in minutesAgo.enumerated() {
            try temporary.store.save(
                Capture(content: .text("note \(index)"), pageURL: URL(string: "https://example.com/\(index)")),
                reaction: reactions[index % 3], method: .browserExtension, date: now.addingTimeInterval(-minutes * 60)
            )
        }
        let history = History(store: temporary.store)
        history.grouping = .session
        await history.waitUntilShown()
        _ = try await render(history, size: NSSize(width: 770, height: 760), named: "grouping-session")
        #expect(history.visibleGroups.map { $0.items.count } == [3, 2, 1, 1])
        history.section = .reaction(reactions[0].id)
        await history.waitUntilShown()
        _ = try await render(history, size: NSSize(width: 430, height: 420), named: "grouping-session-narrow")
        #expect(history.visibleGroups.map { $0.items.count } == [1, 1, 1])
    }

    @Test func copySittingForDiscordFormatsOnlyVisibleFilteredItems() async throws {
        let now = start.addingTimeInterval(3600)
        let (temporary, history) = try storeOfNotes(savedAtMinutes: [0, 10, 20], now: now)
        await history.waitUntilShown()
        // Filter to reaction[0] — hides the item at minute 10 (under reaction[1]) even though it is in the same sitting.
        history.section = .reaction(reactions[0].id)
        await history.waitUntilShown()
        let groups = history.visibleGroups
        #expect(groups.count == 1)
        #expect(groups[0].items.count == 2)

        let digest = HistoryActions.discordDigest(for: groups[0].items, heading: groups[0].title, in: history)
        #expect(digest.itemCount == 2)
        #expect(digest.parts.count == 1)

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        HistoryActions.copyDiscordDigestPart(digest, to: pasteboard)
        let copied = try #require(pasteboard.string(forType: .string))
        #expect(copied.contains("minute 20"))
        #expect(copied.contains("minute 0"))
        #expect(!copied.contains("minute 10"))
        #expect(try temporary.store.items().count == 3)
    }
}
