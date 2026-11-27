// SPDX-License-Identifier: MIT

import Foundation
#if os(Windows)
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
        self.fallbackDate = added ?? values?.creationDate ?? values?.contentModificationDate ?? Date(timeIntervalSince1970: 0)
    }

    package static func of(
        _ url: URL,
        isFileDataless: (URL) -> Bool = FileAvailability.hasDatalessFlag
    ) throws -> PlatformFileMetadata {
        let values = try url.resourceValues(forKeys: Self.itemResourceKeys)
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
            .fileSizeKey,
            .addedToDirectoryDateKey,
            .creationDateKey,
            .contentModificationDateKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        #else
        [.isDirectoryKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        #endif
    }
}

/// A visible directory entry returned together with its file metadata.
package struct VisibleItemEntry: Sendable {
    package let url: URL
    package let metadata: PlatformFileMetadata
}

extension FileManager {
    /// The entries of a directory that the platform does not hide, together with
    /// directory/package flags from the same listing pass where supported.
    ///
    /// Each entry is listed as it is found when it is looked at, so one that goes while
    /// the directory is read is left out and the others are listed all the same.
    /// Outside Apple's platforms Foundation's listing of a directory with properties
    /// looks at every entry and gives up the whole directory when one has gone.
    func visibleDirectoryEntries(of directory: URL, properties: Set<URLResourceKey> = PlatformFileMetadata.folderResourceKeys) -> [VisibleEntry] {
        #if canImport(Darwin)
        let requested = properties.union([.isDirectoryKey, .isPackageKey])
        let entries = (try? contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(requested), options: [.skipsHiddenFiles]
        )) ?? []
        return entries.map { entry in
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            return VisibleEntry(
                url: entry,
                isDirectory: values?.isDirectory ?? false,
                isPackage: values?.isPackage ?? false
            )
        }
        #else
        // The names alone are read here, which asks nothing of any entry.
        guard let names = try? contentsOfDirectory(atPath: directory.path(percentEncoded: false)) else { return [] }
        return names.compactMap { name -> VisibleEntry? in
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
            let values = try? entry.resourceValues(forKeys: properties.union([.isDirectoryKey]))
            return VisibleEntry(url: entry, isDirectory: values?.isDirectory ?? false, isPackage: false)
            #endif
        }
        #endif
    }

    /// The visible item files in a reaction directory together with single-pass metadata where supported.
    package func visibleItemEntries(
        in directory: URL,
        isFileDataless: (URL) -> Bool = FileAvailability.hasDatalessFlag
    ) -> [VisibleItemEntry] {
        #if canImport(Darwin)
        let keys = Array(PlatformFileMetadata.itemResourceKeys)
        let entries = (try? contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        )) ?? []
        return entries.compactMap { entry in
            guard let metadata = try? PlatformFileMetadata.of(entry, isFileDataless: isFileDataless) else { return nil }
            return VisibleItemEntry(url: entry, metadata: metadata)
        }
        #else
        return visibleEntries(of: directory, properties: PlatformFileMetadata.itemResourceKeys).compactMap { entry in
            guard let metadata = try? PlatformFileMetadata.of(entry, isFileDataless: isFileDataless) else { return nil }
            return VisibleItemEntry(url: entry, metadata: metadata)
        }
        #endif
    }

    /// The entries of a directory that the platform does not hide; none when the
    /// directory cannot be read. `properties` are those the caller reads of each entry
    /// afterwards, which Apple's platforms fetch along with the listing.
    func visibleEntries(of directory: URL, properties: Set<URLResourceKey>) -> [URL] {
        visibleDirectoryEntries(of: directory, properties: properties).map(\.url)
    }
}
