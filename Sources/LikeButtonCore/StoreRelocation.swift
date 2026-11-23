import Foundation

/// What a folder holds, as a place to keep the store in.
public enum StoreFolderContents: Equatable, Sendable {
    /// Nothing that is not hidden: a store can be made in it, or moved into it.
    case empty
    /// A store: its order of reactions, or a folder holding a reaction's record.
    case store
    /// Other files or folders, every one of which the store would read as an item or a
    /// reaction, so a store is not made in it.
    case other

    /// What `folder` holds.
    public static func of(_ folder: URL) -> StoreFolderContents {
        let fileManager = FileManager.default
        let entries = fileManager.visibleEntries(of: folder, properties: ItemStore.folderResourceKeys)
            .filter { !ItemStore.isHidden($0) }
        let store = ItemStore(rootDirectory: folder)
        if fileManager.fileExists(atPath: store.reactionOrderFile.path(percentEncoded: false)) { return .store }
        if entries.isEmpty { return .empty }
        let holdsRecord = entries.contains { entry in
            fileManager.fileExists(
                atPath: entry.appending(path: ItemStore.reactionRecordFileName).path(percentEncoded: false)
            )
        }
        return holdsRecord ? .store : .other
    }
}

extension ItemStore {
    /// The entries of the root left behind when the store moves: a preparation lock, the
    /// staging of saves and the mark of the move are a process's own, and the Finder's
    /// record of a window is the folder's.
    static let entriesNotMoved: Set<String> = [preparationLockName, incomingDirectoryName, moveMarkerName, ".DS_Store"]

    /// Moves everything the store holds into `destination`, which must hold nothing
    /// that is not hidden, and removes the store's folder once nothing is left in it.
    ///
    /// Either everything is moved or nothing is. On one volume each entry is renamed,
    /// and those renamed are put back if one cannot be. Onto another volume every
    /// entry is copied first, with the attributes that record where its items came
    /// from, and the originals are removed only once every copy is made and holds
    /// everything its original does; a copy that fails removes those made.
    ///
    /// The store is marked as being moved for as long as this takes, so that no other
    /// process puts into it what the move would leave behind (see `isBeingMoved(now:)`).
    ///
    /// - Parameter isOnSameVolume: whether `destination` is on the store's volume;
    ///   nil to ask the file system, which, where it cannot say, is taken as no.
    public func move(to destination: URL, isOnSameVolume: Bool? = nil) throws {
        guard StoreFolderContents.of(destination) == .empty else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
        }
        try whileMarkedAsBeingMoved(to: destination) {
            try moveEntries(to: destination, isOnSameVolume: isOnSameVolume ?? Self.isOnSameVolume(rootDirectory, destination))
        }
        removeRootIfLeftEmpty()
    }

    // MARK: - The mark of a store being moved

    /// The hidden file in the root that is there while the store is being moved, and
    /// that names where to.
    static let moveMarkerName = ".moving"
    /// How often the process that moves a store writes its marker again.
    static let moveMarkerRefreshInterval: TimeInterval = 2
    /// The age at which a marker is taken to be left by a process that died.
    static let staleMoveMarkerAge: TimeInterval = 10

    var moveMarker: URL { rootDirectory.appending(path: Self.moveMarkerName) }

    /// Whether the store is being moved to another folder (see `move(to:)`).
    ///
    /// A move onto another volume copies every folder and then removes the original, so
    /// an item put into the store meanwhile would be removed with its folder and be in
    /// no copy. Any process may put one in: a browser starts a host of its own for each
    /// request. So the process that moves a store marks it for as long as the move takes,
    /// and nothing is saved, moved, removed or made in a store so marked (see
    /// `ensureNotBeingMoved()`); it is still read.
    ///
    /// The marker is written again every few seconds while the move runs, and one not
    /// written for longer was left by a process that died: the store is then used again,
    /// since one that takes nothing ever after is worse than one half moved.
    public func isBeingMoved(now: Date = Date()) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: moveMarker.path(percentEncoded: false))
        guard let written = attributes?[.modificationDate] as? Date else { return false }
        return now.timeIntervalSince(written) <= Self.staleMoveMarkerAge
    }

    /// Throws `StoreError.beingMoved` while the store is being moved.
    func ensureNotBeingMoved() throws {
        if isBeingMoved() { throw StoreError.beingMoved }
    }

    /// Writes the marker, or writes it again, which makes it new.
    func writeMoveMarker(naming destination: URL) throws {
        try Data("\(destination.path(percentEncoded: false))\n".utf8).write(to: moveMarker)
    }

    /// Runs `body` with the store marked as being moved to `destination`, the marker
    /// kept new for as long as `body` takes and removed when it ends.
    func whileMarkedAsBeingMoved<Result>(
        to destination: URL, refreshingEvery interval: TimeInterval = ItemStore.moveMarkerRefreshInterval,
        _ body: () throws -> Result
    ) throws -> Result {
        try writeMoveMarker(naming: destination)
        // The marker is written again and removed on one queue, so that it is never
        // written once more after it was removed.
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

    // MARK: - Moving the entries

    /// Moves every entry of the root into `destination`, all or none (see `move(to:)`).
    func moveEntries(to destination: URL, isOnSameVolume sameVolume: Bool) throws {
        let fileManager = FileManager.default
        let entries = ((try? fileManager.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil)) ?? [])
            .filter { !Self.entriesNotMoved.contains($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        if sameVolume {
            var moved: [(from: URL, to: URL)] = []
            do {
                for entry in entries {
                    let target = destination.appending(path: entry.lastPathComponent)
                    try fileManager.moveItem(at: entry, to: target)
                    moved.append((entry, target))
                }
            } catch {
                for (from, to) in moved.reversed() { try? fileManager.moveItem(at: to, to: from) }
                throw error
            }
        } else {
            var copied: [URL] = []
            do {
                for entry in entries {
                    let target = destination.appending(path: entry.lastPathComponent)
                    // Outside Apple's platforms a copy onto a folder there merges into it.
                    guard !fileManager.fileExists(atPath: target.path(percentEncoded: false)) else {
                        throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: target])
                    }
                    try fileManager.copyItem(at: entry, to: target)
                    copied.append(target)
                    try Self.copyRecords(from: entry, to: target)
                }
                // A save that had found the store unmarked may have put its item into a
                // folder after that folder was copied.
                for entry in entries {
                    try Self.copyWhatArrivedLater(in: entry, to: destination.appending(path: entry.lastPathComponent))
                }
            } catch {
                for copy in copied { try? fileManager.removeItem(at: copy) }
                throw error
            }
            for entry in entries { try? fileManager.removeItem(at: entry) }
        }
    }

    /// Copies into `copy` whatever `original` holds that its copy does not, with the
    /// attributes a copy must carry: what was put into a folder after it was copied.
    /// Nothing the copy already holds is written again.
    static func copyWhatArrivedLater(in original: URL, to copy: URL) throws {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(atPath: original.path(percentEncoded: false)) else { return }
        while let relative = enumerator.nextObject() as? String {
            let arrived = original.appending(path: relative)
            let target = copy.appending(path: relative)
            guard !fileManager.fileExists(atPath: target.path(percentEncoded: false)) else { continue }
            try fileManager.copyItem(at: arrived, to: target)
            try copyRecords(from: arrived, to: target)
        }
    }

    /// The attributes a copy must carry: the record of each item and where it came from.
    static var carriedAttributeNames: [String] { [recordAttributeName] + WhereFrom.attributeNames }

    /// Copies the attributes of `source`, and of everything in it, onto its copy.
    /// Apple's platforms copy every attribute with the file; elsewhere the copy keeps
    /// none of them, so those the store reads are set again on it.
    static func copyRecords(from source: URL, to copy: URL) throws {
        #if !canImport(Darwin)
        var pairs = [(source, copy)]
        if let enumerator = FileManager.default.enumerator(atPath: source.path(percentEncoded: false)) {
            while let relative = enumerator.nextObject() as? String {
                pairs.append((source.appending(path: relative), copy.appending(path: relative)))
            }
        }
        for (from, to) in pairs {
            for name in carriedAttributeNames {
                guard let value = ExtendedAttribute.value(name, of: from) else { continue }
                try ExtendedAttribute.set(name, to: value, on: to)
            }
        }
        #endif
    }

    /// Removes the store's folder when nothing but what the move leaves behind is in it,
    /// and that only once no save is being staged.
    func removeRootIfLeftEmpty() {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: rootDirectory.appending(path: ".DS_Store"))
        let incoming = (try? fileManager.contentsOfDirectory(atPath: incomingDirectory.path(percentEncoded: false))) ?? []
        if incoming.isEmpty { try? fileManager.removeItem(at: incomingDirectory) }
        let left = (try? fileManager.contentsOfDirectory(atPath: rootDirectory.path(percentEncoded: false))) ?? ["?"]
        if left.isEmpty { try? fileManager.removeItem(at: rootDirectory) }
    }

    /// Whether two folders are on one volume, as far as the file system says.
    static func isOnSameVolume(_ one: URL, _ other: URL) -> Bool {
        #if canImport(Darwin)
        let keys: Set<URLResourceKey> = [.volumeIdentifierKey]
        guard let first = try? one.resourceValues(forKeys: keys).volumeIdentifier,
              let second = try? other.resourceValues(forKeys: keys).volumeIdentifier
        else { return false }
        return first.isEqual(second)
        #else
        guard let first = (try? FileManager.default.attributesOfItem(atPath: one.path(percentEncoded: false)))?[.systemNumber],
              let second = (try? FileManager.default.attributesOfItem(atPath: other.path(percentEncoded: false)))?[.systemNumber]
        else { return false }
        return "\(first)" == "\(second)"
        #endif
    }
}
