// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import SafeFetch
import LikeButtonCore
@testable import LikeButtonHost

@Suite struct DiscordWebhookTests {
    private static let publicIP = SafeResolvedAddress(family: .ipv4, bytes: [162, 159, 135, 232])!
    private static let validWebhook = DiscordWebhookURL(
        parsing: "https://discord.com/api/webhooks/123456789012345678/AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-token"
    )!

    @Test func parsesCanonicalWebhookURLsWithThreadTargetAndRejectsUnsafeInputs() throws {
        let variants = [
            "https://discord.com/api/webhooks/123456789012345678/opaque_token-123",
            "https://ptb.discord.com/api/v10/webhooks/123456789012345678/opaque_token-123",
            "https://canary.discord.com/api/webhooks/123456789012345678/opaque_token-123?wait=false",
            "https://discordapp.com/api/webhooks/123456789012345678/opaque_token-123",
        ]
        for raw in variants {
            let parsed = try #require(DiscordWebhookURL(parsing: raw), "\(raw)")
            #expect(parsed.webhookID == "123456789012345678")
            #expect(parsed.token == "opaque_token-123")
            #expect(!parsed.hasThreadTarget)
            #expect(parsed.executionURL.absoluteString == "https://discord.com/api/v10/webhooks/123456789012345678/opaque_token-123?wait=true")
        }

        let threaded = try #require(DiscordWebhookURL(
            parsing: "https://discord.com/api/webhooks/123456789012345678/opaque_token-123?thread_id=987654321098765432"
        ))
        #expect(threaded.hasThreadTarget)
        #expect(threaded.threadID == "987654321098765432")
        #expect(threaded.executionURL.absoluteString == "https://discord.com/api/v10/webhooks/123456789012345678/opaque_token-123?wait=true&thread_id=987654321098765432")

        let rejected = [
            "http://discord.com/api/webhooks/123456789012345678/opaque_token",
            "https://evil.example.com/api/webhooks/123456789012345678/opaque_token",
            "https://user@discord.com/api/webhooks/123456789012345678/opaque_token",
            "https://discord.com:443/api/webhooks/123456789012345678/opaque_token",
            "https://discord.com/api/webhooks/123456789012345678/opaque_token#frag",
            "https://discord.com/api/webhooks/123456789012345678/opaque_token/extra",
            "https://discord.com/api/webhooks/123456789012345678/a%2fb",
            "https://discord.com/api/webhooks/12345/opaque_token",
            "https://discord.com/api/webhooks/123456789012345678/opaque_token?unknown=1",
            "https://discord.com/api/webhooks/123456789012345678/opaque_token?thread_id=12345",
            "https://discord.com/api/webhooks/123456789012345678/opaque_token?thread_id=987654321098765432&thread_id=987654321098765433",
        ]
        for raw in rejected {
            #expect(DiscordWebhookURL(parsing: raw) == nil, "\(raw)")
        }
    }

    @Test func wireEncoderAlwaysSetsEmptyAllowedMentionsAndValidCRLFMultipartFraming() throws {
        let jsonEncoded = try DiscordWebhookWireEncoder.encode(
            DiscordWebhookPayload(content: "Hello @everyone")
        )
        #expect(jsonEncoded.contentType == "application/json; charset=utf-8")
        let jsonObj = try #require(JSONSerialization.jsonObject(with: jsonEncoded.body) as? [String: Any])
        let allowed = try #require(jsonObj["allowed_mentions"] as? [String: Any])
        #expect((allowed["parse"] as? [String]) == [])

        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let multipart = try DiscordWebhookWireEncoder.encode(
            DiscordWebhookPayload(
                content: "Photo @here",
                attachments: [
                    .init(fileName: "weird\"name\\test.png", mimeType: "image/png", data: png),
                ]
            ),
            boundary: "FIXEDBOUNDARY"
        )
        #expect(multipart.contentType == "multipart/form-data; boundary=FIXEDBOUNDARY")
        let bodyString = String(decoding: multipart.body, as: UTF8.self)
        #expect(bodyString.contains("--FIXEDBOUNDARY\r\nContent-Disposition: form-data; name=\"payload_json\"\r\n"))
        #expect(bodyString.contains("\"allowed_mentions\":{\"parse\":[]}"))
        #expect(bodyString.contains("name=\"files[0]\"; filename=\"weirdnametest.png\"\r\n"))
        #expect(bodyString.hasSuffix("--FIXEDBOUNDARY--\r\n"))
    }

    @Test func clientVerifiesConfirmedRedirects429RevokedChannelUnavailableAndDeliveryUnknown() async throws {
        // 1. Confirmed 200 with verified message ID + channel ID, User-Agent, and allowLoopback == false.
        let capturedRequests = Recorder<SafeHTTPHopRequest>()
        let okClient = DiscordWebhookClient(
            appVersion: "1.2.3",
            resolveAddresses: { _, allowLoopback in
                #expect(!allowLoopback)
                return [Self.publicIP]
            },
            executeHop: { request, onHeaders, onBodyChunk in
                capturedRequests.record(request)
                let head = SafeHTTPResponseHead(statusCode: 200, headers: [("Content-Type", "application/json")])
                if try onHeaders(head) == .streamBody {
                    try onBodyChunk(Data(#"{"id":"345678901234567890","channel_id":"234567890123456789"}"#.utf8))
                }
                return head
            }
        )
        let okResult = await okClient.sendTestMessage(to: Self.validWebhook)
        #expect(okResult == .confirmed(messageID: "345678901234567890", channelID: "234567890123456789"))
        let sentRequest = try #require(capturedRequests.values.first)
        #expect(sentRequest.method == "POST")
        #expect(sentRequest.userAgent == "DiscordBot (https://github.com/fluffyrabbot/ulb, 1.2.3)")
        #expect(!sentRequest.allowLoopback)

        // 2. 302 redirect fails closed without replay.
        let redirectClient = DiscordWebhookClient(
            resolveAddresses: { _, _ in [Self.publicIP] },
            executeHop: { _, onHeaders, _ in
                let head = SafeHTTPResponseHead(statusCode: 302, headers: [("Location", "https://evil.example.com/")])
                _ = try onHeaders(head)
                return head
            }
        )
        if case .unsent = await redirectClient.sendTestMessage(to: Self.validWebhook) {
            // Expected refusal
        } else {
            Issue.record("Expected redirect to fail closed as .unsent")
        }

        // 3. 429 rate limit parses JSON retry_after + global.
        let rateLimitClient = DiscordWebhookClient(
            resolveAddresses: { _, _ in [Self.publicIP] },
            executeHop: { _, onHeaders, onBodyChunk in
                let head = SafeHTTPResponseHead(statusCode: 429, headers: [("Retry-After", "2")])
                if try onHeaders(head) == .streamBody {
                    try onBodyChunk(Data(#"{"retry_after":3.5,"global":true}"#.utf8))
                }
                return head
            }
        )
        #expect(await rateLimitClient.sendTestMessage(to: Self.validWebhook) == .rateLimited(retryAfterSeconds: 3.5, isGlobal: true))

        // 4. 404 code 10015 revokes webhook; 404 code 10003 marks channel unavailable without revoking.
        let revokedClient = DiscordWebhookClient(
            resolveAddresses: { _, _ in [Self.publicIP] },
            executeHop: { _, onHeaders, onBodyChunk in
                let head = SafeHTTPResponseHead(statusCode: 404)
                if try onHeaders(head) == .streamBody {
                    try onBodyChunk(Data(#"{"code":10015,"message":"Unknown Webhook"}"#.utf8))
                }
                return head
            }
        )
        #expect(await revokedClient.sendTestMessage(to: Self.validWebhook) == .webhookRevoked(code: 10015, message: "Unknown Webhook"))

        let channelMissingClient = DiscordWebhookClient(
            resolveAddresses: { _, _ in [Self.publicIP] },
            executeHop: { _, onHeaders, onBodyChunk in
                let head = SafeHTTPResponseHead(statusCode: 404)
                if try onHeaders(head) == .streamBody {
                    try onBodyChunk(Data(#"{"code":10003,"message":"Unknown Channel"}"#.utf8))
                }
                return head
            }
        )
        #expect(await channelMissingClient.sendTestMessage(to: Self.validWebhook) == .targetChannelUnavailable(code: 10003, message: "Unknown Channel"))

        // 5. Post-send timeout reports deliveryUnknown.
        let unknownClient = DiscordWebhookClient(
            resolveAddresses: { _, _ in [Self.publicIP] },
            executeHop: { _, _, _ in
                throw SafeFetchError.deliveryUnknown("socket closed after upload")
            }
        )
        #expect(await unknownClient.sendTestMessage(to: Self.validWebhook) == .deliveryUnknown(reason: "socket closed after upload"))
    }

    @Test(arguments: ["receive", "incomplete EOF", "parse", "cancellation"])
    func failuresAfterTransmittingAreAmbiguous(_ stage: String) async throws {
        let transportError: any Error = switch stage {
        case "receive": SafeFetchError.networkFailure("receive failed")
        case "incomplete EOF": SafeFetchError.invalidResponse
        case "parse": SafeFetchError.invalidResponse
        default: CancellationError()
        }
        for started in [false, true] {
            let client = DiscordWebhookClient(
                resolveAddresses: { _, _ in [Self.publicIP] },
                executeHop: { request, _, _ in
                    throw SafeHTTPTransport.transmissionFailure(
                        transportError, method: request.method, transmissionStarted: started
                    )
                }
            )
            let result = await client.sendTestMessage(to: Self.validWebhook)
            if started {
                #expect(result == .deliveryUnknown(reason: transportError.localizedDescription))
            } else {
                #expect(result == .unsent(reason: transportError.localizedDescription))
            }
        }
    }

    @Test func webhookDNSConsumesTheSharedHopDeadline() async throws {
        let releaseResolver = DispatchSemaphore(value: 0)
        defer { releaseResolver.signal() }
        let hops = Recorder<URL>()
        let client = DiscordWebhookClient(
            timeout: 0.05,
            resolveAddresses: { _, _ in
                _ = releaseResolver.wait(timeout: .now() + 5)
                return [Self.publicIP]
            },
            executeHop: { request, _, _ in
                hops.record(request.url)
                throw SafeFetchError.invalidResponse
            }
        )

        #expect(await client.sendTestMessage(to: Self.validWebhook) == .unsent(reason: SafeFetchError.timedOut.localizedDescription))
        #expect(hops.values.isEmpty)
    }

    @Test func storeScopedWebhookBindingsNeverLeakAcrossStoresOrExternalReactions() throws {
        let workStore = try TemporaryStore()
        let personalStore = try TemporaryStore()
        let settingsFile = workStore.directory.appending(path: "settings.json")
        let settingsStore = HostSettingsStore(file: settingsFile)

        let destination = DiscordWebhookDestination(name: "#team-refs", channelLabel: "#team-refs", hasThreadTarget: false)
        let heart = Reaction.standard[1]
        let externalX = Reaction(
            id: "x-like",
            emoji: "🤍",
            title: "Liked on X",
            icon: ReactionIcon(name: "brand-x", tint: .gray),
            externalIdentifier: ExternalReaction.likeOnX.rawValue
        )

        try workStore.store.establishIdentity()
        try personalStore.store.establishIdentity()
        try settingsStore.mutate { settings in
            settings.discordWebhooks.append(destination)
            let boundHeart = settings.setWebhookBinding(destination.id, for: heart, in: workStore.store)
            let boundExternal = settings.setWebhookBinding(destination.id, for: externalX, in: workStore.store)
            #expect(boundHeart)
            #expect(!boundExternal)
        }

        let loaded = settingsStore.read()
        // Bound in workStore, NOT in personalStore even though both share standard ReactionID("heart").
        #expect(loaded.webhookDestination(for: heart, in: workStore.store)?.id == destination.id)
        #expect(loaded.webhookDestination(for: heart, in: personalStore.store) == nil)
        #expect(loaded.webhookDestination(for: externalX, in: workStore.store) == nil)

        // Verify settings.json never holds webhook URLs or secrets.
        let rawSettings = try String(contentsOf: settingsFile, encoding: .utf8)
        #expect(!rawSettings.contains("discord.com/api/webhooks"))

        // Deleting the destination clears all bindings cleanly.
        try settingsStore.mutate { settings in
            settings.removeWebhookDestination(id: destination.id)
        }
        #expect(settingsStore.read().webhookDestination(for: heart, in: workStore.store) == nil)
        #expect(settingsStore.read().reactionWebhookBindings.isEmpty)
    }

    @Test func aBindingFollowsItsStoreToAnotherFolderAndNeverToACopy() throws {
        let temporary = try TemporaryStore()
        let known = KnownStores(file: temporary.directory.appending(path: "known-stores.json"))
        let original = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: nil, knownStores: known)
        try original.establishIdentity()
        let destination = DiscordWebhookDestination(name: "#team-refs")
        let heart = Reaction.standard[1]
        var settings = HostSettings()
        settings.discordWebhooks = [destination]
        let bound = settings.setWebhookBinding(destination.id, for: heart, in: original)
        #expect(bound)

        // Moved to another folder, as in Finder, and opened there by the application.
        let moved = temporary.directory.appending(path: "Moved Store", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: original.rootDirectory, to: moved)
        let store = ItemStore(rootDirectory: moved, catalogCacheDirectory: nil, knownStores: known)
        #expect(settings.webhookDestination(for: heart, in: store)?.id == destination.id)
        try store.establishIdentity()

        // A copy of it sends nothing anywhere, until it is opened and is another store.
        let duplicate = temporary.directory.appending(path: "Moved Store copy", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: moved, to: duplicate)
        let copy = ItemStore(rootDirectory: duplicate, catalogCacheDirectory: nil, knownStores: known)
        #expect(settings.webhookDestination(for: heart, in: copy) == nil)
        try copy.establishIdentity()
        #expect(settings.webhookDestination(for: heart, in: copy) == nil)
        #expect(settings.webhookDestination(for: heart, in: store)?.id == destination.id)
    }

    @Test func aBindingSavedByFolderIsReadUntilItIsNextChanged() throws {
        let temporary = try TemporaryStore()
        let first = DiscordWebhookDestination(name: "#first")
        let second = DiscordWebhookDestination(name: "#second")
        let heart = Reaction.standard[1]
        let saved = StoreScopedReactionKey.legacy(storeDirectory: temporary.store.rootDirectory, reactionID: heart.id).storageKey
        var settings = HostSettings()
        settings.discordWebhooks = [first, second]
        settings.reactionWebhookBindings = [saved: first.id]
        #expect(settings.webhookDestination(for: heart, in: temporary.store)?.id == first.id)

        let identity = try #require(try temporary.store.establishIdentity())
        #expect(settings.webhookDestination(for: heart, in: temporary.store)?.id == first.id)
        let rebound = settings.setWebhookBinding(second.id, for: heart, in: temporary.store)
        #expect(rebound)
        #expect(settings.reactionWebhookBindings == [
            StoreScopedReactionKey.make(store: identity, reactionID: heart.id).storageKey: second.id,
        ])
        settings.clearWebhookBinding(for: heart.id, in: temporary.store)
        #expect(settings.reactionWebhookBindings.isEmpty)
    }
}
