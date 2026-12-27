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
#elseif os(Windows)
import CWindowsSystem
#endif

/// Thread-safe, stat-validated cache of parsed item snapshot entries and external-reaction
/// subject keys, optionally persisted to strictly disposable cache segments outside the store.
///
/// Entries are keyed by `(reactionID, folderName, fileName)` and validated against POSIX
/// `lstat` metadata (`deviceID`, `inode`, `fileSize`, `mtimeNs`, `ctimeNs`) plus `isDataless`.
/// Including `ctimeNs` guarantees immediate invalidation on extended-attribute updates
/// (`setxattr` / `removexattr`), which advance `ctime` without modifying `mtime`.
///
/// Nothing is ever written inside the store directory: the folders remain the sole source of truth.
package final class SnapshotEntryCache: @unchecked Sendable {
    package struct Key: Hashable, Sendable {
        package let partition: RootPartitionKey
        package let reactionID: ReactionID
        package let folderName: String
        package let fileName: String

        package init(
            partition: RootPartitionKey = .primary,
            reactionID: ReactionID,
            folderName: String,
            fileName: String
        ) {
            self.partition = partition
            self.reactionID = reactionID
            self.folderName = folderName
            self.fileName = fileName
        }

        package init(
            partition: RootPartitionKey = .primary,
            reactionID: ReactionID,
            relativePath: String
        ) {
            self.partition = partition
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

    package struct FileFingerprint: Hashable, Codable, Sendable {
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

        /// Compares file identity and content modification state while ignoring `ctimeNs`,
        /// so benign extended-attribute or Finder-tag updates do not invalidate placeholder checks.
        package func matchesContentIdentity(of other: FileFingerprint) -> Bool {
            deviceID == other.deviceID
                && inode == other.inode
                && fileSize == other.fileSize
                && mtimeNs == other.mtimeNs
        }

        /// Reads file identity and change metadata without following a symbolic link or reparse point.
        package static func of(_ url: URL) -> FileFingerprint? {
            FileStat.of(url)?.fingerprint
        }
    }

    /// Single-syscall POSIX `lstat` result carrying both the cache fingerprint and
    /// directory/hidden/dataless flags so warm snapshots avoid per-file `URLResourceValues` lookups.
    package struct FileStat: Equatable, Sendable {
        package let fingerprint: FileFingerprint
        package let isDirectory: Bool
        package let hasDatalessFlag: Bool

        package static func of(_ url: URL) -> FileStat? {
            #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
            return url.withUnsafeFileSystemRepresentation { path -> FileStat? in
                guard let path else { return nil }
                return of(cPath: path)
            }
            #elseif os(Windows)
            var info = windows_file_fingerprint_info()
            guard url.withWindowsPath({ windows_file_fingerprint($0, &info) }) == 0 else { return nil }
            return FileStat(
                fingerprint: FileFingerprint(
                    deviceID: Int64(info.volume_serial),
                    inode: Int64(bitPattern: info.file_index),
                    fileSize: info.file_size,
                    mtimeNs: info.last_write_ns,
                    ctimeNs: info.change_ns
                ),
                isDirectory: info.is_directory != 0,
                hasDatalessFlag: info.is_offline != 0
            )
            #else
            return nil
            #endif
        }

        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        private static func of(cPath: UnsafePointer<CChar>) -> FileStat? {
            var info = stat()
            guard lstat(cPath, &info) == 0 else { return nil }
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFDIR || kind == S_IFREG else { return nil }
            return from(info)
        }

        static func from(_ info: stat) -> FileStat {
            let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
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
            let hasDatalessFlag = false
            #endif
            return FileStat(
                fingerprint: fingerprint,
                isDirectory: isDirectory,
                hasDatalessFlag: hasDatalessFlag
            )
        }
        #endif
    }

    /// Immutable so a scan can share unchanged entries with the previous catalog.
    package final class Entry: Sendable {
        package let fingerprint: FileFingerprint
        package let isDataless: Bool
        package let item: Item
        package let fileSize: Int?
        package let modificationDate: Date?
        package let rawSearchableText: String
        package let foldedSearchableText: String
        /// The digest of what the file held under `fingerprint`, once one has been taken.
        package let contentDigest: ContentDigest?
        /// Fingerprints of every probed candidate sidecar filename (including absent higher-priority
        /// candidates) so adding, editing, or deleting any sibling sidecar invalidates the entry.
        package let sidecarFingerprints: [SidecarCandidateFingerprint]

        package init(
            fingerprint: FileFingerprint,
            isDataless: Bool,
            item: Item,
            fileSize: Int?,
            modificationDate: Date?,
            rawSearchableText: String? = nil,
            foldedSearchableText: String? = nil,
            contentDigest: ContentDigest? = nil,
            sidecarFingerprints: [SidecarCandidateFingerprint] = []
        ) {
            self.fingerprint = fingerprint
            self.isDataless = isDataless
            self.item = item
            self.fileSize = fileSize
            self.modificationDate = modificationDate
            let raw = rawSearchableText ?? item.searchableText
            self.rawSearchableText = raw
            self.foldedSearchableText = foldedSearchableText ?? SearchTextFolding.fold(raw)
            self.contentDigest = contentDigest
            self.sidecarFingerprints = sidecarFingerprints
        }

        func with(contentDigest: ContentDigest) -> Entry {
            Entry(
                fingerprint: fingerprint, isDataless: isDataless, item: item, fileSize: fileSize,
                modificationDate: modificationDate, rawSearchableText: rawSearchableText,
                foldedSearchableText: foldedSearchableText, contentDigest: contentDigest,
                sidecarFingerprints: sidecarFingerprints
            )
        }
    }

    package struct ExternalFileEntry: Equatable, Sendable {
        package let fingerprint: FileFingerprint
        package let isDataless: Bool
        package let subjectKey: String?
        /// Whether this file carries ULB's own external-reaction provenance record (and may
        /// therefore be withdrawn on un-like), as opposed to a hand-placed link matched only
        /// for deduplication.
        package let isOwnedRecord: Bool

        package init(fingerprint: FileFingerprint, isDataless: Bool, subjectKey: String?, isOwnedRecord: Bool = true) {
            self.fingerprint = fingerprint
            self.isDataless = isDataless
            self.subjectKey = subjectKey
            self.isOwnedRecord = isOwnedRecord
        }
    }

    private struct ExternalFolderIndex {
        var entriesByFileName: [String: ExternalFileEntry]
        var fileNamesBySubjectKey: [String: Set<String>]
        var fileNamesByBlueskyRkey: [String: Set<String>]

        init(entriesByFileName: [String: ExternalFileEntry] = [:]) {
            self.entriesByFileName = [:]
            self.fileNamesBySubjectKey = [:]
            self.fileNamesByBlueskyRkey = [:]
            for (name, entry) in entriesByFileName {
                update(entry, named: name)
            }
        }

        mutating func update(_ entry: ExternalFileEntry?, named name: String) {
            let oldKey = entriesByFileName[name]?.subjectKey
            entriesByFileName[name] = entry
            let newKey = entry?.subjectKey
            guard oldKey != newKey else { return }
            if let oldKey {
                fileNamesBySubjectKey[oldKey]?.remove(name)
                if fileNamesBySubjectKey[oldKey]?.isEmpty == true { fileNamesBySubjectKey[oldKey] = nil }
                if let rkey = Self.blueskyRkey(of: oldKey) {
                    fileNamesByBlueskyRkey[rkey]?.remove(name)
                    if fileNamesByBlueskyRkey[rkey]?.isEmpty == true { fileNamesByBlueskyRkey[rkey] = nil }
                }
            }
            if let newKey {
                fileNamesBySubjectKey[newKey, default: []].insert(name)
                if let rkey = Self.blueskyRkey(of: newKey) {
                    fileNamesByBlueskyRkey[rkey, default: []].insert(name)
                }
            }
        }

        func matchingFileNames(for subjectKey: String, external: ExternalReaction, ownedOnly: Bool = false) -> [String] {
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
            if ownedOnly {
                return matches.filter { entriesByFileName[$0]?.isOwnedRecord == true }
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
    private let cacheDirectory: URL?
    private let storePath: String?
    private var didAttemptDiskLoad = false
    private var revision: UInt64 = 0
    private var entries: [Key: Entry] = [:]
    private var externalRevisions: [ExternalFolderKey: UInt64] = [:]
    private var externalFolders: [ExternalFolderKey: ExternalFolderIndex] = [:]
    private var persistenceScheduled = false
    private var keysBySegment: [Int: Set<Key>] = [:]
    private var dirtySegments: Set<Int> = []

    package init(cacheDirectory: URL? = nil, storePath: String? = nil) {
        self.cacheDirectory = cacheDirectory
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

    /// Replaces the cache contents for the primary partition with the entries seen during
    /// the latest snapshot pass, pruning deleted primary files while preserving mounted partitions.
    package func replaceAll(with updatedEntries: [Key: Entry], from previous: UInt64, changed: Bool = true) {
        lock.withLock {
            guard revision == previous else { return }
            revision &+= 1
            if changed, cacheDirectory != nil {
                for (key, entry) in updatedEntries where key.partition == .primary {
                    if let old = entries[key], old.fingerprint == entry.fingerprint,
                       old.isDataless == entry.isDataless,
                       old.sidecarFingerprints == entry.sidecarFingerprints { continue }
                    updateSegmentKeyLocked(key, external: false, present: true)
                }
                for key in entries.keys where key.partition == .primary && updatedEntries[key] == nil {
                    updateSegmentKeyLocked(key, external: false, present: false)
                }
                schedulePersistLocked()
            }
            var merged = updatedEntries
            for (key, entry) in entries where key.partition != .primary && merged[key] == nil {
                merged[key] = entry
            }
            entries = merged
        }
    }

    /// Reconciles one root partition (`primary` or `.mounted(bindingID, generation)`).
    /// Entries belonging to the partition are pruned ONLY when `coverage == .current`,
    /// ensuring offline, denied, scanning, stale, or truncated roots never lose cached entries.
    package func reconcilePartition(
        _ partition: RootPartitionKey,
        coverage: RootCoverageStatus,
        updates: [Key: Entry],
        from previous: UInt64
    ) {
        lock.withLock {
            guard revision == previous else { return }
            revision &+= 1
            var changed = false
            for (key, entry) in updates where key.partition == partition {
                if let existing = entries[key],
                   existing.fingerprint == entry.fingerprint,
                   existing.isDataless == entry.isDataless,
                   existing.sidecarFingerprints == entry.sidecarFingerprints
                {
                    continue
                }
                entries[key] = entry
                if cacheDirectory != nil {
                    updateSegmentKeyLocked(key, external: false, present: true)
                }
                changed = true
            }
            if coverage == .current {
                let staleKeys = entries.keys.filter { $0.partition == partition && updates[$0] == nil }
                for key in staleKeys {
                    entries.removeValue(forKey: key)
                    if cacheDirectory != nil {
                        updateSegmentKeyLocked(key, external: false, present: false)
                    }
                    changed = true
                }
            }
            if changed, cacheDirectory != nil {
                schedulePersistLocked()
            }
        }
    }

    /// Removes all cached entries owned by any generation of `bindingID` (called on detach or rebind).
    package func invalidatePartition(bindingID: RootBindingID) {
        lock.withLock {
            let matching = entries.keys.filter { $0.partition.bindingID == bindingID }
            guard !matching.isEmpty else { return }
            revision &+= 1
            for key in matching {
                entries.removeValue(forKey: key)
                if cacheDirectory != nil {
                    updateSegmentKeyLocked(key, external: false, present: false)
                }
            }
            if cacheDirectory != nil {
                schedulePersistLocked()
            }
        }
    }

    /// Prunes persisted or in-memory mounted partition entries whose `(bindingID, generation)` is
    /// no longer in the store's active mounted binding set (e.g. after detach or generation bump).
    package func pruneOrphanedMountedPartitions(keeping activePartitions: Set<RootPartitionKey>) {
        lock.withLock {
            let staleKeys = entries.keys.filter { key in
                key.partition != .primary && !activePartitions.contains(key.partition)
            }
            guard !staleKeys.isEmpty else { return }
            revision &+= 1
            for key in staleKeys {
                entries.removeValue(forKey: key)
                if cacheDirectory != nil {
                    updateSegmentKeyLocked(key, external: false, present: false)
                }
            }
            if cacheDirectory != nil {
                schedulePersistLocked()
            }
        }
    }

    /// Keeps the digests taken of files, each on the entry it was taken under: one whose
    /// file has changed since, and so has another fingerprint, is left without.
    package func recordContentDigests(_ digests: [Key: (fingerprint: FileFingerprint, digest: ContentDigest)]) {
        guard !digests.isEmpty else { return }
        lock.withLock {
            var didChange = false
            for (key, taken) in digests {
                guard let entry = entries[key], entry.fingerprint == taken.fingerprint,
                      entry.contentDigest != taken.digest
                else { continue }
                entries[key] = entry.with(contentDigest: taken.digest)
                if cacheDirectory != nil {
                    updateSegmentKeyLocked(key, external: false, present: true)
                }
                didChange = true
            }
            guard didChange else { return }
            // A pass that read the entries before this must not put them back without their digests.
            revision &+= 1
            schedulePersistLocked()
        }
    }

    /// Returns the currently cached external-reaction entries for `folderKey`.
    package func externalEntries(for folderKey: ExternalFolderKey) -> (UInt64, [String: ExternalFileEntry]) {
        lock.withLock {
            loadFromDiskLockedIfNeeded()
            let revision = externalRevisions[folderKey, default: 0]
            externalRevisions[folderKey] = revision
            return (revision, externalFolders[folderKey]?.entriesByFileName ?? [:])
        }
    }

    /// Commits reconciliation deltas. A concurrent mutation requires a fresh scan.
    func reconcileExternalEntries(
        for folder: ExternalFolderKey,
        updates: [String: ExternalFileEntry],
        removals: [String],
        from previous: UInt64
    ) -> Bool {
        lock.withLock {
            guard externalRevisions[folder, default: 0] == previous else { return false }
            guard !updates.isEmpty || !removals.isEmpty else { return true }
            for (name, entry) in updates {
                updateExternalEntryLocked(entry, named: name, in: folder)
            }
            for name in removals {
                updateExternalEntryLocked(nil, named: name, in: folder)
            }
            externalRevisions[folder, default: 0] &+= 1
            schedulePersistLocked()
            return true
        }
    }

    func matchingExternalFileNames(
        in folder: ExternalFolderKey, subjectKey: String, external: ExternalReaction, ownedOnly: Bool = false
    ) -> [String] {
        lock.withLock {
            externalFolders[folder]?.matchingFileNames(for: subjectKey, external: external, ownedOnly: ownedOnly) ?? []
        }
    }

    func recordExternalEntry(_ entry: ExternalFileEntry, fileName: String, in folder: ExternalFolderKey) {
        lock.withLock {
            loadFromDiskLockedIfNeeded()
            updateExternalEntryLocked(entry, named: fileName, in: folder)
            externalRevisions[folder, default: 0] &+= 1
            schedulePersistLocked()
        }
    }

    func removeExternalEntries(fileNames: [String], in folder: ExternalFolderKey) {
        guard !fileNames.isEmpty else { return }
        lock.withLock {
            loadFromDiskLockedIfNeeded()
            for name in fileNames {
                updateExternalEntryLocked(nil, named: name, in: folder)
            }
            externalRevisions[folder, default: 0] &+= 1
            schedulePersistLocked()
        }
    }

    private func updateExternalEntryLocked(_ entry: ExternalFileEntry?, named name: String, in folder: ExternalFolderKey) {
        guard externalFolders[folder]?.entriesByFileName[name] != entry else { return }
        externalFolders[folder, default: ExternalFolderIndex()].update(entry, named: name)
        if cacheDirectory != nil {
            let key = Key(reactionID: folder.reactionID, folderName: folder.folderName, fileName: name)
            updateSegmentKeyLocked(key, external: true, present: entry != nil)
        }
    }

    /// Removes all cached entries.
    package func removeAll() {
        lock.withLock {
            didAttemptDiskLoad = true
            revision &+= 1
            entries.removeAll()
            for folder in Array(externalRevisions.keys) { externalRevisions[folder, default: 0] &+= 1 }
            externalFolders.removeAll()
            dirtySegments.formUnion(keysBySegment.keys)
            keysBySegment.removeAll()
            schedulePersistLocked()
        }
    }

    private func updateSegmentKeyLocked(_ key: Key, external: Bool, present: Bool) {
        let number = StoreCatalogCache.segment(for: key, external: external)
        if present {
            keysBySegment[number, default: []].insert(key)
        } else {
            keysBySegment[number]?.remove(key)
            if keysBySegment[number]?.isEmpty == true { keysBySegment[number] = nil }
        }
        dirtySegments.insert(number)
    }

    private func schedulePersistLocked() {
        guard cacheDirectory != nil, storePath != nil, !dirtySegments.isEmpty, !persistenceScheduled else { return }
        persistenceScheduled = true
        persistenceQueue.async { self.writeDirtySegments() }
    }

    private func writeDirtySegments() {
        guard let cacheDirectory, let storePath else { return }
        let segments = lock.withLock {
            persistenceScheduled = false
            let segments = dirtySegments.sorted()
            dirtySegments.removeAll(keepingCapacity: true)
            return segments
        }
        for number in segments {
            let segment = lock.withLock {
                var segment = StoreCatalogCache.Segment()
                for key in keysBySegment[number] ?? [] {
                    if number < StoreCatalogCache.itemSegmentCount {
                        segment.entries[key] = entries[key]
                    } else {
                        let folder = ExternalFolderKey(reactionID: key.reactionID, folderName: key.folderName)
                        if let entry = externalFolders[folder]?.entriesByFileName[key.fileName] {
                            segment.externalEntries[folder, default: [:]][key.fileName] = entry
                        }
                    }
                }
                return segment
            }
            StoreCatalogCache.saveSegment(segment, number: number, storePath: storePath, in: cacheDirectory)
        }
    }

    private func loadFromDiskLockedIfNeeded() {
        guard !didAttemptDiskLoad else { return }
        didAttemptDiskLoad = true
        guard let cacheDirectory, let storePath,
              let loaded = StoreCatalogCache.load(from: cacheDirectory, expectedStorePath: storePath)
        else { return }
        entries = loaded.entries
        externalFolders = loaded.externalEntries.mapValues(ExternalFolderIndex.init(entriesByFileName:))
        for key in entries.keys {
            keysBySegment[StoreCatalogCache.segment(for: key), default: []].insert(key)
        }
        for (folder, byName) in loaded.externalEntries {
            for name in byName.keys {
                let key = Key(reactionID: folder.reactionID, folderName: folder.folderName, fileName: name)
                keysBySegment[StoreCatalogCache.segment(for: key, external: true), default: []].insert(key)
            }
        }
    }
}
