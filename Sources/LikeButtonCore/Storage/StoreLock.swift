// SPDX-License-Identifier: MIT

import Foundation

/// Serializes structural/metadata writes via OS advisory file locks and manages staging and move markers.
package struct StoreLock: Sendable {
    static let incomingDirectoryName = ".incoming"
    static let storeLockFileName = ".store.lock"
    static let moveMarkerName = ".moving"
    static let moveMarkerRefreshInterval: TimeInterval = 2
    static let staleMoveMarkerAge: TimeInterval = 10

    let rootDirectory: URL

    var incomingDirectory: URL { rootDirectory.appending(path: Self.incomingDirectoryName, directoryHint: .isDirectory) }
    var storeLockFile: URL { rootDirectory.appending(path: Self.storeLockFileName) }
    var moveMarker: URL { rootDirectory.appending(path: Self.moveMarkerName) }

    init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    private static let primaryLockDepthKey = "com.memorysynchub.universal-like-button.primaryStoreLockDepth"

    /// Whether the current thread holds the primary store lock. Used by `RootIOExecutor`
    /// to prevent foreign-root I/O from ever running while the primary store lock is held.
    package static var isHoldingPrimaryLockOnCurrentThread: Bool {
        ((Thread.current.threadDictionary[primaryLockDepthKey] as? Int) ?? 0) > 0
    }

    func withLock<Result>(_ body: () throws -> Result) throws -> Result {
        try FileLock.withLock(at: storeLockFile) {
            try ensureNotBeingMoved()
            let dict = Thread.current.threadDictionary
            let previous = (dict[Self.primaryLockDepthKey] as? Int) ?? 0
            dict[Self.primaryLockDepthKey] = previous + 1
            defer {
                if previous == 0 {
                    dict.removeObject(forKey: Self.primaryLockDepthKey)
                } else {
                    dict[Self.primaryLockDepthKey] = previous
                }
            }
            return try body()
        }
    }

    func withStagingDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let fileManager = FileManager.default
        if FileAvailability.isUbiquitous(rootDirectory),
           let replacement = try? fileManager.url(
               for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: rootDirectory, create: true
           )
        {
            defer { try? fileManager.removeItem(at: replacement) }
            return try body(replacement)
        }
        let staging = incomingDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try VerifiedPath.ensureDirectory(incomingDirectory, create: true)
        try VerifiedPath.createDirectory(staging)
        defer { try? VerifiedPath.removeTree(staging) }
        return try body(staging)
    }

    func isBeingMoved(now: Date = Date()) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: moveMarker.path(percentEncoded: false))
        guard let written = attributes?[.modificationDate] as? Date else { return false }
        return now.timeIntervalSince(written) <= Self.staleMoveMarkerAge
    }

    func ensureNotBeingMoved() throws {
        if isBeingMoved() { throw StoreError.beingMoved }
    }

    func writeMoveMarker() throws {
        try VerifiedPath.write(Data("moving\n".utf8), to: moveMarker)
    }

    func whileMarkedAsBeingMoved<Result>(
        refreshingEvery interval: TimeInterval = StoreLock.moveMarkerRefreshInterval,
        _ body: () throws -> Result
    ) throws -> Result {
        guard interval.isFinite && interval > 0 else { throw CocoaError(.fileWriteInvalidFileName) }
        try writeMoveMarker()
        let queue = DispatchQueue(label: "\(StoreLocation.reverseDomainName).move-marker")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        let heartbeat = MoveHeartbeat()
        timer.setEventHandler { [self] in
            do { try writeMoveMarker() } catch { heartbeat.error = error }
        }
        timer.resume()
        let result = Swift.Result { try body() }
        try queue.sync {
            timer.cancel()
            try VerifiedPath.removeFile(moveMarker)
            if let error = heartbeat.error { throw error }
        }
        return try result.get()
    }

    // All accesses are confined to the timer queue, including the final synchronous read.
    private final class MoveHeartbeat: @unchecked Sendable {
        var error: (any Error)?
    }

    func removeAbandonedStaging(olderThan age: TimeInterval, now: Date = Date()) -> Int {
        guard (try? VerifiedPath.ensureDirectory(incomingDirectory)) != nil else { return 0 }
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: incomingDirectory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        var removed = 0
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let modified, now.timeIntervalSince(modified) > age else { continue }
            if (try? VerifiedPath.removeTree(entry)) != nil { removed += 1 }
        }
        return removed
    }
}
