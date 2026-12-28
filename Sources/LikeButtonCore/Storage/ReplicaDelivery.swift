// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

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
    static func deliverSingleItem(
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

    static func preflightDestination(for binding: ReplicaBindingRecord) throws {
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
        _ = try ContentDigest.streamCopyAndHash(from: source, to: destination)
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

    static func streamHashCurrentThread(at url: URL) throws -> (byteLength: Int64, rawSHA256: String) {
        let streamed = try ContentDigest.streamRawFileCurrentThread(at: url, isFileDataless: { _ in false })
        return (streamed.byteLength, streamed.digest.description)
    }

    static func renameCoordinatedWithoutReplacing(
        _ source: URL,
        to destination: URL,
        coordinate: Bool
    ) throws {
        try FileCoordination.coordinateMove(from: source, to: destination, coordinate: coordinate) { s, d in
            try FileManager.default.renameWithoutReplacing(s, to: d)
        }
    }
}
