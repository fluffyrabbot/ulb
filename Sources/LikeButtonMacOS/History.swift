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

    /// What one item of the kind is called, as the list's column says it.
    var singularTitle: String {
        switch self {
        case .images: "Image"
        case .videos: "Video"
        case .links: "Link"
        case .text: "Text"
        case .files: "File"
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

/// A part of the history the sidebar can show: everything in it, one reaction, a group
/// of reactions shown together, one kind, or what came from one site. What an external
/// reaction's record holds is in the history as what was saved is, and under that
/// reaction besides.
enum HistorySection: Hashable, Sendable {
    case all
    case reaction(String)
    /// The reactions of a group, by the group's identifier (see `ReactionGroup`).
    case group(String)
    case kind(ItemKind)
    case site(String)
}

/// A site items were saved from, as `HistoryGrouping.site(of:)` names it, and how many.
struct HistorySite: Identifiable, Hashable, Sendable {
    let name: String
    let itemCount: Int

    var id: String { name }
}

/// The stored items as the history window shows them, and what is selected among them.
@MainActor
@Observable
final class History {
    private(set) var items: [Item] = []
    /// The items every section but a record's own shows: all of them but the records of
    /// reactions given on sites that were filed under a reaction of the button, for
    /// which the copy filed stands, so that a thing filed is shown once.
    private(set) var listedItems: [Item] = []
    /// The part of the history the window shows.
    var section: HistorySection = .all {
        didSet { if section != oldValue { selection = [] } }
    }
    /// Words every shown item must contain, in its name, titles, addresses or text.
    var searchText = ""
    /// What the shown items are gathered by, in the grid. It is kept for the next launch.
    var grouping: HistoryGrouping {
        didSet { if grouping != oldValue { preferences?.historyGrouping = grouping } }
    }
    /// How the shown items are laid out. It is kept for the next launch.
    var layout: HistoryLayout {
        didSet { if layout != oldValue { preferences?.historyLayout = layout } }
    }
    /// How large the grid draws its items. It is kept for the next launch.
    var itemSize: HistoryItemSize {
        didSet { if itemSize != oldValue { preferences?.historyItemSize = itemSize } }
    }
    /// The order of the list. It is kept for the next launch.
    var sort: HistorySort {
        didSet { if sort != oldValue { preferences?.historySort = sort } }
    }
    /// The sizes of the items' files read so far, which the list shows and sorts by.
    @ObservationIgnored private var byteCounts: [Item.ID: Int?] = [:]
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
    /// Where the grouping is kept; nil keeps it nowhere, as the tests have it.
    @ObservationIgnored private let preferences: Preferences?

    init(store: ItemStore, catalog: ReactionCatalog? = nil, preferences: Preferences? = nil) {
        self.store = store
        self.catalog = catalog ?? ReactionCatalog(store: store)
        self.preferences = preferences
        grouping = preferences?.historyGrouping ?? .day
        layout = preferences?.historyLayout ?? .grid
        itemSize = preferences?.historyItemSize ?? .standard
        sort = preferences?.historySort ?? .newestFirst
        reload()
    }

    var reactions: [Reaction] { catalog.reactions }

    /// Reads the store again, keeping whatever of the selection still exists.
    func reload() {
        items = (try? store.items()) ?? []
        listedItems = Self.withoutFiledRecords(items, isRecord: isRecord)
        byteCounts = [:]
        let existing = Set(items.map(\.id))
        selection.formIntersection(existing)
        if let anchor = selectionAnchor, !existing.contains(anchor) { selectionAnchor = nil }
        // A group parted elsewhere, as by another copy of the application, is no section.
        if case .group(let identifier) = section, !catalog.groups.contains(where: { $0.id == identifier }) { section = .all }
    }

    // MARK: - Sections and search

    func items(in section: HistorySection) -> [Item] {
        switch section {
        case .all: listedItems
        case .reaction(let identifier): items.filter { $0.reactionIdentifier == identifier }
        case .group(let identifier): items.filter { item in
            catalog.groups.first { $0.id == identifier }?.members.contains(item.reactionIdentifier) == true
        }
        case .kind(let kind): listedItems.filter { Self.kind(of: $0) == kind }
        case .site(let site): listedItems.filter { HistoryGrouping.site(of: $0) == site }
        }
    }

    /// The items less the records that were filed under a reaction of the button. A
    /// copy of a record keeps the record's date and provenance, so the two are known as
    /// one by the reaction given, the moment and what they are of.
    static func withoutFiledRecords(_ items: [Item], isRecord: (Item) -> Bool) -> [Item] {
        func identity(of item: Item) -> String? {
            guard let external = item.provenance.externalReaction else { return nil }
            let content = switch item.payload {
            case .link(let url): url.absoluteString
            case .text(let text): text
            case .image, .file: item.provenance.sourceURL?.absoluteString ?? ""
            }
            return "\(external)\n\(item.captureDate.timeIntervalSince1970)\n\(content)"
        }
        let filed = Set(items.filter { !isRecord($0) }.compactMap(identity))
        guard !filed.isEmpty else { return items }
        return items.filter { item in !(isRecord(item) && identity(of: item).map(filed.contains) == true) }
    }

    func count(in section: HistorySection) -> Int { items(in: section).count }

    /// The sites the items were saved from, the one with the most items first and
    /// those with as many by name. Items with no web address are of no site.
    var sites: [HistorySite] {
        var counts: [String: Int] = [:]
        for item in listedItems {
            if let site = HistoryGrouping.site(of: item) { counts[site, default: 0] += 1 }
        }
        return counts.map { HistorySite(name: $0.key, itemCount: $0.value) }
            .sorted { $0.itemCount != $1.itemCount ? $0.itemCount > $1.itemCount : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The items of the section that match the search, newest first.
    private var matchingItems: [Item] {
        let words = searchText.split(whereSeparator: \.isWhitespace)
        let inSection = items(in: section)
        guard !words.isEmpty else { return inSection }
        return inSection.filter { item in
            let text = searchableText(of: item)
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
    }

    /// The items the window shows, in the order it shows them: those of the section
    /// that match the search. In the grid they are newest first, or gathered by origin
    /// when grouped by one; in the list they are in the list's order. The selection,
    /// the keys and a review all go by this order.
    var visibleItems: [Item] {
        let matching = matchingItems
        switch layout {
        case .grid: return grouping.isByTime ? matching : grouping.groups(of: matching).flatMap(\.items)
        case .list: return sorted(matching)
        }
    }

    // MARK: - The list's order

    /// The size of an item's file in bytes; nil for a folder, and for a file that
    /// cannot be read.
    func byteCount(of item: Item) -> Int? {
        if let known = byteCounts[item.id] { return known }
        let values = try? store.fileURL(of: item).resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        let count = values?.isDirectory == true ? nil : values?.fileSize
        byteCounts[item.id] = .some(count)
        return count
    }

    /// What a column of the list says of an item; nil where it has nothing to say.
    func text(in column: HistoryColumn, of item: Item) -> String? {
        switch column {
        case .title: Self.title(of: item)
        case .reaction: reaction(of: item)?.title
        case .kind: Self.kind(of: item).singularTitle
        case .site: HistoryGrouping.site(of: item)
        case .application: HistoryGrouping.application(of: item)
        case .date: Self.savedText(of: item.captureDate)
        case .size: byteCount(of: item).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        }
    }

    /// When an item was saved, as the list and the line under the grid say it: today
    /// and yesterday by name with the time, as the Finder does, a day within the past
    /// week by its weekday, as a day's heading names it, and any other day as a date in
    /// figures. Six days ago is named; a week ago, on the same weekday as today, is not.
    static func savedText(of date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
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

    /// Sorts the list by a column, as a click on its heading does.
    func sort(by column: HistoryColumn) {
        sort = sort.choosing(column)
    }

    /// Items, given newest first, in the list's order. Items that are equal in the
    /// column sorted by stay newest first, and those with nothing in it come last
    /// whichever way the column is sorted.
    private func sorted(_ items: [Item]) -> [Item] {
        switch sort.column {
        case .title: ordered(items, by: Self.compareText) { History.title(of: $0) }
        case .reaction:
            // In the order of the button, which is the order the sidebar lists them in.
            ordered(items, by: Self.compare) { item in reactions.firstIndex { $0.id == item.reactionIdentifier } }
        case .kind: ordered(items, by: Self.compare) { ItemKind.allCases.firstIndex(of: Self.kind(of: $0)) }
        case .site: ordered(items, by: Self.compareText) { HistoryGrouping.site(of: $0) }
        case .application: ordered(items, by: Self.compareText) { HistoryGrouping.application(of: $0) }
        case .date: sort.isAscending ? items.reversed() : items
        case .size: ordered(items, by: Self.compare) { byteCount(of: $0) }
        }
    }

    private static func compare<Value: Comparable>(_ one: Value, _ other: Value) -> ComparisonResult {
        one < other ? .orderedAscending : one > other ? .orderedDescending : .orderedSame
    }

    /// Text as the Finder orders it: without regard to case, and a 2 before a 10.
    private static func compareText(_ one: String, _ other: String) -> ComparisonResult {
        one.localizedStandardCompare(other)
    }

    /// Items in the order of a value each has or lacks, the way the list is sorted.
    private func ordered<Value>(
        _ items: [Item], by compare: (Value, Value) -> ComparisonResult, _ value: (Item) -> Value?
    ) -> [Item] {
        let ascending: ComparisonResult = sort.isAscending ? .orderedAscending : .orderedDescending
        return items.enumerated().map { (place: $0.offset, item: $0.element, value: value($0.element)) }
            .sorted { one, other in
                switch (one.value, other.value) {
                case (nil, nil): return one.place < other.place
                case (nil, _): return false
                case (_, nil): return true
                case (let left?, let right?):
                    let result = compare(left, right)
                    return result == .orderedSame ? one.place < other.place : result == ascending
                }
            }
            .map(\.item)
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

    /// The visible items under the headings of the grouping, in the order shown.
    func visibleGroups(now: Date = Date(), calendar: Calendar = .current) -> [HistoryGroup] {
        grouping.groups(of: matchingItems, among: items, now: now, calendar: calendar)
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
        // A review shows one item, so nothing is added to the selection during one.
        let extending = extending && !isReviewing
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
    /// items out: rows of `columnCount` under each group's heading. It keeps its column,
    /// or takes the last item of a shorter row. Returns the item moved to.
    @discardableResult
    func moveSelection(vertically direction: Int, extending: Bool = false) -> Item.ID? {
        // A review has no rows, and a list one item to a row: up and down are the item
        // before and the item after.
        if isReviewing || layout == .list { return moveSelection(by: direction, extending: extending) }
        let columns = max(columnCount, 1)
        var rows: [[Item.ID]] = []
        for group in visibleGroups() {
            let identifiers = group.items.map(\.id)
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
        record(try trash(removed))
    }

    func remove(_ item: Item) throws { try remove([item]) }

    // MARK: - Moving between reactions

    /// One item's move to another reaction, as taking it back needs it.
    struct Move: Equatable {
        /// The item where it is now.
        let item: Item
        let previousReactionIdentifier: String
    }

    /// Files items under another reaction: moves their files into its folder, but for
    /// the record of a reaction given on a site, which is copied there, so the record
    /// still holds everything given on the site and is still found when the reaction is
    /// taken back there. The items filed stay selected where the window still shows
    /// them, or failing that the records copied; where it shows neither, as under the
    /// reaction moved items left, the item that followed them is selected, as after a
    /// removal. Items already under the reaction are left alone.
    func move(_ moved: [Item], to reactionIdentifier: String) throws {
        let leaving = moved.filter { $0.reactionIdentifier != reactionIdentifier }
        guard !leaving.isEmpty else { return }
        let copiesRecords = catalog.reaction(reactionIdentifier)?.isExternal != true
        let order = visibleItems.map(\.id)
        var moves: [Move] = []
        var copies: [Item] = []
        var copied: [Item.ID] = []
        var left: [Item.ID] = []
        defer {
            reload()
            if !select(shownAmong: moves.map(\.item.id) + copies.map(\.id)), !select(shownAmong: copied) {
                selectNeighbour(of: left, in: order)
            }
        }
        for item in leaving {
            if copiesRecords, isRecord(item) {
                copies.append(try store.copy(item, to: reactionIdentifier))
                copied.append(item.id)
            } else {
                moves.append(Move(item: try store.move(item, to: reactionIdentifier), previousReactionIdentifier: item.reactionIdentifier))
                left.append(item.id)
            }
        }
        let made = [moves.isEmpty ? nil : Change.moves(moves), copies.isEmpty ? nil : Change.copies(copies)].compactMap { $0 }
        record(made.count > 1 ? .several(made) : made.first)
    }

    /// Whether an item is the record of a reaction given on a site: one filed under the
    /// reaction that holds that record.
    func isRecord(_ item: Item) -> Bool {
        catalog.reaction(item.reactionIdentifier)?.isExternal == true
    }

    // MARK: - Undo

    /// One item's removal, as putting it back needs it.
    struct Removal: Equatable {
        /// The item as it was before it was removed.
        let item: Item
        /// Where the Trash keeps its file.
        let trashed: URL
    }

    /// What one command changed, as taking it back needs it.
    enum Change: Equatable {
        /// Items moved to another reaction; taken back by moving each to the one it left.
        case moves([Move])
        /// Items moved to the Trash; taken back by putting each back from there.
        case removals([Removal])
        /// Items put back from the Trash; taken back by removing them again.
        case restorations([Item])
        /// Copies of records filed under another reaction; taken back by moving the
        /// copies to the Trash.
        case copies([Item])
        /// What one command changed in more than one way, as moving some items and
        /// copying records; taken back together, the latest first.
        indirect case several([Change])
    }

    /// What Undo takes back, the latest last.
    private(set) var undoableChanges: [Change] = []
    /// What Redo makes again, the latest last.
    private(set) var redoableChanges: [Change] = []

    /// What Undo would take back, as a menu would name the command: the latest move
    /// or removal, with the reaction moved to and, of more than one item, how many.
    /// Nil when there is nothing to take back.
    var undoTitle: String? {
        guard let latest = undoableChanges.last else { return nil }
        func counted(_ count: Int) -> String { count == 1 ? "" : " of \(count) Items" }
        func filed(_ verb: String, _ items: [Item]) -> String {
            let destinations = Set(items.map(\.reactionIdentifier))
            let reaction = destinations.count == 1 ? destinations.first.flatMap(catalog.reaction) : nil
            return "Undo \(verb)\(counted(items.count))" + (reaction.map { " to \($0.title)" } ?? "")
        }
        switch latest {
        case .moves(let moves):
            return filed("Move", moves.map(\.item))
        case .removals(let removals):
            return "Undo Move\(counted(removals.count)) to Trash"
        case .restorations(let items):
            return "Undo Put Back\(counted(items.count))"
        case .copies(let items):
            return filed("Copy", items)
        case .several(let changes):
            // Only a filing changes things in more than one way: moves and copies, named as a move.
            let items = changes.flatMap { change -> [Item] in
                switch change {
                case .moves(let moves): moves.map(\.item)
                case .copies(let items): items
                case .removals, .restorations, .several: []
                }
            }
            return filed("Move", items)
        }
    }

    /// Keeps a change a command made for Undo. A new change leaves nothing to make again.
    private func record(_ change: Change?) {
        guard let change else { return }
        undoableChanges.append(change)
        redoableChanges = []
    }

    /// Takes back the latest move or removal: moved items go back under the reactions
    /// they left, and removed items come back from the Trash, selected.
    func undo() throws {
        guard let latest = undoableChanges.popLast() else { return }
        if let reverse = try takeBack(latest) { redoableChanges.append(reverse) }
    }

    /// Makes again the change Undo last took back.
    func redo() throws {
        guard let latest = redoableChanges.popLast() else { return }
        if let reverse = try takeBack(latest) { undoableChanges.append(reverse) }
    }

    /// Reverses a change and returns the change that reverses that in turn, or nil when
    /// nothing was there to reverse. An item whose file is no longer where the change
    /// left it, as after a change in the Finder or once the Trash is emptied, is skipped.
    private func takeBack(_ change: Change) throws -> Change? {
        let fileManager = FileManager.default
        switch change {
        case .moves(let moves):
            let made = try make(reversing: moves)
            return made.isEmpty ? nil : .moves(made)
        case .removals(let removals):
            return try restore(removals.filter { fileManager.fileExists(atPath: $0.trashed.path(percentEncoded: false)) })
        case .restorations(let items), .copies(let items):
            return try trash(items.filter { fileManager.fileExists(atPath: store.fileURL(of: $0).path(percentEncoded: false)) })
        case .several(let changes):
            var reverses: [Change] = []
            for change in changes.reversed() {
                if let reverse = try takeBack(change) { reverses.append(reverse) }
            }
            return reverses.count > 1 ? .several(reverses) : reverses.first
        }
    }

    /// Moves items to the Trash, reads the store again and selects the item that
    /// followed them. Returns the change that puts them back. When the Trash does not
    /// say where it keeps one, or a removal fails, nothing made before can be taken
    /// back any more: Undo would pass over this removal and reverse something older.
    private func trash(_ removed: [Item]) throws -> Change? {
        guard !removed.isEmpty else { return nil }
        let order = visibleItems.map(\.id)
        var removals: [Removal] = []
        defer {
            if removals.count < removed.count {
                undoableChanges = []
                redoableChanges = []
            }
            reload()
            selectNeighbour(of: removed.map(\.id), in: order)
        }
        for item in removed {
            if let trashed = try store.remove(item) { removals.append(Removal(item: item, trashed: trashed)) }
        }
        return removals.count == removed.count ? .removals(removals) : nil
    }

    /// Puts removed items back from the Trash, reads the store again and selects those
    /// of them the window shows. Returns the change that removes them again.
    private func restore(_ removals: [Removal]) throws -> Change? {
        guard !removals.isEmpty else { return nil }
        var restored: [Item] = []
        defer {
            reload()
            select(shownAmong: restored.map(\.id))
        }
        for removal in removals { restored.append(try store.restore(removal.item, from: removal.trashed)) }
        return .restorations(restored)
    }

    /// Moves each item back under the reaction it left. An item whose file is no
    /// longer where the move put it, as after a change made in the Finder, is skipped.
    private func make(reversing moves: [Move]) throws -> [Move] {
        let present = moves.filter { FileManager.default.fileExists(atPath: store.fileURL(of: $0.item).path(percentEncoded: false)) }
        return try make(present.map { (item: $0.item, reactionIdentifier: $0.previousReactionIdentifier) })
    }

    /// Makes the moves, reads the store again and sets the selection. Returns the moves
    /// made; when one fails, those before it stay made and the error is thrown.
    private func make(_ moves: [(item: Item, reactionIdentifier: String)]) throws -> [Move] {
        let leaving = moves.filter { $0.item.reactionIdentifier != $0.reactionIdentifier }
        guard !leaving.isEmpty else { return [] }
        let order = visibleItems.map(\.id)
        var made: [Move] = []
        var left: [Item.ID] = []
        defer {
            reload()
            if !select(shownAmong: made.map(\.item.id)) { selectNeighbour(of: left, in: order) }
        }
        for move in leaving {
            let item = try store.move(move.item, to: move.reactionIdentifier)
            made.append(Move(item: item, previousReactionIdentifier: move.item.reactionIdentifier))
            left.append(move.item.id)
        }
        return made
    }

    /// Selects those of the given items the window shows. Returns whether it shows any.
    @discardableResult
    private func select(shownAmong identifiers: [Item.ID]) -> Bool {
        let wanted = Set(identifiers)
        let shown = visibleItems.map(\.id).filter(wanted.contains)
        guard let first = shown.first else { return false }
        selection = Set(shown)
        selectionAnchor = first
        focus = first
        return true
    }

    /// Selects the item that was shown after the last of the given ones in `order`, or
    /// before the first when none follows, among the items still shown.
    private func selectNeighbour(of gone: [Item.ID], in order: [Item.ID]) {
        let positions = gone.compactMap { order.firstIndex(of: $0) }
        let remaining = Set(visibleItems.map(\.id))
        let kept = { (identifier: Item.ID) in !gone.contains(identifier) && remaining.contains(identifier) }
        if let last = positions.max(), let first = positions.min(),
           let next = order[(last + 1)...].first(where: kept) ?? order[..<first].last(where: kept) {
            selection = [next]
            selectionAnchor = next
            focus = next
        }
    }

    // MARK: - Review

    /// Whether the window shows the items one at a time, large, to be gone through:
    /// kept, moved to another reaction or removed, each with one key.
    private(set) var isReviewing = false

    /// The item a review shows: the first selected of those shown, else the first shown.
    var reviewedItem: Item? {
        let shown = visibleItems
        return shown.first { selection.contains($0.id) } ?? shown.first
    }

    /// The reviewed item's place among the items shown, counted from 1, and how many
    /// are shown.
    var reviewPosition: (place: Int, count: Int)? {
        let shown = visibleItems
        guard let item = reviewedItem, let index = shown.firstIndex(of: item) else { return nil }
        return (index + 1, shown.count)
    }

    /// Starts a review at the first selected item, or at the first item shown.
    func beginReview() {
        isReviewing = true
        selectReviewedItem()
    }

    /// Starts a review at an item shown.
    func beginReview(at item: Item) {
        select(item.id)
        beginReview()
    }

    /// Shows a section and starts a review at its first item.
    func beginReview(of section: HistorySection) {
        self.section = section
        selection = []
        beginReview()
    }

    /// Ends the review; the item it showed stays selected.
    func endReview() {
        selectReviewedItem()
        isReviewing = false
    }

    /// Makes the reviewed item the one selected item, which Quick Look and the keys go by.
    private func selectReviewedItem() {
        if let item = reviewedItem, selection != [item.id] { select(item.id) }
    }

    /// Shows the item after the reviewed one (`offset` 1) or before it (-1), stopping
    /// at either end. The reviewed item is kept as it is.
    func review(by offset: Int) {
        selectReviewedItem()
        moveSelection(by: offset)
    }

    /// Moves the reviewed item to a reaction and shows the item that followed it. The
    /// reaction it is under already keeps it there and goes on the same way, so each
    /// item is answered with one key.
    func moveReviewedItem(to reactionIdentifier: String) throws {
        guard let item = reviewedItem else { return }
        selectReviewedItem()
        let count = visibleItems.count
        try move([item], to: reactionIdentifier)
        // An item still shown is still selected, so the review steps past it. One that
        // has left the items shown, as under the reaction it left, has already given
        // the selection to the item that followed.
        if visibleItems.count == count { moveSelection(by: 1) }
    }

    /// Moves the reviewed item to the Trash and shows the item that followed it.
    func removeReviewedItem() throws {
        guard let item = reviewedItem else { return }
        try remove([item])
    }

    // MARK: - Dragging within the history

    /// The type of what a drag of the history's items carries for the history itself:
    /// the identifiers of the dragged items, as JSON. It is a type the system makes
    /// from a tag, the same in every process, and so needs no declaration: a drop is
    /// handed only data of a type the system knows, and a type the application
    /// declared would be known only where its bundle is registered, which a build run
    /// from its build folder, or a test, may not be. No other application reads it.
    static let draggedItemsType = UTType(tag: "universal-like-button-history-items", tagClass: .filenameExtension, conformingTo: .data)!

    /// What a drag that starts on an item carries for the history: the identifiers of
    /// the selection when the item is in it, as in the Finder, else the item's alone.
    func draggedItemsData(startingAt item: Item) -> Data {
        (try? JSONEncoder().encode(targets(of: item).map(\.id))) ?? Data()
    }

    /// The items a drag of the history's items carries, of those still in the history.
    func items(inDraggedItemsData data: Data) -> [Item] {
        let identifiers = Set((try? JSONDecoder().decode([Item.ID].self, from: data)) ?? [])
        return items.filter { identifiers.contains($0.id) }
    }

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
    /// the date it starts with and without its extension. A link is called by its own
    /// title before its page's, as its file is named: its title is of what it links to,
    /// and its page only where the link was found.
    static func title(of item: Item) -> String {
        let titles: [String?]
        if case .link = item.payload {
            titles = [item.provenance.title, item.provenance.pageTitle]
        } else {
            titles = [item.provenance.pageTitle, item.provenance.title]
        }
        if let title = titles.compactMap({ $0 }).first(where: { !$0.isEmpty }) { return title }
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

    /// Whether the items shown are under more than one reaction, so that a cell too
    /// small for a caption is marked with its reaction. Under one, every mark would be
    /// the same.
    var showsSeveralReactions: Bool {
        guard let first = visibleItems.first?.reactionIdentifier else { return false }
        return visibleItems.contains { $0.reactionIdentifier != first }
    }

    /// All that a cell's caption would say of an item, on one line: its name, its
    /// reaction, where it came from, and when it was saved.
    func details(of item: Item, now: Date = Date(), calendar: Calendar = .current) -> String {
        let origin = HistoryGrouping.site(of: item) ?? HistoryGrouping.application(of: item)
        return [Self.title(of: item), reaction(of: item)?.title, origin, Self.savedText(of: item.captureDate, now: now, calendar: calendar)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// What the line under the grid says of the selection: the details of the one
    /// selected item where cells carry no caption, else how many are selected, and
    /// nothing when none is.
    func selectionSummary(showingCaptions: Bool) -> String {
        let selected = selectedItems
        if selected.count == 1, !showingCaptions, let item = selected.first { return details(of: item) }
        return selected.isEmpty ? "" : "\(selected.count) selected"
    }
}
