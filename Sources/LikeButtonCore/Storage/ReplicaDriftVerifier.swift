// SPDX-License-Identifier: MIT

import Foundation

extension ReplicaDeliveryEngine {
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
            recordDriftProbe(
                probe,
                sourceItemID: item.id,
                sourceIdentityKey: identityKey,
                destinationFileName: entry.destinationFileName,
                expectedSHA256: primarySHA,
                isMigratedRetired: false,
                primaryChangedSinceLedger: primarySHA != entry.verifiedRawSHA256,
                verifiedCount: &verifiedCount,
                datalessCount: &datalessCount,
                missingCount: &missingCount,
                changedCount: &changedCount,
                entries: &entries
            )
        }

        // Also verify retired-primary (M3b) ledger entries against their committed SHA-256.
        for entry in ledgerEntries where entry.primaryRetired && !visitedLedgerKeys.contains(entry.sourceIdentityKey) {
            let probe = verifyDestinationFile(
                for: binding,
                destinationFileName: entry.destinationFileName,
                companionFileName: entry.companionFileName,
                expectedSHA256: entry.verifiedRawSHA256
            )
            recordDriftProbe(
                probe,
                sourceItemID: entry.sourceItemID,
                sourceIdentityKey: entry.sourceIdentityKey,
                destinationFileName: entry.destinationFileName,
                expectedSHA256: entry.verifiedRawSHA256,
                isMigratedRetired: true,
                primaryChangedSinceLedger: false,
                verifiedCount: &verifiedCount,
                datalessCount: &datalessCount,
                missingCount: &missingCount,
                changedCount: &changedCount,
                entries: &entries
            )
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

    private static func recordDriftProbe(
        _ probe: DestinationFileProbe,
        sourceItemID: ItemID,
        sourceIdentityKey: String,
        destinationFileName: String,
        expectedSHA256: String,
        isMigratedRetired: Bool,
        primaryChangedSinceLedger: Bool,
        verifiedCount: inout Int,
        datalessCount: inout Int,
        missingCount: inout Int,
        changedCount: inout Int,
        entries: inout [ReplicaDriftEntry]
    ) {
        let copyLabel = isMigratedRetired ? "Migrated replica copy" : "Replica copy"
        switch probe {
        case .verified:
            verifiedCount += 1
            entries.append(ReplicaDriftEntry(
                sourceItemID: sourceItemID,
                sourceIdentityKey: sourceIdentityKey,
                destinationFileName: destinationFileName,
                status: .verified,
                expectedSHA256: expectedSHA256,
                actualDestinationSHA256: expectedSHA256
            ))
        case .dataless:
            datalessCount += 1
            entries.append(ReplicaDriftEntry(
                sourceItemID: sourceItemID,
                sourceIdentityKey: sourceIdentityKey,
                destinationFileName: destinationFileName,
                status: .dataless,
                detail: "\(copyLabel) is cloud-evicted; skipped verification without downloading.",
                expectedSHA256: expectedSHA256
            ))
        case .missing:
            missingCount += 1
            entries.append(ReplicaDriftEntry(
                sourceItemID: sourceItemID,
                sourceIdentityKey: sourceIdentityKey,
                destinationFileName: destinationFileName,
                status: .missing,
                detail: "\(copyLabel) '\(destinationFileName)' is missing at destination.",
                expectedSHA256: expectedSHA256
            ))
        case .companionMissing(let actualSHA):
            changedCount += 1
            entries.append(ReplicaDriftEntry(
                sourceItemID: sourceItemID,
                sourceIdentityKey: sourceIdentityKey,
                destinationFileName: destinationFileName,
                status: .changed,
                detail: isMigratedRetired
                    ? "Portable .ulb.json companion is missing for migrated copy."
                    : "Portable .ulb.json companion is missing at destination.",
                expectedSHA256: expectedSHA256,
                actualDestinationSHA256: actualSHA,
                companionMissing: true
            ))
        case .hashMismatch(let actualSHA, let reason):
            changedCount += 1
            let detail: String
            if let reason {
                detail = reason
            } else if isMigratedRetired {
                detail = "Migrated replica copy '\(destinationFileName)' hash differs from committed SHA-256."
            } else if primaryChangedSinceLedger {
                detail = "Primary item changed since last replica sync."
            } else {
                detail = "Replica copy '\(destinationFileName)' hash differs from primary."
            }
            entries.append(ReplicaDriftEntry(
                sourceItemID: sourceItemID,
                sourceIdentityKey: sourceIdentityKey,
                destinationFileName: destinationFileName,
                status: .changed,
                detail: detail,
                expectedSHA256: expectedSHA256,
                actualDestinationSHA256: actualSHA
            ))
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
}
