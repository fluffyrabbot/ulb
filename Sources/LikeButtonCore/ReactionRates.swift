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

    /// The day written as `yyyy-mm-dd`; nil for anything else, or for a day the
    /// calendar does not have, such as the thirtieth of February.
    public init?(_ text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard text.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.dateComponents([.year, .month, .day], from: date) == DateComponents(year: year, month: month, day: day)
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
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let start = calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? Date(timeIntervalSince1970: 0)
        let date = calendar.date(byAdding: .day, value: count, to: start) ?? start
        return CalendarDay(date, calendar: calendar)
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

    /// The entries, by day and then in the order of the sites.
    public private(set) var entries: [Entry]

    public init(entries: [Entry] = []) {
        self.entries = []
        for entry in entries {
            add(SeenCount(day: entry.day, site: entry.site, seen: entry.seen, given: entry.given))
        }
    }

    /// Adds a count to its day and site. No count goes below nothing: a reaction taken
    /// back that was given before the count began takes nothing away.
    public mutating func add(_ count: SeenCount) {
        let index: Int
        if let existing = entries.firstIndex(where: { $0.day == count.day && $0.site == count.site }) {
            index = existing
        } else {
            entries.append(Entry(day: count.day, site: count.site))
            entries.sort { ($0.day, Self.order(of: $0.site)) < ($1.day, Self.order(of: $1.site)) }
            index = entries.firstIndex { $0.day == count.day && $0.site == count.site } ?? entries.count - 1
        }
        entries[index].seen = max(0, entries[index].seen + count.seen)
        for (external, change) in count.given where external.site == count.site {
            let total = max(0, entries[index].given[external, default: 0] + change)
            entries[index].given[external] = total == 0 ? nil : total
        }
    }

    private static func order(of site: ExternalReaction.Site) -> Int {
        ExternalReaction.Site.allCases.firstIndex(of: site) ?? 0
    }

    /// The counts of each site over the days from `first` to `last`, both included,
    /// in the order of the sites. A site with nothing seen in those days is left out.
    public func summary(from first: CalendarDay, through last: CalendarDay) -> [SiteRates] {
        var bySite: [ExternalReaction.Site: SiteRates] = [:]
        for entry in entries where entry.day >= first && entry.day <= last {
            var rates = bySite[entry.site] ?? SiteRates(site: entry.site)
            rates.seen += entry.seen
            for (external, count) in entry.given { rates.given[external, default: 0] += count }
            bySite[entry.site] = rates
        }
        return ExternalReaction.Site.allCases.compactMap { bySite[$0] }.filter { $0.seen > 0 }
    }

    /// The first day anything was counted, or nil when nothing was.
    public var firstDay: CalendarDay? { entries.first?.day }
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

/// The file the counts of reaction rates are kept in, which the browser's host adds to
/// and the application reads.
///
/// It is JSON, written whole each time, beside the settings and not in the store: the
/// store's folders are what the history shows, and a count changes every half minute.
/// Several hosts may add at once, one for each browser, so each takes a lock first:
/// a hidden directory beside the file, which only one process can make.
public struct ReactionRateFile: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// The age at which a lock is taken to be left by a process that died.
    static let staleLockAge: TimeInterval = 10
    /// How long a process waits for the lock before it gives up.
    static let lockTimeout: TimeInterval = 3

    /// The counts as the file holds them. A file that is missing or cannot be read
    /// holds none.
    public func tally() -> ReactionRateTally {
        guard let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(FileContents.self, from: data) else {
            return ReactionRateTally()
        }
        return file.tally
    }

    /// Adds a count to the file.
    public func add(_ count: SeenCount) throws {
        try whileLocked {
            var tally = tally()
            tally.add(count)
            try write(tally)
        }
    }

    /// Removes every count, as a person asks to when they start again.
    public func removeAll() throws {
        try whileLocked {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func write(_ tally: ReactionRateTally) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(FileContents(tally)).write(to: url, options: .atomic)
    }

    private func whileLocked(_ body: () throws -> Void) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lock = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).lock", directoryHint: .isDirectory)
        let deadline = Date().addingTimeInterval(Self.lockTimeout)
        while true {
            do {
                try fileManager.createDirectory(at: lock, withIntermediateDirectories: false)
                break
            } catch {
                let made = (try? fileManager.attributesOfItem(atPath: lock.path(percentEncoded: false)))?[.modificationDate] as? Date
                if let made, Date().timeIntervalSince(made) > Self.staleLockAge {
                    try? fileManager.removeItem(at: lock)
                    continue
                }
                guard Date() < deadline else { throw CocoaError(.fileLocking) }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        defer { try? fileManager.removeItem(at: lock) }
        try body()
    }

    /// An environment variable that names the file in place of where it is kept. The
    /// browser starts the host and gives it no arguments of ours; the tests use it to
    /// leave a person's own counts alone.
    public static let environmentKey = "LIKE_BUTTON_REACTION_RATES_FILE"

    /// The file the environment names, or the one in `directory`.
    public static func located(
        in directory: URL, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ReactionRateFile {
        if let path = environment[environmentKey], !path.isEmpty { return ReactionRateFile(url: URL(fileURLWithPath: path)) }
        return ReactionRateFile(
            url: directory.appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory)
                .appending(path: "reaction-rates.json")
        )
    }

    /// The file's form: a version, then one object for each day and site.
    private struct FileContents: Codable {
        var version = 1
        var days: [Day]

        struct Day: Codable {
            var day: String
            var site: String
            var seen: Int
            var given: [String: Int]
        }

        init(_ tally: ReactionRateTally) {
            days = tally.entries.map { entry in
                Day(
                    day: entry.day.description, site: entry.site.rawValue, seen: entry.seen,
                    given: Dictionary(uniqueKeysWithValues: entry.given.map { ($0.key.rawValue, $0.value) })
                )
            }
        }

        /// What the file holds. A day, site or reaction this version does not know is
        /// left out of what is read.
        var tally: ReactionRateTally {
            ReactionRateTally(entries: days.compactMap { day in
                guard let calendarDay = CalendarDay(day.day), let site = ExternalReaction.Site(rawValue: day.site) else { return nil }
                let given = Dictionary(
                    day.given.compactMap { key, value in ExternalReaction(rawValue: key).map { ($0, value) } },
                    uniquingKeysWith: +
                )
                return ReactionRateTally.Entry(day: calendarDay, site: site, seen: day.seen, given: given)
            })
        }
    }
}
