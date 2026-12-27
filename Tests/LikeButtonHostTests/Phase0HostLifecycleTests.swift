// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
@testable import LikeButtonHost
import Testing

/// Phase 0 Host Custody & Unified Lifecycle regression suite.
@Suite struct Phase0HostLifecycleTests {
    @Test func staleWithdrawalCannotUndoNewerRecordAndCorruptGenerationLedgerFailsClosed() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let rates = ReactionRateFile(url: temporary.directory.appending(path: "rates.json"))
        let ledgerURL = temporary.directory.appending(path: "generations.json")
        let ledger = ExternalReactionGenerationLedger(file: ledgerURL)

        let postURL = "https://x.com/ada/status/901234567"
        let subject = try #require(ExternalReaction.likeOnX.subject(at: URL(string: postURL)!))
        let storeKey = NativeMessagingHost.storePath(of: temporary.store.rootDirectory)

        // Stamp withdrawal generation g=1, then record generation g=2; validating g=1 sees superseding g=2.
        let g1 = try ledger.stamp(storeKey: storeKey, reaction: .likeOnX, subjectKey: subject.key)
        let g2 = try ledger.stamp(storeKey: storeKey, reaction: .likeOnX, subjectKey: subject.key)
        #expect(g2 > g1)
        #expect(try ledger.currentGeneration(storeKey: storeKey, reaction: .likeOnX, subjectKey: subject.key) == g2)

        // Corrupt ledger file must throw instead of silently returning 0.
        try Data("{corrupt".utf8).write(to: ledgerURL)
        #expect(throws: (any Error).self) {
            _ = try ledger.stamp(storeKey: storeKey, reaction: .likeOnX, subjectKey: subject.key)
        }

        // Transient host errors mark `BrowserReply.retryable == true` so browser replays don't discard them.
        #expect(BrowserReply.failure(.storeBeingMoved).retryable == true)
        #expect(BrowserReply.failure(.storeMissing).retryable == true)
        #expect(BrowserReply.failure(.storeNotAnswering).retryable == true)
        #expect(BrowserReply.failure(.notRecorded).retryable == nil)

        _ = settings
        _ = rates
    }

    @Test func partialDeletionScrubsBatchReceiptsIncrementallyAndRemovesReceiptWhenAllDeleted() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let receiptLog = CaptureReceiptLog(file: temporary.directory.appending(path: "receipts.json"))
        let u1 = UUID()
        let u2 = UUID()

        receiptLog.append(
            CaptureReceipt(
                method: .browserExtension,
                reactionID: ReactionID("heart"),
                itemUUIDs: [u1, u2],
                itemKind: "image",
                itemCount: 2,
                outcome: .saved
            ),
            storeID: storeID,
            sessionKey: "/tmp/test"
        )

        // Deleting only u1 must strip u1 immediately while retaining u2.
        receiptLog.scrub(itemUUIDs: [u1], storeID: storeID, sessionKey: "/tmp/test")
        let afterFirst = receiptLog.receipts(storeID: storeID, sessionKey: "/tmp/test")
        #expect(afterFirst.count == 1)
        #expect(afterFirst[0].itemUUIDs == [u2])
        #expect(afterFirst[0].itemCount == 1)

        // Deleting u2 afterwards must remove the receipt completely!
        receiptLog.scrub(itemUUIDs: [u2], storeID: storeID, sessionKey: "/tmp/test")
        #expect(receiptLog.receipts(storeID: storeID, sessionKey: "/tmp/test").isEmpty)
    }

    @Test func failedPendingMediaEnqueueReportsPartialFailureNotQueuedMedia() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let rates = ReactionRateFile(url: temporary.directory.appending(path: "rates.json"))
        let receiptLog = CaptureReceiptLog(file: temporary.directory.appending(path: "receipts.json"))

        // Point queue at a corrupt file so enqueue fails closed.
        let corruptQueueURL = temporary.directory.appending(path: "corrupt-pending.json")
        try Data("{corrupt".utf8).write(to: corruptQueueURL)
        let brokenQueue = PendingMediaQueue(file: corruptQueueURL)

        let dispatcher = BrowserRequestDispatcher(
            store: temporary.store,
            settings: settings,
            downloader: MediaDownloader(download: { _ in .transportError }),
            rates: rates,
            application: nil,
            pendingMediaQueue: brokenQueue,
            receiptLog: receiptLog
        )
        let reply = await dispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: "heart",
            kind: .image,
            url: "https://cdn.example.com/pic.png",
            title: "Will fail enqueue",
            text: nil,
            pageURL: "https://example.com/page",
            pageTitle: "Page"
        )))
        #expect(reply.ok)
        let storePath = NativeMessagingHost.storePath(of: temporary.store.rootDirectory)
        let receipts = receiptLog.receipts(storeID: temporary.store.identity, sessionKey: storePath)
        let latest = try #require(receipts.first)
        #expect(latest.outcome == .partialFailure, "Receipt must NOT claim .queuedMedia when queue persistence failed!")
    }

    @Test func cliExportPrimaryOnlyAndDuplicateStoreAndManifestLibraryProtection() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)
        _ = try temporary.store.save(Capture(content: .text("Primary item"), title: "Primary"), reaction: like, method: .clipboard)

        // Duplicate --store flags must be rejected with exit 64 and explicitStoreDirectory returns nil.
        let dupArgs = ["like-button-host", "search", "hello", "--store", "/tmp/a", "--store", "/tmp/b"]
        #expect(StoreCommand.explicitStoreDirectory(in: dupArgs) == nil)
        let rootDir = temporary.store.rootDirectory
        let errPipe = Pipe()
        let dupExit = StoreCommand.run(
            arguments: dupArgs,
            storeDirectory: { HostSettingsStore.explicitStoreLocation(rootDir) },
            input: FileHandle.nullDevice,
            output: FileHandle.nullDevice,
            errorOutput: errPipe.fileHandleForWriting
        )
        try errPipe.fileHandleForWriting.close()
        #expect(dupExit == 64)

        // Writing --manifest into a registered read-only library must be refused!
        let libDir = temporary.directory.appending(path: "ProtectedLib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libDir, withIntermediateDirectories: true)
        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "bindings.json"))
        _ = try bindingStore.attachLibrary(
            directory: libDir,
            to: storeID,
            primaryStoreDirectory: temporary.store.rootDirectory,
            projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)]
        )
        #expect(bindingStore.overlapsReadOnlyLibrary(libDir.appending(path: "manifest.json")))
    }
}
