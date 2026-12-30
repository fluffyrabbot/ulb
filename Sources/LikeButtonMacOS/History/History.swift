// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonApplicationInterface
import LikeButtonCore
import LikeButtonHost
import Observation
import os

/// What the history shows of each kind (see `ItemKind`).
extension ItemKind {
    var title: String {
        switch self {
        case .images: String(localized: "Images", bundle: .module)
        case .videos: String(localized: "Videos", bundle: .module)
        case .links: String(localized: "Links", bundle: .module)
        case .text: String(localized: "Text", bundle: .module)
        case .files: String(localized: "Other Files", bundle: .module)
        }
    }

    /// What one item of the kind is called, as the list's column says it.
    var singularTitle: String {
        switch self {
        case .images: String(localized: "Image", bundle: .module)
        case .videos: String(localized: "Video", bundle: .module)
        case .links: String(localized: "Link", bundle: .module)
        case .text: String(localized: "Text", bundle: .module)
        case .files: String(localized: "File", bundle: .module, comment: "Noun: a kind of item")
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

    struct NearDuplicateCacheKey: Equatable {
        let sessionID: UUID
        let storeGeneration: UInt64
        let enrichmentGeneration: Int
        let maximumDistance: Int
    }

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
    @ObservationIgnored var listSortOverridesRelevance = false
    @ObservationIgnored var isApplyingProgrammaticReveal = false

    var selectionState = HistorySelection()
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
    @ObservationIgnored var nearDuplicateCacheKey: NearDuplicateCacheKey?
    @ObservationIgnored var nearDuplicateIndex: [ItemID: [ItemID]] = [:]
    private(set) var isQueryPending = false
    var queryOutput = HistoryQuery.Output.empty
    /// The calendar the shown items are gathered by.
    @ObservationIgnored private let calendar: Calendar
    /// The moment the shown items are gathered against, as "Today" or "This Week".
    @ObservationIgnored private let currentDate: @Sendable () -> Date
    /// The reading of the store the history is open on.
    private(set) var session: StoreSession
    var sessionID: UUID { session.id }
    @ObservationIgnored var userMutationTask: Task<Void, Never>?
    @ObservationIgnored var mutationWorker: HistoryMutationWorker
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
    func beginMutation() throws {
        guard !isMutating else { throw MutationInProgress() }
        isMutating = true
        mutationRevision &+= 1
    }

    /// Ends the change under way, if the history is still open on the session it began in.
    func endMutation(of sessionID: UUID) {
        guard self.sessionID == sessionID else { return }
        isMutating = false
        resumeSettledRevisionWaiters()
    }

    private func resumeSettledRevisionWaiters() {
        let waiters = settledRevisionWaiters
        settledRevisionWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    var undoStack = HistoryUndoStack()
    @ObservationIgnored let formatter = ItemFormatter()

    var store: ItemStore { contents.store }
    /// The reactions the sidebar lists and items are filed under.
    var catalog: ReactionCatalog { contents.catalog }
    let thumbnails = ThumbnailLoader()
    @ObservationIgnored let desktop: Desktop
    /// What the paid capabilities offer now; the window asks it, never the license.
    let features: ProFeatures
    @ObservationIgnored let indexing: any StoreIndexing
    var enrichment: any EnrichmentReading { features.capabilities.enrichment }
    var semantic: any SemanticScoring { features.capabilities.semantic }
    var markdownExport: any MarkdownExporting { features.capabilities.markdownExport }
    var linkSnapshotting: any LinkSnapshotting { features.capabilities.linkSnapshotting }
    var entities: any EntityProviding { features.capabilities.entities }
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
    @ObservationIgnored var pendingRevealItemID: Item.ID?
    private(set) var indexStatus: StoreIndexStatus = .idle
    var enrichmentGeneration = 0
    /// Saved smart searches pinned to the History sidebar (stored in `settings.json`, never inside Finder folders).
    var savedSmartSearches: [SavedSmartSearch] = []
    /// The items an added command has the window review again, each with why (`Review -> Rediscover`).
    var rediscoverEntries: [RediscoverEntry] = []
    /// Whether those items may stay, asked when the license changes.
    @ObservationIgnored var isRediscoverAvailable: @MainActor @Sendable () -> Bool = { true }
    /// Whether the window shows the items one at a time, large, to be gone through.
    var isReviewing = false
    /// Which file of the reviewed stack the review shows, counted from 0.
    var reviewedFilePlace: (cover: Item.ID, index: Int)?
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
    @ObservationIgnored let settings: HostSettingsStore?
    @ObservationIgnored var storeGeneration: UInt64 = 0
    @ObservationIgnored private let lifecycle = OSAllocatedUnfairLock(initialState: LifecycleState())
    @ObservationIgnored var onSwitchVault: (@MainActor (NamedVault) -> Void)?
    @ObservationIgnored var onWarmMCPServerChanged: (@MainActor () -> Void)?
    @ObservationIgnored var activeWarmMCPServerPort: (@MainActor () -> UInt16?)?
    @ObservationIgnored var onRetryPendingMedia: (@MainActor (String?) -> Void)?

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
            deliverToMainActor {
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

    /// Puts away what the license no longer allows, and works out again what the window
    /// shows with what it allows now.
    private func followLicenseChange() {
        withBatchedQueryRefresh {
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

    func applyOptimisticMutation(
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

    // MARK: - Sections, Search & Query Pipeline

    func items(in section: HistorySection) -> [Item] {
        contents.index.items(in: section, groups: catalog.groups, pendingMediaItemIDs: pendingMediaItemIDs)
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

    var visibleItems: [Item] { queryOutput.items }
    var visibleGroups: [HistoryGroup] { queryOutput.groups }
    var displayedLayout: HistoryLayout { queryOutput.layout }
    var displayedGrouping: HistoryGrouping { queryOutput.grouping }
    var visibleItemIDs: [Item.ID] { queryOutput.ids }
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

    func stack(of item: Item) -> SubjectStack? {
        queryOutput.stacksByCoverID[item.id]
    }

    func stackedItems(of items: [Item]) -> [Item] {
        let stacks = queryOutput.stacksByCoverID
        guard !stacks.isEmpty else { return items }
        var seen: Set<Item.ID> = []
        return items.flatMap { stacks[$0.id]?.items ?? [$0] }.filter { seen.insert($0.id).inserted }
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
            savedSmartSearches: savedSmartSearches,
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
}
