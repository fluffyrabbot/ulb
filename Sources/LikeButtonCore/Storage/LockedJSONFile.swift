// SPDX-License-Identifier: MIT

import Foundation

/// Shared lock-path derivation and symlink-safe JSON file helpers used by local state stores
/// (`KnownStores`, `ReactionRateFile`, `SiteCheckFile`, `RootBindingStore`, `ReplicaJournalStore`,
/// and `LikeButtonHost` sidecar queues/logs).
package enum LockedJSONFile {
    package static func lockURL(for file: URL) -> URL {
        file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).lock", directoryHint: .notDirectory)
    }

    package static func defaultSupportFile(
        named fileName: String,
        environmentKey: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let environmentKey, let explicit = environment[environmentKey], !explicit.isEmpty {
            return URL(fileURLWithPath: explicit, isDirectory: false)
        }
        return StoreLocation.supportDirectory(environment: environment)
            .appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory)
            .appending(path: fileName, directoryHint: .notDirectory)
    }

    /// Returns a default sidecar URL for `storeDirectory`, returning `nil` for temporary test
    /// directories unless explicitly overridden via `environmentKey`.
    package static func defaultStoreScopedFile(
        for storeDirectory: URL,
        fileName: String,
        environmentKey: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        if let explicit = environment[environmentKey], !explicit.isEmpty {
            return URL(fileURLWithPath: explicit, isDirectory: false)
        }
        let path = StoreLocation.comparablePath(of: storeDirectory.resolvingSymlinksInPath())
        if StoreCatalogCache.isTemporaryDirectoryPath(path, environment: environment) {
            return nil
        }
        return defaultSupportFile(named: fileName, environmentKey: nil, environment: environment)
    }
}
