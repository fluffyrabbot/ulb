// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore
@testable import LikeButtonHost

@Suite struct Wave2TruthfulnessAndRetryTests {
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

    @Test func browserReplyIncludesCaptureSummaryForPartialAndQueuedPostCaptures() async throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let queue = PendingMediaQueue(file: temporary.directory.appending(path: "pending-media.json"))
        let goodURL = URL(string: "https://pbs.twimg.com/media/good.png")!
        let retryURL = URL(string: "https://pbs.twimg.com/media/retry.png")!
        let permanentURL = URL(string: "https://pbs.twimg.com/media/gone.png")!

        let downloader = MediaDownloader(
            download: { download in
                if download.url == goodURL {
                    return .downloaded(.image(Self.minimalPNG, typeIdentifier: "public.png"))
                }
                if download.url == retryURL {
                    return .transportError
                }
                return .httpError(404)
            }
        )
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let dispatcher = BrowserRequestDispatcher(
            store: temporary.store,
            settings: settings,
            downloader: downloader,
            rates: ReactionRateFile(url: temporary.directory.appending(path: "rates.json")),
            application: nil,
            pendingMediaQueue: queue
        )

        let payload: [String: Any] = [
            "version": 2,
            "action": "save",
            "reaction": like.id.rawValue,
            "kind": "post",
            "url": "https://x.com/alice/status/12345",
            "pageURL": "https://x.com/alice/status/12345",
            "text": "Post body",
            "media": [
                ["kind": "image", "url": goodURL.absoluteString],
                ["kind": "image", "url": retryURL.absoluteString],
                ["kind": "image", "url": permanentURL.absoluteString],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let reply = await dispatcher.dispatch(message: data)

        #expect(reply.ok)
        let summary = try #require(reply.captureSummary)
        #expect(summary.outcome == BrowserRequestDispatcher.CaptureOutcome.partialFailure.rawValue)
        #expect(summary.savedCount == 2) // 1 image + 1 post text
        #expect(summary.queuedMediaCount == 1)
        #expect(summary.failedMediaCount == 1)
    }

    @Test func retryNowBypassesFutureExponentialBackoffImmediately() async throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let placeholder = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/post/7")!), title: "Retryable"),
            reaction: like,
            method: .browserExtension
        )
        let fingerprint = try temporary.store.placeholderFingerprint(of: placeholder)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let mediaURL = URL(string: "https://cdn.example.com/photo.png")!
        let queue = PendingMediaQueue(file: temporary.directory.appending(path: "pending-media.json"))

        let job = PendingMediaJob(
            storePath: NativeMessagingHost.storePath(of: temporary.store.rootDirectory),
            reactionIdentifier: like.id,
            placeholderItemIdentifier: placeholder.id,
            placeholderFingerprint: fingerprint,
            captureDateMilliseconds: placeholder.captureDate.unixMilliseconds,
            method: .browserExtension,
            downloads: [
                PendingMediaJob.Download(mediaRawValue: BrowserMedia.image.rawValue, url: mediaURL),
            ],
            replacesPlaceholder: true,
            enqueuedAtMilliseconds: now.unixMilliseconds,
            attempts: 1,
            // Backed off 5 minutes in the future.
            nextAttemptMilliseconds: now.addingTimeInterval(300).unixMilliseconds
        )
        try queue.enqueue(job, now: now)
        #expect(queue.dueJobs(now: now).isEmpty)

        // Calling retryNow(jobID:) makes that specific job immediately due and upgrades it!
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let store = temporary.store
        let coordinator = MediaArchiveCoordinator(
            queue: queue,
            downloader: MediaDownloader(download: { _ in .downloaded(.image(Self.minimalPNG, typeIdentifier: "public.png")) }),
            resolveStore: { _ in store },
            onItemsDidChange: { _, _ in continuation.yield(()) },
            clock: { now }
        )
        await coordinator.retryNow(jobID: job.id, storePath: temporary.store.rootDirectory.nativePath)
        var didUpgrade = false
        for await _ in stream {
            didUpgrade = true
            break
        }
        #expect(didUpgrade)
        #expect(queue.jobs().isEmpty)
        let items = try temporary.store.items()
        #expect(items.count == 1)
        if case .image = items[0].payload {
            // Upgraded from link placeholder immediately despite 300s backoff.
        } else {
            Issue.record("Expected upgraded image item, got \(items[0].payload)")
        }
    }

    @Test func storeCustodyBuilderReportsSeparatePrimaryMountedAndReplicaByteTotals() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let love = Reaction.standard[1]
        let primaryPayload = String(repeating: "P", count: 512)
        _ = try temporary.store.save(
            Capture(content: .text(primaryPayload), title: "Primary"),
            reaction: like,
            method: .clipboard
        )

        let mountedDir = temporary.directory.appending(path: "ExternalPhotos", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mountedDir, withIntermediateDirectories: true)
        let mountedBytes = Data(repeating: 0x4D, count: 2048)
        try mountedBytes.write(to: mountedDir.appending(path: "photo.bin"))

        let bindingID = RootBindingID.generate()
        defer { RootIOExecutor.shared.retire(bindingID: bindingID) }
        let binding = MountedRootBinding(
            bindingID: bindingID,
            generation: 1,
            reactionID: love.id,
            rootDirectory: mountedDir,
            capabilities: .readOnlyLibrary
        )
        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: nil,
            mountedRoots: [binding]
        )

        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let report = StoreCustodyBuilder.build(
            store: store,
            settings: settings,
            queue: PendingMediaQueue(file: temporary.directory.appending(path: "queue.json")),
            receiptLog: CaptureReceiptLog(file: temporary.directory.appending(path: "receipts.json"))
        )

        let primaryLoc = try #require(report.locations.first { $0.id == "canonical-store" })
        let mountedLoc = try #require(report.locations.first { $0.id == "mounted-library-\(bindingID.rawValue)" })

        #expect(primaryLoc.itemCount == 1)
        #expect(primaryLoc.byteCount == Int64(primaryPayload.utf8.count))
        #expect(mountedLoc.itemCount == 1)
        #expect(mountedLoc.byteCount == Int64(mountedBytes.count))
        #expect(mountedLoc.exists)
        #expect(report.totalBytes == primaryLoc.byteCount + mountedLoc.byteCount)
    }

    @Test func cliSearchWarnsOnStderrWhenMountedExternalRootIsOffline() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        _ = try temporary.store.save(
            Capture(content: .text("Local needle item"), title: "Local Needle"),
            reaction: like,
            method: .clipboard
        )
        try temporary.store.establishIdentity()

        let missingMount = temporary.directory.appending(path: "DisconnectedDrive", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: missingMount, withIntermediateDirectories: true)
        let bindings = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let attached = try bindings.attachLibrary(
            directory: missingMount,
            to: temporary.store.identity,
            primaryStoreDirectory: temporary.store.rootDirectory,
            projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)]
        )
        defer {
            RootIOExecutor.shared.retire(bindingID: attached.bindingID)
        }
        // Disconnect the mounted folder after adoption.
        try FileManager.default.removeItem(at: missingMount)

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let rootDir = temporary.store.rootDirectory
        let status = StoreCommand.run(
            arguments: ["like-button-host", "search", "needle"],
            rootBindingStore: bindings,
            storeDirectory: { (rootDir, false) },
            input: Pipe().fileHandleForReading,
            output: stdoutPipe.fileHandleForWriting,
            errorOutput: stderrPipe.fileHandleForWriting
        )
        try stdoutPipe.fileHandleForWriting.close()
        try stderrPipe.fileHandleForWriting.close()

        let stdoutText = String(decoding: try stdoutPipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        let stderrText = String(decoding: try stderrPipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)

        #expect(status == 0)
        #expect(stdoutText.contains("Local Needle"))
        #expect(stderrText.contains("Warning: search results may be incomplete"))
        #expect(stderrText.contains(attached.bindingID.rawValue))
    }
}
