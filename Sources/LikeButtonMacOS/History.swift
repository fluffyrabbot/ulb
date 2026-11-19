import AppKit
import LikeButtonCore
import Observation
import UniformTypeIdentifiers

/// What an item is, as the history's sidebar sorts items by it.
enum ItemKind: String, CaseIterable, Hashable, Sendable {
    case images, videos, links, text, files

    var title: String {
        switch self {
        case .images: "Images"
        case .videos: "Videos"
        case .links: "Links"
        case .text: "Text"
        case .files: "Other Files"
        }
    }

    /// The SF Symbol shown beside the kind.
    var symbolName: String {
        switch self {
        case .images: "photo"
        case .videos: "film"
        case .links: "link"
        case .text: "text.alignleft"
        case .files: "doc"
        }
    }
}

/// A part of the history the sidebar can show: everything, one reaction, or one kind.
enum HistorySection: Hashable, Sendable {
    case all
    case reaction(String)
    case kind(ItemKind)
}

/// The visible items captured on one calendar day, under a heading.
struct HistoryDay: Identifiable, Equatable {
    /// The start of the day.
    let start: Date
    let title: String
    let items: [Item]
    var id: Date { start }
}

/// The stored items as the history window shows them, and what is selected among them.
@MainActor
@Observable
final class History {
    private(set) var items: [Item] = []
    /// The part of the history the window shows.
    var section: HistorySection = .all {
        didSet { if section != oldValue { selection = [] } }
    }
    /// Words every shown item must contain, in its name, titles, addresses or text.
    var searchText = ""
    /// The identifiers of the selected items.
    var selection: Set<Item.ID> = []
    /// The item a Shift-click or Shift-arrow extends the selection from.
    private(set) var selectionAnchor: Item.ID?
    /// The item keyboard moves start from: the end of the selection last reached.
    private var focus: Item.ID?
    let store: ItemStore
    /// The reactions the sidebar lists and items are filed under.
    let catalog: ReactionCatalog
    let thumbnails = ThumbnailLoader()

    init(store: ItemStore, catalog: ReactionCatalog? = nil) {
        self.store = store
        self.catalog = catalog ?? ReactionCatalog(store: store)
        reload()
    }

    var reactions: [Reaction] { catalog.reactions }

    /// Reads the store again, keeping whatever of the selection still exists.
    func reload() {
        items = (try? store.items()) ?? []
        let existing = Set(items.map(\.id))
        selection.formIntersection(existing)
        if let anchor = selectionAnchor, !existing.contains(anchor) { selectionAnchor = nil }
    }

    // MARK: - Sections and search

    func items(in section: HistorySection) -> [Item] {
        switch section {
        case .all: items
        case .reaction(let identifier): items.filter { $0.reactionIdentifier == identifier }
        case .kind(let kind): items.filter { Self.kind(of: $0) == kind }
        }
    }

    func count(in section: HistorySection) -> Int { items(in: section).count }

    /// The items the window shows: those of the section that match the search, newest first.
    var visibleItems: [Item] {
        let words = searchText.split(whereSeparator: \.isWhitespace)
        let inSection = items(in: section)
        guard !words.isEmpty else { return inSection }
        return inSection.filter { item in
            let text = searchableText(of: item)
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
    }

    /// Everything a search looks through for an item.
    func searchableText(of item: Item) -> String {
        var parts = [item.id, item.provenance.title, item.provenance.pageTitle, item.provenance.application?.name]
        parts += [item.provenance.sourceURL?.absoluteString, item.provenance.pageURL?.absoluteString]
        switch item.payload {
        case .link(let url): parts.append(url.absoluteString)
        case .text(let text): parts.append(text)
        case .image, .file: break
        }
        return parts.compactMap { $0 }.joined(separator: "\n")
    }

    /// The visible items grouped by the day they were captured, newest day first.
    func visibleDays(now: Date = Date(), calendar: Calendar = .current) -> [HistoryDay] {
        var days: [HistoryDay] = []
        for item in visibleItems {
            let start = calendar.startOfDay(for: item.captureDate)
            if let last = days.last, last.start == start {
                days[days.count - 1] = HistoryDay(start: start, title: last.title, items: last.items + [item])
            } else {
                days.append(HistoryDay(start: start, title: Self.dayTitle(of: start, now: now, calendar: calendar), items: [item]))
            }
        }
        return days
    }

    /// A day's heading: Today, Yesterday, a weekday within the past week, else the date,
    /// with the year only when it is not this year.
    static func dayTitle(of day: Date, now: Date, calendar: Calendar) -> String {
        let today = calendar.startOfDay(for: now)
        let daysAgo = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: today).day ?? 0
        var style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        style.locale = calendar.locale ?? .current
        switch daysAgo {
        case 0: return "Today"
        case 1: return "Yesterday"
        case 2..<7: return day.formatted(style.weekday(.wide))
        default:
            let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
            return day.formatted(sameYear ? style.month(.wide).day() : style.month(.wide).day().year())
        }
    }

    // MARK: - Selection

    /// The selected items, in the order the window shows them.
    var selectedItems: [Item] { visibleItems.filter { selection.contains($0.id) } }

    /// Selects an item as a click does: alone; added or removed with Command; or the
    /// run from the anchor to it with Shift.
    func select(_ identifier: Item.ID, toggling: Bool = false, extending: Bool = false) {
        let order = visibleItems.map(\.id)
        if extending, let anchor = selectionAnchor,
           let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: identifier) {
            selection = Set(order[min(from, to)...max(from, to)])
            focus = identifier
            return
        }
        if toggling {
            if selection.contains(identifier) { selection.remove(identifier) } else { selection.insert(identifier) }
        } else {
            selection = [identifier]
        }
        selectionAnchor = identifier
        focus = identifier
    }

    func selectAll() {
        selection = Set(visibleItems.map(\.id))
    }

    /// Moves the selection by `offset` places in the order shown, as an arrow key does:
    /// one place for Left and Right, a row for Up and Down, stopping at either end. With
    /// `extending`, the run from the anchor grows or shrinks instead. Returns the item
    /// moved to.
    @discardableResult
    func moveSelection(by offset: Int, extending: Bool = false) -> Item.ID? {
        let order = visibleItems.map(\.id)
        guard !order.isEmpty else { return nil }
        let current = [focus, selectionAnchor].compactMap { $0 }.first { selection.contains($0) }
            ?? order.first { selection.contains($0) }
        let target: Int
        if let current, let index = order.firstIndex(of: current) {
            target = min(max(index + offset, 0), order.count - 1)
        } else {
            target = offset < 0 ? order.count - 1 : 0
        }
        let identifier = order[target]
        if extending, let anchor = selectionAnchor, let from = order.firstIndex(of: anchor) {
            selection = Set(order[min(from, target)...max(from, target)])
        } else {
            selection = [identifier]
            selectionAnchor = identifier
        }
        focus = identifier
        return identifier
    }

    /// How many items the window shows in a row now, which Up and Down move by.
    var columnCount = 1

    /// Moves the selection a row up (`direction` -1) or down (1) as the window lays the
    /// items out: rows of `columnCount` under each day's heading. It keeps its column,
    /// or takes the last item of a shorter row. Returns the item moved to.
    @discardableResult
    func moveSelection(vertically direction: Int, extending: Bool = false) -> Item.ID? {
        let columns = max(columnCount, 1)
        var rows: [[Item.ID]] = []
        for day in visibleDays() {
            let identifiers = day.items.map(\.id)
            rows += stride(from: 0, to: identifiers.count, by: columns).map { Array(identifiers[$0..<min($0 + columns, identifiers.count)]) }
        }
        let current = [focus, selectionAnchor].compactMap { $0 }.first { selection.contains($0) }
        guard let current,
              let row = rows.firstIndex(where: { $0.contains(current) }),
              let column = rows[row].firstIndex(of: current)
        else { return moveSelection(by: direction, extending: extending) }
        let targetRow = min(max(row + direction, 0), rows.count - 1)
        let target = rows[targetRow][min(column, rows[targetRow].count - 1)]
        let order = visibleItems.map(\.id)
        guard let from = order.firstIndex(of: current), let to = order.firstIndex(of: target) else { return nil }
        return moveSelection(by: to - from, extending: extending)
    }

    // MARK: - Acting on items

    /// The items an action from a cell's menu acts on: the selection when the cell is in
    /// it, as in the Finder, else the cell's item alone.
    func targets(of item: Item) -> [Item] {
        selection.contains(item.id) ? selectedItems : [item]
    }

    /// What opening an item opens: a link's address, or the item's file.
    func openableURL(of item: Item) -> URL {
        if case .link(let url) = item.payload { return url }
        return store.fileURL(of: item)
    }

    /// Moves items' files to the Trash, then selects the item shown after the last of
    /// them, or before the first when none follows.
    func remove(_ removed: [Item]) throws {
        let order = visibleItems.map(\.id)
        let gone = Set(removed.map(\.id))
        let positions = removed.compactMap { order.firstIndex(of: $0.id) }
        defer {
            reload()
            let remaining = Set(visibleItems.map(\.id))
            let kept = { (identifier: Item.ID) in !gone.contains(identifier) && remaining.contains(identifier) }
            if let last = positions.max(), let first = positions.min(),
               let next = order[(last + 1)...].first(where: kept) ?? order[..<first].last(where: kept) {
                selection = [next]
                selectionAnchor = next
                focus = next
            }
        }
        for item in removed { try store.remove(item) }
    }

    func remove(_ item: Item) throws { try remove([item]) }

    // MARK: - Describing items

    static func kind(of item: Item) -> ItemKind {
        switch item.payload {
        case .image: .images
        case .file(let fileName): isVideo(fileName: fileName) ? .videos : .files
        case .link: .links
        case .text: .text
        }
    }

    /// Whether a stored file is a video, judged by its name.
    nonisolated static func isVideo(fileName: String) -> Bool {
        let fileExtension = (fileName as NSString).pathExtension.lowercased()
        guard !fileExtension.isEmpty else { return false }
        // The system knows no type for some containers browsers play, such as Matroska.
        if ["webm", "mkv"].contains(fileExtension) { return true }
        guard let type = UTType(filenameExtension: fileExtension) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    /// What an item is called: the title it was saved with, or its file name without
    /// the date it starts with and without its extension.
    static func title(of item: Item) -> String {
        if let title = item.provenance.pageTitle ?? item.provenance.title, !title.isEmpty { return title }
        var name = ((item.id as NSString).lastPathComponent as NSString).deletingPathExtension
        if let range = name.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}\.\d{2} "#, options: .regularExpression) {
            name.removeSubrange(range)
        }
        return name
    }

    /// The reaction an item is filed under.
    func reaction(of item: Item) -> Reaction? {
        catalog.reaction(item.reactionIdentifier)
    }
}
