// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Thread-safe, stat-validated cache of parsed item snapshot entries and external-reaction
/// subject keys, optionally persisted to a strictly disposable cache file outside the store.
///
/// Entries are keyed by `(reactionID, folderName, fileName)` and validated against POSIX
/// `lstat` metadata (`deviceID`, `inode`, `fileSize`, `mtimeNs`, `ctimeNs`) plus `isDataless`.
/// Including `ctimeNs` guarantees immediate invalidation on extended-attribute updates
/// (`setxattr` / `removexattr`), which advance `ctime` without modifying `mtime`.
///
/// Nothing is ever written inside the store directory: the folders remain the sole source of truth.
package final class SnapshotEntryCache: @unchecked Sendable {
    package struct Key: Hashable, Sendable {
        package let reactionID: ReactionID
        package let folderName: String
        package let fileName: String

        package init(reactionID: ReactionID, folderName: String, fileName: String) {
            self.reactionID = reactionID
            self.folderName = folderName
            self.fileName = fileName
        }

        package init(reactionID: ReactionID, relativePath: String) {
            self.reactionID = reactionID
            if let slash = relativePath.firstIndex(of: "/") {
                self.folderName = String(relativePath[..<slash])
                self.fileName = String(relativePath[relativePath.index(after: slash)...])
            } else {
                self.folderName = ""
                self.fileName = relativePath
            }
        }
    }

    package struct ExternalFolderKey: Hashable, Sendable {
        package let reactionID: ReactionID
        package let folderName: String

        package init(reactionID: ReactionID, folderName: String) {
            self.reactionID = reactionID
            self.folderName = folderName
        }
    }

    package struct FileFingerprint: Equatable, Codable, Sendable {
        package let deviceID: Int64
        package let inode: Int64
        package let fileSize: Int64
        package let mtimeNs: Int64
        package let ctimeNs: Int64

        package init(
            deviceID: Int64,
            inode: Int64,
            fileSize: Int64,
            mtimeNs: Int64,
            ctimeNs: Int64
        ) {
            self.deviceID = deviceID
            self.inode = inode
            self.fileSize = fileSize
            self.mtimeNs = mtimeNs
            self.ctimeNs = ctimeNs
        }

        /// Computes a POSIX `lstat` fingerprint for `url`, or returns `nil` if unavailable
        /// (including on Windows, where the cache is bypassed cleanly).
        package static func of(_ url: URL) -> FileFingerprint? {
            FileStat.of(url)?.fingerprint
        }
    }

    /// Single-syscall POSIX `lstat` result carrying both the cache fingerprint and
    /// directory/hidden/dataless flags so warm snapshots avoid per-file `URLResourceValues` lookups.
    package struct FileStat: Equatable, Sendable {
        package let fingerprint: FileFingerprint
        package let isDirectory: Bool
        package let isHidden: Bool
        package let hasDatalessFlag: Bool

        package static func of(_ url: URL) -> FileStat? {
            #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
            return url.withUnsafeFileSystemRepresentation { path -> FileStat? in
                guard let path else { return nil }
                return of(cPath: path)
            }
            #else
            return nil
            #endif
        }

        package static func of(path: String) -> FileStat? {
            #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
            return path.withCString { cPath in
                of(cPath: cPath)
            }
            #else
            return nil
            #endif
        }

        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        private static func of(cPath: UnsafePointer<CChar>) -> FileStat? {
            var info = stat()
            guard lstat(cPath, &info) == 0 else { return nil }
            let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
            guard isDirectory || (info.st_mode & S_IFMT) == S_IFREG else { return nil }
            #if canImport(Darwin)
            let mtimeNs = Int64(info.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_mtimespec.tv_nsec)
            let ctimeNs = Int64(info.st_ctimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_ctimespec.tv_nsec)
            let fingerprint = FileFingerprint(
                deviceID: Int64(info.st_dev),
                inode: Int64(bitPattern: UInt64(info.st_ino)),
                fileSize: Int64(info.st_size),
                mtimeNs: mtimeNs,
                ctimeNs: ctimeNs
            )
            let isHidden = (info.st_flags & UInt32(UF_HIDDEN)) != 0
            let hasDatalessFlag = (info.st_flags & UInt32(SF_DATALESS)) != 0
            #else
            let mtimeNs = Int64(info.st_mtim.tv_sec) &* 1_000_000_000 &+ Int64(info.st_mtim.tv_nsec)
            let ctimeNs = Int64(info.st_ctim.tv_sec) &* 1_000_000_000 &+ Int64(info.st_ctim.tv_nsec)
            let fingerprint = FileFingerprint(
                deviceID: Int64(bitPattern: UInt64(info.st_dev)),
                inode: Int64(bitPattern: UInt64(info.st_ino)),
                fileSize: Int64(info.st_size),
                mtimeNs: mtimeNs,
                ctimeNs: ctimeNs
            )
            let isHidden = false
            let hasDatalessFlag = false
            #endif
            return FileStat(
                fingerprint: fingerprint,
                isDirectory: isDirectory,
                isHidden: isHidden,
                hasDatalessFlag: hasDatalessFlag
            )
        }
        #endif
    }

    package struct Entry: Sendable {
        package let fingerprint: FileFingerprint
        package let isDataless: Bool
        package let item: Item
        package let fileSize: Int?
        package let modificationDate: Date?
        package let rawSearchableText: String
        package let foldedSearchableText: String

        package init(
            fingerprint: FileFingerprint,
            isDataless: Bool,
            item: Item,
            fileSize: Int?,
            modificationDate: Date?,
            rawSearchableText: String? = nil,
            foldedSearchableText: String? = nil
        ) {
            self.fingerprint = fingerprint
            self.isDataless = isDataless
            self.item = item
            self.fileSize = fileSize
            self.modificationDate = modificationDate
            let raw = rawSearchableText ?? item.searchableText
            self.rawSearchableText = raw
            self.foldedSearchableText = foldedSearchableText ?? SearchTextFolding.fold(raw)
        }
    }

    package struct ExternalFileEntry: Equatable, Sendable {
        package let fingerprint: FileFingerprint
        package let isDataless: Bool
        package let subjectKey: String?

        package init(fingerprint: FileFingerprint, isDataless: Bool, subjectKey: String?) {
            self.fingerprint = fingerprint
            self.isDataless = isDataless
            self.subjectKey = subjectKey
        }
    }

    private struct ExternalFolderIndex {
        var entriesByFileName: [String: ExternalFileEntry]
        var fileNamesBySubjectKey: [String: Set<String>]
        var fileNamesByBlueskyRkey: [String: Set<String>]

        init(entriesByFileName: [String: ExternalFileEntry]) {
            self.entriesByFileName = entriesByFileName
            var byKey: [String: Set<String>] = [:]
            var byRkey: [String: Set<String>] = [:]
            byKey.reserveCapacity(entriesByFileName.count)
            for (fileName, entry) in entriesByFileName {
                guard let key = entry.subjectKey else { continue }
                byKey[key, default: []].insert(fileName)
                if let rkey = Self.blueskyRkey(of: key) {
                    byRkey[rkey, default: []].insert(fileName)
                }
            }
            self.fileNamesBySubjectKey = byKey
            self.fileNamesByBlueskyRkey = byRkey
        }

        func matchingFileNames(for subjectKey: String, external: ExternalReaction) -> [String] {
            var matches: Set<String> = fileNamesBySubjectKey[subjectKey] ?? []
            if external.site == .bluesky, let rkey = Self.blueskyRkey(of: subjectKey),
               let candidates = fileNamesByBlueskyRkey[rkey]
            {
                for fileName in candidates {
                    if let existingKey = entriesByFileName[fileName]?.subjectKey,
                       external.matchesSubjectKey(existingKey, subjectKey)
                    {
                        matches.insert(fileName)
                    }
                }
            }
            return Array(matches)
        }

        private static func blueskyRkey(of key: String) -> String? {
            guard let slash = key.lastIndex(of: "/") else { return nil }
            let rkey = key[key.index(after: slash)...]
            return rkey.isEmpty ? nil : String(rkey)
        }
    }

    private let lock = NSLock()
    private let persistenceQueue = DispatchQueue(label: "com.memorysynchub.universal-like-button.catalog-cache", qos: .utility)
    private let cacheFile: URL?
    private let storePath: String?
    private var didAttemptDiskLoad = false
    private var revision: UInt64 = 0
    private var entries: [Key: Entry] = [:]
    private var externalRevision: UInt64 = 0
    private var externalFolders: [ExternalFolderKey: ExternalFolderIndex] = [:]
    private var persistenceScheduled = false

    package init(cacheFile: URL? = nil, storePath: String? = nil) {
        self.cacheFile = cacheFile
        self.storePath = storePath
    }

    package var count: Int {
        lock.withLock {
            loadFromDiskLockedIfNeeded()
            return entries.count
        }
    }

    /// Waits for any coalesced background cache write to finish.
    package func flushPersistence() {
        persistenceQueue.sync {}
    }

    /// Returns a copy-on-write snapshot of all currently cached entries.
    package func snapshotEntries() -> (UInt64, [Key: Entry]) {
        lock.withLock {
            loadFromDiskLockedIfNeeded()
            return (revision, entries)
        }
    }

    /// Replaces the cache contents with the entries seen during the latest snapshot pass,
    /// pruning any keys for files that were deleted, moved, or renamed.
    package func replaceAll(with updatedEntries: [Key: Entry], from previous: UInt64, changed: Bool = true) {
        lock.withLock {
            guard revision == previous else { return }
            revision &+= 1
            entries = updatedEntries
            if changed {
                schedulePersistLocked()
            }
        }
    }

    /// Returns the currently cached external-reaction entries for `folderKey`.
    package func externalEntries(for folderKey: ExternalFolderKey) -> (UInt64, [String: ExternalFileEntry]) {
        lock.withLock {
            loadFromDiskLockedIfNeeded()
            return (externalRevision, externalFolders[folderKey]?.entriesByFileName ?? [:])
        }
    }

    /// Replaces the cached external-reaction index for `folderKey`, returning the file names
    /// matching `subjectKey` in `O(1)` lookup time.
    package func replaceExternalEntries(
        for folderKey: ExternalFolderKey,
        with updated: [String: ExternalFileEntry],
        from previous: UInt64,
        changed: Bool,
        matching subjectKey: String? = nil,
        external: ExternalReaction? = nil
    ) -> [String] {
        lock.withLock {
            let index: ExternalFolderIndex
            if externalRevision == previous {
                externalRevision &+= 1
                if changed || externalFolders[folderKey] == nil {
                    index = ExternalFolderIndex(entriesByFileName: updated)
                    externalFolders[folderKey] = index
                } else {
                    index = externalFolders[folderKey]!
                }
                if changed {
                    schedulePersistLocked()
                }
            } else {
                index = ExternalFolderIndex(entriesByFileName: updated)
            }
            if let subjectKey, let external {
                return index.matchingFileNames(for: subjectKey, external: external)
            }
            return []
        }
    }

    /// Inserts or updates a single external-reaction entry after writing a new file.
    package func recordExternalEntry(
        _ entry: ExternalFileEntry,
        fileName: String,
        in folderKey: ExternalFolderKey
    ) {
        lock.withLock {
            loadFromDiskLockedIfNeeded()
            externalRevision &+= 1
            var byFile = externalFolders[folderKey]?.entriesByFileName ?? [:]
            byFile[fileName] = entry
            externalFolders[folderKey] = ExternalFolderIndex(entriesByFileName: byFile)
            schedulePersistLocked()
        }
    }

    /// Removes withdrawn external-reaction file names from the cached index.
    package func removeExternalEntries(fileNames: [String], in folderKey: ExternalFolderKey) {
        guard !fileNames.isEmpty else { return }
        lock.withLock {
            loadFromDiskLockedIfNeeded()
            guard var byFile = externalFolders[folderKey]?.entriesByFileName else { return }
            var removedAny = false
            for fileName in fileNames {
                if byFile.removeValue(forKey: fileName) != nil {
                    removedAny = true
                }
            }
            guard removedAny else { return }
            externalRevision &+= 1
            externalFolders[folderKey] = ExternalFolderIndex(entriesByFileName: byFile)
            schedulePersistLocked()
        }
    }

    /// Removes all cached entries.
    package func removeAll() {
        lock.withLock {
            didAttemptDiskLoad = true
            revision &+= 1
            entries.removeAll()
            externalRevision &+= 1
            externalFolders.removeAll()
        }
    }

    private func schedulePersistLocked() {
        guard cacheFile != nil, storePath != nil, !persistenceScheduled else { return }
        persistenceScheduled = true
        persistenceQueue.async {
            self.writeLatestSnapshot()
        }
    }

    private func writeLatestSnapshot() {
        let snapshot: ([Key: Entry], [ExternalFolderKey: [String: ExternalFileEntry]], URL, String)? = lock.withLock {
            persistenceScheduled = false
            guard let cacheFile, let storePath else { return nil }
            return (entries, externalFolders.mapValues(\.entriesByFileName), cacheFile, storePath)
        }
        guard let (entriesSnapshot, externalSnapshot, cacheFile, storePath) = snapshot else { return }
        StoreCatalogCache.save(
            entries: entriesSnapshot,
            externalEntries: externalSnapshot,
            storePath: storePath,
            to: cacheFile
        )
    }

    private func loadFromDiskLockedIfNeeded() {
        guard !didAttemptDiskLoad else { return }
        didAttemptDiskLoad = true
        guard let cacheFile, let storePath else { return }
        guard let loaded = StoreCatalogCache.load(from: cacheFile, expectedStorePath: storePath) else { return }
        entries = loaded.entries
        externalFolders = loaded.externalEntries.mapValues(ExternalFolderIndex.init(entriesByFileName:))
    }
}
