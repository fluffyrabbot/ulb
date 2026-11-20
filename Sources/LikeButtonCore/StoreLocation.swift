import Foundation

/// Where the item store lives on this machine.
public enum StoreLocation {
    /// An environment variable that replaces the default location. The native messaging
    /// host is started by the browser, which gives it no launch arguments of ours.
    public static let environmentKey = "LIKE_BUTTON_STORE_DIRECTORY"
    /// The `-StoreDirectory <path>` launch argument, for the application itself.
    public static let launchArgumentKey = "StoreDirectory"
    /// The application's reverse domain name, which also names its log subsystem.
    public static let reverseDomainName = "io.github.fluffyrabbot.universal-like-button"
    /// The name of the store's folder in the Downloads folder.
    public static let defaultDirectoryName = "ulb"

    /// The store's folder: `~/Downloads/ulb`, unless replaced.
    public static func directory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> URL {
        replacedDirectory(environment: environment, defaults: defaults) ?? defaultDirectory
    }

    /// The location given in place of the default one, or nil when none is given.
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

    public static var defaultDirectory: URL {
        downloadsDirectory.appending(path: defaultDirectoryName, directoryHint: .isDirectory)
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

    #if canImport(Darwin)
    /// Where versions before the store moved to the Downloads folder kept it, in their
    /// format. Those versions ran only on a Mac.
    public static var legacyDirectory: URL {
        URL.applicationSupportDirectory.appending(path: reverseDomainName, directoryHint: .isDirectory)
    }
    #endif
}
