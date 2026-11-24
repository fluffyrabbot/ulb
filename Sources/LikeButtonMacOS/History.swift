import AppKit
import LikeButtonCore
import Observation
import UniformTypeIdentifiers

/// What the history shows of each kind (see `ItemKind`).
extension ItemKind {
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
    case reaction(ReactionID)
    /// The reactions of a group, by the group's identifier (see `ReactionGroup`).
    case group(ReactionGroupID)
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
    typealias Move = HistoryUndoStack.Move
    typealias Removal = HistoryUndoStack.Removal
    typealias Change = HistoryUndoStack.Change

    private struct QueryCache {
        struct Key: Equatable {
            let generation: Int
            let section: HistorySection
            let searchText: String
            let layout: HistoryLayout
            let grouping: HistoryGrouping
            let sort: HistorySort
            let reactionIDs: [ReactionID]
            let groups: [ReactionGroup]
        }

        struct GroupsKey: Equatable {
            let queryKey: Key
            let dayStart: Date
            let calendarIdentifier: Calendar.Identifier
            let timeZoneIdentifier: String
            let localeIdentifier: String?
            let firstWeekday: Int
            let minimumDaysInFirstWeek: Int
        }

        var key: Key?
        var matchingItems: [Item] = []
        var visibleItems: [Item] = []
        var showsSeveralReactions = false
        var groupsKey: GroupsKey?
        var visibleGroups: [HistoryGroup] = []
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

    private(set) var index: HistoryIndex = .empty
    private var snapshotGeneration = 0
    @ObservationIgnored private var queryCache = QueryCache()
    @ObservationIgnored private var dateCache = DateTextCache()

    /// The part of the history the window shows.
    var section: HistorySection = .all {
        didSet { if section != oldValue { selectionState.clear() } }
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
    /// The sizes and modification dates of items' files read in the latest store snapshot.
    @ObservationIgnored private var fileSizes: [Item.ID: Int] = [:]
    @ObservationIgnored private var modificationDates: [Item.ID: Date] = [:]

    private var selectionState = HistorySelection()
    /// The identifiers of the selected items.
    var selection: Set<Item.ID> {
        get { selectionState.selectedIDs }
        set { selectionState.selectedIDs = newValue }
    }
    /// The item a Shift-click or Shift-arrow extends the selection from.
    var selectionAnchor: Item.ID? { selectionState.anchor }

    private var undoStack = HistoryUndoStack()
    /// What Undo takes back, the latest last.
    var undoableChanges: [Change] { undoStack.undoableChanges }
    /// What Redo makes again, the latest last.
    var redoableChanges: [Change] { undoStack.redoableChanges }

    let store: ItemStore
    /// The reactions the sidebar lists and items are filed under.
    let catalog: ReactionCatalog
    let thumbnails = ThumbnailLoader()
    /// Where the grouping is kept; nil keeps it nowhere, as the tests have it.
    @ObservationIgnored private let preferences: Preferences?

    init(store: ItemStore, catalog: ReactionCatalog? = nil, preferences: Preferences? = nil, snapshot: StoreSnapshot? = nil) {
        let initial = snapshot ?? (catalog == nil ? store.snapshot(preparing: false) : nil)
        self.store = store
        self.catalog = catalog ?? ReactionCatalog(store: store, snapshot: initial)
        self.preferences = preferences
        grouping = preferences?.historyGrouping ?? .day
        layout = preferences?.historyLayout ?? .grid
        itemSize = preferences?.historyItemSize ?? .standard
        sort = preferences?.historySort ?? .newestFirst
        if let initial {
            apply(initial)
        } else {
            reload()
        }
    }

    var reactions: [Reaction] { catalog.reactions }
    var items: [Item] { index.items }
    var listedItems: [Item] { index.listedItems }
    var sites: [HistorySite] { index.sites }

    /// Applies an already-read store snapshot without performing redundant disk I/O.
    func apply(_ snapshot: StoreSnapshot) {
        let externalIDs = Set(
            (snapshot.reactions.filter(\.isExternal) + catalog.externalReactions).map(\.id)
        )
        let builtIndex = HistoryIndex(items: snapshot.items, externalReactionIDs: externalIDs)
        apply(snapshot, index: builtIndex)
    }

    /// Applies an already-read store snapshot and off-main precomputed index.
    func apply(_ snapshot: StoreSnapshot, index precomputedIndex: HistoryIndex) {
        index = precomputedIndex
        snapshotGeneration &+= 1
        queryCache = QueryCache()
        dateCache.values.removeAll(keepingCapacity: true)
        fileSizes = snapshot.fileSizes
        modificationDates = snapshot.modificationDates
        let existing = Set(snapshot.items.map(\.id))
        selectionState.intersect(with: existing)
        // A group parted elsewhere, as by another copy of the application, is no section.
        if case .group(let identifier) = section, !catalog.groups.contains(where: { $0.id == identifier }) {
            section = .all
        }
    }

    /// Reads the store again, keeping whatever of the selection still exists.
    func reload() {
        apply(store.snapshot(preparing: false))
    }

    // MARK: - Sections and search

    func items(in section: HistorySection) -> [Item] {
        index.items(in: section, groups: catalog.groups)
    }

    static func withoutFiledRecords(_ items: [Item], isRecord: (Item) -> Bool) -> [Item] {
        ExternalReaction.withoutFiledRecords(items, isRecord: isRecord)
    }

    func count(in section: HistorySection) -> Int {
        index.count(in: section, groups: catalog.groups)
    }

    private func currentQueryKey() -> QueryCache.Key {
        QueryCache.Key(
            generation: snapshotGeneration,
            section: section,
            searchText: searchText,
            layout: layout,
            grouping: grouping,
            sort: sort,
            reactionIDs: catalog.reactions.map(\.id),
            groups: catalog.groups
        )
    }

    private func ensureQueryCache() -> QueryCache.Key {
        let key = currentQueryKey()
        guard queryCache.key != key else { return key }

        let words = key.searchText.split(whereSeparator: \.isWhitespace)
        let foldedWords = words.map { HistoryIndex.foldForSearch(String($0)) }
        let inSection = index.items(in: key.section, groups: key.groups)
        let matching: [Item]
        if foldedWords.isEmpty {
            matching = inSection
        } else {
            matching = inSection.filter { item in
                let foldedText = index.foldedSearchableTextByID[item.id]
                    ?? HistoryIndex.foldForSearch(index.searchableTextByID[item.id] ?? HistoryIndex.searchableText(of: item))
                if foldedWords.allSatisfy({ foldedText.contains($0) }) {
                    return true
                }
                if case .text(let preview) = item.payload,
                   (fileSizes[item.id] ?? 0) > preview.utf8.count,
                   let fullText = store.fullText(of: item) {
                    let combined = (index.searchableTextByID[item.id] ?? HistoryIndex.searchableText(of: item)) + "\n" + fullText
                    let fullFolded = HistoryIndex.foldForSearch(combined)
                    return foldedWords.allSatisfy { fullFolded.contains($0) }
                }
                return false
            }
        }

        let visible: [Item]
        switch key.layout {
        case .grid:
            if key.grouping.isByTime {
                visible = matching
            } else {
                visible = key.grouping.groups(of: matching, sessions: index.sessionsByID).flatMap(\.items)
            }
        case .list:
            visible = sorted(matching)
        }

        let several: Bool
        if let first = visible.first?.reactionIdentifier {
            several = visible.contains { $0.reactionIdentifier != first }
        } else {
            several = false
        }

        queryCache.key = key
        queryCache.matchingItems = matching
        queryCache.visibleItems = visible
        queryCache.showsSeveralReactions = several
        queryCache.groupsKey = nil
        queryCache.visibleGroups = []
        return key
    }

    /// The items the window shows, in the order it shows them: those of the section
    /// that match the search. In the grid they are newest first, or gathered by origin
    /// when grouped by one; in the list they are in the list's order. The selection,
    /// the keys and a review all go by this order.
    var visibleItems: [Item] {
        _ = ensureQueryCache()
        return queryCache.visibleItems
    }

    // MARK: - The list's order

    /// The size of an item's file in bytes; nil for a folder, and for a file that
    /// cannot be read.
    func byteCount(of item: Item) -> Int? {
        fileSizes[item.id]
    }

    func modificationDate(of item: Item) -> Date? {
        modificationDates[item.id]
    }

    /// What a column of the list says of an item; nil where it has nothing to say.
    func text(in column: HistoryColumn, of item: Item) -> String? {
        switch column {
        case .title: index.titlesByID[item.id] ?? Self.title(of: item)
        case .reaction: reaction(of: item)?.title
        case .kind: Self.kind(of: item).singularTitle
        case .site: HistoryGrouping.site(of: item)
        case .application: HistoryGrouping.application(of: item)
        case .date: cachedSavedText(of: item.captureDate)
        case .size: byteCount(of: item).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        }
    }

    private func cachedSavedText(of date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let key = DateTextCache.EntryKey(kind: .savedText, timestamp: date.timeIntervalSince1970)
        dateCache.resetIfNeeded(now: now, calendar: calendar)
        if let cached = dateCache.values[key] { return cached }
        let formatted = Self.savedText(of: date, now: now, calendar: calendar)
        dateCache.values[key] = formatted
        return formatted
    }

    func formattedCaptionDate(of date: Date, includeDate: Bool, now: Date = Date(), calendar: Calendar = .current) -> String {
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
        case .title:
            return ordered(items, by: Self.compareText) { index.titlesByID[$0.id] ?? History.title(of: $0) }
        case .reaction:
            // In the order of the button, which is the order the sidebar lists them in.
            let orderByReaction = Dictionary(
                reactions.enumerated().map { ($0.element.id, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )
            return ordered(items, by: Self.compare) { orderByReaction[$0.reactionIdentifier] }
        case .kind:
            let orderByKind = Dictionary(
                uniqueKeysWithValues: ItemKind.allCases.enumerated().map { ($0.element, $0.offset) }
            )
            return ordered(items, by: Self.compare) { orderByKind[Self.kind(of: $0)] }
        case .site:
            return ordered(items, by: Self.compareText) { HistoryGrouping.site(of: $0) }
        case .application:
            return ordered(items, by: Self.compareText) { HistoryGrouping.application(of: $0) }
        case .date:
            return sort.isAscending ? items.reversed() : items
        case .size:
            return ordered(items, by: Self.compare) { byteCount(of: $0) }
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
        index.searchableTextByID[item.id] ?? HistoryIndex.searchableText(of: item)
    }

    /// The visible items under the headings of the grouping, in the order shown.
    func visibleGroups(now: Date = Date(), calendar: Calendar = .current) -> [HistoryGroup] {
        let key = ensureQueryCache()
        let groupsKey = QueryCache.GroupsKey(
            queryKey: key,
            dayStart: calendar.startOfDay(for: now),
            calendarIdentifier: calendar.identifier,
            timeZoneIdentifier: calendar.timeZone.identifier,
            localeIdentifier: calendar.locale?.identifier,
            firstWeekday: calendar.firstWeekday,
            minimumDaysInFirstWeek: calendar.minimumDaysInFirstWeek
        )
        if queryCache.groupsKey == groupsKey {
            return queryCache.visibleGroups
        }
        let groups = key.grouping.groups(
            of: queryCache.matchingItems, sessions: index.sessionsByID, now: now, calendar: calendar
        )
        queryCache.groupsKey = groupsKey
        queryCache.visibleGroups = groups
        return groups
    }

    // MARK: - Selection

    /// The selected items, in the order the window shows them.
    var selectedItems: [Item] { visibleItems.filter { selection.contains($0.id) } }

    /// Selects an item as a click does: alone; added or removed with Command; or the
    /// run from the anchor to it with Shift.
    func select(_ identifier: Item.ID, toggling: Bool = false, extending: Bool = false) {
        selectionState.select(identifier, in: visibleItems.map(\.id), toggling: toggling, extending: extending)
    }

    func selectAll() {
        selectionState.selectAll(in: visibleItems.map(\.id))
    }

    /// Moves the selection by `offset` places in the order shown, as an arrow key does:
    /// one place for Left and Right, a row for Up and Down, stopping at either end. With
    /// `extending`, the run from the anchor grows or shrinks instead. Returns the item
    /// moved to.
    @discardableResult
    func moveSelection(by offset: Int, extending: Bool = false) -> Item.ID? {
        // A review shows one item, so nothing is added to the selection during one.
        selectionState.move(by: offset, in: visibleItems.map(\.id), extending: extending && !isReviewing)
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
        let extending = extending && !isReviewing
        if isReviewing || layout == .list {
            return selectionState.move(by: direction, in: visibleItems.map(\.id), extending: extending)
        }
        let columns = max(columnCount, 1)
        var rows: [[Item.ID]] = []
        for group in visibleGroups() {
            let identifiers = group.items.map(\.id)
            rows += stride(from: 0, to: identifiers.count, by: columns).map {
                Array(identifiers[$0..<min($0 + columns, identifiers.count)])
            }
        }
        return selectionState.moveVertically(direction, rows: rows, order: visibleItems.map(\.id), extending: extending)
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
        undoStack.record(try trash(removed))
    }

    func remove(_ item: Item) throws { try remove([item]) }

    // MARK: - Moving between reactions

    /// Files items under another reaction: moves their files into its folder, but for
    /// the record of a reaction given on a site, which is copied there, so the record
    /// still holds everything given on the site and is still found when the reaction is
    /// taken back there. The items filed stay selected where the window still shows
    /// them, or failing that the records copied; where it shows neither, as under the
    /// reaction moved items left, the item that followed them is selected, as after a
    /// removal. Items already under the reaction are left alone.
    func move(_ moved: [Item], to reactionIdentifier: ReactionID) throws {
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
            let currentOrder = visibleItems.map(\.id)
            if !selectionState.selectShown(among: moves.map(\.item.id) + copies.map(\.id), in: currentOrder),
               !selectionState.selectShown(among: copied, in: currentOrder) {
                selectionState.selectNeighbour(of: left, in: order, remaining: Set(currentOrder))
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
        undoStack.record(made.count > 1 ? .several(made) : made.first)
    }

    /// Whether an item is the record of a reaction given on a site: one filed under the
    /// reaction that holds that record.
    func isRecord(_ item: Item) -> Bool {
        catalog.reaction(item.reactionIdentifier)?.isExternal == true
    }

    // MARK: - Undo

    /// What Undo would take back, as a menu would name the command: the latest move
    /// or removal, with the reaction moved to and, of more than one item, how many.
    /// Nil when there is nothing to take back.
    var undoTitle: String? {
        undoStack.undoTitle { catalog.reaction($0)?.title }
    }

    /// Takes back the latest move or removal: moved items go back under the reactions
    /// they left, and removed items come back from the Trash, selected.
    func undo() throws {
        guard let latest = undoStack.popUndo() else { return }
        if let reverse = try takeBack(latest) { undoStack.pushRedo(reverse) }
    }

    /// Makes again the change Undo last took back.
    func redo() throws {
        guard let latest = undoStack.popRedo() else { return }
        if let reverse = try takeBack(latest) { undoStack.pushUndo(reverse) }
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
            if removals.count < removed.count { undoStack.clear() }
            reload()
            let remaining = Set(visibleItems.map(\.id))
            selectionState.selectNeighbour(of: removed.map(\.id), in: order, remaining: remaining)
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
            selectionState.selectShown(among: restored.map(\.id), in: visibleItems.map(\.id))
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
    private func make(_ moves: [(item: Item, reactionIdentifier: ReactionID)]) throws -> [Move] {
        let leaving = moves.filter { $0.item.reactionIdentifier != $0.reactionIdentifier }
        guard !leaving.isEmpty else { return [] }
        let order = visibleItems.map(\.id)
        var made: [Move] = []
        var left: [Item.ID] = []
        defer {
            reload()
            let currentOrder = visibleItems.map(\.id)
            if !selectionState.selectShown(among: made.map(\.item.id), in: currentOrder) {
                selectionState.selectNeighbour(of: left, in: order, remaining: Set(currentOrder))
            }
        }
        for move in leaving {
            let item = try store.move(move.item, to: move.reactionIdentifier)
            made.append(Move(item: item, previousReactionIdentifier: move.item.reactionIdentifier))
            left.append(move.item.id)
        }
        return made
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
    func moveReviewedItem(to reactionIdentifier: ReactionID) throws {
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

    /// The reaction an item is filed under.
    func reaction(of item: Item) -> Reaction? {
        catalog.reaction(item.reactionIdentifier)
    }

    /// Whether the items shown are under more than one reaction, so that a cell too
    /// small for a caption is marked with its reaction. Under one, every mark would be
    /// the same.
    var showsSeveralReactions: Bool {
        _ = ensureQueryCache()
        return queryCache.showsSeveralReactions
    }

    /// All that a cell's caption would say of an item, on one line: its name, its
    /// reaction, where it came from, and when it was saved.
    func details(of item: Item, now: Date = Date(), calendar: Calendar = .current) -> String {
        let origin = HistoryGrouping.site(of: item) ?? HistoryGrouping.application(of: item)
        let title = index.titlesByID[item.id] ?? Self.title(of: item)
        return [title, reaction(of: item)?.title, origin, Self.savedText(of: item.captureDate, now: now, calendar: calendar)]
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
