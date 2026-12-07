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
        }
    }
}

/// Detects iCloud Drive placeholders / dataless evicted files and requests non-blocking downloads.
public enum FileAvailability: Sendable {
    /// Returns true when the filesystem entry has the APFS/FileProvider `SF_DATALESS` flag set.
    public static func hasDatalessFlag(_ url: URL) -> Bool {
        #if canImport(Darwin)
        url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            var info = stat()
            guard lstat(path, &info) == 0 else { return false }
            return (info.st_flags & UInt32(SF_DATALESS)) != 0
        }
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
/// Retains a dedicated thread with materialization disabled for its entire lifetime.
final class LocalFileWorker: @unchecked Sendable {
    static let shared = LocalFileWorker()
    private static let workerThreadKey = "com.memorysynchub.universal-like-button.local-file-worker"

    private let condition = NSCondition()
    private var pending: [@Sendable (Bool) -> Void] = []

    private final class Completion<Value: Sendable>: @unchecked Sendable {
        let ready = DispatchSemaphore(value: 0)
        var result: Result<Value, any Error>?
    }

    private init() {
        let thread = Thread { [self] in
            let policyInstalled = setiopolicy_np(
                IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
                IOPOL_SCOPE_THREAD,
                IOPOL_MATERIALIZE_DATALESS_FILES_OFF
            ) == 0
            Thread.current.threadDictionary[Self.workerThreadKey] = policyInstalled
            while true {
                condition.lock()
                while pending.isEmpty { condition.wait() }
                let batch = pending
                pending.removeAll(keepingCapacity: true)
                condition.unlock()
                for operation in batch { autoreleasepool { operation(policyInstalled) } }
            }
        }
        thread.name = "ulb.local-file-read"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func perform<Value: Sendable>(_ body: @escaping @Sendable () throws -> Value) throws -> Value {
        if let policyInstalled = Thread.current.threadDictionary[Self.workerThreadKey] as? Bool {
            guard policyInstalled else {
                throw LocalFileReadError.unreadable("Could not disable cloud file materialization.")
            }
            return try body()
        }
        let completion = Completion<Value>()
        condition.lock()
        pending.append { policyInstalled in
            completion.result = Result {
                guard policyInstalled else {
                    throw LocalFileReadError.unreadable("Could not disable cloud file materialization.")
                }
                return try body()
            }
            completion.ready.signal()
        }
        condition.signal()
        condition.unlock()
        completion.ready.wait()
        guard let result = completion.result else {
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
}
