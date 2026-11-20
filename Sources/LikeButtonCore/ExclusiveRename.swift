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

extension FileManager {
    /// Renames a file or folder in one step that never replaces anything: when
    /// something is already at `destination`, even something another process put there
    /// at the same moment, nothing moves and the error's code is `EEXIST`.
    func renameWithoutReplacing(_ source: URL, to destination: URL) throws {
        let result = source.withUnsafeFileSystemRepresentation { from -> Int32 in
            destination.withUnsafeFileSystemRepresentation { to -> Int32 in
                guard let from, let to else { return -1 }
                #if canImport(Darwin)
                return renamex_np(from, to, UInt32(RENAME_EXCL))
                #else
                return linux_rename_without_replacing(from, to)
                #endif
            }
        }
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Whether two locations name one file or folder, as two spellings of a name do on a
    /// file system that takes upper and lower case for the same.
    func isSameFile(_ first: URL, _ second: URL) -> Bool {
        func identity(_ url: URL) -> (volume: Int, file: UInt64)? {
            guard let attributes = try? attributesOfItem(atPath: url.path(percentEncoded: false)),
                  let volume = (attributes[.systemNumber] as? NSNumber)?.intValue,
                  let file = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
            else { return nil }
            return (volume, file)
        }
        guard let first = identity(first), let second = identity(second) else { return false }
        return first == second
    }
}
