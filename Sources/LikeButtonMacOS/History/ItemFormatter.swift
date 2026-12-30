// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// Formats item titles, dates, byte counts, and detail lines for history views.
@MainActor
final class ItemFormatter {
    struct ProductMetadataField: Equatable, Identifiable, Sendable {
        let id: String
        let label: String
        let value: String
    }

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
    private static let byteCountFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
    private var dateCache = DateTextCache()

    static func formatByteCount(_ bytes: Int64) -> String {
        byteCountFormatter.string(fromByteCount: bytes)
    }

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
        case 0: return String(localized: "Today, \(time)", bundle: .module)
        case 1: return String(localized: "Yesterday, \(time)", bundle: .module)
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
        case .price: Self.productPriceBadge(of: item)
        case .reaction: reactionTitle
        case .kind: Self.kind(of: item).singularTitle
        case .site: HistoryGrouping.site(of: item)
        case .application: HistoryGrouping.application(of: item)
        case .date: savedTextCached(of: item.captureDate)
        case .size: fileSize.map { Self.formatByteCount(Int64($0)) }
        }
    }

    /// What an item's product badge shows on a grid thumbnail, when present.
    nonisolated static func productPriceBadge(of item: Item) -> String? {
        item.provenance.product?.sanitized()?.price
    }

    /// Display title for a list row, trimming a trailing ` — <price>` suffix when the
    /// item's captured price is already shown in the dedicated Price column.
    nonisolated static func listTitle(of item: Item, resolvedTitle: String?, showingPriceColumn: Bool) -> String {
        let raw = resolvedTitle ?? Self.title(of: item)
        guard showingPriceColumn, let price = Self.productPriceBadge(of: item) else { return raw }
        let suffix = " — \(price)"
        guard raw.count > suffix.count, raw.hasSuffix(suffix) else { return raw }
        return String(raw.dropLast(suffix.count))
    }

    /// Compact brand/merchant and availability subtitle under a grid cell's title.
    nonisolated static func productSubtitle(of item: Item) -> String? {
        guard let product = item.provenance.product?.sanitized() else { return nil }
        let vendor = product.brand ?? product.merchant
        let parts = [vendor, product.availability].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The symbol marking an item whose images or videos could not be fetched.
    nonisolated static let mediaNotFetchedSymbolName = "photo.badge.exclamationmark"

    /// What is said of an item whose images or videos could not be fetched: either a
    /// link/text fallback, a saved sibling attachment whose companion media failed, or a
    /// token-free attachment count for expiring sources such as Discord.
    nonisolated static func mediaNotFetchedNote(of item: Item) -> String? {
        let count: Int
        if let addresses = item.provenance.mediaNotFetched, !addresses.isEmpty {
            count = addresses.count
        } else if let omitted = item.provenance.mediaNotFetchedCount, omitted > 0 {
            count = omitted
        } else {
            return nil
        }
        switch item.payload {
        case .link:
            return count == 1
                ? String(localized: "Its image or video could not be downloaded, so its link is kept in its place.", bundle: .module)
                : String(localized: "Its \(count) images or videos could not be downloaded, so its link is kept in their place.", bundle: .module)
        case .text:
            return count == 1
                ? String(localized: "Its image or video could not be downloaded, so its text is kept in its place.", bundle: .module)
                : String(localized: "Its \(count) images or videos could not be downloaded, so its text is kept in their place.", bundle: .module)
        case .image, .file:
            return count == 1
                ? String(localized: "Another image or video from this post could not be downloaded.", bundle: .module)
                : String(localized: "\(count) other images or videos from this post could not be downloaded.", bundle: .module)
        }
    }

    /// Single-token product highlight rendered beside the title in the list view.
    nonisolated static func productListBadge(of item: Item) -> String? {
        guard let product = item.provenance.product?.sanitized() else { return nil }
        return product.price ?? product.availability ?? product.brand ?? product.merchant
    }

    /// Ordered product fields for the Review metadata strip.
    nonisolated static func productMetadataItems(of item: Item) -> [ProductMetadataField] {
        guard let product = item.provenance.product?.sanitized() else { return [] }
        var fields: [ProductMetadataField] = []
        if let price = product.price {
            fields.append(ProductMetadataField(id: "price", label: String(localized: "Price", bundle: .module), value: price))
        }
        if let currency = product.currency {
            fields.append(ProductMetadataField(id: "currency", label: String(localized: "Currency", bundle: .module), value: currency))
        }
        if let brand = product.brand {
            fields.append(ProductMetadataField(id: "brand", label: String(localized: "Brand", bundle: .module), value: brand))
        }
        if let merchant = product.merchant {
            let matchesBrand = product.brand.map { merchant.caseInsensitiveCompare($0) == .orderedSame } ?? false
            if !matchesBrand {
                fields.append(ProductMetadataField(id: "merchant", label: String(localized: "Store", bundle: .module, comment: "The shop a product is sold by"), value: merchant))
            }
        }
        if let availability = product.availability {
            fields.append(ProductMetadataField(id: "availability", label: String(localized: "Availability", bundle: .module), value: availability))
        }
        if let sku = product.sku {
            fields.append(ProductMetadataField(id: "sku", label: String(localized: "SKU", bundle: .module), value: sku))
        }
        return fields
    }

    /// Concise product text appended to hover tooltips and bottom summary lines, avoiding duplicate prices.
    nonisolated static func productDetailText(of item: Item, excludingTitle title: String?) -> String? {
        guard let product = item.provenance.product?.sanitized() else { return nil }
        var parts: [String] = []
        if let price = product.price, title?.localizedCaseInsensitiveContains(price) != true {
            parts.append(price)
        }
        if let vendor = product.brand ?? product.merchant {
            parts.append(vendor)
        }
        if let availability = product.availability {
            parts.append(availability)
        }
        if let sku = product.sku {
            parts.append(sku)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// All that a cell's caption would say of an item, on one line: its name, optional product
    /// summary, reaction, where it came from, and when it was saved.
    func details(
        of item: Item,
        resolvedTitle: String?,
        reactionTitle: String?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let origin = HistoryGrouping.site(of: item) ?? HistoryGrouping.application(of: item)
        let title = resolvedTitle ?? Self.title(of: item)
        let productDetail = Self.productDetailText(of: item, excludingTitle: title)
        return [title, productDetail, reactionTitle, origin, savedTextCached(of: item.captureDate, now: now, calendar: calendar)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}
