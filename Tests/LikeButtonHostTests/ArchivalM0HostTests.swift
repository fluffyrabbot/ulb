// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
@testable import LikeButtonHost
import Testing

/// M0 correctness prerequisites in `LikeButtonHost`:
/// - `keepsWordsAlongsideMedia` saves post text alongside media on X/Bluesky/Reddit (and manual post saves)
/// - Partial media failures (1 of N) queue retryable images without trashing succeeded media or text,
///   and mark permanent rejections immediately on the anchor item
/// - Replacement retries (`replacesPlaceholder == true`) with mixed outcomes retain remaining retries
///   and carry forward permanent failures onto the newly saved item
/// - All-failed retry batches with mixed permanent + retryable failures commit permanent rejections immediately
/// - Discord trigger-emoji partial failures append a note + set token-free `mediaNotFetchedCount`
/// - `PendingMediaQueue` overflow routes evicted jobs through `giveUp` so placeholders are marked
@Suite struct ArchivalM0HostTests {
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

    @Test func partialExternalMediaFailurePreservesTextQueuesRetryAndMarksPermanentRejection() async throws {
        let temporary = try TemporaryStore()
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let queue = PendingMediaQueue(file: temporary.directory.appending(path: "pending-media.json"))
        let rates = ReactionRateFile(url: temporary.directory.appending(path: "rates.json"))

        let okURL = "https://pbs.twimg.com/media/ok.jpg"
        let retryURL = "https://pbs.twimg.com/media/retry.jpg"
        let rejectedURL = "https://pbs.twimg.com/media/rejected.jpg"
        let postURL = "https://x.com/ada/status/555666777"

        let dispatcher = BrowserRequestDispatcher(
            store: temporary.store,
            settings: settings,
            downloader: MediaDownloader(download: { request in
                switch request.url.absoluteString {
                case okURL: .downloaded(.image(Self.minimalPNG, typeIdentifier: "public.png"))
                case retryURL: .transportError
                case rejectedURL: .invalidFormat
                default: .transportError
                }
            }),
            rates: rates,
            application: nil,
            pendingMediaQueue: queue
        )

        let reply = await dispatcher.dispatch(BrowserRequest(payload: .recordExternalReaction(
            externalReaction: ExternalReaction.likeOnX.rawValue,
            url: postURL,
            title: "Ada on X",
            pageURL: postURL,
            pageTitle: nil,
            media: [
                .init(kind: .image, url: okURL),
                .init(kind: .image, url: retryURL),
                .init(kind: .image, url: rejectedURL),
            ],
            text: "Full post commentary"
        )))
        #expect(reply.ok)
        #expect(reply.saved == "image")

        // Saved both the succeeded image AND the post .txt transcript; permanent failure is marked on anchor.
        let initialItems = try temporary.store.items()
        #expect(initialItems.count == 2)
        let textAnchor = try #require(initialItems.first { $0.payload == .text("Full post commentary") })
        #expect(textAnchor.provenance.mediaNotFetched == [URL(string: rejectedURL)!])
        #expect(textAnchor.provenance.mediaNotFetchedKinds == [rejectedURL: "image"])

        // Retryable missing image is queued in supplement mode (replacesPlaceholder == false).
        let queued = try #require(queue.jobs().first)
        #expect(queued.replacesPlaceholder == false)
        #expect(queued.downloads.map(\.url.absoluteString) == [retryURL])

        // Draining the queue supplements the post without trashing either the .txt transcript or the first image.
        let store = temporary.store
        let coordinator = MediaArchiveCoordinator(
            queue: queue,
            downloader: MediaDownloader(download: { request in
                #expect(request.url.absoluteString == retryURL)
                return .downloaded(.image(Self.minimalPNG, typeIdentifier: "public.png"))
            }),
            allowLoopback: false,
            resolveStore: { _ in store }
        )
        let report = await coordinator.drain()
        #expect(report.upgradedCount == 1)
        #expect(queue.jobs().isEmpty)

        let finalItems = try temporary.store.items()
        #expect(finalItems.count == 3)
        #expect(finalItems.filter { if case .image = $0.payload { true } else { false } }.count == 2)
        #expect(finalItems.contains { $0.payload == .text("Full post commentary") })
    }

    @Test func replacementRetryWithMixedOutcomesRetainsPendingJobAndPermanentRejections() async throws {
        let temporary = try TemporaryStore()
        let queue = PendingMediaQueue(file: temporary.directory.appending(path: "pending-media.json"))
        let like = try #require(temporary.store.reactions().first)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let storePath = NativeMessagingHost.storePath(of: temporary.store.rootDirectory)

        let url1 = URL(string: "https://cdn.example.com/1-succeeds.png")!
        let url2 = URL(string: "https://cdn.example.com/2-retryable.png")!
        let url3 = URL(string: "https://cdn.example.com/3-permanent.png")!
        let placeholder = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/post")!)),
            reaction: like,
            method: .browserExtension
        )
        try queue.enqueue(PendingMediaJob(
            id: "mixed-replace",
            storePath: storePath,
            reactionIdentifier: like.id,
            placeholderItemIdentifier: placeholder.id,
            placeholderFingerprint: try temporary.store.placeholderFingerprint(of: placeholder),
            captureDateMilliseconds: placeholder.captureDate.unixMilliseconds,
            method: .browserExtension,
            downloads: [url1, url2, url3].map { .init(mediaRawValue: "image", url: $0) },
            replacesPlaceholder: true,
            enqueuedAtMilliseconds: now.unixMilliseconds
        ), now: now)

        let store = temporary.store
        let coordinator = MediaArchiveCoordinator(
            queue: queue,
            downloader: MediaDownloader(download: { request in
                switch request.url {
                case url1: .downloaded(.image(Self.minimalPNG, typeIdentifier: "public.png"))
                case url2: .transportError
                case url3: .invalidFormat
                default: .transportError
                }
            }),
            allowLoopback: false,
            resolveStore: { _ in store }
        )

        let report = await coordinator.drain(now: now)
        #expect(report.upgradedCount == 1)

        // Placeholder link was replaced by image 1; permanent rejection (url3) was marked on image 1;
        // retryable image 2 remains queued in supplement mode against image 1!
        let items = try temporary.store.items()
        #expect(items.count == 1)
        let anchor = try #require(items.first)
        #expect(anchor.provenance.mediaNotFetched == [url3])
        #expect(anchor.provenance.mediaNotFetchedKinds == [url3.absoluteString: "image"])
        let remaining = try #require(queue.jobs().first)
        #expect(remaining.replacesPlaceholder == false)
        #expect(remaining.placeholderItemIdentifier == anchor.id)
        #expect(remaining.downloads.map(\.url) == [url2])
    }

    @Test func allFailedRetryBatchCommitsPermanentRejectionsBeforeReschedulingRetryables() async throws {
        let temporary = try TemporaryStore()
        let queue = PendingMediaQueue(file: temporary.directory.appending(path: "pending-media.json"))
        let like = try #require(temporary.store.reactions().first)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let storePath = NativeMessagingHost.storePath(of: temporary.store.rootDirectory)

        let permURL = URL(string: "https://cdn.example.com/permanent.png")!
        let retryURL = URL(string: "https://cdn.example.com/retry.png")!
        let placeholder = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/post")!)),
            reaction: like,
            method: .browserExtension
        )
        try queue.enqueue(PendingMediaJob(
            id: "all-failed-mixed",
            storePath: storePath,
            reactionIdentifier: like.id,
            placeholderItemIdentifier: placeholder.id,
            placeholderFingerprint: try temporary.store.placeholderFingerprint(of: placeholder),
            captureDateMilliseconds: placeholder.captureDate.unixMilliseconds,
            method: .browserExtension,
            downloads: [permURL, retryURL].map { .init(mediaRawValue: "image", url: $0) },
            enqueuedAtMilliseconds: now.unixMilliseconds
        ), now: now)

        let store = temporary.store
        let coordinator = MediaArchiveCoordinator(
            queue: queue,
            downloader: MediaDownloader(download: { request in
                request.url == permURL ? .invalidFormat : .transportError
            }),
            allowLoopback: false,
            resolveStore: { _ in store }
        )

        let report = await coordinator.drain(now: now)
        #expect(report.deferredCount == 1)
        let marked = try #require(temporary.store.item(id: placeholder.id)?.item)
        #expect(marked.provenance.mediaNotFetched == [permURL])
        #expect(queue.jobs().first?.downloads.map(\.url) == [retryURL])
    }

    @Test func discordExternalReactionPartialFailureAppendsNoteAndSetsOmittedCountWithoutSignedTokens() async throws {
        let temporary = try TemporaryStore()
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let queue = PendingMediaQueue(file: temporary.directory.appending(path: "pending-media.json"))
        let rates = ReactionRateFile(url: temporary.directory.appending(path: "rates.json"))

        let signedURL = "https://cdn.discordapp.com/attachments/111111111111111111/222222222222222222/pic.png?ex=7fffffff&is=60000000&hm=deadbeef"
        let permalink = "https://discord.com/channels/111111111111111111/222222222222222222/333333333333333333"
        let dispatcher = BrowserRequestDispatcher(
            store: temporary.store,
            settings: settings,
            downloader: MediaDownloader(download: { _ in .httpError(404) }),
            rates: rates,
            application: nil,
            pendingMediaQueue: queue
        )

        let reply = await dispatcher.dispatch(BrowserRequest(payload: .recordExternalReaction(
            externalReaction: ExternalReaction.saveOnDiscord.rawValue,
            url: permalink,
            title: "Alice in #general",
            pageURL: permalink,
            pageTitle: "#general",
            media: [.init(kind: .image, url: signedURL)],
            text: "Check this screenshot"
        )))
        #expect(reply.ok)
        #expect(queue.jobs().isEmpty)
        let saved = try #require(try temporary.store.items().first)
        if case .text(let body) = saved.payload {
            #expect(body.contains("Check this screenshot"))
            #expect(body.contains("1 Discord attachment could not be downloaded"))
            #expect(!body.contains("hm=deadbeef"))
        } else {
            Issue.record("Expected Discord message text with attachment failure note")
        }
        #expect(saved.provenance.mediaNotFetched == nil)
        #expect(saved.provenance.mediaNotFetchedCount == 1)
    }

    @Test func queueOverflowEvictsOldestJobViaGiveUpSoPlaceholderIsMarked() async throws {
        let temporary = try TemporaryStore()
        let queue = PendingMediaQueue(file: temporary.directory.appending(path: "pending-media.json"))
        let like = try #require(temporary.store.reactions().first)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let storePath = NativeMessagingHost.storePath(of: temporary.store.rootDirectory)

        let firstURL = URL(string: "https://cdn.example.com/evicted-0.png")!
        let firstPlaceholder = try temporary.store.save(
            Capture(content: .link(firstURL)), reaction: like, method: .browserExtension
        )
        let firstFingerprint = try temporary.store.placeholderFingerprint(of: firstPlaceholder)
        try queue.enqueue(PendingMediaJob(
            id: "job-0",
            storePath: storePath,
            reactionIdentifier: like.id,
            placeholderItemIdentifier: firstPlaceholder.id,
            placeholderFingerprint: firstFingerprint,
            captureDateMilliseconds: firstPlaceholder.captureDate.unixMilliseconds,
            method: .browserExtension,
            downloads: [.init(mediaRawValue: "image", url: firstURL)],
            enqueuedAtMilliseconds: now.unixMilliseconds
        ), now: now)

        // Fill up to maximumJobCount + 1 so job-0 overflows and moves to givenUpJobs.
        for index in 1...PendingMediaQueue.maximumJobCount {
            try queue.enqueue(PendingMediaJob(
                id: "job-\(index)",
                storePath: storePath,
                reactionIdentifier: like.id,
                placeholderItemIdentifier: ItemID("👍 Like/fake-\(index).webloc"),
                placeholderFingerprint: nil,
                captureDateMilliseconds: now.unixMilliseconds,
                method: .browserExtension,
                downloads: [.init(mediaRawValue: "image", url: URL(string: "https://cdn.example.com/\(index).png")!)],
                enqueuedAtMilliseconds: now.unixMilliseconds
            ), now: now)
        }

        #expect(queue.jobs().count == PendingMediaQueue.maximumJobCount)
        #expect(queue.givenUpJobs().contains { $0.id == "job-0" })

        let store = temporary.store
        let coordinator = MediaArchiveCoordinator(
            queue: queue,
            downloader: MediaDownloader(download: { _ in .transportError }),
            allowLoopback: false,
            resolveStore: { _ in store }
        )
        let report = await coordinator.drain(now: now)
        #expect(report.givenUpCount >= 1)
        let marked = try #require(temporary.store.item(id: firstPlaceholder.id)?.item)
        #expect(marked.provenance.mediaNotFetched == [firstURL])
        #expect(marked.provenance.mediaNotFetchedKinds == [firstURL.absoluteString: "image"])
    }
}
