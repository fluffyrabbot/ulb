// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import SafeFetch
import LikeButtonCore
@testable import LikeButtonHost

@Suite struct DiscordMediaDownloadTests {
    private static let sentinel = "SENTINEL_DISCORD_HMAC_SECRET_999"
    private static let publicIP = SafeResolvedAddress(family: .ipv4, bytes: [162, 159, 130, 233])!
    private static let guildMessagePermalink = URL(
        string: "https://discord.com/channels/123456789012345678/234567890123456789/345678901234567890"
    )!

    // MARK: - CurlPinnedConfig stdin custody

    @Test func curlPinnedConfigKeepsSignedURLAndRefererOutOfArgv() throws {
        let signedURL = try #require(URL(
            string: "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/a.png?ex=7fffffff&is=60000000&hm=\(Self.sentinel)"
        ))
        let request = SafeHTTPHopRequest(
            url: signedURL,
            resolvedAddresses: [Self.publicIP],
            acceptEncodingIdentity: true,
            referer: "https://discord.com/channels/123456789012345678/234567890123456789/345678901234567890",
            timeout: 15,
            maximumBytes: 1024,
            allowLoopback: false
        )

        let args = CurlPinnedConfig.arguments(for: request, address: Self.publicIP)
        #expect(args.contains("--config"))
        #expect(args.contains("-"))
        #expect(!args.joined(separator: " ").contains(Self.sentinel))
        #expect(!args.joined(separator: " ").contains("cdn.discordapp.com"))
        #expect(!args.joined(separator: " ").contains("discord.com"))

        let stdinData = try CurlPinnedConfig.standardInputConfig(for: request)
        let stdinText = String(decoding: stdinData, as: UTF8.self)
        #expect(stdinText.contains("url = \"\(signedURL.absoluteString)\"\n"))
        #expect(stdinText.contains("referer = \"https://discord.com/channels/123456789012345678/234567890123456789/345678901234567890\"\n"))

        // Control characters in referer (injection attempt) are rejected fail-closed.
        let injected = SafeHTTPHopRequest(
            url: signedURL,
            resolvedAddresses: [Self.publicIP],
            acceptEncodingIdentity: true,
            referer: "https://discord.com/\nurl = \"http://127.0.0.1/\"",
            timeout: 15,
            maximumBytes: 1024,
            allowLoopback: false
        )
        #expect(throws: SafeFetchError.invalidURL) {
            try CurlPinnedConfig.standardInputConfig(for: injected)
        }
    }

    // MARK: - Typed MediaDownloadResult & Discord host fallback

    @Test func expiredDiscordAttachmentFailsWithoutNetworkHop() async throws {
        let expiredURL = try #require(URL(
            string: "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/old.png?ex=60000000&is=5ffff000&hm=\(Self.sentinel)"
        ))
        let download = BrowserMediaDownload(media: .image, url: expiredURL, pageURL: Self.guildMessagePermalink, pageTitle: nil)
        let hops = Recorder<URL>()

        let result = await MediaDownloader.downloadResultLive(
            download,
            allowLoopback: false,
            now: { Date(timeIntervalSince1970: TimeInterval(0x60000001)) },
            resolveAddresses: { _, _ in [Self.publicIP] },
            executeHop: { request, _, _ in
                hops.record(request.url)
                throw SafeFetchError.timedOut
            }
        )

        #expect(result == .expired)
        #expect(hops.values.isEmpty)
    }

    @Test func mediaProxyFallsBackOn404ToExactIssuedURLButNeverSwitchesHostsOn429() async throws {
        let proxyURL = try #require(URL(
            string: "https://media.discordapp.net/attachments/123456789012345678/234567890123456789/pic.png?ex=7fffffff&is=60000000&hm=\(Self.sentinel)&format=webp&width=640"
        ))
        let download = BrowserMediaDownload(media: .image, url: proxyURL, pageURL: Self.guildMessagePermalink, pageTitle: nil)

        // 1. 404 on synthesized cdn.discordapp.com falls back to exact issued media.discordapp.net.
        let fallbackHops = Recorder<URL>()
        let png = smallestPNG
        let recovered = await MediaDownloader.downloadResultLive(
            download,
            allowLoopback: false,
            now: { Date(timeIntervalSince1970: 1_700_000_000) },
            resolveAddresses: { _, _ in [Self.publicIP] },
            executeHop: { request, onHeaders, onBodyChunk in
                fallbackHops.record(request.url)
                if request.url.host?.lowercased() == "cdn.discordapp.com" {
                    let head = SafeHTTPResponseHead(statusCode: 404)
                    _ = try onHeaders(head)
                    return head
                }
                let head = SafeHTTPResponseHead(statusCode: 200, headers: [("Content-Type", "image/png")])
                let action = try onHeaders(head)
                if action == .streamBody {
                    try onBodyChunk(png)
                }
                return head
            }
        )
        #expect(recovered == .downloaded(.image(png, typeIdentifier: "public.png")))
        #expect(fallbackHops.values.count == 2)
        #expect(fallbackHops.values[0].host?.lowercased() == "cdn.discordapp.com")
        #expect(fallbackHops.values[1] == proxyURL)

        // 2. 429 on cdn.discordapp.com returns .httpError(429) immediately without touching media.discordapp.net.
        let rateLimitedHops = Recorder<URL>()
        let rateLimited = await MediaDownloader.downloadResultLive(
            download,
            allowLoopback: false,
            now: { Date(timeIntervalSince1970: 1_700_000_000) },
            resolveAddresses: { _, _ in [Self.publicIP] },
            executeHop: { request, onHeaders, _ in
                rateLimitedHops.record(request.url)
                let head = SafeHTTPResponseHead(statusCode: 429)
                _ = try onHeaders(head)
                return head
            }
        )
        #expect(rateLimited == .httpError(429))
        #expect(rateLimitedHops.values.count == 1)
    }

    // MARK: - Sentinel Leakage Guards Across Store, Queue, Export, and MCP

    @Test func signedDiscordSentinelNeverLeaksToDiskProvenanceQueueExportOrMCP() async throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let queueFile = temporary.directory.appending(path: "cache/pending-media.json")
        let queue = PendingMediaQueue(file: queueFile)
        let signedURL = "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/diagram.png?ex=7fffffff&is=60000000&hm=\(Self.sentinel)"
        let likeID = Reaction.standard[0].id.rawValue
        let png = smallestPNG

        // A. Successful download: saves PNG with stripped provenance (zero sentinel in file, xattrs, export, MCP).
        let successDispatcher = BrowserRequestDispatcher(
            resolveStore: { _ in (store, false) },
            settings: HostSettingsStore(file: temporary.directory.appending(path: "settings/settings.json")),
            downloader: MediaDownloader(fetch: { _ in .image(png, typeIdentifier: "public.png") }),
            rates: ReactionRateFile(url: temporary.directory.appending(path: "settings/rates.json")),
            application: nil,
            itemsDidChange: { _, _ in },
            pendingMediaQueue: { _ in queue }
        )
        let savedReply = await successDispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: likeID,
            kind: .image,
            url: signedURL,
            title: "Architecture Diagram",
            text: nil,
            pageURL: Self.guildMessagePermalink.absoluteString,
            pageTitle: "#engineering"
        )))
        #expect(savedReply.ok)
        #expect(savedReply.saved == "image")

        // B. Failed download with canonical message permalink: saves permalink .webloc, never queues signed URL.
        let failingDispatcher = BrowserRequestDispatcher(
            resolveStore: { _ in (store, false) },
            settings: HostSettingsStore(file: temporary.directory.appending(path: "settings/settings.json")),
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ReactionRateFile(url: temporary.directory.appending(path: "settings/rates.json")),
            application: nil,
            itemsDidChange: { _, _ in },
            pendingMediaQueue: { _ in queue }
        )
        let fallbackReply = await failingDispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: likeID,
            kind: .image,
            url: signedURL,
            title: "Fallback Diagram",
            text: nil,
            pageURL: Self.guildMessagePermalink.absoluteString,
            pageTitle: "#engineering"
        )))
        #expect(fallbackReply.ok)
        #expect(fallbackReply.saved == "link")

        // C. Failed download WITHOUT durable permalink (bare signed CDN URL): refuses cleanly, saves nothing.
        let bareFailReply = await failingDispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: likeID,
            kind: .image,
            url: signedURL,
            title: "Bare Signed",
            text: nil,
            pageURL: nil,
            pageTitle: nil
        )))
        #expect(!bareFailReply.ok)
        #expect(bareFailReply.error == BrowserRequestError.mediaUnavailable.message)

        // Verify queue remained completely empty and untouched.
        #expect(queue.jobs().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: queueFile.path(percentEncoded: false)))

        // Verify stored items (2 total: the PNG and the permalink .webloc) contain zero sentinel bytes.
        let items = try temporary.store.items()
        #expect(items.count == 2)
        for item in items {
            #expect(!(item.provenance.sourceURL?.absoluteString.contains(Self.sentinel) ?? false))
            #expect(!(item.provenance.pageURL?.absoluteString.contains(Self.sentinel) ?? false))
            let itemFile = temporary.store.rootDirectory.appending(path: item.id.rawValue)
            let rawFileBytes = try Data(contentsOf: itemFile)
            #expect(rawFileBytes.range(of: Data(Self.sentinel.utf8)) == nil)
            if case .image = item.payload {
                #expect(item.provenance.sourceURL?.absoluteString == "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/diagram.png")
                #expect(item.provenance.pageURL == Self.guildMessagePermalink)
            }
            if case .link(let destination) = item.payload {
                #expect(destination == Self.guildMessagePermalink)
            }
        }

        // Verify JSONL export contains zero sentinel bytes.
        let snapshot = temporary.store.snapshot()
        let exported = ItemExport.lines(of: snapshot, store: temporary.store)
            .map { String(decoding: $0, as: UTF8.self) }
            .joined(separator: "\n")
        #expect(!exported.isEmpty)
        #expect(!exported.contains(Self.sentinel))

        // Verify read-only MCP `items` and `item` outputs contain zero sentinel bytes.
        let server = ModelContextServer(store: temporary.store, isStoreMissing: false, version: "1.0")
        let listLine = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"items","arguments":{}}}"#.utf8)
        let listReplyData = try #require(server.reply(to: listLine))
        let listResponse = String(decoding: listReplyData, as: UTF8.self)
        #expect(!listResponse.contains(Self.sentinel))
        for item in items {
            let escapedID = item.id.rawValue.replacingOccurrences(of: "\"", with: "\\\"")
            let itemLine = Data("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"item\",\"arguments\":{\"id\":\"\(escapedID)\"}}}".utf8)
            let itemReplyData = try #require(server.reply(to: itemLine))
            let itemResponse = String(decoding: itemReplyData, as: UTF8.self)
            #expect(!itemResponse.contains(Self.sentinel))
        }
    }

    @Test func pendingMediaQueueRefusesSignedDiscordURLsOnEnqueueAndValidation() throws {
        let temporary = try TemporaryStore()
        let queueFile = temporary.directory.appending(path: "cache/pending-media.json")
        let queue = PendingMediaQueue(file: queueFile)
        let signedURL = try #require(URL(
            string: "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/clip.mp4?ex=7fffffff&is=60000000&hm=\(Self.sentinel)"
        ))
        let download = PendingMediaJob.Download(BrowserMediaDownload(
            media: .video,
            url: signedURL,
            title: "Clip",
            pageURL: Self.guildMessagePermalink,
            pageTitle: nil
        ))
        let job = PendingMediaJob(
            storePath: temporary.store.rootDirectory.path(percentEncoded: false),
            reactionIdentifier: Reaction.standard[0].id,
            placeholderItemIdentifier: ItemID("👍 Like/2026-11-29 00-00-00 Clip.webloc"),
            captureDateMilliseconds: 1_700_000_000_000,
            method: .browserExtension,
            externalReactionRawValue: nil,
            subjectURL: nil,
            title: "Clip",
            pageURL: Self.guildMessagePermalink,
            pageTitle: nil,
            application: nil,
            product: nil,
            downloads: [download],
            enqueuedAtMilliseconds: 1_700_000_000_000
        )

        try queue.enqueue(job)
        #expect(queue.jobs().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: queueFile.path(percentEncoded: false)))
        #expect(download.validatedDownload(expectedExternalReaction: nil) == nil)
    }

    @Test func downloadDiscordEmojiUsesSizedURLAndEnforcesFiveMiBStreamingCap() async throws {
        let emojiURL = try #require(URL(string: "https://cdn.discordapp.com/emojis/123456789012345678.png?size=96&quality=lossless"))
        let emoji = try #require(DiscordAddress.customEmoji(from: emojiURL))
        let hops = Recorder<URL>()
        let png = smallestPNG

        let fetched = await MediaDownloader.downloadDiscordEmoji(
            emoji,
            allowLoopback: false,
            resolveAddresses: { _, _ in [Self.publicIP] },
            executeHop: { request, onHeaders, onBodyChunk in
                hops.record(request.url)
                #expect(request.maximumBytes == Int64(MediaDownloader.maximumDiscordEmojiSize))
                let head = SafeHTTPResponseHead(statusCode: 200, headers: [("Content-Type", "image/png")])
                let action = try onHeaders(head)
                if action == .streamBody {
                    try onBodyChunk(png)
                }
                return head
            }
        )

        #expect(fetched == .downloaded(.image(png, typeIdentifier: "public.png")))
        #expect(hops.values == [URL(string: "https://cdn.discordapp.com/emojis/123456789012345678.png?size=128")!])

        let oversized = await MediaDownloader.downloadDiscordEmoji(
            emoji,
            allowLoopback: false,
            resolveAddresses: { _, _ in [Self.publicIP] },
            executeHop: { _, onHeaders, onBodyChunk in
                let head = SafeHTTPResponseHead(statusCode: 200, headers: [("Content-Type", "image/png")])
                let action = try onHeaders(head)
                if action == .streamBody {
                    let chunk = Data(repeating: 0x41, count: 1024 * 1024)
                    for _ in 0..<6 {
                        try onBodyChunk(chunk)
                    }
                }
                return head
            }
        )
        #expect(oversized == .sizeExceeded)
    }

    @Test func discordPostSavePreservesTranscriptAlongsideAttachmentsAndExcludesDMNoteCopy() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.prepareReactions()
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        try settings.mutate { $0.notesClipboardOrigin = true }

        let goodURL = "https://cdn.discordapp.com/attachments/234567890123456789/999999999999999999/ok.png?ex=7fffffff&is=60000000&hm=\(Self.sentinel)"
        let badURL = "https://cdn.discordapp.com/attachments/234567890123456789/888888888888888888/gone.png?ex=7fffffff&is=60000000&hm=\(Self.sentinel)"
        let png = smallestPNG
        let copies = Recorder<PageCopy>()

        let dispatcher = BrowserRequestDispatcher(
            store: temporary.store,
            settings: settings,
            supportsClipboardOrigin: true,
            pageCopyDidOccur: { copies.record($0) },
            downloader: MediaDownloader { request in
                request.url.absoluteString.contains("ok.png")
                    ? .downloaded(.image(png, typeIdentifier: "public.png"))
                    : .httpError(404)
            },
            rates: ReactionRateFile(url: temporary.directory.appending(path: "rates.json")),
            application: nil
        )

        let postJSON = """
        {
          "version": 2,
          "action": "save",
          "reaction": "thumbs-up",
          "kind": "post",
          "url": "\(Self.guildMessagePermalink.absoluteString)",
          "pageURL": "\(Self.guildMessagePermalink.absoluteString)",
          "title": "Alice on Discord",
          "text": "Important architecture note with attachments.",
          "media": [
            { "kind": "image", "url": "\(goodURL)" },
            { "kind": "image", "url": "\(badURL)" }
          ]
        }
        """
        let reply = await dispatcher.dispatch(message: Data(postJSON.utf8))
        #expect(reply.ok)

        let items = try temporary.store.items()
        #expect(items.count == 2)
        let texts = items.compactMap { item -> String? in
            if case .text(let value) = item.payload { return temporary.store.fullText(of: item) ?? value }
            return nil
        }
        #expect(texts.count == 1)
        #expect(texts[0].contains("Important architecture note with attachments."))
        #expect(texts[0].contains("1 Discord attachment could not be downloaded"))
        #expect(!texts[0].contains(Self.sentinel))

        let imageItems = items.filter {
            if case .image = $0.payload { return true }
            return false
        }
        #expect(imageItems.count == 1)
        #expect(imageItems[0].provenance.pageURL == Self.guildMessagePermalink)

        // DM note-copy is silently ignored; guild note-copy is recorded.
        let dmCopyJSON = #"{"version":2,"action":"note-copy","pageURL":"https://discord.com/channels/@me/234567890123456789","pageTitle":"@Bob | Discord","time":1700000000000}"#
        let dmReply = await dispatcher.dispatch(message: Data(dmCopyJSON.utf8))
        #expect(dmReply.ok)
        #expect(copies.values.isEmpty)

        let guildCopyJSON = ##"{"version":2,"action":"note-copy","pageURL":"https://discord.com/channels/123456789012345678/234567890123456789","pageTitle":"#design | Discord","time":1700000001000}"##
        let guildReply = await dispatcher.dispatch(message: Data(guildCopyJSON.utf8))
        #expect(guildReply.ok)
        #expect(copies.values.count == 1)
    }

    @Test func hostSettingsPreV5MigrationsExcludeDiscordSaveWhileFreshV5IncludesItAndNormalizesEmoji() throws {
        for legacyVersion in [1, 2, 3, 4] {
            let legacyJSON = """
            {
              "version": \(legacyVersion),
              "recordsExternalReactions": true,
              "excludedExternalReactions": []
            }
            """
            let upgraded = try JSONDecoder().decode(HostSettings.self, from: Data(legacyJSON.utf8))
            #expect(upgraded.version == HostSettings.currentVersion)
            #expect(upgraded.excludedExternalReactions.contains(ExternalReaction.saveOnDiscord.rawValue))
            #expect(!upgraded.recordingChoice.records(.saveOnDiscord))
            #expect(upgraded.discordSaveEmoji == HostSettings.defaultDiscordSaveEmoji)
            #expect(!upgraded.discordIncludeDirectMessages)
        }

        let freshV5JSON = """
        {
          "version": 5,
          "recordsExternalReactions": true,
          "excludedExternalReactions": [],
          "discordSaveEmoji": "  ⭐🎉 ",
          "discordIncludeDirectMessages": true
        }
        """
        let fresh = try JSONDecoder().decode(HostSettings.self, from: Data(freshV5JSON.utf8))
        #expect(fresh.version == 5)
        #expect(fresh.recordingChoice.records(.saveOnDiscord))
        #expect(fresh.discordSaveEmoji == "⭐")
        #expect(fresh.discordIncludeDirectMessages)

        #expect(HostSettings.normalizedDiscordSaveEmoji("   ") == "🔖")
        #expect(HostSettings.normalizedDiscordSaveEmoji("e\u{0301}extra") == "\u{00E9}")
    }

    @Test func dispatcherRejectsDiscordDirectMessageRecordAndClipboardOriginUnlessOptedIn() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.prepareReactions()
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        try settings.mutate {
            $0.recordsExternalReactions = true
            $0.notesClipboardOrigin = true
            $0.discordIncludeDirectMessages = false
        }

        let copies = Recorder<PageCopy>()
        let png = smallestPNG
        let dispatcher = BrowserRequestDispatcher(
            store: temporary.store,
            settings: settings,
            supportsClipboardOrigin: true,
            pageCopyDidOccur: { copies.record($0) },
            downloader: MediaDownloader { _ in .downloaded(.image(png, typeIdentifier: "public.png")) },
            rates: ReactionRateFile(url: temporary.directory.appending(path: "rates.json")),
            application: nil
        )

        let dmPermalink = "https://discord.com/channels/@me/234567890123456789/345678901234567890"
        let recordRequest = """
        {
          "version": 2,
          "action": "record-external-reaction",
          "externalReaction": "discord-save",
          "url": "\(dmPermalink)",
          "title": "Bob on Discord",
          "text": "Private DM text",
          "pageURL": "\(dmPermalink)",
          "pageTitle": "@Bob | Discord"
        }
        """
        let rejected = await dispatcher.dispatch(message: Data(recordRequest.utf8))
        #expect(!rejected.ok)
        #expect(rejected.state?.discordSaveEmoji == "🔖")
        #expect(rejected.state?.discordIncludeDirectMessages == false)
        #expect(try temporary.store.items().isEmpty)

        let dmCopyJSON = #"{"version":2,"action":"note-copy","pageURL":"https://discord.com/channels/@me/234567890123456789","pageTitle":"@Bob | Discord","time":1700000000000}"#
        let ignoredCopy = await dispatcher.dispatch(message: Data(dmCopyJSON.utf8))
        #expect(ignoredCopy.ok)
        #expect(copies.values.isEmpty)

        // Opt in to DMs and switch trigger emoji.
        try settings.mutate {
            $0.discordIncludeDirectMessages = true
            $0.discordSaveEmoji = "⭐"
        }

        let accepted = await dispatcher.dispatch(message: Data(recordRequest.utf8))
        #expect(accepted.ok)
        #expect(accepted.saved == "text")
        #expect(accepted.state?.discordSaveEmoji == "⭐")
        #expect(accepted.state?.discordIncludeDirectMessages == true)
        #expect(try temporary.store.items().count == 1)

        let recordedCopy = await dispatcher.dispatch(message: Data(dmCopyJSON.utf8))
        #expect(recordedCopy.ok)
        #expect(copies.values.count == 1)
    }

    @Test func dispatcherSerializesSlowRecordAndFastWithdrawSoStaleMediaNeverCommits() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.prepareReactions()
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        try settings.mutate { $0.recordsExternalReactions = true }

        actor DownloadGate {
            private var startedContinuation: CheckedContinuation<Void, Never>?
            private var hasStarted = false
            private var releaseContinuation: CheckedContinuation<Void, Never>?
            private var isReleased = false

            func markStartedAndWait() async {
                hasStarted = true
                startedContinuation?.resume()
                startedContinuation = nil
                if !isReleased {
                    await withCheckedContinuation { releaseContinuation = $0 }
                }
            }

            func waitUntilStarted() async {
                if !hasStarted {
                    await withCheckedContinuation { startedContinuation = $0 }
                }
            }

            func release() {
                isReleased = true
                releaseContinuation?.resume()
                releaseContinuation = nil
            }
        }

        let gate = DownloadGate()
        let png = smallestPNG
        let signedAttachmentURL = "https://cdn.discordapp.com/attachments/234567890123456789/999999999999999999/slow.png?ex=7fffffff&is=60000000&hm=\(Self.sentinel)"
        let dispatcher = BrowserRequestDispatcher(
            store: temporary.store,
            settings: settings,
            downloader: MediaDownloader { _ in
                await gate.markStartedAndWait()
                return .downloaded(.image(png, typeIdentifier: "public.png"))
            },
            rates: ReactionRateFile(url: temporary.directory.appending(path: "rates.json")),
            application: nil
        )

        let recordJSON = """
        {
          "version": 2,
          "action": "record-external-reaction",
          "externalReaction": "discord-save",
          "url": "\(Self.guildMessagePermalink.absoluteString)",
          "title": "Alice on Discord",
          "text": "Slow download message",
          "media": [{ "kind": "image", "url": "\(signedAttachmentURL)" }],
          "pageURL": "\(Self.guildMessagePermalink.absoluteString)",
          "pageTitle": "#design | Discord"
        }
        """
        let withdrawJSON = """
        {
          "version": 2,
          "action": "withdraw-external-reaction",
          "externalReaction": "discord-save",
          "url": "\(Self.guildMessagePermalink.absoluteString)",
          "pageURL": "\(Self.guildMessagePermalink.absoluteString)",
          "pageTitle": "#design | Discord"
        }
        """

        let recordTask = Task { await dispatcher.dispatch(message: Data(recordJSON.utf8)) }
        await gate.waitUntilStarted()

        let withdrawReply = await dispatcher.dispatch(message: Data(withdrawJSON.utf8))
        #expect(withdrawReply.ok)

        await gate.release()
        let recordReply = await recordTask.value
        #expect(recordReply.ok)
        #expect(recordReply.saved == nil)
        #expect(try temporary.store.items().isEmpty)
    }
}
