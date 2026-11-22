import Foundation
import LikeButtonCore

/// Where the store is kept, as the application keeps it in its preferences.
///
/// The path is kept under `StoreLocation.launchArgumentKey`, the name the launch
/// argument has, so a path given for one launch comes before it; beside it is a
/// bookmark of the folder, by which a folder moved or renamed in the Finder is found
/// again. The browser's host, the same executable, reads the same setting.
///
/// Nothing is kept until the application or its host first runs. It then keeps the
/// folder the store is in, so the store stays where it is when the standard place
/// changes: a store already in the Downloads folder stays there, and a new one is made
/// in the home folder (see `StoreLocation`).
struct StoreLocationSetting {
    static let bookmarkKey = "StoreDirectoryBookmark"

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

    let defaults: UserDefaults
    /// The name of the domain the preferences are kept in, by which the setting tells
    /// whether the application ran before.
    let domainName: String?
    let environment: [String: String]

    init(
        defaults: UserDefaults = .standard,
        domainName: String? = Bundle.main.bundleIdentifier,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.defaults = defaults
        self.domainName = domainName
        self.environment = environment
    }

    /// Where the store is: the folder the environment or a launch argument gives for
    /// this run, else the one kept, else the standard one, which is then kept.
    ///
    /// A kept folder that is not there is looked for by its bookmark, and kept where it
    /// is found, unless that is the Trash. One of the standard places is made again;
    /// any other is missing.
    func resolve() -> StoreLocationSetting.Resolution {
        if let path = environment[StoreLocation.environmentKey], !path.isEmpty {
            return .found(URL(fileURLWithPath: path, isDirectory: true))
        }
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if let path = arguments[StoreLocation.launchArgumentKey] as? String, !path.isEmpty {
            return .found(URL(fileURLWithPath: path, isDirectory: true))
        }
        guard let path = defaults.string(forKey: StoreLocation.launchArgumentKey), !path.isEmpty else {
            let hasRunBefore = domainName.map { !(defaults.persistentDomain(forName: $0) ?? [:]).isEmpty } ?? false
            let directory = StoreLocation.standardDirectory(mayLookInDownloads: hasRunBefore)
            keep(directory)
            return .found(directory)
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        if Self.isDirectory(directory) {
            if defaults.data(forKey: Self.bookmarkKey) == nil { keepBookmark(of: directory) }
            return .found(directory)
        }
        if let found = foundByBookmark() {
            keep(found)
            return .found(found)
        }
        return StoreLocation.isStandard(directory) ? .found(directory) : .missing(directory)
    }

    /// Keeps `directory` as the store's folder, with a bookmark of it once it is there.
    func keep(_ directory: URL) {
        defaults.set(StoreLocation.comparablePath(of: directory), forKey: StoreLocation.launchArgumentKey)
        defaults.removeObject(forKey: Self.bookmarkKey)
        keepBookmark(of: directory)
    }

    /// Keeps a bookmark of `directory`, when it is there to be bookmarked.
    func keepBookmark(of directory: URL) {
        guard Self.isDirectory(directory), let bookmark = try? directory.bookmarkData() else { return }
        defaults.set(bookmark, forKey: Self.bookmarkKey)
    }

    /// The folder the kept bookmark leads to, when it is there and not in the Trash.
    func foundByBookmark() -> URL? {
        guard let bookmark = defaults.data(forKey: Self.bookmarkKey) else { return nil }
        var isStale = false
        guard let found = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale),
              Self.isDirectory(found), !Self.isInTrash(found)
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
