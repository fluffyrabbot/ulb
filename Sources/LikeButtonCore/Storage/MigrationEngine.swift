// SPDX-License-Identifier: MIT

import Foundation

public enum MigrationError: Error, LocalizedError, Equatable, Sendable {
    case migrationNotOptedIn
    case recoveryDirectoryRequired(String)
    case destinationVerificationFailed(ItemID)
    case destinationVolumeReplaced

    public var errorDescription: String? {
        switch self {
        case .migrationNotOptedIn:
            "Original retirement is disabled for this replica binding. Enable opt-in migration explicitly first."
        case .recoveryDirectoryRequired(let volumePath):
            "Volume '\(volumePath)' does not support reliable Trash and has no configured recovery directory; automatic removal is refused."
        case .destinationVerificationFailed(let id):
            "Refused to retire primary copy of '\(id.rawValue)' because destination SHA-256 verification failed."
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
/// writing durable primary-store `CaptureLifecycleRecord`s BEFORE retiring primary copies,
/// enforcing recoverable removal (Trash or disclosed `RecoveryDirectory`), and emitting
/// `[OccurrenceMapping]` records for `HistoryUndoStack` and Pro `StoreIndexing` continuity.
public enum MigrationEngine: Sendable {
    /// Migrates eligible items on an explicitly opted-in binding (`retiresPrimaryAfterCommit == true`):
    /// 1. Runs verified M3a replication (or confirms committed replica),
    /// 2. Re-verifies destination raw SHA-256 & volume identity,
    /// 3. Persists durable `CaptureLifecycleRecord` inside `<store>/.ulb-lifecycle/`,
    /// 4. Retires primary copy cleanly to Trash (or disclosed recovery directory),
    /// 5. Emits `[OccurrenceMapping]` for Undo/Pro continuity.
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
        if let expectedVol = binding.volumeIdentity,
           let currentVol = PhysicalVolumeIdentity.of(binding.destinationRootDirectory),
           currentVol != expectedVol
        {
            throw MigrationError.destinationVolumeReplaced
        }

        // Step 1: Ensure every eligible item is replicated & SHA-256 verified first via M3a.
        let replicaReport = ReplicaDeliveryEngine.deliver(
            for: store,
            binding: binding,
            journal: journal,
            pendingItemIDs: pendingItemIDs,
            includePreActivationItems: includePreActivationItems
        )

        var report = MigrationReport(
            bindingID: binding.bindingID,
            failedCount: replicaReport.failedCount,
            failureReasons: replicaReport.failureReasons
        )

        // Step 2: Retire primary copies ONLY for entries committed in the replica ledger whose
        // destination bytes re-verify identically right now.
        let snapshot = store.snapshot(preparing: false, digestingContent: false)
        let reactionsByID = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let itemsByID = Dictionary(snapshot.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let lifecycleStore = CaptureLifecycleStore(storeRootDirectory: store.rootDirectory)
        let primaryTrashReliable = ReplicaCapabilityProbe.probe(directory: store.rootDirectory).supportsReliableTrash

        let committed = journal.ledgerEntries(for: storeID, bindingID: binding.bindingID)
            .filter { !$0.primaryRetired }

        for entry in committed {
            guard let item = itemsByID[entry.sourceItemID],
                  let reaction = reactionsByID[item.reactionIdentifier],
                  let oldLocator = ItemLocator(itemID: item.id),
                  !oldLocator.isMounted
            else { continue }

            let destURL = binding.targetDirectory.appending(path: entry.destinationFileName, directoryHint: .notDirectory)
            let destVerified: Bool = (try? RootIOExecutor.shared.perform(for: binding.bindingID) {
                guard let data = try? VerifiedPath.localData(destURL, limit: Int(max(entry.byteLength + 1, 1024))) else {
                    return false
                }
                return Int64(data.count) == entry.byteLength
                    && ContentDigest(of: data).description == entry.verifiedRawSHA256
            }) ?? false

            guard destVerified else {
                report.failedCount += 1
                report.failureReasons.append(MigrationError.destinationVerificationFailed(item.id).localizedDescription)
                continue
            }

            let sourceURL: URL
            do {
                sourceURL = try store.itemRepository.validatedFileURL(of: item)
            } catch {
                report.failedCount += 1
                report.failureReasons.append("\(item.id.rawValue): \(error.localizedDescription)")
                continue
            }
            let oldFileVersion = PhysicalFileVersion.of(sourceURL)
            let newFileVersion = PhysicalFileVersion.of(destURL)

            // Resolve external-reaction subject key (if any) so offline deduplication and withdrawal work!
            let externalSubjectKey: String?
            if let extRaw = item.provenance.externalReaction,
               let ext = ExternalReaction(rawValue: extRaw),
               let recorded = ExternalReaction.recordedSubject(of: item)
            {
                externalSubjectKey = recorded.subject.key
                _ = ext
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

            // Step 3: Persist durable primary-store lifecycle record BEFORE retiring primary file!
            let lifecycleRecord = CaptureLifecycleRecord(
                captureID: UUID(),
                memberID: UUID(),
                itemUUID: entry.sourceItemUUID,
                reactionID: item.reactionIdentifier,
                externalReaction: item.provenance.externalReaction,
                subjectKey: externalSubjectKey,
                deliveryGeneration: binding.generation,
                destinationBindingID: binding.bindingID,
                destinationRelativePath: destRelativeComponents.joined(separator: "/"),
                verifiedRawSHA256: entry.verifiedRawSHA256,
                disposition: .migratedPrimaryRetired,
                updatedAt: Date()
            )
            do {
                try lifecycleStore.write(lifecycleRecord)
            } catch {
                report.failedCount += 1
                report.failureReasons.append("\(item.id.rawValue): failed to write lifecycle record: \(error.localizedDescription)")
                continue
            }

            // Step 4: Retire primary copy recoverably (Trash when reliable, else disclosed RecoveryDirectory).
            do {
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
            } catch {
                report.failedCount += 1
                report.failureReasons.append("\(item.id.rawValue): \(error.localizedDescription)")
                continue
            }

            // Step 5: Mark ledger primaryRetired and emit OccurrenceMapping for Undo & Pro continuity!
            try? journal.updateLedgerPrimaryRetired(
                storeID: storeID,
                bindingID: binding.bindingID,
                sourceIdentityKey: entry.sourceIdentityKey
            )
            let newLocator = ItemLocator.mounted(
                reactionFolder: reaction.folderName,
                bindingID: binding.bindingID,
                relativeComponents: destRelativeComponents
            )
            let logicalSHA256: String?
            if ItemKind(of: item) == .images,
               let logical = try? ContentDigest.ofFile(destURL, isPicture: true)
            {
                logicalSHA256 = logical.description
            } else {
                logicalSHA256 = entry.verifiedRawSHA256
            }
            report.mappings.append(OccurrenceMapping(
                oldLocator: oldLocator,
                newLocator: newLocator,
                itemUUID: entry.sourceItemUUID,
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

    /// Replays durable `.withdrawnPendingRemote` lifecycle records once the external destination
    /// reconnects, using reliable system Trash OR the disclosed quota-bounded `RecoveryDirectory`
    /// (refusing automatic remote deletion if neither is available!).
    public static func replayPendingWithdrawals(
        for store: ItemStore,
        binding: ReplicaBindingRecord,
        recoveryDirectory: RecoveryDirectory? = nil,
        moveToTrash: @escaping @Sendable (URL) throws -> URL? = { try Trash.move($0) }
    ) throws -> (replayedCount: Int, recoveredEntries: [RecoveryEntryRecord], failedReasons: [String]) {
        let lifecycleStore = CaptureLifecycleStore(storeRootDirectory: store.rootDirectory)
        let pending = lifecycleStore.pendingWithdrawals(for: binding.bindingID)
        guard !pending.isEmpty else { return (0, [], []) }

        if let expectedVol = binding.volumeIdentity,
           let currentVol = PhysicalVolumeIdentity.of(binding.destinationRootDirectory),
           currentVol != expectedVol
        {
            throw MigrationError.destinationVolumeReplaced
        }
        guard binding.supportsReliableTrash || recoveryDirectory != nil else {
            throw MigrationError.recoveryDirectoryRequired(binding.destinationPath)
        }

        var replayed = 0
        var recovered: [RecoveryEntryRecord] = []
        var failures: [String] = []

        for var record in pending {
            let components = record.destinationRelativePath.split(separator: "/").map(String.init)
            guard !components.isEmpty, components.allSatisfy({ VerifiedPath.isComponent($0) && !$0.hasPrefix(".") }) else {
                failures.append("Invalid relative path '\(record.destinationRelativePath)'")
                continue
            }
            var resolvedURL = binding.destinationRootDirectory
            for comp in components.dropLast() {
                resolvedURL = resolvedURL.appending(path: comp, directoryHint: .isDirectory)
            }
            let targetURL = resolvedURL.appending(path: components.last!, directoryHint: .notDirectory)
            let expectedSHA256 = record.verifiedRawSHA256

            do {
                if FileManager.default.fileExists(atPath: targetURL.nativePath) {
                    // Verify SHA-256 matches before withdrawing remote copy (never delete an altered/unrelated file!).
                    let matchesHash: Bool = try RootIOExecutor.shared.perform(for: binding.bindingID) {
                        let data = try VerifiedPath.localData(targetURL, limit: 256 * 1024 * 1024)
                        return ContentDigest(of: data).description == expectedSHA256
                    }
                    guard matchesHash else {
                        failures.append("Remote file '\(record.destinationRelativePath)' changed; refused automatic withdrawal.")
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
                failures.append("\(record.destinationRelativePath): \(error.localizedDescription)")
            }
        }
        return (replayed, recovered, failures)
    }
}
