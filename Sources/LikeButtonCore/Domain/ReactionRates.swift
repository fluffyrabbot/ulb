// SPDX-License-Identifier: MIT

import Foundation

/// A day of the calendar, as a person's clock names it: a year, a month and a day of
/// the month, with no time and no time zone. Written `2026-11-21`.
public struct CalendarDay: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    /// The day a moment falls on in a calendar, the person's own unless another is given.
    public init(_ date: Date, calendar: Calendar = .current) {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        year = components.year ?? 1970
        month = components.month ?? 1
        day = components.day ?? 1
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()

    /// The day written as `yyyy-mm-dd`; nil for anything else, or for a day the
    /// calendar does not have, such as the thirtieth of February.
    public init?(_ text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard text.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else { return nil }
        guard let date = Self.utcCalendar.date(from: DateComponents(year: year, month: month, day: day)),
              Self.utcCalendar.dateComponents([.year, .month, .day], from: date) == DateComponents(year: year, month: month, day: day)
        else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    public var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// The day `count` days after this one, or before it for a negative count.
    public func adding(days count: Int) -> CalendarDay {
        let start = Self.utcCalendar.date(from: DateComponents(year: year, month: month, day: day)) ?? Date(timeIntervalSince1970: 0)
        let date = Self.utcCalendar.date(byAdding: .day, value: count, to: start) ?? start
        return CalendarDay(date, calendar: Self.utcCalendar)
    }

    public static func < (lhs: CalendarDay, rhs: CalendarDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }
}

/// What the browser counted on one site in a while: how many posts the person saw
/// there that had not been seen yet that day, and how the count of each external
/// reaction they gave there changed. A reaction given counts one; one taken back the
/// same day takes its one away again, so a change may be less than nothing.
public struct SeenCount: Equatable, Sendable {
    public var day: CalendarDay
    public var site: ExternalReaction.Site
    public var seen: Int
    public var given: [ExternalReaction: Int]

    public init(day: CalendarDay, site: ExternalReaction.Site, seen: Int, given: [ExternalReaction: Int] = [:]) {
        self.day = day
        self.site = site
        self.seen = seen
        self.given = given
    }
}

/// For each day and site, how many posts a person saw there and how many of each
/// external reaction they gave: the counts a reaction rate is the quotient of.
///
/// Only counts are kept. Which posts were seen, and what the reactions were given to,
/// is never written here; the browser forgets it when it closes.
public struct ReactionRateTally: Equatable, Sendable {
    /// The counts of one site on one day.
    public struct Entry: Equatable, Sendable {
        public var day: CalendarDay
        public var site: ExternalReaction.Site
        public var seen: Int
        public var given: [ExternalReaction: Int]

        public init(day: CalendarDay, site: ExternalReaction.Site, seen: Int = 0, given: [ExternalReaction: Int] = [:]) {
            self.day = day
            self.site = site
            self.seen = seen
            self.given = given
        }
    }

    private struct DaySiteKey: Hashable, Sendable {
        let day: CalendarDay
        let site: ExternalReaction.Site
    }

    private static let siteOrder: [ExternalReaction.Site: Int] = Dictionary(
        uniqueKeysWithValues: ExternalReaction.Site.allCases.enumerated().map { ($1, $0) }
    )

    private var byKey: [DaySiteKey: Entry] = [:]

    /// The entries, by day and then in the order of the sites.
    public var entries: [Entry] {
        byKey.values.sorted { ($0.day, Self.order(of: $0.site)) < ($1.day, Self.order(of: $1.site)) }
    }

    public init(entries: [Entry] = []) {
        for entry in entries {
            add(SeenCount(day: entry.day, site: entry.site, seen: entry.seen, given: entry.given))
        }
    }

    /// Adds a count to its day and site. No count goes below nothing: a reaction taken
    /// back that was given before the count began takes nothing away.
    public mutating func add(_ count: SeenCount) {
        let key = DaySiteKey(day: count.day, site: count.site)
        var entry = byKey[key] ?? Entry(day: count.day, site: count.site)
        entry.seen = max(0, entry.seen + count.seen)
        for (external, change) in count.given where external.site == count.site {
            let total = max(0, entry.given[external, default: 0] + change)
            entry.given[external] = total == 0 ? nil : total
        }
        byKey[key] = entry
    }

    private static func order(of site: ExternalReaction.Site) -> Int {
        siteOrder[site] ?? 0
    }

    /// The counts of each site over the days from `first` to `last`, both included,
    /// in the order of the sites. A site with nothing seen in those days is left out.
    public func summary(from first: CalendarDay, through last: CalendarDay) -> [SiteRates] {
        var bySite: [ExternalReaction.Site: SiteRates] = [:]
        for entry in byKey.values where entry.day >= first && entry.day <= last {
            var rates = bySite[entry.site] ?? SiteRates(site: entry.site)
            rates.seen += entry.seen
            for (external, count) in entry.given { rates.given[external, default: 0] += count }
            bySite[entry.site] = rates
        }
        return ExternalReaction.Site.allCases.compactMap { bySite[$0] }.filter { $0.seen > 0 }
    }

    /// The first day anything was counted, or nil when nothing was.
    public var firstDay: CalendarDay? {
        byKey.keys.map(\.day).min()
    }
}

/// What was counted on one site in a while, and the rates it comes to.
public struct SiteRates: Equatable, Sendable {
    public var site: ExternalReaction.Site
    public var seen: Int
    public var given: [ExternalReaction: Int]

    public init(site: ExternalReaction.Site, seen: Int = 0, given: [ExternalReaction: Int] = [:]) {
        self.site = site
        self.seen = seen
        self.given = given
    }

    /// The external reactions of the site, in their order.
    public var reactions: [ExternalReaction] {
        ExternalReaction.allCases.filter { $0.site == site }
    }

    /// The share of the posts seen that were given an external reaction, from 0 up; nil
    /// when nothing was seen. It may pass 1 where reactions were given to posts the
    /// count did not see, such as on a post's own page before it was counted.
    public func rate(of external: ExternalReaction) -> Double? {
        seen > 0 ? Double(given[external, default: 0]) / Double(seen) : nil
    }
}
