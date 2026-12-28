// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Foundation
import LikeButtonCore
import LikeButtonHost
import OSLog

/// Owns the lifetime of one store activation, including activations of the same directory.
@MainActor
final class StoreSession {
    private nonisolated static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "store")
    typealias Scanner = @Sendable (ItemStore, Bool) async -> (StoreSnapshot, HistoryIndex)

    let id = UUID()
    let store: ItemStore
    private let indexing: any StoreIndexing
    private var indexWork: Task<Void, Never>?
    private var coordinator: StoreCoordinator?
    private var reloadRequest: Task<Void, Never>?
    private var watcher: StoreWatcher?
    private var mountedWatchers: [RootBindingID: StoreWatcher] = [:]
    private var preparation: Task<Void, Never>?
    private var media: MediaArchiveCoordinator?
    private var replicaAutoSync: ReplicaAutoSyncCoordinator?
    private var mountObserver: (any NSObjectProtocol)?
    private var pauseCount = 0
    private var reactionEditCount = 0
    private var reloadAfterEdit = false
    private var prepareAfterEdit = false
    private var isStopped = false

    init(store: ItemStore, indexing: any StoreIndexing, after teardown: Task<Void, Never>? = nil) {
        self.store = store
        self.indexing = indexing
        indexWork = teardown
    }

    /// Starts reading the store for `history` and `catalog`, both open on this session,
    /// and goes on reading it as it changes. A reading is shown in each only while it is
    /// still open on this session, and is read again when a change of the history's own
    /// overtakes it.
    func start(
        for history: History,
        catalog: ReactionCatalog,
        scan: Scanner?,
        onArtworkChange: @escaping @MainActor @Sendable () -> Void = {},
        onLoad: @escaping @MainActor @Sendable (StoreLoadResult) -> Void = { _ in }
    ) {
        precondition(history.session === self && catalog.session === self, "A session starts for a history and a catalog open on it.")
        let store = self.store
        let prepare = Task.detached(priority: .userInitiated) {
            do {
                try store.prepareReactions()
            } catch {
                Self.logger.error("The reaction folders could not be made: \(String(describing: error), privacy: .public)")
            }
            // What is kept for the store outside it follows its identity, which a store the
            // application opens for the first time, or a copy, is given now.
            do {
                try store.establishIdentity()
            } catch {
                Self.logger.error("The store could not be given an identity: \(String(describing: error), privacy: .public)")
            }
            store.removeAbandonedStaging(olderThan: 60 * 60)
        }
        let preparation = Task { [weak self] in
            await prepare.value
            guard let self, !self.isStopped else { return }
            self.watcher = StoreWatcher(directory: store.rootDirectory) { [weak self] changes in
                guard let self, !self.isStopped else { return }
                if changes.artworkMayHaveChanged { onArtworkChange() }
                if changes.shouldReload { self.requestReload(preparing: true) }
            }
            self.refreshMountedWatchers()
            if self.pauseCount > 0 {
                self.watcher?.pause()
                for mounted in self.mountedWatchers.values { mounted.pause() }
            }
            if self.watcher == nil { Self.logger.error("The store directory could not be watched for changes.") }
            if !StoreCatalogCache.isTemporaryDirectoryPath(
                StoreLocation.comparablePath(of: store.rootDirectory.resolvingSymlinksInPath()),
                environment: ProcessInfo.processInfo.environment
            ) {
                self.replicaAutoSync = ReplicaAutoSyncCoordinator(store: store)
                self.mountObserver = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didMountNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] notification in
                    let mountedURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
                    Task { @MainActor [weak self] in
                        self?.notifyVolumeMountedForReplication(volumeURL: mountedURL)
                    }
                }
            }
            if let queue = PendingMediaQueue.defaultQueue(for: store.rootDirectory) {
                self.media = MediaArchiveCoordinator(
                    queue: queue,
                    downloader: .background,
                    onItemsDidChange: { [weak self] _, reaction in
                        Task { @MainActor [weak self] in
                            self?.requestReload(preparing: true, confirming: reaction.id)
                            self?.notifyCaptureCompletedForReplication(reactionID: reaction.id, upgraded: true)
                        }
                    },
                    receiptLog: CaptureReceiptLog.defaultLog(for: store.rootDirectory)
                )
                self.drainPendingMedia()
            }
        }
        self.preparation = preparation
        let scanner: StoreCoordinator.Scanner?
        if let scan {
            scanner = { preparing in await scan(store, preparing) }
        } else {
            scanner = nil
        }
        let id = self.id
        coordinator = StoreCoordinator(store: store, scan: scanner, settledRevision: { [weak self, weak history] in
            await preparation.value
            guard let self, !self.isStopped, let history else { return nil }
            guard let mutationRevision = await history.settledScanRevision(for: id) else { return nil }
            return ScanRevision(
                mutationRevision: mutationRevision,
                mountedGenerations: self.store.mountedRootGenerations
            )
        }, canPublish: { [weak self, weak history] revision in
            guard let self, !self.isStopped, let history else { return false }
            return history.acceptsScan(
                sessionID: id,
                revision: revision.mutationRevision,
                mountedGenerations: revision.mountedGenerations
            )
        }, onLoad: { [weak self, weak history, weak catalog] result in
            if let catalog, catalog.session === self {
                catalog.apply(result.snapshot, counts: result.index.countsByReaction)
            }
            history?.apply(
                result.snapshot,
                index: result.index,
                pdfItemCount: result.pdfItemCount,
                rootAuthorizationSnapshot: result.rootAuthorizationSnapshot
            )
            onLoad(result)
            self?.index(result.snapshot)
        })
        requestReload()
    }

    func requestReload(preparing: Bool = false, confirming reactionID: ReactionID? = nil) {
        guard !isStopped, let coordinator else { return }
        refreshMountedWatchers()
        if reactionEditCount > 0, reactionID == nil {
            reloadAfterEdit = true
            prepareAfterEdit = prepareAfterEdit || preparing
            return
        }
        reloadRequest = Task {
            await coordinator.requestReload(preparing: preparing, confirming: reactionID)
        }
    }

    private var probingMountedWatcherIDs: Set<RootBindingID> = []

    /// Synchronizes local FSEvents watchers for active mounted `library` roots (probing volume
    /// locality off `MainActor` on each binding's isolated `RootIOExecutor` lane so a hung NAS
    /// mount can never block the UI thread).
    private func refreshMountedWatchers() {
        guard !isStopped else { return }
        let activeBindings = store.mountedBindings()
        let activeIDs = Set(activeBindings.map(\.bindingID))
        for (id, existing) in mountedWatchers where !activeIDs.contains(id) {
            existing.stop()
            mountedWatchers.removeValue(forKey: id)
        }
        probingMountedWatcherIDs.formIntersection(activeIDs)
        for binding in activeBindings where mountedWatchers[binding.bindingID] == nil && !probingMountedWatcherIDs.contains(binding.bindingID) {
            probingMountedWatcherIDs.insert(binding.bindingID)
            let bindingID = binding.bindingID
            let rootDirectory = binding.rootDirectory
            Task.detached(priority: .utility) { [weak self] in
                let isLocal: Bool = (try? RootIOExecutor.shared.perform(for: bindingID) {
                    (try? rootDirectory.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal != false
                }) ?? false
                await MainActor.run { [weak self] in
                    guard let self, !self.isStopped else { return }
                    self.probingMountedWatcherIDs.remove(bindingID)
                    guard isLocal, self.mountedWatchers[bindingID] == nil,
                          self.store.mountedBindings().contains(where: { $0.bindingID == bindingID })
                    else { return }
                    if let created = StoreWatcher(directory: rootDirectory, latency: 0.6, handler: { [weak self] changes in
                        guard let self, !self.isStopped, changes.shouldReload else { return }
                        self.requestReload(preparing: false)
                    }) {
                        if self.pauseCount > 0 { created.pause() }
                        self.mountedWatchers[bindingID] = created
                    }
                }
            }
        }
    }

    /// A setup can create, reorder and remove several folders. Fold file events during
    /// the edit into its read-back, including events from Finder. A browser save that
    /// needs confirmation can still request its own scan.
    func beginReactionEdit() {
        reactionEditCount += 1
    }

    func endReactionEdit() {
        reactionEditCount -= 1
        guard reactionEditCount == 0, reloadAfterEdit else { return }
        let preparing = prepareAfterEdit
        reloadAfterEdit = false
        prepareAfterEdit = false
        requestReload(preparing: preparing)
    }

    func waitUntilIdle() async {
        await reloadRequest?.value
        await coordinator?.waitUntilIdle()
    }

    func drainPendingMedia() {
        guard let media else { return }
        let path = NativeMessagingHost.storePath(of: store.rootDirectory)
        Task { await media.requestDrain(storePath: path) }
    }

    func retryPendingMedia(jobID: String? = nil) {
        guard let media else { return }
        let path = NativeMessagingHost.storePath(of: store.rootDirectory)
        Task { await media.retryNow(jobID: jobID, storePath: path) }
    }

    /// Schedules an opt-in, event-driven debounced replica delivery pass after a finalized capture
    /// or deferred media upgrade (zero background polling).
    func notifyCaptureCompletedForReplication(reactionID: ReactionID? = nil, upgraded: Bool = false) {
        guard !isStopped, let replicaAutoSync else { return }
        let trigger: ReplicaAutoSyncCoordinator.Trigger = upgraded
            ? .mediaUpgraded(reactionID: reactionID)
            : .captureCompleted(reactionID: reactionID)
        Task { await replicaAutoSync.notify(trigger) }
    }

    /// Schedules an opt-in, event-driven debounced replica delivery pass when an external volume mounts.
    func notifyVolumeMountedForReplication(volumeURL: URL? = nil) {
        guard !isStopped, let replicaAutoSync else { return }
        let path = volumeURL?.nativePath
        Task { await replicaAutoSync.notify(.volumeMounted(volumePath: path)) }
    }

    func pauseWatcher() {
        guard !isStopped else { return }
        pauseCount += 1
        guard pauseCount == 1 else { return }
        watcher?.pause()
        for mounted in mountedWatchers.values { mounted.pause() }
        enqueueIndexWork { await $0.pause() }
    }

    func resumeWatcher(flushChanges: Bool) {
        guard !isStopped, pauseCount > 0 else { return }
        pauseCount -= 1
        guard pauseCount == 0 else { return }
        watcher?.resume(flushChanges: flushChanges)
        for mounted in mountedWatchers.values { mounted.resume(flushChanges: flushChanges) }
        enqueueIndexWork { await $0.resume() }
    }

    func index(_ snapshot: StoreSnapshot) {
        guard !isStopped else { return }
        let store = self.store
        enqueueIndexWork {
            do {
                try await $0.update(
                    snapshot,
                    of: store,
                    rootCoverages: snapshot.rootCoverages,
                    explicitRemovals: []
                )
            } catch {
                Self.logger.error("The store's index could not be updated: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func enqueueIndexWork(_ operation: @escaping @Sendable (any StoreIndexing) async -> Void) {
        let previous = indexWork
        let indexing = self.indexing
        indexWork = Task {
            await previous?.value
            await operation(indexing)
        }
    }

    @discardableResult
    func stop() -> Task<Void, Never>? {
        guard !isStopped else { return indexWork }
        isStopped = true
        watcher?.stop()
        watcher = nil
        for mounted in mountedWatchers.values { mounted.stop() }
        mountedWatchers.removeAll()
        if let media { Task { await media.stop() } }
        media = nil
        if let mountObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(mountObserver)
            self.mountObserver = nil
        }
        if let replicaAutoSync { Task { await replicaAutoSync.stop() } }
        replicaAutoSync = nil
        let coordinator = self.coordinator
        let preparation = self.preparation
        enqueueIndexWork { indexing in
            await coordinator?.stop()
            await preparation?.value
            await indexing.stop()
        }
        return indexWork
    }
}
