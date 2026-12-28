// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Errors raised when reading a local file without faulting cloud-evicted (`SF_DATALESS`) bytes.
public enum LocalFileReadError: Error, LocalizedError, Equatable, Sendable {
    case datalessCloudFile
    case fileTooLarge(maximumBytes: Int)
    case notRegularFile
    case unreadable(String)
    /// The read did not finish within its deadline, as when the disk or cloud provider
    /// holding the file stops answering. Other reads go on meanwhile.
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .datalessCloudFile:
            "This file is stored in iCloud Drive and is not downloaded locally. Download it first before sharing."
        case .fileTooLarge(let maximumBytes):
            "This file exceeds the \(maximumBytes / (1024 * 1024)) MiB sharing limit."
        case .notRegularFile:
            "Only regular local files can be shared."
        case .unreadable(let reason):
            "The file could not be read: \(reason)"
        case .timedOut:
            "The file could not be read in time. The disk or cloud provider holding it may not be answering."
        }
    }
}

/// Detects iCloud Drive placeholders / dataless evicted files and requests non-blocking downloads.
public enum FileAvailability: Sendable {
    /// Returns true when the filesystem entry has the APFS/FileProvider `SF_DATALESS` flag
    /// (Darwin) or `FILE_ATTRIBUTE_OFFLINE` (Windows) set.
    public static func hasDatalessFlag(_ url: URL) -> Bool {
        #if canImport(Darwin)
        url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            var info = stat()
            guard lstat(path, &info) == 0 else { return false }
            return (info.st_flags & UInt32(SF_DATALESS)) != 0
        }
        #elseif os(Windows)
        SnapshotEntryCache.FileStat.of(url)?.hasDatalessFlag == true
        #else
        false
        #endif
    }

    /// Returns true when `url` is evicted/not downloaded and reading its contents would block or fault in cloud bytes.
    public static func isDataless(_ url: URL) -> Bool {
        #if canImport(Darwin)
        if hasDatalessFlag(url) { return true }
        let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        return values?.ubiquitousItemDownloadingStatus == .notDownloaded
        #elseif os(Windows)
        hasDatalessFlag(url)
        #else
        false
        #endif
    }

    /// Returns true when `url` lives inside a ubiquitous (iCloud Drive / FileProvider) container.
    public static func isUbiquitous(_ url: URL) -> Bool {
        #if canImport(Darwin)
        if FileManager.default.isUbiquitousItem(at: url) { return true }
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey])
        return values?.isUbiquitousItem == true
        #else
        false
        #endif
    }

    /// Returns the legacy `.filename.icloud` placeholder URL corresponding to `file`.
    public static func cloudPlaceholderURL(for file: URL) -> URL {
        file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).icloud")
    }

    /// Returns true when a legacy `.icloud` placeholder exists alongside where `file` would materialize.
    public static func hasCloudPlaceholder(for file: URL) -> Bool {
        FileManager.default.fileExists(atPath: cloudPlaceholderURL(for: file).path(percentEncoded: false))
    }

    /// Triggers an asynchronous download when `url` is ubiquitous, evicted, or backed by a `.icloud` placeholder.
    public static func requestDownloadIfUbiquitous(_ url: URL) {
        #if canImport(Darwin)
        guard isUbiquitous(url) || hasCloudPlaceholder(for: url) || hasDatalessFlag(url) else { return }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        #endif
    }

    /// Reads a regular file without requesting cloud materialization.
    public static func readLocalFileWithoutMaterializing(_ url: URL, maximumBytes: Int) throws -> Data {
        do {
            return try VerifiedPath.localData(url, limit: maximumBytes)
        } catch CocoaError.fileReadTooLarge {
            throw LocalFileReadError.fileTooLarge(maximumBytes: maximumBytes)
        } catch let error as LocalFileReadError {
            throw error
        } catch let error as POSIXError where error.code == .EDEADLK {
            throw LocalFileReadError.datalessCloudFile
        } catch let error as POSIXError where Self.isNotRegularFilePOSIXError(error) {
            throw LocalFileReadError.notRegularFile
        } catch {
            throw LocalFileReadError.unreadable(error.localizedDescription)
        }
    }

    /// Attempts a zero-copy APFS clone (`clonefile`) of a regular local file without faulting
    /// cloud-evicted (`SF_DATALESS`) bytes. Returns `true` if cloned, or `false` when the
    /// filesystem/volume does not support cloning so callers can fall back to copying.
    public static func cloneLocalFileWithoutMaterializing(
        from sourceURL: URL,
        to destinationURL: URL,
        maximumBytes: Int
    ) throws -> Bool {
        #if canImport(Darwin)
        try LocalFileWorker.shared.perform {
            try sourceURL.withUnsafeFileSystemRepresentation { sourcePath -> Bool in
                guard let sourcePath else {
                    throw LocalFileReadError.unreadable("Invalid source path.")
                }
                var info = stat()
                guard lstat(sourcePath, &info) == 0 else {
                    if errno == EDEADLK { throw LocalFileReadError.datalessCloudFile }
                    throw LocalFileReadError.unreadable(String(cString: strerror(errno)))
                }
                guard (info.st_mode & S_IFMT) == S_IFREG else {
                    throw LocalFileReadError.notRegularFile
                }
                guard (info.st_flags & UInt32(SF_DATALESS)) == 0 else {
                    throw LocalFileReadError.datalessCloudFile
                }
                if Int64(info.st_size) > Int64(maximumBytes) {
                    throw LocalFileReadError.fileTooLarge(maximumBytes: maximumBytes)
                }
                return try destinationURL.withUnsafeFileSystemRepresentation { destinationPath -> Bool in
                    guard let destinationPath else {
                        throw LocalFileReadError.unreadable("Invalid destination path.")
                    }
                    if Darwin.clonefile(sourcePath, destinationPath, UInt32(CLONE_NOFOLLOW)) == 0 {
                        return true
                    }
                    let code = errno
                    if code == EDEADLK {
                        throw LocalFileReadError.datalessCloudFile
                    }
                    return false
                }
            }
        }
        #else
        return false
        #endif
    }

    private static func isNotRegularFilePOSIXError(_ error: POSIXError) -> Bool {
        #if os(Windows)
        return error.code == .EINVAL
        #else
        return error.code == .EINVAL || error.code == .ELOOP
        #endif
    }
}

#if canImport(Darwin)
/// Reads local files on threads that never download a file from the cloud, which a
/// thread asks of the system for itself (`setiopolicy_np`).
///
/// A read that never returns, as from a disk or cloud provider that stopped answering,
/// holds only its own thread: up to `maximumThreadCount` reads run at once, each thread
/// taking the next waiting read as it comes free. Whoever asked for a read waits for it
/// until its deadline and is then told it timed out (`LocalFileReadError.timedOut`); a
/// read not yet begun by then is never begun.
final class LocalFileWorker: @unchecked Sendable {
    static let shared = LocalFileWorker()
    private static let workerThreadKey = "com.memorysynchub.universal-like-button.local-file-worker"
    /// How long a caller waits for an ordinary read, which on a disk that answers takes
    /// a small part of a second.
    static let deadline: TimeInterval = 120

    /// How long a caller waits to read `byteCount` bytes: the ordinary deadline, and as
    /// long again as reading them at 4 MB a second would take.
    static func deadline(forReading byteCount: Int64) -> TimeInterval {
        deadline + Double(max(0, byteCount)) / 4_000_000
    }

    static let maximumPendingJobs = 128

    let maximumThreadCount: Int
    private let condition = NSCondition()
    private var pending: [Job] = []
    private var threadCount = 0
    private var idleCount = 0
    private var isShutDown = false

    /// A waiting read, as a thread sees it: whether to begin it, and the read.
    private struct Job {
        let id: UUID
        let isAbandoned: @Sendable () -> Bool
        let begin: @Sendable () -> Bool
        let run: @Sendable (Bool) -> Void
        let cancel: @Sendable () -> Void
    }

    /// One read and what became of it, which the caller and a thread settle under `lock`.
    private final class Completion<Value: Sendable>: @unchecked Sendable {
        enum State { case waiting, running, finished, abandoned }
        let lock = NSLock()
        let ready = DispatchSemaphore(value: 0)
        var state = State.waiting
        var result: Result<Value, any Error>?
    }

    init(maximumThreadCount: Int = 4) {
        self.maximumThreadCount = max(1, maximumThreadCount)
    }

    /// Signals all idle threads to terminate cleanly and abandons any unstarted queued jobs.
    func shutdown() {
        condition.lock()
        isShutDown = true
        let cancelled = pending
        pending.removeAll()
        condition.broadcast()
        condition.unlock()
        for job in cancelled {
            job.cancel()
        }
    }

    /// Starts a thread when every one there is is busy and there may be another; under `condition`.
    private func startThreadIfNeededLocked() {
        guard !isShutDown, idleCount == 0, threadCount < maximumThreadCount else { return }
        threadCount += 1
        let thread = Thread { [self] in
            let policyInstalled = setiopolicy_np(
                IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
                IOPOL_SCOPE_THREAD,
                IOPOL_MATERIALIZE_DATALESS_FILES_OFF
            ) == 0
            Thread.current.threadDictionary[Self.workerThreadKey] = policyInstalled
            defer {
                Thread.current.threadDictionary.removeObject(forKey: Self.workerThreadKey)
            }
            while true {
                condition.lock()
                idleCount += 1
                while pending.isEmpty && !isShutDown { condition.wait() }
                idleCount -= 1
                if pending.isEmpty && isShutDown {
                    threadCount -= 1
                    condition.unlock()
                    return
                }
                let job = pending.removeFirst()
                condition.unlock()
                if job.begin() { autoreleasepool { job.run(policyInstalled) } }
            }
        }
        thread.name = "ulb.local-file-read"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func perform<Value: Sendable>(
        deadline: TimeInterval = LocalFileWorker.deadline,
        _ body: @escaping @Sendable () throws -> Value
    ) throws -> Value {
        if let policyInstalled = Thread.current.threadDictionary[Self.workerThreadKey] as? Bool {
            guard policyInstalled else {
                throw LocalFileReadError.unreadable("Could not disable cloud file materialization.")
            }
            return try body()
        }
        let completion = Completion<Value>()
        let jobID = UUID()
        let job = Job(
            id: jobID,
            isAbandoned: {
                completion.lock.withLock { completion.state == .abandoned }
            },
            begin: {
                completion.lock.withLock {
                    guard completion.state == .waiting else { return false }
                    completion.state = .running
                    return true
                }
            },
            run: { policyInstalled in
                let result = Result {
                    guard policyInstalled else {
                        throw LocalFileReadError.unreadable("Could not disable cloud file materialization.")
                    }
                    return try body()
                }
                let isAwaited = completion.lock.withLock {
                    guard completion.state == .running else { return false }
                    completion.result = result
                    completion.state = .finished
                    return true
                }
                if isAwaited { completion.ready.signal() }
            },
            cancel: {
                let shouldSignal = completion.lock.withLock {
                    guard completion.state == .waiting else { return false }
                    completion.result = .failure(LocalFileReadError.timedOut)
                    completion.state = .finished
                    return true
                }
                if shouldSignal { completion.ready.signal() }
            }
        )
        condition.lock()
        // Prune any already-abandoned timed-out jobs before checking admission bounds.
        if pending.count >= Self.maximumPendingJobs {
            pending.removeAll(where: { $0.isAbandoned() })
        }
        guard !isShutDown, pending.count < Self.maximumPendingJobs else {
            condition.unlock()
            throw LocalFileReadError.timedOut
        }
        pending.append(job)
        startThreadIfNeededLocked()
        condition.signal()
        condition.unlock()
        if completion.ready.wait(timeout: .now() + deadline) == .timedOut {
            let isFinished = completion.lock.withLock {
                guard completion.state != .finished else { return true }
                completion.state = .abandoned
                return false
            }
            if !isFinished {
                // Remove abandoned job immediately if it has not been dequeued yet.
                condition.lock()
                pending.removeAll { $0.id == jobID }
                condition.unlock()
                throw LocalFileReadError.timedOut
            }
            completion.ready.wait()
        }
        guard let result = completion.lock.withLock({ completion.result }) else {
            throw LocalFileReadError.unreadable("Local file read did not complete.")
        }
        return try result.get()
    }
}
#endif

/// Coordinates writes and moves with `NSFileCoordinator` when operating inside ubiquitous iCloud Drive storage.
package enum FileCoordination: Sendable {
    package static func write(_ data: Data, to url: URL, coordinate: Bool) throws {
        guard coordinate else {
            try VerifiedPath.write(data, to: url)
            return
        }
        #if canImport(Darwin)
        var coordinatorError: NSError?
        var writeError: (any Error)?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinatorError) { coordinatedURL in
            do {
                try VerifiedPath.write(data, to: coordinatedURL)
            } catch {
                writeError = error
            }
        }
        if let writeError { throw writeError }
        if let coordinatorError { throw coordinatorError }
        #else
        try VerifiedPath.write(data, to: url)
        #endif
    }

    package static func coordinateMove(
        from source: URL,
        to destination: URL,
        coordinate: Bool,
        _ body: (URL, URL) throws -> Void
    ) throws {
        guard coordinate else {
            try body(source, destination)
            return
        }
        #if canImport(Darwin)
        var coordinatorError: NSError?
        var bodyError: (any Error)?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(
            writingItemAt: source,
            options: .forMoving,
            writingItemAt: destination,
            options: .forReplacing,
            error: &coordinatorError
        ) { coordinatedSource, coordinatedDestination in
            do {
                try body(coordinatedSource, coordinatedDestination)
            } catch {
                bodyError = error
            }
        }
        if let bodyError { throw bodyError }
        if let coordinatorError { throw coordinatorError }
        #else
        try body(source, destination)
        #endif
    }

    /// Replaces `target` with `replacement` atomically, coordinating writes under `NSFileCoordinator`
    /// when `coordinate` is true on Darwin. Throws `.featureUnsupported` on Windows.
    package static func coordinateReplace(
        _ replacement: URL,
        inPlaceOf target: URL,
        coordinate: Bool
    ) throws {
        #if canImport(Darwin)
        if coordinate {
            var coordinatorError: NSError?
            var innerError: (any Error)?
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(writingItemAt: target, options: .forReplacing, error: &coordinatorError) { coordinatedTarget in
                do {
                    _ = try FileManager.default.replaceItemAt(coordinatedTarget, withItemAt: replacement)
                } catch {
                    innerError = error
                }
            }
            if let innerError { throw innerError }
            if let coordinatorError { throw coordinatorError }
            return
        }
        _ = try FileManager.default.replaceItemAt(target, withItemAt: replacement)
        #elseif os(Windows)
        throw CocoaError(.featureUnsupported)
        #else
        _ = try FileManager.default.replaceItemAt(target, withItemAt: replacement)
        #endif
    }
}

/// Root-scoped I/O execution router that keeps every external/mounted root isolated on its own
/// dedicated worker threads (never sharing the 4-thread primary `LocalFileWorker.shared` pool)
/// and refuses foreign-root I/O while the current thread holds the primary store lock.
package final class RootIOExecutor: @unchecked Sendable {
    package static let shared = RootIOExecutor()
    package static let defaultExternalDeadline: TimeInterval = 15

    #if canImport(Darwin)
    private let lock = NSLock()
    private var workersByBinding: [RootBindingID: LocalFileWorker] = [:]
    #endif

    package init() {}

    /// Executes `body` under the local-only no-materialization contract on the appropriate lane:
    /// - `bindingID == nil` (primary store): runs on `LocalFileWorker.shared`.
    /// - `bindingID != nil` (mounted external root): refuses execution if the primary store lock
    ///   is currently held on this thread, and dispatches onto an isolated per-binding worker pool.
    package func perform<Value: Sendable>(
        for bindingID: RootBindingID?,
        deadline: TimeInterval? = nil,
        _ body: @escaping @Sendable () throws -> Value
    ) throws -> Value {
        if let bindingID {
            guard !StoreLock.isHoldingPrimaryLockOnCurrentThread else {
                throw RootOperationError.rootUnavailable(
                    bindingID: bindingID,
                    reason: "Foreign-root I/O is forbidden while holding the primary store lock."
                )
            }
            #if canImport(Darwin)
            let worker = isolatedWorker(for: bindingID)
            return try worker.perform(deadline: deadline ?? Self.defaultExternalDeadline, body)
            #else
            return try body()
            #endif
        }
        #if canImport(Darwin)
        return try LocalFileWorker.shared.perform(deadline: deadline ?? LocalFileWorker.deadline, body)
        #else
        return try body()
        #endif
    }

    /// Shuts down and drops the isolated worker pool when a mounted root is detached,
    /// waking idle threads so repeated attach/detach cycles never leak OS threads.
    package func retire(bindingID: RootBindingID) {
        #if canImport(Darwin)
        let removed: LocalFileWorker? = lock.withLock {
            workersByBinding.removeValue(forKey: bindingID)
        }
        removed?.shutdown()
        #endif
    }

    /// Number of active binding-scoped worker pools (for diagnostics and leak tests).
    package var activeIsolatedWorkerCount: Int {
        #if canImport(Darwin)
        lock.withLock { workersByBinding.count }
        #else
        0
        #endif
    }

    #if canImport(Darwin)
    private func isolatedWorker(for bindingID: RootBindingID) -> LocalFileWorker {
        lock.withLock {
            if let existing = workersByBinding[bindingID] { return existing }
            let created = LocalFileWorker(maximumThreadCount: 2)
            workersByBinding[bindingID] = created
            return created
        }
    }
    #endif
}
