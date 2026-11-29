// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import Observation
import os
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
    case products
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
///
/// What the store holds is kept in `HistoryContents`, the items shown are worked out by
/// `HistoryQuery`, and items are put into words by `ItemFormatter`; the selection,
/// the changes that can be taken back and a review are the history's own.
@MainActor
@Observable
final class History {
    typealias Move = HistoryUndoStack.Move
    typealias Removal = HistoryUndoStack.Removal
    typealias Change = HistoryUndoStack.Change

    /// The part of the history the window shows.
    var section: HistorySection = .all {
        didSet { if section != oldValue { selectionState.clear() } }
    }
    /// Words every shown item must contain, in its name, titles, addresses or text.
    var searchText = ""
    /// How search matches are ordered when `searchText` is non-empty.
    var searchRanking: QueryRanking = .newestFirst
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

    private var selectionState = HistorySelection()
    /// The identifiers of the selected items.
    var selection: Set<Item.ID> {
        get { selectionState.selectedIDs }
        set { selectionState.selectedIDs = newValue }
    }
    /// The item a Shift-click or Shift-arrow extends the selection from.
    var selectionAnchor: Item.ID? { selectionState.anchor }
    /// How many items the window shows in a row now, which Up and Down move by.
    var columnCount = 1

    private struct LifecycleState: Sendable {
        var licenseObserverToken: UUID?
        var indexingObserverToken: UUID?
        var initialIndexTask: Task<Void, Never>?
        var storeLoadTask: Task<Void, Never>?
    }

    let contents: HistoryContents
    @ObservationIgnored private let query: HistoryQuery
    private var undoStack = HistoryUndoStack()
    @ObservationIgnored private let formatter = ItemFormatter()

    var store: ItemStore { contents.store }
    /// The reactions the sidebar lists and items are filed under.
    var catalog: ReactionCatalog { contents.catalog }
    let thumbnails = ThumbnailLoader()
    @ObservationIgnored let desktop: Desktop
    @ObservationIgnored let enrichment: any EnrichmentReading
    @ObservationIgnored let license: any LicenseProviding
    @ObservationIgnored let indexing: any StoreIndexing
    @ObservationIgnored let markdownExport: any MarkdownExporting
    @ObservationIgnored let webhooks: DiscordWebhookController?
    /// Active outbound Discord send preview sheet, when triggered from History or Review.
    var pendingDiscordSend: DiscordSendRequest?
    private(set) var licenseStatus: LicenseStatus
    private(set) var indexStatus: StoreIndexStatus = .idle
    private(set) var enrichmentGeneration = 0
    /// Where the grouping is kept; nil keeps it nowhere, as the tests have it.
    @ObservationIgnored private let preferences: Preferences?
    @ObservationIgnored private var storeGeneration: UInt64 = 0
    @ObservationIgnored private let lifecycle = OSAllocatedUnfairLock(initialState: LifecycleState())
    @ObservationIgnored var onMutationNeedsReconciliation: (() -> Void)?

    init(
        store: ItemStore,
        catalog: ReactionCatalog,
        preferences: Preferences? = nil,
        snapshot: StoreSnapshot? = nil,
        desktop: Desktop = .live,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        license: any LicenseProviding = NoOpLicenseProvider(),
        indexing: any StoreIndexing = NoOpStoreIndexer(),
        markdownExport: any MarkdownExporting = NoOpMarkdownExporter(),
        webhooks: DiscordWebhookController? = nil
    ) {
        self.contents = HistoryContents(store: store, catalog: catalog)
        self.query = HistoryQuery(enrichment: enrichment)
        self.preferences = preferences
        self.desktop = desktop
        self.enrichment = enrichment
        self.license = license
        self.indexing = indexing
        self.markdownExport = markdownExport
        self.webhooks = webhooks
        self.licenseStatus = license.status
        grouping = preferences?.historyGrouping ?? .day
        layout = preferences?.historyLayout ?? .grid
        itemSize = preferences?.historyItemSize ?? .standard
        sort = preferences?.historySort ?? .newestFirst
        if let snapshot {
            apply(snapshot)
        } else {
            reload()
        }

        let licenseToken = license.addStatusObserver { [weak self] status in
            Self.runOnMainActor {
                self?.handleLicenseStatusChange(status)
            }
        }
        let indexingToken = indexing.addStatusObserver { [weak self] status in
            Self.runOnMainActor {
                self?.handleIndexStatusChange(status)
            }
        }
        let initialIndexTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            let status = await self.indexing.currentStatus
            guard !Task.isCancelled else { return }
            self.handleIndexStatusChange(status)
        }
        lifecycle.withLock { state in
            state.licenseObserverToken = licenseToken
            state.indexingObserverToken = indexingToken
            state.initialIndexTask = initialIndexTask
        }
    }

    deinit {
        let state = lifecycle.withLock { state -> LifecycleState in
            let current = state
            state = LifecycleState()
            return current
        }
        state.initialIndexTask?.cancel()
        state.storeLoadTask?.cancel()
        if let token = state.licenseObserverToken {
            license.removeStatusObserver(token)
        }
        if let token = state.indexingObserverToken {
            indexing.removeStatusObserver(token)
        }
    }

    private nonisolated static func runOnMainActor(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            Task { @MainActor in
                work()
            }
        }
    }

    private func handleLicenseStatusChange(_ newStatus: LicenseStatus) {
        guard newStatus != licenseStatus else { return }
        licenseStatus = newStatus
        enrichmentGeneration &+= 1
    }

    private func handleIndexStatusChange(_ newStatus: StoreIndexStatus) {
        let indexedCountsChanged = newStatus.ocrIndexedCount != indexStatus.ocrIndexedCount
            || newStatus.linkIndexedCount != indexStatus.linkIndexedCount
        if newStatus != indexStatus {
            indexStatus = newStatus
        }
        if indexedCountsChanged {
            enrichmentGeneration &+= 1
        }
    }

    var index: HistoryIndex { contents.index }
    var reactions: [Reaction] { contents.reactions }
    var items: [Item] { contents.items }
    var listedItems: [Item] { contents.listedItems }
    var sites: [HistorySite] { contents.sites }
    /// What Undo takes back, the latest last.
    var undoableChanges: [Change] { undoStack.undoableChanges }
    /// What Redo makes again, the latest last.
    var redoableChanges: [Change] { undoStack.redoableChanges }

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
        storeGeneration &+= 1
        contents.apply(snapshot, index: precomputedIndex)
        query.invalidate()
        formatter.invalidateDateCache()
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

    /// Switches the history in-process to another store folder, clearing undo/selection state
    /// and scanning the new store off the main thread.
    func setStore(_ store: ItemStore) {
        contents.setStore(store)
        undoStack.clear()
        selectionState.clear()
        if isReviewing { isReviewing = false }
        if section != .all { section = .all }
        thumbnails.clearCache()

        let emptySnapshot = StoreSnapshot(
            reactions: catalog.reactions + catalog.externalReactions,
            groups: catalog.groups,
            items: []
        )
        apply(emptySnapshot, index: .empty)

        let targetGeneration = storeGeneration
        let targetRoot = store.rootDirectory
        let catalogExternalIDs = Set(catalog.externalReactions.map(\.id))
        let task = Task.detached(priority: .userInitiated) { [weak self, store, targetGeneration, targetRoot, catalogExternalIDs] in
            let snapshot = store.snapshot(preparing: false)
            guard !Task.isCancelled else { return }
            let externalIDs = Set(snapshot.reactions.filter(\.isExternal).map(\.id)).union(catalogExternalIDs)
            let builtIndex = HistoryIndex(items: snapshot.items, externalReactionIDs: externalIDs)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self,
                      !Task.isCancelled,
                      self.storeGeneration == targetGeneration,
                      self.store.rootDirectory == targetRoot
                else { return }
                self.apply(snapshot, index: builtIndex)
            }
        }
        let previousTask = lifecycle.withLock { state -> Task<Void, Never>? in
            let previous = state.storeLoadTask
            state.storeLoadTask = task
            return previous
        }
        previousTask?.cancel()
    }

    private func applyOptimisticMutation(
        removedIDs: Set<Item.ID>,
        addedItems: [Item],
        addedFileSizes: [Item.ID: Int] = [:],
        addedModificationDates: [Item.ID: Date] = [:]
    ) {
        guard !removedIDs.isEmpty || !addedItems.isEmpty else { return }
        storeGeneration &+= 1
        contents.applying(
            removedIDs: removedIDs,
            addedItems: addedItems,
            addedFileSizes: addedFileSizes,
            addedModificationDates: addedModificationDates
        )
        query.invalidate()
        selectionState.intersect(with: Set(contents.items.map(\.id)))
        onMutationNeedsReconciliation?()
    }

    // MARK: - Sections and search

    func items(in section: HistorySection) -> [Item] {
        contents.index.items(in: section, groups: catalog.groups)
    }

    static func withoutFiledRecords(_ items: [Item], isRecord: (Item) -> Bool) -> [Item] {
        ExternalReaction.withoutFiledRecords(items, isRecord: isRecord)
    }

    func count(in section: HistorySection) -> Int {
        contents.index.count(in: section, groups: catalog.groups)
    }

    /// The items the window shows, in the order it shows them: those of the section
    /// that match the search. In the grid they are newest first, or gathered by origin
    /// when grouped by one; in the list they are in the list's order. The selection,
    /// the keys and a review all go by this order.
    var visibleItems: [Item] {
        query.visibleItems(
            contents: contents, section: section, searchText: searchText,
            searchRanking: searchRanking, layout: layout, grouping: grouping, sort: sort,
            enrichmentGeneration: enrichmentGeneration, licenseStatus: licenseStatus
        )
    }

    // MARK: - The list's order

    /// The size of an item's file in bytes; nil for a folder, and for a file that
    /// cannot be read.
    func byteCount(of item: Item) -> Int? { contents.byteCount(of: item) }
    func modificationDate(of item: Item) -> Date? { contents.modificationDate(of: item) }

    func text(in column: HistoryColumn, of item: Item) -> String? {
        formatter.text(
            in: column,
            of: item,
            resolvedTitle: contents.index.titlesByID[item.id],
            reactionTitle: reaction(of: item)?.title,
            fileSize: byteCount(of: item)
        )
    }

    func formattedCaptionDate(of date: Date, includeDate: Bool, now: Date = Date(), calendar: Calendar = .current) -> String {
        formatter.captionDate(of: date, includeDate: includeDate, now: now, calendar: calendar)
    }

    static func savedText(of date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        ItemFormatter.savedText(of: date, now: now, calendar: calendar)
    }

    /// Sorts the list by a column, as a click on its heading does.
    func sort(by column: HistoryColumn) {
        sort = sort.choosing(column)
    }

    /// Everything a search looks through for an item.
    func searchableText(of item: Item) -> String {
        query.searchableText(of: item, contents: contents)
    }

    /// The visible items under the headings of the grouping, in the order shown.
    func visibleGroups(now: Date = Date(), calendar: Calendar = .current) -> [HistoryGroup] {
        query.visibleGroups(
            contents: contents, section: section, searchText: searchText,
            searchRanking: searchRanking, layout: layout, grouping: grouping, sort: sort,
            enrichmentGeneration: enrichmentGeneration, licenseStatus: licenseStatus,
            now: now, calendar: calendar
        )
    }

    // MARK: - Selection

    /// The selected items, in the order the window shows them.
    var selectedItems: [Item] {
        guard !selection.isEmpty else { return [] }
        return visibleItems.filter { selection.contains($0.id) }
    }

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
        contents.openableURL(of: item)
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
        var movedItems: [Item] = []
        var copies: [Item] = []
        var copied: [Item.ID] = []
        var left: [Item.ID] = []
        var addedFileSizes: [Item.ID: Int] = [:]
        var addedModificationDates: [Item.ID: Date] = [:]
        defer {
            applyOptimisticMutation(
                removedIDs: Set(left),
                addedItems: movedItems + copies,
                addedFileSizes: addedFileSizes,
                addedModificationDates: addedModificationDates
            )
            let currentOrder = visibleItems.map(\.id)
            if !selectionState.selectShown(among: movedItems.map(\.id) + copies.map(\.id), in: currentOrder),
               !selectionState.selectShown(among: copied, in: currentOrder) {
                selectionState.selectNeighbour(of: left, in: order, remaining: Set(currentOrder))
            }
        }
        for item in leaving {
            if copiesRecords, isRecord(item) {
                let created = try store.copy(item, to: reactionIdentifier)
                copies.append(created)
                copied.append(item.id)
                if let size = contents.byteCount(of: item) { addedFileSizes[created.id] = size }
                if let modified = contents.modificationDate(of: item) { addedModificationDates[created.id] = modified }
            } else {
                let updated = try store.move(item, to: reactionIdentifier)
                movedItems.append(updated)
                moves.append(Move(item: updated, previousReactionIdentifier: item.reactionIdentifier))
                left.append(item.id)
                if let size = contents.byteCount(of: item) { addedFileSizes[updated.id] = size }
                if let modified = contents.modificationDate(of: item) { addedModificationDates[updated.id] = modified }
            }
        }
        let made = [moves.isEmpty ? nil : Change.moves(moves), copies.isEmpty ? nil : Change.copies(copies)].compactMap { $0 }
        undoStack.record(made.count > 1 ? .several(made) : made.first)
    }

    /// Whether an item is the record of a reaction given on a site: one filed under the
    /// reaction that holds that record.
    func isRecord(_ item: Item) -> Bool { contents.isRecord(item) }

    // MARK: - Undo

    /// What Undo would take back, as a menu would name the command: the latest move
    /// or removal, with the reaction moved to and, of more than one item, how many.
    /// Nil when there is nothing to take back.
    var undoTitle: String? {
        undoStack.undoTitle { catalog.reaction($0)?.title }
    }

    /// Tooltip clarifying local-only undo semantics when Discord webhooks are configured.
    var undoHelpText: String {
        guard let title = undoTitle else { return "Nothing to undo" }
        if webhooks?.destinations.isEmpty == false {
            return "\(title) (Command-Z) — Local only; Discord messages already sent are not deleted."
        }
        return "\(title) (Command-Z)"
    }

    func beginDiscordSend(for items: [Item]) {
        guard webhooks != nil, !items.isEmpty else { return }
        pendingDiscordSend = DiscordSendRequest(content: .items(items))
    }

    func beginDiscordDigestSend(for items: [Item], heading: String? = nil) {
        guard webhooks != nil, !items.isEmpty else { return }
        let digest = HistoryActions.discordDigest(
            for: items,
            heading: heading,
            in: self,
            target: .webhook
        )
        guard !digest.parts.isEmpty else { return }
        pendingDiscordSend = DiscordSendRequest(content: .digest(digest, heading: heading))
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
        var removedIDs: Set<Item.ID> = []
        defer {
            if removals.count < removed.count { undoStack.clear() }
            applyOptimisticMutation(removedIDs: removedIDs, addedItems: [])
            let remaining = Set(visibleItems.map(\.id))
            selectionState.selectNeighbour(of: removed.map(\.id), in: order, remaining: remaining)
        }
        for item in removed {
            let trashed = try store.remove(item)
            removedIDs.insert(item.id)
            if let trashed { removals.append(Removal(item: item, trashed: trashed)) }
        }
        return removals.count == removed.count ? .removals(removals) : nil
    }

    /// Puts removed items back from the Trash, updates the in-memory index and selects
    /// those of them the window shows. Returns the change that removes them again.
    private func restore(_ removals: [Removal]) throws -> Change? {
        guard !removals.isEmpty else { return nil }
        var restored: [Item] = []
        var addedFileSizes: [Item.ID: Int] = [:]
        var addedModificationDates: [Item.ID: Date] = [:]
        defer {
            applyOptimisticMutation(
                removedIDs: [],
                addedItems: restored,
                addedFileSizes: addedFileSizes,
                addedModificationDates: addedModificationDates
            )
            selectionState.selectShown(among: restored.map(\.id), in: visibleItems.map(\.id))
        }
        for removal in removals {
            let item = try store.restore(removal.item, from: removal.trashed)
            restored.append(item)
            let values = try? store.fileURL(of: item).resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            if values?.isDirectory != true, let fileSize = values?.fileSize {
                addedFileSizes[item.id] = fileSize
            }
            if let modificationDate = values?.contentModificationDate {
                addedModificationDates[item.id] = modificationDate
            }
        }
        return .restorations(restored)
    }

    /// Moves each item back under the reaction it left. An item whose file is no
    /// longer where the move put it, as after a change made in the Finder, is skipped.
    private func make(reversing moves: [Move]) throws -> [Move] {
        let present = moves.filter { FileManager.default.fileExists(atPath: store.fileURL(of: $0.item).path(percentEncoded: false)) }
        return try make(present.map { (item: $0.item, reactionIdentifier: $0.previousReactionIdentifier) })
    }

    /// Makes the moves, updates the in-memory index and sets the selection. Returns the
    /// moves made; when one fails, those before it stay made and the error is thrown.
    private func make(_ moves: [(item: Item, reactionIdentifier: ReactionID)]) throws -> [Move] {
        let leaving = moves.filter { $0.item.reactionIdentifier != $0.reactionIdentifier }
        guard !leaving.isEmpty else { return [] }
        let order = visibleItems.map(\.id)
        var made: [Move] = []
        var addedItems: [Item] = []
        var left: [Item.ID] = []
        var addedFileSizes: [Item.ID: Int] = [:]
        var addedModificationDates: [Item.ID: Date] = [:]
        defer {
            applyOptimisticMutation(
                removedIDs: Set(left),
                addedItems: addedItems,
                addedFileSizes: addedFileSizes,
                addedModificationDates: addedModificationDates
            )
            let currentOrder = visibleItems.map(\.id)
            if !selectionState.selectShown(among: made.map(\.item.id), in: currentOrder) {
                selectionState.selectNeighbour(of: left, in: order, remaining: Set(currentOrder))
            }
        }
        for move in leaving {
            let item = try store.move(move.item, to: move.reactionIdentifier)
            addedItems.append(item)
            if let size = contents.byteCount(of: move.item) { addedFileSizes[item.id] = size }
            if let modified = contents.modificationDate(of: move.item) { addedModificationDates[item.id] = modified }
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
        guard !identifiers.isEmpty else { return [] }
        return items.filter { identifiers.contains($0.id) }
    }

    // MARK: - Describing items

    nonisolated static func kind(of item: Item) -> ItemKind { ItemFormatter.kind(of: item) }
    nonisolated static func isVideo(fileName: String) -> Bool { ItemFormatter.isVideo(fileName: fileName) }
    nonisolated static func title(of item: Item) -> String { ItemFormatter.title(of: item) }

    /// The reaction an item is filed under.
    func reaction(of item: Item) -> Reaction? { contents.reaction(of: item) }

    /// Whether the items shown are under more than one reaction, so that a cell too
    /// small for a caption is marked with its reaction. Under one, every mark would be
    /// the same.
    var showsSeveralReactions: Bool {
        query.showsSeveralReactions(
            contents: contents, section: section, searchText: searchText,
            searchRanking: searchRanking, layout: layout, grouping: grouping, sort: sort,
            enrichmentGeneration: enrichmentGeneration, licenseStatus: licenseStatus
        )
    }

    func details(of item: Item, now: Date = Date(), calendar: Calendar = .current) -> String {
        formatter.details(
            of: item,
            resolvedTitle: contents.index.titlesByID[item.id],
            reactionTitle: reaction(of: item)?.title,
            now: now,
            calendar: calendar
        )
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
