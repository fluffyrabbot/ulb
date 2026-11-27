// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost

/// Where the store is kept, persisted in unified `HostSettingsStore` (`settings.json`).
///
/// The path is kept in `settings.storeDirectory`, beside a security/Finder bookmark
/// (`settings.storeDirectoryBookmark`) by which a folder moved or renamed in the Finder
/// is found again. Both the application and the native messaging host read the same file.
struct StoreLocationSetting {
    /// Where the store is, once the setting is read.
    enum Resolution: Equatable {
        /// The store's folder, there or to be made.
        case found(URL)
        /// A folder the person chose that is not there, as on a disk not connected. No
        /// store is made in its place.
        case missing(URL)

        var directory: URL {
            switch self {
            case .found(let directory), .missing(let directory): directory
            }
        }
    }

    let settings: HostSettingsStore
    let arguments: [String]
    let environment: [String: String]

    init(
        settings: HostSettingsStore = .resolved(),
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.settings = settings
        self.arguments = arguments
        self.environment = environment
    }

    /// Where the store is: the folder the environment or a launch argument gives for
    /// this run, else the one kept in `settings.json`, else `StoreLocation.defaultDirectory`
    /// (which is then kept).
    ///
    /// A kept folder that is not there is looked for by its bookmark, and kept where it
    /// is found, unless that is the Trash. One of the standard places is made again;
    /// any other is missing.
    func resolve() -> StoreLocationSetting.Resolution {
        if let path = environment[StoreLocation.environmentKey], !path.isEmpty {
            return .found(URL(fileURLWithPath: path, isDirectory: true))
        }
        if let argumentDirectory = StoreLocation.launchArgumentDirectory(in: arguments) {
            return .found(argumentDirectory)
        }
        let stored = settings.read()
        guard let path = stored.storeDirectory, !path.isEmpty else {
            let directory = StoreLocation.defaultDirectory
            keepAsFound(directory)
            return .found(directory)
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        if Self.isDirectory(directory) {
            if stored.storeDirectoryBookmark == nil { keepBookmark(of: directory) }
            return .found(directory)
        }
        if let found = Self.foundByBookmark(stored.storeDirectoryBookmark) {
            keepAsFound(found)
            return .found(found)
        }
        return StoreLocation.isStandard(directory) ? .found(directory) : .missing(directory)
    }

    /// Keeps `directory` as the store's folder, with a bookmark of it once it is there.
    func keep(_ directory: URL) throws {
        let noted = Self.noting(directory)
        try settings.mutate(noted)
    }

    /// Keeps `directory` as `resolve` found it to be the store's folder. `resolve` has no
    /// one to hand an error to, so one is logged, and the folder is found again next time.
    private func keepAsFound(_ directory: URL) {
        settings.mutateLoggingFailure(Self.noting(directory))
    }

    /// The change to the settings that notes `directory` as the store's folder.
    private static func noting(_ directory: URL) -> (inout HostSettings) -> Void {
        let comparable = StoreLocation.comparablePath(of: directory)
        let bookmark = bookmark(of: directory)
        return {
            $0.storeDirectory = comparable
            $0.storeDirectoryBookmark = bookmark
        }
    }

    /// Keeps a bookmark of `directory`, when it is there to be bookmarked.
    func keepBookmark(of directory: URL) {
        guard let bookmark = Self.bookmark(of: directory) else { return }
        settings.mutateLoggingFailure { $0.storeDirectoryBookmark = bookmark }
    }

    private static func bookmark(of directory: URL) -> Data? {
        guard isDirectory(directory) else { return nil }
        return try? directory.bookmarkData()
    }

    /// The folder the kept bookmark leads to, when it is there and not in the Trash.
    func foundByBookmark() -> URL? {
        Self.foundByBookmark(settings.read().storeDirectoryBookmark)
    }

    private static func foundByBookmark(_ bookmark: Data?) -> URL? {
        guard let bookmark else { return nil }
        var isStale = false
        guard let found = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale),
              isDirectory(found), !isInTrash(found)
        else { return nil }
        return found
    }

    static func isInTrash(_ url: URL) -> Bool {
        let trashes = FileManager.default.urls(for: .trashDirectory, in: .allDomainsMask).map(StoreLocation.comparablePath(of:))
        let path = StoreLocation.comparablePath(of: url)
        return trashes.contains { path.hasPrefix($0 + "/") } || path.contains("/.Trashes/") || path.contains("/.Trash/")
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }
}
