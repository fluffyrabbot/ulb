import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct StoreCoordinatorTests {
    private actor ScanGate {
        var scanCount = 0
        var activeScans = 0
        var peakConcurrent = 0
        var preparingFlags: [Bool] = []
        private var releasedScans = 0
        private var firstIndividuallyReleased: Int?
        private var startWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        private var releaseWaiters: [(index: Int, continuation: CheckedContinuation<Void, Never>)] = []

        func begin(preparing: Bool) async -> Int {
            scanCount += 1
            let number = scanCount
            activeScans += 1
            peakConcurrent = max(peakConcurrent, activeScans)
            preparingFlags.append(preparing)

            var remaining: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
            for waiter in startWaiters {
                if scanCount >= waiter.target {
                    waiter.continuation.resume()
                } else {
                    remaining.append(waiter)
                }
            }
            startWaiters = remaining

            if releasedScans < number, number < (firstIndividuallyReleased ?? Int.max) {
                await withCheckedContinuation { continuation in
                    releaseWaiters.append((number, continuation))
                }
            }
            return number
        }

        func finish() {
            activeScans = max(0, activeScans - 1)
        }

        func waitForScanStarted(_ target: Int) async {
            if scanCount >= target { return }
            await withCheckedContinuation { startWaiters.append((target, $0)) }
        }

        func allowStartingAt(_ number: Int) {
            firstIndividuallyReleased = number
            let ready = releaseWaiters.filter { $0.index >= number }
            releaseWaiters.removeAll { $0.index >= number }
            for waiter in ready { waiter.continuation.resume() }
        }

        func allowUpTo(_ limit: Int) {
            releasedScans = max(releasedScans, limit)
            var remaining: [(index: Int, continuation: CheckedContinuation<Void, Never>)] = []
            for waiter in releaseWaiters {
                if waiter.index <= releasedScans {
                    waiter.continuation.resume()
                } else {
                    remaining.append(waiter)
                }
            }
            releaseWaiters = remaining
        }
    }

    @Test func burstyReloadsWhileScanningCoalesceIntoSingleFollowUpPass() async throws {
        let gate = ScanGate()
        let reactions = Reaction.standard
        let snapshot = StoreSnapshot(reactions: reactions, groups: [], items: [])
        let emptyIndex = HistoryIndex(items: [], externalReactionIDs: [])

        var deliveries: [StoreLoadResult] = []
        let coordinator = StoreCoordinator(
            store: ItemStore(rootDirectory: URL(filePath: "/tmp")),
            scan: { preparing in
                _ = await gate.begin(preparing: preparing)
                await gate.finish()
                return (snapshot, emptyIndex)
            },
            onLoad: { result in
                deliveries.append(result)
            }
        )

        await coordinator.requestReload(preparing: false, confirming: reactions[0].id)
        await gate.waitForScanStarted(1)

        // While scan #1 is held open, bursty requests must coalesce into one follow-up pass.
        await coordinator.requestReload(preparing: false, confirming: reactions[1].id)
        await coordinator.requestReload(preparing: true, confirming: reactions[0].id)
        await coordinator.requestReload(preparing: false, confirming: reactions[2].id)
        await coordinator.requestReload(preparing: false, confirming: reactions[1].id)

        await gate.allowUpTo(2)
        await coordinator.waitUntilIdle()

        #expect(await gate.peakConcurrent == 1)
        #expect(await gate.scanCount == 2)
        #expect(await gate.preparingFlags == [false, true])
        #expect(deliveries.count == 2)
        #expect(deliveries[0].confirmedReactionIDs == [reactions[0].id])
        #expect(deliveries[1].confirmedReactionIDs == [reactions[1].id, reactions[0].id, reactions[2].id])
    }

    @Test func requestsDuringAnEditShareOneScanWithoutLosingBrowserConfirmations() async {
        let gate = ScanGate()
        let ids = Reaction.standard.map(\.id)
        let snapshot = StoreSnapshot(reactions: Reaction.standard, groups: [], items: [])
        var deliveries: [StoreLoadResult] = []
        let reads = ScanGate()
        await reads.allowUpTo(.max)
        let coordinator = StoreCoordinator(
            store: ItemStore(rootDirectory: URL(filePath: "/tmp")),
            scan: { preparing in
                _ = await reads.begin(preparing: preparing)
                await reads.finish()
                return (snapshot, HistoryIndex(items: [], externalReactionIDs: []))
            },
            settledRevision: {
                _ = await gate.begin(preparing: false)
                await gate.finish()
                return ScanRevision(mutationRevision: 3)
            },
            onLoad: { deliveries.append($0) }
        )
        await coordinator.requestReload(confirming: ids[0])
        await gate.waitForScanStarted(1)
        await coordinator.requestReload(preparing: true)
        await coordinator.requestReload(confirming: ids[1])
        await coordinator.requestReload(confirming: ids[0])
        await gate.allowUpTo(.max)
        await coordinator.waitUntilIdle()

        #expect(await reads.preparingFlags == [true])
        #expect(deliveries.count == 1)
        #expect(deliveries.first?.confirmedReactionIDs == [ids[0], ids[1]])
    }

    @Test func realStoreScanBuildsOffMainIndexAndStopIgnoresFurtherReloads() async throws {
        let temporary = try TemporaryStore()
        let reactions = Reaction.standard
        try temporary.store.save(
            Capture(content: .text("first note"), pageTitle: "Initial Note"),
            reaction: reactions[0], method: .clipboard, date: Date(timeIntervalSince1970: 1_800_000_000)
        )

        var deliveries: [StoreLoadResult] = []
        let coordinator = StoreCoordinator(store: temporary.store) { result in
            deliveries.append(result)
        }

        await coordinator.requestReload(preparing: false, confirming: reactions[0].id)
        await coordinator.waitUntilIdle()

        let last = try #require(deliveries.last)
        #expect(last.snapshot.items.count == 1)
        #expect(last.index.titlesByID[last.snapshot.items[0].id] == "Initial Note")
        #expect(last.index.foldedSearchableTextByID[last.snapshot.items[0].id]?.contains("initial note") == true)

        let history = History(store: temporary.store, snapshot: StoreSnapshot(reactions: reactions, groups: [], items: []))
        history.apply(last.snapshot, index: last.index)
        await history.waitUntilShown()
        #expect(history.items.count == 1)
        #expect(history.visibleItems.first?.id == last.snapshot.items[0].id)

        await coordinator.stop()
        let countBeforeStoppedReload = deliveries.count
        await coordinator.requestReload(preparing: false)
        await coordinator.waitUntilIdle()
        #expect(deliveries.count == countBeforeStoppedReload)
    }
    @Test func returningToTheSameDirectoryRejectsTheFirstActivationsInFlightScan() async throws {
        let first = try TemporaryStore()
        let second = try TemporaryStore()
        let (preferences, cleanup) = try temporaryPreferences()
        defer { cleanup() }

        let reaction = Reaction.standard[0]
        let oldItem = try first.store.save(Capture(content: .text("first activation")), reaction: reaction, method: .drop)
        let old = first.store.snapshot(preparing: false)
        let newItem = try first.store.save(Capture(content: .text("current activation")), reaction: reaction, method: .drop)
        try FileManager.default.removeItem(at: first.store.fileURL(of: oldItem))
        let current = first.store.snapshot(preparing: false)
        let other = second.store.snapshot(preparing: false)
        let firstDirectory = first.store.rootDirectory
        let gate = ScanGate()
        let parts = ApplicationParts(
            storeDirectory: firstDirectory, settings: first.settings, preferences: preferences,
            scanStore: { store, preparing in
                let snapshot: StoreSnapshot
                if store.rootDirectory == firstDirectory {
                    let number = await gate.begin(preparing: preparing)
                    await gate.finish()
                    snapshot = number == 1 ? old : current
                } else {
                    snapshot = other
                }
                return (snapshot, HistoryIndex(items: snapshot.items, externalReactionIDs: []))
            }
        )
        defer { parts.stop() }

        let firstActivation = parts.session
        await gate.waitForScanStarted(1)
        let staleDrag = parts.history.draggedItemsData(startingAt: newItem)
        parts.history.beginDiscordSend(for: [oldItem])
        #expect(parts.history.pendingDiscordSend?.sessionID == firstActivation.id)
        parts.switchStore(to: second.store.rootDirectory)
        await parts.session.waitUntilIdle()
        #expect(parts.history.pendingDiscordSend == nil)
        parts.switchStore(to: firstDirectory)
        // Release A2 while A1 remains suspended.
        await gate.allowStartingAt(2)
        await parts.session.waitUntilIdle()
        #expect(parts.history.sessionID != firstActivation.id)
        #expect(parts.history.items.map(\.id) == [newItem.id])
        #expect(parts.history.items(inDraggedItemsData: staleDrag).isEmpty)

        await gate.allowUpTo(Int.max)
        await firstActivation.waitUntilIdle()
        #expect(parts.history.items.map(\.id) == [newItem.id])
    }

    /// A reading of the store that a History change overtook is read again once the
    /// change is done, even when the change itself asks for no reading.
    @Test func aReadingOvertakenByAChangeIsReadAgain() async throws {
        let temporary = try TemporaryStore()
        let (preferences, cleanup) = try temporaryPreferences()
        defer { cleanup() }
        let reaction = Reaction.standard[0]
        let first = try temporary.store.save(Capture(content: .text("first")), reaction: reaction, method: .drop)
        let gate = ScanGate()
        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory, settings: temporary.settings, preferences: preferences,
            scanStore: { store, preparing in
                _ = await gate.begin(preparing: preparing)
                await gate.finish()
                let snapshot = store.snapshot(preparing: preparing, digestingContent: true)
                return (snapshot, HistoryIndex(items: snapshot.items, externalReactionIDs: [], contentDigests: snapshot.contentDigests))
            }
        )
        defer { parts.stop() }
        // Only the readings this test asks for.
        parts.session.pauseWatcher()
        await gate.allowUpTo(1)
        await parts.session.waitUntilIdle()
        #expect(parts.history.items.map(\.id) == [first.id])

        let second = try temporary.store.save(Capture(content: .text("second")), reaction: reaction, method: .drop)
        parts.requestStoreReload()
        await gate.waitForScanStarted(2)
        // A change that alters nothing, and so asks for no reading, while the store is read.
        let changed = try await parts.history.changeStore(sessionID: nil, { _ in false }, reloadingWhere: { $0 })
        #expect(!changed)
        await gate.allowUpTo(Int.max)
        await parts.session.waitUntilIdle()
        #expect(Set(parts.history.items.map(\.id)) == [first.id, second.id])
    }

}
