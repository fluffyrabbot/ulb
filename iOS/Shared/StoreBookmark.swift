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
    }

    /// Clears the saved folder bookmark so resolution falls back to the local store directory.
    public static func clearSelection(defaults: UserDefaults = sharedDefaults()) {
        defaults.removeObject(forKey: bookmarkKey)
    }

    /// Resolves the active store directory and begins security-scoped access when needed.
    /// Callers must call `endAccess()` on the returned value when finished.
    public static func resolveStore(
        defaults: UserDefaults = sharedDefaults(),
        fallbackDirectory: URL? = nil
    ) -> ResolvedStore {
        if let bookmarkData = defaults.data(forKey: bookmarkKey) {
            var isStale = false
            if let resolvedURL = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                let accessed = resolvedURL.startAccessingSecurityScopedResource()
                if isStale, accessed {
                    if let refreshed = try? resolvedURL.bookmarkData(
                        options: .minimalBookmark,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    ) {
                        defaults.set(refreshed, forKey: bookmarkKey)
                    }
                }
                let standardized = resolvedURL.standardizedFileURL
                let ubiquitous = FileManager.default.isUbiquitousItem(at: standardized)
                    || standardized.path(percentEncoded: false).contains("/Mobile Documents/")
                return ResolvedStore(
                    directory: standardized,
                    settingsFile: defaultSettingsFile(),
                    isSecurityScoped: accessed,
                    isCustomFolder: true,
                    isUbiquitous: ubiquitous,
                    displayName: standardized.lastPathComponent.isEmpty ? defaultFolderName : standardized.lastPathComponent
                )
            }
        }

        let directory = (fallbackDirectory ?? defaultLocalStoreDirectory()).standardizedFileURL
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return ResolvedStore(
            directory: directory,
            settingsFile: defaultSettingsFile(),
            isSecurityScoped: false,
            isCustomFolder: false,
            isUbiquitous: false,
            displayName: directory.lastPathComponent
        )
    }

    /// Runs a synchronous operation against the active `ItemStore` with balanced security-scoped access.
    public static func withStore<Result>(
        defaults: UserDefaults = sharedDefaults(),
        fallbackDirectory: URL? = nil,
        _ body: (ItemStore, ResolvedStore) throws -> Result
    ) throws -> Result {
        let resolved = resolveStore(defaults: defaults, fallbackDirectory: fallbackDirectory)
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
        let resolved = resolveStore(defaults: defaults, fallbackDirectory: fallbackDirectory)
        defer { resolved.endAccess() }
        let store = ItemStore(rootDirectory: resolved.directory)
        return try await body(store, resolved)
    }
}
