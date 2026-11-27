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

/// The platform identity of a file or directory on disk: its volume and file index.
package struct PlatformFileIdentity: Equatable, Hashable, Sendable {
    package let volume: UInt64
    package let file: UInt64

    /// Returns the identity of the file or directory at `url`, or `nil` if unavailable.
    package static func of(_ url: URL) -> PlatformFileIdentity? {
        #if os(Windows)
        var volume: UInt32 = 0
        var file: UInt64 = 0
        let status = url.withWindowsPath { path in
            windows_file_identity(path, &volume, &file)
        }
        guard status == 0 else { return nil }
        return PlatformFileIdentity(volume: UInt64(volume), file: file)
        #else
        return url.withUnsafeFileSystemRepresentation { path -> PlatformFileIdentity? in
            guard let path else { return nil }
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { return nil }
            return PlatformFileIdentity(
                volume: UInt64(bitPattern: Int64(info.st_dev)),
                file: UInt64(info.st_ino)
            )
        }
        #endif
    }
}
