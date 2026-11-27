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
        try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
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
        let descriptor = lockFile.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else {
                errno = EINVAL
                return -1
            }
            return open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        }
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(descriptor) }

        while flock(descriptor, LOCK_EX) != 0 {
            let code = errno
            if code == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer { _ = flock(descriptor, LOCK_UN) }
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
