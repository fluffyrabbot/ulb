import Foundation
import LikeButtonCore

/// The visible items gathered under one heading.
struct HistoryGroup: Identifiable, Equatable {
    /// What the items share, told apart from every other group's: the start of a span
    /// of time or of a session, a site or an application.
    let id: String
    let title: String
    let items: [Item]
}

/// What the history gathers its items by: the session or the span of time they were
/// saved in, or where they came from.
enum HistoryGrouping: String, CaseIterable, Hashable, Sendable {
    case session, day, week, month, site, application

    var title: String {
        switch self {
        case .session: "Session"
        case .day: "Day"
        case .week: "Week"
        case .month: "Month"
        case .site: "Site"
        case .application: "Application"
        }
    }

    /// The part of a date a grouping by time gathers by; nil for a grouping by origin.
    private var calendarComponent: Calendar.Component? {
        switch self {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .session, .site, .application: nil
        }
    }

    /// Whether the groups are spans of time, which leaves the items in the order they
    /// were saved; a grouping by origin brings each origin's items together.
    var isByTime: Bool { self != .site && self != .application }

    /// Whether a heading says how many items are under it. A day's, a week's or a
    /// month's does not; how much one sitting or one origin gave is part of what its
    /// heading says.
    var headingStatesItemCount: Bool { calendarComponent == nil }

    /// Whether a heading gives the day its items were saved, so that an item under it
    /// needs only the time.
    var headingStatesDay: Bool { self == .day || self == .session }

    /// Gathers items, given newest first, into groups in the order the window shows them.
    ///
    /// Spans of time follow from the newest. Origins follow by their newest item, so
    /// what was saved last is still at the top, and within one the items are newest
    /// first; the items with no such origin come last.
    ///
    /// Sessions are those of `all`, the items these were chosen from, which is these
    /// when nil: a session is one sitting of saving, whatever part of it is shown.
    func groups(of items: [Item], among all: [Item]? = nil, now: Date = Date(), calendar: Calendar = .current) -> [HistoryGroup] {
        let sessions = self == .session ? Self.sessions(of: all ?? items) : [:]
        return groups(of: items, sessions: sessions, now: now, calendar: calendar)
    }

    /// Gathers items using precomputed `sessions` when grouping by session.
    func groups(
        of items: [Item], sessions: [Item.ID: DateInterval], now: Date = Date(), calendar: Calendar = .current
    ) -> [HistoryGroup] {
        if self == .session {
            var spans: [(session: DateInterval, items: [Item])] = []
            for item in items {
                let session = sessions[item.id] ?? DateInterval(start: item.captureDate, duration: 0)
                if let last = spans.indices.last, spans[last].session == session {
                    spans[last].items.append(item)
                } else {
                    spans.append((session, [item]))
                }
            }
            return spans.map { span in
                HistoryGroup(
                    id: "\(rawValue) \(span.session.start.timeIntervalSince1970)",
                    title: Self.title(of: span.session, now: now, calendar: calendar), items: span.items
                )
            }
        }
        if let component = calendarComponent {
            var spans: [(start: Date, items: [Item])] = []
            for item in items {
                let start = calendar.dateInterval(of: component, for: item.captureDate)?.start ?? calendar.startOfDay(for: item.captureDate)
                if let last = spans.indices.last, spans[last].start == start {
                    spans[last].items.append(item)
                } else {
                    spans.append((start, [item]))
                }
            }
            return spans.map { span in
                HistoryGroup(
                    id: "\(rawValue) \(span.start.timeIntervalSince1970)",
                    title: title(ofSpanStarting: span.start, now: now, calendar: calendar), items: span.items
                )
            }
        }
        var order: [String] = []
        var gathered: [String: [Item]] = [:]
        var unnamed: [Item] = []
        for item in items {
            guard let origin = origin(of: item) else {
                unnamed.append(item)
                continue
            }
            if gathered[origin] == nil { order.append(origin) }
            gathered[origin, default: []].append(item)
        }
        var groups = order.map { HistoryGroup(id: "\(rawValue) \($0)", title: $0, items: gathered[$0] ?? []) }
        if !unnamed.isEmpty { groups.append(HistoryGroup(id: rawValue, title: titleWithoutOrigin, items: unnamed)) }
        return groups
    }

    // MARK: - Origins

    /// The site or application an item is gathered under; nil for a grouping by time,
    /// and for an item that has none.
    func origin(of item: Item) -> String? {
        switch self {
        case .session, .day, .week, .month: nil
        case .site: Self.site(of: item)
        case .application: Self.application(of: item)
        }
    }

    /// The heading over the items that have no origin of this kind.
    private var titleWithoutOrigin: String {
        self == .site ? "No Web Address" : "No Application Recorded"
    }

    /// The site an item came from: the host of the page it was on, else of its own
    /// address, else of the address a link leads to, without a leading `www.`. So an
    /// image saved from a post is under the site of the post, not of the server that
    /// holds its file.
    static func site(of item: Item) -> String? {
        var link: URL?
        if case .link(let url) = item.payload { link = url }
        return [item.provenance.pageURL, item.provenance.sourceURL, link].lazy.compactMap { $0.flatMap(site(of:)) }.first
    }

    /// The site an address is of: its host in lower case, without a leading `www.`.
    static func site(of address: URL) -> String? {
        guard let host = address.host(), !host.isEmpty else { return nil }
        let name = host.lowercased()
        return name.hasPrefix("www.") ? String(name.dropFirst(4)) : name
    }

    /// The application an item came from: the one it was dragged out of or the browser
    /// that saved it. What was saved from the clipboard has one on record only where
    /// its origin was noted (see `ClipboardOriginController`), and is otherwise gathered
    /// as Clipboard, which is at least how it came.
    static func application(of item: Item) -> String? {
        if let name = item.provenance.application?.name, !name.isEmpty { return name }
        return item.provenance.method == .clipboard ? "Clipboard" : nil
    }

    // MARK: - Sessions

    /// The longest pause between one save and the next within a session.
    static let sessionPause: TimeInterval = 30 * 60

    /// The session each item was saved in: one sitting, which lasts for as long as no
    /// save comes more than `sessionPause` after the one before it. A session is the
    /// span from its first save to its last, and of one item it has no length.
    static func sessions(of items: [Item]) -> [Item.ID: DateInterval] {
        let isDescending = zip(items, items.dropFirst()).allSatisfy { $0.captureDate >= $1.captureDate }
        return sessions(ofSortedNewestFirst: isDescending ? items : items.sorted(by: { $0.captureDate > $1.captureDate }))
    }

    static func sessions(ofSortedNewestFirst items: [Item]) -> [Item.ID: DateInterval] {
        var sessions: [Item.ID: DateInterval] = [:]
        var sitting: [Item] = []
        func close() {
            guard let newest = sitting.first, let oldest = sitting.last else { return }
            let session = DateInterval(start: oldest.captureDate, end: newest.captureDate)
            for item in sitting { sessions[item.id] = session }
            sitting = []
        }
        for item in items {
            if let previous = sitting.last, previous.captureDate.timeIntervalSince(item.captureDate) > sessionPause { close() }
            sitting.append(item)
        }
        close()
        return sessions
    }

    /// The heading of a session: the day it began, as a day is headed, and the times
    /// of its first and last save, or the one time when they are in the same minute.
    static func title(of session: DateInterval, now: Date, calendar: Calendar) -> String {
        let day = HistoryGrouping.day.title(ofSpanStarting: session.start, now: now, calendar: calendar)
        let locale = calendar.locale ?? .current
        let time = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let times: String
        if calendar.isDate(session.start, equalTo: session.end, toGranularity: .minute) {
            times = session.start.formatted(time)
        } else if calendar.isDate(session.start, inSameDayAs: session.end) {
            times = (session.start..<session.end).formatted(
                Date.IntervalFormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            )
        } else {
            // Past midnight the system writes both dates out; the heading has the day
            // already, and the second time is plainly of the next.
            times = "\(session.start.formatted(time)) – \(session.end.formatted(time))"
        }
        return "\(day), \(times)"
    }

    // MARK: - Spans of time

    /// The heading of a day, week or month. A day is Today, Yesterday, a weekday within
    /// the past week, else its date; a week is This Week, Last Week, else the date it
    /// began; a month is This Month, Last Month, else its name. The year is given only
    /// when it is not this year.
    func title(ofSpanStarting start: Date, now: Date, calendar: Calendar) -> String {
        guard let component = calendarComponent else { return "" }
        // Counted between the starts of the two spans: a moment late yesterday is a
        // day ago, though fewer than twenty-four hours.
        let begin = { (date: Date) in calendar.dateInterval(of: component, for: date)?.start ?? calendar.startOfDay(for: date) }
        let start = begin(start)
        let spansAgo = calendar.dateComponents([component], from: start, to: begin(now)).value(for: component) ?? 0
        var style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        style.locale = calendar.locale ?? .current
        let isThisYear = calendar.component(.year, from: start) == calendar.component(.year, from: now)
        let date = start.formatted(isThisYear ? style.month(.wide).day() : style.month(.wide).day().year())
        switch (self, spansAgo) {
        case (.day, 0): return "Today"
        case (.day, 1): return "Yesterday"
        case (.day, 2..<7): return start.formatted(style.weekday(.wide))
        case (.day, _): return date
        case (.week, 0): return "This Week"
        case (.week, 1): return "Last Week"
        case (.week, _): return "Week of \(date)"
        case (.month, 0): return "This Month"
        case (.month, 1): return "Last Month"
        case (.month, _): return start.formatted(isThisYear ? style.month(.wide) : style.month(.wide).year())
        default: return ""
        }
    }
}
