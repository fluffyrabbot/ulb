// SPDX-License-Identifier: MIT

import AppKit
@testable import LikeButtonCore
@testable import LikeButtonHost
@testable import LikeButtonMacOS
import os
import SafeFetch
import Testing

@MainActor
@Suite struct DiscordWebhookControllerTests {
    private final class InMemorySecretStore: DiscordWebhookSecretStoring, @unchecked Sendable {
        private let state = OSAllocatedUnfairLock(initialState: [UUID: DiscordWebhookURL]())

        func save(_ webhookURL: DiscordWebhookURL, for destinationID: UUID) throws {
            state.withLock { $0[destinationID] = webhookURL }
        }

        func load(for destinationID: UUID) throws -> DiscordWebhookURL {
            guard let url = state.withLock({ $0[destinationID] }) else {
                throw DiscordWebhookKeychainError.notFound
            }
            return url
        }

        func delete(for destinationID: UUID) throws {
            _ = state.withLock { $0.removeValue(forKey: destinationID) }
        }
    }

    private final class SentPayloadsBox: @unchecked Sendable {
        private let state = OSAllocatedUnfairLock(initialState: [(DiscordWebhookPayload, DiscordWebhookURL)]())

        func append(_ payload: DiscordWebhookPayload, url: DiscordWebhookURL) {
            state.withLock { $0.append((payload, url)) }
        }

        var items: [(DiscordWebhookPayload, DiscordWebhookURL)] {
            state.withLock { $0 }
        }
    }

    private static let sampleWebhookURLString = "https://discord.com/api/webhooks/123456789012345678/SECRET_TOKEN_ALPHA_12345"
    private static let threadWebhookURLString = "https://ptb.discord.com/api/webhooks/123456789012345678/SECRET_TOKEN_THREAD_999?thread_id=987654321098765432"

    private static func makePNG(color: NSColor = .systemBlue) throws -> Data {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 16,
            pixelsHigh: 16,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: 16, height: 16).fill()
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test func destinationCRUDKeepsSecretsOutOfSettingsJSONAndTracksRevocation() async throws {
        let temporary = try TemporaryStore()
        let secrets = InMemorySecretStore()
        let nextResult = OSAllocatedUnfairLock<DiscordWebhookDeliveryResult>(
            initialState: .confirmed(messageID: "555555555555555555", channelID: "444444444444444444")
        )
        let controller = DiscordWebhookController(
            settings: temporary.settings,
            secretStore: secrets,
            sendPayload: { _, _ in nextResult.withLock { $0 } }
        )

        #expect(throws: DiscordWebhookControllerError.emptyName) {
            try controller.addDestination(name: "   ", rawWebhookURL: Self.sampleWebhookURLString)
        }
        #expect(throws: DiscordWebhookControllerError.invalidWebhookURL) {
            try controller.addDestination(name: "Bad", rawWebhookURL: "https://example.com/api/webhooks/123/abc")
        }

        let destination = try controller.addDestination(
            name: "Design Inspo",
            rawWebhookURL: Self.threadWebhookURLString,
            channelLabel: "#inspo",
            guildLabel: "Studio"
        )
        #expect(destination.hasThreadTarget)
        #expect(controller.destinations.count == 1)

        // Verify secret token never lands in settings.json on disk.
        let settingsText = try String(contentsOf: temporary.settings.file, encoding: .utf8)
        #expect(!settingsText.contains("SECRET_TOKEN_THREAD_999"))
        #expect(settingsText.contains("Design Inspo"))

        // Confirmed test message
        let confirmed = await controller.sendTestMessage(to: destination.id)
        #expect(confirmed == .confirmed(messageID: "555555555555555555"))
        #expect(!controller.revokedDestinationIDs.contains(destination.id))

        // Target channel unavailable (10003) does NOT revoke the webhook
        nextResult.withLock { $0 = .targetChannelUnavailable(code: 10003, message: "Unknown Channel") }
        let channelError = await controller.sendTestMessage(to: destination.id)
        if case .unsent(let reason) = channelError {
            #expect(reason.contains("Unknown Channel"))
        } else {
            Issue.record("Expected unsent for 10003, got \(channelError)")
        }
        #expect(!controller.revokedDestinationIDs.contains(destination.id))

        // Unknown Webhook (10015) marks destination revoked until URL is rotated
        nextResult.withLock { $0 = .webhookRevoked(code: 10015, message: "Unknown Webhook") }
        let revoked = await controller.sendTestMessage(to: destination.id)
        if case .unsent = revoked {} else { Issue.record("Expected unsent for revoked webhook") }
        #expect(controller.revokedDestinationIDs.contains(destination.id))

        // Rotating URL clears revoked status and updates hasThreadTarget
        try controller.updateDestinationURL(Self.sampleWebhookURLString, for: destination.id)
        #expect(!controller.revokedDestinationIDs.contains(destination.id))
        #expect(controller.destinations.first?.hasThreadTarget == false)

        // Delivery Unknown reports distinctly
        nextResult.withLock { $0 = .deliveryUnknown(reason: "Socket closed after upload.") }
        let unknown = await controller.sendTestMessage(to: destination.id)
        #expect(unknown.badgeTitle == "Delivery Unknown")

        // Deleting removes both secret and destination
        try controller.deleteDestination(destination.id)
        #expect(controller.destinations.isEmpty)
        #expect(throws: DiscordWebhookKeychainError.notFound) {
            try secrets.load(for: destination.id)
        }
    }

    @Test func sendItemsBatchesFourAttachmentsPerMessageStripsProvenanceAndFlagsDMs() async throws {
        let temporary = try TemporaryStore()
        let secrets = InMemorySecretStore()
        let sent = SentPayloadsBox()
        let controller = DiscordWebhookController(
            settings: temporary.settings,
            secretStore: secrets,
            sendPayload: { payload, url in
                sent.append(payload, url: url)
                return .confirmed(messageID: "90000000000000000\(sent.items.count)", channelID: "800000000000000001")
            }
        )
        let destination = try controller.addDestination(name: "Art", rawWebhookURL: Self.sampleWebhookURLString)

        let png = try Self.makePNG()
        let reaction = Reaction.standard[0]
        let dmURL = try #require(URL(string: "https://discord.com/channels/@me/222222222222222222/333333333333333333"))
        var savedItems: [Item] = []
        for index in 0..<5 {
            let item = try temporary.store.save(
                Capture(
                    content: .image(png, typeIdentifier: "public.png"),
                    title: "Sketch \(index)",
                    pageURL: index == 0 ? dmURL : URL(string: "https://example.com/post/\(index)")
                ),
                reaction: reaction,
                method: .drop
            )
            savedItems.append(item)
        }

        #expect(DiscordWebhookController.containsDirectMessageItem(in: savedItems))
        let operation = await controller.deliverItems(savedItems, in: temporary.store, to: destination.id, comment: "Batch share")
        let report = operation.report
        #expect(report.isAllConfirmed)
        #expect(report.confirmedCount == 5)
        #expect(sent.items.count == 2)
        #expect(sent.items[0].0.attachments.count == 4)
        #expect(sent.items[1].0.attachments.count == 1)
        #expect(sent.items[0].0.content?.hasPrefix("Batch share\n") == true)

        // Verify embedded ULB provenance metadata (including DM permalink) was stripped from uploaded PNG bytes.
        for (payload, _) in sent.items {
            for attachment in payload.attachments {
                #expect(ImageMetadata.readRecord(from: attachment.data) == nil)
                let rawString = String(decoding: attachment.data, as: UTF8.self)
                #expect(!rawString.contains("@me/222222222222222222"))
            }
        }
    }

    @Test func attachmentPreparationWaitsUntilThePreviousMessageIsSent() async throws {
        let temporary = try TemporaryStore()
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR0sAAAAASUVORK5CYII="
        ))
        let reaction = Reaction.standard[0]
        let items = try (0..<5).map { index in
            try temporary.store.save(Capture(content: .image(png, typeIdentifier: "public.png"), title: "Image \(index)"),
                                     reaction: reaction, method: .drop)
        }
        let last = try #require(items.last)
        let lastFile = temporary.store.fileURL(of: last)
        let sent = SentPayloadsBox()
        let controller = DiscordWebhookController(
            settings: temporary.settings, secretStore: InMemorySecretStore(),
            sendPayload: { payload, url in
                sent.append(payload, url: url)
                do { try FileManager.default.removeItem(at: lastFile) } catch {
                    Issue.record("Could not remove the pending attachment: \(error)")
                }
                return .confirmed(messageID: "sent", channelID: "channel")
            }
        )
        let destination = try controller.addDestination(name: "Friends", rawWebhookURL: Self.sampleWebhookURLString)
        let operation = await controller.deliverItems(items, in: temporary.store, to: destination.id)
        #expect(sent.items.map { $0.0.attachments.count } == [4])
        #expect(operation.report.confirmedCount == 4)
        #expect(operation.report.unsentCount == 1)
        #expect(operation.report.entries.last?.id == last.id.rawValue)
    }

    @Test func retrySendsOnlyUnsentDigestPartsAndPreservesTheirNumbers() async throws {
        let temporary = try TemporaryStore()
        let sent = SentPayloadsBox()
        let controller = DiscordWebhookController(
            settings: temporary.settings, secretStore: InMemorySecretStore(),
            sendPayload: { payload, url in
                sent.append(payload, url: url)
                switch sent.items.count {
                case 2: return .unsent(reason: "Connection failed before upload.")
                case 3: return .deliveryUnknown(reason: "Connection closed after upload.")
                default: return .confirmed(messageID: "sent", channelID: "channel")
                }
            }
        )
        let destination = try controller.addDestination(name: "Friends", rawWebhookURL: Self.sampleWebhookURLString)
        let digest = DiscordSittingDigest(parts: ["First", "Second", "Third"], itemCount: 3, containsDirectMessageItem: false)

        let operation = await controller.deliverDigest(digest, to: destination.id)
        #expect(operation.report.confirmedCount == 1)
        #expect(operation.report.unsentCount == 1)
        #expect(operation.report.deliveryUnknownCount == 1)
        await controller.retry(operation)

        #expect(sent.items.compactMap { $0.0.content } == ["First", "Second", "Third", "Second"])
        #expect(operation.report.entries.map(\.label) == ["Part 1 of 3", "Part 2 of 3", "Part 3 of 3"])
        #expect(operation.report.confirmedCount == 2)
        #expect(operation.report.unsentCount == 0)
        #expect(operation.report.deliveryUnknownCount == 1)
    }

    @Test func storeScopedBindingsIsolateStoresAndClearOnReactionRemoval() throws {
        let storeA = try TemporaryStore()
        let storeB = try TemporaryStore()
        let secrets = InMemorySecretStore()
        let controller = DiscordWebhookController(settings: storeA.settings, secretStore: secrets)
        let destination = try controller.addDestination(name: "Club", rawWebhookURL: Self.sampleWebhookURLString)

        let heart = try #require(Reaction.standard.first { $0.id == "heart" })
        #expect(controller.setBinding(destination.id, for: heart, in: storeA.store.rootDirectory))
        #expect(controller.boundDestination(for: heart, in: storeA.store.rootDirectory)?.id == destination.id)
        #expect(controller.boundDestination(for: heart, in: storeB.store.rootDirectory) == nil)

        // Removing the reaction via ReactionCatalog clears its binding in storeA.
        let catalog = ReactionCatalog(store: storeA.store, settings: storeA.settings)
        catalog.remove(heart)
        controller.reload()
        #expect(controller.boundDestination(for: heart, in: storeA.store.rootDirectory) == nil)
    }

    @Test func dropChuteTriggersOnlyOnBadgedPanelDropAndNeverOnClipboardOrHistoryMove() async throws {
        let temporary = try TemporaryStore()
        let (preferences, removePreferences) = try temporaryPreferences()
        defer { removePreferences() }
        let secrets = InMemorySecretStore()
        let sent = SentPayloadsBox()
        let deliveryOutcome = OSAllocatedUnfairLock<DiscordWebhookDeliveryResult>(
            initialState: .confirmed(messageID: "777777777777777777", channelID: "666666666666666666")
        )
        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: preferences,
            discordWebhookSecretStore: secrets,
            discordWebhookSend: { payload, url in
                sent.append(payload, url: url)
                return deliveryOutcome.withLock { $0 }
            }
        )
        let windows = ApplicationWindows(parts: parts)
        var presentedDropAlerts: [DiscordDropChuteOutcome] = []
        windows.presentDropChuteOutcome = { outcome, _ in
            presentedDropAlerts.append(outcome)
        }
        windows.installPanel(contextMenu: nil)

        let destination = try parts.discordWebhooks.addDestination(
            name: "Friends",
            rawWebhookURL: Self.sampleWebhookURLString
        )
        let like = try #require(parts.catalog.reactions.first)
        #expect(parts.discordWebhooks.setBinding(destination.id, for: like, in: parts.store.rootDirectory))

        // Panel shows outbound badge name for the bound reaction.
        let panel = try #require(windows.panel)
        #expect(panel.dropView.outboundDestinationName(like) == "Friends")

        // 1. Clipboard save (⌃⌥⌘L) must NEVER trigger outbound webhook.
        let clipPasteboard = NSPasteboard.withUniqueName()
        defer { clipPasteboard.releaseGlobally() }
        clipPasteboard.clearContents()
        clipPasteboard.setString("Local clipboard note", forType: .string)
        #expect(parts.captureController.saveClipboard(clipPasteboard, under: like) == .saved)
        try await Task.sleep(for: .milliseconds(100))
        #expect(sent.items.isEmpty)

        // 2. History move onto the bound reaction must NEVER trigger outbound webhook.
        let noteItem = try temporary.store.save(
            Capture(content: .text("Moved in History")),
            reaction: Reaction.standard[1],
            method: .clipboard
        )
        parts.history.reload()
        try await parts.history.move([noteItem], to: like.id)
        try await Task.sleep(for: .milliseconds(100))
        #expect(sent.items.isEmpty)
        #expect(parts.history.undoHelpText.contains("Discord messages already sent are not deleted"))

        // 3. Explicit drop onto the badged floating button cell saves locally first and dispatches!
        let dropPasteboard = NSPasteboard.withUniqueName()
        defer { dropPasteboard.releaseGlobally() }
        dropPasteboard.clearContents()
        dropPasteboard.setString("https://example.com/great-article", forType: .string)
        #expect(panel.dropView.dropHandler(dropPasteboard, like, nil))
        for _ in 0..<40 where sent.items.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(sent.items.count == 1)
        #expect(sent.items[0].0.content?.contains("https://example.com/great-article") == true)
        #expect(presentedDropAlerts.isEmpty)

        // 4. Delivery Unknown reports alert while keeping local saved file untouched.
        deliveryOutcome.withLock { $0 = .deliveryUnknown(reason: "Timed out after sending.") }
        let dropPasteboard2 = NSPasteboard.withUniqueName()
        defer { dropPasteboard2.releaseGlobally() }
        dropPasteboard2.clearContents()
        dropPasteboard2.setString("https://example.com/timeout-article", forType: .string)
        #expect(panel.dropView.dropHandler(dropPasteboard2, like, nil))
        for _ in 0..<40 where presentedDropAlerts.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(presentedDropAlerts.count == 1)
        #expect(presentedDropAlerts[0].report.hasDeliveryUnknown)
        let savedAfterTimeout = try temporary.store.items()
        #expect(savedAfterTimeout.contains {
            if case .link(let url) = $0.payload { return url.absoluteString == "https://example.com/timeout-article" }
            return false
        })
    }

    @Test func reactionDropViewDrawsOutboundBadgeInCollapsedAndExpandedLayouts() throws {
        let allNine = Array(ReactionRegistry.entries.prefix(Reaction.maximumCount).map(\.reaction))
        for orientation in Orientation.allCases {
            let panel = ReactionPanel(reactions: allNine, orientation: orientation)
            let destination = DiscordWebhookDestination(name: "Team")
            panel.dropView.setAppearance(faces: [:], destinations: [allNine[0].id: destination, allNine[8].id: destination])
            // Collapsed first cell with outbound badge + confirmation mark
            panel.dropView.displayIfNeeded()
            panel.dropView.showConfirmation(for: allNine[0])
            panel.dropView.displayIfNeeded()
            #expect(panel.dropView.confirmedIndex == 0)
            #expect(panel.dropView.outboundDestinationName(allNine[0]) == "Team")
            panel.close()
        }
    }

    @Test func shiftCommandDOpensDiscordSendRequestInHistoryAndReview() async throws {
        let temporary = try TemporaryStore()
        let secrets = InMemorySecretStore()
        let webhooks = DiscordWebhookController(settings: temporary.settings, secretStore: secrets)
        let item = try temporary.store.save(
            Capture(content: .text("Shareable note")),
            reaction: Reaction.standard[0],
            method: .clipboard
        )
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(store: temporary.store, catalog: catalog, webhooks: webhooks)
        await history.waitUntilShown()
        history.select(item.id)
        let window = HistoryWindow(history: history)
        defer { window.close() }
        window.setContentSize(NSSize(width: 760, height: 520))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))

        try pressKey("d", modifiers: [.command, .shift], in: window)
        #expect(history.pendingDiscordSend?.itemCount == 1)
        history.pendingDiscordSend = nil

        history.beginReview(at: item)
        await history.waitUntilShown()
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        try pressKey("d", modifiers: [.command, .shift], in: window)
        #expect(history.pendingDiscordSend?.itemCount == 1)
    }
}
