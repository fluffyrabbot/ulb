// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#endif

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
}

/// Coordinates writes and moves with `NSFileCoordinator` when operating inside ubiquitous iCloud Drive storage.
package enum FileCoordination: Sendable {
    package static func write(_ data: Data, to url: URL, coordinate: Bool) throws {
        guard coordinate else {
            try data.write(to: url, options: .atomic)
            return
        }
        #if canImport(Darwin)
        var coordinatorError: NSError?
        var writeError: (any Error)?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinatorError) { coordinatedURL in
            do {
                try data.write(to: coordinatedURL, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let writeError { throw writeError }
        if let coordinatorError { throw coordinatorError }
        #else
        try data.write(to: url, options: .atomic)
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
