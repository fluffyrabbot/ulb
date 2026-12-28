// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Where replicated captures are placed inside an external replica destination so pre-existing
/// user files (e.g. an Obsidian vault or shared media drive) are never overwritten or swept.
public enum ReplicaScope: Codable, Sendable, Equatable, Hashable {
    /// Dedicated ULB-managed subfolder inside the destination directory (default: `"Universal Like Button"`).
    case managedSubdirectory(name: String)
    /// Places files directly inside the destination directory while tracking every delivered
    /// occurrence in ULB's replica ledger and refusing to overwrite any existing file.
    case registeredOccurrencesOnly

    public static let defaultManagedSubdirectoryName = "Universal Like Button"
    public static let `default`: ReplicaScope = .managedSubdirectory(name: defaultManagedSubdirectoryName)

    public var isValid: Bool {
        switch self {
        case .registeredOccurrencesOnly:
            return true
        case .managedSubdirectory(let name):
            return VerifiedPath.isComponent(name) && !name.hasPrefix(".")
        }
    }

    public var displayDescription: String {
        switch self {
        case .managedSubdirectory(let name): "Managed subfolder '\(name)'"
        case .registeredOccurrencesOnly: "Registered occurrences only"
        }
    }

    public func resolvedDirectory(inside rootDirectory: URL) -> URL {
        switch self {
        case .registeredOccurrencesOnly:
            return rootDirectory
        case .managedSubdirectory(let name):
            return rootDirectory.appending(path: name, directoryHint: .isDirectory)
        }
    }
}

/// How ULB provenance metadata is persisted alongside replicated payload files.
public enum ReplicaMetadataMode: String, Codable, Sendable, Equatable, CaseIterable {
    /// Copies native extended attributes (`StoreCodec.recordAttributeName`) where supported.
    case nativeXattr = "native-xattr"
    /// Writes a portable `<fileName>.ulb.json` companion alongside each replicated file (opt-in or required on xattr-free filesystems).
    case portableCompanion = "portable-companion"
    /// Writes both native extended attributes and a portable `<fileName>.ulb.json` companion.
    case nativeXattrAndCompanion = "native-xattr-and-companion"

    public var writesXattr: Bool {
        self == .nativeXattr || self == .nativeXattrAndCompanion
    }

    public var writesCompanion: Bool {
        self == .portableCompanion || self == .nativeXattrAndCompanion
    }
}

/// Durable host-local binding for one verified external replica destination (`M3a`) or
/// opt-in migration destination (`M3b`). Stored outside archive folders in `root-bindings.json`.
public struct ReplicaBindingRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: RootBindingID { bindingID }
    public var bindingID: RootBindingID
    public var generation: UInt64
    public var storeID: StoreID
    public var reactionID: ReactionID
    public var destinationPath: String
    public var scope: ReplicaScope
    public var metadataMode: ReplicaMetadataMode
    public var volumeIdentity: PhysicalVolumeIdentity?
    public var supportsExtendedAttributes: Bool
    public var supportsReliableTrash: Bool
    /// Only captures created at or after `activatedAt` are automatically eligible for replication
    /// unless the user explicitly runs a dry-run backfill plan.
    public var activatedAt: Date
    public var isPaused: Bool
    /// Opt-in event-driven auto-replication after finalized captures or volume mount (default `false`; zero polling).
    public var autoReplicateOnCapture: Bool
    /// Always `false` for `M3a` verified replica delivery (canonical primary copy retained).
    /// Explicitly opted in for `M3b` migration mode.
    public var retiresPrimaryAfterCommit: Bool
    /// Optional separately disclosed recovery directory path on volumes without reliable Trash (`M3b`).
    public var recoveryDirectoryPath: String?

    public var destinationRootDirectory: URL {
        URL(fileURLWithPath: destinationPath, isDirectory: true)
    }

    public var targetDirectory: URL {
        scope.resolvedDirectory(inside: destinationRootDirectory)
    }

    public init(
        bindingID: RootBindingID,
        generation: UInt64 = 1,
        storeID: StoreID,
        reactionID: ReactionID,
        destinationPath: String,
        scope: ReplicaScope = .default,
        metadataMode: ReplicaMetadataMode = .nativeXattr,
        volumeIdentity: PhysicalVolumeIdentity? = nil,
        supportsExtendedAttributes: Bool = true,
        supportsReliableTrash: Bool = true,
        activatedAt: Date = Date(),
        isPaused: Bool = false,
        autoReplicateOnCapture: Bool = false,
        retiresPrimaryAfterCommit: Bool = false,
        recoveryDirectoryPath: String? = nil
    ) {
        self.bindingID = bindingID
        self.generation = max(1, generation)
        self.storeID = storeID
        self.reactionID = reactionID
        self.destinationPath = destinationPath
        self.scope = scope
        self.metadataMode = metadataMode
        self.volumeIdentity = volumeIdentity
        self.supportsExtendedAttributes = supportsExtendedAttributes
        self.supportsReliableTrash = supportsReliableTrash
        self.activatedAt = activatedAt
        self.isPaused = isPaused
        self.autoReplicateOnCapture = autoReplicateOnCapture
        self.retiresPrimaryAfterCommit = retiresPrimaryAfterCommit
        self.recoveryDirectoryPath = recoveryDirectoryPath
    }

    private enum CodingKeys: String, CodingKey {
        case bindingID, generation, storeID, reactionID, destinationPath, scope, metadataMode
        case volumeIdentity, supportsExtendedAttributes, supportsReliableTrash, activatedAt
        case isPaused, autoReplicateOnCapture, retiresPrimaryAfterCommit, recoveryDirectoryPath
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bindingID = try container.decode(RootBindingID.self, forKey: .bindingID)
        generation = max(1, try container.decode(UInt64.self, forKey: .generation))
        storeID = try container.decode(StoreID.self, forKey: .storeID)
        reactionID = try container.decode(ReactionID.self, forKey: .reactionID)
        destinationPath = try container.decode(String.self, forKey: .destinationPath)
        scope = try container.decode(ReplicaScope.self, forKey: .scope)
        metadataMode = try container.decode(ReplicaMetadataMode.self, forKey: .metadataMode)
        volumeIdentity = try container.decodeIfPresent(PhysicalVolumeIdentity.self, forKey: .volumeIdentity)
        supportsExtendedAttributes = try container.decode(Bool.self, forKey: .supportsExtendedAttributes)
        supportsReliableTrash = try container.decode(Bool.self, forKey: .supportsReliableTrash)
        activatedAt = try container.decode(Date.self, forKey: .activatedAt)
        isPaused = try container.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        autoReplicateOnCapture = try container.decodeIfPresent(Bool.self, forKey: .autoReplicateOnCapture) ?? false
        retiresPrimaryAfterCommit = try container.decodeIfPresent(Bool.self, forKey: .retiresPrimaryAfterCommit) ?? false
        recoveryDirectoryPath = try container.decodeIfPresent(String.self, forKey: .recoveryDirectoryPath)
    }
}

/// Explicit 6-state crash-safe transfer lifecycle (`ARCHIVAL_CAMPAIGN_ARCHITECTURE.md` §6).
public enum ReplicaTransactionState: String, Codable, Sendable, Equatable, CaseIterable {
    case prepared
    case staged
    case published
    case sourceRetained = "source-retained"
    case committed
    case reconciled
}

/// Durable journal record for one in-flight or recently completed replica delivery transaction.
public struct ReplicaTransaction: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID { operationID }
    public var operationID: UUID
    public var storeID: StoreID
    public var bindingID: RootBindingID
    public var bindingGeneration: UInt64
    public var reactionID: ReactionID
    public var sourceItemID: ItemID
    public var sourceItemUUID: UUID?
    public var sourceCaptureDateMs: Int64
    public var sourceByteLength: Int64
    public var sourceRawSHA256: String
    public var destinationDirectoryPath: String
    public var targetFileName: String
    public var publishedFileName: String?
    public var stagingFileName: String
    public var companionStagingFileName: String?
    public var publishedCompanionFileName: String?
    public var state: ReplicaTransactionState
    public var createdAt: Date
    public var updatedAt: Date
    public var lastError: String?

    public var destinationDirectory: URL {
        URL(fileURLWithPath: destinationDirectoryPath, isDirectory: true)
    }

    public var stagingURL: URL {
        destinationDirectory.appending(path: stagingFileName, directoryHint: .notDirectory)
    }

    public var companionStagingURL: URL? {
        companionStagingFileName.map { destinationDirectory.appending(path: $0, directoryHint: .notDirectory) }
    }

    public var publishedURL: URL? {
        publishedFileName.map { destinationDirectory.appending(path: $0, directoryHint: .notDirectory) }
    }
}

/// Durable record of one verified, committed replica copy (preventing duplicate deliveries).
public struct ReplicaLedgerEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(storeID.rawValue)|\(bindingID.rawValue)|\(sourceIdentityKey)" }
    public var storeID: StoreID
    public var bindingID: RootBindingID
    public var bindingGeneration: UInt64
    public var reactionID: ReactionID
    /// Stable deduplication key: `sourceItemUUID.uuidString` when present, else `sourceItemID.rawValue`.
    public var sourceIdentityKey: String
    public var sourceItemID: ItemID
    public var sourceItemUUID: UUID?
    public var destinationFileName: String
    public var companionFileName: String?
    public var verifiedRawSHA256: String
    public var byteLength: Int64
    public var destinationFileVersion: PhysicalFileVersion?
    public var replicatedAt: Date
    public var primaryRetired: Bool

    public init(
        storeID: StoreID,
        bindingID: RootBindingID,
        bindingGeneration: UInt64,
        reactionID: ReactionID,
        sourceIdentityKey: String,
        sourceItemID: ItemID,
        sourceItemUUID: UUID?,
        destinationFileName: String,
        companionFileName: String? = nil,
        verifiedRawSHA256: String,
        byteLength: Int64,
        destinationFileVersion: PhysicalFileVersion? = nil,
        replicatedAt: Date = Date(),
        primaryRetired: Bool = false
    ) {
        self.storeID = storeID
        self.bindingID = bindingID
        self.bindingGeneration = bindingGeneration
        self.reactionID = reactionID
        self.sourceIdentityKey = sourceIdentityKey
        self.sourceItemID = sourceItemID
        self.sourceItemUUID = sourceItemUUID
        self.destinationFileName = destinationFileName
        self.companionFileName = companionFileName
        self.verifiedRawSHA256 = verifiedRawSHA256
        self.byteLength = byteLength
        self.destinationFileVersion = destinationFileVersion
        self.replicatedAt = replicatedAt
        self.primaryRetired = primaryRetired
    }
}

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
        self.lockFile = file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).lock")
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

/// Dry-run preview of which primary items would be replicated to a replica binding.
public struct ReplicaBackfillPlan: Codable, Sendable, Equatable {
    public let bindingID: RootBindingID
    public let reactionID: ReactionID
    public let destinationDirectoryPath: String
    public let eligibleItemIDs: [ItemID]
    public let totalBytes: Int64
    public let skippedAlreadyReplicatedCount: Int
    public let skippedPreActivationCount: Int
    public let skippedDatalessCount: Int
    public let skippedIncompleteCount: Int
    public let skippedNonPrimaryCount: Int

    public init(
        bindingID: RootBindingID,
        reactionID: ReactionID,
        destinationDirectoryPath: String,
        eligibleItemIDs: [ItemID],
        totalBytes: Int64,
        skippedAlreadyReplicatedCount: Int,
        skippedPreActivationCount: Int,
        skippedDatalessCount: Int,
        skippedIncompleteCount: Int,
        skippedNonPrimaryCount: Int
    ) {
        self.bindingID = bindingID
        self.reactionID = reactionID
        self.destinationDirectoryPath = destinationDirectoryPath
        self.eligibleItemIDs = eligibleItemIDs
        self.totalBytes = totalBytes
        self.skippedAlreadyReplicatedCount = skippedAlreadyReplicatedCount
        self.skippedPreActivationCount = skippedPreActivationCount
        self.skippedDatalessCount = skippedDatalessCount
        self.skippedIncompleteCount = skippedIncompleteCount
        self.skippedNonPrimaryCount = skippedNonPrimaryCount
    }
}

/// Result summary of one replica delivery or reconciliation run.
public struct ReplicaDeliveryReport: Codable, Sendable, Equatable {
    public var bindingID: RootBindingID
    public var replicatedCount: Int
    public var alreadyReplicatedCount: Int
    public var reconciledInterruptedCount: Int
    public var cleanedStagingCount: Int
    public var skippedCount: Int
    public var failedCount: Int
    public var failureReasons: [String]

    public var isHealthy: Bool { failedCount == 0 }

    public init(
        bindingID: RootBindingID,
        replicatedCount: Int = 0,
        alreadyReplicatedCount: Int = 0,
        reconciledInterruptedCount: Int = 0,
        cleanedStagingCount: Int = 0,
        skippedCount: Int = 0,
        failedCount: Int = 0,
        failureReasons: [String] = []
    ) {
        self.bindingID = bindingID
        self.replicatedCount = replicatedCount
        self.alreadyReplicatedCount = alreadyReplicatedCount
        self.reconciledInterruptedCount = reconciledInterruptedCount
        self.cleanedStagingCount = cleanedStagingCount
        self.skippedCount = skippedCount
        self.failedCount = failedCount
        self.failureReasons = failureReasons
    }
}

/// Live comparison state between one primary archive item and its replica destination copy.
public enum ReplicaDriftStatus: String, Codable, Sendable, Equatable, CaseIterable {
    case verified
    case missing
    case changed
    case pending
    case dataless
    case offline
}

/// One live drift verification finding for a replica binding.
public struct ReplicaDriftEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(sourceIdentityKey)|\(destinationFileName ?? "")" }
    public let sourceItemID: ItemID
    public let sourceIdentityKey: String
    public let destinationFileName: String?
    public let status: ReplicaDriftStatus
    public let detail: String?
    public let expectedSHA256: String?
    public let actualDestinationSHA256: String?
    public let companionMissing: Bool

    public init(
        sourceItemID: ItemID,
        sourceIdentityKey: String,
        destinationFileName: String? = nil,
        status: ReplicaDriftStatus,
        detail: String? = nil,
        expectedSHA256: String? = nil,
        actualDestinationSHA256: String? = nil,
        companionMissing: Bool = false
    ) {
        self.sourceItemID = sourceItemID
        self.sourceIdentityKey = sourceIdentityKey
        self.destinationFileName = destinationFileName
        self.status = status
        self.detail = detail
        self.expectedSHA256 = expectedSHA256
        self.actualDestinationSHA256 = actualDestinationSHA256
        self.companionMissing = companionMissing
    }
}

/// Live primary-vs-replica drift verification summary for one replica binding (`M3a`).
/// Never faults cloud-evicted (`SF_DATALESS`) files and never creates or mutates destination files.
public struct ReplicaDriftReport: Codable, Sendable, Equatable {
    public let bindingID: RootBindingID
    public let reactionID: ReactionID
    public let destinationDirectoryPath: String
    public let isDestinationReachable: Bool
    public let volumeMismatch: Bool
    public let isPaused: Bool
    public let verifiedCount: Int
    public let missingCount: Int
    public let changedCount: Int
    public let pendingCount: Int
    public let datalessCount: Int
    public let activeTransactionCount: Int
    public let entries: [ReplicaDriftEntry]
    public let errorMessage: String?

    public var isHealthy: Bool {
        isDestinationReachable
            && !volumeMismatch
            && missingCount == 0
            && changedCount == 0
            && pendingCount == 0
            && activeTransactionCount == 0
            && errorMessage == nil
    }

    public var needsRepair: Bool {
        isDestinationReachable
            && !volumeMismatch
            && errorMessage == nil
            && (missingCount > 0 || changedCount > 0 || pendingCount > 0 || activeTransactionCount > 0)
    }

    public init(
        bindingID: RootBindingID,
        reactionID: ReactionID,
        destinationDirectoryPath: String,
        isDestinationReachable: Bool,
        volumeMismatch: Bool = false,
        isPaused: Bool,
        verifiedCount: Int = 0,
        missingCount: Int = 0,
        changedCount: Int = 0,
        pendingCount: Int = 0,
        datalessCount: Int = 0,
        activeTransactionCount: Int = 0,
        entries: [ReplicaDriftEntry] = [],
        errorMessage: String? = nil
    ) {
        self.bindingID = bindingID
        self.reactionID = reactionID
        self.destinationDirectoryPath = destinationDirectoryPath
        self.isDestinationReachable = isDestinationReachable
        self.volumeMismatch = volumeMismatch
        self.isPaused = isPaused
        self.verifiedCount = verifiedCount
        self.missingCount = missingCount
        self.changedCount = changedCount
        self.pendingCount = pendingCount
        self.datalessCount = datalessCount
        self.activeTransactionCount = activeTransactionCount
        self.entries = entries
        self.errorMessage = errorMessage
    }
}

/// Outcome of a guided non-destructive replica repair run (`M3a`).
/// Never overwrites or deletes pre-existing or externally modified files at the destination;
/// drifted files are left untouched and reported in `preservedDriftedFiles`.
public struct ReplicaRepairReport: Codable, Sendable, Equatable {
    public let bindingID: RootBindingID
    public let destinationDirectoryPath: String
    public let dryRun: Bool
    public var reconciledInterruptedCount: Int
    public var repairedMissingCount: Int
    public var repairedChangedCount: Int
    public var repairedCompanionCount: Int
    public var deliveredPendingCount: Int
    public var skippedDatalessCount: Int
    public var skippedIncompleteCount: Int
    public var preservedDriftedFiles: [String]
    public var failedCount: Int
    public var failureReasons: [String]

    public var isHealthy: Bool { failedCount == 0 }

    public var totalRepairedCount: Int {
        reconciledInterruptedCount + repairedMissingCount + repairedChangedCount
            + repairedCompanionCount + deliveredPendingCount
    }

    public init(
        bindingID: RootBindingID,
        destinationDirectoryPath: String,
        dryRun: Bool = false,
        reconciledInterruptedCount: Int = 0,
        repairedMissingCount: Int = 0,
        repairedChangedCount: Int = 0,
        repairedCompanionCount: Int = 0,
        deliveredPendingCount: Int = 0,
        skippedDatalessCount: Int = 0,
        skippedIncompleteCount: Int = 0,
        preservedDriftedFiles: [String] = [],
        failedCount: Int = 0,
        failureReasons: [String] = []
    ) {
        self.bindingID = bindingID
        self.destinationDirectoryPath = destinationDirectoryPath
        self.dryRun = dryRun
        self.reconciledInterruptedCount = reconciledInterruptedCount
        self.repairedMissingCount = repairedMissingCount
        self.repairedChangedCount = repairedChangedCount
        self.repairedCompanionCount = repairedCompanionCount
        self.deliveredPendingCount = deliveredPendingCount
        self.skippedDatalessCount = skippedDatalessCount
        self.skippedIncompleteCount = skippedIncompleteCount
        self.preservedDriftedFiles = preservedDriftedFiles
        self.failedCount = failedCount
        self.failureReasons = failureReasons
    }
}

public enum ReplicaDeliveryError: Error, LocalizedError, Equatable, Sendable {
    case storeIdentityMissing
    case destinationUnavailable(String)
    case destinationVolumeReplaced
    case capabilityProbeFailed(String)
    case sourceDataless(ItemID)
    case sourceChangedDuringRead(ItemID)
    case stagedVerificationFailed(ItemID)
    case companionUnsupportedOnFilesystem
    case corruptOrUnreadableJournal(String)
    case unsupportedJournalVersion(Int)
    case journalByteLimitExceeded(Int)
    case injectedCrash(ReplicaTransactionState)

    public var errorDescription: String? {
        switch self {
        case .storeIdentityMissing:
            "Archive store identity is not established."
        case .destinationUnavailable(let reason):
            "Replica destination is unavailable: \(reason)"
        case .destinationVolumeReplaced:
            "Replica destination volume identity changed; re-verify destination before writing."
        case .capabilityProbeFailed(let reason):
            reason
        case .sourceDataless(let id):
            "Item '\(id.rawValue)' is cloud-evicted and cannot be replicated until downloaded."
        case .sourceChangedDuringRead(let id):
            "Item '\(id.rawValue)' changed while reading; will retry safely."
        case .stagedVerificationFailed(let id):
            "SHA-256 verification of staged replica failed for '\(id.rawValue)'."
        case .companionUnsupportedOnFilesystem:
            "Destination filesystem does not support extended attributes; enable portable .ulb.json companions."
        case .corruptOrUnreadableJournal(let detail):
            "Replica journal could not be read safely (\(detail)); refusing to reset existing replication history."
        case .unsupportedJournalVersion(let version):
            "Replica journal schema version \(version) is unsupported by this version of Universal Like Button."
        case .journalByteLimitExceeded(let limit):
            "Replica journal exceeded its \(limit)-byte safety limit."
        case .injectedCrash(let state):
            "Injected test failure before state '\(state.rawValue)'."
        }
    }
}

/// Executes 6-state crash-safe raw-SHA-256 verified replica delivery (`Prepared -> Staged ->
/// Published -> Source Retained -> Committed -> Reconciled`) on isolated per-binding I/O lanes
/// without ever holding the primary `StoreLock` during foreign-root I/O or overwriting existing files.
public enum ReplicaDeliveryEngine: Sendable {
    /// Reserved hidden staging prefix recognized by `StoreWatcher` and recovery cleanup.
    public static let stagingPrefix = ".ulb-replica-tmp-"

    /// Builds a dry-run backfill/delivery plan for `binding`.
    /// By default (`includePreActivationItems == false`), only captures created at or after
    /// `binding.activatedAt` that have reached a terminal state (not pending retry or incomplete)
    /// are eligible — pre-existing items are NEVER auto-swept without explicit confirmation.
    public static func planDelivery(
        for store: ItemStore,
        binding: ReplicaBindingRecord,
        journal: ReplicaJournalStore,
        pendingItemIDs: Set<ItemID> = [],
        includePreActivationItems: Bool = false
    ) -> ReplicaBackfillPlan {
        let snapshot = store.snapshot(preparing: false, digestingContent: false)
        let lifecycleIndex = CaptureLifecycleStore(storeRootDirectory: store.rootDirectory).loadIndex()
        return planDelivery(
            for: store,
            snapshot: snapshot,
            binding: binding,
            journal: journal,
            pendingItemIDs: pendingItemIDs.union(lifecycleIndex.pendingMediaItemIDs),
            includePreActivationItems: includePreActivationItems
        )
    }

    private static func planDelivery(
        for store: ItemStore,
        snapshot: StoreSnapshot,
        binding: ReplicaBindingRecord,
        journal: ReplicaJournalStore,
        pendingItemIDs combinedPendingIDs: Set<ItemID>,
        includePreActivationItems: Bool
    ) -> ReplicaBackfillPlan {
        let storeID = store.identity ?? binding.storeID
        let existingLedgerByKey = Dictionary(
            journal.ledgerEntries(for: storeID, bindingID: binding.bindingID).map { ($0.sourceIdentityKey, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        var eligible: [ItemID] = []
        var totalBytes: Int64 = 0
        var skippedAlready = 0
        var skippedPreActivation = 0
        var skippedDataless = 0
        var skippedIncomplete = 0
        var skippedNonPrimary = 0

        for item in snapshot.items where item.reactionIdentifier == binding.reactionID {
            guard let locator = ItemLocator(itemID: item.id), !locator.isMounted else {
                skippedNonPrimary += 1
                continue
            }
            if snapshot.datalessItems.contains(item.id) {
                skippedDataless += 1
                continue
            }
            if item.hasIncompleteMedia || combinedPendingIDs.contains(item.id) {
                skippedIncomplete += 1
                continue
            }
            if !includePreActivationItems, item.captureDate < binding.activatedAt {
                skippedPreActivation += 1
                continue
            }
            let itemUUID = store.itemUUID(of: item)
            let identityKey = itemUUID?.uuidString ?? item.id.rawValue
            if let existing = existingLedgerByKey[identityKey],
               existing.bindingGeneration == binding.generation,
               snapshot.fileSizes[item.id].map({ Int64($0) == existing.byteLength }) ?? true
            {
                skippedAlready += 1
                continue
            }
            eligible.append(item.id)
            totalBytes += Int64(snapshot.fileSizes[item.id] ?? 0)
        }

        return ReplicaBackfillPlan(
            bindingID: binding.bindingID,
            reactionID: binding.reactionID,
            destinationDirectoryPath: binding.targetDirectory.nativePath,
            eligibleItemIDs: eligible,
            totalBytes: totalBytes,
            skippedAlreadyReplicatedCount: skippedAlready,
            skippedPreActivationCount: skippedPreActivation,
            skippedDatalessCount: skippedDataless,
            skippedIncompleteCount: skippedIncomplete,
            skippedNonPrimaryCount: skippedNonPrimary
        )
    }

    /// Reconciles interrupted transactions in `journal` for `binding` and delivers all eligible items
    /// under a binding-scoped delivery lock so concurrent syncs never stomp active transactions.
    /// Never holds the primary `StoreLock` across foreign-root I/O and always retains the canonical
    /// primary copy intact (`Source Retained`).
    public static func deliver(
        for store: ItemStore,
        binding: ReplicaBindingRecord,
        journal: ReplicaJournalStore,
        pendingItemIDs: Set<ItemID> = [],
        includePreActivationItems: Bool = false,
        beforeStateTransition: (@Sendable (ReplicaTransactionState) throws -> Void)? = nil
    ) -> ReplicaDeliveryReport {
        do {
            return try journal.withDeliveryLock(for: binding.bindingID) {
                deliverLocked(
                    for: store,
                    binding: binding,
                    journal: journal,
                    pendingItemIDs: pendingItemIDs,
                    includePreActivationItems: includePreActivationItems,
                    beforeStateTransition: beforeStateTransition
                )
            }
        } catch {
            var report = ReplicaDeliveryReport(bindingID: binding.bindingID)
            report.failedCount = 1
            report.failureReasons.append(error.localizedDescription)
            return report
        }
    }

    package static func deliverLocked(
        for store: ItemStore,
        binding: ReplicaBindingRecord,
        journal: ReplicaJournalStore,
        pendingItemIDs: Set<ItemID> = [],
        includePreActivationItems: Bool = false,
        beforeStateTransition: (@Sendable (ReplicaTransactionState) throws -> Void)? = nil,
        preloadedSnapshot: StoreSnapshot? = nil
    ) -> ReplicaDeliveryReport {
        var report = ReplicaDeliveryReport(bindingID: binding.bindingID)
        guard !binding.isPaused else { return report }
        guard let storeID = store.identity, storeID == binding.storeID else {
            report.failedCount += 1
            report.failureReasons.append(ReplicaDeliveryError.storeIdentityMissing.localizedDescription)
            return report
        }

        // Fail closed immediately if the journal cannot be read safely.
        do {
            _ = try journal.activeTransactionsThrowing(for: storeID)
        } catch {
            report.failedCount += 1
            report.failureReasons.append(error.localizedDescription)
            return report
        }

        // Preflight destination availability and volume identity on isolated binding I/O lane.
        do {
            try preflightDestination(for: binding)
        } catch {
            report.failedCount += 1
            report.failureReasons.append(error.localizedDescription)
            return report
        }

        // Step 1: Reconcile any interrupted transactions left by prior crashes.
        let reconciled = reconcileInterruptedTransactions(
            for: store,
            binding: binding,
            journal: journal
        )
        report.reconciledInterruptedCount += reconciled.reconciledCount
        report.cleanedStagingCount += reconciled.cleanedStagingCount
        report.failedCount += reconciled.failedCount
        report.failureReasons.append(contentsOf: reconciled.failureReasons)

        // Step 2: Compute eligible items and deliver each via the 6-state transaction using one snapshot.
        let snapshot = preloadedSnapshot ?? store.snapshot(preparing: false, digestingContent: false)
        let lifecycleStore = CaptureLifecycleStore(storeRootDirectory: store.rootDirectory)
        var lifecycleIndex: CaptureLifecycleStore.RecordIndex? = lifecycleStore.loadIndex()
        let plan = planDelivery(
            for: store,
            snapshot: snapshot,
            binding: binding,
            journal: journal,
            pendingItemIDs: pendingItemIDs.union(lifecycleIndex?.pendingMediaItemIDs ?? []),
            includePreActivationItems: includePreActivationItems
        )
        report.alreadyReplicatedCount += plan.skippedAlreadyReplicatedCount
        report.skippedCount += plan.skippedPreActivationCount + plan.skippedDatalessCount
            + plan.skippedIncompleteCount + plan.skippedNonPrimaryCount

        let itemsByID = Dictionary(snapshot.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        for itemID in plan.eligibleItemIDs {
            guard let item = itemsByID[itemID] else { continue }
            do {
                try deliverSingleItem(
                    item,
                    from: store,
                    storeID: storeID,
                    binding: binding,
                    journal: journal,
                    lifecycleIndex: &lifecycleIndex,
                    beforeStateTransition: beforeStateTransition
                )
                report.replicatedCount += 1
            } catch {
                report.failedCount += 1
                report.failureReasons.append("\(item.id.rawValue): \(error.localizedDescription)")
            }
        }
        return report
    }

    /// Performs live read-only primary-vs-replica drift verification (`M3a`).
    /// Compares every eligible primary item and committed replica ledger entry against the live
    /// files and SHA-256 hashes at the destination, without faulting cloud-evicted (`SF_DATALESS`)
    /// files, without mutating the destination, and with all destination I/O isolated on
    /// `RootIOExecutor.shared.perform(for: binding.bindingID)`.
    public static func verifyDrift(
        for store: ItemStore,
        binding: ReplicaBindingRecord,
        journal: ReplicaJournalStore,
        pendingItemIDs: Set<ItemID> = [],
        includePreActivationItems: Bool = false
    ) -> ReplicaDriftReport {
        verifyDrift(
            for: store,
            binding: binding,
            journal: journal,
            pendingItemIDs: pendingItemIDs,
            includePreActivationItems: includePreActivationItems,
            preloadedSnapshot: nil,
            preloadedLifecyclePendingIDs: nil
        )
    }

    private static func verifyDrift(
        for store: ItemStore,
        binding: ReplicaBindingRecord,
        journal: ReplicaJournalStore,
        pendingItemIDs: Set<ItemID>,
        includePreActivationItems: Bool,
        preloadedSnapshot: StoreSnapshot?,
        preloadedLifecyclePendingIDs: Set<ItemID>?
    ) -> ReplicaDriftReport {
        guard let storeID = store.identity, storeID == binding.storeID else {
            return ReplicaDriftReport(
                bindingID: binding.bindingID,
                reactionID: binding.reactionID,
                destinationDirectoryPath: binding.targetDirectory.nativePath,
                isDestinationReachable: false,
                isPaused: binding.isPaused,
                errorMessage: ReplicaDeliveryError.storeIdentityMissing.localizedDescription
            )
        }

        let activeTransactions: [ReplicaTransaction]
        let ledgerEntries: [ReplicaLedgerEntry]
        do {
            activeTransactions = try journal.activeTransactionsThrowing(for: storeID)
                .filter { $0.bindingID == binding.bindingID }
            ledgerEntries = try journal.ledgerEntriesThrowing(for: storeID, bindingID: binding.bindingID)
        } catch {
            return ReplicaDriftReport(
                bindingID: binding.bindingID,
                reactionID: binding.reactionID,
                destinationDirectoryPath: binding.targetDirectory.nativePath,
                isDestinationReachable: false,
                isPaused: binding.isPaused,
                errorMessage: error.localizedDescription
            )
        }

        let destinationCheck = probeDestinationReadOnly(for: binding)
        let snapshot = preloadedSnapshot ?? store.snapshot(preparing: false, digestingContent: false)
        let lifecyclePendingIDs = preloadedLifecyclePendingIDs
            ?? CaptureLifecycleStore(storeRootDirectory: store.rootDirectory).pendingMediaItemIDs()
        let combinedPendingIDs = pendingItemIDs.union(lifecyclePendingIDs)
        let ledgerByKey = Dictionary(
            ledgerEntries.map { ($0.sourceIdentityKey, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        if !destinationCheck.isReachable || destinationCheck.volumeMismatch {
            var offlineEntries: [ReplicaDriftEntry] = []
            for entry in ledgerEntries {
                offlineEntries.append(ReplicaDriftEntry(
                    sourceItemID: entry.sourceItemID,
                    sourceIdentityKey: entry.sourceIdentityKey,
                    destinationFileName: entry.destinationFileName,
                    status: .offline,
                    detail: destinationCheck.volumeMismatch
                        ? ReplicaDeliveryError.destinationVolumeReplaced.localizedDescription
                        : (destinationCheck.errorDetail ?? "Replica destination is offline."),
                    expectedSHA256: entry.verifiedRawSHA256
                ))
            }
            return ReplicaDriftReport(
                bindingID: binding.bindingID,
                reactionID: binding.reactionID,
                destinationDirectoryPath: binding.targetDirectory.nativePath,
                isDestinationReachable: destinationCheck.isReachable,
                volumeMismatch: destinationCheck.volumeMismatch,
                isPaused: binding.isPaused,
                activeTransactionCount: activeTransactions.count,
                entries: offlineEntries,
                errorMessage: destinationCheck.volumeMismatch
                    ? ReplicaDeliveryError.destinationVolumeReplaced.localizedDescription
                    : destinationCheck.errorDetail
            )
        }

        var verifiedCount = 0
        var missingCount = 0
        var changedCount = 0
        var pendingCount = 0
        var datalessCount = 0
        var entries: [ReplicaDriftEntry] = []
        var visitedLedgerKeys: Set<String> = []

        for item in snapshot.items where item.reactionIdentifier == binding.reactionID {
            guard let locator = ItemLocator(itemID: item.id), !locator.isMounted else { continue }
            let itemUUID = store.itemUUID(of: item)
            let identityKey = itemUUID?.uuidString ?? item.id.rawValue
            let existing = ledgerByKey[identityKey]
            if existing != nil { visitedLedgerKeys.insert(identityKey) }

            if snapshot.datalessItems.contains(item.id) {
                if existing != nil || includePreActivationItems || item.captureDate >= binding.activatedAt {
                    datalessCount += 1
                    entries.append(ReplicaDriftEntry(
                        sourceItemID: item.id,
                        sourceIdentityKey: identityKey,
                        destinationFileName: existing?.destinationFileName,
                        status: .dataless,
                        detail: "Primary item is cloud-evicted; skipped verification without downloading."
                    ))
                }
                continue
            }

            guard let entry = existing, entry.bindingGeneration == binding.generation else {
                if !includePreActivationItems && item.captureDate < binding.activatedAt && existing == nil {
                    continue
                }
                pendingCount += 1
                let detail: String
                if item.hasIncompleteMedia || combinedPendingIDs.contains(item.id) {
                    detail = "Waiting for pending media download before replicating."
                } else if existing != nil {
                    detail = "Replica configuration changed; item needs re-sync."
                } else {
                    detail = "Not yet replicated to destination."
                }
                entries.append(ReplicaDriftEntry(
                    sourceItemID: item.id,
                    sourceIdentityKey: identityKey,
                    destinationFileName: existing?.destinationFileName,
                    status: .pending,
                    detail: detail
                ))
                continue
            }

            // Hash primary item on primary lane (without cloud faulting).
            let primarySHA: String
            do {
                let sourceURL = try store.itemRepository.validatedFileURL(of: item)
                if store.itemRepository.isFileDataless(sourceURL) || FileAvailability.hasCloudPlaceholder(for: sourceURL) {
                    datalessCount += 1
                    entries.append(ReplicaDriftEntry(
                        sourceItemID: item.id,
                        sourceIdentityKey: identityKey,
                        destinationFileName: entry.destinationFileName,
                        status: .dataless,
                        detail: "Primary item is cloud-evicted; skipped verification without downloading."
                    ))
                    continue
                }
                primarySHA = try streamHashLocal(at: sourceURL, bindingID: nil).rawSHA256
            } catch {
                changedCount += 1
                entries.append(ReplicaDriftEntry(
                    sourceItemID: item.id,
                    sourceIdentityKey: identityKey,
                    destinationFileName: entry.destinationFileName,
                    status: .changed,
                    detail: "Primary item could not be hashed: \(error.localizedDescription)",
                    expectedSHA256: entry.verifiedRawSHA256
                ))
                continue
            }

            let probe = verifyDestinationFile(
                for: binding,
                destinationFileName: entry.destinationFileName,
                companionFileName: entry.companionFileName,
                expectedSHA256: primarySHA
            )
            switch probe {
            case .verified:
                verifiedCount += 1
                entries.append(ReplicaDriftEntry(
                    sourceItemID: item.id,
                    sourceIdentityKey: identityKey,
                    destinationFileName: entry.destinationFileName,
                    status: .verified,
                    expectedSHA256: primarySHA,
                    actualDestinationSHA256: primarySHA
                ))
            case .dataless:
                datalessCount += 1
                entries.append(ReplicaDriftEntry(
                    sourceItemID: item.id,
                    sourceIdentityKey: identityKey,
                    destinationFileName: entry.destinationFileName,
                    status: .dataless,
                    detail: "Replica copy is cloud-evicted; skipped verification without downloading.",
                    expectedSHA256: primarySHA
                ))
            case .missing:
                missingCount += 1
                entries.append(ReplicaDriftEntry(
                    sourceItemID: item.id,
                    sourceIdentityKey: identityKey,
                    destinationFileName: entry.destinationFileName,
                    status: .missing,
                    detail: "Replica copy '\(entry.destinationFileName)' is missing at destination.",
                    expectedSHA256: primarySHA
                ))
            case .companionMissing(let actualSHA):
                changedCount += 1
                entries.append(ReplicaDriftEntry(
                    sourceItemID: item.id,
                    sourceIdentityKey: identityKey,
                    destinationFileName: entry.destinationFileName,
                    status: .changed,
                    detail: "Portable .ulb.json companion is missing at destination.",
                    expectedSHA256: primarySHA,
                    actualDestinationSHA256: actualSHA,
                    companionMissing: true
                ))
            case .hashMismatch(let actualSHA, let reason):
                changedCount += 1
                let detail: String
                if let reason {
                    detail = reason
                } else if primarySHA != entry.verifiedRawSHA256 {
                    detail = "Primary item changed since last replica sync."
                } else {
                    detail = "Replica copy '\(entry.destinationFileName)' hash differs from primary."
                }
                entries.append(ReplicaDriftEntry(
                    sourceItemID: item.id,
                    sourceIdentityKey: identityKey,
                    destinationFileName: entry.destinationFileName,
                    status: .changed,
                    detail: detail,
                    expectedSHA256: primarySHA,
                    actualDestinationSHA256: actualSHA
                ))
            }
        }

        // Also verify retired-primary (M3b) ledger entries against their committed SHA-256.
        for entry in ledgerEntries where entry.primaryRetired && !visitedLedgerKeys.contains(entry.sourceIdentityKey) {
            let probe = verifyDestinationFile(
                for: binding,
                destinationFileName: entry.destinationFileName,
                companionFileName: entry.companionFileName,
                expectedSHA256: entry.verifiedRawSHA256
            )
            switch probe {
            case .verified:
                verifiedCount += 1
                entries.append(ReplicaDriftEntry(
                    sourceItemID: entry.sourceItemID,
                    sourceIdentityKey: entry.sourceIdentityKey,
                    destinationFileName: entry.destinationFileName,
                    status: .verified,
                    expectedSHA256: entry.verifiedRawSHA256,
                    actualDestinationSHA256: entry.verifiedRawSHA256
                ))
            case .dataless:
                datalessCount += 1
                entries.append(ReplicaDriftEntry(
                    sourceItemID: entry.sourceItemID,
                    sourceIdentityKey: entry.sourceIdentityKey,
                    destinationFileName: entry.destinationFileName,
                    status: .dataless,
                    detail: "Migrated replica copy is cloud-evicted; skipped verification without downloading.",
                    expectedSHA256: entry.verifiedRawSHA256
                ))
            case .missing:
                missingCount += 1
                entries.append(ReplicaDriftEntry(
                    sourceItemID: entry.sourceItemID,
                    sourceIdentityKey: entry.sourceIdentityKey,
                    destinationFileName: entry.destinationFileName,
                    status: .missing,
                    detail: "Migrated replica copy '\(entry.destinationFileName)' is missing at destination.",
                    expectedSHA256: entry.verifiedRawSHA256
                ))
            case .companionMissing(let actualSHA):
                changedCount += 1
                entries.append(ReplicaDriftEntry(
                    sourceItemID: entry.sourceItemID,
                    sourceIdentityKey: entry.sourceIdentityKey,
                    destinationFileName: entry.destinationFileName,
                    status: .changed,
                    detail: "Portable .ulb.json companion is missing for migrated copy.",
                    expectedSHA256: entry.verifiedRawSHA256,
                    actualDestinationSHA256: actualSHA,
                    companionMissing: true
                ))
            case .hashMismatch(let actualSHA, let reason):
                changedCount += 1
                entries.append(ReplicaDriftEntry(
                    sourceItemID: entry.sourceItemID,
                    sourceIdentityKey: entry.sourceIdentityKey,
                    destinationFileName: entry.destinationFileName,
                    status: .changed,
                    detail: reason ?? "Migrated replica copy '\(entry.destinationFileName)' hash differs from committed SHA-256.",
                    expectedSHA256: entry.verifiedRawSHA256,
                    actualDestinationSHA256: actualSHA
                ))
            }
        }

        return ReplicaDriftReport(
            bindingID: binding.bindingID,
            reactionID: binding.reactionID,
            destinationDirectoryPath: binding.targetDirectory.nativePath,
            isDestinationReachable: true,
            volumeMismatch: false,
            isPaused: binding.isPaused,
            verifiedCount: verifiedCount,
            missingCount: missingCount,
            changedCount: changedCount,
            pendingCount: pendingCount,
            datalessCount: datalessCount,
            activeTransactionCount: activeTransactions.count,
            entries: entries,
            errorMessage: nil
        )
    }

    /// Guided non-destructive repair for a replica binding (`M3a`).
    /// - Reconciles interrupted transactions.
    /// - Re-delivers missing or pending items via crash-safe atomic no-replace placement.
    /// - Regenerates missing `.ulb.json` companions without replacing existing files.
    /// - For drifted/changed copies, NEVER overwrites or deletes the existing destination file:
    ///   delivers a fresh SHA-256-verified copy alongside it via no-replace naming and reports
    ///   the preserved drifted filename in `preservedDriftedFiles`.
    public static func repair(
        for store: ItemStore,
        binding: ReplicaBindingRecord,
        journal: ReplicaJournalStore,
        pendingItemIDs: Set<ItemID> = [],
        includePreActivationItems: Bool = false,
        dryRun: Bool = false
    ) -> ReplicaRepairReport {
        do {
            return try journal.withDeliveryLock(for: binding.bindingID) {
                repairLocked(
                    for: store,
                    binding: binding,
                    journal: journal,
                    pendingItemIDs: pendingItemIDs,
                    includePreActivationItems: includePreActivationItems,
                    dryRun: dryRun
                )
            }
        } catch {
            return ReplicaRepairReport(
                bindingID: binding.bindingID,
                destinationDirectoryPath: binding.targetDirectory.nativePath,
                dryRun: dryRun,
                failedCount: 1,
                failureReasons: [error.localizedDescription]
            )
        }
    }

    private static func repairLocked(
        for store: ItemStore,
        binding: ReplicaBindingRecord,
        journal: ReplicaJournalStore,
        pendingItemIDs: Set<ItemID>,
        includePreActivationItems: Bool,
        dryRun: Bool
    ) -> ReplicaRepairReport {
        var report = ReplicaRepairReport(
            bindingID: binding.bindingID,
            destinationDirectoryPath: binding.targetDirectory.nativePath,
            dryRun: dryRun
        )
        guard !binding.isPaused else { return report }
        guard let storeID = store.identity, storeID == binding.storeID else {
            report.failedCount = 1
            report.failureReasons.append(ReplicaDeliveryError.storeIdentityMissing.localizedDescription)
            return report
        }

        let snapshot = store.snapshot(preparing: false, digestingContent: false)
        var lifecycleIndex: CaptureLifecycleStore.RecordIndex? = CaptureLifecycleStore(storeRootDirectory: store.rootDirectory).loadIndex()
        let lifecyclePendingIDs = lifecycleIndex?.pendingMediaItemIDs ?? []
        let drift = verifyDrift(
            for: store,
            binding: binding,
            journal: journal,
            pendingItemIDs: pendingItemIDs,
            includePreActivationItems: includePreActivationItems,
            preloadedSnapshot: snapshot,
            preloadedLifecyclePendingIDs: lifecyclePendingIDs
        )
        if let errorMessage = drift.errorMessage {
            report.failedCount = 1
            report.failureReasons.append(errorMessage)
            return report
        }
        guard drift.isDestinationReachable && !drift.volumeMismatch else {
            report.failedCount = 1
            report.failureReasons.append(
                drift.volumeMismatch
                    ? ReplicaDeliveryError.destinationVolumeReplaced.localizedDescription
                    : "Replica destination is offline."
            )
            return report
        }

        if !dryRun {
            do {
                try preflightDestination(for: binding)
            } catch {
                report.failedCount = 1
                report.failureReasons.append(error.localizedDescription)
                return report
            }
            let reconciled = reconcileInterruptedTransactions(for: store, binding: binding, journal: journal)
            report.reconciledInterruptedCount = reconciled.reconciledCount
            report.failedCount += reconciled.failedCount
            report.failureReasons.append(contentsOf: reconciled.failureReasons)
        } else {
            report.reconciledInterruptedCount = drift.activeTransactionCount
        }

        let itemsByID = Dictionary(snapshot.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let combinedPendingIDs = pendingItemIDs.union(lifecyclePendingIDs)
        let ledgerByKey = Dictionary(
            ((try? journal.ledgerEntriesThrowing(for: storeID, bindingID: binding.bindingID)) ?? [])
                .map { ($0.sourceIdentityKey, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        for entry in drift.entries {
            switch entry.status {
            case .verified:
                continue
            case .dataless:
                report.skippedDatalessCount += 1
            case .offline:
                report.failedCount += 1
                report.failureReasons.append(entry.detail ?? "Replica destination is offline.")
            case .pending:
                guard let item = itemsByID[entry.sourceItemID] else { continue }
                if item.hasIncompleteMedia || combinedPendingIDs.contains(item.id) {
                    report.skippedIncompleteCount += 1
                    continue
                }
                if dryRun {
                    report.deliveredPendingCount += 1
                } else {
                    do {
                        _ = try deliverSingleItem(
                            item,
                            from: store,
                            storeID: storeID,
                            binding: binding,
                            journal: journal,
                            lifecycleIndex: &lifecycleIndex
                        )
                        report.deliveredPendingCount += 1
                    } catch {
                        report.failedCount += 1
                        report.failureReasons.append("\(item.id.rawValue): \(error.localizedDescription)")
                    }
                }
            case .missing:
                guard let item = itemsByID[entry.sourceItemID] else {
                    report.failedCount += 1
                    report.failureReasons.append("Primary copy for '\(entry.sourceItemID.rawValue)' is unavailable; cannot recreate missing replica.")
                    continue
                }
                if item.hasIncompleteMedia || combinedPendingIDs.contains(item.id) {
                    report.skippedIncompleteCount += 1
                    continue
                }
                if dryRun {
                    report.repairedMissingCount += 1
                } else {
                    do {
                        _ = try deliverSingleItem(
                            item,
                            from: store,
                            storeID: storeID,
                            binding: binding,
                            journal: journal,
                            lifecycleIndex: &lifecycleIndex
                        )
                        report.repairedMissingCount += 1
                    } catch {
                        report.failedCount += 1
                        report.failureReasons.append("\(item.id.rawValue): \(error.localizedDescription)")
                    }
                }
            case .changed:
                guard let item = itemsByID[entry.sourceItemID] else {
                    report.failedCount += 1
                    report.failureReasons.append("Primary copy for '\(entry.sourceItemID.rawValue)' is unavailable; cannot repair drifted replica.")
                    continue
                }
                if item.hasIncompleteMedia || combinedPendingIDs.contains(item.id) {
                    report.skippedIncompleteCount += 1
                    continue
                }
                if entry.companionMissing,
                   let destinationFileName = entry.destinationFileName,
                   let existingLedger = ledgerByKey[entry.sourceIdentityKey]
                {
                    if dryRun {
                        report.repairedCompanionCount += 1
                    } else {
                        do {
                            try repairMissingCompanion(
                                for: item,
                                in: store,
                                binding: binding,
                                existingLedger: existingLedger,
                                destinationFileName: destinationFileName,
                                journal: journal
                            )
                            report.repairedCompanionCount += 1
                        } catch {
                            report.failedCount += 1
                            report.failureReasons.append("\(item.id.rawValue): \(error.localizedDescription)")
                        }
                    }
                } else {
                    if let driftedName = entry.destinationFileName {
                        report.preservedDriftedFiles.append(driftedName)
                    }
                    if dryRun {
                        report.repairedChangedCount += 1
                    } else {
                        do {
                            _ = try deliverSingleItem(
                                item,
                                from: store,
                                storeID: storeID,
                                binding: binding,
                                journal: journal,
                                lifecycleIndex: &lifecycleIndex
                            )
                            report.repairedChangedCount += 1
                        } catch {
                            report.failedCount += 1
                            report.failureReasons.append("\(item.id.rawValue): \(error.localizedDescription)")
                        }
                    }
                }
            }
        }
        return report
    }

    private enum DestinationFileProbe {
        case verified
        case dataless
        case missing
        case companionMissing(actualSHA256: String)
        case hashMismatch(actualSHA256: String?, reason: String?)
    }

    private struct DestinationReadOnlyProbe {
        let isReachable: Bool
        let volumeMismatch: Bool
        let errorDetail: String?
    }

    private static func probeDestinationReadOnly(for binding: ReplicaBindingRecord) -> DestinationReadOnlyProbe {
        do {
            return try RootIOExecutor.shared.perform(for: binding.bindingID) {
                do {
                    try VerifiedPath.ensureDirectory(binding.destinationRootDirectory, create: false)
                } catch {
                    return DestinationReadOnlyProbe(
                        isReachable: false,
                        volumeMismatch: false,
                        errorDetail: "Replica destination is offline: \(error.localizedDescription)"
                    )
                }
                if let expectedVolume = binding.volumeIdentity,
                   let currentVolume = PhysicalVolumeIdentity.of(binding.destinationRootDirectory),
                   currentVolume != expectedVolume
                {
                    return DestinationReadOnlyProbe(
                        isReachable: true,
                        volumeMismatch: true,
                        errorDetail: ReplicaDeliveryError.destinationVolumeReplaced.localizedDescription
                    )
                }
                return DestinationReadOnlyProbe(isReachable: true, volumeMismatch: false, errorDetail: nil)
            }
        } catch {
            return DestinationReadOnlyProbe(
                isReachable: false,
                volumeMismatch: false,
                errorDetail: error.localizedDescription
            )
        }
    }

    private static func verifyDestinationFile(
        for binding: ReplicaBindingRecord,
        destinationFileName: String,
        companionFileName: String?,
        expectedSHA256: String
    ) -> DestinationFileProbe {
        let destURL = binding.targetDirectory.appending(path: destinationFileName, directoryHint: .notDirectory)
        do {
            return try RootIOExecutor.shared.perform(for: binding.bindingID) {
                if FileAvailability.isDataless(destURL) || FileAvailability.hasCloudPlaceholder(for: destURL) {
                    return .dataless
                }
                guard let stat = SnapshotEntryCache.FileStat.of(destURL) else {
                    return .missing
                }
                if stat.hasDatalessFlag {
                    return .dataless
                }
                if stat.isDirectory {
                    return .hashMismatch(actualSHA256: nil, reason: "Destination path '\(destinationFileName)' is now a directory.")
                }
                let (_, destSHA) = try Self.streamHashCurrentThread(at: destURL)
                guard destSHA == expectedSHA256 else {
                    return .hashMismatch(actualSHA256: destSHA, reason: nil)
                }
                if binding.metadataMode.writesCompanion {
                    let expectedComp = companionFileName ?? PortableCompanion.companionFileName(for: destinationFileName)
                    let compURL = binding.targetDirectory.appending(path: expectedComp, directoryHint: .notDirectory)
                    if !FileManager.default.fileExists(atPath: compURL.nativePath)
                        && !FileAvailability.hasCloudPlaceholder(for: compURL)
                    {
                        return .companionMissing(actualSHA256: destSHA)
                    }
                }
                return .verified
            }
        } catch where VerifiedPath.isMissingFileError(error) {
            return .missing
        } catch {
            return .hashMismatch(actualSHA256: nil, reason: "Replica copy unreadable: \(error.localizedDescription)")
        }
    }

    private static func repairMissingCompanion(
        for item: Item,
        in store: ItemStore,
        binding: ReplicaBindingRecord,
        existingLedger: ReplicaLedgerEntry,
        destinationFileName: String,
        journal: ReplicaJournalStore
    ) throws {
        let sourceURL = try store.itemRepository.validatedFileURL(of: item)
        let sourceRecord = StoreCodec.readRecord(of: sourceURL) ?? ImageMetadata.readRecord(of: sourceURL)
        let itemUUID = existingLedger.sourceItemUUID ?? store.ensureItemUUID(for: item)
        let logicalSHA256: String
        if ItemKind(of: item) == .images,
           let logical = try? ContentDigest.ofFile(sourceURL, isPicture: true)
        {
            logicalSHA256 = logical.description
        } else {
            logicalSHA256 = existingLedger.verifiedRawSHA256
        }
        let companion = PortableCompanion(
            itemUUID: itemUUID,
            captureDateMs: sourceRecord?.captureDate ?? item.captureDate.unixMilliseconds,
            provenance: sourceRecord?.provenance ?? item.provenance,
            linkURL: {
                if case .link(let url) = item.payload { return url }
                return sourceRecord?.linkURL
            }(),
            mediaKind: ItemKind(of: item).name,
            associatedFileName: destinationFileName,
            rawSHA256: existingLedger.verifiedRawSHA256,
            logicalContentSHA256: logicalSHA256
        )
        let compName = PortableCompanion.companionFileName(for: destinationFileName)
        let destinationDir = binding.targetDirectory
        let compTargetURL = destinationDir.appending(path: compName, directoryHint: .notDirectory)
        let stagingURL = destinationDir.appending(
            path: "\(stagingPrefix)\(UUID().uuidString.lowercased())-companion",
            directoryHint: .notDirectory
        )
        let compData = try StoreCodec.prettyExportEncoder.encode(companion)
        let isUbiquitous = FileAvailability.isUbiquitous(destinationDir)
        try RootIOExecutor.shared.perform(for: binding.bindingID) {
            defer { try? FileManager.default.removeItem(at: stagingURL) }
            try VerifiedPath.write(compData, to: stagingURL)
            try Self.renameCoordinatedWithoutReplacing(stagingURL, to: compTargetURL, coordinate: isUbiquitous)
        }
        var updatedLedger = existingLedger
        updatedLedger.companionFileName = compName
        try journal.upsertLedgerEntry(updatedLedger)
    }
    /// - `.prepared`: removes orphaned `.ulb-replica-tmp-*` staging files and drops transaction cleanly.
    /// - `.staged`: checks whether the pre-journaled target destination already landed on disk with
    ///   matching raw SHA-256 (closing the crash window between rename and `.published` persistence);
    ///   if so, commits the ledger entry without creating duplicates; otherwise cleans staging and drops tx.
    /// - `.published` / `.sourceRetained`: verifies the published destination file's raw SHA-256 matches
    ///   `sourceRawSHA256` (retaining the transaction unresolved on transient I/O errors), commits the
    ///   ledger entry, removes any leftover staging artifacts, and marks `.reconciled`.
    /// - `.committed`: cleans up any leftover staging artifacts and finalizes `.reconciled`.
    public static func reconcileInterruptedTransactions(
        for store: ItemStore,
        binding: ReplicaBindingRecord,
        journal: ReplicaJournalStore
    ) -> (reconciledCount: Int, cleanedStagingCount: Int, failedCount: Int, failureReasons: [String]) {
        guard let storeID = store.identity else { return (0, 0, 0, []) }
        let pending: [ReplicaTransaction]
        do {
            pending = try journal.activeTransactionsThrowing(for: storeID).filter { $0.bindingID == binding.bindingID }
        } catch {
            return (0, 0, 1, [error.localizedDescription])
        }
        var reconciledCount = 0
        var cleanedStagingCount = 0
        var failedCount = 0
        var failureReasons: [String] = []
        var lifecycleIndex: CaptureLifecycleStore.RecordIndex? = pending.isEmpty
            ? nil
            : CaptureLifecycleStore(storeRootDirectory: store.rootDirectory).loadIndex()

        for tx in pending {
            do {
                switch tx.state {
                case .prepared:
                    cleanedStagingCount += removeStagingArtifacts(of: tx, bindingID: binding.bindingID)
                    try journal.markReconciledAndRemoveTransaction(operationID: tx.operationID)
                    reconciledCount += 1

                case .staged:
                    // Check whether payload rename succeeded just before a crash prior to `.published` write.
                    let candidateName = tx.publishedFileName ?? tx.targetFileName
                    let candidateURL = tx.destinationDirectory.appending(path: candidateName, directoryHint: .notDirectory)
                    let landedMatch: (byteLength: Int64, rawSHA256: String)?
                    do {
                        let hashed = try streamHashLocal(at: candidateURL, bindingID: binding.bindingID)
                        landedMatch = (hashed.byteLength == tx.sourceByteLength && hashed.rawSHA256 == tx.sourceRawSHA256)
                            ? hashed
                            : nil
                    } catch where VerifiedPath.isMissingFileError(error) {
                        landedMatch = nil
                    } catch {
                        // Transient read/mount failure: retain transaction unresolved rather than dropping it.
                        failedCount += 1
                        failureReasons.append("Reconcile \(tx.operationID.uuidString): \(error.localizedDescription)")
                        continue
                    }

                    if let (bytes, hash) = landedMatch {
                        var companionName = tx.publishedCompanionFileName
                        if binding.metadataMode.writesCompanion, companionName == nil,
                           let companionStagingURL = tx.companionStagingURL,
                           FileManager.default.fileExists(atPath: companionStagingURL.nativePath)
                        {
                            let expectedCompName = PortableCompanion.companionFileName(for: candidateName)
                            let compTargetURL = tx.destinationDirectory.appending(path: expectedCompName, directoryHint: .notDirectory)
                            if !FileManager.default.fileExists(atPath: compTargetURL.nativePath) {
                                let isUbiquitous = FileAvailability.isUbiquitous(tx.destinationDirectory)
                                try? RootIOExecutor.shared.perform(for: binding.bindingID) {
                                    try Self.renameCoordinatedWithoutReplacing(companionStagingURL, to: compTargetURL, coordinate: isUbiquitous)
                                }
                            }
                            if FileManager.default.fileExists(atPath: compTargetURL.nativePath) {
                                companionName = expectedCompName
                            }
                        }
                        let identityKey = tx.sourceItemUUID?.uuidString ?? tx.sourceItemID.rawValue
                        let entry = ReplicaLedgerEntry(
                            storeID: tx.storeID,
                            bindingID: tx.bindingID,
                            bindingGeneration: tx.bindingGeneration,
                            reactionID: tx.reactionID,
                            sourceIdentityKey: identityKey,
                            sourceItemID: tx.sourceItemID,
                            sourceItemUUID: tx.sourceItemUUID,
                            destinationFileName: candidateName,
                            companionFileName: companionName,
                            verifiedRawSHA256: hash,
                            byteLength: bytes,
                            destinationFileVersion: PhysicalFileVersion.of(candidateURL),
                            replicatedAt: Date(),
                            primaryRetired: false
                        )
                        try journal.commitLedgerAndFinalize(entry: entry, operationID: tx.operationID)
                        Self.recordLifecycleReplicated(
                            store: store,
                            binding: binding,
                            itemID: tx.sourceItemID,
                            itemUUID: tx.sourceItemUUID,
                            reactionID: tx.reactionID,
                            destinationFileName: candidateName,
                            verifiedRawSHA256: hash,
                            lifecycleIndex: &lifecycleIndex
                        )
                    }
                    cleanedStagingCount += removeStagingArtifacts(of: tx, bindingID: binding.bindingID)
                    try journal.markReconciledAndRemoveTransaction(operationID: tx.operationID)
                    reconciledCount += 1

                case .published, .sourceRetained:
                    cleanedStagingCount += removeStagingArtifacts(of: tx, bindingID: binding.bindingID)
                    if let publishedName = tx.publishedFileName,
                       let publishedURL = tx.publishedURL
                    {
                        let verifiedHash: (byteLength: Int64, rawSHA256: String)?
                        do {
                            let hashed = try streamHashLocal(at: publishedURL, bindingID: binding.bindingID)
                            verifiedHash = (hashed.byteLength == tx.sourceByteLength && hashed.rawSHA256 == tx.sourceRawSHA256)
                                ? hashed
                                : nil
                        } catch where VerifiedPath.isMissingFileError(error) {
                            verifiedHash = nil
                        } catch {
                            // Preserve unresolved transaction when destination is transiently unreadable.
                            failedCount += 1
                            failureReasons.append("Reconcile \(tx.operationID.uuidString): \(error.localizedDescription)")
                            continue
                        }
                        if let (bytes, hash) = verifiedHash {
                            let identityKey = tx.sourceItemUUID?.uuidString ?? tx.sourceItemID.rawValue
                            let entry = ReplicaLedgerEntry(
                                storeID: tx.storeID,
                                bindingID: tx.bindingID,
                                bindingGeneration: tx.bindingGeneration,
                                reactionID: tx.reactionID,
                                sourceIdentityKey: identityKey,
                                sourceItemID: tx.sourceItemID,
                                sourceItemUUID: tx.sourceItemUUID,
                                destinationFileName: publishedName,
                                companionFileName: tx.publishedCompanionFileName,
                                verifiedRawSHA256: hash,
                                byteLength: bytes,
                                destinationFileVersion: PhysicalFileVersion.of(publishedURL),
                                replicatedAt: Date(),
                                primaryRetired: false
                            )
                            try journal.commitLedgerAndFinalize(entry: entry, operationID: tx.operationID)
                            Self.recordLifecycleReplicated(
                                store: store,
                                binding: binding,
                                itemID: tx.sourceItemID,
                                itemUUID: tx.sourceItemUUID,
                                reactionID: tx.reactionID,
                                destinationFileName: publishedName,
                                verifiedRawSHA256: hash,
                                lifecycleIndex: &lifecycleIndex
                            )
                        }
                    }
                    try journal.markReconciledAndRemoveTransaction(operationID: tx.operationID)
                    reconciledCount += 1

                case .committed, .reconciled:
                    cleanedStagingCount += removeStagingArtifacts(of: tx, bindingID: binding.bindingID)
                    try journal.markReconciledAndRemoveTransaction(operationID: tx.operationID)
                    reconciledCount += 1
                }
            } catch {
                failedCount += 1
                failureReasons.append("Reconcile \(tx.operationID.uuidString): \(error.localizedDescription)")
            }
        }
        return (reconciledCount, cleanedStagingCount, failedCount, failureReasons)
    }

    // MARK: - 6-State Single-Item Transaction

    @discardableResult
    public static func deliverSingleItem(
        _ item: Item,
        from store: ItemStore,
        storeID: StoreID,
        binding: ReplicaBindingRecord,
        journal: ReplicaJournalStore,
        beforeStateTransition: (@Sendable (ReplicaTransactionState) throws -> Void)? = nil
    ) throws -> ReplicaLedgerEntry {
        var lifecycleIndex: CaptureLifecycleStore.RecordIndex? = nil
        return try deliverSingleItem(
            item,
            from: store,
            storeID: storeID,
            binding: binding,
            journal: journal,
            lifecycleIndex: &lifecycleIndex,
            beforeStateTransition: beforeStateTransition
        )
    }

    @discardableResult
    private static func deliverSingleItem(
        _ item: Item,
        from store: ItemStore,
        storeID: StoreID,
        binding: ReplicaBindingRecord,
        journal: ReplicaJournalStore,
        lifecycleIndex: inout CaptureLifecycleStore.RecordIndex?,
        beforeStateTransition: (@Sendable (ReplicaTransactionState) throws -> Void)? = nil
    ) throws -> ReplicaLedgerEntry {
        // 0. Read source file cleanly on primary lane (zero lock held during foreign I/O!).
        let sourceURL = try store.itemRepository.validatedFileURL(of: item)
        guard !store.itemRepository.isFileDataless(sourceURL),
              !FileAvailability.hasCloudPlaceholder(for: sourceURL)
        else {
            throw ReplicaDeliveryError.sourceDataless(item.id)
        }
        guard let sourceBefore = SnapshotEntryCache.FileStat.of(sourceURL),
              !sourceBefore.isDirectory, !sourceBefore.hasDatalessFlag
        else {
            throw ReplicaDeliveryError.sourceDataless(item.id)
        }
        let (sourceBytes, sourceSHA256) = try streamHashLocal(at: sourceURL, bindingID: nil)
        guard let sourceAfter = SnapshotEntryCache.FileStat.of(sourceURL),
              sourceBefore.fingerprint.matchesContentIdentity(of: sourceAfter.fingerprint),
              sourceBytes == sourceAfter.fingerprint.fileSize
        else {
            throw ReplicaDeliveryError.sourceChangedDuringRead(item.id)
        }

        let itemUUID = store.ensureItemUUID(for: item)
        let sourceIdentityKey = itemUUID?.uuidString ?? item.id.rawValue
        let sourceRecord = StoreCodec.readRecord(of: sourceURL) ?? ImageMetadata.readRecord(of: sourceURL)

        let opID = UUID()
        let destinationDir = binding.targetDirectory
        let rawName = sourceURL.lastPathComponent
        let nsName = rawName as NSString
        let targetFileName: String
        if binding.metadataMode.writesCompanion {
            targetFileName = PortableCompanion.budgetedFileName(
                stem: nsName.deletingPathExtension,
                fileExtension: nsName.pathExtension
            )
        } else {
            targetFileName = PortableFileName.name(
                stem: nsName.deletingPathExtension,
                fileExtension: nsName.pathExtension
            )
        }
        let stagingFileName = "\(stagingPrefix)\(opID.uuidString.lowercased())"
        let companionStagingName = binding.metadataMode.writesCompanion
            ? "\(stagingPrefix)\(opID.uuidString.lowercased())-companion"
            : nil

        // STATE 1: PREPARED
        try beforeStateTransition?(.prepared)
        var tx = ReplicaTransaction(
            operationID: opID,
            storeID: storeID,
            bindingID: binding.bindingID,
            bindingGeneration: binding.generation,
            reactionID: binding.reactionID,
            sourceItemID: item.id,
            sourceItemUUID: itemUUID,
            sourceCaptureDateMs: item.captureDate.unixMilliseconds,
            sourceByteLength: sourceBytes,
            sourceRawSHA256: sourceSHA256,
            destinationDirectoryPath: destinationDir.nativePath,
            targetFileName: targetFileName,
            publishedFileName: nil,
            stagingFileName: stagingFileName,
            companionStagingFileName: companionStagingName,
            publishedCompanionFileName: nil,
            state: .prepared,
            createdAt: Date(),
            updatedAt: Date(),
            lastError: nil
        )
        try journal.upsertTransaction(tx)

        // STATE 2: STAGED (isolated per-binding I/O lane, O_NOFOLLOW, fsync, raw-SHA-256 re-verification)
        try beforeStateTransition?(.staged)
        let logicalSHA256: String
        if ItemKind(of: item) == .images,
           let logical = try? ContentDigest.ofFile(sourceURL, isPicture: true)
        {
            logicalSHA256 = logical.description
        } else {
            logicalSHA256 = sourceSHA256
        }

        let stagedURL = tx.stagingURL
        let rawRecordXattrData = binding.metadataMode.writesXattr
            ? ExtendedAttribute.value(StoreCodec.recordAttributeName, of: sourceURL)
            : nil

        try RootIOExecutor.shared.perform(for: binding.bindingID) {
            try VerifiedPath.ensureDirectory(destinationDir, create: true)
            try Self.streamCopyRegularFile(from: sourceURL, to: stagedURL)
            if let xattrData = rawRecordXattrData {
                try? ExtendedAttribute.set(StoreCodec.recordAttributeName, to: xattrData, on: stagedURL)
            }
            let (stagedBytes, stagedSHA256) = try Self.streamHashCurrentThread(at: stagedURL)
            guard stagedBytes == sourceBytes, stagedSHA256 == sourceSHA256 else {
                try? FileManager.default.removeItem(at: stagedURL)
                throw ReplicaDeliveryError.stagedVerificationFailed(item.id)
            }
        }
        tx.state = .staged
        tx.updatedAt = Date()
        try journal.upsertTransaction(tx)

        // STATE 3: PUBLISHED (journal candidate destination BEFORE atomic no-replace rename so
        // crashes immediately after rename reconcile without duplicating files!)
        try beforeStateTransition?(.published)
        let isUbiquitous = FileAvailability.isUbiquitous(destinationDir)
        let publishedName = try Self.publishAtomicallyNoReplaceJournaling(
            stagedURL: stagedURL,
            in: destinationDir,
            preferredName: targetFileName,
            reserveCompanionBudget: binding.metadataMode.writesCompanion,
            expectedRawSHA256: sourceSHA256,
            coordinate: isUbiquitous,
            bindingID: binding.bindingID,
            journalCandidate: { candidateName in
                tx.publishedFileName = candidateName
                tx.updatedAt = Date()
                try journal.upsertTransaction(tx)
            }
        )
        tx.publishedFileName = publishedName
        tx.state = .published
        tx.updatedAt = Date()
        try journal.upsertTransaction(tx)

        // Publish portable `.ulb.json` companion if requested by metadataMode.
        var publishedCompanionName: String?
        if binding.metadataMode.writesCompanion, let companionStagingURL = tx.companionStagingURL {
            let companion = PortableCompanion(
                itemUUID: itemUUID,
                captureDateMs: sourceRecord?.captureDate ?? item.captureDate.unixMilliseconds,
                provenance: sourceRecord?.provenance ?? item.provenance,
                linkURL: {
                    if case .link(let url) = item.payload { return url }
                    return sourceRecord?.linkURL
                }(),
                mediaKind: ItemKind(of: item).name,
                associatedFileName: publishedName,
                rawSHA256: sourceSHA256,
                logicalContentSHA256: logicalSHA256
            )
            let compName = PortableCompanion.companionFileName(for: publishedName)
            let compTargetURL = destinationDir.appending(path: compName, directoryHint: .notDirectory)
            let compData = try StoreCodec.prettyExportEncoder.encode(companion)
            try RootIOExecutor.shared.perform(for: binding.bindingID) {
                if FileManager.default.fileExists(atPath: compTargetURL.nativePath),
                   Self.existingCompanionMatches(at: compTargetURL, associatedFileName: publishedName, rawSHA256: sourceSHA256)
                {
                    try? FileManager.default.removeItem(at: companionStagingURL)
                    return
                }
                defer { try? FileManager.default.removeItem(at: companionStagingURL) }
                try VerifiedPath.write(compData, to: companionStagingURL)
                do {
                    try Self.renameCoordinatedWithoutReplacing(
                        companionStagingURL,
                        to: compTargetURL,
                        coordinate: isUbiquitous
                    )
                } catch let posix as POSIXError where posix.code == .EEXIST
                    && Self.existingCompanionMatches(at: compTargetURL, associatedFileName: publishedName, rawSHA256: sourceSHA256)
                {
                    // Existing companion already matches this exact payload and SHA-256.
                }
            }
            publishedCompanionName = compName
            tx.publishedCompanionFileName = compName
            tx.updatedAt = Date()
            try journal.upsertTransaction(tx)
        }

        // STATE 4: SOURCE RETAINED (verify canonical primary copy remains intact)
        try beforeStateTransition?(.sourceRetained)
        guard let retainedStat = SnapshotEntryCache.FileStat.of(sourceURL),
              sourceBefore.fingerprint.matchesContentIdentity(of: retainedStat.fingerprint)
        else {
            throw ReplicaDeliveryError.sourceChangedDuringRead(item.id)
        }
        let publishedURL = destinationDir.appending(path: publishedName, directoryHint: .notDirectory)
        let destVersion = PhysicalFileVersion.of(publishedURL)
        tx.state = .sourceRetained
        tx.updatedAt = Date()
        try journal.upsertTransaction(tx)

        // STATE 5: COMMITTED (persist durable ledger entry so future runs are idempotent)
        try beforeStateTransition?(.committed)
        let ledgerEntry = ReplicaLedgerEntry(
            storeID: storeID,
            bindingID: binding.bindingID,
            bindingGeneration: binding.generation,
            reactionID: binding.reactionID,
            sourceIdentityKey: sourceIdentityKey,
            sourceItemID: item.id,
            sourceItemUUID: itemUUID,
            destinationFileName: publishedName,
            companionFileName: publishedCompanionName,
            verifiedRawSHA256: sourceSHA256,
            byteLength: sourceBytes,
            destinationFileVersion: destVersion,
            replicatedAt: Date(),
            primaryRetired: false
        )
        try journal.commitLedgerAndFinalize(entry: ledgerEntry, operationID: opID)
        Self.recordLifecycleReplicated(
            store: store,
            binding: binding,
            itemID: item.id,
            itemUUID: itemUUID,
            reactionID: binding.reactionID,
            destinationFileName: publishedName,
            verifiedRawSHA256: sourceSHA256,
            externalReaction: item.provenance.externalReaction,
            subjectKey: item.provenance.externalReaction.flatMap { _ in ExternalReaction.recordedSubject(of: item)?.subject.key },
            lifecycleIndex: &lifecycleIndex
        )

        // STATE 6: RECONCILED (clean any transient artifacts and close transaction)
        try beforeStateTransition?(.reconciled)
        _ = removeStagingArtifacts(of: tx, bindingID: binding.bindingID)
        try journal.markReconciledAndRemoveTransaction(operationID: opID)

        return ledgerEntry
    }

    // MARK: - Isolated Low-Level Helpers

    private static func preflightDestination(for binding: ReplicaBindingRecord) throws {
        try RootIOExecutor.shared.perform(for: binding.bindingID) {
            do {
                try VerifiedPath.ensureDirectory(binding.destinationRootDirectory)
            } catch {
                throw ReplicaDeliveryError.destinationUnavailable(error.localizedDescription)
            }
            if let expectedVolume = binding.volumeIdentity,
               let currentVolume = PhysicalVolumeIdentity.of(binding.destinationRootDirectory),
               currentVolume != expectedVolume
            {
                throw ReplicaDeliveryError.destinationVolumeReplaced
            }
            try VerifiedPath.ensureDirectory(binding.targetDirectory, create: true)
        }
    }

    private static func removeStagingArtifacts(
        of tx: ReplicaTransaction,
        bindingID: RootBindingID
    ) -> Int {
        (try? RootIOExecutor.shared.perform(for: bindingID) {
            var removed = 0
            for url in [tx.stagingURL, tx.companionStagingURL].compactMap({ $0 }) {
                if FileManager.default.fileExists(atPath: url.nativePath) {
                    if (try? FileManager.default.removeItem(at: url)) != nil {
                        removed += 1
                    }
                }
            }
            return removed
        }) ?? 0
    }

    private static func streamCopyRegularFile(from source: URL, to destination: URL) throws {
        let reader = try VerifiedPath.reader(source)
        defer { try? reader.close() }

        #if !os(Windows)
        let destFD = try VerifiedPath.openFile(destination, flags: O_WRONLY | O_CREAT | O_EXCL)
        var succeeded = false
        defer {
            close(destFD)
            if !succeeded { try? FileManager.default.removeItem(at: destination) }
        }
        while true {
            guard let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            try chunk.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var written = 0
                while written < rawBuffer.count {
                    #if canImport(Darwin)
                    let n = Darwin.write(destFD, base.advanced(by: written), rawBuffer.count - written)
                    #elseif canImport(Glibc)
                    let n = Glibc.write(destFD, base.advanced(by: written), rawBuffer.count - written)
                    #else
                    let n = Musl.write(destFD, base.advanced(by: written), rawBuffer.count - written)
                    #endif
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    written += n
                }
            }
        }
        _ = fsync(destFD)
        succeeded = true
        #else
        FileManager.default.createFile(atPath: destination.nativePath, contents: nil)
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(at: destination) } }
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }
        while let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty {
            try writer.write(contentsOf: chunk)
        }
        try writer.synchronize()
        succeeded = true
        #endif
    }

    private static func recordLifecycleReplicated(
        store: ItemStore,
        binding: ReplicaBindingRecord,
        itemID: ItemID,
        itemUUID: UUID?,
        reactionID: ReactionID,
        destinationFileName: String,
        verifiedRawSHA256: String,
        externalReaction: String? = nil,
        subjectKey: String? = nil,
        lifecycleIndex: inout CaptureLifecycleStore.RecordIndex?
    ) {
        let lifecycle = CaptureLifecycleStore(storeRootDirectory: store.rootDirectory)
        let destRelative: String
        switch binding.scope {
        case .registeredOccurrencesOnly:
            destRelative = destinationFileName
        case .managedSubdirectory(let sub):
            destRelative = "\(sub)/\(destinationFileName)"
        }
        let foundExisting: CaptureLifecycleRecord?
        if let index = lifecycleIndex {
            foundExisting = index.latestRecord(forItemUUID: itemUUID, primaryItemID: itemID)
        } else {
            foundExisting = lifecycle.latestRecord(forItemUUID: itemUUID, primaryItemID: itemID)
        }
        if var existing = foundExisting {
            existing.primaryItemID = itemID
            existing.deliveryGeneration = binding.generation
            existing.destinationBindingID = binding.bindingID
            existing.destinationRelativePath = destRelative
            existing.verifiedRawSHA256 = verifiedRawSHA256
            if existing.disposition == .activePrimary || existing.disposition == .pendingMedia {
                existing.disposition = .replicated
            }
            existing.updatedAt = Date()
            try? lifecycle.write(existing)
            lifecycleIndex?.insert(existing)
        } else {
            let record = CaptureLifecycleRecord(
                itemUUID: itemUUID,
                reactionID: reactionID,
                primaryItemID: itemID,
                externalReaction: externalReaction,
                subjectKey: subjectKey,
                deliveryGeneration: binding.generation,
                destinationBindingID: binding.bindingID,
                destinationRelativePath: destRelative,
                verifiedRawSHA256: verifiedRawSHA256,
                disposition: .replicated,
                updatedAt: Date()
            )
            try? lifecycle.write(record)
            lifecycleIndex?.insert(record)
        }
    }

    private static func existingCompanionMatches(
        at url: URL,
        associatedFileName: String,
        rawSHA256: String
    ) -> Bool {
        guard let data = try? VerifiedPath.localData(url, limit: 1 << 20),
              let companion = try? StoreCodec.decoder.decode(PortableCompanion.self, from: data)
        else { return false }
        return companion.associatedFileName == associatedFileName
            && companion.rawSHA256 == rawSHA256
    }

    private static func publishAtomicallyNoReplaceJournaling(
        stagedURL: URL,
        in directory: URL,
        preferredName: String,
        reserveCompanionBudget: Bool,
        expectedRawSHA256: String? = nil,
        coordinate: Bool,
        bindingID: RootBindingID,
        journalCandidate: (String) throws -> Void
    ) throws -> String {
        let nsName = preferredName as NSString
        let stem = nsName.deletingPathExtension
        let ext = nsName.pathExtension
        let reserved = reserveCompanionBudget ? PortableCompanion.fileSuffix.utf8.count : 0

        for attempt in 1...10_000 {
            let suffix = attempt == 1 ? "" : " \(attempt)"
            let candidateName = PortableFileName.name(
                stem: stem,
                suffix: suffix,
                fileExtension: ext,
                reservedTrailingUTF8Bytes: reserved
            )
            let targetURL = directory.appending(path: candidateName, directoryHint: .notDirectory)
            let occupied: Bool = (try? RootIOExecutor.shared.perform(for: bindingID) {
                if FileManager.default.fileExists(atPath: targetURL.nativePath) {
                    return true
                }
                if reserveCompanionBudget {
                    let compName = PortableCompanion.companionFileName(for: candidateName)
                    let compURL = directory.appending(path: compName, directoryHint: .notDirectory)
                    if FileManager.default.fileExists(atPath: compURL.nativePath) {
                        let matchesSamePayload = expectedRawSHA256.map {
                            Self.existingCompanionMatches(at: compURL, associatedFileName: candidateName, rawSHA256: $0)
                        } ?? false
                        if !matchesSamePayload {
                            return true
                        }
                    }
                }
                return false
            }) ?? false
            if occupied { continue }

            try journalCandidate(candidateName)
            do {
                try RootIOExecutor.shared.perform(for: bindingID) {
                    try renameCoordinatedWithoutReplacing(stagedURL, to: targetURL, coordinate: coordinate)
                }
                return candidateName
            } catch let posix as POSIXError where posix.code == .EEXIST {
                continue
            }
        }
        throw POSIXError(.EEXIST)
    }

    package static func streamHashLocal(
        at url: URL,
        bindingID: RootBindingID?
    ) throws -> (byteLength: Int64, rawSHA256: String) {
        try RootIOExecutor.shared.perform(for: bindingID) {
            try streamHashCurrentThread(at: url)
        }
    }

    private static func streamHashCurrentThread(at url: URL) throws -> (byteLength: Int64, rawSHA256: String) {
        let reader = try VerifiedPath.reader(url)
        defer { try? reader.close() }
        var digester = ContentDigester()
        var totalBytes: Int64 = 0
        var isAtEnd = false
        while !isAtEnd {
            let step: () throws -> Void = {
                guard let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty else {
                    isAtEnd = true
                    return
                }
                totalBytes += Int64(chunk.count)
                digester.update(chunk)
            }
            #if canImport(ObjectiveC)
            try autoreleasepool(invoking: step)
            #else
            try step()
            #endif
        }
        return (totalBytes, digester.finalized().description)
    }

    private static func renameCoordinatedWithoutReplacing(
        _ source: URL,
        to destination: URL,
        coordinate: Bool
    ) throws {
        guard coordinate else {
            try FileManager.default.renameWithoutReplacing(source, to: destination)
            return
        }
        #if canImport(Darwin)
        var coordinatorError: NSError?
        var renameError: (any Error)?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(
            writingItemAt: source, options: .forMoving,
            writingItemAt: destination, options: .forReplacing,
            error: &coordinatorError
        ) { coordinatedSource, coordinatedDestination in
            do {
                try FileManager.default.renameWithoutReplacing(coordinatedSource, to: coordinatedDestination)
            } catch {
                renameError = error
            }
        }
        if let renameError { throw renameError }
        if let coordinatorError { throw coordinatorError }
        #else
        try FileManager.default.renameWithoutReplacing(source, to: destination)
        #endif
    }
}
