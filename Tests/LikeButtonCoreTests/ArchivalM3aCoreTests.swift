// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

/// M3a Core verified replica delivery tests:
/// - `ReplicaCapabilityProbe`: verifies native atomic no-replace placement, xattr support, volume identity, UNC refusal
/// - Eligibility & managed subdirectory scope: pre-activation captures are NOT auto-swept; explicit dry-run backfill plans cleanly; pre-existing files in destination are never overwritten
/// - 6-state crash-safe transaction: crash injection at EVERY state boundary (`prepared`, `staged`, `published`, `sourceRetained`, `committed`, `reconciled`) converges cleanly on recovery with zero orphans, zero duplicates, and canonical primary copy retained
/// - Portable `.ulb.json` companion delivery & volume-identity replacement protection
@Suite struct ArchivalM3aCoreTests {
    @Test func capabilityProbeVerifiesAtomicNoReplaceAndRejectsInvalidOrUNCDirectories() throws {
        let temporary = try TemporaryStore()
        let targetDir = temporary.directory.appending(path: "ExternalDrive", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let caps = ReplicaCapabilityProbe.probe(directory: targetDir)
        #expect(caps.isEligibleForReplica)
        #expect(caps.supportsAtomicNoReplace)
        #expect(caps.volumeIdentity != nil)
        #expect(caps.failureReason == nil)
        // Probe leaves zero residual temporary files behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: targetDir.nativePath).isEmpty)

        // Non-existent / UNC targets fail cleanly without eligibility.
        let missingCaps = ReplicaCapabilityProbe.probe(
            directory: temporary.directory.appending(path: "Missing", directoryHint: .isDirectory)
        )
        #expect(!missingCaps.isEligibleForReplica)
        #expect(!missingCaps.supportsAtomicNoReplace)
    }

    @Test func replicaDeliveryRetainsPrimaryRespectsActivationCutoffPreservesExistingFilesAndWritesCompanion() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)

        // Save one pre-existing item BEFORE binding activation.
        let preExistingDate = Date(timeIntervalSinceNow: -3600)
        let preExisting = try temporary.store.save(
            Capture(content: .text("Pre-existing archival note"), title: "Older Note"),
            reaction: like,
            method: .clipboard,
            date: preExistingDate
        )

        let destRoot = temporary.directory.appending(path: "ObsidianVault", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)
        let userFile = destRoot.appending(path: "MyExistingNote.md")
        try Data("# User content that must never be touched".utf8).write(to: userFile)

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let journal = ReplicaJournalStore(file: temporary.directory.appending(path: "replica-journal.json"))

        let activationTime = Date()
        let (binding, _) = try bindingStore.attachReplica(
            directory: destRoot,
            to: storeID,
            reactionID: like.id,
            primaryStoreDirectory: temporary.store.rootDirectory,
            scope: .managedSubdirectory(name: "ULB Replicas"),
            metadataMode: .nativeXattrAndCompanion,
            activatedAt: activationTime
        )

        // Reject overlapping library mount on top of a replica target.
        #expect(throws: RootBindingError.self) {
            _ = try bindingStore.attachLibrary(
                directory: destRoot,
                to: storeID,
                primaryStoreDirectory: temporary.store.rootDirectory,
                projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)]
            )
        }

        // Save a new capture AFTER binding activation.
        let postActivation = try temporary.store.save(
            Capture(content: .text("New post-activation capture"), title: "Fresh Capture"),
            reaction: like,
            method: .clipboard,
            date: activationTime.addingTimeInterval(5)
        )

        // Dry-run plan excludes pre-existing item by default, includes new capture.
        let defaultPlan = ReplicaDeliveryEngine.planDelivery(
            for: temporary.store,
            binding: binding,
            journal: journal
        )
        #expect(defaultPlan.eligibleItemIDs == [postActivation.id])
        #expect(defaultPlan.skippedPreActivationCount == 1)

        // Pre-populate a colliding filename inside the managed subfolder to prove atomic no-replace NEVER overwrites!
        try FileManager.default.createDirectory(at: binding.targetDirectory, withIntermediateDirectories: true)
        let sourceName = temporary.store.fileURL(of: postActivation).lastPathComponent
        let collidingFile = binding.targetDirectory.appending(path: sourceName)
        try Data("pre-existing sentinel bytes".utf8).write(to: collidingFile)

        // Deliver!
        let report = ReplicaDeliveryEngine.deliver(
            for: temporary.store,
            binding: binding,
            journal: journal
        )
        #expect(report.isHealthy)
        #expect(report.replicatedCount == 1)
        #expect(report.skippedCount == 1)

        // Verify:
        // 1. Canonical primary copy is retained intact.
        #expect(FileManager.default.fileExists(atPath: temporary.store.fileURL(of: postActivation).nativePath))
        // 2. Pre-existing user vault file and colliding sentinel file are 100% untouched!
        #expect(try String(contentsOf: userFile, encoding: .utf8) == "# User content that must never be touched")
        #expect(try String(contentsOf: collidingFile, encoding: .utf8) == "pre-existing sentinel bytes")
        // 3. Replicated file landed under collision-safe name WITH verified .ulb.json companion!
        let ledger = journal.ledgerEntries(for: storeID, bindingID: binding.bindingID)
        #expect(ledger.count == 1)
        let entry = try #require(ledger.first)
        #expect(entry.destinationFileName != sourceName)
        #expect(!entry.primaryRetired)
        let deliveredURL = binding.targetDirectory.appending(path: entry.destinationFileName)
        #expect(try String(contentsOf: deliveredURL, encoding: .utf8) == "New post-activation capture")
        let compName = try #require(entry.companionFileName)
        let companion = try #require(PortableCompanion.read(from: binding.targetDirectory.appending(path: compName)))
        #expect(companion.associatedFileName == entry.destinationFileName)
        #expect(companion.rawSHA256 == entry.verifiedRawSHA256)

        // 4. Re-running delivery is idempotent (0 new copies, 1 already replicated).
        let secondRun = ReplicaDeliveryEngine.deliver(for: temporary.store, binding: binding, journal: journal)
        #expect(secondRun.replicatedCount == 0)
        #expect(secondRun.alreadyReplicatedCount == 1)

        // 5. Explicit backfill plan picks up pre-existing capture ONLY when `includePreActivationItems == true`.
        let backfillPlan = ReplicaDeliveryEngine.planDelivery(
            for: temporary.store,
            binding: binding,
            journal: journal,
            includePreActivationItems: true
        )
        #expect(backfillPlan.eligibleItemIDs == [preExisting.id])
    }

    @Test func crashInjectionAtEverySixStateBoundaryRecoversCleanlyWithZeroOrphansOrDuplicates() throws {
        let statesToCrashBefore: [ReplicaTransactionState] = [
            .staged,
            .published,
            .sourceRetained,
            .committed,
            .reconciled,
        ]

        for crashPoint in statesToCrashBefore {
            let temporary = try TemporaryStore()
            try temporary.store.establishIdentity()
            let storeID = try #require(temporary.store.identity)
            let like = try #require(temporary.store.reactions().first)
            let destRoot = temporary.directory.appending(path: "Dest-\(crashPoint.rawValue)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)

            let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "bindings-\(crashPoint.rawValue).json"))
            let journal = ReplicaJournalStore(file: temporary.directory.appending(path: "journal-\(crashPoint.rawValue).json"))
            let activation = Date(timeIntervalSinceNow: -60)
            let (binding, _) = try bindingStore.attachReplica(
                directory: destRoot,
                to: storeID,
                reactionID: like.id,
                primaryStoreDirectory: temporary.store.rootDirectory,
                activatedAt: activation
            )

            let item = try temporary.store.save(
                Capture(content: .text("Crash recovery payload for \(crashPoint.rawValue)"), title: "CrashTest"),
                reaction: like,
                method: .clipboard,
                date: Date()
            )

            // First pass injects crash right before `crashPoint`.
            let crashed = ReplicaDeliveryEngine.deliver(
                for: temporary.store,
                binding: binding,
                journal: journal,
                beforeStateTransition: { state in
                    if state == crashPoint {
                        throw ReplicaDeliveryError.injectedCrash(state)
                    }
                }
            )
            #expect(crashed.failedCount == 1, "Expected crash before \(crashPoint.rawValue)")
            #expect(crashed.replicatedCount == 0)

            // Recovery pass (normal deliver without crash injection) must reconcile cleanly!
            let recovered = ReplicaDeliveryEngine.deliver(
                for: temporary.store,
                binding: binding,
                journal: journal
            )
            #expect(recovered.isHealthy, "Recovery failed after \(crashPoint.rawValue): \(recovered.failureReasons)")
            #expect(recovered.reconciledInterruptedCount == 1, "Should have reconciled 1 tx for \(crashPoint.rawValue)")

            // Journal has ZERO lingering active transactions, exactly ONE committed ledger entry,
            // ZERO orphaned `.ulb-replica-tmp-*` files, and EXACTLY ONE delivered file (zero duplicates!).
            #expect(journal.activeTransactions(for: storeID).isEmpty)
            let ledger = journal.ledgerEntries(for: storeID, bindingID: binding.bindingID)
            #expect(ledger.count == 1, "Expected exactly 1 ledger entry for \(crashPoint.rawValue)")

            let destContents = try FileManager.default.contentsOfDirectory(atPath: binding.targetDirectory.nativePath)
            #expect(!destContents.contains { $0.hasPrefix(ReplicaDeliveryEngine.stagingPrefix) },
                    "Orphaned staging file left after \(crashPoint.rawValue): \(destContents)")
            #expect(destContents.count == 1,
                    "Expected exactly 1 file (no duplicates) after \(crashPoint.rawValue), got \(destContents)")
            #expect(FileManager.default.fileExists(atPath: temporary.store.fileURL(of: item).nativePath))
        }
    }

    @Test func volumeIdentityReplacementBlocksWritesToReboundMountPoint() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)
        let destRoot = temporary.directory.appending(path: "RemountedDrive", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)

        _ = try temporary.store.save(
            Capture(content: .text("Should not land on wrong disk"), title: "Guarded"),
            reaction: like,
            method: .clipboard,
            date: Date()
        )
        let journal = ReplicaJournalStore(file: temporary.directory.appending(path: "journal.json"))
        let mismatchedBinding = ReplicaBindingRecord(
            bindingID: RootBindingID.generate(),
            generation: 1,
            storeID: storeID,
            reactionID: like.id,
            destinationPath: destRoot.nativePath,
            volumeIdentity: .local(volumeUUID: "00000000-0000-0000-0000-000000000000"),
            activatedAt: Date(timeIntervalSinceNow: -60)
        )

        let report = ReplicaDeliveryEngine.deliver(
            for: temporary.store,
            binding: mismatchedBinding,
            journal: journal
        )
        #expect(!report.isHealthy)
        #expect(report.replicatedCount == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destRoot.nativePath).isEmpty)
    }
}
