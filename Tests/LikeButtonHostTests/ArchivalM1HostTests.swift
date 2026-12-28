// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
@testable import LikeButtonHost
import Testing

/// M0-tail and M1 Host tests:
/// - Cross-process `ExternalReactionGenerationLedger` preventing stale commits after withdrawal
/// - Privacy-safe `CaptureReceiptLog` (`StoreID` isolation, session-local fallback when unresolved,
///   scrub on withdrawal, zero filenames/clipboard/Discord-token leakage)
/// - `PendingMediaQueue` durable Application Support path & legacy Caches migration
/// - `MediaArchiveCoordinator` bounded backoff on unavailable store
/// - `ModelContextServer` unreadable reaction count reporting (never collapsing to 0)
/// - CLI `status` (with `--detailed` and `--json`) and rejection of removed `inspect`
/// - `HostState.sitePreservationTiers` with zero host paths
@Suite struct ArchivalM1HostTests {
    private static let minimalPNG = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
    ])

    @Test func crossProcessGenerationLedgerPreventsStaleRecordAfterWithdrawal() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let rates = ReactionRateFile(url: temporary.directory.appending(path: "rates.json"))
        let ledger = ExternalReactionGenerationLedger(file: temporary.directory.appending(path: "reaction-generations.json"))
        let receiptLog = CaptureReceiptLog(file: temporary.directory.appending(path: "capture-receipts.json"))

        let postURL = "https://x.com/ada/status/777888999"
        let mediaURL = "https://pbs.twimg.com/media/slow.jpg"

        let downloadStarted = AsyncStream<Void>.makeStream()
        let resumeDownload = AsyncStream<Void>.makeStream()

        // Dispatcher A simulates Chromium native host with a slow download.
        let processA = BrowserRequestDispatcher(
            store: temporary.store,
            settings: settings,
            downloader: MediaDownloader(download: { _ in
                downloadStarted.continuation.yield()
                for await _ in resumeDownload.stream { break }
                return .downloaded(.image(Self.minimalPNG, typeIdentifier: "public.png"))
            }),
            rates: rates,
            application: nil,
            receiptLog: receiptLog,
            generationLedger: ledger
        )

        // Dispatcher B simulates a separate process (e.g. Safari bridge) sharing only on-disk state.
        let processB = BrowserRequestDispatcher(
            store: ItemStore(rootDirectory: temporary.store.rootDirectory),
            settings: settings,
            downloader: MediaDownloader(download: { _ in .transportError }),
            rates: rates,
            application: nil,
            receiptLog: receiptLog,
            generationLedger: ledger
        )

        let recordTask = Task {
            await processA.dispatch(BrowserRequest(payload: .recordExternalReaction(
                externalReaction: ExternalReaction.likeOnX.rawValue,
                url: postURL,
                title: "Slow download post",
                pageURL: postURL,
                pageTitle: nil,
                media: [.init(kind: .image, url: mediaURL)],
                text: "Post body"
            )))
        }

        // Wait until Process A has stamped its generation and started downloading.
        for await _ in downloadStarted.stream { break }

        // Process B withdraws the reaction before Process A finishes downloading.
        let withdrawReply = await processB.dispatch(BrowserRequest(payload: .withdrawExternalReaction(
            externalReaction: ExternalReaction.likeOnX.rawValue,
            url: postURL,
            title: nil,
            pageURL: nil,
            pageTitle: nil
        )))
        #expect(withdrawReply.ok)
        #expect(withdrawReply.removed == 0)

        // Release Process A's download; it must see the newer cross-process generation and abort.
        resumeDownload.continuation.yield()
        let recordReply = await recordTask.value
        #expect(recordReply.ok)
        #expect(recordReply.saved == nil)
        #expect(try temporary.store.items().isEmpty)

        let storePath = NativeMessagingHost.storePath(of: temporary.store.rootDirectory)
        let receipts = receiptLog.receipts(storeID: temporary.store.identity, sessionKey: storePath)
        #expect(receipts.contains { $0.outcome == .superseded })
    }

    @Test func captureReceiptLogIsolatesByStoreIDScrubsOnWithdrawAndNeverLeaksSensitiveText() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let rates = ReactionRateFile(url: temporary.directory.appending(path: "rates.json"))
        let receiptFile = temporary.directory.appending(path: "capture-receipts.json")
        let receiptLog = CaptureReceiptLog(file: receiptFile)

        // Unresolved store (storeID == nil) must stay strictly session-local and never touch disk.
        let sessionReceipt = CaptureReceipt(
            method: .clipboard,
            reactionID: ReactionID("heart"),
            itemKind: "text",
            itemCount: 1,
            outcome: .saved
        )
        receiptLog.append(sessionReceipt, storeID: nil, sessionKey: "/tmp/unresolved-store")
        #expect(!FileManager.default.fileExists(atPath: receiptFile.nativePath))
        #expect(receiptLog.receipts(storeID: nil, sessionKey: "/tmp/unresolved-store").count == 1)
        #expect(receiptLog.receipts(storeID: nil, sessionKey: "/tmp/different-store").isEmpty)

        // Verified store persists receipts, contains zero sensitive strings, and scrubs on withdraw.
        let secretClipboard = "TOP_SECRET_PASSPHRASE_42"
        let signedToken = "ex=67a0b1c2&is=679f6042&hm=deadbeefcafebabe"
        let postURL = "https://x.com/ada/status/123987654"
        let dispatcher = BrowserRequestDispatcher(
            store: temporary.store,
            settings: settings,
            downloader: MediaDownloader(download: { _ in .downloaded(.image(Self.minimalPNG, typeIdentifier: "public.png")) }),
            rates: rates,
            application: nil,
            receiptLog: receiptLog
        )

        let saveReply = await dispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: "heart",
            kind: .text,
            url: nil,
            title: secretClipboard,
            text: secretClipboard,
            pageURL: "https://cdn.discordapp.com/attachments/1/2/pic.png?\(signedToken)",
            pageTitle: secretClipboard
        )))
        #expect(saveReply.ok)

        let recordReply = await dispatcher.dispatch(BrowserRequest(payload: .recordExternalReaction(
            externalReaction: ExternalReaction.likeOnX.rawValue,
            url: postURL,
            title: "Will be withdrawn",
            pageURL: postURL,
            pageTitle: nil,
            media: [.init(kind: .image, url: "https://pbs.twimg.com/media/pic.jpg")],
            text: nil
        )))
        #expect(recordReply.ok)

        let storePath = NativeMessagingHost.storePath(of: temporary.store.rootDirectory)
        let beforeWithdraw = receiptLog.receipts(storeID: temporary.store.identity, sessionKey: storePath)
        #expect(beforeWithdraw.count == 2)

        // Inspect raw JSON on disk to verify zero sensitive leaks.
        let rawText = try String(contentsOf: receiptFile, encoding: .utf8)
        #expect(!rawText.contains(secretClipboard))
        #expect(!rawText.contains("deadbeefcafebabe"))
        #expect(!rawText.contains("Will be withdrawn"))

        // Withdrawing scrubs the external reaction's receipt while leaving the button save intact.
        let withdrawReply = await dispatcher.dispatch(BrowserRequest(payload: .withdrawExternalReaction(
            externalReaction: ExternalReaction.likeOnX.rawValue,
            url: postURL,
            title: nil,
            pageURL: nil,
            pageTitle: nil
        )))
        #expect(withdrawReply.ok)
        #expect(withdrawReply.removed == 1)

        let afterWithdraw = receiptLog.receipts(storeID: temporary.store.identity, sessionKey: storePath)
        #expect(afterWithdraw.count == 1)
        #expect(afterWithdraw.first?.method == .browserExtension)
    }

    @Test func pendingMediaQueueLivesOutsideCachesAndMediaCoordinatorBacksOffWhenStoreUnavailable() async throws {
        let defaultFile = try #require(PendingMediaQueue.defaultFile(environment: [:]))
        let legacyFile = PendingMediaQueue.legacyCacheFile(environment: [:])
        #expect(defaultFile.nativePath != legacyFile.nativePath)
        #expect(!defaultFile.nativePath.contains("/Caches/"))

        let temporary = try TemporaryStore()
        let queueFile = temporary.directory.appending(path: "pending-media.json")
        let queue = PendingMediaQueue(file: queueFile)
        let missingStorePath = temporary.directory.appending(path: "missing-store", directoryHint: .isDirectory).nativePath
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        try queue.enqueue(PendingMediaJob(
            storePath: missingStorePath,
            reactionIdentifier: ReactionID("heart"),
            placeholderItemIdentifier: ItemID("heart/missing.webloc"),
            placeholderFingerprint: nil,
            captureDateMilliseconds: now.unixMilliseconds,
            method: .browserExtension,
            downloads: [.init(mediaRawValue: "image", url: URL(string: "https://example.com/a.png")!)],
            enqueuedAtMilliseconds: now.unixMilliseconds
        ), now: now)

        let recordedDelay = AsyncStream<TimeInterval>.makeStream()
        let coordinator = MediaArchiveCoordinator(
            queue: queue,
            downloader: MediaDownloader(download: { _ in .transportError }),
            clock: { now },
            wait: { delay in
                recordedDelay.continuation.yield(delay)
                throw CancellationError()
            }
        )
        await coordinator.requestDrain(storePath: missingStorePath)
        var observed: TimeInterval?
        for await delay in recordedDelay.stream {
            observed = delay
            break
        }
        await coordinator.stop()
        #expect((observed ?? 0) >= MediaArchiveCoordinator.unavailableStoreRetryDelay)
    }

    @Test func modelContextServerReportsUnreadableReactionInsteadOfZero() throws {
        #if os(macOS) || os(Linux)
        guard geteuid() != 0 else { return }
        let temporary = try TemporaryStore()
        let like = try #require(temporary.store.reactions().first)
        let folder = temporary.store.folder(of: like)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.nativePath)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.nativePath) }

        let server = ModelContextServer(store: temporary.store, version: "1.0.0")
        let call = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"reactions","arguments":{}}}"#
        let replyData = try #require(server.reply(to: Data(call.utf8)))
        let envelope = try #require(JSONSerialization.jsonObject(with: replyData) as? [String: Any])
        let result = try #require(envelope["result"] as? [String: Any])
        let structured = try #require(result["structuredContent"] as? [String: Any])
        let reactions = try #require(structured["reactions"] as? [[String: Any]])
        let likeSummary = try #require(reactions.first {
            ($0["identifier"] as? String) == like.id.rawValue || ($0["title"] as? String) == like.title
        })
        #expect(likeSummary["itemCount"] == nil)
        #expect((likeSummary["unreadableReason"] as? String)?.isEmpty == false)
        #endif
    }

    @Test func storeCommandStatusDetailedEmitsThreeClassCustodyAndRejectsInspect() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = try #require(temporary.store.reactions().first)
        let saved = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/incomplete")!), title: "Incomplete"),
            reaction: like,
            method: .browserExtension
        )
        let fp = try temporary.store.placeholderFingerprint(of: saved)
        _ = try temporary.store.markMediaNotFetched(
            saved.id, reaction: like.id, fingerprint: fp,
            addresses: [URL(string: "https://cdn.example.com/missing.jpg")!]
        )

        let rootDirectory = temporary.store.rootDirectory
        func runCommand(_ args: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
            let outPipe = Pipe()
            let errPipe = Pipe()
            let status = StoreCommand.run(
                arguments: ["like-button-host"] + args + ["--store", rootDirectory.nativePath],
                storeDirectory: { HostSettingsStore.explicitStoreLocation(rootDirectory) },
                input: FileHandle.nullDevice,
                output: outPipe.fileHandleForWriting,
                errorOutput: errPipe.fileHandleForWriting
            )
            try outPipe.fileHandleForWriting.close()
            try errPipe.fileHandleForWriting.close()
            let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (status, stdout, stderr)
        }

        let statusText = try runCommand(["status"])
        #expect(statusText.status == 0, "\(statusText.stderr)")
        #expect(statusText.stdout.contains("Incomplete saves: 1"))
        #expect(statusText.stdout.contains("Reactions:"))
        #expect(!statusText.stdout.contains("[Canonical & Durable]"))
        #expect(!statusText.stdout.contains("Site Preservation Contracts:"))

        let statusDetailedText = try runCommand(["status", "--detailed"])
        #expect(statusDetailedText.status == 0, "\(statusDetailedText.stderr)")
        #expect(statusDetailedText.stdout.contains("[Canonical & Durable]"))
        #expect(statusDetailedText.stdout.contains("[Durable Local Configuration]"))
        #expect(statusDetailedText.stdout.contains("[Rebuildable & Disposable]"))
        #expect(statusDetailedText.stdout.contains("Site Preservation Contracts:"))
        #expect(statusDetailedText.stdout.contains(" -> \(temporary.store.folder(of: like).nativePath)"))

        for jsonArgs in [["status", "--detailed", "--json"], ["status", "--json"]] {
            let statusJSON = try runCommand(jsonArgs)
            #expect(statusJSON.status == 0, "\(statusJSON.stderr)")
            let report = try JSONDecoder().decode(StoreCustodyReport.self, from: Data(statusJSON.stdout.utf8))
            #expect(report.totalItems == 1)
            #expect(report.incompleteItemCount == 1)
            #expect(report.siteContracts.count == ExternalReaction.Site.allCases.count)
            let classes = Set(report.locations.map(\.custodyClass))
            #expect(classes == [.canonicalDurable, .durableConfiguration, .rebuildableDisposable])
        }

        #expect(!StoreCommand.isNamed(in: ["like-button-host", "inspect"]))
        #expect(!StoreCommand.usage().contains("  like-button-host inspect "))
        let removedInspect = try runCommand(["inspect"])
        #expect(removedInspect.status == 64)
        #expect(removedInspect.stdout.isEmpty)
    }

    @Test func listReactionsHostStateCarriesSitePreservationTiersWithoutHostPaths() async throws {
        let temporary = try TemporaryStore()
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let rates = ReactionRateFile(url: temporary.directory.appending(path: "rates.json"))
        let dispatcher = BrowserRequestDispatcher(
            store: temporary.store,
            settings: settings,
            downloader: MediaDownloader(download: { _ in .transportError }),
            rates: rates,
            application: nil
        )

        let reply = await dispatcher.dispatch(BrowserRequest(payload: .listReactions(knownRevision: nil)))
        #expect(reply.ok)
        let tiers = try #require(reply.state?.sitePreservationTiers)
        #expect(tiers.count == ExternalReaction.Site.allCases.count)
        #expect(tiers["x"] == PreservationTier.localMediaAndText.rawValue)
        #expect(tiers["youtube"] == PreservationTier.linkOnly.rawValue)
        #expect(tiers["pinterest"] == PreservationTier.localImage.rawValue)

        let encoded = String(data: BrowserRequestDispatcher.encode(reply), encoding: .utf8) ?? ""
        #expect(!encoded.contains(temporary.store.rootDirectory.nativePath))
        #expect(!encoded.contains("/Users/"))
    }
}
