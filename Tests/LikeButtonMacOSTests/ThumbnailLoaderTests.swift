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

    private static func sampleImage() -> NSImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.addRepresentation(rep)
        return image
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
        let loader = ThumbnailLoader(maxConcurrentLoads: 2) { _, _, _ in
            await probe.begin()
            await withTaskCancellationHandler {
                await probe.waitForRelease()
            } onCancel: {
                Task { await probe.recordCancel() }
            }
            await probe.end()
            return Task.isCancelled ? nil : ThumbnailLoader.LoadedThumbnail(image: image, ink: nil)
        }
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
        if case .unavailable = loader.cachedState(of: fileB, side: 120, modified: fixedDate) {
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
        let loader = ThumbnailLoader { _, _, _ in
            generatorCalls += 1
            return nil
        }

        #expect(await loader.load(of: file, side: 120, scale: 2, modified: fixedDate) == nil)
        #expect(generatorCalls == 1)
        if case .unavailable = loader.cachedState(of: file, side: 120, modified: fixedDate) {
        } else {
            Issue.record("Expected negative cache entry after confirmed unavailable result")
        }

        #expect(await loader.load(of: file, side: 120, scale: 2, modified: fixedDate) == nil)
        #expect(generatorCalls == 1)

        loader.clearCache()
        if case .miss = loader.cachedState(of: file, side: 120, modified: fixedDate) {
        } else {
            Issue.record("Expected cache miss after clearCache()")
        }
    }
}
