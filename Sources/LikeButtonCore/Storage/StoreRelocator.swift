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
        let store = ItemStore(rootDirectory: folder)
        if (try? fileManager.attributesOfItem(atPath: store.reactionOrderFile.nativePath)[.type] as? FileAttributeType) == .typeRegular
            || FileAvailability.hasCloudPlaceholder(for: store.reactionOrderFile)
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
        try VerifiedPath.ensureDirectory(destination)
        try VerifiedPath.ensureDirectory(rootDirectory)
        let source = StoreLocation.comparablePath(of: rootDirectory)
        let target = StoreLocation.comparablePath(of: destination)
        guard source != target, !target.hasPrefix(source + "/"), !source.hasPrefix(target + "/"),
              StoreFolderContents.of(destination) == .empty else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
        }
        try lock.withLock {
            try lock.whileMarkedAsBeingMoved {
                try moveEntries(to: destination, isOnSameVolume: sameVolume ?? Self.isOnSameVolume(rootDirectory, destination))
            }
            #if !os(Windows)
            removeRootIfLeftEmpty()
            #endif
        }
        #if os(Windows)
        // Windows holds a non-deletable handle until the lock is released.
        removeRootIfLeftEmpty()
        #endif
    }

    func moveEntries(to destination: URL, isOnSameVolume sameVolume: Bool) throws {
        let fileManager = FileManager.default
        let entries = try fileManager.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil)
            .filter { !Self.entriesNotMoved.contains($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for entry in entries { try Self.validateTree(entry) }
        if sameVolume {
            var moved: [(from: URL, to: URL)] = []
            do {
                for entry in entries {
                    let target = destination.appending(path: entry.lastPathComponent)
                    try fileManager.renameWithoutReplacing(entry, to: target)
                    moved.append((entry, target))
                }
            } catch {
                for (from, to) in moved.reversed() { try fileManager.renameWithoutReplacing(to, to: from) }
                throw error
            }
        } else {
            let staging = destination.appending(path: ".moving-" + UUID().uuidString, directoryHint: .isDirectory)
            try VerifiedPath.createDirectory(staging)
            defer { try? VerifiedPath.removeTree(staging) }
            var published: [URL] = []
            do {
                for entry in entries {
                    let staged = staging.appending(path: entry.lastPathComponent)
                    try VerifiedPath.copyEntry(entry, to: staged)
                    try Self.copyRecords(from: entry, to: staged)
                    try Self.copyWhatArrivedLater(in: entry, to: staged)
                }
                for entry in entries {
                    let target = destination.appending(path: entry.lastPathComponent)
                    try fileManager.renameWithoutReplacing(staging.appending(path: entry.lastPathComponent), to: target)
                    published.append(target)
                }
            } catch {
                for target in published.reversed() {
                    try fileManager.renameWithoutReplacing(target, to: staging.appending(path: target.lastPathComponent))
                }
                throw error
            }
            var removalError: (any Error)?
            for entry in entries {
                do {
                    try VerifiedPath.removeTree(entry)
                } catch {
                    if removalError == nil { removalError = error }
                }
            }
            if let removalError { throw removalError }
        }
    }

    private static func validateTree(_ root: URL) throws {
        var pending = [root]
        while let entry = pending.popLast() {
            guard VerifiedPath.isComponent(entry.lastPathComponent) else { throw CocoaError(.fileReadInvalidFileName) }
            let attributes = try FileManager.default.attributesOfItem(atPath: entry.nativePath)
            switch attributes[.type] as? FileAttributeType {
            case .typeRegular: continue
            case .typeDirectory:
                try VerifiedPath.ensureDirectory(entry)
                pending += try FileManager.default.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil)
            default: throw CocoaError(.fileReadInvalidFileName)
            }
        }
    }

    static func copyWhatArrivedLater(in original: URL, to copy: URL) throws {
        let fileManager = FileManager.default
        let attributes = try fileManager.attributesOfItem(atPath: original.nativePath)
        if attributes[.type] as? FileAttributeType == .typeRegular { return }
        try VerifiedPath.ensureDirectory(original)
        try VerifiedPath.ensureDirectory(copy)
        guard let enumerator = fileManager.enumerator(atPath: original.nativePath) else { throw CocoaError(.fileReadUnknown) }
        while let relative = enumerator.nextObject() as? String {
            let arrived = original.appending(path: relative)
            let target = copy.appending(path: relative)
            guard !fileManager.fileExists(atPath: target.path(percentEncoded: false)) else { continue }
            try validateTree(arrived)
            try VerifiedPath.ensureDirectory(target.deletingLastPathComponent())
            try VerifiedPath.copyEntry(arrived, to: target)
            try copyRecords(from: arrived, to: target)
        }
    }

    static func copyRecords(from source: URL, to copy: URL) throws {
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
