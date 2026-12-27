// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
@testable import SafeFetch
@testable import LikeButtonHost
import Testing

@Suite struct MediaArchiveCoordinatorTests {
    private static let minimalValidPNG = Data([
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

    private static func makeWorkspace() throws -> (directory: URL, store: ItemStore, settings: HostSettingsStore, queue: PendingMediaQueue, rates: ReactionRateFile) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ulb-media-queue-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let storeRoot = directory.appending(path: "Store", directoryHint: .isDirectory)
        let trash = directory.appending(path: "Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let store = ItemStore(rootDirectory: storeRoot) { file in
            let destination = trash.appending(path: "\(UUID().uuidString)-\(file.lastPathComponent)")
            try FileManager.default.moveItem(at: file, to: destination)
            return destination
        }
        try store.prepareReactions()
        let settings = HostSettingsStore(file: directory.appending(path: "settings.json"))
        let queue = PendingMediaQueue(file: directory.appending(path: "pending-media.json"))
        let rates = ReactionRateFile(url: directory.appending(path: "rates.json"))
        return (directory, store, settings, queue, rates)
    }

    @Test(arguments: [false, true])
    func permanentDownloadRejectionKeepsTheFallbackWithoutRetry(oversized: Bool) async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let publicAddress = try #require(SafeResolvedAddress(family: .ipv4, bytes: [93, 184, 215, 14]))
        let rejecting = MediaDownloader(download: { request in
            await MediaDownloader.downloadResultLive(
                request, allowLoopback: false, resolveAddresses: { _, _ in [publicAddress] },
                executeHop: { _, onHeaders, onBody in
                    let body = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)
                    let count = oversized ? MediaDownloader.maximumImageSize + 1 : body.count
                    let head = SafeHTTPResponseHead(statusCode: 200, headers: [("Content-Length", String(count))])
                    if try onHeaders(head) == .streamBody { try onBody(body) }
                    return head
                }
            )
        })
        let reaction = try #require(workspace.store.reactions().first)
        func save(using downloader: MediaDownloader, path: String) async -> BrowserReply {
            let dispatcher = BrowserRequestDispatcher(
                store: workspace.store, settings: workspace.settings, downloader: downloader,
                rates: workspace.rates, application: nil, pendingMediaQueue: workspace.queue
            )
            return await dispatcher.dispatch(BrowserRequest(payload: .save(
                reaction: reaction.id.rawValue, kind: .image,
                url: "https://example.com/\(path)", text: nil, pageURL: "https://example.com/gallery", pageTitle: nil
            )))
        }

        let rejectedInline = await save(using: rejecting, path: "inline.png")
        #expect(rejectedInline.saved == "link")
        #expect(workspace.queue.jobs().isEmpty)

        let initialFailure = await save(using: MediaDownloader(download: { _ in .transportError }), path: "deferred.png")
        #expect(initialFailure.saved == "link")
        #expect(workspace.queue.jobs().count == 1)
        let placeholders = try workspace.store.items()
        let changes = Recorder<Reaction>()
        let coordinator = MediaArchiveCoordinator(
            queue: workspace.queue, downloader: rejecting, resolveStore: { _ in workspace.store },
            onItemsDidChange: { _, reaction in changes.record(reaction) }
        )
        let report = await coordinator.drain()
        #expect(report.droppedCount == 1)
        #expect(report.deferredCount == 0)
        #expect(workspace.queue.jobs().isEmpty)
        // A rejected attachment leaves its placeholder where it was, now saying so.
        #expect(try workspace.store.items().map(\.id) == placeholders.map(\.id))
        #expect(report.givenUpCount == 1)
        #expect(changes.values.map(\.id) == [reaction.id])
        let marked = try workspace.store.items().compactMap(\.provenance.mediaNotFetched)
        #expect(marked == [[URL(string: "https://example.com/deferred.png")!]])
    }

    @Test func aDeferredRetryRetainsOnlyTheAttachmentThatCanRecover() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let reaction = try #require(workspace.store.reactions().first)
        let placeholder = try workspace.store.save(
            Capture(content: .text("Fallback")), reaction: reaction, method: .browserExtension
        )
        let invalid = URL(string: "https://example.com/permanent.png")!
        let retryable = URL(string: "https://example.com/transient.png")!
        let now = Date()
        try workspace.queue.enqueue(PendingMediaJob(
            storePath: NativeMessagingHost.storePath(of: workspace.store.rootDirectory),
            reactionIdentifier: reaction.id, placeholderItemIdentifier: placeholder.id,
            placeholderFingerprint: try workspace.store.placeholderFingerprint(of: placeholder),
            captureDateMilliseconds: placeholder.captureDate.unixMilliseconds,
            method: .browserExtension,
            downloads: [invalid, retryable].map { .init(mediaRawValue: "image", url: $0) },
            enqueuedAtMilliseconds: now.unixMilliseconds
        ), now: now)
        let coordinator = MediaArchiveCoordinator(
            queue: workspace.queue,
            downloader: MediaDownloader(download: { request in
                request.url == invalid ? .invalidFormat : .transportError
            }),
            resolveStore: { _ in workspace.store }
        )
        let report = await coordinator.drain(now: now)
        #expect(report.deferredCount == 1)
        let remaining = try #require(workspace.queue.jobs().first)
        #expect(remaining.downloads.map(\.url) == [retryable])
        #expect(remaining.attempts == 1)
        #expect(remaining.nextAttemptMilliseconds == now.addingTimeInterval(PendingMediaQueue.retryDelays[0]).unixMilliseconds)
    }

    /// The stand-in clock says all but `secondsRemaining` of the allowance is spent once the first
    /// candidate has answered. What is left is then measured against the real clock, so it is
    /// long: a remainder of 2 seconds ran out on Windows, where a test under the whole suite
    /// waits longer than that for its turn.
    @Test(arguments: [0, 60])
    func discordCandidateFallbackSpendsOnlyTheRemainingDeadline(secondsRemaining: Int) async throws {
        let allowance = 600
        let url = URL(string: "https://media.discordapp.net/attachments/123456789012345678/234567890123456789/image.png?width=640")!
        let address = try #require(SafeResolvedAddress(family: .ipv4, bytes: [162, 159, 130, 233]))
        let request = BrowserMediaDownload(media: .image, url: url, pageURL: nil, pageTitle: nil)
        let start = ContinuousClock.now
        let times = Recorder<ContinuousClock.Instant>()
        let hops = Recorder<SafeHTTPHopRequest>()
        let result = await MediaDownloader.downloadResultLive(
            request, allowLoopback: false, timeout: TimeInterval(allowance),
            clock: { times.values.last ?? start },
            resolveAddresses: { _, _ in [address] },
            executeHop: { hop, onHeaders, _ in
                hops.record(hop)
                times.record(start.advanced(by: .seconds(allowance - secondsRemaining)))
                let head = SafeHTTPResponseHead(statusCode: 404)
                _ = try onHeaders(head)
                return head
            }
        )
        let recorded = hops.values
        #expect(recorded.first?.url.host() == "cdn.discordapp.com")
        if secondsRemaining == 0 {
            #expect(recorded.count == 1)
            #expect(result == .transportError)
        } else {
            #expect(recorded.count == 2)
            #expect(recorded.last?.url == url)
            #expect((recorded.last?.timeout ?? 0) > 0)
            #expect((recorded.last?.timeout ?? .infinity) <= Double(secondsRemaining))
            #expect(result == .httpError(404))
        }
    }

    @Test func inlineDownloadFallbackEnqueuesAndCoordinatorUpgradesPlaceholderInPlace() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func increment() { lock.withLock { count += 1 } }
        }
        let notifications = Counter()

        let failingDispatcher = BrowserRequestDispatcher(
            store: workspace.store,
            settings: workspace.settings,
            downloader: MediaDownloader { _ in nil },
            rates: workspace.rates,
            application: SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome"),
            pendingMediaQueue: workspace.queue,
            pendingMediaDidChange: { notifications.increment() }
        )

        let defaultReaction = try #require(workspace.store.reactions().first)
        let mediaURL = "https://cdn.example.com/art/sketch.png"
        let pageURL = "https://example.com/gallery"
        let request = BrowserRequest(
            payload: .save(
                reaction: defaultReaction.id.rawValue,
                kind: .image,
                url: mediaURL,
                title: "Sketch",
                text: nil,
                pageURL: pageURL,
                pageTitle: "Gallery",
                media: nil
            )
        )
        let reply = await failingDispatcher.dispatch(request)
        #expect(reply.ok)
        #expect(reply.saved == "link")
        #expect(notifications.count == 1)

        let beforeItems = try workspace.store.items()
        #expect(beforeItems.count == 1)
        let placeholder = try #require(beforeItems.first)
        if case .link(let url) = placeholder.payload {
            #expect(url.absoluteString == mediaURL)
        } else {
            Issue.record("Expected link fallback placeholder before drain")
        }
        #expect(workspace.queue.jobs().count == 1)

        let changedReactions = Counter()
        let coordinator = MediaArchiveCoordinator(
            queue: workspace.queue,
            downloader: MediaDownloader { download in
                #expect(download.url.absoluteString == mediaURL)
                return .image(Self.minimalValidPNG, typeIdentifier: "public.png")
            },
            allowLoopback: false,
            resolveStore: { _ in workspace.store },
            onItemsDidChange: { _, _ in changedReactions.increment() }
        )

        let report = await coordinator.drain()
        #expect(report.upgradedCount == 1)
        #expect(report.droppedCount == 0)
        #expect(report.deferredCount == 0)
        #expect(report.remainingCount == 0)
        #expect(changedReactions.count == 1)
        #expect(workspace.queue.jobs().isEmpty)

        let afterItems = try workspace.store.items()
        #expect(afterItems.count == 1)
        let upgraded = try #require(afterItems.first)
        if case .image = upgraded.payload {
            // Expected upgraded image
        } else {
            Issue.record("Expected placeholder to be upgraded to an image item")
        }
        #expect(upgraded.captureDate.unixMilliseconds == placeholder.captureDate.unixMilliseconds)
        #expect(upgraded.provenance.sourceURL?.absoluteString == mediaURL)
        #expect(upgraded.provenance.pageURL?.absoluteString == pageURL)
        #expect(upgraded.provenance.pageTitle == "Gallery")
        #expect(upgraded.provenance.application?.name == "Google Chrome")
        #expect(upgraded.provenance.method == .browserExtension)
    }

    @Test func externalReactionFallbackUpgradesToImageAndPreservesSubjectDeduplication() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }

        let failingDispatcher = BrowserRequestDispatcher(
            store: workspace.store,
            settings: workspace.settings,
            downloader: MediaDownloader { _ in nil },
            rates: workspace.rates,
            application: SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome"),
            pendingMediaQueue: workspace.queue
        )

        let postURL = "https://x.com/ada/status/1234567890123456789"
        let mediaURL = "https://pbs.twimg.com/media/abc123.jpg"
        let request = BrowserRequest(
            payload: .recordExternalReaction(
                externalReaction: ExternalReaction.likeOnX.rawValue,
                url: postURL,
                title: "Ada on X",
                pageURL: postURL,
                pageTitle: nil,
                media: [BrowserRequest.Media(kind: .image, url: mediaURL)],
                text: "Original post words"
            )
        )
        let reply = await failingDispatcher.dispatch(request)
        #expect(reply.ok)
        #expect(reply.saved == "text")
        #expect(workspace.queue.jobs().count == 1)

        let coordinator = MediaArchiveCoordinator(
            queue: workspace.queue,
            downloader: MediaDownloader { download in
                #expect(download.externalReaction == .likeOnX)
                #expect(download.url.absoluteString == mediaURL)
                return .image(Self.minimalValidPNG, typeIdentifier: "public.png")
            },
            allowLoopback: false,
            resolveStore: { _ in workspace.store }
        )

        let report = await coordinator.drain()
        #expect(report.upgradedCount == 1)
        #expect(report.remainingCount == 0)

        let items = try workspace.store.items()
        #expect(items.count == 2)
        let upgraded = try #require(items.first {
            if case .image = $0.payload { return true }
            return false
        })
        let keptWords = try #require(items.first { $0.payload == .text("Original post words") })
        #expect(upgraded.provenance.externalReaction == ExternalReaction.likeOnX.rawValue)
        #expect(keptWords.provenance.externalReaction == ExternalReaction.likeOnX.rawValue)
        let subject = try #require(ExternalReaction.likeOnX.subject(at: URL(string: postURL)!))
        #expect(workspace.store.isOnRecord(subject, of: .likeOnX))
    }

    @Test func skipsUpgradeWhenUserDeletedOrMovedPlaceholder() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }

        let failingDispatcher = BrowserRequestDispatcher(
            store: workspace.store,
            settings: workspace.settings,
            downloader: MediaDownloader { _ in nil },
            rates: workspace.rates,
            application: nil,
            pendingMediaQueue: workspace.queue
        )

        let defaultReaction = try #require(workspace.store.reactions().first)
        _ = await failingDispatcher.dispatch(BrowserRequest(
            payload: .save(
                reaction: defaultReaction.id.rawValue,
                kind: .image,
                url: "https://cdn.example.com/deleted.png",
                title: "Deleted",
                text: nil,
                pageURL: "https://example.com/",
                pageTitle: nil,
                media: nil
            )
        ))
        let placeholder = try #require(try workspace.store.items().first)
        _ = try workspace.store.remove(placeholder)

        final class FetchSpy: @unchecked Sendable {
            private let lock = NSLock()
            var called = false
            func mark() { lock.withLock { called = true } }
        }
        let spy = FetchSpy()
        let coordinator = MediaArchiveCoordinator(
            queue: workspace.queue,
            downloader: MediaDownloader { _ in
                spy.mark()
                return .image(Self.minimalValidPNG, typeIdentifier: "public.png")
            },
            allowLoopback: false,
            resolveStore: { _ in workspace.store }
        )

        let report = await coordinator.drain()
        #expect(report.upgradedCount == 0)
        #expect(report.droppedCount == 1)
        #expect(report.remainingCount == 0)
        #expect(!spy.called)
        #expect(try workspace.store.items().isEmpty)
    }

    @Test func tamperedQueueUrlsFailClosedBeforeDownloadAttempt() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }

        let like = try #require(workspace.store.reactions().first)
        let placeholder = try workspace.store.save(
            Capture(content: .link(URL(string: "https://example.com/placeholder")!)),
            reaction: like,
            method: .browserExtension
        )

        let now = Date()
        let ssrfJob = PendingMediaJob(
            storePath: NativeMessagingHost.storePath(of: workspace.store.rootDirectory),
            reactionIdentifier: like.id,
            placeholderItemIdentifier: placeholder.id,
            placeholderFingerprint: try workspace.store.placeholderFingerprint(of: placeholder),
            captureDateMilliseconds: placeholder.captureDate.unixMilliseconds,
            method: .browserExtension,
            downloads: [
                PendingMediaJob.Download(mediaRawValue: "image", url: URL(string: "http://127.0.0.1/secret.png")!),
                PendingMediaJob.Download(mediaRawValue: "image", url: URL(string: "http://169.254.169.254/latest/meta-data")!),
                PendingMediaJob.Download(mediaRawValue: "image", url: URL(string: "file:///etc/passwd")!),
            ],
            enqueuedAtMilliseconds: now.unixMilliseconds
        )
        try workspace.queue.enqueue(ssrfJob, now: now)

        let xReaction = try workspace.store.ensureReactionFolder(holding: .likeOnX)
        let xPlaceholder = try workspace.store.save(
            Capture(content: .link(URL(string: "https://x.com/ada/status/999")!)),
            reaction: xReaction,
            method: .externalReaction,
            externalReaction: .likeOnX
        )
        let offCdnJob = PendingMediaJob(
            storePath: NativeMessagingHost.storePath(of: workspace.store.rootDirectory),
            reactionIdentifier: xReaction.id,
            placeholderItemIdentifier: xPlaceholder.id,
            placeholderFingerprint: try workspace.store.placeholderFingerprint(of: xPlaceholder),
            captureDateMilliseconds: xPlaceholder.captureDate.unixMilliseconds,
            method: .externalReaction,
            externalReactionRawValue: ExternalReaction.likeOnX.rawValue,
            subjectURL: URL(string: "https://x.com/ada/status/999")!,
            downloads: [
                PendingMediaJob.Download(
                    mediaRawValue: "image",
                    url: URL(string: "https://evil.example.com/not-twimg.jpg")!,
                    externalReactionRawValue: ExternalReaction.likeOnX.rawValue
                ),
            ],
            enqueuedAtMilliseconds: now.unixMilliseconds
        )
        try workspace.queue.enqueue(offCdnJob, now: now)

        final class FetchSpy: @unchecked Sendable {
            private let lock = NSLock()
            var called = false
            func mark() { lock.withLock { called = true } }
        }
        let spy = FetchSpy()
        let coordinator = MediaArchiveCoordinator(
            queue: workspace.queue,
            downloader: MediaDownloader { _ in
                spy.mark()
                return .image(Self.minimalValidPNG, typeIdentifier: "public.png")
            },
            allowLoopback: false,
            resolveStore: { _ in workspace.store }
        )

        let report = await coordinator.drain(now: now)
        #expect(!spy.called)
        #expect(report.upgradedCount == 0)
        #expect(report.droppedCount == 2)
        #expect(report.remainingCount == 0)
    }

    /// A download that failed is tried again when its retry is due, with nothing saved
    /// or launched meanwhile: once after 15 seconds and again after 60, when it comes.
    @Test func aFailedDownloadIsTriedAgainWhenItsRetryIsDue() async throws {
        final class Clock: @unchecked Sendable {
            private let lock = NSLock()
            private var current = Date(timeIntervalSince1970: 1_750_000_000)
            var now: Date { lock.withLock { current } }
            func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
        }
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let like = try #require(workspace.store.reactions().first)
        let address = URL(string: "https://cdn.example.com/slow.png")!
        let placeholder = try workspace.store.save(Capture(content: .link(address)), reaction: like, method: .browserExtension)
        let clock = Clock()
        let storePath = NativeMessagingHost.storePath(of: workspace.store.rootDirectory)
        try workspace.queue.enqueue(PendingMediaJob(
            storePath: storePath, reactionIdentifier: like.id, placeholderItemIdentifier: placeholder.id,
            placeholderFingerprint: try workspace.store.placeholderFingerprint(of: placeholder),
            captureDateMilliseconds: placeholder.captureDate.unixMilliseconds, method: .browserExtension,
            downloads: [.init(mediaRawValue: "image", url: address)], enqueuedAtMilliseconds: clock.now.unixMilliseconds
        ), now: clock.now)

        let attempts = Recorder<Date>()
        let waits = Recorder<TimeInterval>()
        let (upgrades, upgraded) = AsyncStream.makeStream(of: Void.self)
        let coordinator = MediaArchiveCoordinator(
            queue: workspace.queue,
            downloader: MediaDownloader(download: { _ in
                attempts.record(clock.now)
                return attempts.values.count < 3 ? .transportError : .downloaded(.image(Self.minimalValidPNG, typeIdentifier: "public.png"))
            }),
            resolveStore: { _ in workspace.store },
            onItemsDidChange: { _, _ in upgraded.yield() },
            clock: { clock.now },
            wait: { seconds in
                waits.record(seconds)
                clock.advance(seconds)
            }
        )
        await coordinator.requestDrain(storePath: storePath)
        let timeout = Task {
            try await Task.sleep(for: .seconds(30))
            upgraded.finish()
        }
        var iterator = upgrades.makeAsyncIterator()
        let didUpgrade = await iterator.next() != nil
        timeout.cancel()

        #expect(didUpgrade)
        #expect(waits.values == [15, 60])
        #expect(attempts.values.count == 3)
        #expect(workspace.queue.jobs().isEmpty)
        let items = try workspace.store.items()
        #expect(items.count == 1)
        #expect(items.map(ItemKind.init(of:)) == [.images])
        #expect(await coordinator.nextRetryDate(storePath: storePath) == nil)
        await coordinator.stop()
    }

    @Test func repeatedFailuresBackOffAndEvictAfterMaximumAttempts() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }

        let like = try #require(workspace.store.reactions().first)
        let placeholder = try workspace.store.save(
            Capture(content: .link(URL(string: "https://cdn.example.com/flaky.png")!)),
            reaction: like,
            method: .browserExtension
        )

        let start = Date(timeIntervalSince1970: 1_750_000_000)
        let job = PendingMediaJob(
            storePath: NativeMessagingHost.storePath(of: workspace.store.rootDirectory),
            reactionIdentifier: like.id,
            placeholderItemIdentifier: placeholder.id,
            placeholderFingerprint: try workspace.store.placeholderFingerprint(of: placeholder),
            captureDateMilliseconds: placeholder.captureDate.unixMilliseconds,
            method: .browserExtension,
            downloads: [
                PendingMediaJob.Download(mediaRawValue: "image", url: URL(string: "https://cdn.example.com/flaky.png")!),
            ],
            enqueuedAtMilliseconds: start.unixMilliseconds
        )
        try workspace.queue.enqueue(job, now: start)

        let coordinator = MediaArchiveCoordinator(
            queue: workspace.queue,
            downloader: MediaDownloader { _ in nil },
            allowLoopback: false,
            resolveStore: { _ in workspace.store }
        )

        // Attempt 1 fails -> deferred by 15 seconds.
        let r1 = await coordinator.drain(now: start)
        #expect(r1.deferredCount == 1)
        #expect(r1.remainingCount == 1)
        // Too early -> not due yet.
        let rEarly = await coordinator.drain(now: start.addingTimeInterval(5))
        #expect(rEarly.deferredCount == 0)
        #expect(rEarly.remainingCount == 1)

        // Attempt 2 fails -> deferred by 60 seconds.
        let t2 = start.addingTimeInterval(20)
        let r2 = await coordinator.drain(now: t2)
        #expect(r2.deferredCount == 1)
        #expect(r2.remainingCount == 1)

        // Attempt 3 fails -> hits maximumAttempts (3) and is evicted cleanly.
        let file = workspace.store.fileURL(of: placeholder)
        let bytes = try Data(contentsOf: file)
        let t3 = t2.addingTimeInterval(65)
        let r3 = await coordinator.drain(now: t3)
        #expect(r3.droppedCount == 1)
        #expect(r3.remainingCount == 0)
        #expect(workspace.queue.jobs().isEmpty)

        // The placeholder says what could not be downloaded, its file as it was saved.
        #expect(r3.givenUpCount == 1)
        #expect(workspace.queue.givenUpJobs().isEmpty)
        let marked = try #require(workspace.store.item(id: placeholder.id)?.item)
        #expect(marked.provenance.mediaNotFetched == [URL(string: "https://cdn.example.com/flaky.png")!])
        #expect(try Data(contentsOf: file) == bytes)
    }

    /// A job past its time is given up on by whichever process changes the queue first, as a
    /// browser's host does with its next save; the next drain says so on its placeholder, once
    /// its store is there again, and leaves a placeholder changed since alone.
    @Test func aJobGivenUpOnElsewhereIsSaidOfItsPlaceholderWhenItsStoreIsThere() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let like = try #require(workspace.store.reactions().first)
        let start = Date(timeIntervalSince1970: 1_750_000_000)
        let storePath = NativeMessagingHost.storePath(of: workspace.store.rootDirectory)
        func job(for placeholder: Item, address: URL, at date: Date) throws -> PendingMediaJob {
            PendingMediaJob(
                storePath: storePath, reactionIdentifier: like.id, placeholderItemIdentifier: placeholder.id,
                placeholderFingerprint: try workspace.store.placeholderFingerprint(of: placeholder),
                captureDateMilliseconds: placeholder.captureDate.unixMilliseconds, method: .browserExtension,
                downloads: [.init(mediaRawValue: "image", url: address)], enqueuedAtMilliseconds: date.unixMilliseconds
            )
        }
        let kept = URL(string: "https://cdn.example.com/kept.png")!
        let edited = URL(string: "https://cdn.example.com/edited.png")!
        let untouched = try workspace.store.save(Capture(content: .link(kept)), reaction: like, method: .browserExtension)
        let changed = try workspace.store.save(Capture(content: .text("A post")), reaction: like, method: .browserExtension)
        try workspace.queue.enqueue(job(for: untouched, address: kept, at: start), now: start)
        try workspace.queue.enqueue(job(for: changed, address: edited, at: start), now: start)
        try Data("A post, edited".utf8).write(to: workspace.store.fileURL(of: changed))

        // A day and more later, another save's job comes in and the two are given up on.
        let later = start.addingTimeInterval(PendingMediaQueue.expirationInterval + 60)
        let next = try workspace.store.save(Capture(content: .link(URL(string: "https://example.com/next")!)), reaction: like, method: .browserExtension)
        try workspace.queue.enqueue(job(for: next, address: URL(string: "https://cdn.example.com/next.png")!, at: later), now: later)
        #expect(workspace.queue.jobs().map(\.placeholderItemIdentifier) == [next.id])
        #expect(Set(workspace.queue.givenUpJobs().map(\.placeholderItemIdentifier)) == [untouched.id, changed.id])

        // Its store is not there for now: nothing is said, and nothing is forgotten.
        let away = workspace.directory.appending(path: "Away", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: workspace.store.rootDirectory, to: away)
        let coordinator = MediaArchiveCoordinator(
            queue: workspace.queue, downloader: MediaDownloader { _ in nil }, resolveStore: { _ in workspace.store }
        )
        let whileAway = await coordinator.drain(now: later)
        #expect(whileAway.givenUpCount == 0)
        #expect(workspace.queue.givenUpJobs().count == 2)

        try FileManager.default.moveItem(at: away, to: workspace.store.rootDirectory)
        let report = await coordinator.drain(now: later)
        #expect(report.givenUpCount == 1)
        #expect(workspace.queue.givenUpJobs().isEmpty)
        #expect(workspace.store.item(id: untouched.id)?.item.provenance.mediaNotFetched == [kept])
        #expect(workspace.store.item(id: changed.id)?.item.provenance.mediaNotFetched == nil)
    }

    /// A placeholder names only the addresses a download would have been allowed to fetch,
    /// never one changed on disk to point inward.
    @Test func aPlaceholderNamesOnlyAddressesThatPassTheDownloadChecks() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let like = try #require(workspace.store.reactions().first)
        let start = Date(timeIntervalSince1970: 1_750_000_000)
        let allowed = URL(string: "https://cdn.example.com/photo.png")!
        let placeholder = try workspace.store.save(Capture(content: .link(allowed)), reaction: like, method: .browserExtension)
        try workspace.queue.enqueue(PendingMediaJob(
            id: "inward", storePath: NativeMessagingHost.storePath(of: workspace.store.rootDirectory),
            reactionIdentifier: like.id, placeholderItemIdentifier: placeholder.id,
            placeholderFingerprint: try workspace.store.placeholderFingerprint(of: placeholder),
            captureDateMilliseconds: placeholder.captureDate.unixMilliseconds, method: .browserExtension,
            downloads: [
                .init(mediaRawValue: "image", url: URL(string: "http://127.0.0.1/secret.png")!),
                .init(mediaRawValue: "image", url: allowed),
                .init(mediaRawValue: "image", url: URL(string: "http://192.168.1.1/router.png")!),
            ],
            enqueuedAtMilliseconds: start.unixMilliseconds
        ), now: start)
        try workspace.queue.giveUp(jobID: "inward", now: start)
        let coordinator = MediaArchiveCoordinator(
            queue: workspace.queue, downloader: MediaDownloader { _ in nil }, allowLoopback: false,
            resolveStore: { _ in workspace.store }
        )
        #expect(await coordinator.drain(now: start).givenUpCount == 1)
        #expect(workspace.store.item(id: placeholder.id)?.item.provenance.mediaNotFetched == [allowed])
    }

    /// The jobs given up on are kept in the queue's file, as many as are kept: one an earlier
    /// version wrote, without them, is read as having none.
    @Test func jobsGivenUpOnAreKeptBoundedAndAnEarlierFileReads() throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let start = Date(timeIntervalSince1970: 1_750_000_000)
        func job(_ number: Int) -> PendingMediaJob {
            PendingMediaJob(
                id: "job-\(number)", storePath: "/Store", reactionIdentifier: "like",
                placeholderItemIdentifier: ItemID("👍 Like/\(number).webloc"),
                captureDateMilliseconds: start.unixMilliseconds, method: .browserExtension,
                downloads: [.init(mediaRawValue: "image", url: URL(string: "https://cdn.example.com/\(number).png")!)],
                enqueuedAtMilliseconds: start.unixMilliseconds
            )
        }
        try Data(#"{"version":1,"jobs":[]}"#.utf8).write(to: workspace.queue.file)
        #expect(workspace.queue.jobs().isEmpty)
        #expect(workspace.queue.givenUpJobs().isEmpty)

        let count = PendingMediaQueue.maximumGivenUpCount + 5
        for number in 0..<count {
            try workspace.queue.enqueue(job(number), now: start)
            try workspace.queue.giveUp(jobID: "job-\(number)", now: start)
        }
        let givenUp = workspace.queue.givenUpJobs()
        #expect(givenUp.count == PendingMediaQueue.maximumGivenUpCount)
        #expect(givenUp.first?.id == "job-5")
        #expect(workspace.queue.givenUpJobs(storePath: "/Elsewhere").isEmpty)
        try workspace.queue.forgetGivenUp(jobID: "job-5", now: start)
        #expect(workspace.queue.givenUpJobs().first?.id == "job-6")
    }

    @Test(arguments: [false, true])
    func aLegacyJobOrPlaceholderEditedDuringDownloadLeavesTheOriginal(legacy: Bool) async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let reaction = try #require(workspace.store.reactions().first)
        let placeholder = try workspace.store.save(
            Capture(content: .text("old text")), reaction: reaction, method: .browserExtension
        )
        let file = workspace.store.fileURL(of: placeholder)
        let now = Date()
        try workspace.queue.enqueue(PendingMediaJob(
            storePath: NativeMessagingHost.storePath(of: workspace.store.rootDirectory),
            reactionIdentifier: reaction.id,
            placeholderItemIdentifier: placeholder.id,
            placeholderFingerprint: legacy ? nil : try workspace.store.placeholderFingerprint(of: placeholder),
            captureDateMilliseconds: placeholder.captureDate.unixMilliseconds,
            method: .browserExtension,
            downloads: [.init(mediaRawValue: "image", url: URL(string: "https://cdn.example.com/image.png")!)],
            enqueuedAtMilliseconds: now.unixMilliseconds
        ), now: now)
        let coordinator = MediaArchiveCoordinator(
            queue: workspace.queue,
            downloader: MediaDownloader { _ in
                #expect(!legacy)
                do {
                    // In-place and same-sized, leaving the stored capture-date metadata intact.
                    try Data("new text".utf8).write(to: file)
                } catch {
                    Issue.record("Could not simulate a placeholder edit: \(error)")
                }
                return .image(Self.minimalValidPNG, typeIdentifier: "public.png")
            },
            resolveStore: { _ in workspace.store },
            onItemsDidChange: { _, _ in Issue.record("A skipped upgrade posted an item notification") }
        )
        let report = await coordinator.drain(now: now)
        #expect(report.upgradedCount == 0)
        #expect(report.droppedCount == 1)
        #expect(try workspace.store.items().map(\.id) == [placeholder.id])
        #expect(try Data(contentsOf: file) == Data((legacy ? "old text" : "new text").utf8))
    }

    @Test func overlappingCoordinatorsPublishOnlyOneUpgrade() async throws {
        actor DownloadGate {
            var startedCount = 0
            var startedContinuation: CheckedContinuation<Void, Never>?
            var releaseContinuation: CheckedContinuation<Void, Never>?
            var released = false

            func waitForFirstStart() async {
                if startedCount > 0 { return }
                await withCheckedContinuation { startedContinuation = $0 }
            }

            func enterDownload() async {
                startedCount += 1
                startedContinuation?.resume()
                startedContinuation = nil
                if released { return }
                await withCheckedContinuation { releaseContinuation = $0 }
            }

            func release() {
                released = true
                releaseContinuation?.resume()
                releaseContinuation = nil
            }
        }

        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let reaction = try #require(workspace.store.reactions().first)
        let placeholder = try workspace.store.save(Capture(content: .text("original")), reaction: reaction, method: .browserExtension)
        let now = Date()
        try workspace.queue.enqueue(PendingMediaJob(
            storePath: NativeMessagingHost.storePath(of: workspace.store.rootDirectory),
            reactionIdentifier: reaction.id,
            placeholderItemIdentifier: placeholder.id,
            placeholderFingerprint: try workspace.store.placeholderFingerprint(of: placeholder),
            captureDateMilliseconds: placeholder.captureDate.unixMilliseconds,
            method: .browserExtension,
            downloads: [.init(mediaRawValue: "image", url: URL(string: "https://cdn.example.com/image.png")!)],
            replacesPlaceholder: false,
            enqueuedAtMilliseconds: now.unixMilliseconds
        ), now: now)
        let gate = DownloadGate()
        let downloader = MediaDownloader { _ in
            await gate.enterDownload()
            return .image(Self.minimalValidPNG, typeIdentifier: "public.png")
        }
        let first = MediaArchiveCoordinator(queue: workspace.queue, downloader: downloader, resolveStore: { _ in workspace.store })
        let second = MediaArchiveCoordinator(queue: workspace.queue, downloader: downloader, resolveStore: { _ in workspace.store })

        let firstTask = Task { await first.drain(now: now) }
        await gate.waitForFirstStart()
        // While first coordinator holds the active lease, second coordinator must NOT duplicate
        // the download or double-append supplementary media!
        let secondReport = await second.drain(now: now)
        #expect(secondReport.upgradedCount == 0)
        #expect(await gate.startedCount == 1)

        await gate.release()
        let firstReport = await firstTask.value
        #expect(firstReport.upgradedCount == 1)
        let items = try workspace.store.items()
        // Original placeholder retained (`replacesPlaceholder: false`) + exactly ONE appended image.
        #expect(items.count == 2)
        #expect(workspace.queue.jobs().isEmpty)
    }

    @Test func dismissingJobDuringDownloadPreventsPublicationAndCloudEvictionDefersSafely() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let reaction = try #require(workspace.store.reactions().first)
        let placeholder = try workspace.store.save(Capture(content: .text("keep me")), reaction: reaction, method: .browserExtension)
        let now = Date()
        let jobID = "dismiss-in-flight"
        try workspace.queue.enqueue(PendingMediaJob(
            id: jobID,
            storePath: NativeMessagingHost.storePath(of: workspace.store.rootDirectory),
            reactionIdentifier: reaction.id,
            placeholderItemIdentifier: placeholder.id,
            placeholderFingerprint: try workspace.store.placeholderFingerprint(of: placeholder),
            captureDateMilliseconds: placeholder.captureDate.unixMilliseconds,
            method: .browserExtension,
            downloads: [.init(mediaRawValue: "image", url: URL(string: "https://cdn.example.com/image.png")!)],
            replacesPlaceholder: false,
            enqueuedAtMilliseconds: now.unixMilliseconds
        ), now: now)

        let coordinator = MediaArchiveCoordinator(
            queue: workspace.queue,
            downloader: MediaDownloader { _ in
                // User dismisses the pending job while the download is in flight.
                try? workspace.queue.remove(jobID: jobID, now: now)
                return .image(Self.minimalValidPNG, typeIdentifier: "public.png")
            },
            resolveStore: { _ in workspace.store }
        )
        let report = await coordinator.drain(now: now)
        #expect(report.upgradedCount == 0)
        #expect(report.droppedCount == 1)
        #expect(try workspace.store.items().map(\.id) == [placeholder.id])

        // Cloud-evicted placeholder must defer rather than dropping the job permanently.
        let evictedJobID = "evicted-placeholder"
        try workspace.queue.enqueue(PendingMediaJob(
            id: evictedJobID,
            storePath: NativeMessagingHost.storePath(of: workspace.store.rootDirectory),
            reactionIdentifier: reaction.id,
            placeholderItemIdentifier: placeholder.id,
            placeholderFingerprint: try workspace.store.placeholderFingerprint(of: placeholder),
            captureDateMilliseconds: placeholder.captureDate.unixMilliseconds,
            method: .browserExtension,
            downloads: [.init(mediaRawValue: "image", url: URL(string: "https://cdn.example.com/image.png")!)],
            enqueuedAtMilliseconds: now.unixMilliseconds
        ), now: now)
        let evictedStore = ItemStore(
            rootDirectory: workspace.store.rootDirectory,
            isFileDataless: { _ in true },
            catalogCacheDirectory: nil
        )
        let evictedCoordinator = MediaArchiveCoordinator(
            queue: workspace.queue,
            downloader: MediaDownloader { _ in .image(Self.minimalValidPNG, typeIdentifier: "public.png") },
            resolveStore: { _ in evictedStore }
        )
        let evictedReport = await evictedCoordinator.drain(now: now)
        #expect(evictedReport.deferredCount == 1)
        #expect(evictedReport.droppedCount == 0)
        #expect(workspace.queue.jobs().contains(where: { $0.id == evictedJobID }))
    }

    @Test func failedPlaceholderRetirementRollsBackAllPublishedMedia() throws {
        enum Refusal: Error { case retirement }
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let store = ItemStore(rootDirectory: workspace.store.rootDirectory) { _ in throw Refusal.retirement }
        let reaction = try #require(store.reactions().first)
        let placeholder = try store.save(Capture(content: .text("keep me")), reaction: reaction, method: .browserExtension)
        let fingerprint = try store.placeholderFingerprint(of: placeholder)
        let capture = Capture(content: .image(Self.minimalValidPNG, typeIdentifier: "public.png"))

        #expect(throws: Refusal.retirement) {
            try store.upgradePlaceholder(
                placeholder.id, reaction: reaction.id, fingerprint: fingerprint, with: [capture, capture],
                method: .browserExtension, externalReaction: nil, application: nil, date: placeholder.captureDate
            )
        }
        #expect(try store.items() == [placeholder])
        #expect(try store.placeholderFingerprint(of: placeholder) == fingerprint)
    }

    @Test func queueRejectsOversizedWritesAndPreservesCorruptInput() throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let now = Date()
        let signedPage = URL(string: "https://cdn.discordapp.com/attachments/1/2/photo.png?ex=1&is=2&hm=3")!
        func job(_ identifier: ItemID, title: String? = nil) -> PendingMediaJob {
            PendingMediaJob(
                storePath: NativeMessagingHost.storePath(of: workspace.store.rootDirectory),
                reactionIdentifier: "love",
                placeholderItemIdentifier: identifier,
                captureDateMilliseconds: now.unixMilliseconds,
                method: .browserExtension,
                title: title,
                pageURL: signedPage,
                downloads: [.init(
                    mediaRawValue: "image", url: URL(string: "https://cdn.example.com/image.png")!, pageURL: signedPage
                )],
                enqueuedAtMilliseconds: now.unixMilliseconds
            )
        }
        try workspace.queue.enqueue(job("folder/original.txt"), now: now)
        let original = try Data(contentsOf: workspace.queue.file)
        let stored = try #require(workspace.queue.jobs().first)
        #expect(!DiscordAddress.containsSignedAttachmentToken(try #require(stored.pageURL)))
        #expect(!DiscordAddress.containsSignedAttachmentToken(try #require(stored.downloads.first?.pageURL)))
        let oversized = job("folder/oversized.txt", title: String(repeating: "a", count: PendingMediaQueue.maximumFileBytes))
        #expect(throws: PendingMediaQueue.QueueError.byteBudgetExceeded) {
            try workspace.queue.enqueue(oversized, now: now)
        }
        #expect(try Data(contentsOf: workspace.queue.file) == original)

        let damaged = Data("corrupt".utf8)
        try damaged.write(to: workspace.queue.file)
        #expect(throws: (any Error).self) { try workspace.queue.enqueue(job("folder/another.txt"), now: now) }
        #expect(try Data(contentsOf: workspace.queue.file) == damaged)
    }

    @Test func headlessDrainMediaCommandRecognizesArgumentAndReportsInvalidOptions() async throws {
        #expect(HeadlessCommand.isRequested(in: ["like-button-host", "drain-media"]))
        #expect(HeadlessCommand.isDrainMediaNamed(in: ["like-button-host", "drain-media"]))

        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }

        let errorPipe = Pipe()
        let badUsageStatus = await HeadlessCommand.runIfRequested(
            arguments: ["like-button-host", "drain-media", "--unexpected"],
            host: NativeMessagingHost.live(storeDirectory: workspace.store.rootDirectory, settings: workspace.settings),
            storeDirectory: { (workspace.store.rootDirectory, false) },
            input: .nullDevice,
            output: .nullDevice,
            errorOutput: errorPipe.fileHandleForWriting
        )
        try errorPipe.fileHandleForWriting.close()
        let usageText = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(badUsageStatus == 64)
        #expect(usageText.contains("drain-media"))

        let missingPipe = Pipe()
        let missingDir = workspace.directory.appending(path: "DoesNotExist", directoryHint: .isDirectory)
        let missingStatus = await HeadlessCommand.runIfRequested(
            arguments: ["like-button-host", "drain-media", "--store", missingDir.path(percentEncoded: false)],
            host: NativeMessagingHost.live(storeDirectory: workspace.store.rootDirectory, settings: workspace.settings),
            storeDirectory: { (workspace.store.rootDirectory, false) },
            input: .nullDevice,
            output: .nullDevice,
            errorOutput: missingPipe.fileHandleForWriting
        )
        try missingPipe.fileHandleForWriting.close()
        #expect(missingStatus == 1)
    }

    @Test func productPostFallbackAndDeferredMediaUpgradePreserveProductSnapshot() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }

        let product = ProductSnapshot(
            price: "$249.00",
            currency: "USD",
            brand: "North Loom",
            merchant: "North Loom",
            sku: "NL-COAT-42",
            availability: "In stock"
        )
        let productURL = "https://shop.example/products/wool-coat?variant=42"
        let heroImageURL = "https://cdn.shop.example/coat-hero.jpg"
        let defaultReaction = try #require(workspace.store.reactions().first)

        let failingDispatcher = BrowserRequestDispatcher(
            store: workspace.store,
            settings: workspace.settings,
            downloader: MediaDownloader { _ in nil },
            rates: workspace.rates,
            application: SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome"),
            pendingMediaQueue: workspace.queue
        )

        let request = BrowserRequest(
            payload: .save(
                reaction: defaultReaction.id.rawValue,
                kind: .post,
                url: productURL,
                title: "Merino Wool Coat — $249.00",
                text: "Merino Wool Coat\nBrand: North Loom\nPrice: $249.00",
                pageURL: productURL,
                pageTitle: "Merino Wool Coat",
                media: [BrowserRequest.Media(kind: .image, url: heroImageURL)],
                product: product
            )
        )

        let reply = await failingDispatcher.dispatch(request)
        #expect(reply.ok)
        #expect(reply.saved == "text")

        let beforeItems = try workspace.store.items()
        let placeholder = try #require(beforeItems.first)
        #expect(placeholder.provenance.product == product)
        #expect(workspace.queue.jobs().first?.product == product)
        #expect(workspace.queue.jobs().first?.downloads.first?.product == product)

        let coordinator = MediaArchiveCoordinator(
            queue: workspace.queue,
            downloader: MediaDownloader { download in
                #expect(download.url.absoluteString == heroImageURL)
                #expect(download.product == product)
                return .image(Self.minimalValidPNG, typeIdentifier: "public.png")
            },
            allowLoopback: false,
            resolveStore: { _ in workspace.store }
        )

        let report = await coordinator.drain()
        #expect(report.upgradedCount == 1)
        let afterItems = try workspace.store.items()
        #expect(afterItems.count == 2)
        let upgraded = try #require(afterItems.first {
            if case .image = $0.payload { return true }
            return false
        })
        let keptText = try #require(afterItems.first {
            if case .text = $0.payload { return true }
            return false
        })
        #expect(upgraded.provenance.product == product)
        #expect(keptText.provenance.product == product)
    }
}
