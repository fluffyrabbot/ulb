import Foundation
import LikeButtonCore

/// The visible items gathered under one heading.
struct HistoryGroup: Identifiable, Equatable {
    /// What the items share, told apart from every other group's: the start of a span
    /// of time, a site or an application.
    let id: String
    let title: String
    let items: [Item]
}

/// What the history gathers its items by: the span of time they were saved in, or
/// where they came from.
enum HistoryGrouping: String, CaseIterable, Hashable, Sendable {
    case day, week, month, site, application

    var title: String {
        switch self {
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
        case .site, .application: nil
        }
    }

    /// Whether the groups are spans of time, which leaves the items in the order they
    /// were saved; a grouping by origin brings each origin's items together.
    var isByTime: Bool { calendarComponent != nil }

    /// Gathers items, given newest first, into groups in the order the window shows them.
    ///
    /// Spans of time follow from the newest. Origins follow by their newest item, so
    /// what was saved last is still at the top, and within one the items are newest
    /// first; the items with no such origin come last.
    func groups(of items: [Item], now: Date = Date(), calendar: Calendar = .current) -> [HistoryGroup] {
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
        case .day, .week, .month: nil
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
        guard let host = [item.provenance.pageURL, item.provenance.sourceURL, link].lazy.compactMap({ $0?.host() }).first(where: { !$0.isEmpty })
        else { return nil }
        let name = host.lowercased()
        return name.hasPrefix("www.") ? String(name.dropFirst(4)) : name
    }

    /// The application an item came from: the one it was dragged out of or the browser
    /// that saved it. What was saved from the clipboard has none on record and is
    /// gathered as Clipboard, which is at least how it came.
    static func application(of item: Item) -> String? {
        if let name = item.provenance.application?.name, !name.isEmpty { return name }
        return item.provenance.method == .clipboard ? "Clipboard" : nil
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
