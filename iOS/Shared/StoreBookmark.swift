// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// Persists and resolves the user's selected plain-folder store on iOS (iCloud Drive or Files),
/// falling back to the App Group container or the app's Documents folder when no external folder
/// has been picked yet.
public enum StoreBookmark: Sendable {
    public static let appGroupIdentifier = "group.com.memorysynchub.universal-like-button"
    public static let defaultFolderName = "Universal Like Button"
    private static let bookmarkKey = "storeFolderBookmark"
    private static let bookmarkNameKey = "storeFolderBookmarkName"

    public enum StoreBookmarkError: Error, LocalizedError, Sendable, Equatable {
        case unavailableBookmark(savedName: String?, reason: String)

        public var errorDescription: String? {
            switch self {
            case .unavailableBookmark(let savedName, let reason):
                if let savedName {
                    return String(localized: "Could not access “\(savedName)”: \(reason) Open Universal Like Button to reconnect the folder or switch to the on-device folder.")
                }
                return String(localized: "Could not access your selected folder: \(reason) Open Universal Like Button to reconnect the folder or switch to the on-device folder.")
            }
        }
    }

    public enum StoreResolution: Sendable {
        case available(ResolvedStore)
        case unavailableBookmark(savedName: String?, reason: String)
    }

    public struct ResolvedStore: Sendable {
        public let directory: URL
        public let settingsFile: URL?
        public let isSecurityScoped: Bool
        public let isCustomFolder: Bool
        public let isUbiquitous: Bool
        public let displayName: String

        public func endAccess() {
            if isSecurityScoped {
                directory.stopAccessingSecurityScopedResource()
            }
        }
    }

    public static func sharedDefaults(suiteName: String? = appGroupIdentifier) -> UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            return suite
        }
        return .standard
    }

    public static func appGroupContainerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
    }

    public static func defaultLocalStoreDirectory() -> URL {
        let base = appGroupContainerURL()
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appending(path: defaultFolderName, directoryHint: .isDirectory)
    }

    public static func defaultSettingsFile() -> URL? {
        guard let container = appGroupContainerURL() else { return nil }
        return container.appending(path: "settings.json")
    }

    /// Durable shared App Group retry queue file written by the iOS Safari Web Extension and
    /// drained on launch/foreground by the main iOS app.
    public static func pendingMediaQueueFile() -> URL? {
        guard let container = appGroupContainerURL() else { return nil }
        return container.appending(path: "pending-media.json", directoryHint: .notDirectory)
    }

    /// Returns the user's pinned button reactions for manual saving (up to `Reaction.maximumCount`),
    /// falling back to non-external or all reactions when no pinned button reactions exist.
    public static func buttonReactions(from reactions: [Reaction]) -> [Reaction] {
        let pinned = Array(reactions.filter(\.isPinnedToButton).prefix(Reaction.maximumCount))
        if !pinned.isEmpty { return pinned }
        let own = reactions.filter { !$0.isExternal }
        return own.isEmpty ? reactions : own
    }

    /// Saves a security-scoped bookmark for a folder picked through the iOS document picker.
    public static func saveSelection(
        _ folderURL: URL,
        defaults: UserDefaults = sharedDefaults()
    ) throws {
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }
        let bookmark = try folderURL.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        defaults.set(bookmark, forKey: bookmarkKey)
        let name = folderURL.lastPathComponent.isEmpty ? defaultFolderName : folderURL.lastPathComponent
        defaults.set(name, forKey: bookmarkNameKey)
    }

    /// Clears the saved folder bookmark so resolution falls back to the local store directory.
    public static func clearSelection(defaults: UserDefaults = sharedDefaults()) {
        defaults.removeObject(forKey: bookmarkKey)
        defaults.removeObject(forKey: bookmarkNameKey)
    }

    /// Resolves the active store status, failing closed (`.unavailableBookmark`) when a custom
    /// folder bookmark was saved by the user but can no longer be resolved or accessed instead
    /// of silently writing into an unrelated local folder.
    public static func resolveStoreStatus(
        defaults: UserDefaults = sharedDefaults(),
        fallbackDirectory: URL? = nil
    ) -> StoreResolution {
        if let bookmarkData = defaults.data(forKey: bookmarkKey) {
            let savedName = defaults.string(forKey: bookmarkNameKey)
            var isStale = false
            do {
                let resolvedURL = try URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                let accessed = resolvedURL.startAccessingSecurityScopedResource()
                let standardized = resolvedURL.standardizedFileURL
                let isReadable = FileManager.default.isReadableFile(atPath: standardized.path(percentEncoded: false))
                guard accessed || isReadable else {
                    if accessed { resolvedURL.stopAccessingSecurityScopedResource() }
                    return .unavailableBookmark(
                        savedName: savedName ?? (standardized.lastPathComponent.isEmpty ? nil : standardized.lastPathComponent),
                        reason: String(localized: "Folder permission expired or the folder is unavailable.")
                    )
                }
                if isStale, accessed {
                    if let refreshed = try? resolvedURL.bookmarkData(
                        options: .minimalBookmark,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    ) {
                        defaults.set(refreshed, forKey: bookmarkKey)
                    }
                }
                let ubiquitous = FileManager.default.isUbiquitousItem(at: standardized)
                    || standardized.path(percentEncoded: false).contains("/Mobile Documents/")
                return .available(ResolvedStore(
                    directory: standardized,
                    settingsFile: defaultSettingsFile(),
                    isSecurityScoped: accessed,
                    isCustomFolder: true,
                    isUbiquitous: ubiquitous,
                    displayName: standardized.lastPathComponent.isEmpty ? defaultFolderName : standardized.lastPathComponent
                ))
            } catch {
                return .unavailableBookmark(
                    savedName: savedName,
                    reason: error.localizedDescription
                )
            }
        }

        let directory = (fallbackDirectory ?? defaultLocalStoreDirectory()).standardizedFileURL
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return .available(ResolvedStore(
            directory: directory,
            settingsFile: defaultSettingsFile(),
            isSecurityScoped: false,
            isCustomFolder: false,
            isUbiquitous: false,
            displayName: directory.lastPathComponent
        ))
    }

    /// Resolves the active store directory, throwing `StoreBookmarkError.unavailableBookmark`
    /// if the user's saved custom folder bookmark cannot be resolved or accessed.
    public static func resolveStore(
        defaults: UserDefaults = sharedDefaults(),
        fallbackDirectory: URL? = nil
    ) throws -> ResolvedStore {
        switch resolveStoreStatus(defaults: defaults, fallbackDirectory: fallbackDirectory) {
        case .available(let resolved):
            return resolved
        case .unavailableBookmark(let savedName, let reason):
            throw StoreBookmarkError.unavailableBookmark(savedName: savedName, reason: reason)
        }
    }

    /// Runs a synchronous operation against the active `ItemStore` with balanced security-scoped access.
    public static func withStore<Result>(
        defaults: UserDefaults = sharedDefaults(),
        fallbackDirectory: URL? = nil,
        _ body: (ItemStore, ResolvedStore) throws -> Result
    ) throws -> Result {
        let resolved = try resolveStore(defaults: defaults, fallbackDirectory: fallbackDirectory)
        defer { resolved.endAccess() }
        let store = ItemStore(rootDirectory: resolved.directory)
        return try body(store, resolved)
    }

    /// Runs an asynchronous operation against the active `ItemStore` with balanced security-scoped access.
    public static func withStoreAsync<Result>(
        defaults: UserDefaults = sharedDefaults(),
        fallbackDirectory: URL? = nil,
        _ body: (ItemStore, ResolvedStore) async throws -> Result
    ) async throws -> Result {
        let resolved = try resolveStore(defaults: defaults, fallbackDirectory: fallbackDirectory)
        defer { resolved.endAccess() }
        let store = ItemStore(rootDirectory: resolved.directory)
        return try await body(store, resolved)
    }
}
