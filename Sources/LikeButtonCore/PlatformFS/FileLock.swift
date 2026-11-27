// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Windows)
import CWindowsSystem
#endif

/// Serializes access across threads and OS processes using kernel advisory locks
/// (`flock` on POSIX, `LockFileEx` on Windows). Locks are automatically released by
/// the kernel if a process crashes, avoiding stale lock files and lock-stealing races.
package enum FileLock {
    private static let heldLocksKey = "com.memorysynchub.universal-like-button.heldFileLocks"

    /// Runs `body` while holding an exclusive advisory lock on `lockFile`.
    /// Synchronous re-entrant acquisitions on the same thread share the held lock.
    package static func withLock<Result>(at lockFile: URL, _ body: () throws -> Result) throws -> Result {
        let parentDirectory = lockFile.deletingLastPathComponent()
        #if os(Windows)
        try VerifiedPath.ensureDirectory(parentDirectory, create: true)
        #endif
        let key = parentDirectory
            .resolvingSymlinksInPath()
            .appending(path: lockFile.lastPathComponent)
            .standardizedFileURL
            .path(percentEncoded: false)
        let threadDictionary = Thread.current.threadDictionary
        var held = (threadDictionary[heldLocksKey] as? Set<String>) ?? []
        if held.contains(key) {
            return try body()
        }

        #if os(Windows)
        let handle = lockFile.withWindowsPath { windows_lock_file($0) }
        guard handle != 0 else { throw POSIXError(.EIO) }
        defer { windows_unlock_file(handle) }
        #else
        let descriptor = try VerifiedPath.openFile(lockFile, flags: O_CREAT | O_RDWR)
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_nlink == 1 else {
            close(descriptor)
            throw POSIXError(.EINVAL)
        }
        defer { close(descriptor) }

        let deadline = ContinuousClock.now + .seconds(10)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard ContinuousClock.now < deadline else { throw POSIXError(.ETIMEDOUT) }
            if code == EINTR { continue }
            if code == EWOULDBLOCK { Thread.sleep(forTimeInterval: 0.01); continue }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        let parent = try VerifiedPath.directory(parentDirectory)
        defer { close(parent) }
        var current = stat()
        guard fstatat(parent, lockFile.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_dev == metadata.st_dev, current.st_ino == metadata.st_ino else {
            throw POSIXError(.ESTALE)
        }
        #endif

        held.insert(key)
        threadDictionary[heldLocksKey] = held
        defer {
            var remaining = (threadDictionary[heldLocksKey] as? Set<String>) ?? []
            remaining.remove(key)
            threadDictionary[heldLocksKey] = remaining
        }
        return try body()
    }
}
