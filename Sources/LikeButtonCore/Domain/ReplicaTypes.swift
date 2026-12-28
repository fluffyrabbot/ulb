// SPDX-License-Identifier: MIT

import Foundation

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

