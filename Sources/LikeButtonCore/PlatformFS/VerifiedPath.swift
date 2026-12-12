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
#if canImport(CLinuxFileSystem)
import CLinuxFileSystem
#endif

package enum VerifiedPath {
    package static func isComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
            && !name.contains("\\") && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    package static func validate(_ url: URL) throws {
        guard url.isFileURL, ["", "localhost"].contains(url.host()?.lowercased() ?? ""),
              !url.pathComponents.contains(".."), !url.pathComponents.contains("."),
              !url.path(percentEncoded: false).unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
        else { throw CocoaError(.fileReadInvalidFileName) }
    }

    #if !os(Windows)
    static var systemError: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    static func directory(_ url: URL, create: Bool = false, readable: Bool = false) throws -> Int32 {
        try validate(url)
        var parts = Array(url.pathComponents.dropFirst())
        #if canImport(Darwin)
        let access: Int32 = readable ? O_RDONLY : O_SEARCH
        // These system-owned aliases are how Foundation spells temporary paths.
        if let first = parts.first, ["tmp", "var", "etc"].contains(first) { parts.insert("private", at: 0) }
        if !create {
            let descriptor = open("/" + parts.joined(separator: "/"), access | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard descriptor >= 0 else { throw systemError }
            return descriptor
        }
        let flags = access | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        #else
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        #endif
        var current = open("/", flags)
        guard current >= 0 else { throw systemError }
        for part in parts {
            var next = openat(current, part, flags)
            if next < 0 && errno == ENOENT && create {
                if mkdirat(current, part, 0o700) == 0 || errno == EEXIST {
                    next = openat(current, part, flags)
                }
            }
            let failure = next < 0 ? systemError : nil
            close(current)
            if let failure { throw failure }
            current = next
        }
        return current
    }

    static func openFile(_ url: URL, flags: Int32 = O_RDONLY, allowDirectory: Bool = false) throws -> Int32 {
        try validate(url)
        let parent = try directory(url.deletingLastPathComponent(), create: flags & O_CREAT != 0)
        defer { close(parent) }
        let name = url.lastPathComponent
        let options = flags | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
        var descriptor = openat(parent, name, options, 0o600)
        // A competing creator can change the name during the kernel's no-follow lookup.
        if descriptor < 0 && errno == ENOENT && flags & O_CREAT != 0 {
            descriptor = openat(parent, name, options, 0o600)
        }
        guard descriptor >= 0 else { throw systemError }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG || (allowDirectory && info.st_mode & S_IFMT == S_IFDIR)
        else {
            close(descriptor)
            throw POSIXError(.EINVAL)
        }
        return descriptor
    }

    private static func posixWrite(_ descriptor: Int32, _ pointer: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        Darwin.write(descriptor, pointer, count)
        #elseif canImport(Glibc)
        Glibc.write(descriptor, pointer, count)
        #elseif canImport(Musl)
        Musl.write(descriptor, pointer, count)
        #endif
    }

    /// Streams a regular file into `directoryURL` without following symlinks on source or destination,
    /// preserving extension, mode, and Darwin extended attributes (`com.apple.quarantine`, resource forks)
    /// within `maximumBytes`.
    package static func stageRegularFile(
        _ sourceURL: URL,
        into directoryURL: URL,
        fileName: String,
        maximumBytes: Int,
        preserveMetadata: Bool = true
    ) throws -> (url: URL, byteCount: Int) {
        guard sourceURL.isFileURL else {
            throw POSIXError(.EINVAL)
        }
        let sourceDescriptor = try openFile(sourceURL, flags: O_RDONLY)
        defer { close(sourceDescriptor) }

        var sourceInfo = stat()
        guard fstat(sourceDescriptor, &sourceInfo) == 0,
              sourceInfo.st_mode & S_IFMT == S_IFREG
        else {
            throw POSIXError(.EINVAL)
        }
        guard sourceInfo.st_size <= Int64(maximumBytes) else {
            throw POSIXError(.EFBIG)
        }
        #if canImport(Darwin)
        let preflightMetadataBytes = preserveMetadata
            ? try xattrByteCount(of: sourceDescriptor, valueLimit: maximumBytes, allowMissingAttribute: true)
            : 0
        guard sourceInfo.st_size <= Int64(maximumBytes - preflightMetadataBytes) else {
            throw POSIXError(.EFBIG)
        }
        #else
        let preflightMetadataBytes = 0
        #endif

        try ensureDirectory(directoryURL, create: true)
        let resolvedName = truncatedFileNamePreservingExtension(fileName, maximumLength: 180)
        let destinationURL = directoryURL.appending(path: resolvedName, directoryHint: .notDirectory)

        let destinationDescriptor = try openFile(destinationURL, flags: O_WRONLY | O_CREAT | O_EXCL)
        var shouldRemoveDestination = true
        defer {
            close(destinationDescriptor)
            if shouldRemoveDestination {
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }

        let chunkSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var totalWritten = 0

        while true {
            let bytesRead: Int = buffer.withUnsafeMutableBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else { return -1 }
                while true {
                    let count = read(sourceDescriptor, baseAddress, chunkSize)
                    if count < 0 && errno == EINTR { continue }
                    return count
                }
            }
            if bytesRead == 0 {
                break
            }
            if bytesRead < 0 {
                throw systemError
            }
            if totalWritten + preflightMetadataBytes + bytesRead > maximumBytes {
                throw POSIXError(.EFBIG)
            }

            var writtenOffset = 0
            while writtenOffset < bytesRead {
                let wrote: Int = buffer.withUnsafeBytes { rawBuffer in
                    guard let baseAddress = rawBuffer.baseAddress?.advanced(by: writtenOffset) else { return -1 }
                    while true {
                        let count = posixWrite(destinationDescriptor, baseAddress, bytesRead - writtenOffset)
                        if count < 0 && errno == EINTR { continue }
                        return count
                    }
                }
                if wrote < 0 {
                    throw systemError
                }
                writtenOffset += wrote
            }
            totalWritten += bytesRead
        }

        #if canImport(Darwin)
        if !preserveMetadata {
            shouldRemoveDestination = false
            return (destinationURL, totalWritten)
        }
        try copyExtendedAttributes(
            from: sourceDescriptor,
            to: destinationDescriptor,
            remainingBudget: max(0, maximumBytes - totalWritten)
        )
        guard fcopyfile(sourceDescriptor, destinationDescriptor, nil, copyfile_flags_t(COPYFILE_SECURITY)) == 0 else {
            throw systemError
        }
        let copiedMetadataBytes = try xattrByteCount(
            of: destinationDescriptor,
            valueLimit: max(0, maximumBytes - totalWritten),
            allowMissingAttribute: false
        )
        guard totalWritten + copiedMetadataBytes <= maximumBytes else {
            throw POSIXError(.EFBIG)
        }
        #else
        let copiedMetadataBytes = 0
        let times = [sourceInfo.st_atim, sourceInfo.st_mtim]
        guard futimens(destinationDescriptor, times) == 0 else {
            throw systemError
        }
        #endif
        let writableMode = (sourceInfo.st_mode & 0o777) | 0o600
        guard fchmod(destinationDescriptor, writableMode) == 0 else {
            throw systemError
        }

        shouldRemoveDestination = false
        return (destinationURL, totalWritten + copiedMetadataBytes)
    }

    /// Reads up to `maximumBytes` from a regular non-symlink local file, throwing `EFBIG`
    /// before allocating the full buffer if `fstat` or streamed bytes exceed the limit.
    package static func readRegularData(
        _ sourceURL: URL,
        maximumBytes: Int,
        shouldCancel: (() -> Bool)? = nil
    ) throws -> Data {
        guard sourceURL.isFileURL, maximumBytes >= 0 else {
            throw POSIXError(.EINVAL)
        }
        if shouldCancel?() == true {
            throw CancellationError()
        }
        let descriptor = try openFile(sourceURL, flags: O_RDONLY)
        defer { close(descriptor) }

        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG
        else {
            throw POSIXError(.EINVAL)
        }
        guard info.st_size <= Int64(maximumBytes) else {
            throw POSIXError(.EFBIG)
        }
        if shouldCancel?() == true {
            throw CancellationError()
        }

        let chunkSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var data = Data()
        data.reserveCapacity(min(max(0, Int(info.st_size)), 256 * 1024))

        while true {
            if shouldCancel?() == true {
                throw CancellationError()
            }
            let bytesRead: Int = buffer.withUnsafeMutableBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else { return -1 }
                while true {
                    let count = read(descriptor, baseAddress, chunkSize)
                    if count < 0 && errno == EINTR { continue }
                    return count
                }
            }
            if bytesRead == 0 {
                break
            }
            if bytesRead < 0 {
                throw systemError
            }
            if data.count + bytesRead > maximumBytes {
                throw POSIXError(.EFBIG)
            }
            data.append(buffer, count: bytesRead)
        }
        return data
    }

    private static func truncatedFileNamePreservingExtension(_ fileName: String, maximumLength: Int) -> String {
        // +2 ensures collapsed trailing whitespace never hides characters past `maximumLength`.
        let fullSafe = PortableFileName.safe(fileName, maximumLength: maximumLength + 2)
        if !fullSafe.isEmpty,
           fullSafe.count <= maximumLength,
           fullSafe.utf8.count <= PortableFileName.maximumFileNameUTF8Bytes
        {
            return fullSafe
        }
        if let dotIndex = fileName.lastIndex(of: "."), dotIndex > fileName.startIndex {
            let rawExtension = String(fileName[fileName.index(after: dotIndex)...])
            let hasInvalidSeparator = rawExtension.unicodeScalars.contains {
                $0 == "/" || $0 == "\\" || $0 == "." || $0.properties.isWhitespace || $0.properties.generalCategory == .control
            }
            if !hasInvalidSeparator {
                let cleanExtension = PortableFileName.truncatedToUTF8Bytes(
                    PortableFileName.safe(rawExtension, maximumLength: 24),
                    limit: 24
                )
                if !cleanExtension.isEmpty && !cleanExtension.contains(" ") {
                    let extensionSuffix = ".\(cleanExtension)"
                    let rawStem = String(fileName[..<dotIndex])
                    let charBudget = max(1, maximumLength - extensionSuffix.count)
                    let utf8Budget = max(1, PortableFileName.maximumFileNameUTF8Bytes - extensionSuffix.utf8.count)
                    var cleanStem = PortableFileName.safe(rawStem, maximumLength: charBudget)
                    cleanStem = PortableFileName.truncatedToUTF8Bytes(cleanStem, limit: utf8Budget)
                    while let last = cleanStem.unicodeScalars.last, last == " " || last == "." {
                        cleanStem.unicodeScalars.removeLast()
                    }
                    let resolvedStem = cleanStem.isEmpty ? "Item" : cleanStem
                    return PortableFileName.name(stem: resolvedStem, fileExtension: cleanExtension)
                }
            }
        }
        var sanitized = PortableFileName.safe(fileName, maximumLength: maximumLength)
        sanitized = PortableFileName.truncatedToUTF8Bytes(sanitized, limit: PortableFileName.maximumFileNameUTF8Bytes)
        while let last = sanitized.unicodeScalars.last, last == " " || last == "." {
            sanitized.unicodeScalars.removeLast()
        }
        return sanitized.isEmpty ? "Item" : sanitized
    }

    #if canImport(Darwin)
    private static let maximumXattrNameListBytes = 1 << 20
    private static let kernelProtectedExtendedAttributes: Set<String> = [
        "com.apple.provenance",
        "com.apple.macl",
        "com.apple.rootless",
    ]

    static func extendedAttributeNames(of descriptor: Int32) throws -> [(name: String, cString: [CChar])] {
        var listLength = flistxattr(descriptor, nil, 0, 0)
        if listLength < 0 {
            if errno == ENOTSUP {
                return []
            }
            throw systemError
        }
        if listLength == 0 {
            return []
        }
        guard listLength <= maximumXattrNameListBytes else {
            throw POSIXError(.EFBIG)
        }
        var namesBuffer = [CChar](repeating: 0, count: listLength)
        var readLength = flistxattr(descriptor, &namesBuffer, listLength, 0)
        if readLength < 0 && errno == ERANGE {
            listLength = flistxattr(descriptor, nil, 0, 0)
            if listLength < 0 {
                if errno == ENOTSUP {
                    return []
                }
                throw systemError
            }
            if listLength == 0 {
                return []
            }
            guard listLength <= maximumXattrNameListBytes else {
                throw POSIXError(.EFBIG)
            }
            namesBuffer = [CChar](repeating: 0, count: listLength)
            readLength = flistxattr(descriptor, &namesBuffer, listLength, 0)
        }
        guard readLength >= 0 else {
            throw errno == ERANGE ? POSIXError(.EFBIG) : systemError
        }
        var entries: [(name: String, cString: [CChar])] = []
        var offset = 0
        while offset < readLength {
            let end = namesBuffer[offset..<readLength].firstIndex(of: 0) ?? readLength
            if end > offset {
                let cString = Array(namesBuffer[offset..<end]) + [0]
                let name = String(decoding: namesBuffer[offset..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
                entries.append((name: name, cString: cString))
            }
            offset = end + 1
        }
        return entries
    }

    package static func copyExtendedAttributes(
        from sourceDescriptor: Int32,
        to destinationDescriptor: Int32,
        remainingBudget: Int
    ) throws {
        var copiedBytes = 0
        for entry in try extendedAttributeNames(of: sourceDescriptor) {
            if entry.name == "com.apple.decmpfs" {
                continue
            }
            if entry.name == XATTR_RESOURCEFORK_NAME {
                let chunkSize = 64 * 1024
                var buffer = [UInt8](repeating: 0, count: chunkSize)
                var offset: UInt32 = 0
                while true {
                    let headroom = max(0, remainingBudget - copiedBytes)
                    let toRead = min(chunkSize, headroom + 1)
                    let bytesRead: Int = entry.cString.withUnsafeBufferPointer { nameBuf in
                        guard let namePtr = nameBuf.baseAddress else { return -1 }
                        return buffer.withUnsafeMutableBytes { raw in
                            fgetxattr(sourceDescriptor, namePtr, raw.baseAddress, toRead, offset, 0)
                        }
                    }
                    if bytesRead < 0 {
                        if errno == ENOATTR {
                            if offset == 0 {
                                break
                            }
                            throw POSIXError(.ENOATTR)
                        }
                        throw systemError
                    }
                    if bytesRead == 0 {
                        break
                    }
                    guard copiedBytes + bytesRead <= remainingBudget else {
                        throw POSIXError(.EFBIG)
                    }
                    let status: Int32 = entry.cString.withUnsafeBufferPointer { nameBuf in
                        guard let namePtr = nameBuf.baseAddress else { return -1 }
                        return buffer.withUnsafeBytes { raw in
                            fsetxattr(destinationDescriptor, namePtr, raw.baseAddress, bytesRead, offset, 0)
                        }
                    }
                    guard status == 0 else {
                        throw systemError
                    }
                    copiedBytes += bytesRead
                    offset += UInt32(bytesRead)
                }
                continue
            }

            let valueSize: Int = entry.cString.withUnsafeBufferPointer { nameBuf in
                guard let namePtr = nameBuf.baseAddress else { return -1 }
                return fgetxattr(sourceDescriptor, namePtr, nil, 0, 0, 0)
            }
            if valueSize < 0 {
                if errno == ENOATTR {
                    continue
                }
                throw systemError
            }
            guard valueSize <= remainingBudget - copiedBytes else {
                throw POSIXError(.EFBIG)
            }

            var value = [UInt8](repeating: 0, count: valueSize)
            let actualRead: Int
            if valueSize == 0 {
                actualRead = 0
            } else {
                let readCount: Int = entry.cString.withUnsafeBufferPointer { nameBuf in
                    guard let namePtr = nameBuf.baseAddress else { return -1 }
                    return value.withUnsafeMutableBytes { raw in
                        fgetxattr(sourceDescriptor, namePtr, raw.baseAddress, valueSize, 0, 0)
                    }
                }
                if readCount < 0 {
                    if errno == ENOATTR {
                        continue
                    }
                    if errno == ERANGE {
                        throw POSIXError(.EFBIG)
                    }
                    throw systemError
                }
                actualRead = readCount
            }
            guard actualRead <= remainingBudget - copiedBytes else {
                throw POSIXError(.EFBIG)
            }

            let writeStatus: Int32 = entry.cString.withUnsafeBufferPointer { nameBuf in
                guard let namePtr = nameBuf.baseAddress else { return -1 }
                return value.withUnsafeBytes { raw in
                    fsetxattr(destinationDescriptor, namePtr, raw.baseAddress, actualRead, 0, 0)
                }
            }
            if writeStatus != 0 {
                if kernelProtectedExtendedAttributes.contains(entry.name),
                   [EPERM, EACCES, EINVAL].contains(errno)
                {
                    continue
                }
                throw systemError
            }
            copiedBytes += actualRead
        }
    }

    private static func xattrByteCount(of descriptor: Int32, valueLimit: Int, allowMissingAttribute: Bool) throws -> Int {
        var total = 0
        for entry in try extendedAttributeNames(of: descriptor) {
            let valueSize: Int = entry.cString.withUnsafeBufferPointer { nameBuf in
                guard let namePtr = nameBuf.baseAddress else { return -1 }
                return fgetxattr(descriptor, namePtr, nil, 0, 0, 0)
            }
            if valueSize < 0 {
                if allowMissingAttribute && errno == ENOATTR {
                    continue
                }
                throw systemError
            }
            total += valueSize
            if total > valueLimit {
                throw POSIXError(.EFBIG)
            }
        }
        return total
    }
    #endif
    #endif

    package static func ensureDirectory(_ url: URL, create: Bool = false) throws {
        #if os(Windows)
        try validate(url)
        guard url.withWindowsPath({ windows_ensure_directory($0, create ? 1 : 0) }) != 0 else { throw CocoaError(.fileReadInvalidFileName) }
        #else
        close(try directory(url, create: create))
        #endif
    }

    static func createDirectory(_ url: URL) throws {
        try validate(url)
        #if os(Windows)
        try ensureDirectory(url.deletingLastPathComponent())
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        #else
        let parent = try directory(url.deletingLastPathComponent())
        defer { close(parent) }
        guard mkdirat(parent, url.lastPathComponent, 0o700) == 0 else {
            if errno == EEXIST { throw CocoaError(.fileWriteFileExists) }
            throw systemError
        }
        #endif
    }

    package static func write(_ data: Data, to url: URL) throws {
        try validate(url)
        #if os(Windows)
        try ensureDirectory(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
        #else
        let parent = try directory(url.deletingLastPathComponent())
        defer { close(parent) }
        let temporary = ".writing-" + UUID().uuidString
        let descriptor = openat(parent, temporary, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw systemError }
        defer { unlinkat(parent, temporary, 0) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try output.write(contentsOf: data)
        try output.close()
        guard renameat(parent, temporary, parent, url.lastPathComponent) == 0 else { throw systemError }
        #endif
    }

    /// Copies a file or a folder with all it holds. With `sharingStorage`, the copy of a
    /// file shares the file's storage where the file system can make it (see
    /// `cloneRegularFile`), and is an ordinary copy elsewhere.
    static func copyEntry(_ source: URL, to destination: URL, sharingStorage: Bool = false) throws {
        try validate(source)
        try validate(destination)
        if (try? ensureDirectory(source)) != nil {
            try createDirectory(destination)
            #if os(Windows)
            let names = try FileManager.default.contentsOfDirectory(atPath: source.nativePath)
            #else
            let descriptor = try directory(source, readable: true)
            guard let stream = fdopendir(descriptor) else {
                let error = systemError
                close(descriptor)
                throw error
            }
            defer { closedir(stream) }
            var names: [String] = []
            while true {
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { throw systemError }
                    break
                }
                guard let name = withUnsafeBytes(of: &entry.pointee.d_name, {
                    String(validatingCString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
                }) else { throw CocoaError(.fileReadInvalidFileName) }
                if name != "." && name != ".." { names.append(name) }
            }
            #endif
            for name in names {
                guard isComponent(name) else { throw CocoaError(.fileReadInvalidFileName) }
                try copyEntry(
                    source.appending(path: name), to: destination.appending(path: name), sharingStorage: sharingStorage
                )
            }
            #if canImport(Darwin)
            let target = try directory(destination, readable: true)
            defer { close(target) }
            guard fcopyfile(descriptor, target, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else { throw systemError }
            #endif
            return
        }
        #if os(Windows)
        let status = source.withWindowsPath { sourcePath in
            destination.withWindowsPath { windows_copy_regular_file(sourcePath, $0) }
        }
        guard status == 0 else { throw CocoaError(.fileWriteUnknown) }
        #else
        let input = try reader(source)
        defer { try? input.close() }
        if sharingStorage, try cloneRegularFile(input.fileDescriptor, to: destination) { return }
        let descriptor = try openFile(destination, flags: O_CREAT | O_EXCL | O_WRONLY)
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        #if canImport(Darwin)
        guard fcopyfile(input.fileDescriptor, output.fileDescriptor, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else {
            throw systemError
        }
        #else
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }
        try carryPermissionsAndDates(from: input.fileDescriptor, to: output.fileDescriptor)
        #endif
        try output.close()
        #endif
    }

    #if !os(Windows)
    /// Makes `destination`, which must not exist, a file that holds what the open regular
    /// file `input` holds without keeping the bytes a second time: a clone on APFS, a
    /// reflink on Btrfs and XFS. The two stay independent: writing to either leaves the
    /// other as it was. Returns false, with nothing left at `destination`, on a file
    /// system that cannot do this and across volumes.
    static func cloneRegularFile(_ input: Int32, to destination: URL) throws -> Bool {
        try validate(destination)
        #if canImport(Darwin)
        let parent = try directory(destination.deletingLastPathComponent(), create: true)
        defer { close(parent) }
        if fclonefileat(input, parent, destination.lastPathComponent, 0) == 0 { return true }
        if errno == EEXIST || errno == EDEADLK { throw systemError }
        return false
        #else
        let output = try openFile(destination, flags: O_CREAT | O_EXCL | O_WRONLY)
        defer { close(output) }
        guard linux_share_file_storage(output, input) == 0 else {
            try removeFile(destination)
            return false
        }
        try carryPermissionsAndDates(from: input, to: output)
        return true
        #endif
    }

    #if !canImport(Darwin)
    private static func carryPermissionsAndDates(from input: Int32, to output: Int32) throws {
        var info = stat()
        guard fstat(input, &info) == 0, fchmod(output, info.st_mode & 0o777) == 0 else { throw systemError }
        let times = [info.st_atim, info.st_mtim]
        guard futimens(output, times) == 0 else { throw systemError }
    }
    #endif
    #endif

    static func removeFile(_ url: URL) throws {
        try validate(url)
        #if os(Windows)
        guard url.withWindowsPath({ windows_remove_file($0) }) != 0 else { throw CocoaError(.fileWriteUnknown) }
        #else
        let parent = try directory(url.deletingLastPathComponent())
        defer { close(parent) }
        guard unlinkat(parent, url.lastPathComponent, 0) == 0 else { throw systemError }
        #endif
    }

    static func removeTree(_ url: URL) throws {
        try validate(url)
        #if os(Windows)
        try ensureDirectory(url.deletingLastPathComponent())
        try FileManager.default.removeItem(at: url)
        #else
        let parent = try directory(url.deletingLastPathComponent())
        defer { close(parent) }
        try removeEntry(url.lastPathComponent, in: parent)
        #endif
    }

    #if !os(Windows)
    private static func removeEntry(_ name: String, in parent: Int32) throws {
        guard isComponent(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        var before = stat()
        guard fstatat(parent, name, &before, AT_SYMLINK_NOFOLLOW) == 0 else { throw systemError }
        if before.st_mode & S_IFMT == S_IFDIR {
            let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { throw systemError }
            guard let stream = fdopendir(descriptor) else {
                let error = systemError
                close(descriptor)
                throw error
            }
            defer { closedir(stream) }
            var opened = stat()
            guard fstat(descriptor, &opened) == 0, opened.st_dev == before.st_dev, opened.st_ino == before.st_ino
            else { throw POSIXError(.ESTALE) }
            while let entry = readdir(stream) {
                let child = withUnsafeBytes(of: &entry.pointee.d_name) {
                    String(validatingCString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
                }
                guard let child else { throw CocoaError(.fileReadInvalidFileName) }
                if child != "." && child != ".." { try removeEntry(child, in: descriptor) }
            }
            guard unlinkat(parent, name, AT_REMOVEDIR) == 0 else { throw systemError }
        } else {
            guard unlinkat(parent, name, 0) == 0 else { throw systemError }
        }
    }
    #endif

    static func removeEmptyDirectory(_ url: URL) {
        try? deleteEmptyDirectory(url)
    }

    static func deleteEmptyDirectory(_ url: URL) throws {
        try validate(url)
        #if os(Windows)
        url.withWindowsPath { windows_remove_empty_directory($0) }
        // The platform shim returns void. Detect a retained directory without deleting its contents.
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.nativePath)
            throw CocoaError(.fileWriteUnknown)
        } catch where isMissingFileError(error) { }
        #else
        let parent = try directory(url.deletingLastPathComponent())
        defer { close(parent) }
        guard unlinkat(parent, url.lastPathComponent, AT_REMOVEDIR) == 0 else { throw systemError }
        #endif
    }

    static func reader(_ url: URL) throws -> FileHandle {
        #if os(Windows)
        try validate(url)
        let descriptor = url.withWindowsPath { windows_open_regular_file($0) }
        if descriptor == -2 { throw CocoaError(.fileReadNoSuchFile) }
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        #else
        let descriptor = try openFile(url)
        #endif
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func prefix(_ url: URL, count: Int, localOnly: Bool = false) throws -> Data {
        #if os(Windows)
        let handle = try reader(url)
        defer { try? handle.close() }
        return try handle.read(upToCount: count) ?? Data()
        #else
        let descriptor = try openFile(url)
        defer { close(descriptor) }
        var result = Data()
        #if canImport(Darwin)
        if localOnly {
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { throw systemError }
            guard info.st_flags & UInt32(SF_DATALESS) == 0 else { throw LocalFileReadError.datalessCloudFile }
            // Use the size only to avoid growing the buffer. The read loop still enforces
            // the limit and detects a file that grew or shrank after the descriptor check.
            if info.st_size > 0 {
                result.reserveCapacity(min(count, Int(info.st_size), 64 * 1024 * 1024))
            }
        }
        #endif
        var buffer = [UInt8](repeating: 0, count: min(count, 16 * 1024))
        while result.count < count {
            let requested = min(count - result.count, buffer.count)
            let size = read(descriptor, &buffer, requested)
            if size == 0 { break }
            if size < 0 {
                if errno == EINTR { continue }
                throw systemError
            }
            result.append(contentsOf: buffer.prefix(size))
        }
        return result
        #endif
    }

    /// Runs `body` where reading a file never downloads it from the cloud. A caller waits
    /// for it until `byteCount` bytes could have been read (`LocalFileWorker.deadline(forReading:)`),
    /// and is then told it timed out.
    package static func withLocalFileAccess<Value: Sendable>(
        reading byteCount: Int64 = 0,
        _ body: @escaping @Sendable () throws -> Value
    ) throws -> Value {
        #if canImport(Darwin)
        try LocalFileWorker.shared.perform(deadline: LocalFileWorker.deadline(forReading: byteCount), body)
        #else
        try body()
        #endif
    }

    package static func localPrefix(_ url: URL, count: Int) throws -> Data {
        guard count >= 0 else { throw CocoaError(.fileReadTooLarge) }
        return try withLocalFileAccess(reading: Int64(count)) {
            guard !FileAvailability.isDataless(url) else { throw LocalFileReadError.datalessCloudFile }
            return try prefix(url, count: count, localOnly: true)
        }
    }

    package static func localData(_ url: URL, limit: Int) throws -> Data {
        guard (0..<Int.max).contains(limit) else { throw CocoaError(.fileReadTooLarge) }
        let data = try localPrefix(url, count: limit + 1)
        guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        return data
    }

    package static func isMissingFileError(_ error: any Error) -> Bool {
        if let posix = error as? POSIXError, posix.code == .ENOENT { return true }
        if let cocoa = error as? CocoaError {
            return cocoa.code == .fileReadNoSuchFile || cocoa.code == .fileNoSuchFile
        }
        return false
    }

    package static func data(_ url: URL, limit: Int) throws -> Data {
        let data = try prefix(url, count: limit + 1)
        guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        return data
    }
}
