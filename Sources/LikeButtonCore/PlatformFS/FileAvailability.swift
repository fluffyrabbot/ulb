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

    /// Reads a regular local file up to `maximumBytes` without faulting iCloud Drive / FileProvider
    /// dataless files (`IOPOL_MATERIALIZE_DATALESS_FILES_OFF` + `O_NOFOLLOW` descriptor check on Darwin).
    ///
    /// Executes on a dedicated thread on Darwin so the thread's materialization policy is cleanly
    /// scoped and restored before returning, eliminating TOCTOU races between `isDataless` and `open`.
    public static func readLocalFileWithoutMaterializing(_ url: URL, maximumBytes: Int) throws -> Data {
        guard maximumBytes >= 0 else { throw LocalFileReadError.fileTooLarge(maximumBytes: 0) }
        try VerifiedPath.validate(url)
        #if canImport(Darwin)
        final class ReadBox: @unchecked Sendable {
            var result: Result<Data, Error>?
        }
        let box = ReadBox()
        let semaphore = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.result = Result {
                try darwinReadWithoutMaterializing(url, maximumBytes: maximumBytes)
            }
            semaphore.signal()
        }
        thread.name = "ulb.local-file-read"
        thread.start()
        semaphore.wait()
        return try (box.result ?? .failure(LocalFileReadError.unreadable("Read thread did not complete."))).get()
        #else
        do {
            return try VerifiedPath.data(url, limit: maximumBytes)
        } catch let error as CocoaError where error.code == .fileReadTooLarge {
            throw LocalFileReadError.fileTooLarge(maximumBytes: maximumBytes)
        } catch {
            throw LocalFileReadError.unreadable(error.localizedDescription)
        }
        #endif
    }

    #if canImport(Darwin)
    private static func darwinReadWithoutMaterializing(_ url: URL, maximumBytes: Int) throws -> Data {
        let previousPolicy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        _ = setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
            IOPOL_SCOPE_THREAD,
            IOPOL_MATERIALIZE_DATALESS_FILES_OFF
        )
        defer {
            if previousPolicy >= 0 {
                _ = setiopolicy_np(
                    IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
                    IOPOL_SCOPE_THREAD,
                    previousPolicy
                )
            }
        }

        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        if fd < 0 {
            let code = errno
            if code == EDEADLK { throw LocalFileReadError.datalessCloudFile }
            if code == ELOOP { throw LocalFileReadError.notRegularFile }
            throw LocalFileReadError.unreadable(String(cString: strerror(code)))
        }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0 else {
            throw LocalFileReadError.unreadable(String(cString: strerror(errno)))
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw LocalFileReadError.notRegularFile
        }
        if (info.st_flags & UInt32(SF_DATALESS)) != 0 {
            throw LocalFileReadError.datalessCloudFile
        }
        if info.st_size > Int64(maximumBytes) {
            throw LocalFileReadError.fileTooLarge(maximumBytes: maximumBytes)
        }

        var result = Data()
        if info.st_size > 0 {
            result.reserveCapacity(Int(info.st_size))
        }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if count == 0 { break }
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                if code == EDEADLK { throw LocalFileReadError.datalessCloudFile }
                throw LocalFileReadError.unreadable(String(cString: strerror(code)))
            }
            if result.count + count > maximumBytes {
                throw LocalFileReadError.fileTooLarge(maximumBytes: maximumBytes)
            }
            result.append(contentsOf: buffer.prefix(count))
        }
        return result
    }
    #endif
}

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
