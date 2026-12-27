// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct Wave3ReplicaDriftAndRepairTests {
    @Test func verifyDriftDetectsVerifiedMissingChangedPendingCompanionMissingAndOffline() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = Reaction.standard[0]
        let destDir = temporary.directory.appending(path: "ReplicaDrive", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let journal = ReplicaJournalStore(file: temporary.directory.appending(path: "replica-journal.json"))
        let activatedAt = Date(timeIntervalSince1970: 1_700_000_000)

        let (binding, _) = try bindingStore.attachReplica(
            directory: destDir,
            to: temporary.store.identity,
            reactionID: like.id,
            primaryStoreDirectory: temporary.store.rootDirectory,
            scope: .managedSubdirectory(name: "ULB"),
            metadataMode: .portableCompanion,
            activatedAt: activatedAt
        )
        defer { RootIOExecutor.shared.retire(bindingID: binding.bindingID) }

        let d1 = activatedAt.addingTimeInterval(60)
        let d2 = activatedAt.addingTimeInterval(120)
        let d3 = activatedAt.addingTimeInterval(180)
        let d4 = activatedAt.addingTimeInterval(240)
        _ = try temporary.store.save(Capture(content: .text("Alpha verified"), title: "Alpha"), reaction: like, method: .clipboard, date: d1)
        _ = try temporary.store.save(Capture(content: .text("Beta missing"), title: "Beta"), reaction: like, method: .clipboard, date: d2)
        _ = try temporary.store.save(Capture(content: .text("Gamma changed"), title: "Gamma"), reaction: like, method: .clipboard, date: d3)
        _ = try temporary.store.save(Capture(content: .text("Delta companion"), title: "Delta"), reaction: like, method: .clipboard, date: d4)

        let initialDelivery = ReplicaDeliveryEngine.deliver(
            for: temporary.store,
            binding: binding,
            journal: journal
        )
        #expect(initialDelivery.replicatedCount == 4)
        #expect(initialDelivery.isHealthy)

        // Baseline: all 4 verified!
        let cleanDrift = ReplicaDeliveryEngine.verifyDrift(
            for: temporary.store,
            binding: binding,
            journal: journal
        )
        #expect(cleanDrift.isHealthy)
        #expect(cleanDrift.verifiedCount == 4)
        #expect(cleanDrift.missingCount == 0)
        #expect(cleanDrift.changedCount == 0)
        #expect(cleanDrift.pendingCount == 0)

        // Now introduce every drift class:
        let ledger = journal.ledgerEntries(for: temporary.store.identity, bindingID: binding.bindingID)
        let targetDir = binding.targetDirectory

        // 1. Delete Beta replica file -> .missing
        let betaEntry = try #require(ledger.first { $0.destinationFileName.contains("Beta") })
        try FileManager.default.removeItem(at: targetDir.appending(path: betaEntry.destinationFileName))

        // 2. Externally modify Gamma replica file -> .changed (hash mismatch)
        let gammaEntry = try #require(ledger.first { $0.destinationFileName.contains("Gamma") })
        try Data("User edited Gamma externally!".utf8).write(to: targetDir.appending(path: gammaEntry.destinationFileName))

        // 3. Delete Delta's .ulb.json companion -> .changed (companionMissing)
        let deltaEntry = try #require(ledger.first { $0.destinationFileName.contains("Delta") })
        let deltaComp = try #require(deltaEntry.companionFileName)
        try FileManager.default.removeItem(at: targetDir.appending(path: deltaComp))

        // 4. Add Epsilon new post-activation capture -> .pending
        _ = try temporary.store.save(
            Capture(content: .text("Epsilon pending"), title: "Epsilon"),
            reaction: like,
            method: .clipboard,
            date: activatedAt.addingTimeInterval(300)
        )

        let drift = ReplicaDeliveryEngine.verifyDrift(
            for: temporary.store,
            binding: binding,
            journal: journal
        )
        #expect(!drift.isHealthy)
        #expect(drift.needsRepair)
        #expect(drift.isDestinationReachable)
        #expect(drift.verifiedCount == 1)
        #expect(drift.missingCount == 1)
        #expect(drift.changedCount == 2)
        #expect(drift.pendingCount == 1)
        #expect(drift.entries.contains { $0.status == .changed && $0.companionMissing })

        // 5. Dry-run repair must write ZERO files and report exact planned counts!
        let beforeFiles = Set(try FileManager.default.contentsOfDirectory(atPath: targetDir.nativePath))
        let dryRunRepair = ReplicaDeliveryEngine.repair(
            for: temporary.store,
            binding: binding,
            journal: journal,
            dryRun: true
        )
        let afterDryRunFiles = Set(try FileManager.default.contentsOfDirectory(atPath: targetDir.nativePath))
        #expect(beforeFiles == afterDryRunFiles)
        #expect(dryRunRepair.dryRun)
        #expect(dryRunRepair.repairedMissingCount == 1)
        #expect(dryRunRepair.repairedChangedCount == 1)
        #expect(dryRunRepair.repairedCompanionCount == 1)
        #expect(dryRunRepair.deliveredPendingCount == 1)
        #expect(dryRunRepair.preservedDriftedFiles == [gammaEntry.destinationFileName])

        // 6. Execute guided non-destructive repair!
        let repair = ReplicaDeliveryEngine.repair(
            for: temporary.store,
            binding: binding,
            journal: journal,
            dryRun: false
        )
        #expect(repair.isHealthy)
        #expect(repair.repairedMissingCount == 1)
        #expect(repair.repairedChangedCount == 1)
        #expect(repair.repairedCompanionCount == 1)
        #expect(repair.deliveredPendingCount == 1)
        #expect(repair.preservedDriftedFiles == [gammaEntry.destinationFileName])

        // CRITICAL NON-DESTRUCTIVE INVARIANT: externally edited Gamma file is STILL untouched!
        let preservedBytes = try Data(contentsOf: targetDir.appending(path: gammaEntry.destinationFileName))
        #expect(String(decoding: preservedBytes, as: UTF8.self) == "User edited Gamma externally!")

        // Delta companion was restored!
        #expect(FileManager.default.fileExists(atPath: targetDir.appending(path: deltaComp).nativePath))

        // Post-repair live verification must now be 100% VERIFIED across all 5 items!
        let afterRepairDrift = ReplicaDeliveryEngine.verifyDrift(
            for: temporary.store,
            binding: binding,
            journal: journal
        )
        #expect(afterRepairDrift.isHealthy)
        #expect(afterRepairDrift.verifiedCount == 5)
        #expect(afterRepairDrift.missingCount == 0)
        #expect(afterRepairDrift.changedCount == 0)
        #expect(afterRepairDrift.pendingCount == 0)

        // 7. Disconnect destination -> .offline without writing or creating folders!
        try FileManager.default.removeItem(at: destDir)
        let offlineDrift = ReplicaDeliveryEngine.verifyDrift(
            for: temporary.store,
            binding: binding,
            journal: journal
        )
        #expect(!offlineDrift.isDestinationReachable)
        #expect(!offlineDrift.isHealthy)
        #expect(!offlineDrift.needsRepair)
        #expect(!FileManager.default.fileExists(atPath: destDir.nativePath))
    }

    @Test func verifyDriftSkipsCloudEvictedPrimaryItemsWithoutFaulting() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let activatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let saved = try temporary.store.save(
            Capture(content: .text("Cloud evicted body"), title: "Evicted"),
            reaction: like,
            method: .clipboard,
            date: activatedAt.addingTimeInterval(60)
        )
        try temporary.store.establishIdentity()

        let destDir = temporary.directory.appending(path: "ReplicaDrive", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let journal = ReplicaJournalStore(file: temporary.directory.appending(path: "replica-journal.json"))
        let (binding, _) = try bindingStore.attachReplica(
            directory: destDir,
            to: temporary.store.identity,
            reactionID: like.id,
            primaryStoreDirectory: temporary.store.rootDirectory,
            activatedAt: activatedAt
        )
        defer { RootIOExecutor.shared.retire(bindingID: binding.bindingID) }

        // Deliver while local, then simulate cloud eviction via custom isFileDataless store.
        let delivered = ReplicaDeliveryEngine.deliver(for: temporary.store, binding: binding, journal: journal)
        #expect(delivered.replicatedCount == 1)

        let evictedFileName = (saved.id.rawValue as NSString).lastPathComponent
        let datalessStore = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            isFileDataless: { url in url.lastPathComponent == evictedFileName }
        )
        let drift = ReplicaDeliveryEngine.verifyDrift(
            for: datalessStore,
            binding: binding,
            journal: journal
        )
        #expect(drift.isDestinationReachable)
        #expect(drift.datalessCount == 1)
        #expect(drift.verifiedCount == 0)
        #expect(drift.changedCount == 0)
        #expect(drift.missingCount == 0)
        #expect(drift.isHealthy)
    }

    @Test func togglingPauseOrAutoReplicatePreservesGenerationAndLegacyJSONDefaultsFalse() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = Reaction.standard[0]
        let destDir = temporary.directory.appending(path: "ReplicaDrive", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let journal = ReplicaJournalStore(file: temporary.directory.appending(path: "replica-journal.json"))
        let activatedAt = Date(timeIntervalSince1970: 1_700_000_000)

        let (binding, _) = try bindingStore.attachReplica(
            directory: destDir,
            to: temporary.store.identity,
            reactionID: like.id,
            primaryStoreDirectory: temporary.store.rootDirectory,
            activatedAt: activatedAt
        )
        defer { RootIOExecutor.shared.retire(bindingID: binding.bindingID) }

        _ = try temporary.store.save(
            Capture(content: .text("Stable item"), title: "Stable"),
            reaction: like,
            method: .clipboard,
            date: activatedAt.addingTimeInterval(60)
        )
        let firstSync = ReplicaDeliveryEngine.deliver(for: temporary.store, binding: binding, journal: journal)
        #expect(firstSync.replicatedCount == 1)

        let paused = try bindingStore.updateReplica(bindingID: binding.bindingID, isPaused: true)
        #expect(paused.generation == binding.generation)
        let resumedAuto = try bindingStore.updateReplica(
            bindingID: binding.bindingID,
            isPaused: false,
            autoReplicateOnCapture: true
        )
        #expect(resumedAuto.generation == binding.generation)
        #expect(resumedAuto.autoReplicateOnCapture)

        // Next sync must treat the item as already replicated rather than duplicating it!
        let secondSync = ReplicaDeliveryEngine.deliver(for: temporary.store, binding: resumedAuto, journal: journal)
        #expect(secondSync.replicatedCount == 0)
        #expect(secondSync.alreadyReplicatedCount == 1)

        // Legacy JSON without `autoReplicateOnCapture` decodes cleanly as `false`.
        let encoded = try JSONEncoder().encode(resumedAuto)
        var jsonObject = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        jsonObject.removeValue(forKey: "autoReplicateOnCapture")
        let legacyData = try JSONSerialization.data(withJSONObject: jsonObject)
        let decodedLegacy = try JSONDecoder().decode(ReplicaBindingRecord.self, from: legacyData)
        #expect(!decodedLegacy.autoReplicateOnCapture)
    }
}
