// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// Opt-in, strictly event-driven debounced auto-replication coordinator (`M3a`).
///
/// Zero periodic polling timers: work is scheduled ONLY in direct response to terminal capture
/// completions, deferred media upgrades, or external volume mount events. Multiple rapid events
/// coalesce into one debounced off-main delivery pass targeting only non-paused replicas with
/// `autoReplicateOnCapture == true`.
package actor ReplicaAutoSyncCoordinator {
    package enum Trigger: Sendable, Equatable {
        case captureCompleted(reactionID: ReactionID?)
        case mediaUpgraded(reactionID: ReactionID?)
        case volumeMounted(volumePath: String?)
    }

    private let store: ItemStore
    private let bindingStore: RootBindingStore
    private let journal: ReplicaJournalStore
    private let pendingQueueProvider: @Sendable (URL) -> PendingMediaQueue?
    private let debounceNanoseconds: UInt64
    private let onCompleted: (@Sendable ([ReplicaDeliveryReport]) -> Void)?

    private var isStopped = false
    private var debounceTask: Task<Void, Never>?
    private var pendingReactionIDs: Set<ReactionID> = []
    private var needsAllReplicas = false

    package init(
        store: ItemStore,
        bindingStore: RootBindingStore = .defaultStore(),
        journal: ReplicaJournalStore = .defaultStore(),
        pendingQueueProvider: @escaping @Sendable (URL) -> PendingMediaQueue? = { PendingMediaQueue.defaultQueue(for: $0) },
        debounceNanoseconds: UInt64 = 1_500_000_000,
        onCompleted: (@Sendable ([ReplicaDeliveryReport]) -> Void)? = nil
    ) {
        self.store = store
        self.bindingStore = bindingStore
        self.journal = journal
        self.pendingQueueProvider = pendingQueueProvider
        self.debounceNanoseconds = debounceNanoseconds
        self.onCompleted = onCompleted
    }

    /// Coalesces an event trigger into a single debounced one-shot flush.
    package func notify(_ trigger: Trigger) {
        guard !isStopped else { return }
        switch trigger {
        case .captureCompleted(let reactionID), .mediaUpgraded(let reactionID):
            if let reactionID {
                pendingReactionIDs.insert(reactionID)
            } else {
                needsAllReplicas = true
            }
        case .volumeMounted:
            needsAllReplicas = true
        }

        debounceTask?.cancel()
        let delay = debounceNanoseconds
        debounceTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled, let self else { return }
            _ = await self.flushPendingTriggers()
        }
    }

    /// Immediately flushes all opt-in, non-paused, currently reachable replicas for this store.
    @discardableResult
    package func flushNow() async -> [ReplicaDeliveryReport] {
        guard !isStopped else { return [] }
        debounceTask?.cancel()
        debounceTask = nil
        needsAllReplicas = true
        return await flushPendingTriggers()
    }

    /// Stops any pending debounced sync and prevents future work.
    package func stop() {
        isStopped = true
        debounceTask?.cancel()
        debounceTask = nil
        pendingReactionIDs.removeAll()
        needsAllReplicas = false
    }

    private func flushPendingTriggers() async -> [ReplicaDeliveryReport] {
        guard !isStopped else { return [] }
        let checkAll = needsAllReplicas
        let reactionFilter = pendingReactionIDs
        needsAllReplicas = false
        pendingReactionIDs.removeAll()
        debounceTask = nil

        guard let storeID = store.identity else { return [] }
        let candidates = bindingStore.replicas(for: storeID).filter { binding in
            guard !binding.isPaused && binding.autoReplicateOnCapture else { return false }
            if checkAll { return true }
            return reactionFilter.contains(binding.reactionID)
        }
        guard !candidates.isEmpty else { return [] }

        let store = self.store
        let journal = self.journal
        let queue = pendingQueueProvider(store.rootDirectory)
        let storePath = NativeMessagingHost.storePath(of: store.rootDirectory)
        let pendingIDs = Set(
            (queue?.jobs() ?? [])
                .filter { $0.storePath == storePath }
                .map(\.placeholderItemIdentifier)
        )

        let reports = await Task.detached(priority: .utility) { () -> [ReplicaDeliveryReport] in
            var results: [ReplicaDeliveryReport] = []
            for binding in candidates {
                // Skip offline destinations quietly so disconnected external drives never spam errors;
                // the next NSWorkspace.didMountNotification or capture event will catch them up.
                let isReachable: Bool = (try? RootIOExecutor.shared.perform(for: binding.bindingID) {
                    FileManager.default.fileExists(atPath: binding.destinationRootDirectory.nativePath)
                }) ?? false
                guard isReachable else { continue }
                let report = ReplicaDeliveryEngine.deliver(
                    for: store,
                    binding: binding,
                    journal: journal,
                    pendingItemIDs: pendingIDs
                )
                results.append(report)
            }
            return results
        }.value

        if !reports.isEmpty {
            onCompleted?(reports)
        }
        return reports
    }
}
