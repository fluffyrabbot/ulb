// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// Process-safe, privacy-projected capture activity ring buffer stored outside the plain-folder store.
///
/// Persists strictly under verified `StoreID` keys in `capture-receipts.json` (`0o600`, `FileLock`,
/// bounded to `maximumReceiptCount` entries per store). When a store has no verified `StoreID`
/// (e.g. a copied, unreadable, or cloud-evicted store), receipts stay strictly session-local in
/// memory so distinct stores occupying the same path can never bleed into each other's activity.
package final class CaptureReceiptLog: @unchecked Sendable {
    package static let currentVersion = 1
    package static let maximumReceiptCount = 500
    package static let maximumFileBytes = 2 * 1024 * 1024
    package static let environmentKey = "LIKE_BUTTON_CAPTURE_RECEIPTS_FILE"

    package let file: URL
    private let sessionLock = NSLock()
    private var sessionOnlyReceipts: [String: [CaptureReceipt]] = [:]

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
            .appending(path: "capture-receipts.json", directoryHint: .notDirectory)
    }

    /// Returns the default log for `storeDirectory`, or `nil` when `storeDirectory` lives in a
    /// temporary directory (unless overridden via `environmentKey`), so tests never pollute live state.
    package static func defaultLog(
        for storeDirectory: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> CaptureReceiptLog? {
        if let explicit = environment[environmentKey], !explicit.isEmpty {
            return CaptureReceiptLog(file: URL(fileURLWithPath: explicit, isDirectory: false))
        }
        let storePath = StoreLocation.comparablePath(of: storeDirectory.resolvingSymlinksInPath())
        if StoreCatalogCache.isTemporaryDirectoryPath(storePath, environment: environment) {
            return nil
        }
        return CaptureReceiptLog(file: defaultFile(environment: environment))
    }

    private struct Storage: Codable {
        var version: Int
        var stores: [String: [CaptureReceipt]]
    }

    /// Appends `receipt` under `storeID` when verified, else in session-local memory keyed by `sessionKey`.
    package func append(_ receipt: CaptureReceipt, storeID: StoreID?, sessionKey: String) {
        guard let storeID else {
            sessionLock.withLock {
                var list = sessionOnlyReceipts[sessionKey] ?? []
                list.insert(receipt, at: 0)
                if list.count > Self.maximumReceiptCount {
                    list.removeLast(list.count - Self.maximumReceiptCount)
                }
                sessionOnlyReceipts[sessionKey] = list
            }
            return
        }
        let key = storeID.description
        do {
            try VerifiedPath.ensureDirectory(file.deletingLastPathComponent(), create: true)
            try FileLock.withLock(at: lockURL) {
                var storage = readUnlocked()
                var list = storage.stores[key] ?? []
                list.insert(receipt, at: 0)
                if list.count > Self.maximumReceiptCount {
                    list.removeLast(list.count - Self.maximumReceiptCount)
                }
                storage.stores[key] = list
                try writeUnlocked(storage)
            }
        } catch {
            HostLog.error("Appending capture receipt failed: \(String(describing: error))")
        }
    }

    /// Returns receipts newest-first for the verified `storeID`, or session-local receipts when unresolved.
    package func receipts(storeID: StoreID?, sessionKey: String) -> [CaptureReceipt] {
        guard let storeID else {
            return sessionLock.withLock { sessionOnlyReceipts[sessionKey] ?? [] }
        }
        let key = storeID.description
        guard FileManager.default.fileExists(atPath: file.nativePath) else { return [] }
        return (try? FileLock.withLock(at: lockURL) {
            readUnlocked().stores[key] ?? []
        }) ?? []
    }

    /// Scrubs receipts referencing any trashed or withdrawn `itemUUIDs` so deleted captures leave
    /// no trace — including partial deletions of multi-item batches (updating remaining UUIDs and
    /// removing the receipt completely once all batch items are gone).
    package func scrub(itemUUIDs: Set<UUID>, storeID: StoreID?, sessionKey: String) {
        guard !itemUUIDs.isEmpty else { return }
        func scrubList(_ list: inout [CaptureReceipt]) -> Bool {
            var changed = false
            var next: [CaptureReceipt] = []
            next.reserveCapacity(list.count)
            for var receipt in list {
                guard !receipt.itemUUIDs.isEmpty else {
                    next.append(receipt)
                    continue
                }
                let remaining = receipt.itemUUIDs.filter { !itemUUIDs.contains($0) }
                if remaining.count == receipt.itemUUIDs.count {
                    next.append(receipt)
                    continue
                }
                changed = true
                if remaining.isEmpty {
                    continue
                }
                let removedHere = receipt.itemUUIDs.count - remaining.count
                receipt.itemUUIDs = remaining
                receipt.itemCount = max(remaining.count, receipt.itemCount - removedHere)
                next.append(receipt)
            }
            if changed {
                list = next
            }
            return changed
        }

        guard let storeID else {
            sessionLock.withLock {
                guard var list = sessionOnlyReceipts[sessionKey] else { return }
                if scrubList(&list) {
                    sessionOnlyReceipts[sessionKey] = list
                }
            }
            return
        }
        let key = storeID.description
        guard FileManager.default.fileExists(atPath: file.nativePath) else { return }
        do {
            try FileLock.withLock(at: lockURL) {
                var storage = readUnlocked()
                guard var list = storage.stores[key] else { return }
                guard scrubList(&list) else { return }
                storage.stores[key] = list
                try writeUnlocked(storage)
            }
        } catch {
            HostLog.error("Scrubbing capture receipts failed: \(String(describing: error))")
        }
    }

    /// Clears all stored receipts for `storeID` (or `sessionKey` when unresolved).
    package func clear(storeID: StoreID?, sessionKey: String) {
        guard let storeID else {
            _ = sessionLock.withLock { sessionOnlyReceipts.removeValue(forKey: sessionKey) }
            return
        }
        let key = storeID.description
        guard FileManager.default.fileExists(atPath: file.nativePath) else { return }
        do {
            try FileLock.withLock(at: lockURL) {
                var storage = readUnlocked()
                storage.stores.removeValue(forKey: key)
                try writeUnlocked(storage)
            }
        } catch {
            HostLog.error("Clearing capture receipts failed: \(String(describing: error))")
        }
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
        var trimmed = storage
        var data = try encoder.encode(trimmed)
        while data.count > Self.maximumFileBytes, let largestKey = trimmed.stores.max(by: { $0.value.count < $1.value.count })?.key,
              var list = trimmed.stores[largestKey], list.count > 1
        {
            list.removeLast(max(1, list.count / 4))
            trimmed.stores[largestKey] = list
            data = try encoder.encode(trimmed)
        }
        guard data.count <= Self.maximumFileBytes else { return }
        try VerifiedPath.write(data, to: file)
    }
}
