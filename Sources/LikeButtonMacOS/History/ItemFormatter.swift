// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// Formats item titles, dates, byte counts, and detail lines for history views.
@MainActor
final class ItemFormatter {
    private struct DateTextCache {
        struct ContextKey: Equatable {
            let dayStart: Date
            let calendarIdentifier: Calendar.Identifier
            let timeZoneIdentifier: String
            let localeIdentifier: String?
            let firstWeekday: Int
            let minimumDaysInFirstWeek: Int
        }

        struct EntryKey: Hashable {
            let kind: Kind
            let timestamp: TimeInterval

            enum Kind: Hashable {
                case savedText
                case captionTimeOnly
                case captionWithDate
            }
        }

        var contextKey: ContextKey?
        var values: [EntryKey: String] = [:]

        mutating func resetIfNeeded(now: Date = Date(), calendar: Calendar = .current) {
            let current = ContextKey(
                dayStart: calendar.startOfDay(for: now),
                calendarIdentifier: calendar.identifier,
                timeZoneIdentifier: calendar.timeZone.identifier,
                localeIdentifier: calendar.locale?.identifier,
                firstWeekday: calendar.firstWeekday,
                minimumDaysInFirstWeek: calendar.minimumDaysInFirstWeek
            )
            if contextKey != current {
                contextKey = current
                values.removeAll(keepingCapacity: true)
            }
        }
    }

    private nonisolated static let datePrefixRegex = try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2} \d{2}\.\d{2} "#)
    private var dateCache = DateTextCache()

    func invalidateDateCache() {
        dateCache.values.removeAll(keepingCapacity: true)
    }

    nonisolated static func kind(of item: Item) -> ItemKind {
        ItemKind(of: item)
    }

    /// Whether a stored file is a video, judged by its name.
    nonisolated static func isVideo(fileName: String) -> Bool {
        VideoFormat.isVideo(fileName: fileName)
    }

    /// What an item is called: the title it was saved with, or its file name without
    /// the date it starts with and without its extension. A link is called by its own
    /// title before its page's, as its file is named: its title is of what it links to,
    /// and its page only where the link was found.
    nonisolated static func title(of item: Item) -> String {
        let titles: [String?]
        if case .link = item.payload {
            titles = [item.provenance.title, item.provenance.pageTitle]
        } else {
            titles = [item.provenance.pageTitle, item.provenance.title]
        }
        if let title = titles.compactMap({ $0 }).first(where: { !$0.isEmpty }) { return title }
        let name = ((item.id.rawValue as NSString).lastPathComponent as NSString).deletingPathExtension
        let nsName = name as NSString
        let match = datePrefixRegex.rangeOfFirstMatch(in: name, range: NSRange(location: 0, length: nsName.length))
        if match.location != NSNotFound, match.length <= nsName.length {
            return nsName.replacingCharacters(in: match, with: "")
        }
        return name
    }

    /// When an item was saved, as the list and the line under the grid say it: today
    /// and yesterday by name with the time, as the Finder does, a day within the past
    /// week by its weekday, as a day's heading names it, and any other day as a date in
    /// figures. Six days ago is named; a week ago, on the same weekday as today, is not.
    nonisolated static func savedText(of date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let today = calendar.startOfDay(for: now)
        let daysAgo = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day
        var style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        style.locale = calendar.locale ?? .current
        let time = date.formatted(style.hour().minute())
        switch daysAgo {
        case 0: return "Today, \(time)"
        case 1: return "Yesterday, \(time)"
        case .some(2..<7): return "\(date.formatted(style.weekday(.wide))), \(time)"
        default: return date.formatted(style.year().month(.defaultDigits).day().hour().minute())
        }
    }

    func savedTextCached(of date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let key = DateTextCache.EntryKey(kind: .savedText, timestamp: date.timeIntervalSince1970)
        dateCache.resetIfNeeded(now: now, calendar: calendar)
        if let cached = dateCache.values[key] { return cached }
        let formatted = Self.savedText(of: date, now: now, calendar: calendar)
        dateCache.values[key] = formatted
        return formatted
    }

    func captionDate(of date: Date, includeDate: Bool, now: Date = Date(), calendar: Calendar = .current) -> String {
        let key = DateTextCache.EntryKey(
            kind: includeDate ? .captionWithDate : .captionTimeOnly,
            timestamp: date.timeIntervalSince1970
        )
        dateCache.resetIfNeeded(now: now, calendar: calendar)
        if let cached = dateCache.values[key] { return cached }
        let formatted = date.formatted(date: includeDate ? .abbreviated : .omitted, time: .shortened)
        dateCache.values[key] = formatted
        return formatted
    }

    /// What a column of the list says of an item; nil where it has nothing to say.
    func text(
        in column: HistoryColumn,
        of item: Item,
        resolvedTitle: String?,
        reactionTitle: String?,
        fileSize: Int?
    ) -> String? {
        switch column {
        case .title: resolvedTitle ?? Self.title(of: item)
        case .reaction: reactionTitle
        case .kind: Self.kind(of: item).singularTitle
        case .site: HistoryGrouping.site(of: item)
        case .application: HistoryGrouping.application(of: item)
        case .date: savedTextCached(of: item.captureDate)
        case .size: fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        }
    }

    /// All that a cell's caption would say of an item, on one line: its name, its
    /// reaction, where it came from, and when it was saved.
    func details(
        of item: Item,
        resolvedTitle: String?,
        reactionTitle: String?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let origin = HistoryGrouping.site(of: item) ?? HistoryGrouping.application(of: item)
        let title = resolvedTitle ?? Self.title(of: item)
        return [title, reactionTitle, origin, Self.savedText(of: item.captureDate, now: now, calendar: calendar)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}
