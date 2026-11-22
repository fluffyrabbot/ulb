import Foundation

/// Where the item store lives on this machine.
///
/// A new store is `Universal Like Button` in the home folder. That is no folder the
/// system guards, so neither the application nor a browser is asked for access to it,
/// and no folder that is cleared out or synchronised without the person choosing so.
/// A store made by an earlier version, `ulb` in the Downloads folder, is used where
/// there is one. The person may keep the store anywhere else; the application keeps
/// that choice (see `launchArgumentKey`).
public enum StoreLocation {
    /// An environment variable that replaces the default location. The native messaging
    /// host is started by the browser, which gives it no launch arguments of ours.
    public static let environmentKey = "LIKE_BUTTON_STORE_DIRECTORY"
    /// The `-StoreDirectory <path>` launch argument, for the application itself. A path
    /// kept in the application's preferences under the same name is the folder the
    /// person chose; the argument, for one launch, comes before it.
    public static let launchArgumentKey = "StoreDirectory"
    /// The application's reverse domain name, which also names its log subsystem.
    public static let reverseDomainName = "io.github.fluffyrabbot.universal-like-button"
    /// The name of a new store's folder in the home folder.
    public static let defaultDirectoryName = "Universal Like Button"
    /// The name of the store's folder in the Downloads folder, where earlier versions
    /// made it.
    public static let earlierDirectoryName = "ulb"

    /// The store's folder: the one given in place of the standard one, else the
    /// standard one (see `standardDirectory(mayLookInDownloads:)`).
    public static func directory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard,
        mayLookInDownloads: Bool = mayLookInDownloadsUnasked
    ) -> URL {
        replacedDirectory(environment: environment, defaults: defaults)
            ?? standardDirectory(mayLookInDownloads: mayLookInDownloads)
    }

    /// The location given in place of the standard one, or nil when none is given.
    public static func replacedDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> URL? {
        if let path = environment[environmentKey], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        if let path = defaults.string(forKey: launchArgumentKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return nil
    }

    /// The store where nothing else is given: the earlier version's in the Downloads
    /// folder, when it may be looked for and is there, else `defaultDirectory`.
    ///
    /// - Parameter mayLookInDownloads: whether the Downloads folder may be looked in.
    ///   On a Mac, looking in it asks the person for access to it, which an
    ///   application that never kept a store there has no reason to ask.
    public static func standardDirectory(mayLookInDownloads: Bool) -> URL {
        if mayLookInDownloads, isDirectory(earlierDirectory) { return earlierDirectory }
        return defaultDirectory
    }

    /// Whether the Downloads folder may be looked in without asking: everywhere but on
    /// a Mac, which guards that folder.
    public static var mayLookInDownloadsUnasked: Bool {
        #if canImport(Darwin)
        false
        #else
        true
        #endif
    }

    /// `Universal Like Button` in the home folder.
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: defaultDirectoryName, directoryHint: .isDirectory)
    }

    /// `ulb` in the Downloads folder, where earlier versions made the store.
    public static var earlierDirectory: URL {
        downloadsDirectory.appending(path: earlierDirectoryName, directoryHint: .isDirectory)
    }

    /// Whether either of the two folders a store is made in when nothing else is given
    /// is `directory`. Such a folder is made again when it is missing; a folder the
    /// person chose is not, since it may be on a disk not connected.
    public static func isStandard(_ directory: URL) -> Bool {
        let path = comparablePath(of: directory)
        return path == comparablePath(of: defaultDirectory) || path == comparablePath(of: earlierDirectory)
    }

    /// A folder's path in the one form two folders are compared in: standardized, with
    /// no separator at its end.
    public static func comparablePath(of directory: URL) -> String {
        var path = directory.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    /// The person's Downloads folder; on Linux, the one their desktop names (see
    /// `XDGDirectories`); on Windows, the one the account names, wherever it was moved.
    static var downloadsDirectory: URL {
        #if canImport(Darwin)
        URL.downloadsDirectory
        #elseif os(Windows)
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads", directoryHint: .isDirectory)
        #else
        XDGDirectories.downloads()
        #endif
    }
}
