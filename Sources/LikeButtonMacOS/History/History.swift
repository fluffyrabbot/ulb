// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonApplicationInterface
import LikeButtonCore
import LikeButtonHost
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
    case incomplete
    case reaction(ReactionID)
    /// The reactions of a group, by the group's identifier (see `ReactionGroup`).
    case group(ReactionGroupID)
    case kind(ItemKind)
    case site(String)
    case smartSearch(UUID)
    case rediscover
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
        didSet {
            if section != oldValue {
                if !isApplyingProgrammaticReveal { pendingRevealItemID = nil }
                selectionState.clear()
                if !isReviewing { queryOutput = .empty }
                refreshQuery()
            }
        }
    }
    /// Own the draft with the query so switching stores also cancels a
    /// keystroke that has not made it into the committed search text yet.
    private(set) var searchDraft = ""
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    func editSearch(_ text: String) {
        searchTask?.cancel()
        searchTask = nil
        searchDraft = text
        guard text != searchText else { return }
        guard !text.isEmpty else {
            submitSearch()
            return
        }
        let id = sessionID
        searchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            guard let self, !Task.isCancelled, sessionID == id, searchDraft == text else { return }
            submitSearch()
        }
    }

    func submitSearch() {
        searchTask?.cancel()
        searchTask = nil
        if searchText != searchDraft { searchText = searchDraft }
    }

    func discardSearchDraft() {
        searchTask?.cancel()
        searchTask = nil
        if searchDraft != searchText { searchDraft = searchText }
    }

    /// Words every shown item must contain, in its name, titles, addresses or text.
    var searchText = "" {
        didSet {
            discardSearchDraft()
            if searchText != oldValue {
                if !isApplyingProgrammaticReveal { pendingRevealItemID = nil }
                if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    listSortOverridesRelevance = false
                }
                refreshQuery()
            }
        }
    }
    /// Active visual filter (OKLab color swatch, Vision scene label, aspect ratio, minimum pixel size).
    var visualFilter = VisualFilter() {
        didSet {
            if visualFilter != oldValue {
                if !isApplyingProgrammaticReveal { pendingRevealItemID = nil }
                refreshQuery()
            }
        }
    }
    /// Active structured entity filter (`EntityKind` and/or entity value).
    var entityFilter = EntityFilter() {
        didSet {
            if entityFilter != oldValue {
                if !isApplyingProgrammaticReveal { pendingRevealItemID = nil }
                refreshQuery()
            }
        }
    }
    /// How search matches are ordered when `searchText` is non-empty.
    var searchRanking: QueryRanking {
        didSet {
            if searchRanking != oldValue {
                if searchRanking == .relevance { listSortOverridesRelevance = false }
                preferences?.historySearchRanking = searchRanking
                refreshQuery()
            }
        }
    }
    /// What the shown items are gathered by, in the grid. It is kept for the next launch.
    var grouping: HistoryGrouping {
        didSet { if grouping != oldValue { preferences?.historyGrouping = grouping; refreshQuery() } }
    }
    /// How the shown items are laid out. It is kept for the next launch.
    var layout: HistoryLayout {
        didSet { if layout != oldValue { preferences?.historyLayout = layout; refreshQuery() } }
    }
    /// How large the grid draws its items. It is kept for the next launch.
    var itemSize: HistoryItemSize {
        didSet { if itemSize != oldValue { preferences?.historyItemSize = itemSize } }
    }
    /// The order of the list. It is kept for the next launch.
    var sort: HistorySort {
        didSet {
            if sort != oldValue {
                if searchRanking == .relevance { listSortOverridesRelevance = true }
                preferences?.historySort = sort
                refreshQuery()
            }
        }
    }
    /// Transient override when a List column sort is explicitly applied while `searchRanking == .relevance`.
    @ObservationIgnored private var listSortOverridesRelevance = false
    @ObservationIgnored private var isApplyingProgrammaticReveal = false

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
        var indexingObserverToken: UUID?
        var initialIndexTask: Task<Void, Never>?
    }

    let contents: HistoryContents
    @ObservationIgnored private let queryWorker: HistoryQueryWorker
    @ObservationIgnored private var queryTask: Task<Void, Never>?
    @ObservationIgnored private var queryRevision: UInt64 = 0
    @ObservationIgnored private var queryRefreshDepth = 0
    @ObservationIgnored private var needsQueryRefreshAfterBatch = false
    @ObservationIgnored private var pendingMediaReloadTask: Task<Void, Never>?
    private struct NearDuplicateCacheKey: Equatable {
        let sessionID: UUID
        let storeGeneration: UInt64
        let enrichmentGeneration: Int
        let maximumDistance: Int
    }
    @ObservationIgnored private var nearDuplicateCacheKey: NearDuplicateCacheKey?
    @ObservationIgnored private var nearDuplicateIndex: [ItemID: [ItemID]] = [:]
    private(set) var isQueryPending = false
    private var queryOutput = HistoryQuery.Output.empty
    /// The calendar the shown items are gathered by.
    @ObservationIgnored private let calendar: Calendar
    /// The moment the shown items are gathered against, as "Today" or "This Week".
    @ObservationIgnored private let currentDate: @Sendable () -> Date
    /// The reading of the store the history is open on.
    private(set) var session: StoreSession
    var sessionID: UUID { session.id }
    @ObservationIgnored private var userMutationTask: Task<Void, Never>?
    @ObservationIgnored private var mutationWorker: HistoryMutationWorker
    @ObservationIgnored private var mutationRevision: UInt64 = 0
    private(set) var isMutating = false
    @ObservationIgnored private var settledRevisionWaiters: [CheckedContinuation<Void, Never>] = []

    /// The revision a reading of the store is read against, given once no change of the
    /// history's own is under way; nil when the history is no longer open on `sessionID`.
    func settledScanRevision(for sessionID: UUID) async -> UInt64? {
        while self.sessionID == sessionID, isMutating {
            await withCheckedContinuation { settledRevisionWaiters.append($0) }
        }
        guard self.sessionID == sessionID else { return nil }
        return mutationRevision
    }

    /// Whether a reading of the store read against `revision` (and optionally `mountedGenerations`)
    /// may be shown: no change of the history's own began since, mounted-root generations still match,
    /// and the history is still open on `sessionID`.
    func acceptsScan(
        sessionID: UUID,
        revision: UInt64,
        mountedGenerations: [RootBindingID: UInt64]? = nil
    ) -> Bool {
        guard self.sessionID == sessionID && !isMutating && mutationRevision == revision else {
            return false
        }
        if let mountedGenerations {
            return store.mountedRootGenerations == mountedGenerations
        }
        return true
    }

    /// Begins the history's one change under way: a reading of the store asked for
    /// meanwhile waits for it, and one already under way is not shown.
    private func beginMutation() throws {
        guard !isMutating else { throw MutationInProgress() }
        isMutating = true
        mutationRevision &+= 1
    }

    /// Ends the change under way, if the history is still open on the session it began in.
    private func endMutation(of sessionID: UUID) {
        guard self.sessionID == sessionID else { return }
        isMutating = false
        resumeSettledRevisionWaiters()
    }

    private func resumeSettledRevisionWaiters() {
        let waiters = settledRevisionWaiters
        settledRevisionWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
    private var undoStack = HistoryUndoStack()
    @ObservationIgnored private let formatter = ItemFormatter()

    var store: ItemStore { contents.store }
    /// The reactions the sidebar lists and items are filed under.
    var catalog: ReactionCatalog { contents.catalog }
    let thumbnails = ThumbnailLoader()
    @ObservationIgnored let desktop: Desktop
    /// What the paid capabilities offer now; the window asks it, never the license.
    let features: ProFeatures
    @ObservationIgnored let indexing: any StoreIndexing
    var enrichment: any EnrichmentReading { features.capabilities.enrichment }
    private var semantic: any SemanticScoring { features.capabilities.semantic }
    var markdownExport: any MarkdownExporting { features.capabilities.markdownExport }
    var linkSnapshotting: any LinkSnapshotting { features.capabilities.linkSnapshotting }
    private var entities: any EntityProviding { features.capabilities.entities }
    /// What a private build adds to the window.
    @ObservationIgnored let additions: HistoryWindowAdditions
    @ObservationIgnored let webhooks: DiscordWebhookController?
    /// Active modal sheet shown over History, unified to avoid dual-sheet collisions.
    enum ActiveSheet: Identifiable {
        case discord(DiscordSendRequest)
        case duplicates(DuplicateComparisonRequest)
        case smartSearch(SmartSearchEditRequest)
        case productComparison(ProductComparisonRequest)
        /// A sheet a private build has the window present.
        case added(HistorySheet)

        var id: UUID {
            switch self {
            case .discord(let request): request.id
            case .duplicates(let request): request.id
            case .smartSearch(let request): request.id
            case .productComparison(let request): request.id
            case .added(let sheet): sheet.id
            }
        }
    }

    var activeSheet: ActiveSheet?

    /// Active outbound Discord send preview sheet, when triggered from History or Review.
    var pendingDiscordSend: DiscordSendRequest? {
        get {
            if case .discord(let request) = activeSheet { return request }
            return nil
        }
        set {
            if let newValue {
                activeSheet = .discord(newValue)
            } else if case .discord = activeSheet {
                activeSheet = nil
            }
        }
    }
    /// Active near-duplicate comparison sheet, scoped to the current store session.
    var pendingDuplicateComparison: DuplicateComparisonRequest? {
        get {
            if case .duplicates(let request) = activeSheet { return request }
            return nil
        }
        set {
            if let newValue {
                activeSheet = .duplicates(newValue)
            } else if case .duplicates = activeSheet {
                activeSheet = nil
            }
        }
    }
    /// Whether the trailing item Inspector panel is open.
    var isInspecting = false
    /// Optional section identifier to scroll the Inspector to (for example, `"inspector-related-items"`).
    var inspectorScrollTarget: String?
    /// Requested playback seek target when clicking a timestamped transcript cue.
    struct MediaSeekRequest: Equatable, Sendable {
        let id = UUID()
        let itemID: Item.ID
        let seconds: Double
    }
    var pendingMediaSeek: MediaSeekRequest?
    /// Item identifier queued to scroll into view after a programmatic reveal (e.g. clicking a related item).
    var revealedItemID: Item.ID?
    @ObservationIgnored private(set) var pendingRevealItemID: Item.ID?
    private(set) var indexStatus: StoreIndexStatus = .idle
    private(set) var enrichmentGeneration = 0
    /// Saved smart searches pinned to the History sidebar (stored in `settings.json`, never inside Finder folders).
    private(set) var savedSmartSearches: [SavedSmartSearch] = []
    /// The items an added command has the window review again, each with why
    /// (`Review -> Rediscover`).
    private(set) var rediscoverEntries: [RediscoverEntry] = []
    /// Whether those items may stay, asked when the license changes.
    @ObservationIgnored private var isRediscoverAvailable: @MainActor @Sendable () -> Bool = { true }
    /// Where the grouping is kept; nil keeps it nowhere, as the tests have it.
    /// Placeholder item IDs currently waiting in `PendingMediaQueue` for this store.
    private(set) var pendingMediaItemIDs: Set<Item.ID> = []
    @ObservationIgnored var pendingMediaQueueProvider: @Sendable (URL) -> PendingMediaQueue? = {
        PendingMediaQueue.defaultQueue(for: $0)
    }
    @ObservationIgnored var receiptLogProvider: @Sendable (URL) -> CaptureReceiptLog? = {
        CaptureReceiptLog.defaultLog(for: $0)
    }
    @ObservationIgnored private let preferences: Preferences?
    var isButtonVisible: Bool { preferences?.isButtonVisible ?? true }
    @ObservationIgnored private let settings: HostSettingsStore?
    @ObservationIgnored private var storeGeneration: UInt64 = 0
    @ObservationIgnored private let lifecycle = OSAllocatedUnfairLock(initialState: LifecycleState())
    @ObservationIgnored var onSwitchVault: (@MainActor (NamedVault) -> Void)?
    @ObservationIgnored var onWarmMCPServerChanged: (@MainActor () -> Void)?
    @ObservationIgnored var activeWarmMCPServerPort: (@MainActor () -> UInt16?)?

    /// - Parameters:
    ///   - session: the reading of the store the history is open on; it shows what the
    ///     session reads once its owner starts it.
    ///   - snapshot: what the history shows until the session's first reading.
    init(
        session: StoreSession,
        catalog: ReactionCatalog,
        preferences: Preferences? = nil,
        settings: HostSettingsStore? = nil,
        snapshot: StoreSnapshot,
        desktop: Desktop = .live,
        features: ProFeatures,
        additions: HistoryWindowAdditions = .none,
        webhooks: DiscordWebhookController? = nil,
        calendar: Calendar = .current,
        currentDate: @escaping @Sendable () -> Date = Date.init
    ) {
        self.contents = HistoryContents(store: session.store, catalog: catalog)
        self.session = session
        self.calendar = calendar
        self.currentDate = currentDate
        self.mutationWorker = HistoryMutationWorker(store: session.store)
        let capabilities = features.capabilities
        self.queryWorker = HistoryQueryWorker(
            enrichment: capabilities.enrichment, semantic: capabilities.semantic, entities: capabilities.entities
        )
        self.preferences = preferences
        self.settings = settings
        self.desktop = desktop
        self.features = features
        self.indexing = capabilities.indexing
        self.additions = additions
        self.webhooks = webhooks
        self.savedSmartSearches = settings?.read().savedSmartSearches ?? []
        grouping = preferences?.historyGrouping ?? .day
        layout = preferences?.historyLayout ?? .grid
        itemSize = preferences?.historyItemSize ?? .standard
        sort = preferences?.historySort ?? .newestFirst
        searchRanking = preferences?.historySearchRanking ?? .newestFirst
        apply(snapshot)

        features.observe { [weak self] in self?.followLicenseChange() }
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

    /// Puts away what the license no longer allows, and works out again what the window
    /// shows with what it allows now.
    private func followLicenseChange() {
        withBatchedQueryRefresh {
            if !features.isSmartSearchesAvailable {
                if case .smartSearch = section { section = .all }
                if case .smartSearch = activeSheet { activeSheet = nil }
            }
            if !features.isVisualIntelligenceAvailable && !visualFilter.isEmpty {
                visualFilter = VisualFilter()
            }
            if !features.isEntityExtractionAvailable {
                if !entityFilter.isEmpty { entityFilter = EntityFilter() }
                if case .productComparison = activeSheet { activeSheet = nil }
            }
            if case .added(let sheet) = activeSheet, !sheet.isAvailable() { activeSheet = nil }
            if !isRediscoverAvailable() {
                if !rediscoverEntries.isEmpty { rediscoverEntries = [] }
                if section == .rediscover {
                    if isReviewing { isReviewing = false }
                    section = .all
                }
            }
            enrichmentGeneration &+= 1
            nearDuplicateCacheKey = nil
            nearDuplicateIndex = [:]
            refreshQuery()
        }
    }

    private func handleIndexStatusChange(_ newStatus: StoreIndexStatus) {
        let indexedCountsChanged = newStatus.ocrIndexedCount != indexStatus.ocrIndexedCount
            || newStatus.linkIndexedCount != indexStatus.linkIndexedCount
            || newStatus.transcriptIndexedCount != indexStatus.transcriptIndexedCount
            || newStatus.semanticRevision != indexStatus.semanticRevision
        if newStatus != indexStatus {
            indexStatus = newStatus
        }
        if indexedCountsChanged {
            enrichmentGeneration &+= 1
            refreshQuery()
        }
    }

    var index: HistoryIndex { contents.index }
    var reactions: [Reaction] { contents.reactions }
    var buttonReactions: [Reaction] { catalog.buttonReactions }
    var archiveOnlyReactions: [Reaction] { catalog.archiveOnlyReactions }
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
        let builtIndex = HistoryIndex(
            items: snapshot.items, externalReactionIDs: externalIDs, contentDigests: snapshot.contentDigests
        )
        apply(snapshot, index: builtIndex)
    }

    /// Applies an already-read store snapshot and off-main precomputed index.
    func apply(
        _ snapshot: StoreSnapshot,
        index precomputedIndex: HistoryIndex,
        pdfItemCount: Int? = nil,
        rootAuthorizationSnapshot: RootAuthorization.Snapshot? = nil
    ) {
        withBatchedQueryRefresh {
            storeGeneration &+= 1
            contents.apply(
                snapshot,
                index: precomputedIndex,
                pdfItemCount: pdfItemCount,
                rootAuthorizationSnapshot: rootAuthorizationSnapshot
            )
            reloadPendingMediaIDsAsync(refreshingQuery: true)
            formatter.invalidateDateCache()
            let itemsByID = contents.index.itemsByID
            selectionState.retain { itemsByID[$0] != nil }
            // A group parted elsewhere, as by another copy of the application, is no section.
            if case .group(let identifier) = section, !catalog.groups.contains(where: { $0.id == identifier }) {
                section = .all
            }
            refreshQuery()
        }
    }

    /// Re-reads active `PendingMediaQueue` placeholder IDs synchronously (used by tests needing immediate state).
    func reloadPendingMediaIDs(refreshingQuery: Bool = true) {
        pendingMediaReloadTask?.cancel()
        pendingMediaReloadTask = nil
        let nextIDs = PendingMediaQueue.pendingItemIDs(
            for: store.rootDirectory,
            queue: pendingMediaQueueProvider(store.rootDirectory)
        )
        if nextIDs != pendingMediaItemIDs {
            pendingMediaItemIDs = nextIDs
            if refreshingQuery { refreshQuery() }
        }
    }

    /// Re-reads active `PendingMediaQueue` placeholder IDs off `@MainActor` so UI renders and
    /// scans never block on `pending-media.json`.
    func reloadPendingMediaIDsAsync(refreshingQuery: Bool = true) {
        pendingMediaReloadTask?.cancel()
        let rootDirectory = store.rootDirectory
        let provider = pendingMediaQueueProvider
        let targetSession = sessionID
        pendingMediaReloadTask = Task { [weak self] in
            let nextIDs = await Task.detached(priority: .utility) {
                PendingMediaQueue.pendingItemIDs(for: rootDirectory, queue: provider(rootDirectory))
            }.value
            guard !Task.isCancelled, let self, self.sessionID == targetSession else { return }
            if nextIDs != self.pendingMediaItemIDs {
                self.pendingMediaItemIDs = nextIDs
                if refreshingQuery { self.refreshQuery() }
            }
        }
    }

    /// Reads the store again, keeping whatever of the selection still exists.
    func reload() {
        session.requestReload()
    }

    /// Opens the history on another reading of the store, as of another folder, clearing
    /// undo and selection state. It shows what that session reads once its owner starts it.
    func open(_ session: StoreSession) {
        withBatchedQueryRefresh {
            discardSearchDraft()
            pendingMediaReloadTask?.cancel()
            pendingMediaReloadTask = nil
            nearDuplicateCacheKey = nil
            nearDuplicateIndex = [:]
            self.session = session
            mutationWorker = HistoryMutationWorker(store: session.store)
            userMutationTask?.cancel()
            userMutationTask = nil
            mutationRevision = 0
            isMutating = false
            resumeSettledRevisionWaiters()
            activeSheet = nil
            pendingRevealItemID = nil
            revealedItemID = nil
            inspectorScrollTarget = nil
            pendingMediaSeek = nil
            isInspecting = false
            enrichmentGeneration = 0
            queryOutput = .empty
            contents.setStore(session.store)
            undoStack.clear()
            selectionState.clear()
            if isReviewing { isReviewing = false }
            if section != .all { section = .all }
            if !searchText.isEmpty { searchText = "" }
            if !visualFilter.isEmpty { visualFilter = VisualFilter() }
            if !entityFilter.isEmpty { entityFilter = EntityFilter() }
            if !rediscoverEntries.isEmpty { rediscoverEntries = [] }
            thumbnails.clearCache()

            let emptySnapshot = StoreSnapshot(
                reactions: catalog.reactions + catalog.externalReactions,
                groups: catalog.groups,
                items: []
            )
            apply(emptySnapshot, index: .empty)
        }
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
        catalog.applyCounts(contents.index.countsByReaction)
        let itemsByID = contents.index.itemsByID
        selectionState.retain { itemsByID[$0] != nil }
        refreshQuery()
    }

    // MARK: - Sections and search

    func items(in section: HistorySection) -> [Item] {
        contents.index.items(in: section, groups: catalog.groups, pendingMediaItemIDs: pendingMediaItemIDs)
    }

    static func withoutFiledRecords(_ items: [Item], isRecord: (Item) -> Bool) -> [Item] {
        ExternalReaction.withoutFiledRecords(items, isRecord: isRecord)
    }

    func count(in section: HistorySection) -> Int {
        if case .smartSearch(let id) = section {
            return queryOutput.smartSearchCounts[id] ?? 0
        }
        if case .rediscover = section {
            return rediscoverEntries.count
        }
        return contents.index.count(in: section, groups: catalog.groups, pendingMediaItemIDs: pendingMediaItemIDs)
    }

    /// The items the window shows, in the order it shows them: those of the section
    /// that match the search. In the grid they are newest first, or gathered by origin
    /// when grouped by one; in the list they are in the list's order. The selection,
    /// the keys and a review all go by this order.
    var visibleItems: [Item] { queryOutput.items }
    /// Do not build a list from the old grid order, or an empty grid from
    /// list results. Switch once the worker has produced the new layout.
    var displayedLayout: HistoryLayout { queryOutput.layout }
    var displayedGrouping: HistoryGrouping { queryOutput.grouping }
    var visibleItemIDs: [Item.ID] { queryOutput.ids }

    /// The saves the cell of an item stands for, when it stands for more than the item:
    /// every save of the item's subject among those the section and the search give.
    func stack(of item: Item) -> SubjectStack? {
        queryOutput.stacksByCoverID[item.id]
    }

    /// Every item the cells of some items stand for, in the cells' order: of a cell
    /// that is a stack every file of it, and of any other the item itself.
    func stackedItems(of items: [Item]) -> [Item] {
        let stacks = queryOutput.stacksByCoverID
        guard !stacks.isEmpty else { return items }
        var seen: Set<Item.ID> = []
        return items.flatMap { stacks[$0.id]?.items ?? [$0] }.filter { seen.insert($0.id).inserted }
    }
    var visibleIndexByID: [Item.ID: Int] { queryOutput.indexByID }
    var hasVisibleProducts: Bool { queryOutput.hasProducts }
    var isOrderedByRelevance: Bool { queryOutput.isOrderedByRelevance }
    var hasActiveVisualFilter: Bool {
        features.isVisualIntelligenceAvailable && !visualFilter.isEmpty
    }
    var hasActiveEntityFilter: Bool {
        features.isEntityExtractionAvailable && !entityFilter.isEmpty
    }
    var allProductItems: [Item] {
        contents.index.items.filter(\.isProduct)
    }

    /// Whether `item` is a durable offline Markdown link snapshot.
    func isOfflineSnapshot(_ item: Item) -> Bool {
        item.provenance.method == .offlineSnapshot
    }

    /// Returns an existing offline Markdown snapshot in the same reaction folder as `item`, if any.
    func offlineSnapshot(for item: Item) -> Item? {
        contents.index.offlineSnapshot(for: item)
    }

    /// Saves a durable offline Markdown snapshot beside `item` inside its reaction folder.
    @discardableResult
    func saveOfflineSnapshot(
        of item: Item,
        sessionID expectedSessionID: UUID? = nil
    ) async throws -> LinkSnapshotResult {
        try await runSerializedMutation(sessionID: expectedSessionID) {
            guard !self.isMutating else { throw MutationInProgress() }
            guard let reaction = self.reaction(of: item)
                ?? self.store.reactions().first(where: { $0.id == item.reactionIdentifier })
            else {
                throw ItemStore.StoreError.unknownReaction(item.reactionIdentifier)
            }
            try self.beginMutation()
            let activeStore = self.store
            let snapshotter = self.linkSnapshotting
            let enrichmentReader = self.enrichment
            let currentSession = self.sessionID
            defer { self.endMutation(of: currentSession) }
            let result = try await Task.detached(priority: .userInitiated) {
                try await snapshotter.saveOfflineSnapshot(
                    of: item,
                    reaction: reaction,
                    in: activeStore,
                    enrichment: enrichmentReader
                )
            }.value
            if self.sessionID == currentSession, !result.alreadyExisted {
                self.reload()
            }
            return result
        }
    }

    func smartSearch(id: UUID) -> SavedSmartSearch? {
        savedSmartSearches.first { $0.id == id }
    }

    func saveSmartSearch(_ search: SavedSmartSearch) {
        let clean = search.sanitized()
        if let existingIndex = savedSmartSearches.firstIndex(where: { $0.id == clean.id }) {
            savedSmartSearches[existingIndex] = clean
        } else {
            savedSmartSearches.append(clean)
        }
        persistSmartSearches()
        refreshQuery()
    }

    func deleteSmartSearch(id: UUID) {
        guard savedSmartSearches.contains(where: { $0.id == id }) else { return }
        savedSmartSearches.removeAll { $0.id == id }
        persistSmartSearches()
        if section == .smartSearch(id) {
            section = .all
        } else {
            refreshQuery()
        }
    }

    func beginNewSmartSearch(fromCurrentState: Bool = false) {
        let draft: SavedSmartSearch
        if fromCurrentState {
            var reactionID: ReactionID?
            var kind: ItemKind?
            var site: String?
            var productsOnly = false
            switch section {
            case .all, .incomplete, .group, .smartSearch, .rediscover: break
            case .products: productsOnly = true
            case .reaction(let id): reactionID = id
            case .kind(let itemKind): kind = itemKind
            case .site(let host): site = host
            }
            let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let activeVisualFilter = hasActiveVisualFilter ? visualFilter : nil
            let activeEntityFilter = hasActiveEntityFilter ? entityFilter : nil
            let suggestedName: String
            if !trimmedSearch.isEmpty {
                suggestedName = String(trimmedSearch.prefix(40))
            } else if let entityVal = activeEntityFilter?.value {
                suggestedName = String(entityVal.prefix(40))
            } else if let entityKind = activeEntityFilter?.kind {
                suggestedName = "\(entityKind.title) Items"
            } else if let scene = activeVisualFilter?.sceneLabel {
                suggestedName = scene.capitalized
            } else if let aspect = activeVisualFilter?.aspectRatio {
                suggestedName = "\(aspect.title) Images"
            } else if let hex = activeVisualFilter?.targetColorHex {
                suggestedName = "Color \(hex)"
            } else if let site {
                suggestedName = site
            } else if let kind {
                suggestedName = kind.title
            } else if productsOnly {
                suggestedName = "Products"
            } else {
                suggestedName = "Saved Search"
            }
            draft = SavedSmartSearch(
                name: suggestedName,
                symbolName: kind?.symbolName ?? (activeVisualFilter != nil ? "photo" : (productsOnly ? "bag" : SavedSmartSearch.defaultSymbolName)),
                searchText: trimmedSearch,
                ranking: searchRanking,
                reactionIdentifier: reactionID,
                kind: kind,
                site: site,
                productsOnly: productsOnly,
                visualFilter: activeVisualFilter,
                entityFilter: activeEntityFilter
            )
        } else {
            draft = SavedSmartSearch(name: "")
        }
        activeSheet = .smartSearch(SmartSearchEditRequest(existingID: nil, initialDraft: draft))
    }

    func beginEditSmartSearch(_ search: SavedSmartSearch) {
        activeSheet = .smartSearch(SmartSearchEditRequest(existingID: search.id, initialDraft: search))
    }

    private func persistSmartSearches() {
        let snapshot = savedSmartSearches
        settings?.mutateLoggingFailure { $0.savedSmartSearches = snapshot }
    }

    /// Match reasons and centered snippets for a visible item under the active search query.
    func searchMatch(for itemID: Item.ID) -> SearchMatchDetail? {
        queryOutput.matchesByID[itemID]
    }

    /// Whether the item's file is currently cloud-evicted (`SF_DATALESS`) in the latest snapshot.
    func isDataless(_ item: Item) -> Bool {
        contents.isDataless(item)
    }

    /// The item currently displayed by the Inspector panel.
    var inspectedItem: Item? {
        isReviewing ? (reviewedFile ?? reviewedItem) : selectedItems.first
    }

    /// Updates search ordering without overwriting the person's saved List column sort.
    func chooseSearchRanking(_ ranking: QueryRanking) {
        listSortOverridesRelevance = false
        if searchRanking == ranking {
            refreshQuery()
        } else {
            searchRanking = ranking
        }
    }

    var hasActiveSearchWords: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var queryInput: HistoryQuery.Input {
        HistoryQuery.Input(
            sessionID: sessionID, generation: contents.generation, index: contents.index, store: store,
            fileSizes: contents.fileSizes, reactions: contents.reactions + catalog.externalReactions, groups: catalog.groups,
            savedSmartSearches: features.isSmartSearchesAvailable ? savedSmartSearches : [],
            rediscoverItemIDs: rediscoverEntries.map(\.itemID),
            pendingMediaItemIDs: pendingMediaItemIDs,
            section: section, searchText: searchText, visualFilter: hasActiveVisualFilter ? visualFilter : nil,
            entityFilter: hasActiveEntityFilter ? entityFilter : nil,
            searchRanking: searchRanking, layout: layout,
            grouping: grouping, sort: sort, listSortOverridesRelevance: listSortOverridesRelevance,
            enrichmentGeneration: enrichmentGeneration,
            now: currentDate(), calendar: calendar
        )
    }

    func withBatchedQueryRefresh(_ changes: () -> Void) {
        queryRefreshDepth += 1
        changes()
        queryRefreshDepth -= 1
        if queryRefreshDepth == 0 && needsQueryRefreshAfterBatch {
            needsQueryRefreshAfterBatch = false
            refreshQuery()
        }
    }

    func refreshQuery() {
        if queryRefreshDepth > 0 {
            needsQueryRefreshAfterBatch = true
            return
        }
        isQueryPending = true
        queryRevision &+= 1
        let revision = queryRevision
        let worker = queryWorker
        queryTask?.cancel()
        queryTask = Task { [weak self] in
            guard !Task.isCancelled, let input = self?.queryInput else { return }
            guard let result = await worker.evaluate(input),
                  let self, !Task.isCancelled, self.sessionID == input.sessionID, self.queryRevision == revision
            else { return }
            self.queryOutput = result
            self.isQueryPending = false
            if let pendingReveal = self.pendingRevealItemID {
                self.pendingRevealItemID = nil
                self.applyRevealSelection(for: pendingReveal, in: result)
            } else if self.isReviewing, self.selection.isEmpty {
                self.selectReviewedItem()
            }
        }
    }

    func waitForQuery() async {
        while true {
            let revision = queryRevision
            await queryTask?.value
            if revision == queryRevision { return }
        }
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
        if layout == .list, isOrderedByRelevance {
            withBatchedQueryRefresh {
                listSortOverridesRelevance = false
                searchRanking = .newestFirst
                if column == .date {
                    sort = .newestFirst
                } else {
                    sort = sort.choosing(column)
                }
            }
            return
        }
        sort = sort.choosing(column)
    }

    /// Everything a search looks through for an item.
    func searchableText(of item: Item) -> String {
        contents.index.searchableTextByID[item.id] ?? HistoryIndex.searchableText(of: item)
    }

    /// The visible items under the headings of the grouping, in the order shown.
    var visibleGroups: [HistoryGroup] { queryOutput.groups }

    // MARK: - Selection

    /// The selected items, in the order the window shows them.
    var selectedItems: [Item] {
        guard !selection.isEmpty else { return [] }
        let result = queryOutput
        return selection.compactMap { result.indexByID[$0] }.sorted().map { result.items[$0] }
    }

    /// Selects an item as a click does: alone; added or removed with Command; or the
    /// run from the anchor to it with Shift.
    func select(_ identifier: Item.ID, toggling: Bool = false, extending: Bool = false) {
        if !isApplyingProgrammaticReveal { pendingRevealItemID = nil }
        selectionState.select(identifier, in: visibleItemIDs, indexByID: visibleIndexByID, toggling: toggling, extending: extending)
    }

    func selectAll() {
        selectionState.selectAll(in: visibleItemIDs)
    }

    /// Moves the selection by `offset` places in the order shown, as an arrow key does:
    /// one place for Left and Right, a row for Up and Down, stopping at either end. With
    /// `extending`, the run from the anchor grows or shrinks instead. Returns the item
    /// moved to.
    @discardableResult
    func moveSelection(by offset: Int, extending: Bool = false) -> Item.ID? {
        // A review shows one item, so nothing is added to the selection during one.
        selectionState.move(by: offset, in: visibleItemIDs, indexByID: visibleIndexByID, extending: extending && !isReviewing)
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
            return selectionState.move(by: direction, in: visibleItemIDs, indexByID: visibleIndexByID, extending: extending)
        }
        let result = queryOutput
        return selectionState.moveVertically(
            direction, columns: max(columnCount, 1), ranges: result.groupRanges,
            order: result.ids, indexByID: result.indexByID, extending: extending
        )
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

    /// Cached file URL resolution using the scan's frozen mounted-root snapshot (zero `root-bindings.json` reads).
    func fileURL(of item: Item) -> URL {
        contents.fileURL(of: item)
    }

    /// Cached root capabilities using the scan's frozen mounted-root snapshot.
    func capabilities(for itemID: ItemID) -> RootCapabilities {
        contents.capabilities(for: itemID)
    }

    /// Whether `item` resides in a root whose capabilities permit destructive mutations (Trash/Move).
    func canDelete(_ item: Item) -> Bool {
        contents.capabilities(for: item.id).allowsDestructiveMutation
    }

    /// Items eligible for a default Move to Trash action on `items`:
    /// - Never includes items in read-only mounted `library` roots.
    /// - Pure writable ULB capture stacks remove all saves in the stack together.
    /// `SubjectStack` is strictly visual: default Delete targets only the selected save's
    /// writable files (`stack.coverSave`), never silently sweeping other saves in other
    /// reactions, read-only mounted library items, or hand-placed sibling files.
    func removableItems(for items: [Item]) -> [Item] {
        let stacks = queryOutput.stacksByCoverID
        var seen: Set<Item.ID> = []
        var result: [Item] = []
        for item in items {
            let candidates: [Item]
            if let stack = stacks[item.id] {
                candidates = stack.coverSave.filter { canDelete($0) }
            } else {
                candidates = canDelete(item) ? [item] : []
            }
            for candidate in candidates where seen.insert(candidate.id).inserted {
                result.append(candidate)
            }
        }
        return result
    }

    /// Moves writable items to the Trash. Pure ULB capture stacks take every save they stand for;
    /// mixed stacks containing read-only library or hand-placed files target only the selected
    /// save's writable items.
    func remove(_ items: [Item]) async throws {
        let targets = removableItems(for: items)
        if targets.isEmpty, let readOnly = items.first(where: { !canDelete($0) }) {
            throw RootOperationError.readOnlyRoot(
                bindingID: ItemLocator(itemID: readOnly.id)?.bindingID,
                operation: "trash items"
            )
        }
        try await performMutation(targets.map { .trash($0) })
    }

    func remove(_ item: Item) async throws { try await remove([item]) }

    /// Moves items to a reaction. The cell of a stack takes the save it shows, with
    /// every file of that save: the subject's other saves stay under their reactions.
    /// Records of external reactions and read-only library items are copied rather than moved.
    func move(_ items: [Item], to reactionIdentifier: ReactionID) async throws {
        let copiesRecords = catalog.reaction(reactionIdentifier)?.isExternal != true
        let stacks = queryOutput.stacksByCoverID
        var seen: Set<Item.ID> = []
        let moved = items.flatMap { stacks[$0.id]?.coverSave ?? [$0] }.filter { seen.insert($0.id).inserted }
        let operations: [HistoryMutationWorker.Operation] = moved.compactMap { item in
            let isReadOnly = !canDelete(item)
            guard isReadOnly || item.reactionIdentifier != reactionIdentifier else { return nil }
            return (isReadOnly || (copiesRecords && isRecord(item)))
                ? .copy(item, reactionIdentifier)
                : .move(item, reactionIdentifier)
        }
        try await performMutation(operations)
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
        pendingDiscordSend = DiscordSendRequest(sessionID: sessionID, store: store, content: .items(items))
    }

    @discardableResult
    func beginDiscordSendForReviewedFile() -> Bool {
        guard webhooks != nil, let file = reviewedFile ?? reviewedItem else { return false }
        beginDiscordSend(for: [file])
        return true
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
        pendingDiscordSend = DiscordSendRequest(sessionID: sessionID, store: store, content: .digest(digest, heading: heading))
    }

    func undo() async throws {
        try await reverseMutation(undo: true)
    }

    func redo() async throws {
        try await reverseMutation(undo: false)
    }

    private func reverseMutation(undo: Bool) async throws {
        guard !isMutating else { throw MutationInProgress() }
        guard let change = undo ? undoStack.popUndo() : undoStack.popRedo() else { return }
        let steps = change.reversalSteps
        try await performMutation(steps.map(\.operation), skippingMissing: true) { result in
            if result.hasIrreversibleRemoval { self.undoStack.clear() }
            if let reverse = Change.combining(result.inverses) {
                if undo { self.undoStack.pushRedo(reverse) } else { self.undoStack.pushUndo(reverse) }
            }
            if let remaining = Change.combining(steps.dropFirst(result.completedCount).map(\.original).reversed()) {
                if undo { self.undoStack.pushUndo(remaining) } else { self.undoStack.pushRedo(remaining) }
            }
        }
    }

    func enqueueUserMutation(_ change: @escaping @MainActor () async throws -> Void) {
        let sessionID = self.sessionID
        let previous = userMutationTask
        userMutationTask = Task {
            await previous?.value
            guard !Task.isCancelled, self.sessionID == sessionID else { return }
            do {
                try await change()
            } catch {
                desktop.presentError(error)
            }
            if self.sessionID == sessionID { desktop.reloadQuickLook() }
        }
    }

    func waitForUserMutation() async {
        await userMutationTask?.value
    }

    private struct MutationInProgress: LocalizedError {
        var errorDescription: String? { "Wait for the current History change to finish." }
    }

    private func performMutation(
        _ operations: [HistoryMutationWorker.Operation],
        skippingMissing: Bool = false,
        record: ((HistoryMutationWorker.Result) -> Void)? = nil
    ) async throws {
        guard !operations.isEmpty else { return }
        try beginMutation()
        let sessionID = self.sessionID
        let originalSection = section
        let order = visibleItemIDs
        defer {
            if self.sessionID == sessionID {
                endMutation(of: sessionID)
                reload()
            }
        }

        let result = await mutationWorker.run(operations, skippingMissing: skippingMissing)
        guard self.sessionID == sessionID else { return }
        if !result.trashedItemUUIDs.isEmpty {
            let activeStore = self.store
            receiptLogProvider(activeStore.rootDirectory)?.scrub(
                itemUUIDs: Set(result.trashedItemUUIDs),
                storeID: activeStore.identity,
                sessionKey: NativeMessagingHost.storePath(of: activeStore.rootDirectory)
            )
        }
        applyOptimisticMutation(
            removedIDs: result.removedIDs, addedItems: result.addedItems,
            addedFileSizes: result.fileSizes, addedModificationDates: result.modificationDates
        )
        if let record {
            record(result)
        } else {
            if result.hasIrreversibleRemoval { undoStack.clear() }
            undoStack.record(Change.combining(result.inverses))
        }

        await waitForQuery()
        guard self.sessionID == sessionID else { return }
        if originalSection == section {
            let current = visibleItemIDs
            if !selectionState.selectShown(among: result.addedItems.map(\.id), in: current),
               !selectionState.selectShown(among: result.copiedIDs, in: current) {
                selectionState.selectNeighbour(of: Array(result.removedIDs), in: order, remaining: Set(current))
            }
        }
        if let error = result.error { throw error }
    }

    // MARK: - Review

    /// Whether the window shows the items one at a time, large, to be gone through:
    /// kept, moved to another reaction or removed, each with one key.
    private(set) var isReviewing = false

    /// The item a review shows: the first selected of those shown, else the first shown.
    var reviewedItem: Item? {
        selectedItems.first ?? visibleItems.first
    }

    /// Which file of the reviewed stack the review shows, counted from 0, and the cell
    /// it was counted in: another cell starts again at its first file.
    private var reviewedFilePlace: (cover: Item.ID, index: Int)?

    /// The files the reviewed cell stands for: of a stack every one, else the item itself.
    var reviewedFiles: [Item] {
        guard let item = reviewedItem else { return [] }
        return stack(of: item)?.items ?? [item]
    }

    /// The file a review shows: the reviewed item, or the file of its stack stepped to.
    var reviewedFile: Item? {
        guard let item = reviewedItem else { return nil }
        let files = reviewedFiles
        guard let place = reviewedFilePlace, place.cover == item.id, files.indices.contains(place.index) else { return item }
        return files[place.index]
    }

    /// The shown file's place among the reviewed stack's files, counted from 1, and how
    /// many there are. Nil for an item that is no stack.
    var reviewedFilePosition: (place: Int, count: Int)? {
        guard let shown = reviewedFile else { return nil }
        let files = reviewedFiles
        guard files.count > 1, let index = files.firstIndex(where: { $0.id == shown.id }) else { return nil }
        return (index + 1, files.count)
    }

    /// Shows the file after the shown one (`offset` 1) or before it (-1) in the reviewed
    /// stack, stopping at either end. Returns false for an item that is no stack.
    @discardableResult
    func reviewFile(by offset: Int) -> Bool {
        guard let item = reviewedItem, let position = reviewedFilePosition else { return false }
        let index = min(max(position.place - 1 + offset, 0), position.count - 1)
        reviewedFilePlace = (item.id, index)
        return true
    }

    /// Builds an O(1) lookup map of live near-duplicate peers from raw semantic clusters.
    private nonisolated static func buildNearDuplicateIndex(
        from clusters: [[ItemID]],
        validIDs: Set<ItemID>
    ) -> [ItemID: [ItemID]] {
        var result: [ItemID: [ItemID]] = [:]
        for cluster in clusters {
            let live = cluster.filter { validIDs.contains($0) }
            guard live.count > 1 else { continue }
            for member in live {
                var peers = result[member] ?? []
                for other in live where other != member && !peers.contains(other) {
                    peers.append(other)
                }
                if !peers.isEmpty { result[member] = peers }
            }
        }
        return result
    }

    /// Looks up precomputed near duplicates that still belong to the current store, caching the
    /// per-snapshot cluster index so repeated checks during Review or menus are O(1).
    func nearDuplicateItemIDs(for itemID: ItemID, maximumDistance: Int = 6) -> [ItemID] {
        guard features.isSemanticSearchAvailable else { return [] }
        let itemsByID = index.itemsByID
        guard itemsByID[itemID] != nil else { return [] }
        let cacheKey = NearDuplicateCacheKey(
            sessionID: sessionID,
            storeGeneration: storeGeneration,
            enrichmentGeneration: enrichmentGeneration,
            maximumDistance: maximumDistance
        )
        if nearDuplicateCacheKey != cacheKey {
            let clusters = semantic.nearDuplicateClusters(maximumDistance: maximumDistance)
            nearDuplicateIndex = Self.buildNearDuplicateIndex(from: clusters, validIDs: Set(itemsByID.keys))
            nearDuplicateCacheKey = cacheKey
        }
        return nearDuplicateIndex[itemID] ?? []
    }

    /// Batched payload loaded in a single off-main detached task for `ItemInspectorView`.
    struct InspectorPayload: Sendable {
        let enrichment: ItemEnrichmentDetail
        let visualMetadata: VisualMetadata?
        let entitySummary: ItemEntitySummary
        let priceHistory: ProductPriceHistory?
        let related: [ResolvedRelatedItem]
        let nearDuplicateCount: Int
        let inertWebExtraction: InertWebExtraction?
    }

    /// Loads all inspector metadata, extracted texts, visual details, entities, price history,
    /// related items, near-duplicate counts, and inert web extraction in one detached task.
    func loadInspectorPayload(for item: Item) async -> InspectorPayload? {
        let targetSession = sessionID
        let targetStoreGeneration = storeGeneration
        let targetEnrichmentGeneration = enrichmentGeneration
        let itemID = item.id
        let isSemanticAvailable = features.isSemanticSearchAvailable
        let isVisualAvailable = features.isVisualIntelligenceAvailable
        let isEntityAvailable = features.isEntityExtractionAvailable
        let reader = enrichment
        let scorer = semantic
        let provider = entities
        let isProduct = item.isProduct
        let validItemIDs = Set(index.itemsByID.keys)
        let cacheKey = NearDuplicateCacheKey(
            sessionID: targetSession,
            storeGeneration: targetStoreGeneration,
            enrichmentGeneration: targetEnrichmentGeneration,
            maximumDistance: 6
        )
        let cachedNearDuplicates: [ItemID: [ItemID]]? = (nearDuplicateCacheKey == cacheKey) ? nearDuplicateIndex : nil
        let inertTargetURL: URL? = (PreviewSafety.isExcludedFromSystemPreview(item: item) && !isDataless(item))
            ? fileURL(of: item)
            : nil

        let raw = await Task.detached(priority: .userInitiated) {
            let ocr = reader.ocrText(for: itemID)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let link = reader.linkText(for: itemID)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let transcript = reader.transcriptText(for: itemID)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cues = reader.transcriptCues(for: itemID)
            let coverage = reader.coverage(for: itemID)
            let detail = ItemEnrichmentDetail(
                ocrText: ocr?.isEmpty == false ? ocr : nil,
                linkText: link?.isEmpty == false ? link : nil,
                transcriptText: transcript?.isEmpty == false ? transcript : nil,
                transcriptCues: cues,
                coverage: coverage
            )
            let visual = isVisualAvailable ? scorer.visualMetadata(for: itemID) : nil
            let entitySummary = isEntityAvailable ? provider.entitySummary(for: itemID) : .empty
            let priceHistory = (isEntityAvailable && isProduct) ? provider.priceHistory(for: item) : nil
            let relatedMatches = isSemanticAvailable ? scorer.relatedItems(to: itemID, limit: 10) : []
            let computedDuplicates: [ItemID: [ItemID]]?
            if isSemanticAvailable, cachedNearDuplicates == nil {
                let clusters = scorer.nearDuplicateClusters(maximumDistance: 6)
                computedDuplicates = Self.buildNearDuplicateIndex(from: clusters, validIDs: validItemIDs)
            } else {
                computedDuplicates = nil
            }
            let inertWeb = inertTargetURL.flatMap { InertWebArchiveExtractor.extract(from: $0) }
            return (detail, visual, entitySummary, priceHistory, relatedMatches, computedDuplicates, inertWeb)
        }.value

        guard !Task.isCancelled, sessionID == targetSession else { return nil }
        let effectiveDuplicates: [ItemID: [ItemID]]
        if let computed = raw.5 {
            if storeGeneration == targetStoreGeneration && enrichmentGeneration == targetEnrichmentGeneration {
                nearDuplicateIndex = computed
                nearDuplicateCacheKey = cacheKey
            }
            effectiveDuplicates = computed
        } else {
            effectiveDuplicates = cachedNearDuplicates ?? [:]
        }
        return InspectorPayload(
            enrichment: raw.0,
            visualMetadata: raw.1,
            entitySummary: raw.2,
            priceHistory: raw.3,
            related: resolveRelatedMatches(raw.4, excluding: itemID),
            nearDuplicateCount: effectiveDuplicates[itemID]?.count ?? 0,
            inertWebExtraction: raw.6
        )
    }

    /// Resolves related items off the main actor so SQLite/vector scoring never blocks UI updates.
    func loadRelatedItems(for itemID: ItemID, limit: Int = 12) async -> [ResolvedRelatedItem] {
        guard features.isSemanticSearchAvailable, limit > 0 else { return [] }
        let scorer = semantic
        let targetSession = sessionID
        let matches = await Task.detached(priority: .userInitiated) {
            scorer.relatedItems(to: itemID, limit: limit)
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return [] }
        return resolveRelatedMatches(matches, excluding: itemID)
    }

    private func resolveRelatedMatches(_ matches: [RelatedItemMatch], excluding anchorID: ItemID) -> [ResolvedRelatedItem] {
        let itemsByID = index.itemsByID
        var seen: Set<ItemID> = [anchorID]
        var resolved: [ResolvedRelatedItem] = []
        resolved.reserveCapacity(matches.count)
        for match in matches {
            guard seen.insert(match.itemID).inserted, let item = itemsByID[match.itemID] else { continue }
            resolved.append(ResolvedRelatedItem(item: item, score: match.score, reason: match.reason))
        }
        return resolved
    }

    /// Loads OCR, extracted link text, and timestamped transcript cues for an item off the main actor.
    func loadEnrichment(for itemID: ItemID) async -> ItemEnrichmentDetail {
        let reader = enrichment
        let targetSession = sessionID
        let detail = await Task.detached(priority: .userInitiated) {
            let ocr = reader.ocrText(for: itemID)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let link = reader.linkText(for: itemID)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let transcript = reader.transcriptText(for: itemID)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cues = reader.transcriptCues(for: itemID)
            let coverage = reader.coverage(for: itemID)
            return ItemEnrichmentDetail(
                ocrText: ocr?.isEmpty == false ? ocr : nil,
                linkText: link?.isEmpty == false ? link : nil,
                transcriptText: transcript?.isEmpty == false ? transcript : nil,
                transcriptCues: cues,
                coverage: coverage
            )
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return .empty }
        return detail
    }

    /// Jumps to a timestamped cue: opens timestamped YouTube URLs or seeks local media inside Review.
    func seekMedia(item: Item, to seconds: Double) {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        switch item.payload {
        case .link(let url):
            if let jumpURL = YouTubeURL.timestampURL(for: url, seconds: clamped) {
                desktop.openURL(jumpURL)
            } else {
                desktop.openURL(url)
            }
        case .file(let fileName) where AudioFormat.isTranscribableMedia(fileName: fileName):
            pendingMediaSeek = MediaSeekRequest(itemID: item.id, seconds: clamped)
            if !isReviewing {
                beginReview(at: item)
            } else if reviewedItem?.id != item.id {
                select(item.id)
            }
        case .file, .image, .text:
            break
        }
    }

    /// Loads derived visual metadata (dimensions, OKLab swatches, Vision scene labels) off the main actor.
    func loadVisualMetadata(for itemID: ItemID) async -> VisualMetadata? {
        guard features.isVisualIntelligenceAvailable else { return nil }
        let scorer = semantic
        let targetSession = sessionID
        let metadata = await Task.detached(priority: .userInitiated) {
            scorer.visualMetadata(for: itemID)
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return nil }
        return metadata
    }

    /// Loads frequent Vision scene labels in the current store off the main actor.
    func loadAvailableSceneLabels(limit: Int = 24) async -> [(label: String, count: Int)] {
        guard features.isVisualIntelligenceAvailable, limit > 0 else { return [] }
        let scorer = semantic
        let targetSession = sessionID
        let labels = await Task.detached(priority: .userInitiated) {
            scorer.availableSceneLabels(limit: limit)
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return [] }
        return labels
    }

    /// Loads extracted structured entities and PDF bibliographic metadata off the main actor.
    func loadEntitySummary(for itemID: ItemID) async -> ItemEntitySummary {
        guard features.isEntityExtractionAvailable else { return .empty }
        let provider = entities
        let targetSession = sessionID
        let summary = await Task.detached(priority: .userInitiated) {
            provider.entitySummary(for: itemID)
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return .empty }
        return summary
    }

    /// Loads durable manual price history for a single product item off the main actor.
    func loadPriceHistory(for item: Item) async -> ProductPriceHistory? {
        guard features.isEntityExtractionAvailable, item.isProduct else { return nil }
        let provider = entities
        let targetSession = sessionID
        let history = await Task.detached(priority: .userInitiated) {
            provider.priceHistory(for: item)
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return nil }
        return history
    }

    /// Loads durable manual price histories for a batch of product items off the main actor.
    func loadPriceHistories(for items: [Item]) async -> [ItemID: ProductPriceHistory] {
        guard features.isEntityExtractionAvailable, !items.isEmpty else { return [:] }
        let provider = entities
        let targetSession = sessionID
        let histories = await Task.detached(priority: .userInitiated) {
            provider.priceHistories(for: items)
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return [:] }
        return histories
    }

    /// Runs an explicit, user-triggered product price refresh batch over `SafeWebFetcher`.
    func refreshProductPrices(
        for items: [Item],
        onProgress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
    ) async throws -> PriceRefreshSummary {
        guard features.isEntityExtractionAvailable else {
            throw ProCapabilityError.unconfigured
        }
        let provider = entities
        let targetSession = sessionID
        let summary = try await provider.refreshPrices(for: items, onProgress: onProgress)
        if sessionID == targetSession {
            enrichmentGeneration &+= 1
        }
        return summary
    }

    /// Toggles filtering the History window by a specific extracted entity facet.
    func filterByEntity(_ entity: ExtractedEntity) {
        guard features.isEntityExtractionAvailable else { return }
        if entityFilter.kind == entity.kind,
           entityFilter.value?.caseInsensitiveCompare(entity.value) == .orderedSame
        {
            entityFilter = EntityFilter()
        } else {
            entityFilter = EntityFilter(kind: entity.kind, value: entity.value)
        }
    }

    /// Opens the side-by-side Product Comparison Workbench sheet.
    func beginProductComparison(initialReactionID: ReactionID? = nil) {
        guard features.isEntityExtractionAvailable else { return }
        activeSheet = .productComparison(
            ProductComparisonRequest(sessionID: sessionID, initialReactionID: initialReactionID)
        )
    }

    // MARK: - What a private build adds

    /// Returns the human-readable Rediscover resurfacing reason for `itemID`, when active.
    func rediscoverReason(for itemID: Item.ID) -> String? {
        rediscoverEntries.first(where: { $0.itemID == itemID })?.reason
    }

    func beginReview(
        rediscovering entries: [RediscoverEntry],
        whileAvailable isAvailable: @escaping @MainActor @Sendable () -> Bool
    ) {
        withBatchedQueryRefresh {
            isRediscoverAvailable = isAvailable
            rediscoverEntries = entries
            section = .rediscover
            selection = []
            refreshQuery()
            beginReview()
        }
    }

    /// The commands a private build adds at `placement` that are available now.
    func commands(at placement: HistoryCommand.Placement) -> [HistoryCommand] {
        additions.commands.filter { command in command.placement == placement && features.allows { command.isAvailable(self) } }
    }

    /// The available command that Command with `key` performs in the window.
    func command(forKeyEquivalent key: Character) -> HistoryCommand? {
        additions.commands.first { command in command.keyEquivalent == key && features.allows { command.isAvailable(self) } }
    }

    func present(_ sheet: HistorySheet) {
        activeSheet = .added(sheet)
    }

    /// Serialize folder edits with commands from History. A scan that began
    /// before the edit must not put the previous folders back on the button.
    func performStoreMutation<Value: Sendable>(
        sessionID expectedSessionID: UUID?,
        _ work: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        try await runSerializedMutation(sessionID: expectedSessionID) {
            try self.beginMutation()
            let currentSession = self.sessionID
            defer { self.endMutation(of: currentSession) }
            return try await work()
        }
    }

    func changeStore<Value: Sendable>(
        sessionID expectedSessionID: UUID?,
        _ work: @escaping @Sendable (ItemStore) async throws -> Value,
        reloadingWhere changed: @escaping @Sendable (Value) -> Bool
    ) async throws -> Value {
        try await performStoreMutation(sessionID: expectedSessionID) {
            let activeStore = self.store
            let currentSession = self.sessionID
            let value = try await Task.detached(priority: .userInitiated) {
                try await work(activeStore)
            }.value
            if self.sessionID == currentSession, changed(value) {
                self.reload()
            }
            return value
        }
    }

    func noteEnrichmentChanged() {
        enrichmentGeneration &+= 1
    }

    var storeSnapshot: StoreSnapshot {
        StoreSnapshot(
            reactions: contents.reactions + catalog.externalReactions,
            groups: catalog.groups,
            items: contents.items,
            fileSizes: contents.fileSizes,
            modificationDates: contents.modificationDates,
            datalessItems: contents.datalessItems,
            contentDigests: contents.index.contentDigestsByID,
            unreadableFolders: contents.unreadableFolders,
            rootCoverages: contents.rootCoverages,
            ambiguousItemIDs: contents.ambiguousItemIDs
        )
    }

    /// Selects and scrolls to an item anywhere in the current store, mapping stack members to
    /// their cover cell and routing unlisted external records to their site reaction folder.
    func revealItem(_ itemID: Item.ID) {
        guard let target = index.itemsByID[itemID] else { return }
        discardSearchDraft()
        let current = queryOutput
        if applyRevealSelection(for: itemID, in: current) {
            pendingRevealItemID = nil
            return
        }
        let isListedInAll = index.listedItems.contains { $0.id == itemID }
        let targetSection: HistorySection = isListedInAll ? .all : .reaction(target.reactionIdentifier)
        let needsSearchClear = !searchText.isEmpty
        let needsVisualFilterClear = !visualFilter.isEmpty
        let needsEntityFilterClear = !entityFilter.isEmpty
        let needsSectionChange = section != targetSection
        guard needsSearchClear || needsVisualFilterClear || needsEntityFilterClear || needsSectionChange else {
            pendingRevealItemID = nil
            return
        }
        withBatchedQueryRefresh {
            isApplyingProgrammaticReveal = true
            pendingRevealItemID = itemID
            if needsSearchClear { searchText = "" }
            if needsVisualFilterClear { visualFilter = VisualFilter() }
            if needsEntityFilterClear { entityFilter = EntityFilter() }
            if needsSectionChange { section = targetSection }
            isApplyingProgrammaticReveal = false
        }
    }

    @discardableResult
    private func applyRevealSelection(for itemID: Item.ID, in output: HistoryQuery.Output) -> Bool {
        let coverID: Item.ID
        if output.indexByID[itemID] != nil {
            coverID = itemID
        } else if let mappedCover = output.coverByMemberID[itemID], output.indexByID[mappedCover] != nil {
            coverID = mappedCover
        } else {
            return false
        }
        let wasProgrammatic = isApplyingProgrammaticReveal
        isApplyingProgrammaticReveal = true
        select(coverID)
        isApplyingProgrammaticReveal = wasProgrammatic
        if isReviewing, let stack = output.stacksByCoverID[coverID],
           let memberIndex = stack.items.firstIndex(where: { $0.id == itemID }) {
            reviewedFilePlace = (coverID, memberIndex)
        }
        revealedItemID = coverID
        return true
    }

    /// Opens the side-by-side near-duplicate comparison sheet for `item` and its cluster.
    @discardableResult
    func beginDuplicateComparison(for item: Item) -> Bool {
        let duplicateIDs = nearDuplicateItemIDs(for: item.id)
        guard !duplicateIDs.isEmpty else { return false }
        let clusterIDs = [item.id] + duplicateIDs
        pendingDuplicateComparison = DuplicateComparisonRequest(
            sessionID: sessionID,
            anchorID: item.id,
            clusterIDs: clusterIDs
        )
        return true
    }

    /// Runs a serialized mutation on the user mutation queue and awaits its completion/error.
    func runSerializedMutation<Value: Sendable>(
        sessionID expectedSessionID: UUID? = nil,
        _ work: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        let targetSession = expectedSessionID ?? sessionID
        let previous = userMutationTask
        let task = Task<Value, any Error> { @MainActor in
            await previous?.value
            try Task.checkCancellation()
            guard self.sessionID == targetSession else { throw CancellationError() }
            let value = try await work()
            if self.sessionID == targetSession { self.desktop.reloadQuickLook() }
            return value
        }
        userMutationTask = Task { _ = try? await task.value }
        return try await task.value
    }

    /// Keeps `keeperID` (plus any other non-trashed copies) and moves `trashIDs` to the Trash
    /// through the serialized user mutation queue (undoable via Command-Z).
    func keepDuplicateAndTrashOthers(
        keeping keeperID: Item.ID,
        trashing trashIDs: [Item.ID],
        sessionID expectedSessionID: UUID? = nil
    ) async throws {
        try await runSerializedMutation(sessionID: expectedSessionID) {
            let itemsByID = self.index.itemsByID
            guard itemsByID[keeperID] != nil else { return }
            let protectedIDs: Set<Item.ID> = [keeperID]
            var seen = protectedIDs
            let directTargets = trashIDs.compactMap { id -> Item? in
                guard seen.insert(id).inserted else { return nil }
                return itemsByID[id]
            }
            guard !directTargets.isEmpty else { return }
            let trashSet = Set(directTargets.map(\.id))
            let expanded = self.removableItems(for: directTargets).filter { item in
                item.id != keeperID && (trashSet.contains(item.id) || !self.isRecord(item))
            }
            var dedupedSeen: Set<Item.ID> = [keeperID]
            let finalTargets = expanded.filter { dedupedSeen.insert($0.id).inserted }
            guard !finalTargets.isEmpty else { return }
            try await self.performMutation(finalTargets.map { .trash($0) })
        }
    }

    /// Runs cluster-scoped copy-on-write storage sharing on the serialized mutation queue.
    func shareDuplicateStorage(
        of items: [Item],
        sessionID expectedSessionID: UUID? = nil
    ) async throws -> StorageSharingReport {
        try await changeStore(
            sessionID: expectedSessionID,
            { try $0.shareStorage(of: items) },
            reloadingWhere: { $0.sharedFileCount > 0 }
        )
    }

    /// The reviewed item's place among the items shown, counted from 1, and how many
    /// are shown.
    var reviewPosition: (place: Int, count: Int)? {
        let shown = visibleItems
        guard let item = reviewedItem, let index = visibleIndexByID[item.id] else { return nil }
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
    func moveReviewedItem(to reactionIdentifier: ReactionID) async throws {
        guard let item = reviewedItem else { return }
        selectReviewedItem()
        let count = visibleItems.count
        let sessionID = self.sessionID
        try await move([item], to: reactionIdentifier)
        guard self.sessionID == sessionID, isReviewing else { return }
        // An item still shown is still selected, so the review steps past it. One that
        // has left the items shown, as under the reaction it left, has already given
        // the selection to the item that followed.
        if visibleItems.count == count { moveSelection(by: 1) }
    }

    /// Moves the currently displayed reviewed file to the Trash (never silently sweeping
    /// other saves in a visual stack or bypassing read-only root protection).
    func removeReviewedItem() async throws {
        guard let target = reviewedFile ?? reviewedItem else { return }
        guard canDelete(target) else {
            throw RootOperationError.readOnlyRoot(
                bindingID: ItemLocator(itemID: target.id)?.bindingID,
                operation: "trash items"
            )
        }
        // When stepping through individual files of a stack in Review, remove only the displayed file;
        // for a non-stacked item, remove it directly.
        try await performMutation([.trash(target)])
    }

    // MARK: - Dragging within the history

    /// The type of what a drag of the history's items carries for the history itself:
    /// the identifiers of the dragged items, as JSON. It is a type the system makes
    /// from a tag, the same in every process, and so needs no declaration: a drop is
    /// handed only data of a type the system knows, and a type the application
    /// declared would be known only where its bundle is registered, which a build run
    /// from its build folder, or a test, may not be. No other application reads it.
    static let draggedItemsType = UTType(tag: "universal-like-button-history-items", tagClass: .filenameExtension, conformingTo: .data)!

    private static let dragEncoder = JSONEncoder()

    /// What a drag that starts on an item carries for the history: the identifiers of
    /// the selection when the item is in it, as in the Finder, else the item's alone.
    func draggedItemsData(startingAt item: Item) -> Data {
        (try? Self.dragEncoder.encode(DragPayload(sessionID: sessionID, ids: targets(of: item).map(\.id)))) ?? Data()
    }

    struct DragPayload<Identifier: Codable>: Codable {
        let sessionID: UUID
        let ids: [Identifier]
    }

    /// Resolves only drags from this activation of the store.
    func items(inDraggedItemsData data: Data) -> [Item] {
        guard let payload = try? StoreCodec.decoder.decode(DragPayload<Item.ID>.self, from: data),
              payload.sessionID == sessionID else { return [] }
        return payload.ids.compactMap { contents.index.itemsByID[$0] }
    }

    // MARK: - Describing items

    nonisolated static func kind(of item: Item) -> ItemKind { ItemFormatter.kind(of: item) }
    nonisolated static func isVideo(fileName: String) -> Bool { ItemFormatter.isVideo(fileName: fileName) }
    nonisolated static func title(of item: Item) -> String { ItemFormatter.title(of: item) }

    /// The reaction an item is filed under.
    func reaction(of item: Item) -> Reaction? { contents.reaction(of: item) }

    /// The reactions the cell of an item is marked with: those the saves of a stack are
    /// under, that of the newest save first, and of any other item its own.
    func reactions(markingCellOf item: Item) -> [Reaction] {
        guard let stack = stack(of: item) else { return reaction(of: item).map { [$0] } ?? [] }
        return stack.reactionIdentifiers.compactMap { catalog.reaction($0) }
    }

    /// Whether the items shown are under more than one reaction, so that a cell too
    /// small for a caption is marked with its reaction. Under one, every mark would be
    /// the same.
    var showsSeveralReactions: Bool { queryOutput.showsSeveralReactions }

    func details(of item: Item, now: Date = Date(), calendar: Calendar = .current) -> String {
        let details = formatter.details(
            of: item,
            resolvedTitle: contents.index.titlesByID[item.id],
            reactionTitle: reaction(of: item)?.title,
            now: now,
            calendar: calendar
        )
        guard let stack = stack(of: item) else { return details }
        return "\(details) · \(stack.summary)"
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
