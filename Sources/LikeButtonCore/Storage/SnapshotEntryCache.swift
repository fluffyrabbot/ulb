// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Thread-safe, stat-validated in-memory cache of parsed item snapshot entries.
///
/// Entries are keyed by `(reactionID, relativePath)` (where `relativePath` includes
/// `reaction.folderName` and the item's filename) and validated against POSIX `lstat`
/// metadata (`deviceID`, `inode`, `fileSize`, `mtimeNs`, `ctimeNs`) plus `isDataless`.
/// Including `ctimeNs` guarantees immediate invalidation on extended-attribute updates
/// (`setxattr` / `removexattr`), which advance `ctime` without modifying `mtime`.
///
/// No data is written to disk: the folders remain the sole source of truth.
package final class SnapshotEntryCache: @unchecked Sendable {
    package struct Key: Hashable, Sendable {
        package let reactionID: ReactionID
        package let relativePath: String

        package init(reactionID: ReactionID, relativePath: String) {
            self.reactionID = reactionID
            self.relativePath = relativePath
        }
    }

    package struct FileFingerprint: Equatable, Sendable {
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

        package init(
            fingerprint: FileFingerprint,
            isDataless: Bool,
            item: Item,
            fileSize: Int?,
            modificationDate: Date?
        ) {
            self.fingerprint = fingerprint
            self.isDataless = isDataless
            self.item = item
            self.fileSize = fileSize
            self.modificationDate = modificationDate
        }
    }

    private let lock = NSLock()
    private var revision: UInt64 = 0
    private var entries: [Key: Entry] = [:]

    package init() {}

    package var count: Int {
        lock.withLock { entries.count }
    }

    /// Returns a copy-on-write snapshot of all currently cached entries.
    package func snapshotEntries() -> (UInt64, [Key: Entry]) {
        lock.withLock { (revision, entries) }
    }

    /// Replaces the cache contents with the entries seen during the latest snapshot pass,
    /// pruning any keys for files that were deleted, moved, or renamed.
    package func replaceAll(with updatedEntries: [Key: Entry], from previous: UInt64) {
        lock.withLock {
            guard revision == previous else { return }
            revision &+= 1
            entries = updatedEntries
        }
    }

    /// Removes all cached entries.
    package func removeAll() {
        lock.withLock {
            revision &+= 1
            entries.removeAll()
        }
    }
}
