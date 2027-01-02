import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonHost

@Suite struct BrowserRequestDispatcherTests {
    private let browser = SourceApplication(identifier: "org.mozilla.firefox", name: "Firefox")

    private func settingsStore(_ temporary: TemporaryStore) -> HostSettingsStore {
        HostSettingsStore(file: temporary.directory.appending(path: "settings/settings.json"))
    }

    private func ratesFile(_ temporary: TemporaryStore) -> ReactionRateFile {
        ReactionRateFile(url: temporary.directory.appending(path: "settings/reaction-rates.json"))
    }

    private func makeDispatcher(
        _ temporary: TemporaryStore,
        isStoreMissing: Bool = false,
        style: SymbolStyle = .emoji,
        supportsClipboardOrigin: Bool = false,
        changes: Recorder<Reaction> = Recorder(),
        rateChanges: Recorder<Void> = Recorder(),
        siteCheckChanges: Recorder<Void> = Recorder(),
        settingsChanges: Recorder<Void> = Recorder(),
        connections: Recorder<SourceApplication?> = Recorder(),
        backlogRescue: any BacklogRescuing = NoOpBacklogRescuer(),
        fetch: @escaping @Sendable (BrowserMediaDownload) async -> DownloadedMedia? = { _ in nil }
    ) -> BrowserRequestDispatcher {
        BrowserRequestDispatcher(
            store: temporary.store,
            isStoreMissing: isStoreMissing,
            settings: settingsStore(temporary),
            symbolStyle: { style },
            supportsClipboardOrigin: supportsClipboardOrigin,
            settingsDidChange: { settingsChanges.record(()) },
            downloader: MediaDownloader(fetch: fetch),
            rates: ratesFile(temporary),
            ratesDidChange: { rateChanges.record(()) },
            siteChecksDidChange: { siteCheckChanges.record(()) },
            application: browser,
            itemsDidChange: { changes.record($0) },
            browserDidConnect: { connections.record($0) },
            backlogRescue: backlogRescue
        )
    }

    @Test(arguments: [false, true])
    func unreadableSettingsDenyRecordingAndStoreWrites(settingsIsDirectory: Bool) async throws {
        let temporary = try TemporaryStore()
        let settings = settingsStore(temporary)
        if settingsIsDirectory {
            try FileManager.default.createDirectory(at: settings.file, withIntermediateDirectories: true)
        } else {
            try FileManager.default.createDirectory(at: settings.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(#"{"storeDirectory":"/kept/store","recordsExternalReactions":invalid}"#.utf8).write(to: settings.file)
        }
        guard case .unreadable = settings.readResult() else {
            Issue.record("Existing settings must be reported unreadable")
            return
        }
        #expect(throws: (any Error).self) { try settings.storeLocation() }

        let resolutions = Recorder<Void>()
        let store = temporary.store
        let dispatcher = BrowserRequestDispatcher(
            resolveStore: { _ in
                resolutions.record(())
                return (store, false)
            },
            settings: settings,
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ratesFile(temporary),
            application: browser,
            itemsDidChange: { _, _ in }
        )
        let record = await dispatcher.dispatch(message: Data(
            #"{"version":2,"requestId":"record","action":"record-external-reaction","externalReaction":"x-like","url":"https://x.com/ada/status/100"}"#.utf8
        ))
        let save = await dispatcher.dispatch(message: Data(
            #"{"version":2,"action":"save","reaction":"heart","kind":"text","text":"must stay unsaved"}"#.utf8
        ))
        #expect(record.requestId == "record")
        #expect(record.error == BrowserRequestError.notRecorded.message)
        #expect(record.state?.recordsExternalReactions == false)
        #expect(!save.ok)
        #expect(resolutions.values.isEmpty)
        #expect(try temporary.store.items().isEmpty)
    }

    @Test func fastActionsDoNotResolveTheConfiguredStore() async throws {
        let temporary = try TemporaryStore()
        let settings = settingsStore(temporary)
        let missing = temporary.directory.appending(path: "Unplugged", directoryHint: .isDirectory)
        try settings.mutate { $0.storeDirectory = missing.nativePath }
        #expect(try settings.storeLocation(environment: [:], arguments: []).isMissing)

        let resolutions = Recorder<Void>()
        let dispatcher = BrowserRequestDispatcher(
            resolveStore: { loaded in
                resolutions.record(())
                let resolved = try settings.storeLocation(settings: loaded, environment: [:], arguments: [])
                return (ItemStore(rootDirectory: resolved.directory), resolved.isMissing)
            },
            settings: settings,
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ratesFile(temporary),
            application: browser,
            itemsDidChange: { _, _ in }
        )
        let change = await dispatcher.dispatch(message: Data(
            #"{"version":2,"action":"set-recording","recorded":false}"#.utf8
        ))
        #expect(change.ok)
        #expect(resolutions.values.isEmpty)
        let list = await dispatcher.dispatch(BrowserRequest(payload: .listReactions(knownRevision: nil)))
        #expect(list.error == BrowserRequestError.storeMissing.message)
        #expect(resolutions.values.count == 1)
        #expect(!FileManager.default.fileExists(atPath: missing.nativePath))
    }

    @Test func dispatchesListReactionsAndOmitsUnchangedRevisionDirectly() async throws {
        let temporary = try TemporaryStore()
        let connections = Recorder<SourceApplication?>()
        let dispatcher = makeDispatcher(temporary, connections: connections)

        let first = await dispatcher.dispatch(BrowserRequest(payload: .listReactions(knownRevision: nil)))
        #expect(first.ok)
        #expect(first.reactions?.map(\.id) == Reaction.standard.map(\.id.rawValue))
        let revision = try #require(first.state?.revision)
        #expect(revision.wholeMatch(of: /[0-9a-f]{16}/) != nil)
        #expect(connections.values == [browser])

        let unchanged = await dispatcher.dispatch(BrowserRequest(payload: .listReactions(knownRevision: revision)))
        #expect(unchanged.ok)
        #expect(unchanged.reactions == nil)
        #expect(unchanged.state?.revision == revision)
    }

    @Test func dispatchesSaveTextImageAndFallbackFlowsWithoutStdio() async throws {
        let temporary = try TemporaryStore()
        let changes = Recorder<Reaction>()
        let png = smallestPNG
        let dispatcher = makeDispatcher(temporary, changes: changes) { download in
            if download.url.absoluteString == "https://example.com/photo.png" {
                return .image(png, typeIdentifier: "public.png")
            }
            return nil
        }

        let likeID = Reaction.standard[0].id.rawValue
        let textReply = await dispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: likeID,
            kind: .text,
            url: nil,
            text: "Direct dispatcher capture",
            pageURL: "https://example.com/article",
            pageTitle: "Article"
        )))
        #expect(textReply.ok)
        #expect(textReply.saved == "text")

        let imageReply = await dispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: likeID,
            kind: .image,
            url: "https://example.com/photo.png",
            text: nil,
            pageURL: "https://example.com/gallery",
            pageTitle: "Gallery"
        )))
        #expect(imageReply.ok)
        #expect(imageReply.saved == "image")

        // When media download returns nil, save falls back to storing a link.
        let fallbackReply = await dispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: likeID,
            kind: .image,
            url: "https://example.com/missing.png",
            text: nil,
            pageURL: "https://example.com/gallery",
            pageTitle: "Gallery"
        )))
        #expect(fallbackReply.ok)
        #expect(fallbackReply.saved == "link")

        // Saving a structured post downloads media first, falling back to text, then link.
        let postWithImageReply = await dispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: likeID,
            kind: .post,
            url: "https://x.com/NASA/status/1001",
            title: "NASA on X: \"Photo\"",
            text: "Launch photo",
            pageURL: "https://x.com/home",
            pageTitle: "Home / X",
            media: [.init(kind: .image, url: "https://example.com/photo.png")]
        )))
        #expect(postWithImageReply.ok)
        #expect(postWithImageReply.saved == "image")

        let postWithTextFallback = await dispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: likeID,
            kind: .post,
            url: "https://x.com/NASA/status/1002",
            title: "NASA on X: \"Words\"",
            text: "Plain post body",
            pageURL: "https://x.com/home",
            pageTitle: "Home / X",
            media: [.init(kind: .image, url: "https://example.com/missing.png")]
        )))
        #expect(postWithTextFallback.ok)
        #expect(postWithTextFallback.saved == "text")

        #expect(changes.values.count == 5)
        let savedItems = try temporary.store.items()
        // postWithImageReply preserves both the downloaded image and the post's prose.
        #expect(savedItems.count == 6)
        #expect(savedItems.allSatisfy { $0.provenance.application == browser })
        #expect(savedItems.contains { $0.payload == .text("Launch photo") })
        let savedPostText = try #require(savedItems.first { $0.payload == .text("Plain post body") })
        #expect(savedPostText.provenance.title == "NASA on X: \"Words\"")
        #expect(savedPostText.provenance.pageURL?.absoluteString == "https://x.com/NASA/status/1002")
    }

    @Test func aLikeWaitsForItsReactionsRecordToDownloadAndIsKeptInItsFolder() async throws {
        let temporary = try TemporaryStore()
        let first = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/1")!, key: "1")
        _ = try temporary.store.record(.likeOnX, givenTo: first, title: "First")
        let x = try #require(temporary.store.reaction(holding: .likeOnX))
        let xRecord = temporary.store.folder(of: x).appending(path: ".reaction.json").standardizedFileURL
        let folders = try FileManager.default.contentsOfDirectory(atPath: temporary.store.rootDirectory.path(percentEncoded: false)).sorted()

        // The record is in the cloud until `arrived` is marked, a moment after the like comes in.
        let arrived = Recorder<Bool>()
        let cloud = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            isFileDataless: { $0.standardizedFileURL == xRecord && arrived.values.isEmpty }
        )
        let dispatcher = BrowserRequestDispatcher(
            store: cloud, settings: settingsStore(temporary), downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ratesFile(temporary), application: browser
        )
        let arrival = Task {
            try await Task.sleep(for: .milliseconds(400))
            arrived.record(true)
        }
        let recorded = await dispatcher.dispatch(BrowserRequest(payload: .recordExternalReaction(
            externalReaction: ExternalReaction.likeOnX.rawValue, url: "https://x.com/NASA/status/2",
            title: "Second", pageURL: nil, pageTitle: nil, media: nil, text: "Second"
        )))
        try await arrival.value
        #expect(recorded.ok)
        #expect(recorded.saved == "text")
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.store.rootDirectory.path(percentEncoded: false)).sorted() == folders)
        #expect(temporary.store.recordedSubjectKeys(of: .likeOnX).count == 2)
    }

    @Test func dispatchesExternalReactionRecordWithdrawAndRecordingSwitch() async throws {
        let temporary = try TemporaryStore()
        let changes = Recorder<Reaction>()
        let settingsChanges = Recorder<Void>()
        let dispatcher = makeDispatcher(temporary, changes: changes, settingsChanges: settingsChanges)

        let recordRequest = BrowserRequest(payload: .recordExternalReaction(
            externalReaction: ExternalReaction.likeOnX.rawValue,
            url: "https://x.com/NASA/status/999",
            title: "Launch update",
            pageURL: "https://x.com/NASA/status/999",
            pageTitle: "NASA on X",
            media: nil,
            text: "Liftoff!"
        ))
        let recorded = await dispatcher.dispatch(recordRequest)
        #expect(recorded.ok)
        #expect(recorded.saved == "text")
        #expect(changes.values.count == 1)

        // Duplicate record is a no-op with nil saved.
        let duplicate = await dispatcher.dispatch(recordRequest)
        #expect(duplicate.ok)
        #expect(duplicate.saved == nil)
        #expect(changes.values.count == 1)

        let withdrawRequest = BrowserRequest(payload: .withdrawExternalReaction(
            externalReaction: ExternalReaction.likeOnX.rawValue,
            url: "https://x.com/NASA/status/999",
            title: "Launch update",
            pageURL: "https://x.com/NASA/status/999",
            pageTitle: "NASA on X"
        ))
        let withdrawn = await dispatcher.dispatch(withdrawRequest)
        #expect(withdrawn.ok)
        #expect(withdrawn.removed == 1)
        #expect(changes.values.count == 2)

        // Turning recording off refuses subsequent external reaction records.
        let disable = await dispatcher.dispatch(BrowserRequest(payload: .setRecording(recorded: false)))
        #expect(disable.ok)
        #expect(disable.state?.recordsExternalReactions == false)
        #expect(settingsChanges.values.count == 1)

        let refused = await dispatcher.dispatch(recordRequest)
        #expect(!refused.ok)
        #expect(refused.error == BrowserRequestError.notRecorded.message)
    }

    @Test func dispatchesReactionRatesAndRefusesWhenCountingDisabled() async throws {
        let temporary = try TemporaryStore()
        let rateChanges = Recorder<Void>()
        let dispatcher = makeDispatcher(temporary, rateChanges: rateChanges)

        let today = CalendarDay(Date())
        let entry = BrowserRequest.CountEntry(
            day: today.description,
            site: ExternalReaction.Site.x.rawValue,
            seen: 12,
            given: [ExternalReaction.likeOnX.rawValue: 3]
        )
        let refused = await dispatcher.dispatch(BrowserRequest(payload: .countSeen(counts: [entry])))
        #expect(!refused.ok)
        #expect(refused.error == BrowserRequestError.notCounted.message)
        #expect(rateChanges.values.isEmpty)

        let enable = await dispatcher.dispatch(BrowserRequest(payload: .setCountingSeen(counting: true)))
        #expect(enable.ok)
        #expect(enable.state?.countsPostsSeen == true)

        let counted = await dispatcher.dispatch(BrowserRequest(payload: .countSeen(counts: [entry])))
        #expect(counted.ok)
        #expect(rateChanges.values.count == 1)

        #expect(ratesFile(temporary).tally().entries == [
            ReactionRateTally.Entry(day: today, site: .x, seen: 12, given: [.likeOnX: 3]),
        ])
    }

    @Test func aSiteCheckIsKeptUnderTheHostsDayAndTheSitesNotFoundComeBackWithTheReactions() async throws {
        let temporary = try TemporaryStore()
        let siteCheckChanges = Recorder<Void>()
        let dispatcher = makeDispatcher(temporary, siteCheckChanges: siteCheckChanges)
        let checks = settingsStore(temporary).siteChecksFile
        // It is kept beside the settings, never in the store.
        #expect(checks.url == temporary.directory.appending(path: "settings/site-checks.json"))

        let raw = await dispatcher.dispatch(data: Data(#"{"version":2,"action":"note-site-check","site":"pinterest","found":"post"}"#.utf8))
        let noted = try JSONDecoder().decode(BrowserReply.self, from: raw)
        #expect(noted.ok)
        #expect(noted.state?.sitesNotFound == [])
        #expect(siteCheckChanges.values.count == 1)
        let today = CalendarDay(Date())
        #expect(checks.records()[.pinterest] == SiteCheckRecord(postDays: [today]))

        // The same finding the same day changes nothing, so nothing is announced.
        let again = await dispatcher.dispatch(BrowserRequest(payload: .noteSiteCheck(site: "pinterest", found: "post")))
        #expect(again.ok)
        #expect(siteCheckChanges.values.count == 1)

        for offset in 1...2 { try checks.note(.post, on: .pinterest, day: today.adding(days: -offset)) }
        let listed = await dispatcher.dispatch(BrowserRequest(payload: .listReactions(knownRevision: nil)))
        #expect(listed.state?.sitesNotFound == [
            HostState.SiteNotFound(SiteNotFound(site: .pinterest, evidence: .init(since: today.adding(days: -2), postsFound: true))),
        ])
        // A reply to anything else does not say.
        let other = await dispatcher.dispatch(BrowserRequest(payload: .setCountingSeen(counting: false)))
        #expect(other.state?.sitesNotFound == nil)

        for invalid in [BrowserRequest.Payload.noteSiteCheck(site: "mastodon", found: "post"), .noteSiteCheck(site: "x", found: "everything"),
                        .noteSiteCheck(site: nil, found: "post")] {
            let refused = await dispatcher.dispatch(BrowserRequest(payload: invalid))
            #expect(refused.error == BrowserRequestError.invalidSiteCheck.message)
        }

        // A site with no reaction recorded is not checked, and not shown.
        let off = await dispatcher.dispatch(BrowserRequest(payload: .setExternalReactionRecorded(
            externalReaction: ExternalReaction.saveOnPinterest.rawValue, recorded: false
        )))
        #expect(off.ok)
        let unrecorded = await dispatcher.dispatch(BrowserRequest(payload: .noteSiteCheck(site: "pinterest", found: "control")))
        #expect(unrecorded.error == BrowserRequestError.siteNotChecked.message)
        #expect(unrecorded.state?.sitesNotFound == [])
        #expect(siteCheckChanges.values.count == 1)
    }

    @Test func dispatchesRawDataErrorsMissingStoreAndReplySizeLimits() async throws {
        let temporary = try TemporaryStore()
        let dispatcher = makeDispatcher(temporary)

        // Valid JSON round-trip via dispatch(data:).
        let validData = await dispatcher.dispatch(data: Data(#"{"version":2,"action":"list-reactions"}"#.utf8))
        let validReply = try JSONDecoder().decode(BrowserReply.self, from: validData)
        #expect(validReply.ok)
        #expect(validReply.reactions?.count == Reaction.standard.count)

        // Unreadable JSON returns structured failure with host state.
        let badData = await dispatcher.dispatch(data: Data("{not-json".utf8))
        let badReply = try JSONDecoder().decode(BrowserReply.self, from: badData)
        #expect(!badReply.ok)
        #expect(badReply.error == BrowserRequestError.unreadable.message)
        #expect(badReply.state != nil)

        // Unknown reaction returns validation error.
        let unknownReaction = await dispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: "does-not-exist",
            kind: .text,
            url: nil,
            text: "hello",
            pageURL: nil,
            pageTitle: nil
        )))
        #expect(!unknownReaction.ok)
        #expect(unknownReaction.error == BrowserRequestError.unknownReaction("does-not-exist").message)

        // Missing store refuses store-reading requests while keeping state populated.
        let missingDispatcher = makeDispatcher(temporary, isStoreMissing: true)
        let missingReply = await missingDispatcher.dispatch(BrowserRequest(payload: .listReactions(knownRevision: nil)))
        #expect(!missingReply.ok)
        #expect(missingReply.error == BrowserRequestError.storeMissing.message)
        #expect(missingReply.state?.revision == nil)

        // Tiny maximumReplySize triggers size-limit fallback cleanly.
        let tinyData = await dispatcher.dispatch(
            data: Data(#"{"version":2,"action":"list-reactions"}"#.utf8),
            maximumReplySize: 32
        )
        let tooLargeReply = try JSONDecoder().decode(BrowserReply.self, from: tinyData)
        #expect(!tooLargeReply.ok)
        #expect(tooLargeReply.error?.contains("too large") == true)
    }

    @Test func listExternalKeysGatesUnlicensedAndPreservesPostedAtOnScrollRescue() async throws {
        let temporary = try TemporaryStore()
        let openDispatcher = makeDispatcher(temporary)

        // Open-source / unlicensed dispatcher hides Scroll Rescue and refuses list-external-keys.
        let openList = await openDispatcher.dispatch(BrowserRequest(payload: .listReactions(knownRevision: nil)))
        #expect(openList.ok)
        #expect(openList.state?.actions.contains("list-external-keys") == false)

        let refusedKeys = await openDispatcher.dispatch(BrowserRequest(payload: .listExternalKeys(externalReaction: ExternalReaction.bookmarkOnX.rawValue)))
        #expect(!refusedKeys.ok)
        #expect(refusedKeys.error == BrowserRequestError.backlogRescueUnavailable.message)

        // Licensed Pro dispatcher names list-external-keys, preserves historical postedAt, and lists keys.
        let proDispatcher = makeDispatcher(temporary, backlogRescue: AvailableBacklogRescuer())
        let proList = await proDispatcher.dispatch(BrowserRequest(payload: .listReactions(knownRevision: nil)))
        #expect(proList.ok)
        #expect(proList.state?.actions.contains("list-external-keys") == true)

        let historicalDate = Date(timeIntervalSince1970: 1_750_000_000)
        let rescueRecord = BrowserRequest(payload: .recordExternalReaction(
            externalReaction: ExternalReaction.bookmarkOnX.rawValue,
            url: "https://x.com/NASA/status/777888",
            title: "Historical Bookmark",
            pageURL: "https://x.com/i/bookmarks",
            pageTitle: "Bookmarks / X",
            media: nil,
            text: "Saved from scroll rescue",
            postedAt: historicalDate.timeIntervalSince1970 * 1000,
            silent: true
        ))
        let saved = await proDispatcher.dispatch(rescueRecord)
        #expect(saved.ok)
        #expect(saved.saved == "text")

        let storedItem = try #require(try temporary.store.items().first)
        #expect(abs(storedItem.captureDate.timeIntervalSince(historicalDate)) < 1.0)

        let keysReply = await proDispatcher.dispatch(BrowserRequest(payload: .listExternalKeys(externalReaction: ExternalReaction.bookmarkOnX.rawValue)))
        #expect(keysReply.ok)
        #expect(keysReply.keys == ["777888"])
        #expect(keysReply.nextCursor == nil)
    }

    @Test func paginateExternalKeysTraverses20001BlueskyKeysUnderOneMiB() throws {
        for totalCount in [20_000, 20_001] {
            // 40-byte ASCII DID repo + `/` + 13-byte rkey = 54 bytes raw (57 bytes JSON with `\/` escaping).
            let sortedKeys = (0..<totalCount).map { index in
                let repo = String(format: "did:plc:abcdefghijklmnopqrstuvwxyz%06d", index)
                let rkey = String(format: "3k2abcde%05d", index)
                return "\(repo)/\(rkey)"
            }.sorted()
            #expect(sortedKeys[0].utf8.count == 54)

            let state = HostState(revision: "0123456789abcdef")
            let encoder = JSONEncoder()
            var collected: [String] = []
            var cursor: String? = nil
            var pageCount = 0
            while true {
                pageCount += 1
                #expect(pageCount <= 16, "Pagination failed to make progress")
                let reply = BrowserRequestDispatcher.paginateExternalKeys(
                    sortedKeys,
                    cursor: cursor,
                    maximumSize: BrowserRequestDispatcher.defaultMaximumReplySize
                ) { pageKeys, nextCursor in
                    BrowserReply(ok: true, requestId: "req-1", keys: pageKeys, nextCursor: nextCursor, state: state)
                }
                #expect(reply.ok)
                let encoded = try encoder.encode(reply)
                #expect(encoded.count <= BrowserRequestDispatcher.defaultMaximumReplySize)
                let pageKeys = try #require(reply.keys)
                #expect(!pageKeys.isEmpty)
                collected.append(contentsOf: pageKeys)
                guard let next = reply.nextCursor else { break }
                #expect(next == pageKeys.last)
                cursor = next
            }
            #expect(pageCount >= 2, "20,000+ 54-byte Bluesky keys must span multiple <1 MiB frames")
            #expect(collected == sortedKeys)
        }
    }

    @Test func listExternalKeysPaginatesThroughDispatcherWithTightByteBudget() async throws {
        let temporary = try TemporaryStore()
        let proDispatcher = makeDispatcher(temporary, backlogRescue: AvailableBacklogRescuer())
        var expectedKeys: [String] = []
        for index in 0..<6 {
            let repo = String(format: "did:plc:abcdefghijklmnopqrstuvwxyz%06d", index)
            let rkey = String(format: "3k2abcde%05d", index)
            let url = "https://bsky.app/profile/\(repo)/post/\(rkey)"
            expectedKeys.append("\(repo)/\(rkey)")
            let reply = await proDispatcher.dispatch(BrowserRequest(payload: .recordExternalReaction(
                externalReaction: ExternalReaction.likeOnBluesky.rawValue,
                url: url, title: "Post \(index)", pageURL: nil, pageTitle: nil, media: nil, text: "hi"
            )))
            #expect(reply.ok)
        }
        expectedKeys.sort()

        // Measure a full single-page reply, then test budgets just below and exactly at that size.
        let fullData = await proDispatcher.dispatch(
            data: Data(#"{"version":2,"action":"list-external-keys","externalReaction":"bluesky-like"}"#.utf8)
        )
        let exactSize = fullData.count
        let atBudgetData = await proDispatcher.dispatch(
            data: Data(#"{"version":2,"action":"list-external-keys","externalReaction":"bluesky-like"}"#.utf8),
            maximumReplySize: exactSize
        )
        let atBudget = try JSONDecoder().decode(BrowserReply.self, from: atBudgetData)
        #expect(atBudget.ok)
        #expect(atBudget.keys == expectedKeys)
        #expect(atBudget.nextCursor == nil)

        var collected: [String] = []
        var cursor: String? = nil
        var pages = 0
        while true {
            pages += 1
            #expect(pages <= 10)
            let request = BrowserRequest(payload: .listExternalKeys(
                externalReaction: ExternalReaction.likeOnBluesky.rawValue,
                cursor: cursor
            ))
            let reqData = try JSONEncoder().encode(request)
            let raw = await proDispatcher.dispatch(data: reqData, maximumReplySize: exactSize - 1)
            #expect(raw.count <= exactSize - 1)
            let page = try JSONDecoder().decode(BrowserReply.self, from: raw)
            #expect(page.ok)
            let keys = try #require(page.keys)
            #expect(!keys.isEmpty)
            collected.append(contentsOf: keys)
            guard let next = page.nextCursor else { break }
            cursor = next
        }
        #expect(pages >= 2)
        #expect(collected == expectedKeys)

        // Short 19-digit X tweet IDs fit ~47k in 1 MiB, so the key-count cap (20,000) keeps
        // every page below the browser extension's 25,000-key ceiling.
        let shortKeys = (0..<21_000).map { String(format: "19000000000000%05d", $0) }
        let page1 = BrowserRequestDispatcher.paginateExternalKeys(
            shortKeys,
            cursor: nil,
            requestId: "short-1"
        ) { pageKeys, nextCursor in
            BrowserReply(ok: true, requestId: "short-1", keys: pageKeys, nextCursor: nextCursor)
        }
        #expect(page1.keys?.count == BrowserRequestDispatcher.maximumListedExternalKeys)
        #expect(page1.nextCursor == shortKeys[BrowserRequestDispatcher.maximumListedExternalKeys - 1])
        let page2 = BrowserRequestDispatcher.paginateExternalKeys(
            shortKeys,
            cursor: page1.nextCursor,
            requestId: "short-2"
        ) { pageKeys, nextCursor in
            BrowserReply(ok: true, requestId: "short-2", keys: pageKeys, nextCursor: nextCursor)
        }
        #expect(page2.keys?.count == 1_000)
        #expect(page2.nextCursor == nil)

        // When even one key exceeds maximumSize, requestId is preserved on the error reply.
        let impossible = BrowserRequestDispatcher.paginateExternalKeys(
            ["a-very-long-key"],
            cursor: nil,
            requestId: "too-tight",
            maximumSize: 16
        ) { pageKeys, nextCursor in
            BrowserReply(ok: true, requestId: "too-tight", keys: pageKeys, nextCursor: nextCursor)
        }
        #expect(!impossible.ok)
        #expect(impossible.requestId == "too-tight")
    }
}

private struct AvailableBacklogRescuer: BacklogRescuing {
    let isAvailable = true
    func hasStoredToken(for source: BacklogBackfillSource) -> Bool { false }
    func saveToken(_ token: String, for source: BacklogBackfillSource) throws {}
    func deleteToken(for source: BacklogBackfillSource) throws {}
    func runBackfill(
        _ request: BacklogBackfillRequest,
        in store: ItemStore,
        onProgress: @escaping @Sendable (BacklogBackfillProgress) -> Void
    ) async throws -> ImportReport {
        ImportReport()
    }
}
