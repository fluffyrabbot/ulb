import Foundation
import LikeButtonCore

/// Observable indexing summary surfaced calmly in Archive settings and status views.
public struct EnrichmentStatus: Sendable, Equatable {
    public var isIndexing: Bool
    public var catalogItemCount: Int
    public var ocrIndexedCount: Int
    public var pendingOCRCount: Int

    public static let idle = EnrichmentStatus(
        isIndexing: false,
        catalogItemCount: 0,
        ocrIndexedCount: 0,
        pendingOCRCount: 0
    )

    public init(isIndexing: Bool, catalogItemCount: Int, ocrIndexedCount: Int, pendingOCRCount: Int) {
        self.isIndexing = isIndexing
        self.catalogItemCount = catalogItemCount
        self.ocrIndexedCount = ocrIndexedCount
        self.pendingOCRCount = pendingOCRCount
    }
}

/// Coordinates background catalog stat sync and content-addressed OCR enrichment in `.utility` QoS,
/// pausing cleanly during bulk imports and yielding under Low Power Mode.
actor EnrichmentPipeline {
    nonisolated let enrichmentStore: SQLiteEnrichmentStore
    private let store: ItemStore
    private let ocr: any OCRProviding
    private var onStatusChange: @MainActor @Sendable (EnrichmentStatus) -> Void

    private var isDraining = false
    private var isPaused = false
    private var isStopped = false
    private var idleContinuations: [CheckedContinuation<Void, Never>] = []

    init(
        store: ItemStore,
        databaseURL: URL,
        ocr: any OCRProviding,
        onStatusChange: @MainActor @Sendable @escaping (EnrichmentStatus) -> Void = { _ in }
    ) throws {
        self.store = store
        self.enrichmentStore = try SQLiteEnrichmentStore(databaseURL: databaseURL, mode: .readWrite)
        self.ocr = ocr
        self.onStatusChange = onStatusChange
    }

    func setStatusHandler(_ handler: @MainActor @Sendable @escaping (EnrichmentStatus) -> Void) {
        onStatusChange = handler
    }

    func syncAndEnqueue(snapshot: StoreSnapshot) async {
        guard !isStopped else { return }
        _ = try? enrichmentStore.syncCatalog(snapshot: snapshot, store: store)
        await publishStatus(isIndexing: isDraining || (ocr.isAvailable && !isPaused))
        startDrainIfNeeded()
    }

    func pause() async {
        isPaused = true
        await publishStatus(isIndexing: false)
    }

    func resume(snapshot: StoreSnapshot? = nil) async {
        isPaused = false
        if let snapshot {
            _ = try? enrichmentStore.syncCatalog(snapshot: snapshot, store: store)
        }
        await publishStatus(isIndexing: ocr.isAvailable)
        startDrainIfNeeded()
    }

    func rebuildIndex(snapshot: StoreSnapshot) async {
        guard !isStopped else { return }
        try? enrichmentStore.reset()
        await syncAndEnqueue(snapshot: snapshot)
    }

    func waitUntilIdle() async {
        guard isDraining else { return }
        await withCheckedContinuation { continuation in
            idleContinuations.append(continuation)
        }
    }

    func stop() async {
        isStopped = true
        isPaused = true
        await publishStatus(isIndexing: false)
        if !isDraining {
            resumeIdleWaiters()
        }
    }

    private func startDrainIfNeeded() {
        guard !isStopped, !isPaused, !isDraining, ocr.isAvailable else {
            if !isDraining { resumeIdleWaiters() }
            return
        }
        isDraining = true
        Task.detached(priority: .utility) { [weak self] in
            await self?.drainLoop()
        }
    }

    private func drainLoop() async {
        while !isStopped, !isPaused {
            let candidates = enrichmentStore.itemsNeedingEnrichment(
                stage: .ocr,
                version: 1,
                kinds: [.images, .files],
                limit: 32
            )
            let eligible = candidates.filter { candidate in
                if candidate.kind == .images { return true }
                return (candidate.itemID.rawValue as NSString).pathExtension.lowercased() == "pdf"
            }
            guard !eligible.isEmpty else { break }

            await publishStatus(isIndexing: true)
            var processedAny = false
            for candidate in eligible {
                if isStopped || isPaused { break }
                let fileURL = store.rootDirectory.appending(path: candidate.itemID.rawValue)
                guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
                    continue
                }
                processedAny = true
                do {
                    let hash = try candidate.contentHash ?? ContentFingerprint.sha256Hex(of: fileURL)
                    try enrichmentStore.setContentHash(hash, for: candidate.itemID)
                    if !enrichmentStore.hasEnrichment(contentHash: hash, stage: .ocr, version: 1) {
                        let text = try await ocr.recognizeText(at: fileURL) ?? ""
                        try enrichmentStore.upsertEnrichment(
                            contentHash: hash,
                            stage: .ocr,
                            version: 1,
                            text: text
                        )
                    }
                } catch is CancellationError {
                    break
                } catch {
                    // Best-effort per-item indexing; mark empty version 1 if unreadable to avoid tight retry loops.
                    if let hash = try? ContentFingerprint.sha256Hex(of: fileURL) {
                        try? enrichmentStore.setContentHash(hash, for: candidate.itemID)
                        try? enrichmentStore.upsertEnrichment(contentHash: hash, stage: .ocr, version: 1, text: "")
                    }
                }

                if ProcessInfo.processInfo.isLowPowerModeEnabled {
                    try? await Task.sleep(for: .milliseconds(100))
                } else {
                    await Task.yield()
                }
            }
            if !processedAny { break }
        }

        isDraining = false
        await publishStatus(isIndexing: false)
        resumeIdleWaiters()
    }

    private func publishStatus(isIndexing: Bool) async {
        let stats = enrichmentStore.statistics(ocrVersion: 1)
        let status = EnrichmentStatus(
            isIndexing: isIndexing && stats.pendingOCRCount > 0,
            catalogItemCount: stats.catalogItemCount,
            ocrIndexedCount: stats.ocrIndexedCount,
            pendingOCRCount: stats.pendingOCRCount
        )
        await onStatusChange(status)
    }

    private func resumeIdleWaiters() {
        let waiters = idleContinuations
        idleContinuations.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}
