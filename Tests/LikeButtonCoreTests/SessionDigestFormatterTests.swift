// SPDX-License-Identifier: MIT

import Foundation
import Testing
import LikeButtonCore

@Suite struct SessionDigestFormatterTests {
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let bookmark = Reaction.standard[3]
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func formatsVisibleItemsWithAngleBracketedURLsProductMetadataAndTopReactions() throws {
        let reactionsByID: [ReactionID: Reaction] = [
            like.id: like,
            love.id: love,
            bookmark.id: bookmark,
        ]
        let items: [Item] = [
            Item(
                id: ItemID("❤️ Love/2026-11-29 10-00-00 Swift Guide.webloc"),
                reactionIdentifier: love.id,
                payload: .link(URL(string: "https://swift.org/documentation/")!),
                provenance: Provenance(method: .browserExtension, title: "Swift Documentation"),
                captureDate: date
            ),
            Item(
                id: ItemID("❤️ Love/2026-11-29 10-02-00 Desk Lamp.webloc"),
                reactionIdentifier: love.id,
                payload: .link(URL(string: "https://shop.example.com/lamp")!),
                provenance: Provenance(
                    method: .browserExtension,
                    title: "Minimal Desk Lamp",
                    product: ProductSnapshot(price: "$89.00", currency: "USD", brand: "Lumina", merchant: "DesignStore")
                ),
                captureDate: date.addingTimeInterval(120)
            ),
            Item(
                id: ItemID("🔖 Read Later/2026-11-29 10-05-00 Local Sketch.png"),
                reactionIdentifier: bookmark.id,
                payload: .image(fileName: "2026-11-29 10-05-00 Local Sketch.png"),
                provenance: Provenance(method: .drop),
                captureDate: date.addingTimeInterval(300)
            ),
        ]

        let digest = SessionDigestFormatter.format(
            items: items,
            heading: "Today, 10:00 AM",
            reactionsByID: reactionsByID,
            target: .clipboard
        )

        #expect(digest.itemCount == 3)
        #expect(!digest.containsDirectMessageItem)
        #expect(digest.parts.count == 1)
        let text = try #require(digest.parts.first)
        #expect(text.contains("**Saved sitting — Today, 10:00 AM (3 items)** · ❤️ Love, 🔖 Read Later"))
        #expect(text.contains("- Swift Documentation — <https://swift.org/documentation/>"))
        #expect(text.contains("- Minimal Desk Lamp — $89.00 USD · Lumina · DesignStore — <https://shop.example.com/lamp>"))
        #expect(text.contains("- Local Sketch"))
        #expect(!text.contains("file://"))
    }

    @Test func redactsCredentialWebhookSignedCDNAndLocalURLsAndFlagsDirectMessages() throws {
        let items: [Item] = [
            Item(
                id: ItemID("👍 Like/a.webloc"),
                reactionIdentifier: like.id,
                payload: .link(URL(string: "https://user:secret@private.example.com/doc")!),
                provenance: Provenance(method: .browserExtension, title: "Private Cred Link"),
                captureDate: date
            ),
            Item(
                id: ItemID("👍 Like/b.webloc"),
                reactionIdentifier: like.id,
                payload: .link(URL(string: "https://discord.com/api/webhooks/123456789012345678/SECRET_WEBHOOK_TOKEN")!),
                provenance: Provenance(method: .clipboard, title: "Webhook URL"),
                captureDate: date
            ),
            Item(
                id: ItemID("👍 Like/c.png"),
                reactionIdentifier: like.id,
                payload: .image(fileName: "c.png"),
                provenance: Provenance(
                    method: .drop,
                    sourceURL: URL(string: "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/c.png?ex=7fffffff&hm=SENTINEL_HMAC")!,
                    title: "Signed Image"
                ),
                captureDate: date
            ),
            Item(
                id: ItemID("👍 Like/d.txt"),
                reactionIdentifier: like.id,
                payload: .text("DM note"),
                provenance: Provenance(
                    method: .browserExtension,
                    title: "DM Note",
                    pageURL: URL(string: "https://ptb.discord.com/channels/@me/234567890123456789/345678901234567890")!
                ),
                captureDate: date
            ),
        ]

        let digest = SessionDigestFormatter.format(items: items, target: .clipboard)
        #expect(digest.containsDirectMessageItem)
        let text = try #require(digest.parts.first)
        #expect(!text.contains("user:secret"))
        #expect(!text.contains("SECRET_WEBHOOK_TOKEN"))
        #expect(!text.contains("SENTINEL_HMAC"))
        #expect(text.contains("- Private Cred Link\n"))
        #expect(text.contains("- Webhook URL\n"))
        #expect(text.contains("- Signed Image\n"))
        #expect(text.contains("<https://discord.com/channels/@me/234567890123456789/345678901234567890>"))
    }

    @Test func neutralizesMentionsForClipboardTargetOnly() throws {
        let item = Item(
            id: ItemID("👍 Like/mention.txt"),
            reactionIdentifier: like.id,
            payload: .text("Ping @everyone and @HERE and <@123456> and <@&987654>"),
            provenance: Provenance(method: .clipboard, title: "Alert @everyone @here <@!42> <@&99>"),
            captureDate: date
        )

        let clipboardDigest = SessionDigestFormatter.format(items: [item], target: .clipboard)
        let clipboardText = try #require(clipboardDigest.parts.first)
        #expect(!clipboardText.contains("@everyone"))
        #expect(!clipboardText.contains("@here"))
        #expect(!clipboardText.contains("<@!42>"))
        #expect(!clipboardText.contains("<@&99>"))
        #expect(clipboardText.contains("@\u{200B}everyone"))
        #expect(clipboardText.contains("@\u{200B}here"))
        #expect(clipboardText.contains("<\u{40}\u{200B}!42>"))
        #expect(clipboardText.contains("<\u{40}\u{200B}&99>"))

        let webhookDigest = SessionDigestFormatter.format(items: [item], target: .webhook)
        let webhookText = try #require(webhookDigest.parts.first)
        #expect(webhookText.contains("@everyone"))
        #expect(!webhookText.contains("\u{200B}"))
    }

    @Test func deterministicallySplitsLongSittingsUnderCharacterBudget() {
        let items: [Item] = (1...25).map { index in
            Item(
                id: ItemID("👍 Like/item-\(index).webloc"),
                reactionIdentifier: like.id,
                payload: .link(URL(string: "https://example.com/articles/long-slug-number-\(index)")!),
                provenance: Provenance(method: .browserExtension, title: "Article \(index) — Detailed Architecture Notes"),
                captureDate: date.addingTimeInterval(Double(index * 10))
            )
        }

        let budget = 400
        let digest = SessionDigestFormatter.format(
            items: items,
            heading: "Morning Research",
            reactionsByID: [like.id: like],
            target: .clipboard,
            maximumPartLength: budget
        )

        #expect(digest.parts.count > 2)
        for (index, part) in digest.parts.enumerated() {
            #expect(part.count <= budget, "Part \(index + 1) exceeded budget: \(part.count)")
            #expect(part.contains("(Part \(index + 1)/\(digest.parts.count))"))
        }
        let joined = digest.parts.joined(separator: "\n")
        for index in 1...25 {
            #expect(joined.contains("Article \(index) — Detailed Architecture Notes"))
        }
    }
}
