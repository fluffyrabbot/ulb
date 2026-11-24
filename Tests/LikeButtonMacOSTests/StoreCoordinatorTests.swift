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

            if releasedScans < number {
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
        #expect(history.items.count == 1)
        #expect(history.visibleItems.first?.id == last.snapshot.items[0].id)

        await coordinator.stop()
        let countBeforeStoppedReload = deliveries.count
        await coordinator.requestReload(preparing: false)
        await coordinator.waitUntilIdle()
        #expect(deliveries.count == countBeforeStoppedReload)
    }
}
