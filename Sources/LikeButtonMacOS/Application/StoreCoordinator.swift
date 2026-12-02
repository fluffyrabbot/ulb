// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// The snapshot and precomputed history index produced by one off-main scan pass.
struct StoreLoadResult: Sendable {
    let snapshot: StoreSnapshot
    let index: HistoryIndex
    let confirmedReactionIDs: [ReactionID]
    let revision: UInt64
    let pdfItemCount: Int
}

/// Serializes background store scans so at most one scan runs at a time and bursty
/// changes coalesce into at most one queued follow-up pass.
actor StoreCoordinator {
    typealias Scanner = @Sendable (_ preparing: Bool) async -> (StoreSnapshot, HistoryIndex)

    private let scanRevision: @MainActor @Sendable () async -> UInt64?
    private let scan: Scanner
    private let publish: @MainActor @Sendable (StoreLoadResult) -> Bool

    private var isScanning = false
    private var isStopped = false
    private var hasPendingScan = false
    private var pendingPreparing = false
    private var pendingConfirmedReactionIDs: [ReactionID] = []
    private var deferredPreparing = false
    private var deferredConfirmations: Set<ReactionID> = []
    private var idleContinuations: [CheckedContinuation<Void, Never>] = []

    init(
        store: ItemStore,
        scan: Scanner? = nil,
        scanRevision: @escaping @MainActor @Sendable () async -> UInt64? = { 0 },
        canPublish: @escaping @MainActor @Sendable (UInt64) -> Bool = { _ in true },
        onLoad: @escaping @MainActor @Sendable (StoreLoadResult) -> Void
    ) {
        self.scanRevision = scanRevision
        self.scan = scan ?? { preparing in
            await Task.detached(priority: .userInitiated) {
                let snapshot = store.snapshot(preparing: preparing, digestingContent: true)
                let externalIDs = Set(snapshot.reactions.filter(\.isExternal).map(\.id))
                let index = HistoryIndex(
                    items: snapshot.items,
                    externalReactionIDs: externalIDs,
                    contentDigests: snapshot.contentDigests,
                    precomputedSearchableTextByID: snapshot.rawSearchTextByID,
                    precomputedFoldedSearchableTextByID: snapshot.foldedSearchTextByID
                )
                return (snapshot, index)
            }.value
        }
        publish = { result in
            guard canPublish(result.revision) else { return false }
            onLoad(result)
            return true
        }
    }

    func requestReload(preparing: Bool = false, confirming reactionID: ReactionID? = nil) {
        guard !isStopped else { return }
        hasPendingScan = true
        pendingPreparing = pendingPreparing || preparing
        if let reactionID, !pendingConfirmedReactionIDs.contains(reactionID) {
            pendingConfirmedReactionIDs.append(reactionID)
        }
        guard !isScanning else { return }
        isScanning = true
        Task { await self.drainLoop() }
    }

    private func drainLoop() async {
        while hasPendingScan, !isStopped {
            let preparing = pendingPreparing || deferredPreparing
            let confirmedIDs = pendingConfirmedReactionIDs + deferredConfirmations.filter { !pendingConfirmedReactionIDs.contains($0) }
            deferredPreparing = false
            deferredConfirmations.removeAll()
            hasPendingScan = false
            pendingPreparing = false
            pendingConfirmedReactionIDs.removeAll()

            guard let revision = await scanRevision() else {
                deferredPreparing = deferredPreparing || preparing
                deferredConfirmations.formUnion(confirmedIDs)
                continue
            }
            guard !isStopped else { break }
            let (snapshot, index) = await scan(preparing)
            guard !isStopped else { break }
            let result = StoreLoadResult(
                snapshot: snapshot, index: index, confirmedReactionIDs: confirmedIDs, revision: revision,
                pdfItemCount: index.countsByKind[.files, default: 0] > 0
                    ? index.listedItems.count(where: HistoryContents.isPDF) : 0
            )
            if !(await publish(result)) {
                deferredPreparing = deferredPreparing || preparing
                deferredConfirmations.formUnion(confirmedIDs)
            }
        }
        isScanning = false
        let continuations = idleContinuations
        idleContinuations.removeAll()
        for continuation in continuations {
            continuation.resume()
        }
    }

    func waitUntilIdle() async {
        guard isScanning || hasPendingScan else { return }
        await withCheckedContinuation { continuation in
            idleContinuations.append(continuation)
        }
    }

    func stop() {
        isStopped = true
        hasPendingScan = false
        pendingConfirmedReactionIDs.removeAll()
        if !isScanning {
            let continuations = idleContinuations
            idleContinuations.removeAll()
            for continuation in continuations {
                continuation.resume()
            }
        }
    }
}
