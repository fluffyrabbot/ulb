// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// Cross-process monotonic generation ledger for external-reaction `(reaction, subjectKey)`
/// transitions so a slow download in one host process (e.g. Chromium) cannot commit stale
/// files after a newer withdrawal in another process (e.g. Safari bridge or macOS app).
///
/// Stored strictly outside the plain-folder store under OS Application Support (`0o600`),
/// serialized via kernel advisory `FileLock`, and bounded in size.
package struct ExternalReactionGenerationLedger: Sendable {
    package static let currentVersion = 1
    package static let maximumEntriesPerStore = 4_096
    package static let maximumFileBytes = 2 * 1024 * 1024
    package static let environmentKey = "LIKE_BUTTON_REACTION_GENERATIONS_FILE"

    package let file: URL

    package init(file: URL) {
        self.file = file
    }

    package var lockURL: URL {
        file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).lock")
    }

    package static func defaultFile(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let explicit = environment[environmentKey], !explicit.isEmpty {
            return URL(fileURLWithPath: explicit, isDirectory: false)
        }
        return StoreLocation.supportDirectory(environment: environment)
            .appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory)
            .appending(path: "reaction-generations.json", directoryHint: .notDirectory)
    }

    /// Returns the default ledger for `storeDirectory`, or `nil` for temporary test stores unless overridden.
    package static func defaultLedger(
        for storeDirectory: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ExternalReactionGenerationLedger? {
        if let explicit = environment[environmentKey], !explicit.isEmpty {
            return ExternalReactionGenerationLedger(file: URL(fileURLWithPath: explicit, isDirectory: false))
        }
        let storePath = StoreLocation.comparablePath(of: storeDirectory.resolvingSymlinksInPath())
        if StoreCatalogCache.isTemporaryDirectoryPath(storePath, environment: environment) {
            return nil
        }
        return ExternalReactionGenerationLedger(file: defaultFile(environment: environment))
    }

    private struct Storage: Codable {
        struct Entry: Codable {
            var generation: UInt64
            var updatedAtMilliseconds: Int64
        }

        var version: Int
        var stores: [String: [String: Entry]]
    }

    /// Advances and returns the monotonic generation for `(storeKey, externalReaction, subjectKey)`.
    package func stamp(
        storeKey: String,
        reaction: ExternalReaction,
        subjectKey: String,
        now: Date = Date()
    ) -> UInt64 {
        let compositeKey = Self.compositeKey(reaction: reaction, subjectKey: subjectKey)
        do {
            try VerifiedPath.ensureDirectory(file.deletingLastPathComponent(), create: true)
            return try FileLock.withLock(at: lockURL) {
                var storage = readUnlocked()
                var storeMap = storage.stores[storeKey] ?? [:]
                let next = (storeMap[compositeKey]?.generation ?? 0) &+ 1
                storeMap[compositeKey] = Storage.Entry(generation: next, updatedAtMilliseconds: now.unixMilliseconds)
                if storeMap.count > Self.maximumEntriesPerStore {
                    let overflow = storeMap.count - Self.maximumEntriesPerStore
                    let oldestKeys = storeMap
                        .sorted { $0.value.updatedAtMilliseconds < $1.value.updatedAtMilliseconds }
                        .prefix(overflow)
                        .map(\.key)
                    for key in oldestKeys { storeMap.removeValue(forKey: key) }
                }
                storage.stores[storeKey] = storeMap
                try writeUnlocked(storage)
                return next
            }
        } catch {
            return 0
        }
    }

    /// Reads the latest committed generation for `(storeKey, externalReaction, subjectKey)`.
    package func currentGeneration(
        storeKey: String,
        reaction: ExternalReaction,
        subjectKey: String
    ) -> UInt64 {
        let compositeKey = Self.compositeKey(reaction: reaction, subjectKey: subjectKey)
        do {
            guard FileManager.default.fileExists(atPath: file.nativePath) else { return 0 }
            return try FileLock.withLock(at: lockURL) {
                readUnlocked().stores[storeKey]?[compositeKey]?.generation ?? 0
            }
        } catch {
            return 0
        }
    }

    private static func compositeKey(reaction: ExternalReaction, subjectKey: String) -> String {
        "\(reaction.rawValue)|\(reaction.site.subjectIdentity(of: subjectKey))"
    }

    private func readUnlocked() -> Storage {
        guard let data = try? VerifiedPath.localData(file, limit: Self.maximumFileBytes),
              let decoded = try? JSONDecoder().decode(Storage.self, from: data),
              decoded.version == Self.currentVersion
        else {
            return Storage(version: Self.currentVersion, stores: [:])
        }
        return decoded
    }

    private func writeUnlocked(_ storage: Storage) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(storage)
        guard data.count <= Self.maximumFileBytes else { return }
        try VerifiedPath.write(data, to: file)
    }
}
