import Foundation

/// Where the item store lives on this machine.
public enum StoreLocation {
    /// An environment variable that replaces the default location. The native messaging
    /// host is started by the browser, which gives it no launch arguments of ours.
    public static let environmentKey = "LIKE_BUTTON_STORE_DIRECTORY"
    /// The `-StoreDirectory <path>` launch argument, for the application itself.
    public static let launchArgumentKey = "StoreDirectory"
    public static let directoryName = "io.github.fluffyrabbot.universal-like-button"

    public static func directory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> URL {
        if let path = environment[environmentKey], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        if let path = defaults.string(forKey: launchArgumentKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return URL.applicationSupportDirectory.appending(path: directoryName, directoryHint: .isDirectory)
    }
}
