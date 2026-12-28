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

#if !os(Windows)
extension VerifiedPath {
    static func posixWrite(_ descriptor: Int32, _ pointer: UnsafeRawPointer, _ count: Int) -> Int {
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
}
#endif
