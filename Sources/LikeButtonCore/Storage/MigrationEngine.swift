// SPDX-License-Identifier: MIT

import Foundation

public enum MigrationError: Error, LocalizedError, Equatable, Sendable {
    case migrationNotOptedIn
    case recoveryDirectoryRequired(String)
    case destinationVerificationFailed(ItemID)
    case sourceContentChanged(ItemID)
    case destinationVolumeReplaced

    public var errorDescription: String? {
        switch self {
        case .migrationNotOptedIn:
            "Original retirement is disabled for this replica binding. Enable opt-in migration explicitly first."
        case .recoveryDirectoryRequired(let volumePath):
            "Volume '\(volumePath)' does not support reliable Trash and has no configured recovery directory; automatic removal is refused."
        case .destinationVerificationFailed(let id):
            "Refused to retire primary copy of '\(id.rawValue)' because destination SHA-256 verification failed."
        case .sourceContentChanged(let id):
            "Refused to retire primary copy of '\(id.rawValue)' because primary bytes changed after replication."
        case .destinationVolumeReplaced:
            "Destination volume identity changed; migration refused."
        }
    }
}

public struct MigrationReport: Codable, Sendable, Equatable {
    public var bindingID: RootBindingID
    public var migratedCount: Int
    public var mappings: [OccurrenceMapping]
    public var replayedWithdrawalCount: Int
    public var failedCount: Int
    public var failureReasons: [String]

    public var isHealthy: Bool { failedCount == 0 }

    public init(
        bindingID: RootBindingID,
        migratedCount: Int = 0,
        mappings: [OccurrenceMapping] = [],
        replayedWithdrawalCount: Int = 0,
        failedCount: Int = 0,
        failureReasons: [String] = []
    ) {
        self.bindingID = bindingID
        self.migratedCount = migratedCount
        self.mappings = mappings
        self.replayedWithdrawalCount = replayedWithdrawalCount
        self.failedCount = failedCount
        self.failureReasons = failureReasons
    }
}

/// Executes explicit opt-in original retirement (`M3b`) ONLY after verified M3a replication,
/// re-verifying BOTH current primary bytes and destination bytes, persisting intermediate
/// `.retiringPrimary` before removal, enforcing recoverable removal (Trash or disclosed
/// `RecoveryDirectory`), finalizing `.migratedPrimaryRetired`, and emitting `[OccurrenceMapping]`
/// records for `HistoryUndoStack` and Pro `StoreIndexing` continuity.
public enum MigrationEngine: Sendable {
    public static func migrate(
        for store: ItemStore,
        binding: ReplicaBindingRecord,
        journal: ReplicaJournalStore,
        recoveryDirectory: RecoveryDirectory? = nil,
        pendingItemIDs: Set<ItemID> = [],
        includePreActivationItems: Bool = false
    ) throws -> MigrationReport {
        guard binding.retiresPrimaryAfterCommit else {
            throw MigrationError.migrationNotOptedIn
        }
        guard let storeID = store.identity, storeID == binding.storeID else {
            throw ReplicaDeliveryError.storeIdentityMissing
        }
        try verifyDestinationReachableAndIdentity(for: binding)

        return try journal.withDeliveryLock(for: binding.bindingID) {
            // Step 1: Ensure every eligible item is replicated & SHA-256 verified first via M3a.
            let snapshot = store.snapshot(preparing: false, digestingContent: false)
            let replicaReport = ReplicaDeliveryEngine.deliverLocked(
                for: store,
                binding: binding,
                journal: journal,
                pendingItemIDs: pendingItemIDs,
                includePreActivationItems: includePreActivationItems,
                preloadedSnapshot: snapshot
            )

            var report = MigrationReport(
                bindingID: binding.bindingID,
                failedCount: replicaReport.failedCount,
                failureReasons: replicaReport.failureReasons
            )

            // Step 2: Retire primary copies ONLY for entries committed in the replica ledger whose
            // current primary AND destination bytes both re-verify identically right now.
            let reactionsByID = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let itemsByID = Dictionary(snapshot.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let lifecycleStore = CaptureLifecycleStore(storeRootDirectory: store.rootDirectory)
            var lifecycleIndex = lifecycleStore.loadIndex()
            let combinedPendingIDs = pendingItemIDs.union(lifecycleIndex.pendingMediaItemIDs)
            let primaryTrashReliable = ReplicaCapabilityProbe.supportsReliableTrash(for: store.rootDirectory)

            let committed = try journal.ledgerEntriesThrowing(for: storeID, bindingID: binding.bindingID)
                .filter { !$0.primaryRetired && $0.bindingGeneration == binding.generation }

            for entry in committed {
                guard let item = itemsByID[entry.sourceItemID],
                      let reaction = reactionsByID[item.reactionIdentifier],
                      let oldLocator = ItemLocator(itemID: item.id),
                      !oldLocator.isMounted,
                      !item.hasIncompleteMedia,
                      !combinedPendingIDs.contains(item.id)
                else { continue }

                // Verify destination copy exists and matches the recorded raw SHA-256 right now.
                let destURL = binding.targetDirectory.appending(path: entry.destinationFileName, directoryHint: .notDirectory)
                let destVerified: Bool = (try? ReplicaDeliveryEngine.streamHashLocal(at: destURL, bindingID: binding.bindingID))
                    .map { $0.byteLength == entry.byteLength && $0.rawSHA256 == entry.verifiedRawSHA256 } ?? false

                guard destVerified else {
                    report.failedCount += 1
                    report.failureReasons.append(MigrationError.destinationVerificationFailed(item.id).localizedDescription)
                    continue
                }

                // Verify current primary copy STILL matches the exact replicated bytes, UUID, and file version!
                let sourceURL: URL
                do {
                    sourceURL = try store.itemRepository.validatedFileURL(of: item)
                } catch {
                    report.failedCount += 1
                    report.failureReasons.append("\(item.id.rawValue): \(error.localizedDescription)")
                    continue
                }
                guard let sourceStatBefore = SnapshotEntryCache.FileStat.of(sourceURL),
                      !sourceStatBefore.isDirectory,
                      !sourceStatBefore.hasDatalessFlag
                else {
                    report.failedCount += 1
                    report.failureReasons.append(ReplicaDeliveryError.sourceDataless(item.id).localizedDescription)
                    continue
                }
                let currentUUID = store.itemUUID(of: item)
                guard entry.sourceItemUUID == nil || currentUUID == entry.sourceItemUUID else {
                    report.failedCount += 1
                    report.failureReasons.append(MigrationError.sourceContentChanged(item.id).localizedDescription)
                    continue
                }
                let sourceHashMatches: Bool = (try? ReplicaDeliveryEngine.streamHashLocal(at: sourceURL, bindingID: nil))
                    .map { $0.byteLength == entry.byteLength && $0.rawSHA256 == entry.verifiedRawSHA256 } ?? false
                guard sourceHashMatches,
                      let sourceStatAfterHash = SnapshotEntryCache.FileStat.of(sourceURL),
                      sourceStatBefore.fingerprint.matchesContentIdentity(of: sourceStatAfterHash.fingerprint)
                else {
                    report.failedCount += 1
                    report.failureReasons.append(MigrationError.sourceContentChanged(item.id).localizedDescription)
                    continue
                }

                let oldFileVersion = PhysicalFileVersion.of(sourceURL)
                let newFileVersion = PhysicalFileVersion.of(destURL)

                let externalSubjectKey: String?
                if let extRaw = item.provenance.externalReaction,
                   ExternalReaction(rawValue: extRaw) != nil,
                   let recorded = ExternalReaction.recordedSubject(of: item)
                {
                    externalSubjectKey = recorded.subject.key
                } else {
                    externalSubjectKey = nil
                }

                let destRelativeComponents: [String]
                switch binding.scope {
                case .registeredOccurrencesOnly:
                    destRelativeComponents = [entry.destinationFileName]
                case .managedSubdirectory(let subName):
                    destRelativeComponents = [subName, entry.destinationFileName]
                }

                // Reuse the item's unified `(captureID, memberID)` from CaptureLifecycleStore when present.
                let existingLifecycle = lifecycleIndex.latestRecord(
                    forItemUUID: entry.sourceItemUUID ?? currentUUID,
                    primaryItemID: item.id
                )

                // Step 3: Persist intermediate `.retiringPrimary` lifecycle state BEFORE removing primary!
                var lifecycleRecord = CaptureLifecycleRecord(
                    captureID: existingLifecycle?.captureID ?? UUID(),
                    memberID: existingLifecycle?.memberID ?? UUID(),
                    itemUUID: entry.sourceItemUUID ?? currentUUID,
                    reactionID: item.reactionIdentifier,
                    primaryItemID: item.id,
                    externalReaction: item.provenance.externalReaction ?? existingLifecycle?.externalReaction,
                    subjectKey: externalSubjectKey ?? existingLifecycle?.subjectKey,
                    reactionGeneration: existingLifecycle?.reactionGeneration,
                    deliveryGeneration: binding.generation,
                    destinationBindingID: binding.bindingID,
                    destinationRelativePath: destRelativeComponents.joined(separator: "/"),
                    verifiedRawSHA256: entry.verifiedRawSHA256,
                    disposition: .retiringPrimary,
                    updatedAt: Date()
                )
                do {
                    try lifecycleStore.write(lifecycleRecord)
                } catch {
                    report.failedCount += 1
                    report.failureReasons.append("\(item.id.rawValue): failed to write retiring lifecycle record: \(error.localizedDescription)")
                    continue
                }

                // Step 4: Re-verify source fingerprint under the primary store lock immediately before
                // retiring primary copy recoverably (Trash when reliable, else disclosed RecoveryDirectory).
                do {
                    try store.withStoreLock {
                        guard let currentStat = SnapshotEntryCache.FileStat.of(sourceURL),
                              !currentStat.isDirectory,
                              currentStat.fingerprint.matchesContentIdentity(of: sourceStatBefore.fingerprint)
                        else {
                            throw MigrationError.sourceContentChanged(item.id)
                        }
                        if primaryTrashReliable {
                            _ = try store.remove(item)
                        } else if let recoveryDirectory {
                            _ = try recoveryDirectory.moveToRecovery(
                                sourceURL,
                                originalRootDirectory: store.rootDirectory,
                                relativeComponents: [reaction.folderName] + oldLocator.relativeComponents,
                                bindingID: nil
                            )
                        } else {
                            throw MigrationError.recoveryDirectoryRequired(store.rootDirectory.nativePath)
                        }
                    }
                } catch {
                    lifecycleRecord.disposition = .replicated
                    lifecycleRecord.updatedAt = Date()
                    try? lifecycleStore.write(lifecycleRecord)
                    report.failedCount += 1
                    report.failureReasons.append("\(item.id.rawValue): \(error.localizedDescription)")
                    continue
                }

                // Step 5: Finalize `.migratedPrimaryRetired` lifecycle disposition and update ledger explicitly.
                lifecycleRecord.disposition = .migratedPrimaryRetired
                lifecycleRecord.updatedAt = Date()
                do {
                    try lifecycleStore.write(lifecycleRecord)
                    lifecycleIndex.insert(lifecycleRecord)
                    try journal.updateLedgerPrimaryRetired(
                        storeID: storeID,
                        bindingID: binding.bindingID,
                        sourceIdentityKey: entry.sourceIdentityKey
                    )
                } catch {
                    report.failedCount += 1
                    report.failureReasons.append("\(item.id.rawValue): primary retired but finalizing lifecycle/ledger failed: \(error.localizedDescription)")
                }

                let newLocator = ItemLocator.mounted(
                    reactionFolder: reaction.folderName,
                    bindingID: binding.bindingID,
                    relativeComponents: destRelativeComponents
                )
                let logicalSHA256: String?
                if ItemKind(of: item) == .images,
                   let logical = try? RootIOExecutor.shared.perform(for: binding.bindingID, {
                       try ContentDigest.ofFile(destURL, isPicture: true)
                   })
                {
                    logicalSHA256 = logical.description
                } else {
                    logicalSHA256 = entry.verifiedRawSHA256
                }
                report.mappings.append(OccurrenceMapping(
                    oldLocator: oldLocator,
                    newLocator: newLocator,
                    itemUUID: entry.sourceItemUUID ?? currentUUID,
                    oldFileVersion: oldFileVersion,
                    newFileVersion: newFileVersion,
                    verifiedRawSHA256: entry.verifiedRawSHA256,
                    logicalContentSHA256: logicalSHA256,
                    migratedAt: Date()
                ))
                report.migratedCount += 1
            }

            return report
        }
    }

    /// Verifies that the destination root directory is currently mounted/reachable AND (when the
    /// binding recorded a volume identity) that the volume identity is positively readable and matches.
    private static func verifyDestinationReachableAndIdentity(for binding: ReplicaBindingRecord) throws {
        try RootIOExecutor.shared.perform(for: binding.bindingID) {
            do {
                try VerifiedPath.ensureDirectory(binding.destinationRootDirectory)
            } catch {
                throw ReplicaDeliveryError.destinationUnavailable(error.localizedDescription)
            }
            if let expectedVol = binding.volumeIdentity {
                guard let currentVol = PhysicalVolumeIdentity.of(binding.destinationRootDirectory) else {
                    throw ReplicaDeliveryError.destinationUnavailable(
                        "Destination volume identity could not be read; external drive may be disconnected."
                    )
                }
                guard currentVol == expectedVol else {
                    throw MigrationError.destinationVolumeReplaced
                }
            }
        }
    }

    /// Replays durable `.withdrawnPendingRemote` lifecycle records once the external destination
    /// reconnects, using reliable system Trash OR the disclosed quota-bounded `RecoveryDirectory`
    /// (refusing automatic remote deletion if neither is available or if destination is offline!).
    public static func replayPendingWithdrawals(
        for store: ItemStore,
        binding: ReplicaBindingRecord,
        recoveryDirectory: RecoveryDirectory? = nil,
        moveToTrash: @escaping @Sendable (URL) throws -> URL? = { try Trash.move($0) }
    ) throws -> (replayedCount: Int, recoveredEntries: [RecoveryEntryRecord], failedReasons: [String]) {
        let lifecycleStore = CaptureLifecycleStore(storeRootDirectory: store.rootDirectory)
        let detailed = try lifecycleStore.allRecordsDetailed()
        let pending = detailed.records.filter {
            $0.destinationBindingID == binding.bindingID && $0.disposition == .withdrawnPendingRemote
        }
        var failures: [String] = []
        if detailed.unreadableCount > 0 {
            failures.append("\(detailed.unreadableCount) lifecycle record(s) were unreadable or cloud-evicted.")
        }
        guard !pending.isEmpty else { return (0, [], failures) }

        // Fail closed when the external volume/NAS is disconnected or replaced: NEVER mistake an
        // unreachable drive for confirmed file absence!
        try verifyDestinationReachableAndIdentity(for: binding)
        guard binding.supportsReliableTrash || recoveryDirectory != nil else {
            throw MigrationError.recoveryDirectoryRequired(binding.destinationPath)
        }

        var replayed = 0
        var recovered: [RecoveryEntryRecord] = []

        for var record in pending {
            guard let destinationRelativePath = record.destinationRelativePath,
                  let expectedSHA256 = record.verifiedRawSHA256
            else {
                failures.append("Lifecycle record '\(record.memberID.uuidString)' is missing destination path or digest.")
                continue
            }
            let components = destinationRelativePath.split(separator: "/").map(String.init)
            guard !components.isEmpty, components.allSatisfy({ VerifiedPath.isComponent($0) && !$0.hasPrefix(".") }) else {
                failures.append("Invalid relative path '\(destinationRelativePath)'")
                continue
            }
            var resolvedURL = binding.destinationRootDirectory
            for comp in components.dropLast() {
                resolvedURL = resolvedURL.appending(path: comp, directoryHint: .isDirectory)
            }
            let targetURL = resolvedURL.appending(path: components.last!, directoryHint: .notDirectory)

            do {
                let exists: Bool = try RootIOExecutor.shared.perform(for: binding.bindingID) {
                    try VerifiedPath.ensureDirectory(binding.destinationRootDirectory)
                    return FileManager.default.fileExists(atPath: targetURL.nativePath)
                }
                if exists {
                    // Stream-verify SHA-256 matches before withdrawing remote copy (no 256 MiB RAM cap!).
                    let (_, actualSHA256) = try ReplicaDeliveryEngine.streamHashLocal(at: targetURL, bindingID: binding.bindingID)
                    guard actualSHA256 == expectedSHA256 else {
                        failures.append("Remote file '\(destinationRelativePath)' changed; refused automatic withdrawal.")
                        continue
                    }

                    if binding.supportsReliableTrash {
                        _ = try RootIOExecutor.shared.perform(for: binding.bindingID) {
                            try moveToTrash(targetURL)
                        }
                    } else if let recoveryDirectory {
                        let entry = try recoveryDirectory.moveToRecovery(
                            targetURL,
                            originalRootDirectory: binding.destinationRootDirectory,
                            relativeComponents: components,
                            bindingID: binding.bindingID
                        )
                        recovered.append(entry)
                    }
                }
                record.disposition = .withdrawnReplayed
                record.updatedAt = Date()
                try lifecycleStore.write(record)
                replayed += 1
            } catch {
                failures.append("\(destinationRelativePath): \(error.localizedDescription)")
            }
        }
        return (replayed, recovered, failures)
    }
}
