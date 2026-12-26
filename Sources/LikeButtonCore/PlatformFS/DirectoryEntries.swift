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

/// A visible entry returned by a directory listing together with cached type flags.
package struct VisibleEntry: Sendable {
    package let url: URL
    package let isDirectory: Bool
    package let isPackage: Bool
}

/// Platform file attributes needed when reading stored items.
package struct PlatformFileMetadata: Sendable, Equatable {
    package let isDirectory: Bool
    package let isPackage: Bool
    package let isDataless: Bool
    package let fileSize: Int?
    package let modificationDate: Date?
    package let fallbackDate: Date
    /// Earliest of creation and modification dates (`min(creationDate, modificationDate)`),
    /// preferred as the fallback date for adopted external `library` files so copying an
    /// archive onto a new disk does not reset timestamps to `addedToDirectoryDate`.
    package let earliestContentDate: Date

    init(values: URLResourceValues?, isDataless: Bool = false) {
        let isDirectory = values?.isDirectory ?? false
        self.isDirectory = isDirectory
        #if canImport(Darwin)
        self.isPackage = values?.isPackage ?? false
        self.isDataless = isDataless || (values?.ubiquitousItemDownloadingStatus == .notDownloaded)
        let added = values?.addedToDirectoryDate
        #else
        self.isPackage = false
        self.isDataless = isDataless
        let added: Date? = nil
        #endif
        self.fileSize = isDirectory ? nil : values?.fileSize
        self.modificationDate = values?.contentModificationDate
        let fallback = added ?? values?.creationDate ?? values?.contentModificationDate ?? Date(timeIntervalSince1970: 0)
        self.fallbackDate = fallback
        let contentDates = [values?.creationDate, values?.contentModificationDate].compactMap { $0 }
        self.earliestContentDate = contentDates.min() ?? fallback
    }

    package static func of(
        _ url: URL,
        isFileDataless: (URL) -> Bool = FileAvailability.hasDatalessFlag
    ) throws -> PlatformFileMetadata {
        let values = try url.resourceValues(forKeys: Self.itemResourceKeys)
        guard values.isDirectory == true || values.isRegularFile == true else { throw CocoaError(.fileReadInvalidFileName) }
        return PlatformFileMetadata(values: values, isDataless: isFileDataless(url))
    }

    static var folderResourceKeys: Set<URLResourceKey> {
        #if canImport(Darwin)
        [.isDirectoryKey, .isPackageKey]
        #else
        [.isDirectoryKey]
        #endif
    }

    static var itemResourceKeys: Set<URLResourceKey> {
        #if canImport(Darwin)
        [
            .isDirectoryKey,
            .isRegularFileKey, .fileSizeKey,
            .addedToDirectoryDateKey,
            .creationDateKey,
            .contentModificationDateKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        #else
        [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        #endif
    }
}

/// A visible directory entry returned together with its file metadata.
package struct VisibleItemEntry: Sendable {
    package let url: URL
    package let metadata: PlatformFileMetadata
}

extension FileManager {
    /// Whether `error`, from opening `directory`, says only that it is not there.
    private static func isAbsent(_ directory: URL, _ error: any Error) -> Bool {
        VerifiedPath.isMissingFileError(error) || !FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
    }

    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    /// Enumerate and inspect names relative to the same verified directory. The caller
    /// only needs to build a URL for entries whose contents it will read. A directory that
    /// is not there has no entries; one that is there and cannot be read is an error, not
    /// an empty directory.
    func forEachVisibleEntry(in directory: URL, _ visit: (String, stat) -> Void) throws {
        let descriptor: Int32
        do {
            descriptor = try VerifiedPath.directory(directory, readable: true)
        } catch where Self.isAbsent(directory, error) {
            return
        }
        guard let stream = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer { closedir(stream) }
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(validatingCString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
            guard let name, !name.hasPrefix("."), VerifiedPath.isComponent(name) else { continue }
            var info = stat()
            guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            #if canImport(Darwin)
            guard info.st_flags & UInt32(UF_HIDDEN) == 0 else { continue }
            #endif
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFDIR || kind == S_IFREG else { continue }
            visit(name, info)
        }
    }
    #endif

    /// The entries of a directory that the platform does not hide, together with
    /// directory/package flags from the same listing pass where supported.
    ///
    /// Each entry is listed as it is found when it is looked at, so one that goes while
    /// the directory is read is left out and the others are listed all the same.
    /// Outside Apple's platforms Foundation's listing of a directory with properties
    /// looks at every entry and gives up the whole directory when one has gone.
    func visibleDirectoryEntries(of directory: URL, properties: Set<URLResourceKey> = PlatformFileMetadata.folderResourceKeys) -> [VisibleEntry] {
        (try? listVisibleDirectoryEntries(of: directory, properties: properties)) ?? []
    }

    /// The same, but a directory that is there and cannot be read is an error.
    func listVisibleDirectoryEntries(of directory: URL, properties: Set<URLResourceKey> = PlatformFileMetadata.folderResourceKeys) throws -> [VisibleEntry] {
        #if canImport(Darwin)
        var entries: [VisibleEntry] = []
        try forEachVisibleEntry(in: directory) { name, metadata in
            let isDirectory = metadata.st_mode & S_IFMT == S_IFDIR
            let url = directory.appending(path: name, directoryHint: isDirectory ? .isDirectory : .notDirectory)
            let isPackage: Bool
            if !isDirectory {
                isPackage = false
            } else if url.pathExtension.isEmpty {
                // Finder marks extensionless bundles in the big-endian Finder flags field.
                let finderInfo = ExtendedAttribute.value("com.apple.FinderInfo", of: url)
                isPackage = finderInfo.map { $0.count >= 10 && $0[8] & 0x20 != 0 } ?? false
            } else {
                isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
            }
            entries.append(VisibleEntry(url: url, isDirectory: isDirectory, isPackage: isPackage))
        }
        return entries
        #else
        let names: [String]
        do {
            try VerifiedPath.ensureDirectory(directory)
            // The names alone are read here, which asks nothing of any entry.
            names = try contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        } catch where Self.isAbsent(directory, error) {
            return []
        }
        return names.compactMap { name -> VisibleEntry? in
            guard VerifiedPath.isComponent(name) else { return nil }
            #if os(Windows)
            // Windows hides by a mark on the entry, which also says whether it is a folder.
            let entry = directory.appending(path: name, directoryHint: .notDirectory)
            switch entry.withWindowsPath({ windows_entry_kind($0) }) {
            case WINDOWS_SYSTEM_ENTRY_FILE:
                return VisibleEntry(url: entry, isDirectory: false, isPackage: false)
            case WINDOWS_SYSTEM_ENTRY_FOLDER:
                return VisibleEntry(
                    url: directory.appending(path: name, directoryHint: .isDirectory),
                    isDirectory: true,
                    isPackage: false
                )
            default:
                return nil
            }
            #else
            // Everywhere else a name that starts with a dot is what hides an entry.
            guard !name.hasPrefix(".") else { return nil }
            let entry = directory.appending(path: name, directoryHint: .checkFileSystem)
            guard let values = try? entry.resourceValues(forKeys: properties.union([.isDirectoryKey, .isRegularFileKey])),
                  values.isDirectory == true || values.isRegularFile == true else { return nil }
            return VisibleEntry(url: entry, isDirectory: values.isDirectory ?? false, isPackage: false)
            #endif
        }
        #endif
    }

    /// The visible item files in a reaction directory together with single-pass metadata where supported.
    package func visibleItemEntries(
        in directory: URL,
        isFileDataless: (URL) -> Bool = FileAvailability.hasDatalessFlag
    ) -> [VisibleItemEntry] {
        (try? listVisibleItemEntries(in: directory, isFileDataless: isFileDataless)) ?? []
    }

    /// The same, but a directory that is there and cannot be read is an error.
    package func listVisibleItemEntries(
        in directory: URL,
        isFileDataless: (URL) -> Bool = FileAvailability.hasDatalessFlag
    ) throws -> [VisibleItemEntry] {
        try listVisibleDirectoryEntries(of: directory, properties: PlatformFileMetadata.itemResourceKeys).compactMap { entry in
            guard let metadata = try? PlatformFileMetadata.of(entry.url, isFileDataless: isFileDataless) else { return nil }
            return VisibleItemEntry(url: entry.url, metadata: metadata)
        }
    }

    /// The entries of a directory that the platform does not hide; none when the
    /// directory cannot be read. `properties` are those the caller reads of each entry
    /// afterwards, which Apple's platforms fetch along with the listing.
    func visibleEntries(of directory: URL, properties: Set<URLResourceKey>) -> [URL] {
        visibleDirectoryEntries(of: directory, properties: properties).map(\.url)
    }
}
