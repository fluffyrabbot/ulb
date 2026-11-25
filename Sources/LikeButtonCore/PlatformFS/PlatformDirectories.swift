import Foundation

/// Cross-platform directories for non-authoritative local caches and advisory locks
/// kept strictly outside the user's store folder.
public enum PlatformDirectories: Sendable {
    /// Base cache directory for this application on the current platform.
    public static func cacheDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        #if canImport(Darwin)
        URL.cachesDirectory.appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory)
        #elseif os(Windows)
        let localAppData: URL
        if let path = environment["LOCALAPPDATA"], !path.isEmpty {
            localAppData = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            localAppData = FileManager.default.homeDirectoryForCurrentUser.appending(path: "AppData/Local", directoryHint: .isDirectory)
        }
        return localAppData.appending(path: "Universal Like Button/Cache", directoryHint: .isDirectory)
        #else
        XDGDirectories.cache(environment: environment).appending(path: "universal-like-button", directoryHint: .isDirectory)
        #endif
    }

    /// Deterministic 64-bit FNV-1a identifier for a store root directory so alternate
    /// or test stores stay isolated without external cryptographic dependencies.
    public static func storeIdentifier(for rootDirectory: URL) -> String {
        let canonical = StoreLocation.comparablePath(of: rootDirectory)
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in canonical.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16, uppercase: false)
        return String(repeating: "0", count: max(0, 16 - hex.count)) + hex
    }

    /// Store-scoped cache directory under `base` (or the platform cache directory).
    public static func storeCacheDirectory(for rootDirectory: URL, base: URL? = nil) -> URL {
        (base ?? cacheDirectory()).appending(path: "stores/\(storeIdentifier(for: rootDirectory))", directoryHint: .isDirectory)
    }

    /// Local advisory lock file for `rootDirectory`, stored outside the store folder
    /// so synced folders never churn or conflict on lock files.
    public static func lockFile(for rootDirectory: URL, base: URL? = nil) -> URL {
        (base ?? cacheDirectory()).appending(path: "locks/\(storeIdentifier(for: rootDirectory)).lock")
    }

    /// Two-tier SQLite catalog and enrichment database for `rootDirectory`, stored
    /// strictly outside the user's synced folder store.
    public static func enrichmentDatabaseFile(for rootDirectory: URL, base: URL? = nil) -> URL {
        storeCacheDirectory(for: rootDirectory, base: base).appending(path: "enrichment.sqlite")
    }
}
