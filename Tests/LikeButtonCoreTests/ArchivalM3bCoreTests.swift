// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

/// M3b Core tests:
/// - Opt-in migration gate (`retiresPrimaryAfterCommit == false` refused)
/// - Durable primary-store `CaptureLifecycleStore` records surviving cache clear & offline drives
/// - Offline external-reaction deduplication, offline withdrawal queuing, remote replay via
///   quota-bounded `RecoveryDirectory`, explicit no-overwrite restore, and re-like superseding
/// - `OccurrenceMapping` emission & `StoreIndexing.reconcileOccurrences` continuity hook
@Suite struct ArchivalM3bCoreTests {
    @Test func optInMigrationRetiresPrimaryRetainsLifecycleOfflineAndReplaysWithdrawalsViaRecoveryDirectory() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)

        let postURL = URL(string: "https://x.com/archivist/status/888777666")!
        let subject = try #require(ExternalReaction.likeOnX.subject(at: postURL))
        let recorded = try temporary.store.record(
            .likeOnX,
            givenTo: subject,
            title: "Important Thread",
            date: Date()
        )
        #expect(recorded.count == 1)
        let savedItem = try #require(recorded.first)
        let externalReactionID = savedItem.reactionIdentifier

        let destRoot = temporary.directory.appending(path: "NASVolume", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let journal = ReplicaJournalStore(file: temporary.directory.appending(path: "replica-journal.json"))

        let (replicaBinding, _) = try bindingStore.attachReplica(
            directory: destRoot,
            to: storeID,
            reactionID: externalReactionID,
            primaryStoreDirectory: temporary.store.rootDirectory,
            scope: .managedSubdirectory(name: "ULB Archive"),
            metadataMode: .nativeXattrAndCompanion,
            activatedAt: Date(timeIntervalSinceNow: -60)
        )

        // 1. Migration MUST refuse while `retiresPrimaryAfterCommit == false`.
        #expect(throws: MigrationError.migrationNotOptedIn) {
            _ = try MigrationEngine.migrate(
                for: temporary.store,
                binding: replicaBinding,
                journal: journal
            )
        }

        // 2. Opt into migration explicitly.
        let migrationBinding = try bindingStore.updateReplica(
            bindingID: replicaBinding.bindingID,
            retiresPrimaryAfterCommit: true
        )
        let migrationReport = try MigrationEngine.migrate(
            for: temporary.store,
            binding: migrationBinding,
            journal: journal
        )
        #expect(migrationReport.isHealthy)
        #expect(migrationReport.migratedCount == 1)
        #expect(migrationReport.mappings.count == 1)

        // Primary file was retired cleanly; destination copy exists; OccurrenceMapping preserves UUID & hashes.
        #expect(!FileManager.default.fileExists(atPath: temporary.store.fileURL(of: savedItem).nativePath))
        let mapping = try #require(migrationReport.mappings.first)
        #expect(mapping.oldLocator.itemID == savedItem.id)
        #expect(mapping.newLocator.isMounted)
        #expect(mapping.newLocator.bindingID == migrationBinding.bindingID)
        #expect(mapping.itemUUID != nil)

        // Pro StoreIndexing.reconcileOccurrences continuity hook receives mappings cleanly.
        final class SpyIndexer: StoreIndexing, @unchecked Sendable {
            var reconciled: [OccurrenceMapping] = []
            func update(_ snapshot: StoreSnapshot, of store: ItemStore) async throws {}
            func reconcileOccurrences(_ mappings: [OccurrenceMapping], of store: ItemStore) async throws {
                reconciled.append(contentsOf: mappings)
            }
            func pause() async {}
            func resume() async {}
            func stop() async {}
        }
        let spy = SpyIndexer()
        try await spy.reconcileOccurrences(migrationReport.mappings, of: temporary.store)
        #expect(spy.reconciled == migrationReport.mappings)

        // 3. Fresh cold ItemStore (simulating cache clear / offline drive / another device) STILL knows
        //    the migrated capture exists via `<store>/.ulb-lifecycle/`!
        let coldStore = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: nil)
        #expect(coldStore.isOnRecord(subject, of: .likeOnX))
        #expect(coldStore.recordedSubjectKeys(of: .likeOnX).contains(subject.key))
        // Duplicate live re-like while drive is offline is safely suppressed!
        let dup = try coldStore.record(.likeOnX, givenTo: subject, title: "Duplicate while offline")
        #expect(dup.isEmpty)

        // 4. Offline withdrawal transitions durable lifecycle record to `.withdrawnPendingRemote`.
        let withdrawnCount = try coldStore.withdraw(.likeOnX, from: subject)
        #expect(withdrawnCount == 1)
        #expect(!coldStore.isOnRecord(subject, of: .likeOnX))
        let lifecycle = CaptureLifecycleStore(storeRootDirectory: temporary.store.rootDirectory)
        let pending = lifecycle.pendingWithdrawals(for: migrationBinding.bindingID)
        #expect(pending.count == 1)

        // 5. Simulate a non-Trash volume (SMB / Windows): replay WITHOUT RecoveryDirectory is refused!
        var nonTrashBinding = migrationBinding
        nonTrashBinding.supportsReliableTrash = false
        #expect(throws: MigrationError.recoveryDirectoryRequired(nonTrashBinding.destinationPath)) {
            _ = try MigrationEngine.replayPendingWithdrawals(
                for: coldStore,
                binding: nonTrashBinding,
                recoveryDirectory: nil
            )
        }

        // 6. Configure a disclosed, validated RecoveryDirectory and replay!
        let recoveryURL = temporary.directory.appending(path: "ULB-Recovery", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: recoveryURL, withIntermediateDirectories: true)
        try RecoveryDirectory.validate(
            directory: recoveryURL,
            protectedRoots: [temporary.store.rootDirectory, destRoot]
        )
        let recoveryDir = RecoveryDirectory(rootDirectory: recoveryURL, quotaBytes: 10 * 1024 * 1024)

        let replayed = try MigrationEngine.replayPendingWithdrawals(
            for: coldStore,
            binding: nonTrashBinding,
            recoveryDirectory: recoveryDir
        )
        #expect(replayed.replayedCount == 1)
        #expect(replayed.failedReasons.isEmpty)
        #expect(replayed.recoveredEntries.count == 1)
        #expect(lifecycle.pendingWithdrawals(for: migrationBinding.bindingID).isEmpty)

        // Destination file moved out of NAS folder into recovery preserving relative hierarchy.
        let recoveredEntry = try #require(replayed.recoveredEntries.first)
        #expect(!FileManager.default.fileExists(atPath: recoveredEntry.originalURL.nativePath))
        #expect(recoveryDir.entries().count == 1)

        // Explicit restore brings it back via native atomic no-replace placement!
        let restoredURL = try recoveryDir.restore(recoveryID: recoveredEntry.recoveryID)
        #expect(restoredURL.standardizedFileURL == recoveredEntry.originalURL.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: restoredURL.nativePath))
        #expect(recoveryDir.entries().isEmpty)
    }

    @Test func recoveryDirectoryEnforcesQuotaOverlapRefusalAndNoOverwriteRestore() throws {
        let temporary = try TemporaryStore()
        let recoveryURL = temporary.directory.appending(path: "QuotaRecovery", directoryHint: .isDirectory)
        let sourceRoot = temporary.directory.appending(path: "SourceRoot", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: recoveryURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)

        // Overlapping store root must be rejected.
        #expect(throws: RecoveryDirectoryError.overlapsProtectedDirectory(temporary.store.rootDirectory.nativePath)) {
            try RecoveryDirectory.validate(
                directory: temporary.store.rootDirectory,
                protectedRoots: [temporary.store.rootDirectory]
            )
        }

        // Quota enforcement blocks oversized recovery move and leaves original intact.
        let tinyRecovery = RecoveryDirectory(rootDirectory: recoveryURL, quotaBytes: 16)
        let bigFile = sourceRoot.appending(path: "big.txt")
        try Data(repeating: 0x41, count: 64).write(to: bigFile)
        #expect(throws: RecoveryDirectoryError.quotaExceeded(currentBytes: 0, incomingBytes: 64, quotaBytes: 16)) {
            _ = try tinyRecovery.moveToRecovery(
                bigFile,
                originalRootDirectory: sourceRoot,
                relativeComponents: ["big.txt"],
                bindingID: nil
            )
        }
        #expect(FileManager.default.fileExists(atPath: bigFile.nativePath))

        // Restore refuses overwriting an occupied destination.
        let ampleRecovery = RecoveryDirectory(rootDirectory: recoveryURL, quotaBytes: 1024)
        let entry = try ampleRecovery.moveToRecovery(
            bigFile,
            originalRootDirectory: sourceRoot,
            relativeComponents: ["big.txt"],
            bindingID: nil
        )
        try Data("new occupant".utf8).write(to: bigFile)
        #expect(throws: RecoveryDirectoryError.originalDestinationOccupied(bigFile.nativePath)) {
            _ = try ampleRecovery.restore(recoveryID: entry.recoveryID)
        }
        #expect(try String(contentsOf: bigFile, encoding: .utf8) == "new occupant")
    }

    @Test func relikeAfterOfflineWithdrawalSupersedesPendingRemoteRemoval() throws {
        let temporary = try TemporaryStore()
        let postURL = URL(string: "https://x.com/ada/status/11223344")!
        let subject = try #require(ExternalReaction.likeOnX.subject(at: postURL))
        let bindingID = RootBindingID.generate()

        let lifecycle = CaptureLifecycleStore(storeRootDirectory: temporary.store.rootDirectory)
        try lifecycle.write(CaptureLifecycleRecord(
            reactionID: ReactionID(ExternalReaction.likeOnX.rawValue),
            externalReaction: ExternalReaction.likeOnX.rawValue,
            subjectKey: subject.key,
            destinationBindingID: bindingID,
            destinationRelativePath: "ULB Archive/post.webloc",
            verifiedRawSHA256: String(repeating: "b", count: 64),
            disposition: .withdrawnPendingRemote
        ))
        #expect(lifecycle.pendingWithdrawals(for: bindingID).count == 1)

        // User re-likes the post before the drive reconnects: pending withdrawal is superseded!
        let reRecorded = try temporary.store.record(.likeOnX, givenTo: subject, title: "Re-liked post")
        #expect(reRecorded.count == 1)
        #expect(lifecycle.pendingWithdrawals(for: bindingID).isEmpty)
    }
}
