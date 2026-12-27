// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

/// Phase 0 Custody & Data-Safety + Unified Lifecycle Core regression suite.
@Suite struct Phase0CustodyAndLifecycleTests {
    @Test func migrationRefusesToRetirePrimaryModifiedAfterReplication() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)
        let destRoot = temporary.directory.appending(path: "Dest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "bindings.json"))
        let journal = ReplicaJournalStore(file: temporary.directory.appending(path: "journal.json"))
        let (replica, _) = try bindingStore.attachReplica(
            directory: destRoot,
            to: storeID,
            reactionID: like.id,
            primaryStoreDirectory: temporary.store.rootDirectory,
            activatedAt: Date(timeIntervalSinceNow: -60)
        )
        let migrationBinding = try bindingStore.updateReplica(
            bindingID: replica.bindingID,
            retiresPrimaryAfterCommit: true
        )
        let saved = try temporary.store.save(
            Capture(content: .text("Version A — original replicated bytes"), title: "Note"),
            reaction: like,
            method: .clipboard,
            date: Date()
        )
        // Replicate Version A under the current migration binding generation.
        let delivered = ReplicaDeliveryEngine.deliver(for: temporary.store, binding: migrationBinding, journal: journal)
        #expect(delivered.replicatedCount == 1)

        // Mutate the primary file in-place with identical byte length (preserving UUID & size!)
        // so planDelivery sees the historical ledger entry and MigrationEngine MUST catch the
        // changed primary digest and refuse to retire Version B against Version A's replica.
        let primaryURL = temporary.store.fileURL(of: saved)
        try Data("Version B — EDITED UNREPLICATED bytes".utf8).write(to: primaryURL)

        let report = try MigrationEngine.migrate(
            for: temporary.store,
            binding: migrationBinding,
            journal: journal
        )
        #expect(report.migratedCount == 0)
        #expect(report.failedCount >= 1)
        #expect(FileManager.default.fileExists(atPath: primaryURL.nativePath))
        #expect(try String(contentsOf: primaryURL, encoding: .utf8) == "Version B — EDITED UNREPLICATED bytes")
    }

    @Test func operationalDocumentsFailClosedOnCorruptionInsteadOfResettingToEmpty() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)

        // Corrupt root-bindings.json must throw and never overwrite the file with empty state.
        let bindingsURL = temporary.directory.appending(path: "corrupt-bindings.json")
        let corruptBytes = Data("{ not valid json".utf8)
        try corruptBytes.write(to: bindingsURL)
        let bindingStore = RootBindingStore(file: bindingsURL)
        let libDir = temporary.directory.appending(path: "Lib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libDir, withIntermediateDirectories: true)

        #expect(throws: (any Error).self) {
            _ = try bindingStore.attachLibrary(
                directory: libDir,
                to: storeID,
                primaryStoreDirectory: temporary.store.rootDirectory,
                projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)]
            )
        }
        #expect(try Data(contentsOf: bindingsURL) == corruptBytes)

        // Corrupt replica-journal.json must throw and never overwrite the journal with empty state.
        let journalURL = temporary.directory.appending(path: "corrupt-journal.json")
        try corruptBytes.write(to: journalURL)
        let journal = ReplicaJournalStore(file: journalURL)
        let destRoot = temporary.directory.appending(path: "ReplicaDest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)
        let cleanBindings = RootBindingStore(file: temporary.directory.appending(path: "clean-bindings.json"))
        let (binding, _) = try cleanBindings.attachReplica(
            directory: destRoot,
            to: storeID,
            reactionID: like.id,
            primaryStoreDirectory: temporary.store.rootDirectory,
            activatedAt: Date(timeIntervalSinceNow: -60)
        )
        let deliveryReport = ReplicaDeliveryEngine.deliver(
            for: temporary.store,
            binding: binding,
            journal: journal
        )
        #expect(!deliveryReport.isHealthy)
        #expect(try Data(contentsOf: journalURL) == corruptBytes)
    }

    @Test func attachReplicaRejectsAdoptedReadOnlyLibraryBeforeRunningAnyWriteProbe() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)

        let libDir = temporary.directory.appending(path: "ReadOnlyLib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libDir, withIntermediateDirectories: true)
        let existingFile = libDir.appending(path: "photo.txt")
        try Data("precious".utf8).write(to: existingFile)

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "bindings.json"))
        _ = try bindingStore.attachLibrary(
            directory: libDir,
            to: storeID,
            primaryStoreDirectory: temporary.store.rootDirectory,
            projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)]
        )

        // Set directory mtime in the past so any temporary probe file creation would bump it.
        let sentinelDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: sentinelDate], ofItemAtPath: libDir.nativePath)

        #expect(throws: RootBindingError.overlapsProtectedDirectory(libDir.resolvingSymlinksInPath().standardizedFileURL.nativePath)) {
            _ = try bindingStore.attachReplica(
                directory: libDir,
                to: storeID,
                reactionID: like.id,
                primaryStoreDirectory: temporary.store.rootDirectory
            )
        }

        let afterMtime = try FileManager.default.attributesOfItem(atPath: libDir.nativePath)[.modificationDate] as? Date
        #expect(afterMtime == sentinelDate, "Read-only library directory was modified by probe before overlap check!")
        #expect(try FileManager.default.contentsOfDirectory(atPath: libDir.nativePath) == ["photo.txt"])
    }

    @Test func replicaStagedCrashAfterRenameReconcilesWithoutDuplicates() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)
        let destRoot = temporary.directory.appending(path: "Dest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "bindings.json"))
        let journal = ReplicaJournalStore(file: temporary.directory.appending(path: "journal.json"))
        let (binding, _) = try bindingStore.attachReplica(
            directory: destRoot,
            to: storeID,
            reactionID: like.id,
            primaryStoreDirectory: temporary.store.rootDirectory,
            activatedAt: Date(timeIntervalSinceNow: -60)
        )
        let saved = try temporary.store.save(
            Capture(content: .text("Post-rename crash payload"), title: "CrashWindow"),
            reaction: like,
            method: .clipboard,
            date: Date()
        )
        let sourceURL = temporary.store.fileURL(of: saved)
        let sourceData = try Data(contentsOf: sourceURL)
        let sha = ContentDigest(of: sourceData).description
        let targetName = sourceURL.lastPathComponent

        // Simulate crash AFTER payload rename landed at targetDir/targetName while journal tx is still `.staged`.
        try FileManager.default.createDirectory(at: binding.targetDirectory, withIntermediateDirectories: true)
        let landedURL = binding.targetDirectory.appending(path: targetName)
        try sourceData.write(to: landedURL)

        let tx = ReplicaTransaction(
            operationID: UUID(),
            storeID: storeID,
            bindingID: binding.bindingID,
            bindingGeneration: binding.generation,
            reactionID: like.id,
            sourceItemID: saved.id,
            sourceItemUUID: temporary.store.ensureItemUUID(for: saved),
            sourceCaptureDateMs: saved.captureDate.unixMilliseconds,
            sourceByteLength: Int64(sourceData.count),
            sourceRawSHA256: sha,
            destinationDirectoryPath: binding.targetDirectory.nativePath,
            targetFileName: targetName,
            publishedFileName: targetName,
            stagingFileName: "\(ReplicaDeliveryEngine.stagingPrefix)fake",
            companionStagingFileName: nil,
            publishedCompanionFileName: nil,
            state: .staged,
            createdAt: Date(),
            updatedAt: Date(),
            lastError: nil
        )
        try journal.upsertTransaction(tx)

        let recovered = ReplicaDeliveryEngine.deliver(for: temporary.store, binding: binding, journal: journal)
        #expect(recovered.isHealthy)
        #expect(recovered.reconciledInterruptedCount == 1)
        #expect(recovered.replicatedCount == 0)
        #expect(journal.ledgerEntries(for: storeID, bindingID: binding.bindingID).count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: binding.targetDirectory.nativePath) == [targetName])
    }

    @Test func archiveVerifierRejectsEmptyManifestAndDetectsHiddenPackageTampering() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = try #require(temporary.store.reactions().first)
        _ = try temporary.store.save(Capture(content: .text("Present item"), title: "Item"), reaction: like, method: .clipboard)

        // Empty `roots: []` manifest must be INVALID, never `.verified`!
        let emptyManifest = ArchiveManifest(
            storeIdentity: temporary.store.identity?.description,
            scope: ArchiveManifest.Scope(includeMountedRoots: true),
            roots: [],
            entries: [],
            excluded: []
        )
        let emptyData = try JSONEncoder().encode(emptyManifest)
        let emptyReport = ArchiveVerifier.verify(manifestData: emptyData, against: temporary.store)
        #expect(emptyReport.status == .invalid)

        // Package bundle with a hidden file: tampering the hidden file must flip verify to `.changed`.
        let pkgDir = temporary.store.folder(of: like).appending(path: "notes.rtfd", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)
        try Data("visible".utf8).write(to: pkgDir.appending(path: "TXT.rtf"))
        let hiddenInPkg = pkgDir.appending(path: ".hidden-attachment")
        try Data("original-hidden".utf8).write(to: hiddenInPkg)

        let manifest = ArchiveVerifier.generateManifest(for: temporary.store)
        let manifestData = try JSONEncoder().encode(manifest)
        #expect(ArchiveVerifier.verify(manifestData: manifestData, against: temporary.store).status == .verified)

        try Data("tampered-hidden".utf8).write(to: hiddenInPkg)
        #expect(ArchiveVerifier.verify(manifestData: manifestData, against: temporary.store).status == .changed)
    }

    @Test func removeReactionRefusesToTrashWhenHiddenFileRemainsAfterRelocation() throws {
        let temporary = try TemporaryStore()
        let reactions = try temporary.store.prepareReactions()
        let source = try #require(reactions.first)
        let target = try #require(reactions.dropFirst().first)

        let sourceFolder = temporary.store.folder(of: source)
        let hiddenUserFile = sourceFolder.appending(path: ".secret-notes")
        try Data("do not trash me".utf8).write(to: hiddenUserFile)

        #expect(throws: StoreError.nonEmptyAfterRelocation(source.folderName)) {
            try temporary.store.removeReaction(source.id, movingItemsTo: target.id)
        }
        #expect(FileManager.default.fileExists(atPath: hiddenUserFile.nativePath))
    }

    @Test func liveCaptureMembershipProtectsUserDuplicatesFromWithdrawalAndHandlesNestedLayouts() throws {
        let temporary = try TemporaryStore()
        let postURL = URL(string: "https://x.com/ada/status/555666777")!
        let subject = try #require(ExternalReaction.likeOnX.subject(at: postURL))

        let recorded = try temporary.store.record(.likeOnX, givenTo: subject, title: "Tracked Like", date: Date())
        let original = try #require(recorded.first)
        let originalURL = temporary.store.fileURL(of: original)
        let reactionFolder = originalURL.deletingLastPathComponent()

        // User makes an independent Finder copy inside the same folder (carrying identical provenance & itemUUID).
        let duplicateURL = reactionFolder.appending(path: "User Copy - \(originalURL.lastPathComponent)")
        try FileManager.default.copyItem(at: originalURL, to: duplicateURL)

        let withdrawn = try temporary.store.withdraw(.likeOnX, from: subject)
        #expect(withdrawn == 1)
        #expect(!FileManager.default.fileExists(atPath: originalURL.nativePath))
        #expect(FileManager.default.fileExists(atPath: duplicateURL.nativePath), "Independent Finder duplicate must survive withdrawal!")

        // Nested external-reaction layout: record + deduplicate + withdraw works across subdirectories.
        let extReaction = try #require(temporary.store.reaction(holding: .likeOnX))
        try temporary.store.setWriteLayout(.yearMonth, of: extReaction.id)
        let nestedPost = URL(string: "https://x.com/ada/status/999000111")!
        let nestedSubject = try #require(ExternalReaction.likeOnX.subject(at: nestedPost))
        let nestedSaved = try temporary.store.record(.likeOnX, givenTo: nestedSubject, title: "Nested Like", date: Date())
        #expect(nestedSaved.count == 1)
        #expect(temporary.store.isOnRecord(nestedSubject, of: .likeOnX))
        #expect(try temporary.store.record(.likeOnX, givenTo: nestedSubject, title: "Dup").isEmpty)
        #expect(try temporary.store.withdraw(.likeOnX, from: nestedSubject) == 1)
        #expect(!temporary.store.isOnRecord(nestedSubject, of: .likeOnX))
    }

    @Test func replayPendingWithdrawalsRefusesMissingVolumeAndRecoveryPreservesExtendedAttributes() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let postURL = URL(string: "https://x.com/ada/status/111222333")!
        let subject = try #require(ExternalReaction.likeOnX.subject(at: postURL))
        let recorded = try temporary.store.record(.likeOnX, givenTo: subject, title: "Offline NAS Test", date: Date())
        let saved = try #require(recorded.first)

        // RecoveryDirectory preserves ULB extended attributes (itemUUID + provenance) on moveToRecovery + restore.
        let recoveryURL = temporary.directory.appending(path: "Recovery", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: recoveryURL, withIntermediateDirectories: true)
        let recoveryDir = RecoveryDirectory(rootDirectory: recoveryURL)
        let originalURL = temporary.store.fileURL(of: saved)
        let originalUUID = temporary.store.itemUUID(of: saved)
        let entry = try recoveryDir.moveToRecovery(
            originalURL,
            originalRootDirectory: temporary.store.rootDirectory,
            relativeComponents: [originalURL.deletingLastPathComponent().lastPathComponent, originalURL.lastPathComponent],
            bindingID: nil
        )
        let restoredURL = try recoveryDir.restore(recoveryID: entry.recoveryID)
        #expect(StoreCodec.readRecord(of: restoredURL)?.itemUUID == originalUUID)

        // Disconnected NAS root must fail closed (throw destinationUnavailable) instead of marking `.withdrawnReplayed`.
        let missingNAS = temporary.directory.appending(path: "UnmountedNAS", directoryHint: .isDirectory)
        let missingBinding = ReplicaBindingRecord(
            bindingID: RootBindingID.generate(),
            storeID: storeID,
            reactionID: saved.reactionIdentifier,
            destinationPath: missingNAS.nativePath,
            volumeIdentity: PhysicalVolumeIdentity.of(temporary.store.rootDirectory)
        )
        let lifecycle = CaptureLifecycleStore(storeRootDirectory: temporary.store.rootDirectory)
        try lifecycle.write(CaptureLifecycleRecord(
            itemUUID: originalUUID,
            reactionID: saved.reactionIdentifier,
            externalReaction: ExternalReaction.likeOnX.rawValue,
            subjectKey: subject.key,
            destinationBindingID: missingBinding.bindingID,
            destinationRelativePath: "Universal Like Button/post.webloc",
            verifiedRawSHA256: String(repeating: "a", count: 64),
            disposition: .withdrawnPendingRemote
        ))
        #expect(throws: (any Error).self) {
            _ = try MigrationEngine.replayPendingWithdrawals(for: temporary.store, binding: missingBinding)
        }
        #expect(lifecycle.pendingWithdrawals(for: missingBinding.bindingID).count == 1)
    }

    @Test func itemExportPrimaryOnlyExcludesMountedLibraryItemsAndCoverages() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)
        let primarySaved = try temporary.store.save(Capture(content: .text("Primary only"), title: "Primary"), reaction: like, method: .clipboard)

        let libDir = temporary.directory.appending(path: "ExtLib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libDir, withIntermediateDirectories: true)
        try Data("Mounted external text".utf8).write(to: libDir.appending(path: "mounted.txt"))

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "bindings.json"))
        _ = try bindingStore.attachLibrary(
            directory: libDir,
            to: storeID,
            primaryStoreDirectory: temporary.store.rootDirectory,
            projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)]
        )
        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: nil,
            rootBindingStore: bindingStore
        )

        let pipeAll = Pipe()
        let reportAll = try ItemExport.writeDetailed(store, to: pipeAll.fileHandleForWriting, filter: .init(includeMountedRoots: true))
        try pipeAll.fileHandleForWriting.close()
        #expect(reportAll.exportedCount == 2)

        let pipePrimary = Pipe()
        let reportPrimary = try ItemExport.writeDetailed(store, to: pipePrimary.fileHandleForWriting, filter: .init(includeMountedRoots: false))
        try pipePrimary.fileHandleForWriting.close()
        let dataPrimary = pipePrimary.fileHandleForReading.readDataToEndOfFile()
        let textPrimary = String(data: dataPrimary, encoding: .utf8) ?? ""
        #expect(reportPrimary.exportedCount == 1)
        #expect(textPrimary.contains(primarySaved.id.rawValue))
        #expect(!textPrimary.contains(".mount/"))
    }
}
