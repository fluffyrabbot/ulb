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
        let entries = fileManager.visibleDirectoryEntries(of: folder)
            .filter { !$0.url.lastPathComponent.hasPrefix(".") }
        let store = ItemStore(rootDirectory: folder)
        if fileManager.fileExists(atPath: store.reactionOrderFile.path(percentEncoded: false))
            || FileAvailability.hasCloudPlaceholder(for: store.reactionOrderFile)
        {
            return .store
        }
        if entries.isEmpty { return .empty }
        let holdsRecord = entries.contains { entry in
            let recordURL = entry.url.appending(path: ReactionRepository.reactionRecordFileName)
            return entry.isDirectory && !entry.isPackage && (
                fileManager.fileExists(atPath: recordURL.path(percentEncoded: false))
                    || FileAvailability.hasCloudPlaceholder(for: recordURL)
            )
        }
        return holdsRecord ? .store : .other
    }
}

/// Atomically relocates a store directory onto the same or another filesystem volume.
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
        guard StoreFolderContents.of(destination) == .empty else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
        }
        try lock.withLock {
            try lock.whileMarkedAsBeingMoved {
                try moveEntries(to: destination, isOnSameVolume: sameVolume ?? Self.isOnSameVolume(rootDirectory, destination))
            }
        }
        removeRootIfLeftEmpty()
    }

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
                    guard !fileManager.fileExists(atPath: target.path(percentEncoded: false)) else {
                        throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: target])
                    }
                    try fileManager.copyItem(at: entry, to: target)
                    copied.append(target)
                    try Self.copyRecords(from: entry, to: target)
                }
                for entry in entries {
                    try Self.copyWhatArrivedLater(in: entry, to: destination.appending(path: entry.lastPathComponent))
                }
            } catch {
                for copy in copied { try? fileManager.removeItem(at: copy) }
                throw error
            }
            var removalError: (any Error)?
            for entry in entries {
                do {
                    try fileManager.removeItem(at: entry)
                } catch {
                    if removalError == nil { removalError = error }
                }
            }
            if let removalError { throw removalError }
        }
    }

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

    static func copyRecords(from source: URL, to copy: URL) throws {
        try ExtendedAttribute.copyPreservedAttributes(named: carriedAttributeNames, from: source, to: copy)
    }

    func removeRootIfLeftEmpty() {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: rootDirectory.appending(path: ".DS_Store"))
        try? fileManager.removeItem(at: lock.storeLockFile)
        let incoming = (try? fileManager.contentsOfDirectory(atPath: lock.incomingDirectory.path(percentEncoded: false))) ?? []
        if incoming.isEmpty { try? fileManager.removeItem(at: lock.incomingDirectory) }
        let left = (try? fileManager.contentsOfDirectory(atPath: rootDirectory.path(percentEncoded: false))) ?? ["?"]
        if left.isEmpty { try? fileManager.removeItem(at: rootDirectory) }
    }

    static func isOnSameVolume(_ one: URL, _ other: URL) -> Bool {
        guard let first = PlatformFileIdentity.of(one), let second = PlatformFileIdentity.of(other) else {
            return false
        }
        return first.volume == second.volume
    }
}
