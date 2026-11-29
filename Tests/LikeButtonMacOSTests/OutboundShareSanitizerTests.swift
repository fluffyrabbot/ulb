// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import Testing
@testable import LikeButtonCore
@testable import LikeButtonMacOS

@Suite struct OutboundShareSanitizerTests {
    private static let minimalPNG = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0,
        0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x89, 0x99,
        0x3D, 0x1D, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45,
        0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ])
    private let love = Reaction.standard[1]

    @Test func outboundImageUploadStripsEmbeddedULBProvenanceChunkAndFlagsDM() throws {
        let temporary = try TemporaryStore()
        let dmPermalink = URL(string: "https://discord.com/channels/@me/234567890123456789/345678901234567890")!
        let secretTitle = "PRIVATE_DM_PROVENANCE_SENTINEL"

        let saved = try temporary.store.save(
            Capture(
                content: .image(Self.minimalPNG, typeIdentifier: "public.png"),
                sourceURL: URL(string: "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/shot.png")!,
                title: secretTitle,
                pageURL: dmPermalink
            ),
            reaction: love,
            method: .browserExtension
        )

        // Confirm on-disk file DOES contain embedded ULB iTXt metadata before sanitization.
        let storedBytes = try Data(contentsOf: temporary.store.fileURL(of: saved))
        #expect(ImageMetadata.readRecord(from: storedBytes)?.provenance.title == secretTitle)

        // Sanitized outbound payload strips ULB provenance completely from uploaded bytes.
        let prepared = try OutboundShareSanitizer.prepareSingleItem(saved, in: temporary.store)
        #expect(prepared.containsDirectMessageItem)
        #expect(prepared.payloads.count == 1)
        let attachment = try #require(prepared.payloads[0].attachments.first)
        #expect(ImageMetadata.readRecord(from: attachment.data) == nil)
        #expect(attachment.data.range(of: Data(secretTitle.utf8)) == nil)
        #expect(attachment.data.range(of: Data("com.memorysynchub.universal-like-button.record".utf8)) == nil)
        #expect(attachment.data == Self.minimalPNG)
    }

    @Test func outboundLinkRedactsCredentialAndWebhookURLs() throws {
        let temporary = try TemporaryStore()
        let credItem = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://alice:topsecret@intranet.example.com/doc")!),
                title: "Intranet Doc"
            ),
            reaction: love,
            method: .clipboard
        )
        let webhookItem = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://discord.com/api/webhooks/123456789012345678/SUPER_SECRET_TOKEN")!),
                title: "My Webhook"
            ),
            reaction: love,
            method: .clipboard
        )

        let credPrepared = try OutboundShareSanitizer.prepareSingleItem(credItem, in: temporary.store)
        #expect(!(credPrepared.payloads[0].content?.contains("topsecret") ?? true))

        let webhookPrepared = try OutboundShareSanitizer.prepareSingleItem(webhookItem, in: temporary.store)
        #expect(!(webhookPrepared.payloads[0].content?.contains("SUPER_SECRET_TOKEN") ?? true))
    }
}
