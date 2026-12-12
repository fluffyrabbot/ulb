#if canImport(Darwin)
import Foundation
import Testing
@testable import LikeButtonCore

/// Reads of local files go to threads that never download from the cloud. A read that
/// never returns, as from a disk that stopped answering, must hold up no other read, and
/// whoever waits for one must be told, not left waiting.
@Suite struct LocalFileWorkerTests {
    /// A read that does not return until it is let go.
    private final class Gate: @unchecked Sendable {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        func hold() {
            started.signal()
            release.wait()
        }
    }

    /// Runs `body` on a thread of its own, as a shared queue may be busy with other tests.
    private func onItsOwnThread(_ body: @escaping @Sendable () -> Void) {
        Thread(block: body).start()
    }

    /// As the application's own worker is made.
    @Test func aReadThatNeverReturnsHoldsUpNoOther() throws {
        let worker = LocalFileWorker()
        let gate = Gate()
        onItsOwnThread { _ = try? worker.perform { gate.hold() } }
        #expect(gate.started.wait(timeout: .now() + 10) == .success)

        let start = Date()
        let answer = try worker.perform(deadline: 10) { 42 }
        #expect(answer == 42)
        #expect(Date().timeIntervalSince(start) < 5)
        gate.release.signal()
    }

    @Test func aReadNotDoneByItsDeadlineTimesOutAndOneNeverBegunIsNeverBegun() throws {
        let worker = LocalFileWorker(maximumThreadCount: 1)
        let gate = Gate()
        let stuck = DispatchSemaphore(value: 0)
        onItsOwnThread {
            #expect(throws: LocalFileReadError.timedOut) { try worker.perform(deadline: 0.5) { gate.hold() } }
            stuck.signal()
        }
        #expect(gate.started.wait(timeout: .now() + 10) == .success)
        #expect(stuck.wait(timeout: .now() + 10) == .success)

        // Behind the stuck read on the one thread, this one is given up before it begins.
        let ranLate = Recorder()
        #expect(throws: LocalFileReadError.timedOut) { try worker.perform(deadline: 0.3) { ranLate.mark() } }

        gate.release.signal()
        #expect(try worker.perform(deadline: 10) { "after" } == "after")
        #expect(!ranLate.isMarked)
    }

    @Test func aReadRunsWhereFilesAreNotDownloaded() throws {
        let installed = try LocalFileWorker(maximumThreadCount: 1).perform {
            getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        }
        #expect(installed == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }

    @Test func aLargeReadIsGivenLongerToFinish() {
        #expect(LocalFileWorker.deadline(forReading: 0) == LocalFileWorker.deadline)
        #expect(LocalFileWorker.deadline(forReading: 4_000_000_000) == LocalFileWorker.deadline + 1000)
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var marked = false
        func mark() { lock.withLock { marked = true } }
        var isMarked: Bool { lock.withLock { marked } }
    }
}
#endif
