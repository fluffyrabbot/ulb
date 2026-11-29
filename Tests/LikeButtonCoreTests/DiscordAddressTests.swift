// SPDX-License-Identifier: MIT

import Foundation
import Testing
import LikeButtonCore

@Suite struct DiscordAddressTests {
    @Test func parsesCanonicalGuildAndDirectMessagePermalinks() throws {
        let guildVariants = [
            "https://discord.com/channels/123456789012345678/234567890123456789/345678901234567890",
            "https://ptb.discord.com/channels/123456789012345678/234567890123456789/345678901234567890",
            "https://canary.discord.com/channels/123456789012345678/234567890123456789/345678901234567890",
            "https://discordapp.com/channels/123456789012345678/234567890123456789/345678901234567890",
            "https://www.discord.com/channels/123456789012345678/234567890123456789/345678901234567890?ref=1#top",
        ]
        for raw in guildVariants {
            let url = try #require(URL(string: raw))
            let parsed = try #require(DiscordAddress.message(from: url), "\(raw)")
            #expect(parsed.guildIdentifier == "123456789012345678")
            #expect(parsed.channelIdentifier == "234567890123456789")
            #expect(parsed.messageIdentifier == "345678901234567890")
            #expect(!parsed.isDirectMessage)
            #expect(parsed.canonicalURL.absoluteString == "https://discord.com/channels/123456789012345678/234567890123456789/345678901234567890")
            #expect(parsed.subjectKey == "234567890123456789/345678901234567890")
        }

        let dmURL = try #require(URL(string: "https://ptb.discord.com/channels/@me/234567890123456789/345678901234567890"))
        let dm = try #require(DiscordAddress.message(from: dmURL))
        #expect(dm.isDirectMessage)
        #expect(dm.guildIdentifier == "@me")
        #expect(dm.canonicalURL.absoluteString == "https://discord.com/channels/@me/234567890123456789/345678901234567890")
        #expect(dm.subjectKey == "234567890123456789/345678901234567890")
    }

    @Test func rejectsMalformedOrNonDiscordMessageURLs() throws {
        let rejected = [
            "http://discord.com/channels/123456789012345678/234567890123456789/345678901234567890",
            "https://discord.com:443/channels/123456789012345678/234567890123456789/345678901234567890",
            "https://user@discord.com/channels/123456789012345678/234567890123456789/345678901234567890",
            "https://discord.com/channels/12345/234567890123456789/345678901234567890",
            "https://discord.com/channels/123456789012345678/234567890123456789",
            "https://discord.com/channels/123456789012345678/234567890123456789/345678901234567890/extra",
            "https://evil-discord.com/channels/123456789012345678/234567890123456789/345678901234567890",
        ]
        for raw in rejected {
            let url = try #require(URL(string: raw))
            #expect(DiscordAddress.message(from: url) == nil, "\(raw)")
        }
    }

    @Test func parsesSignedAttachmentsWithProxyFullResCandidateAndStrippedProvenance() throws {
        let proxyRaw = "https://media.discordapp.net/attachments/123456789012345678/234567890123456789/my%20diagram.png?ex=6789abcd&is=67885a4d&hm=deadbeef1234&format=webp&width=640&height=480&keep=1"
        let proxyURL = try #require(URL(string: proxyRaw))
        let attachment = try #require(DiscordAddress.attachment(from: proxyURL))

        #expect(attachment.channelIdentifier == "123456789012345678")
        #expect(attachment.attachmentIdentifier == "234567890123456789")
        #expect(attachment.fileName == "my diagram.png")
        #expect(attachment.hasSignedToken)
        #expect(attachment.expiryDate == Date(timeIntervalSince1970: TimeInterval(0x6789abcd)))
        #expect(attachment.isExpired(at: Date(timeIntervalSince1970: TimeInterval(0x6789abcd))))
        #expect(!attachment.isExpired(at: Date(timeIntervalSince1970: TimeInterval(0x6789abcc))))

        #expect(attachment.fetchCandidates.count == 2)
        #expect(attachment.fetchCandidates[0].absoluteString == "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/my%20diagram.png?ex=6789abcd&is=67885a4d&hm=deadbeef1234&keep=1")
        #expect(attachment.fetchCandidates[1] == proxyURL)
        #expect(attachment.durableSourceURL.absoluteString == "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/my%20diagram.png?keep=1")

        let directRaw = "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/photo.jpg?ex=6789abcd&is=67885a4d&hm=secret"
        let directURL = try #require(URL(string: directRaw))
        let direct = try #require(DiscordAddress.attachment(from: directURL))
        #expect(direct.fetchCandidates == [directURL])
        #expect(direct.durableSourceURL.absoluteString == "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/photo.jpg")
    }

    @Test func detectsSignedTokensAndSanitizesOnlyDiscordURLs() throws {
        let signed = try #require(URL(string: "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/a.png?ex=7fffffff&is=60000000&hm=SENTINEL"))
        #expect(DiscordAddress.containsSignedAttachmentToken(signed))
        let sanitized = DiscordAddress.sanitizingProvenanceURL(signed)
        #expect(!DiscordAddress.containsSignedAttachmentToken(sanitized))
        #expect(!sanitized.absoluteString.contains("SENTINEL"))
        #expect(sanitized.absoluteString == "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/a.png")

        let nonDiscord = try #require(URL(string: "https://example.com/file.png?ex=1&is=2&hm=3"))
        #expect(!DiscordAddress.containsSignedAttachmentToken(nonDiscord))
        #expect(DiscordAddress.sanitizingProvenanceURL(nonDiscord) == nonDiscord)
    }

    @Test func parsesAndValidatesCustomEmojiURLs() throws {
        let raw = try #require(URL(string: "https://cdn.discordapp.com/emojis/123456789012345678.webp?size=96&quality=lossless"))
        let emoji = try #require(DiscordAddress.customEmoji(from: raw))
        #expect(emoji.identifier == "123456789012345678")
        #expect(emoji.fileExtension == "webp")
        #expect(emoji.canonicalURL.absoluteString == "https://cdn.discordapp.com/emojis/123456789012345678.webp")
        #expect(emoji.fetchURL.absoluteString == "https://cdn.discordapp.com/emojis/123456789012345678.webp?size=128")

        let invalid = [
            "https://cdn.discordapp.com/emojis/123456789012345678.svg",
            "https://cdn.discordapp.com/emojis/12345.png",
            "https://media.discordapp.net/emojis/123456789012345678.png",
            "http://cdn.discordapp.com/emojis/123456789012345678.png",
        ]
        for candidate in invalid {
            let url = try #require(URL(string: candidate))
            #expect(DiscordAddress.customEmoji(from: url) == nil, "\(candidate)")
        }
    }
}
