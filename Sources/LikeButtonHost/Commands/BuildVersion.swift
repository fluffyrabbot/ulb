import Foundation

/// The version a build states of itself, as the commands, the application and the
/// Model Context Protocol server report it.
public enum BuildVersion {
    /// What the application shows where its bundle states no version, as when it is
    /// run from the package.
    public static let fallback = "0.1.0"

    /// The version the bundle states. The host on Linux and Windows has no bundle and
    /// says so, not a version it might not be.
    public static var stated: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"
    }
}
