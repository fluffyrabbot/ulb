// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore
@testable import LikeButtonHost

@Suite struct Wave3AutoSyncAndCLITests {
    @Test func autoSyncCoordinatorRespectsOptInSkipsPendingMediaCoalescesBurstsAndSyncsOnMount() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = Reaction.standard[0]
        let love = Reaction.standard[1]
        let activatedAt = Date(timeIntervalSince1970: 1_700_000_000)

        let optInDir = temporary.directory.appending(path: "OptInReplica", directoryHint: .isDirectory)
        let optOutDir = temporary.directory.appending(path: "OptOutReplica", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: optInDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: optOutDir, withIntermediateDirectories: true)

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let journal = ReplicaJournalStore(file: temporary.directory.appending(path: "replica-journal.json"))
        let queueFile = temporary.directory.appending(path: "pending-media.json")
        let queue = PendingMediaQueue(file: queueFile)

        let (optInBinding, _) = try bindingStore.attachReplica(
            directory: optInDir,
            to: temporary.store.identity,
            reactionID: like.id,
            primaryStoreDirectory: temporary.store.rootDirectory,
            activatedAt: activatedAt,
            autoReplicateOnCapture: true
        )
        let (optOutBinding, _) = try bindingStore.attachReplica(
            directory: optOutDir,
            to: temporary.store.identity,
            reactionID: love.id,
            primaryStoreDirectory: temporary.store.rootDirectory,
            activatedAt: activatedAt,
            autoReplicateOnCapture: false
        )
        defer {
            RootIOExecutor.shared.retire(bindingID: optInBinding.bindingID)
            RootIOExecutor.shared.retire(bindingID: optOutBinding.bindingID)
        }

        // Save 1 finalized item and 1 pending-media item under `like`, plus 1 item under `love` (opt-out).
        _ = try temporary.store.save(
            Capture(content: .text("Finalized post"), title: "Finalized"),
            reaction: like,
            method: .clipboard,
            date: activatedAt.addingTimeInterval(60)
        )
        let pendingPlaceholder = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/p/1")!), title: "PendingMedia"),
            reaction: like,
            method: .browserExtension,
            date: activatedAt.addingTimeInterval(120)
        )
        let fingerprint = try temporary.store.placeholderFingerprint(of: pendingPlaceholder)
        try queue.enqueue(
            PendingMediaJob(
                storePath: NativeMessagingHost.storePath(of: temporary.store.rootDirectory),
                reactionIdentifier: like.id,
                placeholderItemIdentifier: pendingPlaceholder.id,
                placeholderFingerprint: fingerprint,
                captureDateMilliseconds: pendingPlaceholder.captureDate.unixMilliseconds,
                method: .browserExtension,
                downloads: [
                    PendingMediaJob.Download(mediaRawValue: BrowserMedia.image.rawValue, url: URL(string: "https://cdn.example.com/1.png")!),
                ],
                replacesPlaceholder: true,
                enqueuedAtMilliseconds: Date().unixMilliseconds
            )
        )
        _ = try temporary.store.save(
            Capture(content: .text("Opt-out post"), title: "OptOut"),
            reaction: love,
            method: .clipboard,
            date: activatedAt.addingTimeInterval(60)
        )

        let (stream, continuation) = AsyncStream<[ReplicaDeliveryReport]>.makeStream()
        let coordinator = ReplicaAutoSyncCoordinator(
            store: temporary.store,
            bindingStore: bindingStore,
            journal: journal,
            pendingQueueProvider: { _ in queue },
            debounceNanoseconds: 30_000_000, // 30ms for fast deterministic test
            onCompleted: { reports in continuation.yield(reports) }
        )

        // Rapid burst of 3 notifications must coalesce into a single delivery pass.
        await coordinator.notify(.captureCompleted(reactionID: like.id))
        await coordinator.notify(.captureCompleted(reactionID: like.id))
        await coordinator.notify(.captureCompleted(reactionID: love.id))

        var firstBatch: [ReplicaDeliveryReport] = []
        for await reports in stream {
            firstBatch = reports
            break
        }
        // Only opt-in `like` replica ran; opt-out `love` replica did NOT run!
        #expect(firstBatch.count == 1)
        #expect(firstBatch[0].bindingID == optInBinding.bindingID)
        #expect(firstBatch[0].replicatedCount == 1) // Only finalized item replicated; pending media skipped!
        #expect(journal.ledgerEntries(for: temporary.store.identity, bindingID: optOutBinding.bindingID).isEmpty)

        // Now simulate volume disconnect, new capture while offline, then reconnect + volumeMounted!
        let savedBackup = temporary.directory.appending(path: "OptInBackup", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: optInDir, to: savedBackup)
        _ = try temporary.store.save(
            Capture(content: .text("Captured while drive unplugged"), title: "WhileOffline"),
            reaction: like,
            method: .clipboard,
            date: activatedAt.addingTimeInterval(180)
        )
        // Capture notification while offline skips quietly without errors.
        let offlineReports = await coordinator.flushNow()
        #expect(offlineReports.isEmpty)

        // Reconnect the drive and emit volumeMounted trigger!
        try FileManager.default.moveItem(at: savedBackup, to: optInDir)
        await coordinator.notify(.volumeMounted(volumePath: optInDir.nativePath))
        var mountBatch: [ReplicaDeliveryReport] = []
        for await reports in stream {
            mountBatch = reports
            break
        }
        #expect(mountBatch.count == 1)
        #expect(mountBatch[0].replicatedCount == 1)
        #expect(journal.ledgerEntries(for: temporary.store.identity, bindingID: optInBinding.bindingID).count == 2)
        await coordinator.stop()
    }

    @Test func cliReplicateVerifyAndRepairExitCodesAndJSONOutput() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = Reaction.standard[0]
        let activatedAt = Date(timeIntervalSince1970: 1_700_000_000)

        let destDir = temporary.directory.appending(path: "CLIReplica", directoryHint: .isDirectory)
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

        _ = try temporary.store.save(
            Capture(content: .text("CLI replica item"), title: "CLIItem"),
            reaction: like,
            method: .clipboard,
            date: activatedAt.addingTimeInterval(60)
        )

        let rootDir = temporary.store.rootDirectory

        func runCLI(_ args: [String]) throws -> (Int32, String, String) {
            let outPipe = Pipe()
            let errPipe = Pipe()
            let code = StoreCommand.run(
                arguments: ["like-button-host"] + args,
                rootBindingStore: bindingStore,
                replicaJournal: journal,
                storeDirectory: { (rootDir, false) },
                input: Pipe().fileHandleForReading,
                output: outPipe.fileHandleForWriting,
                errorOutput: errPipe.fileHandleForWriting
            )
            try outPipe.fileHandleForWriting.close()
            try errPipe.fileHandleForWriting.close()
            let out = String(decoding: try outPipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
            let err = String(decoding: try errPipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
            return (code, out, err)
        }

        // Before initial sync, --verify reports DRIFT (1 pending) and exits 1.
        let (beforeCode, beforeJSON, _) = try runCLI(["replicate", "--verify", "--json"])
        #expect(beforeCode == 1)
        let beforeReports = try JSONDecoder().decode([ReplicaDriftReport].self, from: Data(beforeJSON.utf8))
        #expect(beforeReports.count == 1)
        #expect(beforeReports[0].pendingCount == 1)

        // Deliver via CLI.
        let (deliverCode, _, _) = try runCLI(["replicate"])
        #expect(deliverCode == 0)

        // Now --verify exits 0 with VERIFIED.
        let (cleanCode, cleanText, _) = try runCLI(["replicate", "--verify"])
        #expect(cleanCode == 0)
        #expect(cleanText.contains("VERIFIED"))

        // Corrupt replica copy -> --verify exits 1 -> --repair --dry-run plans repair -> --repair fixes non-destructively!
        let entry = try #require(journal.ledgerEntries(for: temporary.store.identity, bindingID: binding.bindingID).first)
        let replicaFile = binding.targetDirectory.appending(path: entry.destinationFileName)
        try Data("externally altered".utf8).write(to: replicaFile)

        let (driftCode, driftText, _) = try runCLI(["replicate", "--verify"])
        #expect(driftCode == 1)
        #expect(driftText.contains("1 changed"))

        let (dryRepairCode, dryRepairText, _) = try runCLI(["replicate", "--repair", "--dry-run"])
        #expect(dryRepairCode == 0)
        #expect(dryRepairText.contains("Planned repair 1"))
        #expect(dryRepairText.contains("Preserved drifted files untouched"))

        let (repairCode, repairJSON, _) = try runCLI(["replicate", "--repair", "--json"])
        #expect(repairCode == 0)
        let repairReports = try JSONDecoder().decode([ReplicaRepairReport].self, from: Data(repairJSON.utf8))
        #expect(repairReports.count == 1)
        #expect(repairReports[0].repairedChangedCount == 1)
        #expect(repairReports[0].preservedDriftedFiles == [entry.destinationFileName])

        // Verify original modified file is still intact and --verify now passes (exit 0)!
        #expect(try String(decoding: Data(contentsOf: replicaFile), as: UTF8.self) == "externally altered")
        let (finalCode, finalText, _) = try runCLI(["replicate", "--verify"])
        #expect(finalCode == 0)
        #expect(finalText.contains("VERIFIED"))
    }
}
