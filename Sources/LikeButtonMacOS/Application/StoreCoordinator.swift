// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// Token binding a background scan to both the history's local mutation revision and the
/// store's active mounted-root `(bindingID -> generation)` map so attaching, detaching, or
/// updating an external library invalidates any stale in-flight scan immediately.
struct ScanRevision: Equatable, Sendable {
    let mutationRevision: UInt64
    let mountedGenerations: [RootBindingID: UInt64]

    init(mutationRevision: UInt64, mountedGenerations: [RootBindingID: UInt64] = [:]) {
        self.mutationRevision = mutationRevision
        self.mountedGenerations = mountedGenerations
    }
}

/// The snapshot and precomputed history index produced by one off-main scan pass.
struct StoreLoadResult: Sendable {
    let snapshot: StoreSnapshot
    let index: HistoryIndex
    let confirmedReactionIDs: [ReactionID]
    let revision: ScanRevision
    let pdfItemCount: Int
    let rootAuthorizationSnapshot: RootAuthorization.Snapshot
}

/// Serializes background store scans so at most one scan runs at a time and bursty
/// changes coalesce into at most one queued follow-up pass.
///
/// A scan is read against a revision of the history: `settledRevision` gives it once no
/// change of the history's own is under way, and `publish` refuses the result when a
/// change began meanwhile. A refused scan is asked for again, so what the store holds
/// after the change is always read.
actor StoreCoordinator {
    typealias Scanner = @Sendable (_ preparing: Bool) async -> (StoreSnapshot, HistoryIndex)

    private let store: ItemStore
    private let settledRevision: @MainActor @Sendable () async -> ScanRevision?
    private let scan: Scanner
    private let publish: @MainActor @Sendable (StoreLoadResult) -> Bool

    private var isScanning = false
    private var isStopped = false
    private var hasPendingScan = false
    private var pendingPreparing = false
    private var pendingConfirmedReactionIDs: [ReactionID] = []
    private var idleContinuations: [CheckedContinuation<Void, Never>] = []

    /// - Parameters:
    ///   - settledRevision: the revision a scan is read against, given once no change of
    ///     the history's own is under way; nil when the scan is no longer wanted.
    ///   - canPublish: whether a scan read against a revision may still be shown.
    init(
        store: ItemStore,
        scan: Scanner? = nil,
        settledRevision: @escaping @MainActor @Sendable () async -> ScanRevision? = { ScanRevision(mutationRevision: 0) },
        canPublish: @escaping @MainActor @Sendable (ScanRevision) -> Bool = { _ in true },
        onLoad: @escaping @MainActor @Sendable (StoreLoadResult) -> Void
    ) {
        self.store = store
        self.settledRevision = settledRevision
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
        enqueue(preparing: preparing, confirming: reactionID.map { [$0] } ?? [])
        guard !isScanning else { return }
        isScanning = true
        Task { await self.drainLoop() }
    }

    private func enqueue(preparing: Bool, confirming reactionIDs: [ReactionID]) {
        hasPendingScan = true
        pendingPreparing = pendingPreparing || preparing
        for reactionID in reactionIDs where !pendingConfirmedReactionIDs.contains(reactionID) {
            pendingConfirmedReactionIDs.append(reactionID)
        }
    }

    private func drainLoop() async {
        while hasPendingScan, !isStopped {
            guard let revision = await settledRevision(), !isStopped else {
                // No longer wanted: the history went on to another session.
                hasPendingScan = false
                pendingPreparing = false
                pendingConfirmedReactionIDs.removeAll()
                break
            }
            // File notifications and browser confirmations received while
            // waiting for an edit are all covered by the scan about to start.
            let preparing = pendingPreparing
            let confirmedIDs = pendingConfirmedReactionIDs
            hasPendingScan = false
            pendingPreparing = false
            pendingConfirmedReactionIDs.removeAll()
            let (snapshot, index) = await scan(preparing)
            let authSnapshot = store.rootAuthorizationSnapshot()
            guard !isStopped else { break }
            let result = StoreLoadResult(
                snapshot: snapshot, index: index, confirmedReactionIDs: confirmedIDs, revision: revision,
                pdfItemCount: index.countsByKind[.files, default: 0] > 0
                    ? index.listedItems.count(where: HistoryContents.isPDF) : 0,
                rootAuthorizationSnapshot: authSnapshot
            )
            if !(await publish(result)) {
                // A change overtook this reading: read the store again once it is done.
                enqueue(preparing: preparing, confirming: confirmedIDs)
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
