// SPDX-License-Identifier: MIT

import Foundation

/// Host-local, `FileLock`-protected journal storing in-flight 6-state replica transactions and
/// committed replica ledger entries (`replica-journal.json`, `0o600`, outside archive folders).
public final class ReplicaJournalStore: Sendable {
    public static let schemaVersion = 1
    public static let maximumDocumentBytes = 16 * 1024 * 1024

    private struct StorageDocument: Codable, Sendable {
        var version: Int = ReplicaJournalStore.schemaVersion
        var activeTransactions: [ReplicaTransaction] = []
        var ledger: [ReplicaLedgerEntry] = []
    }

    public let file: URL
    private let lockFile: URL

    public init(file: URL) {
        self.file = file
        self.lockFile = LockedJSONFile.lockURL(for: file)
    }

    public static func defaultFile(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        StoreLocation.supportDirectory(environment: environment)
            .appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory)
            .appending(path: "replica-journal.json", directoryHint: .notDirectory)
    }

    public static func defaultStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ReplicaJournalStore {
        ReplicaJournalStore(file: defaultFile(environment: environment))
    }

    /// Binding-scoped execution lock file serializing concurrent replica delivery and migration runs.
    public func deliveryLockURL(for bindingID: RootBindingID) -> URL {
        file.deletingLastPathComponent()
            .appending(path: ".\(file.lastPathComponent).delivery-\(bindingID.rawValue).lock")
    }

    /// Serializes full delivery/reconciliation/migration runs targeting `bindingID`.
    public func withDeliveryLock<Result>(
        for bindingID: RootBindingID,
        _ body: () throws -> Result
    ) throws -> Result {
        try VerifiedPath.ensureDirectory(file.deletingLastPathComponent(), create: true)
        return try FileLock.withLock(at: deliveryLockURL(for: bindingID), body)
    }

    public func activeTransactions(for storeID: StoreID? = nil) -> [ReplicaTransaction] {
        let all = (try? readDocumentThrowing())?.activeTransactions ?? []
        guard let storeID else { return all }
        return all.filter { $0.storeID == storeID }
    }

    public func activeTransactionsThrowing(for storeID: StoreID? = nil) throws -> [ReplicaTransaction] {
        let all = try readDocumentThrowing().activeTransactions
        guard let storeID else { return all }
        return all.filter { $0.storeID == storeID }
    }

    public func ledgerEntries(for storeID: StoreID?, bindingID: RootBindingID? = nil) -> [ReplicaLedgerEntry] {
        guard let storeID else { return [] }
        return ((try? readDocumentThrowing())?.ledger ?? []).filter { entry in
            entry.storeID == storeID && (bindingID == nil || entry.bindingID == bindingID)
        }
    }

    public func ledgerEntriesThrowing(for storeID: StoreID, bindingID: RootBindingID? = nil) throws -> [ReplicaLedgerEntry] {
        try readDocumentThrowing().ledger.filter { entry in
            entry.storeID == storeID && (bindingID == nil || entry.bindingID == bindingID)
        }
    }

    public func hasCommittedReplica(
        storeID: StoreID,
        bindingID: RootBindingID,
        sourceIdentityKey: String,
        rawSHA256: String
    ) -> Bool {
        ((try? readDocumentThrowing())?.ledger ?? []).contains { entry in
            entry.storeID == storeID
                && entry.bindingID == bindingID
                && entry.sourceIdentityKey == sourceIdentityKey
                && entry.verifiedRawSHA256 == rawSHA256
        }
    }

    public func upsertTransaction(_ transaction: ReplicaTransaction) throws {
        try withLockedDocument { doc in
            if let index = doc.activeTransactions.firstIndex(where: { $0.operationID == transaction.operationID }) {
                doc.activeTransactions[index] = transaction
            } else {
                doc.activeTransactions.append(transaction)
            }
        }
    }

    public func commitLedgerAndFinalize(
        entry: ReplicaLedgerEntry,
        operationID: UUID
    ) throws {
        try withLockedDocument { doc in
            if let index = doc.ledger.firstIndex(where: { $0.id == entry.id }) {
                doc.ledger[index] = entry
            } else {
                doc.ledger.append(entry)
            }
            if let txIndex = doc.activeTransactions.firstIndex(where: { $0.operationID == operationID }) {
                doc.activeTransactions[txIndex].state = .committed
                doc.activeTransactions[txIndex].updatedAt = Date()
            }
        }
    }

    public func markReconciledAndRemoveTransaction(operationID: UUID) throws {
        try withLockedDocument { doc in
            doc.activeTransactions.removeAll { $0.operationID == operationID }
        }
    }

    public func updateLedgerPrimaryRetired(
        storeID: StoreID,
        bindingID: RootBindingID,
        sourceIdentityKey: String
    ) throws {
        try withLockedDocument { doc in
            if let index = doc.ledger.firstIndex(where: {
                $0.storeID == storeID && $0.bindingID == bindingID && $0.sourceIdentityKey == sourceIdentityKey
            }) {
                doc.ledger[index].primaryRetired = true
            }
        }
    }

    public func upsertLedgerEntry(_ entry: ReplicaLedgerEntry) throws {
        try withLockedDocument { doc in
            if let index = doc.ledger.firstIndex(where: { $0.id == entry.id }) {
                doc.ledger[index] = entry
            } else {
                doc.ledger.append(entry)
            }
        }
    }

    private func readDocumentThrowing() throws -> StorageDocument {
        do {
            let data = try VerifiedPath.localData(file, limit: Self.maximumDocumentBytes)
            let decoded: StorageDocument
            do {
                decoded = try StoreCodec.decoder.decode(StorageDocument.self, from: data)
            } catch {
                throw ReplicaDeliveryError.corruptOrUnreadableJournal(error.localizedDescription)
            }
            guard decoded.version == Self.schemaVersion else {
                throw ReplicaDeliveryError.unsupportedJournalVersion(decoded.version)
            }
            return decoded
        } catch let error as ReplicaDeliveryError {
            throw error
        } catch LocalFileReadError.fileTooLarge {
            throw ReplicaDeliveryError.journalByteLimitExceeded(Self.maximumDocumentBytes)
        } catch let error as POSIXError where error.code == .EFBIG {
            throw ReplicaDeliveryError.journalByteLimitExceeded(Self.maximumDocumentBytes)
        } catch where VerifiedPath.isMissingFileError(error) && !FileAvailability.hasCloudPlaceholder(for: file) {
            return StorageDocument()
        } catch {
            throw ReplicaDeliveryError.corruptOrUnreadableJournal(error.localizedDescription)
        }
    }

    private func withLockedDocument<Result>(_ body: (inout StorageDocument) throws -> Result) throws -> Result {
        try VerifiedPath.ensureDirectory(file.deletingLastPathComponent(), create: true)
        return try FileLock.withLock(at: lockFile) {
            var doc = try readDocumentThrowing()
            let result = try body(&doc)
            let data = try StoreCodec.exportEncoder.encode(doc)
            guard data.count <= Self.maximumDocumentBytes else {
                throw ReplicaDeliveryError.journalByteLimitExceeded(Self.maximumDocumentBytes)
            }
            try VerifiedPath.write(data, to: file)
            return result
        }
    }
}

