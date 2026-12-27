// SPDX-License-Identifier: MIT

import Foundation

/// Errors raised by unconfigured default Pro capability implementations.
public enum ProCapabilityError: Error, LocalizedError, Equatable, Sendable {
    case unconfigured

    public var errorDescription: String? {
        switch self {
        case .unconfigured:
            "This Pro capability is not configured in this build."
        }
    }
}

/// Validates embedded Ed25519 public keys configured at build time or runtime.
public enum Ed25519PublicKeyValidation: Sendable {
    /// Returns the trimmed base64 string when it is non-empty, contains no unresolved `$(`
    /// build-setting placeholder, and decodes via Base64 to exactly 32 bytes.
    public static func validPublicKeyBase64(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("$("),
              let decoded = Data(base64Encoded: trimmed),
              decoded.count == 32
        else { return nil }
        return trimmed
    }
}

/// Indexing stage contributing searchable extracted text for an item.
public enum IndexedTextStage: String, Codable, Sendable, Hashable, CaseIterable {
    case ocr
    case linkMarkdown = "link_markdown"
    case transcript
}

/// Honest per-item extraction coverage metadata (for example, how many pages of a PDF
/// were examined when a page limit applies).
public struct EnrichmentCoverage: Codable, Sendable, Equatable, Hashable {
    public var pagesTotal: Int?
    public var pagesInspected: Int?
    public var truncatedByPageLimit: Bool

    public init(
        pagesTotal: Int? = nil,
        pagesInspected: Int? = nil,
        truncatedByPageLimit: Bool = false
    ) {
        self.pagesTotal = pagesTotal.map { max(0, $0) }
        self.pagesInspected = pagesInspected.map { max(0, $0) }
        self.truncatedByPageLimit = truncatedByPageLimit
    }

    public var isTruncated: Bool {
        if truncatedByPageLimit { return true }
        if let pagesTotal, let pagesInspected {
            return pagesInspected < pagesTotal
        }
        return false
    }
}

/// Summary of coverage gaps that could prevent a search from inspecting every byte of every item.
public struct SearchCoverageSummary: Codable, Sendable, Equatable {
    public var cloudOnlyItemCount: Int
    public var truncatedPDFItemCount: Int
    public var unindexedItemCount: Int
    public var isIndexingInProgress: Bool
    public var unavailableRootCount: Int
    public var truncatedRootCount: Int

    public static let complete = SearchCoverageSummary()

    public init(
        cloudOnlyItemCount: Int = 0,
        truncatedPDFItemCount: Int = 0,
        unindexedItemCount: Int = 0,
        isIndexingInProgress: Bool = false,
        unavailableRootCount: Int = 0,
        truncatedRootCount: Int = 0
    ) {
        self.cloudOnlyItemCount = max(0, cloudOnlyItemCount)
        self.truncatedPDFItemCount = max(0, truncatedPDFItemCount)
        self.unindexedItemCount = max(0, unindexedItemCount)
        self.isIndexingInProgress = isIndexingInProgress
        self.unavailableRootCount = max(0, unavailableRootCount)
        self.truncatedRootCount = max(0, truncatedRootCount)
    }

    public var hasGaps: Bool {
        cloudOnlyItemCount > 0
            || truncatedPDFItemCount > 0
            || unindexedItemCount > 0
            || isIndexingInProgress
            || unavailableRootCount > 0
            || truncatedRootCount > 0
    }

    /// Computes coverage gaps for `snapshot`. Pass `indexStatus: nil` when `snapshot` is scoped
    /// to a Context Pack so unscoped backlog counts are never exposed.
    public static func make(
        snapshot: StoreSnapshot,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        indexStatus: StoreIndexStatus? = nil
    ) -> SearchCoverageSummary {
        let itemIDs = snapshot.items.map(\.id)
        let coverageByID = enrichment.coverageByItemID(for: itemIDs)
        let perItemTruncated = coverageByID.values.reduce(into: 0) { count, coverage in
            if coverage.isTruncated { count += 1 }
        }
        let cloudOnlyItemCount = snapshot.items.reduce(into: 0) { count, item in
            if snapshot.datalessItems.contains(item.id) { count += 1 }
        }
        let unindexedItemCount = indexStatus.map {
            max(0, $0.pendingOCRCount + $0.pendingLinkCount + $0.pendingTranscriptCount)
        } ?? 0
        let unavailableRootCount = snapshot.rootCoverages.count {
            [.unavailable, .denied, .replaced, .failed].contains($0.status)
        }
        let truncatedRootCount = snapshot.rootCoverages.count { $0.status == .truncated }
        return SearchCoverageSummary(
            cloudOnlyItemCount: cloudOnlyItemCount,
            truncatedPDFItemCount: max(perItemTruncated, indexStatus?.truncatedPDFItemCount ?? 0),
            unindexedItemCount: unindexedItemCount,
            isIndexingInProgress: indexStatus?.isIndexing ?? false,
            unavailableRootCount: unavailableRootCount,
            truncatedRootCount: truncatedRootCount
        )
    }
}

/// Live progress and backlog summary reported by a `StoreIndexing` implementation.
public struct StoreIndexStatus: Sendable, Equatable {
    public var isIndexing: Bool
    public var catalogItemCount: Int
    public var ocrIndexedCount: Int
    public var pendingOCRCount: Int
    public var linkIndexedCount: Int
    public var pendingLinkCount: Int
    public var transcriptIndexedCount: Int
    public var pendingTranscriptCount: Int
    /// Monotonic counter incremented when semantic embeddings or perceptual hashes update.
    public var semanticRevision: Int
    /// Count of indexed PDF items whose extraction stopped before reading every page.
    public var truncatedPDFItemCount: Int

    public static let idle = StoreIndexStatus()

    public init(
        isIndexing: Bool = false,
        catalogItemCount: Int = 0,
        ocrIndexedCount: Int = 0,
        pendingOCRCount: Int = 0,
        linkIndexedCount: Int = 0,
        pendingLinkCount: Int = 0,
        transcriptIndexedCount: Int = 0,
        pendingTranscriptCount: Int = 0,
        semanticRevision: Int = 0,
        truncatedPDFItemCount: Int = 0
    ) {
        self.isIndexing = isIndexing
        self.catalogItemCount = catalogItemCount
        self.ocrIndexedCount = ocrIndexedCount
        self.pendingOCRCount = pendingOCRCount
        self.linkIndexedCount = linkIndexedCount
        self.pendingLinkCount = pendingLinkCount
        self.transcriptIndexedCount = transcriptIndexedCount
        self.pendingTranscriptCount = pendingTranscriptCount
        self.semanticRevision = semanticRevision
        self.truncatedPDFItemCount = max(0, truncatedPDFItemCount)
    }
}

/// How media files are handled during a Markdown vault export.
public enum MarkdownExportMediaMode: String, Codable, Sendable, Equatable, CaseIterable {
    case none
    case copy
    case cloneOrCopy

    public var title: String {
        switch self {
        case .none: "Don't export media"
        case .copy: "Copy media files"
        case .cloneOrCopy: "Clone media (APFS, copy fallback)"
        }
    }
}

/// Configuration for exporting a store into an Obsidian or plain Markdown vault.
public struct MarkdownExportOptions: Codable, Sendable, Equatable {
    public var mediaMode: MarkdownExportMediaMode
    public var preserveReactionSubfolders: Bool
    public var includeRelatedWikilinks: Bool
    public var incrementalManagedBlocks: Bool
    /// Optional safe filename template supporting `{{date}}`, `{{site}}`, `{{reaction}}`, and `{{slug}}`.
    public var fileNameTemplate: String?
    /// Optional lower bound exporting only items captured at or after this date.
    public var since: Date?

    public init(
        mediaMode: MarkdownExportMediaMode = .cloneOrCopy,
        preserveReactionSubfolders: Bool = false,
        includeRelatedWikilinks: Bool = true,
        incrementalManagedBlocks: Bool = true,
        fileNameTemplate: String? = nil,
        since: Date? = nil
    ) {
        self.mediaMode = mediaMode
        self.preserveReactionSubfolders = preserveReactionSubfolders
        self.includeRelatedWikilinks = includeRelatedWikilinks
        self.incrementalManagedBlocks = incrementalManagedBlocks
        self.fileNameTemplate = fileNameTemplate
        self.since = since
    }
}

/// Summary returned after exporting a store as a Markdown vault.
public struct MarkdownExportReport: Sendable, Equatable, Codable {
    public var writtenCount: Int
    public var updatedCount: Int
    public var skippedCount: Int
    public var mediaCopiedCount: Int
    public var mediaClonedCount: Int
    /// Items left out because their file is not on this computer (it is in the cloud, or was
    /// removed while the export ran) and has no identifier yet to keep a note by. An item in
    /// the cloud is exported once its file is here.
    public var notDownloadedCount: Int
    public var destinationDirectory: URL

    public init(
        writtenCount: Int,
        updatedCount: Int = 0,
        skippedCount: Int = 0,
        mediaCopiedCount: Int,
        mediaClonedCount: Int = 0,
        notDownloadedCount: Int = 0,
        destinationDirectory: URL
    ) {
        self.writtenCount = writtenCount
        self.updatedCount = updatedCount
        self.skippedCount = skippedCount
        self.mediaCopiedCount = mediaCopiedCount
        self.mediaClonedCount = mediaClonedCount
        self.notDownloadedCount = notDownloadedCount
        self.destinationDirectory = destinationDirectory
    }

    private enum CodingKeys: String, CodingKey {
        case writtenCount, updatedCount, skippedCount, mediaCopiedCount, mediaClonedCount, notDownloadedCount
        case destinationDirectory
    }

    /// A report written before `notDownloadedCount` reads as none left out.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        writtenCount = try container.decode(Int.self, forKey: .writtenCount)
        updatedCount = try container.decode(Int.self, forKey: .updatedCount)
        skippedCount = try container.decode(Int.self, forKey: .skippedCount)
        mediaCopiedCount = try container.decode(Int.self, forKey: .mediaCopiedCount)
        mediaClonedCount = try container.decode(Int.self, forKey: .mediaClonedCount)
        notDownloadedCount = try container.decodeIfPresent(Int.self, forKey: .notDownloadedCount) ?? 0
        destinationDirectory = try container.decode(URL.self, forKey: .destinationDirectory)
    }
}

/// The license a build holds, as General settings shows it.
public enum LicenseStatus: Sendable, Equatable {
    case openSource
    case unlicensed
    case licensed(edition: String, email: String?)
}

/// Text found in the content of items, such as the words in a picture, linked page,
/// or audio/video transcript, that a search matches besides an item's own words. The open build finds none.
public protocol EnrichmentReading: Sendable {
    /// `true` strictly when `v2` media transcription / keyframe OCR / YouTube captions are unlocked.
    var isMediaTranscriptionAvailable: Bool { get }
    func ocrText(for itemID: ItemID) -> String?
    func linkText(for itemID: ItemID) -> String?
    func transcriptText(for itemID: ItemID) -> String?
    func transcriptCues(for itemID: ItemID) -> [TranscriptCue]
    func matchingItemIDs(forWords words: [String]) -> Set<ItemID>
    func matchingItemIDs(forWords words: [String], stage: IndexedTextStage) -> Set<ItemID>
    func indexedItemIDs(for stage: IndexedTextStage) -> Set<ItemID>
    func bulkTexts(for itemIDs: [ItemID]) -> [ItemID: EnrichmentTexts]
    /// Optional per-item extraction coverage metadata (e.g., PDF pages inspected vs total).
    func coverage(for itemID: ItemID) -> EnrichmentCoverage?
    /// Batched per-item extraction coverage metadata loaded without N+1 queries.
    func coverageByItemID(for itemIDs: [ItemID]) -> [ItemID: EnrichmentCoverage]
    /// Optional snapshot of indexing progress/backlog for synchronous callers.
    var indexStatus: StoreIndexStatus? { get }
}

extension EnrichmentReading {
    public var isMediaTranscriptionAvailable: Bool { false }
    public func linkText(for itemID: ItemID) -> String? { nil }
    public func transcriptText(for itemID: ItemID) -> String? { nil }
    public func transcriptCues(for itemID: ItemID) -> [TranscriptCue] { [] }

    public func matchingItemIDs(forWords words: [String], stage: IndexedTextStage) -> Set<ItemID> {
        switch stage {
        case .ocr: matchingItemIDs(forWords: words)
        case .linkMarkdown, .transcript: []
        }
    }

    public func indexedItemIDs(for stage: IndexedTextStage) -> Set<ItemID> { [] }

    public func bulkTexts(for itemIDs: [ItemID]) -> [ItemID: EnrichmentTexts] {
        var result: [ItemID: EnrichmentTexts] = [:]
        result.reserveCapacity(itemIDs.count)
        for itemID in itemIDs {
            result[itemID] = EnrichmentTexts(
                ocrText: ocrText(for: itemID),
                linkText: linkText(for: itemID),
                transcriptText: transcriptText(for: itemID)
            )
        }
        return result
    }

    public func coverage(for itemID: ItemID) -> EnrichmentCoverage? { nil }

    public func coverageByItemID(for itemIDs: [ItemID]) -> [ItemID: EnrichmentCoverage] {
        var result: [ItemID: EnrichmentCoverage] = [:]
        for itemID in itemIDs {
            if let entry = coverage(for: itemID) {
                result[itemID] = entry
            }
        }
        return result
    }

    public var indexStatus: StoreIndexStatus? { nil }
}

public struct NoOpEnrichmentReader: EnrichmentReading {
    public init() {}
    public func ocrText(for itemID: ItemID) -> String? { nil }
    public func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { [] }
}

public struct SemanticScore: Sendable, Equatable {
    public var itemID: ItemID
    public var similarity: Double

    public init(itemID: ItemID, similarity: Double) {
        self.itemID = itemID
        self.similarity = similarity
    }
}

public enum RelatedItemReason: String, Codable, Sendable, Equatable, CaseIterable {
    case semantic
    case visual
    case nearDuplicate = "near_duplicate"
}

public struct RelatedItemMatch: Sendable, Equatable {
    public var itemID: ItemID
    public var score: Double
    public var reason: RelatedItemReason

    public init(itemID: ItemID, score: Double, reason: RelatedItemReason) {
        self.itemID = itemID
        self.score = score
        self.reason = reason
    }
}

/// Read-only retrieval from an optional semantic and visual intelligence index.
public protocol SemanticScoring: Sendable {
    var isAvailable: Bool { get }
    /// `true` strictly when `v2` visual/color/scene intelligence is unlocked (never `true` on `v1` or open-source builds).
    var isVisualIntelligenceAvailable: Bool { get }
    var embeddingModelPackStatus: EmbeddingModelPackStatus { get }
    func semanticScores(for query: String, limit: Int) -> [SemanticScore]
    func relatedItems(to itemID: ItemID, limit: Int) -> [RelatedItemMatch]
    /// Reads precomputed clusters without file I/O.
    func nearDuplicateClusters(maximumDistance: Int) -> [[ItemID]]
    /// Reads derived visual metadata (dimensions, aspect ratio, 5-swatch OKLab palette, scene labels) from rebuildable cache.
    func visualMetadata(for itemID: ItemID) -> VisualMetadata?
    /// Returns item IDs matching `filter` (color, scene, aspect ratio, minimum resolution) without touching cloud-evicted files.
    func matchingVisualItemIDs(for filter: VisualFilter) -> Set<ItemID>
    /// Returns top indexed Vision scene labels ordered by descending frequency.
    func availableSceneLabels(limit: Int) -> [(label: String, count: Int)]
}

extension SemanticScoring {
    public var isVisualIntelligenceAvailable: Bool { false }
    public var embeddingModelPackStatus: EmbeddingModelPackStatus { .builtInOnly }
    public func semanticScores(for query: String, limit: Int) -> [SemanticScore] { [] }
    public func relatedItems(to itemID: ItemID, limit: Int) -> [RelatedItemMatch] { [] }
    public func nearDuplicateClusters(maximumDistance: Int) -> [[ItemID]] { [] }
    public func visualMetadata(for itemID: ItemID) -> VisualMetadata? { nil }
    public func matchingVisualItemIDs(for filter: VisualFilter) -> Set<ItemID> { [] }
    public func availableSceneLabels(limit: Int) -> [(label: String, count: Int)] { [] }
}

public struct NoOpSemanticScorer: SemanticScoring {
    public init() {}
    public let isAvailable = false
}

/// The license a build holds and whether one is configured at all.
public protocol LicenseProviding: Sendable {
    var isConfigured: Bool { get }
    var status: LicenseStatus { get }
    func preview(key: String) throws -> LicenseStatus
    @discardableResult func activate(key: String) throws -> LicenseStatus
    func deactivate() throws
    @discardableResult func addStatusObserver(_ observer: @escaping @Sendable (LicenseStatus) -> Void) -> UUID
    func removeStatusObserver(_ id: UUID)
}

extension LicenseProviding {
    public func preview(key: String) throws -> LicenseStatus {
        throw ProCapabilityError.unconfigured
    }

    @discardableResult
    public func activate(key: String) throws -> LicenseStatus {
        throw ProCapabilityError.unconfigured
    }

    public func deactivate() throws {}

    @discardableResult
    public func addStatusObserver(_ observer: @escaping @Sendable (LicenseStatus) -> Void) -> UUID {
        UUID()
    }

    public func removeStatusObserver(_ id: UUID) {}
}

public struct NoOpLicenseProvider: LicenseProviding {
    public init() {}
    public var isConfigured: Bool { false }
    public var status: LicenseStatus { .openSource }
}

/// An index of what the store holds, kept up to date with it, as the words a paid
/// build reads in pictures or linked pages are. The open build keeps none.
public protocol StoreIndexing: Sendable {
    /// Brings the index up to what `store` holds now, as `snapshot` reads it. It is
    /// called after every reading of the store.
    func update(_ snapshot: StoreSnapshot, of store: ItemStore) async throws
    /// Coverage-aware update ensuring entries for non-`current` (offline/scanning/truncated)
    /// roots are never pruned, while honoring explicit removals.
    func update(
        _ snapshot: StoreSnapshot,
        of store: ItemStore,
        rootCoverages: [RootCoverage],
        explicitRemovals: Set<ItemID>
    ) async throws
    /// Reconciles old-to-new occurrence mappings after moves or migrations so derived indexes
    /// (`enrichment.sqlite`) transfer OCR, link text, embeddings, and transcripts without re-indexing.
    func reconcileOccurrences(_ mappings: [OccurrenceMapping], of store: ItemStore) async throws
    /// Stops indexing until `resume`, as while an import writes many items at once.
    func pause() async
    func resume() async
    /// Stops indexing for good, as when the application quits.
    func stop() async
    func refreshPolicy() async
    var currentStatus: StoreIndexStatus { get async }
    @discardableResult func addStatusObserver(_ observer: @escaping @Sendable (StoreIndexStatus) -> Void) -> UUID
    func removeStatusObserver(_ id: UUID)
}

extension StoreIndexing {
    public func update(
        _ snapshot: StoreSnapshot,
        of store: ItemStore,
        rootCoverages: [RootCoverage],
        explicitRemovals: Set<ItemID>
    ) async throws {
        // Legacy indexers only prune safely when every root in the snapshot is complete (`current`).
        let primaryComplete = rootCoverages.first(where: { $0.bindingID == nil })?.isComplete ?? true
        let allMountedComplete = rootCoverages.filter { $0.bindingID != nil }.allSatisfy(\.isComplete)
        guard primaryComplete && allMountedComplete else { return }
        try await update(snapshot, of: store)
    }

    public func reconcileOccurrences(_ mappings: [OccurrenceMapping], of store: ItemStore) async throws {}

    public func refreshPolicy() async {}
    public var currentStatus: StoreIndexStatus { get async { .idle } }

    @discardableResult
    public func addStatusObserver(_ observer: @escaping @Sendable (StoreIndexStatus) -> Void) -> UUID {
        UUID()
    }

    public func removeStatusObserver(_ id: UUID) {}
}

public struct NoOpStoreIndexer: StoreIndexing {
    public init() {}
    public func update(_ snapshot: StoreSnapshot, of store: ItemStore) async throws {}
    public func pause() async {}
    public func resume() async {}
    public func stop() async {}
}

/// Exports items or an entire store snapshot to Markdown files.
public protocol MarkdownExporting: Sendable {
    var isAvailable: Bool { get }
    func markdown(for item: Item, reaction: Reaction, store: ItemStore, enrichment: any EnrichmentReading) -> String?
    func exportVault(
        snapshot: StoreSnapshot,
        store: ItemStore,
        enrichment: any EnrichmentReading,
        to destinationDirectory: URL,
        copyMedia: Bool
    ) throws -> MarkdownExportReport
    func exportVault(
        snapshot: StoreSnapshot,
        store: ItemStore,
        enrichment: any EnrichmentReading,
        semantic: any SemanticScoring,
        to destinationDirectory: URL,
        options: MarkdownExportOptions
    ) throws -> MarkdownExportReport
}

extension MarkdownExporting {
    public func exportVault(
        snapshot: StoreSnapshot,
        store: ItemStore,
        enrichment: any EnrichmentReading,
        semantic: any SemanticScoring,
        to destinationDirectory: URL,
        options: MarkdownExportOptions
    ) throws -> MarkdownExportReport {
        try exportVault(
            snapshot: snapshot,
            store: store,
            enrichment: enrichment,
            to: destinationDirectory,
            copyMedia: options.mediaMode != .none
        )
    }
}

public struct NoOpMarkdownExporter: MarkdownExporting {
    public init() {}
    public var isAvailable: Bool { false }

    public func markdown(for item: Item, reaction: Reaction, store: ItemStore, enrichment: any EnrichmentReading) -> String? {
        nil
    }

    public func exportVault(
        snapshot: StoreSnapshot,
        store: ItemStore,
        enrichment: any EnrichmentReading,
        to destinationDirectory: URL,
        copyMedia: Bool
    ) throws -> MarkdownExportReport {
        throw ProCapabilityError.unconfigured
    }
}

/// Result of saving a durable offline Markdown snapshot for a saved link.
public struct LinkSnapshotResult: Sendable, Equatable {
    public var item: Item
    public var alreadyExisted: Bool

    public init(item: Item, alreadyExisted: Bool) {
        self.item = item
        self.alreadyExisted = alreadyExisted
    }
}

/// Materializes extracted readable page text as a durable plain `.md` snapshot beside a `.webloc` link.
public protocol LinkSnapshotting: Sendable {
    var isAvailable: Bool { get }
    func saveOfflineSnapshot(
        of item: Item,
        reaction: Reaction,
        in store: ItemStore,
        enrichment: any EnrichmentReading
    ) async throws -> LinkSnapshotResult
}

public struct NoOpLinkSnapshotter: LinkSnapshotting {
    public init() {}
    public var isAvailable: Bool { false }

    public func saveOfflineSnapshot(
        of item: Item,
        reaction: Reaction,
        in store: ItemStore,
        enrichment: any EnrichmentReading
    ) async throws -> LinkSnapshotResult {
        throw ProCapabilityError.unconfigured
    }
}

/// Gates saved smart searches behind a Pro entitlement while leaving open-source builds free of Pro chrome.
public protocol SmartSearchProviding: Sendable {
    var isAvailable: Bool { get }
}

public struct NoOpSmartSearchProvider: SmartSearchProviding {
    public init() {}
    public var isAvailable: Bool { false }
}

/// First-party external reaction sources supported by opt-in Pro API backfill.
public enum BacklogBackfillSource: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case githubStars = "github-stars"
    case blueskyLikes = "bluesky-likes"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .githubStars: "GitHub Stars"
        case .blueskyLikes: "Bluesky Likes"
        }
    }

    public var identifierLabel: String {
        switch self {
        case .githubStars: "GitHub username"
        case .blueskyLikes: "Bluesky handle or DID"
        }
    }

    public var identifierPlaceholder: String {
        switch self {
        case .githubStars: "octocat (optional when token is saved)"
        case .blueskyLikes: "alice.bsky.social"
        }
    }

    public var tokenLabel: String {
        switch self {
        case .githubStars: "Personal access token (optional)"
        case .blueskyLikes: "Bearer access token (optional)"
        }
    }
}

/// Parameters for an explicit, user-triggered first-party API backlog backfill run.
public struct BacklogBackfillRequest: Sendable, Equatable {
    public var source: BacklogBackfillSource
    public var accountIdentifier: String
    public var dryRun: Bool
    public var maximumPages: Int

    public init(
        source: BacklogBackfillSource,
        accountIdentifier: String,
        dryRun: Bool = false,
        maximumPages: Int = 25
    ) {
        self.source = source
        self.accountIdentifier = accountIdentifier
        self.dryRun = dryRun
        self.maximumPages = max(1, min(maximumPages, 100))
    }
}

/// Live progress update reported during an opt-in first-party API backfill.
public struct BacklogBackfillProgress: Sendable, Equatable {
    public var pagesFetched: Int
    public var entriesDiscovered: Int
    public var statusMessage: String

    public init(pagesFetched: Int, entriesDiscovered: Int, statusMessage: String) {
        self.pagesFetched = pagesFetched
        self.entriesDiscovered = entriesDiscovered
        self.statusMessage = statusMessage
    }
}

/// Gates Day-Zero Backlog Rescue (browser Scroll Rescue and opt-in Keychain-backed first-party
/// API backfill for GitHub Stars and Bluesky Likes) behind a Pro entitlement.
public protocol BacklogRescuing: Sendable {
    var isAvailable: Bool { get }
    func hasStoredToken(for source: BacklogBackfillSource) -> Bool
    func saveToken(_ token: String, for source: BacklogBackfillSource) throws
    func deleteToken(for source: BacklogBackfillSource) throws
    func runBackfill(
        _ request: BacklogBackfillRequest,
        in store: ItemStore,
        onProgress: @escaping @Sendable (BacklogBackfillProgress) -> Void
    ) async throws -> ImportReport
}

public struct NoOpBacklogRescuer: BacklogRescuing {
    public init() {}
    public var isAvailable: Bool { false }
    public func hasStoredToken(for source: BacklogBackfillSource) -> Bool { false }
    public func saveToken(_ token: String, for source: BacklogBackfillSource) throws {
        throw ProCapabilityError.unconfigured
    }
    public func deleteToken(for source: BacklogBackfillSource) throws {}
    public func runBackfill(
        _ request: BacklogBackfillRequest,
        in store: ItemStore,
        onProgress: @escaping @Sendable (BacklogBackfillProgress) -> Void
    ) async throws -> ImportReport {
        throw ProCapabilityError.unconfigured
    }
}

/// Gates derived structured entity facets (URLs, GitHub repos, `@handles`, arXiv IDs, ISBNs, DOIs,
/// programming languages, PDF bibliographic metadata) and manual user-triggered product price refreshes
/// behind `v2` `.entityExtraction`.
public protocol EntityProviding: Sendable {
    var isAvailable: Bool { get }
    func entitySummary(for itemID: ItemID) -> ItemEntitySummary
    func matchingItemIDs(for filter: EntityFilter) -> Set<ItemID>
    func availableEntities(kind: EntityKind?, limit: Int) -> [(entity: ExtractedEntity, count: Int)]
    func priceHistory(for item: Item) -> ProductPriceHistory?
    func priceHistories(for items: [Item]) -> [ItemID: ProductPriceHistory]
    func refreshPrices(
        for items: [Item],
        onProgress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
    ) async throws -> PriceRefreshSummary
}

extension EntityProviding {
    public func entitySummary(for itemID: ItemID) -> ItemEntitySummary { .empty }
    public func matchingItemIDs(for filter: EntityFilter) -> Set<ItemID> { [] }
    public func availableEntities(kind: EntityKind?, limit: Int) -> [(entity: ExtractedEntity, count: Int)] { [] }
    public func priceHistory(for item: Item) -> ProductPriceHistory? { nil }
    public func priceHistories(for items: [Item]) -> [ItemID: ProductPriceHistory] { [:] }
    public func refreshPrices(
        for items: [Item],
        onProgress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
    ) async throws -> PriceRefreshSummary {
        throw ProCapabilityError.unconfigured
    }
}

public struct NoOpEntityProvider: EntityProviding {
    public init() {}
    public var isAvailable: Bool { false }
}

/// Gates deny-by-default scoped MCP Context Packs (`mcp-policy.json`), per-client `0o600`
/// bearer tokens for the warm `127.0.0.1` localhost MCP server, append-only local MCP audit logs,
/// "Ask Your Archive" (`⌘K`) grounded local Q&A, and named Multi-Vault workspaces behind
/// `v2` `.mcpContextPacks`.
public protocol ContextPackProviding: Sendable {
    var isAvailable: Bool { get }

    func contextPacks() -> [MCPContextPack]
    func contextPack(named name: String) -> MCPContextPack?
    /// The pack of identifier `id`: how a client token finds the one pack it authorizes.
    func contextPack(id: UUID) -> MCPContextPack?
    func saveContextPacks(_ packs: [MCPContextPack]) throws

    func warmServerConfiguration() -> WarmMCPServerConfiguration
    func saveWarmServerConfiguration(_ configuration: WarmMCPServerConfiguration) throws

    func clientTokens() -> [MCPClientTokenSummary]
    func mintClientToken(clientLabel: String, packName: String) throws -> MintedMCPClientToken
    func revokeClientToken(id: UUID) throws
    func verifyBearerToken(_ rawToken: String) -> VerifiedMCPClientToken?

    func recordAuditEntry(_ entry: MCPAuditEntry)
    func recentAuditEntries(limit: Int) -> [MCPAuditEntry]
    func clearAuditLog() throws

    func localLLMSettings() -> LocalLLMSettings
    func saveLocalLLMSettings(_ settings: LocalLLMSettings) throws
    func askArchive(
        question: String,
        packName: String?,
        snapshot: StoreSnapshot,
        in store: ItemStore,
        enrichment: any EnrichmentReading,
        semantic: any SemanticScoring,
        entities: any EntityProviding
    ) async throws -> ArchiveAnswer

    func namedVaults() -> [NamedVault]
    func saveNamedVaults(_ vaults: [NamedVault]) throws
    func defaultMCPPackName(for storeDirectory: URL) -> String?
}

extension ContextPackProviding {
    public func contextPacks() -> [MCPContextPack] { [] }
    public func contextPack(named name: String) -> MCPContextPack? { nil }
    public func contextPack(id: UUID) -> MCPContextPack? { nil }
    public func saveContextPacks(_ packs: [MCPContextPack]) throws { throw ProCapabilityError.unconfigured }

    public func warmServerConfiguration() -> WarmMCPServerConfiguration { .disabled }
    public func saveWarmServerConfiguration(_ configuration: WarmMCPServerConfiguration) throws {
        throw ProCapabilityError.unconfigured
    }

    public func clientTokens() -> [MCPClientTokenSummary] { [] }
    public func mintClientToken(clientLabel: String, packName: String) throws -> MintedMCPClientToken {
        throw ProCapabilityError.unconfigured
    }
    public func revokeClientToken(id: UUID) throws { throw ProCapabilityError.unconfigured }
    public func verifyBearerToken(_ rawToken: String) -> VerifiedMCPClientToken? { nil }

    public func recordAuditEntry(_ entry: MCPAuditEntry) {}
    public func recentAuditEntries(limit: Int) -> [MCPAuditEntry] { [] }
    public func clearAuditLog() throws { throw ProCapabilityError.unconfigured }

    public func localLLMSettings() -> LocalLLMSettings { .default }
    public func saveLocalLLMSettings(_ settings: LocalLLMSettings) throws {
        throw ProCapabilityError.unconfigured
    }
    public func askArchive(
        question: String,
        packName: String?,
        snapshot: StoreSnapshot,
        in store: ItemStore,
        enrichment: any EnrichmentReading,
        semantic: any SemanticScoring,
        entities: any EntityProviding
    ) async throws -> ArchiveAnswer {
        throw ProCapabilityError.unconfigured
    }

    public func namedVaults() -> [NamedVault] { [] }
    public func saveNamedVaults(_ vaults: [NamedVault]) throws { throw ProCapabilityError.unconfigured }
    public func defaultMCPPackName(for storeDirectory: URL) -> String? { nil }
}

public struct NoOpContextPackProvider: ContextPackProviding {
    public init() {}
    public var isAvailable: Bool { false }
}

/// What a private build is told when it is asked for its capabilities: the folder
/// the application keeps its settings in, the store's folder as the settings name it
/// at the moment of asking, and whether link indexing and auto-snapshots are enabled.
public struct ProContext: Sendable {
    public let supportDirectory: URL
    public let storeDirectory: @Sendable () -> URL
    public let isLinkIndexingEnabled: @Sendable () -> Bool
    public let isAutoSaveLinkSnapshotsEnabled: @Sendable () -> Bool

    public init(
        supportDirectory: URL,
        storeDirectory: @escaping @Sendable () -> URL,
        isLinkIndexingEnabled: @escaping @Sendable () -> Bool = { false },
        isAutoSaveLinkSnapshotsEnabled: @escaping @Sendable () -> Bool = { false }
    ) {
        self.supportDirectory = supportDirectory
        self.storeDirectory = storeDirectory
        self.isLinkIndexingEnabled = isLinkIndexingEnabled
        self.isAutoSaveLinkSnapshotsEnabled = isAutoSaveLinkSnapshotsEnabled
    }
}

/// What the open code asks of a private build: the text it finds in items, semantic
/// retrieval, durable link snapshots, smart searches, the index it keeps, its license,
/// Markdown export, entities, backlog backfill, and MCP context packs.
/// A protocol belongs here only while open code calls it. A workflow only the private
/// build has keeps its protocol and vocabulary there and is added to the application
/// through `ApplicationAdditions`.
/// It is given at the composition root (in `ApplicationAdditions`, to `runApplication(makeAdditions:)`); the open
/// build gives none of them.
public struct ProCapabilities: Sendable {
    public var enrichment: any EnrichmentReading
    public var indexing: any StoreIndexing
    public var license: any LicenseProviding
    public var markdownExport: any MarkdownExporting
    public var semantic: any SemanticScoring
    public var linkSnapshotting: any LinkSnapshotting
    public var smartSearches: any SmartSearchProviding
    public var backlogRescue: any BacklogRescuing
    public var entities: any EntityProviding
    public var contextPacks: any ContextPackProviding

    public static let openSource = ProCapabilities()

    public init(
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        indexing: any StoreIndexing = NoOpStoreIndexer(),
        license: any LicenseProviding = NoOpLicenseProvider(),
        markdownExport: any MarkdownExporting = NoOpMarkdownExporter(),
        semantic: any SemanticScoring = NoOpSemanticScorer(),
        linkSnapshotting: any LinkSnapshotting = NoOpLinkSnapshotter(),
        smartSearches: any SmartSearchProviding = NoOpSmartSearchProvider(),
        backlogRescue: any BacklogRescuing = NoOpBacklogRescuer(),
        entities: any EntityProviding = NoOpEntityProvider(),
        contextPacks: any ContextPackProviding = NoOpContextPackProvider()
    ) {
        self.enrichment = enrichment
        self.indexing = indexing
        self.license = license
        self.markdownExport = markdownExport
        self.semantic = semantic
        self.linkSnapshotting = linkSnapshotting
        self.smartSearches = smartSearches
        self.backlogRescue = backlogRescue
        self.entities = entities
        self.contextPacks = contextPacks
    }
}
