// SPDX-License-Identifier: MIT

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
        guard (try? VerifiedPath.ensureDirectory(folder)) != nil,
              let names = try? fileManager.contentsOfDirectory(atPath: folder.nativePath) else { return .other }
        let entries = fileManager.visibleDirectoryEntries(of: folder)
            .filter { !$0.url.lastPathComponent.hasPrefix(".") }
        let reactionOrderFile = folder.appending(path: ReactionRepository.reactionOrderFileName, directoryHint: .notDirectory)
        if (try? fileManager.attributesOfItem(atPath: reactionOrderFile.nativePath)[.type] as? FileAttributeType) == .typeRegular
            || FileAvailability.hasCloudPlaceholder(for: reactionOrderFile)
        {
            return .store
        }
        if names.allSatisfy({ $0 == ".DS_Store" }) { return .empty }
        let holdsRecord = entries.contains { entry in
            let recordURL = entry.url.appending(path: ReactionRepository.reactionRecordFileName)
            return entry.isDirectory && !entry.isPackage && (
                (try? fileManager.attributesOfItem(atPath: recordURL.nativePath)[.type] as? FileAttributeType) == .typeRegular
                    || FileAvailability.hasCloudPlaceholder(for: recordURL)
            )
        }
        return holdsRecord ? .store : .other
    }
}

/// A source change or incomplete cleanup during verified relocation.
public enum StoreRelocationError: LocalizedError, Equatable, Sendable {
    case sourceChanged(URL)
    case cleanupIncomplete(source: URL, destination: URL)

    public var errorDescription: String? {
        switch self {
        case .sourceChanged(let source):
            "The original store at \(source.nativePath) changed during copying. The original was kept."
        case .cleanupIncomplete(let source, let destination):
            "A copy is at \(destination.nativePath). Some original entries remain at \(source.nativePath)."
        }
    }
}

/// Relocates a store directory onto the same or another filesystem volume.
package struct StoreRelocator: Sendable {
    static let entriesNotMoved: Set<String> = [
        StoreLock.storeLockFileName,
        StoreLock.incomingDirectoryName,
        StoreLock.moveMarkerName,
        ".DS_Store",
    ]
    static var carriedAttributeNames: [String] {
        [StoreCodec.recordAttributeName] + WhereFrom.attributeNames
    }

    let rootDirectory: URL
    let lock: StoreLock

    init(rootDirectory: URL, lock: StoreLock) {
        self.rootDirectory = rootDirectory
        self.lock = lock
    }

    func move(to destination: URL, isOnSameVolume sameVolume: Bool? = nil) throws {
        try VerifiedPath.ensureDirectory(destination)
        try VerifiedPath.ensureDirectory(rootDirectory)
        let source = StoreLocation.comparablePath(of: rootDirectory)
        let target = StoreLocation.comparablePath(of: destination)
        guard source != target, !target.hasPrefix(source + "/"), !source.hasPrefix(target + "/"),
              StoreFolderContents.of(destination) == .empty else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
        }
        try moveEntries(
            to: destination, isOnSameVolume: sameVolume ?? Self.isOnSameVolume(rootDirectory, destination),
            requireEmptyDestination: true, removeRoot: true
        )
    }

    func moveEntries(
        to destination: URL,
        isOnSameVolume sameVolume: Bool,
        requireEmptyDestination: Bool = false,
        removeRoot: Bool = false,
        afterStaging: () throws -> Void = {}
    ) throws {
        if sameVolume {
            try cutover(removeRoot: removeRoot) {
                try verifyDestination(destination, staging: nil, requireEmpty: requireEmptyDestination)
                let inventory = try inventory(at: rootDirectory)
                let entries = inventory.keys.filter { $0.count == 1 }.sorted { $0[0] < $1[0] }
                try publish(entries, from: rootDirectory, to: destination)
            }
            return
        }

        try lock.ensureNotBeingMoved()
        let staging = destination.appending(path: ".moving-" + UUID().uuidString, directoryHint: .isDirectory)
        try VerifiedPath.createDirectory(staging)
        var shouldRemoveStagingTree = true
        defer {
            if shouldRemoveStagingTree {
                try? VerifiedPath.removeTree(staging)
            } else {
                VerifiedPath.removeEmptyDirectory(staging)
            }
        }
        let inventory = try inventory(at: rootDirectory)
        let entries = inventory.keys.filter { $0.count == 1 }.sorted { $0[0] < $1[0] }
        do {
            for entry in entries {
                let source = location(entry, in: rootDirectory)
                let staged = location(entry, in: staging)
                try VerifiedPath.copyEntry(source, to: staged)
                try Self.copyRecords(from: source, to: staged)
            }
        } catch {
            guard (try? self.inventory(at: rootDirectory)) == inventory else {
                throw StoreRelocationError.sourceChanged(rootDirectory)
            }
            throw error
        }
        let stagedInventory = try self.inventory(at: staging)
        guard Set(stagedInventory.keys) == Set(inventory.keys),
              inventory.allSatisfy({ path, entry in
                  stagedInventory[path]?.isDirectory == entry.isDirectory &&
                      (entry.isDirectory || stagedInventory[path]?.fingerprint.fileSize == entry.fingerprint.fileSize)
              })
        else { throw StoreRelocationError.sourceChanged(rootDirectory) }
        try afterStaging()
        try cutover(removeRoot: removeRoot) {
            try verifyDestination(destination, staging: staging, requireEmpty: requireEmptyDestination)
            guard (try? self.inventory(at: rootDirectory)) == inventory else {
                throw StoreRelocationError.sourceChanged(rootDirectory)
            }
            try publish(entries, from: staging, to: destination)
            guard (try? self.inventory(at: rootDirectory)) == inventory else {
                // Roll back only if the published destination still matches the exact staged inventory.
                // If Finder or another process introduced a file into the published destination,
                // preserve the destination intact rather than moving it into a staging tree for deletion.
                let publishedMatchesStaged = (try? self.inventory(at: destination)) == stagedInventory
                if publishedMatchesStaged {
                    try? publish(entries, from: destination, to: staging)
                } else {
                    shouldRemoveStagingTree = false
                }
                throw StoreRelocationError.sourceChanged(rootDirectory)
            }
            // Remove only inventoried entries. A directory with a late arrival cannot be removed.
            do {
                for path in inventory.keys.sorted(by: { $0.count > $1.count }) {
                    let source = location(path, in: rootDirectory)
                    if inventory[path]?.isDirectory == true {
                        try VerifiedPath.deleteEmptyDirectory(source)
                    } else {
                        guard try Self.entry(at: source) == inventory[path] else {
                            throw StoreRelocationError.sourceChanged(source)
                        }
                        try VerifiedPath.removeFile(source)
                    }
                }
                guard try self.inventory(at: rootDirectory).isEmpty else {
                    throw StoreRelocationError.sourceChanged(rootDirectory)
                }
            } catch {
                throw StoreRelocationError.cleanupIncomplete(source: rootDirectory, destination: destination)
            }
        }
    }

    private func cutover(removeRoot: Bool, _ body: () throws -> Void) throws {
        try lock.withLock {
            try lock.whileMarkedAsBeingMoved(body)
            #if !os(Windows)
            if removeRoot { removeRootIfLeftEmpty() }
            #endif
        }
        #if os(Windows)
        // Windows holds a non-deletable handle until the lock is released.
        if removeRoot { removeRootIfLeftEmpty() }
        #endif
    }

    private func verifyDestination(_ destination: URL, staging: URL?, requireEmpty: Bool) throws {
        try VerifiedPath.ensureDirectory(destination)
        guard requireEmpty else { return }
        let allowed = [".DS_Store", staging?.lastPathComponent].compactMap { $0 }
        guard try FileManager.default.contentsOfDirectory(atPath: destination.nativePath).allSatisfy(allowed.contains) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
        }
    }

    private func publish(_ entries: [[String]], from source: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        var published: [[String]] = []
        do {
            for path in entries {
                try fileManager.renameWithoutReplacing(location(path, in: source), to: location(path, in: destination))
                published.append(path)
            }
        } catch {
            for path in published.reversed() {
                try fileManager.renameWithoutReplacing(location(path, in: destination), to: location(path, in: source))
            }
            throw error
        }
    }

    private struct InventoryEntry: Equatable {
        let isDirectory: Bool
        let fingerprint: SnapshotEntryCache.FileFingerprint
    }

    private static func entry(at url: URL) throws -> InventoryEntry {
        #if os(Windows)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.nativePath)
        let type = attributes[.type] as? FileAttributeType
        guard type == .typeDirectory || type == .typeRegular else { throw CocoaError(.fileReadInvalidFileName) }
        return InventoryEntry(isDirectory: type == .typeDirectory, fingerprint: try StoreCodec.fileFingerprint(at: url))
        #else
        guard let stat = SnapshotEntryCache.FileStat.of(url) else { throw CocoaError(.fileReadInvalidFileName) }
        return InventoryEntry(isDirectory: stat.isDirectory, fingerprint: stat.fingerprint)
        #endif
    }

    private func inventory(at root: URL) throws -> [[String]: InventoryEntry] {
        let fileManager = FileManager.default
        try VerifiedPath.ensureDirectory(root)
        var pending = try fileManager.contentsOfDirectory(atPath: root.nativePath)
            .filter { !Self.entriesNotMoved.contains($0) }.map { [$0] }
        var entries: [[String]: InventoryEntry] = [:]
        while let path = pending.popLast() {
            guard let name = path.last, VerifiedPath.isComponent(name) else { throw CocoaError(.fileReadInvalidFileName) }
            let url = location(path, in: root)
            let entry = try Self.entry(at: url)
            guard entries.updateValue(entry, forKey: path) == nil else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            if entry.isDirectory {
                try VerifiedPath.ensureDirectory(url)
                pending += try fileManager.contentsOfDirectory(atPath: url.nativePath).map { path + [$0] }
            }
        }
        return entries
    }

    private func location(_ path: [String], in root: URL) -> URL {
        path.reduce(root) { $0.appending(component: $1) }
    }

    private static func copyRecords(from source: URL, to copy: URL) throws {
        try ExtendedAttribute.copyPreservedAttributes(named: carriedAttributeNames, from: source, to: copy)
    }

    func removeRootIfLeftEmpty() {
        try? VerifiedPath.removeFile(rootDirectory.appending(path: ".DS_Store"))
        try? VerifiedPath.removeFile(lock.storeLockFile)
        VerifiedPath.removeEmptyDirectory(lock.incomingDirectory)
        VerifiedPath.removeEmptyDirectory(rootDirectory)
    }

    static func isOnSameVolume(_ one: URL, _ other: URL) -> Bool {
        guard let first = PlatformFileIdentity.of(one), let second = PlatformFileIdentity.of(other) else {
            return false
        }
        return first.volume == second.volume
    }
}
