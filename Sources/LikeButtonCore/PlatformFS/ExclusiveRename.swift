// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#if canImport(CLinuxFileSystem)
import CLinuxFileSystem
#endif
#if os(Windows)
import CWindowsSystem
#endif

extension FileManager {
    /// Renames a file or folder in one step that never replaces anything: when
    /// something is already at `destination`, even something another process put there
    /// at the same moment, nothing moves and the error's code is `EEXIST`.
    func renameWithoutReplacing(_ source: URL, to destination: URL) throws {
        #if os(Windows)
        let status = source.withWindowsPath { from in
            destination.withWindowsPath { to in windows_rename_without_replacing(from, to) }
        }
        if status == WINDOWS_SYSTEM_EXISTS { throw POSIXError(.EEXIST) }
        if status != 0 { throw POSIXError(.EIO) }
        #else
        let sourceParent = try VerifiedPath.directory(source.deletingLastPathComponent())
        defer { close(sourceParent) }
        let targetParent = try VerifiedPath.directory(destination.deletingLastPathComponent())
        defer { close(targetParent) }
        guard VerifiedPath.isComponent(source.lastPathComponent), VerifiedPath.isComponent(destination.lastPathComponent)
        else { throw POSIXError(.EINVAL) }
        #if canImport(Darwin)
        let result = renameatx_np(sourceParent, source.lastPathComponent, targetParent, destination.lastPathComponent, UInt32(RENAME_EXCL))
        #else
        let result = linux_rename_without_replacing(sourceParent, source.lastPathComponent, targetParent, destination.lastPathComponent)
        #endif
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        #endif
    }

    /// Whether two locations name one file or folder, as two spellings of a name do on a
    /// file system that takes upper and lower case for the same.
    func isSameFile(_ first: URL, _ second: URL) -> Bool {
        guard let first = PlatformFileIdentity.of(first), let second = PlatformFileIdentity.of(second) else { return false }
        return first == second
    }
}
