import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// The watcher that reloads the history when the store's folder changes from outside.
@MainActor
@Suite struct StoreWatcherTests {
    /// Waits, letting the main queue run, until `condition` holds or the time is up.
    ///
    /// The time counted is only the time this test is given the main queue: it is
    /// spent in pauses of 50 milliseconds, as many as `seconds` holds. The watcher
    /// reports on the main queue, and in the whole suite other tests hold it for
    /// seconds at a time while they lay out and draw windows; time on the clock would
    /// pass meanwhile with neither the watcher nor this test able to run.
    private func eventually(_ condition: () -> Bool, within seconds: Double = 5) async -> Bool {
        let pause = 0.05
        for _ in 0..<Int((seconds / pause).rounded(.up)) {
            if condition() { return true }
            try? await Task.sleep(for: .seconds(pause))
        }
        return condition()
    }

    @Test func aFileAddedInAReactionsFolderByAnotherProcessReachesTheHistory() async throws {
        let temporary = try TemporaryStore()
        let history = History(store: temporary.store)
        var reports = 0
        let watcher = try #require(StoreWatcher(directory: temporary.store.rootDirectory, latency: 0.05) {
            reports += 1
            history.reload()
        })
        // Another process stands in for the Finder: this one only watches.
        let copy = Process()
        copy.executableURL = URL(fileURLWithPath: "/bin/sh")
        copy.arguments = ["-c", "printf note > \"$0/❤️ Love/From the Finder.txt\"", temporary.store.rootDirectory.path(percentEncoded: false)]
        try copy.run()
        copy.waitUntilExit()

        #expect(await eventually { history.items.map(\.payload) == [.text("note")] })
        #expect(reports >= 1)
        withExtendedLifetime(watcher) {}
    }

    @Test func aFileDeletedOutsideTheApplicationLeavesTheHistory() async throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(Capture(content: .text("gone soon")), reaction: Reaction.standard[0], method: .drop)
        let history = History(store: temporary.store)
        #expect(history.items.count == 1)
        let watcher = try #require(StoreWatcher(directory: temporary.store.rootDirectory, latency: 0.05) { history.reload() })
        try FileManager.default.removeItem(at: temporary.store.fileURL(of: saved))
        #expect(await eventually { history.items.isEmpty })
        withExtendedLifetime(watcher) {}
    }

    @Test func internalTransientPathsAreIgnoredByTheWatcher() async throws {
        let temporary = try TemporaryStore()
        // Let fseventsd flush TemporaryStore() creation before starting a SinceNow stream.
        try await Task.sleep(for: .milliseconds(350))
        var reports = 0
        let watcher = try #require(StoreWatcher(directory: temporary.store.rootDirectory, latency: 0.05) {
            reports += 1
        })
        let incoming = temporary.store.rootDirectory.appending(path: ".incoming/staging-test", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        try Data("temp".utf8).write(to: incoming.appending(path: "part.txt"))
        try Data().write(to: temporary.store.rootDirectory.appending(path: ".DS_Store"))
        try Data().write(to: temporary.store.rootDirectory.appending(path: ".store.lock"))

        try await Task.sleep(for: .milliseconds(250))
        #expect(reports == 0)

        try Data("note".utf8).write(to: temporary.store.folder(of: Reaction.standard[1]).appending(path: "visible.txt"))
        #expect(await eventually { reports >= 1 })
        withExtendedLifetime(watcher) {}
    }

    @Test func pathAwareInitializerReportsRelativeNonInternalPaths() async throws {
        let temporary = try TemporaryStore()
        try await Task.sleep(for: .milliseconds(350))
        var deliveredPaths: [[String]] = []
        let watcher = try #require(StoreWatcher(directory: temporary.store.rootDirectory, latency: 0.05) { paths in
            deliveredPaths.append(paths)
        })

        let file = temporary.store.folder(of: Reaction.standard[1]).appending(path: "path-test.txt")
        try Data("hello".utf8).write(to: file)

        #expect(await eventually {
            deliveredPaths.flatMap { $0 }.contains { $0.precomposedStringWithCanonicalMapping.hasSuffix("path-test.txt") }
        })
        let allPaths = deliveredPaths.flatMap { $0 }
        #expect(allPaths.allSatisfy { !$0.hasPrefix("/") })
        withExtendedLifetime(watcher) {}
    }

    @Test func pauseBuffersChangesAndResumeCanFlushOrDiscard() async throws {
        let temporary = try TemporaryStore()
        try await Task.sleep(for: .milliseconds(350))
        var deliveredBatches: [[String]] = []
        let watcher = try #require(StoreWatcher(directory: temporary.store.rootDirectory, latency: 0.05) { paths in
            deliveredBatches.append(paths)
        })

        watcher.pause()
        try Data("one".utf8).write(to: temporary.store.folder(of: Reaction.standard[0]).appending(path: "paused-one.txt"))
        try Data("two".utf8).write(to: temporary.store.folder(of: Reaction.standard[1]).appending(path: "paused-two.txt"))
        try await Task.sleep(for: .milliseconds(250))
        #expect(deliveredBatches.isEmpty)

        watcher.resume(flushChanges: true)
        #expect(deliveredBatches.count == 1)
        let flushed = deliveredBatches[0].map(\.precomposedStringWithCanonicalMapping)
        #expect(flushed.contains { $0.hasSuffix("paused-one.txt") })
        #expect(flushed.contains { $0.hasSuffix("paused-two.txt") })

        deliveredBatches.removeAll()
        watcher.pause()
        try Data("three".utf8).write(to: temporary.store.folder(of: Reaction.standard[0]).appending(path: "discarded.txt"))
        try await Task.sleep(for: .milliseconds(250))
        #expect(deliveredBatches.isEmpty)

        watcher.resume(flushChanges: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(deliveredBatches.isEmpty)
        withExtendedLifetime(watcher) {}
    }
}
