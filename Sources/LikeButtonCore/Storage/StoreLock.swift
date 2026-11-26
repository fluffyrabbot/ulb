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

    func withLock<Result>(_ body: () throws -> Result) throws -> Result {
        try FileLock.withLock(at: storeLockFile, body)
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
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }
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

    func writeMoveMarker(naming destination: URL) throws {
        try Data("\(destination.path(percentEncoded: false))\n".utf8).write(to: moveMarker)
    }

    func whileMarkedAsBeingMoved<Result>(
        to destination: URL,
        refreshingEvery interval: TimeInterval = StoreLock.moveMarkerRefreshInterval,
        _ body: () throws -> Result
    ) throws -> Result {
        try writeMoveMarker(naming: destination)
        let queue = DispatchQueue(label: "\(StoreLocation.reverseDomainName).move-marker")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [self] in try? writeMoveMarker(naming: destination) }
        timer.resume()
        defer {
            queue.sync {
                timer.cancel()
                try? FileManager.default.removeItem(at: moveMarker)
            }
        }
        return try body()
    }

    func removeAbandonedStaging(olderThan age: TimeInterval, now: Date = Date()) -> Int {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: incomingDirectory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        var removed = 0
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let modified, now.timeIntervalSince(modified) > age else { continue }
            if (try? FileManager.default.removeItem(at: entry)) != nil { removed += 1 }
        }
        return removed
    }
}
