import AppKit
import Foundation
import Testing
@testable import LikeButtonMacOS

@MainActor
@Suite struct ThumbnailLoaderTests {
    private actor LoadProbe {
        var calls = 0
        var active = 0
        var peakActive = 0
        var cancellations = 0
        private var permits = 0
        private var callWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        private var activeWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        private var cancelWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        private var releaseWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []

        func begin() {
            calls += 1
            active += 1
            peakActive = max(peakActive, active)
            resumeReady(&callWaiters, value: calls)
            resumeReady(&activeWaiters, value: active)
        }

        func end() {
            active = max(0, active - 1)
            resumeReady(&activeWaiters, value: active)
        }

        func recordCancel() {
            cancellations += 1
            resumeReady(&cancelWaiters, value: cancellations)
        }

        func waitForCalls(_ target: Int) async {
            if calls >= target { return }
            await withCheckedContinuation { continuation in
                callWaiters.append((target, continuation))
            }
        }

        func waitForCancellations(_ target: Int) async {
            if cancellations >= target { return }
            await withCheckedContinuation { continuation in
                cancelWaiters.append((target, continuation))
            }
        }

        func waitForActive(_ target: Int) async {
            if active >= target { return }
            await withCheckedContinuation { continuation in
                activeWaiters.append((target, continuation))
            }
        }

        func waitForRelease() async {
            if Task.isCancelled { return }
            if permits > 0 {
                permits -= 1
                return
            }
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled {
                        continuation.resume()
                    } else if permits > 0 {
                        permits -= 1
                        continuation.resume()
                    } else {
                        releaseWaiters.append((id, continuation))
                    }
                }
            } onCancel: {
                Task { await self.cancelWaiter(id: id) }
            }
        }

        func release(count: Int = 1) {
            for _ in 0..<count {
                if !releaseWaiters.isEmpty {
                    releaseWaiters.removeFirst().continuation.resume()
                } else {
                    permits += 1
                }
            }
        }

        private func cancelWaiter(id: UUID) {
            guard let index = releaseWaiters.firstIndex(where: { $0.id == id }) else { return }
            releaseWaiters.remove(at: index).continuation.resume()
        }

        private func resumeReady(_ list: inout [(target: Int, continuation: CheckedContinuation<Void, Never>)], value: Int) {
            var remaining: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
            for entry in list {
                if value >= entry.target {
                    entry.continuation.resume()
                } else {
                    remaining.append(entry)
                }
            }
            list = remaining
        }
    }

    private static func sampleImage(side: Int = 4) -> NSImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let image = NSImage(size: NSSize(width: side, height: side))
        image.addRepresentation(rep)
        return image
    }

    @Test func clearingCacheDiscardsLoadsFromEarlierGenerations() async throws {
        let temporary = try TemporaryStore()
        let file = temporary.directory.appending(component: "picture.png")
        try Data([1]).write(to: file)
        let probe = LoadProbe()
        let image = Self.sampleImage()
        let loader = ThumbnailLoader(generate: { _, _, _ in
            await probe.begin()
            await probe.waitForRelease()
            if Task.isCancelled { await probe.recordCancel() }
            await probe.end()
            return ThumbnailLoader.LoadedThumbnail(image: image, ink: nil)
        })
        let old = Task { await loader.load(of: file, side: 120, scale: 2) }
        await probe.waitForCalls(1)
        loader.clearCache()
        await probe.release()
        try #require(await old.value == nil)
        #expect(await probe.cancellations == 1)
        #expect(loader.cachedEntryCount == 0)
        let current = Task { await loader.load(of: file, side: 120, scale: 2) }
        await probe.waitForCalls(2)
        await probe.release()
        #expect(await current.value != nil)
        #expect(loader.cachedEntryCount == 1)
        if case .miss = loader.lookup(of: file, side: 120, scale: 1).state {
            // A changed pixel scale needs its own generation request.
        } else {
            Issue.record("Thumbnail cache reused an entry at a different scale")
        }
    }

    @Test func releasingLoaderReleasesCachedImages() async throws {
        let temporary = try TemporaryStore()
        let file = temporary.directory.appending(component: "picture.png")
        try Data([1]).write(to: file)
        var loader: ThumbnailLoader? = ThumbnailLoader(generate: { _, _, _ in
            ThumbnailLoader.LoadedThumbnail(image: Self.sampleImage(), ink: nil)
        })
        weak var image: NSImage?
        image = await loader?.thumbnail(of: file, side: 120, scale: 1)
        _ = await loader?.thumbnail(of: file, side: 120, scale: 2)
        #expect(loader?.cachedEntryCount == 2)
        #expect(image != nil)
        loader = nil
        #expect(image == nil)
    }

    @Test func evictedFilesUseFallbackEvenWithCachedArtworkAndThumbnail() async throws {
        let temporary = try TemporaryStore()
        let file = temporary.directory.appending(component: "picture.png")
        let image = Self.sampleImage()
        let bitmap = try #require(image.representations.first as? NSBitmapImageRep)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: file)
        @MainActor final class Availability {
            var isDataless = false
        }
        let availability = Availability()
        let loader = ThumbnailLoader(isDataless: { _ in availability.isDataless }, generate: { _, _, _ in
            #expect(!availability.isDataless)
            return ThumbnailLoader.LoadedThumbnail(image: image, ink: nil)
        })
        #expect(await loader.load(of: file, side: 120, scale: 2) != nil)
        #expect(ReactionArtwork.image(of: .picture(file), side: 36).accessibilityDescription != "•")
        availability.isDataless = true
        #expect(await loader.load(of: file, side: 120, scale: 2) == nil)
        #expect(ReactionArtwork.image(of: .picture(file), side: 36, isDataless: { _ in true }).accessibilityDescription == "•")
    }

    @Test func concurrentLoadsCoalesceCancelOnlyWithLastWaiterAndCapConcurrency() async throws {
        let temporary = try TemporaryStore()
        let fileA = temporary.directory.appending(path: "a.png")
        let fileB = temporary.directory.appending(path: "b.png")
        let fileC = temporary.directory.appending(path: "c.png")
        let fileD = temporary.directory.appending(path: "d.png")
        for url in [fileA, fileB, fileC, fileD] { try Data([1]).write(to: url) }
        let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)

        let probe = LoadProbe()
        let image = Self.sampleImage()
        let loader = ThumbnailLoader(maxConcurrentLoads: 2, generate: { _, _, _ in
            await probe.begin()
            await withTaskCancellationHandler {
                await probe.waitForRelease()
            } onCancel: {
                Task { await probe.recordCancel() }
            }
            await probe.end()
            return Task.isCancelled ? nil : ThumbnailLoader.LoadedThumbnail(image: image, ink: nil)
        })
        #expect(loader.totalCostLimit == 128 * 1024 * 1024)

        // Coalesce two waiters on fileA; cancelling only one keeps the shared work alive.
        let waiter1 = Task { await loader.load(of: fileA, side: 120, scale: 2, modified: fixedDate) }
        await probe.waitForCalls(1)
        let waiter2 = Task { await loader.load(of: fileA, side: 120, scale: 2, modified: fixedDate) }
        await Task.yield()
        #expect(await probe.calls == 1)

        waiter1.cancel()
        #expect(await waiter1.value == nil)
        #expect(await probe.cancellations == 0)

        await probe.release()
        let secondResult = await waiter2.value
        #expect(secondResult != nil)
        #expect(await probe.calls == 1)

        // Cancelling the sole waiter cancels the generator and avoids negative caching.
        let soloCancelled = Task { await loader.load(of: fileB, side: 120, scale: 2, modified: fixedDate) }
        await probe.waitForCalls(2)
        soloCancelled.cancel()
        #expect(await soloCancelled.value == nil)
        await probe.waitForCancellations(1)
        #expect(await probe.cancellations == 1)
        if case .unavailable = loader.lookup(of: fileB, side: 120, scale: 2, modified: fixedDate).state {
            Issue.record("Cancelled load must not populate negative cache")
        }

        // Concurrency gate caps active loads at 2.
        let tB = Task { await loader.load(of: fileB, side: 120, scale: 2, modified: fixedDate) }
        let tC = Task { await loader.load(of: fileC, side: 120, scale: 2, modified: fixedDate) }
        let tD = Task { await loader.load(of: fileD, side: 120, scale: 2, modified: fixedDate) }
        await probe.waitForActive(2)
        await Task.yield()
        #expect(await probe.peakActive == 2)
        #expect(await probe.calls <= 4)

        await probe.release(count: 2)
        await probe.waitForCalls(5)
        await probe.release(count: 1)
        _ = await (tB.value, tC.value, tD.value)
        #expect(await probe.peakActive == 2)
    }

    @Test func missingThumbnailIsNegativelyCachedUntilCleared() async throws {
        let temporary = try TemporaryStore()
        let file = temporary.directory.appending(path: "doc.bin")
        try Data([1, 2, 3]).write(to: file)
        let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)

        var generatorCalls = 0
        let loader = ThumbnailLoader(generate: { _, _, _ in
            generatorCalls += 1
            return nil
        })

        #expect(await loader.load(of: file, side: 120, scale: 2, modified: fixedDate) == nil)
        #expect(generatorCalls == 1)
        if case .unavailable = loader.lookup(of: file, side: 120, scale: 2, modified: fixedDate).state {
        } else {
            Issue.record("Expected negative cache entry after confirmed unavailable result")
        }

        #expect(await loader.load(of: file, side: 120, scale: 2, modified: fixedDate) == nil)
        #expect(generatorCalls == 1)

        loader.clearCache()
        if case .miss = loader.lookup(of: file, side: 120, scale: 2, modified: fixedDate).state {
        } else {
            Issue.record("Expected cache miss after clearCache()")
        }
    }

    @Test func boundedLRUEvictsLeastRecentlyUsedUnderEntryCountLimit() async throws {
        let temporary = try TemporaryStore()
        let fileA = temporary.directory.appending(path: "a.png")
        let fileB = temporary.directory.appending(path: "b.png")
        let fileC = temporary.directory.appending(path: "c.png")
        for url in [fileA, fileB, fileC] { try Data([1]).write(to: url) }
        let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)

        var callsByFile: [URL: Int] = [:]
        let image = Self.sampleImage(side: 4) // 4 * 4 * 4 = 64 bytes
        let loader = ThumbnailLoader(maximumEntryCount: 2, maximumByteCost: 1024 * 1024, generate: { file, _, _ in
            callsByFile[file, default: 0] += 1
            return ThumbnailLoader.LoadedThumbnail(image: image, ink: nil)
        })
        #expect(loader.maximumEntryCount == 2)

        _ = await loader.load(of: fileA, side: 120, scale: 2, modified: fixedDate)
        _ = await loader.load(of: fileB, side: 120, scale: 2, modified: fixedDate)
        #expect(loader.cachedEntryCount == 2)
        #expect(loader.cachedByteCost == 128)

        // Touch A so B becomes least recently used.
        if case .hit = loader.lookup(of: fileA, side: 120, scale: 2, modified: fixedDate).state {
        } else {
            Issue.record("Expected cache hit for fileA")
        }

        // Loading C must evict B and keep A + C.
        _ = await loader.load(of: fileC, side: 120, scale: 2, modified: fixedDate)
        #expect(loader.cachedEntryCount == 2)
        #expect(loader.cachedByteCost == 128)
        if case .miss = loader.lookup(of: fileB, side: 120, scale: 2, modified: fixedDate).state {
        } else {
            Issue.record("Expected fileB to be evicted as LRU")
        }
        if case .hit = loader.lookup(of: fileA, side: 120, scale: 2, modified: fixedDate).state {
        } else {
            Issue.record("Expected fileA to remain cached")
        }
        if case .hit = loader.lookup(of: fileC, side: 120, scale: 2, modified: fixedDate).state {
        } else {
            Issue.record("Expected fileC to remain cached")
        }

        // Reloading B re-invokes generator and evicts A (since C was touched after A).
        _ = await loader.load(of: fileB, side: 120, scale: 2, modified: fixedDate)
        #expect(callsByFile[fileB] == 2)
        if case .miss = loader.lookup(of: fileA, side: 120, scale: 2, modified: fixedDate).state {
        } else {
            Issue.record("Expected fileA to be evicted after fileB reload")
        }
        #expect(loader.cachedEntryCount == 2)
    }

    @Test func boundedLRUEvictsUnderByteCostBudgetAndSkipsOversizedEntry() async throws {
        let temporary = try TemporaryStore()
        let fileA = temporary.directory.appending(path: "a.png")
        let fileB = temporary.directory.appending(path: "b.png")
        let fileC = temporary.directory.appending(path: "c.png")
        let fileD = temporary.directory.appending(path: "d.png")
        for url in [fileA, fileB, fileC, fileD] { try Data([1]).write(to: url) }
        let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)

        let image64 = Self.sampleImage(side: 4)    // 4 * 4 * 4 = 64 bytes
        let image256 = Self.sampleImage(side: 8)   // 8 * 8 * 4 = 256 bytes
        let image1024 = Self.sampleImage(side: 16) // 16 * 16 * 4 = 1024 bytes
        let imagesByFile: [URL: NSImage] = [
            fileA: image256,
            fileB: image64,
            fileC: image256,
            fileD: image1024,
        ]
        let loader = ThumbnailLoader(maximumEntryCount: 10, maximumByteCost: 320, generate: { file, _, _ in
            ThumbnailLoader.LoadedThumbnail(image: imagesByFile[file]!, ink: nil)
        })
        #expect(loader.maximumByteCost == 320)
        #expect(loader.totalCostLimit == 320)

        // A (256) + B (64) = 320 fits exactly in budget.
        _ = await loader.load(of: fileA, side: 120, scale: 2, modified: fixedDate)
        _ = await loader.load(of: fileB, side: 120, scale: 2, modified: fixedDate)
        #expect(loader.cachedEntryCount == 2)
        #expect(loader.cachedByteCost == 320)

        // C (256) exceeds 320, so LRU A (256) is evicted while B (64) + C (256) = 320 remain.
        _ = await loader.load(of: fileC, side: 120, scale: 2, modified: fixedDate)
        #expect(loader.cachedEntryCount == 2)
        #expect(loader.cachedByteCost == 320)
        if case .miss = loader.lookup(of: fileA, side: 120, scale: 2, modified: fixedDate).state {
        } else {
            Issue.record("Expected fileA to be evicted under byte cost budget")
        }
        if case .hit = loader.lookup(of: fileB, side: 120, scale: 2, modified: fixedDate).state {
        } else {
            Issue.record("Expected fileB to remain cached")
        }
        if case .hit = loader.lookup(of: fileC, side: 120, scale: 2, modified: fixedDate).state {
        } else {
            Issue.record("Expected fileC to remain cached")
        }

        // Oversized D (1024 > 320) still returns to the caller without blowing the cache budget.
        let oversized = await loader.load(of: fileD, side: 120, scale: 2, modified: fixedDate)
        #expect(oversized != nil)
        #expect(loader.cachedByteCost <= 320)
        if case .miss = loader.lookup(of: fileD, side: 120, scale: 2, modified: fixedDate).state {
        } else {
            Issue.record("Expected oversized entry not to be stored beyond byte budget")
        }
    }

    @Test func cancelledOffScreenRequestsCleanUpInFlightTasksWithoutLeaking() async throws {
        let temporary = try TemporaryStore()
        let files = (0..<5).map { temporary.directory.appending(path: "offscreen-\($0).png") }
        for url in files { try Data([1]).write(to: url) }
        let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)

        let probe = LoadProbe()
        let image = Self.sampleImage(side: 4)
        let loader = ThumbnailLoader(maxConcurrentLoads: 2, maximumEntryCount: 8, maximumByteCost: 4096, generate: { _, _, _ in
            await probe.begin()
            await withTaskCancellationHandler {
                await probe.waitForRelease()
            } onCancel: {
                Task { await probe.recordCancel() }
            }
            await probe.end()
            return Task.isCancelled ? nil : ThumbnailLoader.LoadedThumbnail(image: image, ink: nil)
        })

        let tasks = files.map { file in
            Task { await loader.load(of: file, side: 120, scale: 2, modified: fixedDate) }
        }
        await probe.waitForActive(2)
        #expect(loader.inFlightCount == 5)

        // Cancel all 5 off-screen tasks (2 active + 3 queued behind concurrency gate).
        for task in tasks { task.cancel() }
        for task in tasks {
            #expect(await task.value == nil)
        }
        await probe.waitForCancellations(2)
        #expect(loader.inFlightCount == 0)
        #expect(loader.cachedEntryCount == 0)

        // Subsequent load for a previously cancelled file succeeds cleanly without deadlock.
        let followUp = Task { await loader.load(of: files[0], side: 120, scale: 2, modified: fixedDate) }
        await probe.waitForCalls(3)
        await probe.release(count: 1)
        #expect(await followUp.value != nil)
        #expect(loader.inFlightCount == 0)
        #expect(loader.cachedEntryCount == 1)
    }
}
