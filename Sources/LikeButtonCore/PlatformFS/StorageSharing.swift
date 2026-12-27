// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Makes two files that hold the same bytes keep them once, on a file system that can:
/// APFS, Btrfs, XFS. Each stays a file of its own, with its own name, extended
/// attributes, permissions and dates, and writing to either leaves the other as it was.
/// The marks macOS keeps on a file for itself (`com.apple.quarantine`,
/// `com.apple.provenance`) are the system's to set again on a file made anew.
enum StorageSharing {
    enum Outcome: Equatable, Sendable {
        /// The duplicate now shares the original's storage.
        case shared
        /// The two shared their storage already.
        case alreadyShared
        /// The two do not hold the same bytes, hold none, or are one file under two names.
        case notDuplicates
        /// The file system cannot make files share storage, or the two are on different volumes.
        case unsupported
    }

    /// Replaces `duplicate` with a file that shares `original`'s storage and keeps all
    /// else `duplicate` had, after comparing every byte of the two. The replacement is
    /// made in `staging`, a folder on the same volume, and takes the duplicate's place in
    /// one step, so the duplicate is whole at every moment. Reads only what is on this
    /// machine: a file left in the cloud is an error.
    static func share(_ duplicate: URL, with original: URL, staging: URL) throws -> Outcome {
        #if os(Windows)
        return .unsupported
        #else
        try VerifiedPath.withLocalFileAccess {
            guard !FileAvailability.isDataless(duplicate), !FileAvailability.isDataless(original) else {
                throw LocalFileReadError.datalessCloudFile
            }
            do {
                return try shareLocalFiles(duplicate, with: original, staging: staging)
            } catch let error as POSIXError where error.code == .EDEADLK {
                throw LocalFileReadError.datalessCloudFile
            }
        }
        #endif
    }

    #if !os(Windows)
    private static func shareLocalFiles(_ duplicate: URL, with original: URL, staging: URL) throws -> Outcome {
        let originalFile = try VerifiedPath.openFile(original)
        defer { close(originalFile) }
        let duplicateFile = try VerifiedPath.openFile(duplicate)
        defer { close(duplicateFile) }
        var originalInfo = stat()
        var duplicateInfo = stat()
        guard fstat(originalFile, &originalInfo) == 0, fstat(duplicateFile, &duplicateInfo) == 0 else {
            throw VerifiedPath.systemError
        }
        #if canImport(Darwin)
        guard (originalInfo.st_flags & UInt32(SF_DATALESS)) == 0,
              (duplicateInfo.st_flags & UInt32(SF_DATALESS)) == 0
        else {
            throw LocalFileReadError.datalessCloudFile
        }
        #endif
        guard originalInfo.st_dev == duplicateInfo.st_dev else { return .unsupported }
        guard originalInfo.st_ino != duplicateInfo.st_ino, originalInfo.st_size == duplicateInfo.st_size,
              originalInfo.st_size > 0
        else { return .notDuplicates }
        #if canImport(Darwin)
        if let identifier = cloneIdentifier(of: originalFile), identifier == cloneIdentifier(of: duplicateFile) {
            return .alreadyShared
        }
        #endif

        // Sharing costs nothing where it can be done, so it is tried before the bytes
        // are read: on a file system that cannot, nothing is read at all.
        let replacement = staging.appending(path: "shared-\(UUID().uuidString)", directoryHint: .notDirectory)
        guard try VerifiedPath.cloneRegularFile(originalFile, to: replacement) else { return .unsupported }
        do {
            // Compare the actual staged replacement bytes (not the live original FD) against
            // duplicateFile so an in-place edit to originalFile between clone and comparison
            // can never substitute mismatched bytes into duplicate.
            let replacementFile = try VerifiedPath.openFile(replacement, flags: O_RDONLY)
            let bytesMatch: Bool
            do {
                defer { close(replacementFile) }
                var replacementInfo = stat()
                guard fstat(replacementFile, &replacementInfo) == 0,
                      replacementInfo.st_mode & S_IFMT == S_IFREG,
                      replacementInfo.st_size == duplicateInfo.st_size
                else {
                    try VerifiedPath.removeFile(replacement)
                    return .notDuplicates
                }
                bytesMatch = try holdSameBytes(replacementFile, duplicateFile)
            }
            guard bytesMatch else {
                try VerifiedPath.removeFile(replacement)
                return .notDuplicates
            }
            try carryEverythingButContent(from: duplicateFile, at: duplicate, to: replacement)
            try put(replacement, inPlaceOf: duplicate, comparedAs: duplicateInfo)
        } catch {
            try? VerifiedPath.removeFile(replacement)
            throw error
        }
        return .shared
    }

    private static func holdSameBytes(_ one: Int32, _ other: Int32) throws -> Bool {
        let chunkSize = 1 << 20
        let first = UnsafeMutableRawBufferPointer.allocate(byteCount: chunkSize, alignment: 16)
        defer { first.deallocate() }
        let second = UnsafeMutableRawBufferPointer.allocate(byteCount: chunkSize, alignment: 16)
        defer { second.deallocate() }
        var offset: off_t = 0
        while true {
            let firstCount = try readFully(one, into: first, at: offset)
            let secondCount = try readFully(other, into: second, at: offset)
            guard firstCount == secondCount else { return false }
            if firstCount == 0 { return true }
            guard memcmp(first.baseAddress!, second.baseAddress!, firstCount) == 0 else { return false }
            offset += off_t(firstCount)
        }
    }

    /// Reads until the buffer is full or the file ends, and returns how much was read.
    private static func readFully(_ file: Int32, into buffer: UnsafeMutableRawBufferPointer, at offset: off_t) throws -> Int {
        var total = 0
        while total < buffer.count {
            let count = pread(file, buffer.baseAddress! + total, buffer.count - total, offset + off_t(total))
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw VerifiedPath.systemError
            }
            total += count
        }
        return total
    }

    /// Gives the replacement the duplicate's extended attributes, permissions and dates,
    /// in place of the original's, which it has from being made of the original. The
    /// creation date is among them on a Mac; Linux lets none be set.
    private static func carryEverythingButContent(from duplicateFile: Int32, at duplicate: URL, to replacement: URL) throws {
        // A clone of a read-only original inherits its mode; make the staged replacement
        // owner-writable while replacing metadata, then restore the duplicate's own mode.
        let initial = try VerifiedPath.openFile(replacement, flags: O_RDONLY)
        let chmodStatus = fchmod(initial, 0o600)
        let chmodError = chmodStatus == 0 ? nil : VerifiedPath.systemError
        close(initial)
        if let chmodError { throw chmodError }

        let output = try VerifiedPath.openFile(replacement, flags: O_RDWR)
        defer { close(output) }
        #if canImport(Darwin)
        for attribute in try VerifiedPath.extendedAttributeNames(of: output) {
            // What the system keeps on a file for itself cannot be removed, and is not the original's to lose.
            _ = attribute.cString.withUnsafeBufferPointer { fremovexattr(output, $0.baseAddress!, 0) }
        }
        guard fcopyfile(duplicateFile, output, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
            throw VerifiedPath.systemError
        }
        // The metadata copied holds no creation date: the replacement has the original's,
        // which the system moves back to the duplicate's modification date where that is
        // the earlier of the two.
        var info = stat()
        guard fstat(duplicateFile, &info) == 0 else { throw VerifiedPath.systemError }
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var creationTime = info.st_birthtimespec
        guard fsetattrlist(output, &request, &creationTime, MemoryLayout<timespec>.size, 0) == 0 else {
            throw VerifiedPath.systemError
        }
        #else
        for name in StoreRelocator.carriedAttributeNames {
            guard let value = ExtendedAttribute.value(name, of: duplicate) else { continue }
            try ExtendedAttribute.set(name, to: value, on: replacement)
        }
        var info = stat()
        guard fstat(duplicateFile, &info) == 0, fchmod(output, info.st_mode & 0o777) == 0 else {
            throw VerifiedPath.systemError
        }
        let times = [info.st_atim, info.st_mtim]
        guard futimens(output, times) == 0 else { throw VerifiedPath.systemError }
        #endif
    }

    /// Renames the replacement over the duplicate, unless the duplicate is no longer the
    /// file that was compared.
    private static func put(_ replacement: URL, inPlaceOf duplicate: URL, comparedAs compared: stat) throws {
        let source = try VerifiedPath.directory(replacement.deletingLastPathComponent())
        defer { close(source) }
        let destination = try VerifiedPath.directory(duplicate.deletingLastPathComponent())
        defer { close(destination) }
        var current = stat()
        guard fstatat(destination, duplicate.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw VerifiedPath.systemError
        }
        guard current.st_ino == compared.st_ino, current.st_size == compared.st_size,
              modificationNanoseconds(of: current) == modificationNanoseconds(of: compared)
        else { throw POSIXError(.ESTALE) }
        guard renameat(source, replacement.lastPathComponent, destination, duplicate.lastPathComponent) == 0 else {
            throw VerifiedPath.systemError
        }
    }

    private static func modificationNanoseconds(of info: stat) -> Int64 {
        #if canImport(Darwin)
        Int64(info.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(info.st_mtimespec.tv_nsec)
        #else
        Int64(info.st_mtim.tv_sec) &* 1_000_000_000 &+ Int64(info.st_mtim.tv_nsec)
        #endif
    }
    #endif

    #if canImport(Darwin)
    /// What APFS numbers a file's storage by: two files with one number share all of it,
    /// and a file written to after it was cloned has a number of its own again. Nil on a
    /// file system that does not say.
    static func cloneIdentifier(of file: Int32) -> UInt64? {
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID)
        // The answer is its own length in four bytes, then the number.
        var answer = [UInt8](repeating: 0, count: MemoryLayout<UInt32>.size + MemoryLayout<UInt64>.size)
        guard fgetattrlist(file, &request, &answer, answer.count, UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0 else { return nil }
        let length = answer.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        guard length == UInt32(answer.count) else { return nil }
        return answer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: MemoryLayout<UInt32>.size, as: UInt64.self) }
    }
    #endif
}
