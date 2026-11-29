// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct DiscordArchiveImportTests {
    private static let sentinel = "SENTINEL_IMPORT_HMAC_SECRET_777"
    private let love = Reaction.standard[1]
    private let bookmark = Reaction.standard[3]
    private let fallbackDate = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func importsOfficialDiscordDataPackageDirectoryIntoChosenReactionWithoutLeakingSignedTokens() throws {
        let temporary = try TemporaryStore()
        let messagesRoot = temporary.directory.appending(path: "DiscordPackage/Messages", directoryHint: .isDirectory)
        let channelDir = messagesRoot.appending(path: "c23456789012345678", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: channelDir, withIntermediateDirectories: true)

        let indexJSON = #"{"234567890123456789": "design-refs"}"#
        try Data(indexJSON.utf8).write(to: messagesRoot.appending(path: "index.json"))

        let channelJSON = """
            {
              "id": "234567890123456789",
              "type": "GUILD_TEXT",
              "name": "design-refs",
              "guild": { "id": "123456789012345678", "name": "Personal Vault" }
            }
            """
        try Data(channelJSON.utf8).write(to: channelDir.appending(path: "channel.json"))

        let signedAttachment = "https://cdn.discordapp.com/attachments/234567890123456789/999999999999999999/diagram.png?ex=7fffffff&is=60000000&hm=\(Self.sentinel)"
        let messagesJSON = """
            [
              {
                "ID": 345678901234567890,
                "Timestamp": "2026-10-15 14:30:00",
                "Contents": "https://swift.org/blog/?utm_source=discord",
                "Attachments": ""
              },
              {
                "ID": "345678901234567891",
                "Timestamp": "2026-10-15 14:35:00",
                "Contents": "Shader pipeline notes and ref: \(signedAttachment)",
                "Attachments": "\(signedAttachment)"
              },
              {
                "ID": "345678901234567892",
                "Timestamp": "2026-10-15 14:36:00",
                "Contents": "",
                "Attachments": ""
              }
            ]
            """
        try Data(messagesJSON.utf8).write(to: channelDir.appending(path: "messages.json"))

        let (detected, archive) = try ArchiveImporter.load(from: channelDir, defaultDate: fallbackDate)
        #expect(detected == .discordArchiveJSON)
        #expect(archive.sourceNotice == DiscordArchiveParser.dataPackageNotice)
        #expect(archive.suggestedFolderName == "#design-refs")
        #expect(archive.entries.count == 2)
        #expect(archive.leftOutCount == 1)

        // Dry-run preview against explicit target reaction (`love`).
        let coordinator = ArchiveImportCoordinator()
        let preview = try coordinator.run(archive, in: temporary.store, targetReactionID: love.id, dryRun: true)
        #expect(preview.importedCount == 2)
        #expect(preview.skippedDuplicateCount == 0)
        #expect(preview.leftOutCount == 1)
        #expect(try temporary.store.items().isEmpty)

        // Real import lands inside `love`, preserving full message text and zero signed tokens.
        let report = try coordinator.run(archive, in: temporary.store, targetReactionID: love.id)
        #expect(report.importedCount == 2)
        #expect(report.failedCount == 0)

        let items = try temporary.store.items()
        #expect(items.count == 2)
        #expect(items.allSatisfy { $0.reactionIdentifier == love.id })

        let linkItem = try #require(items.first {
            if case .link = $0.payload { return true }
            return false
        })
        if case .link(let destination) = linkItem.payload {
            #expect(destination.absoluteString == "https://swift.org/blog/?utm_source=discord")
        }
        #expect(linkItem.provenance.pageURL?.absoluteString == "https://discord.com/channels/123456789012345678/234567890123456789/345678901234567890")

        let textItem = try #require(items.first {
            if case .text = $0.payload { return true }
            return false
        })
        if case .text(let savedText) = textItem.payload {
            #expect(savedText.contains("Shader pipeline notes and ref:"))
            #expect(savedText.contains("[Attachment: diagram.png]"))
            #expect(!savedText.contains(Self.sentinel))
        }
        #expect(textItem.provenance.pageURL?.absoluteString == "https://discord.com/channels/123456789012345678/234567890123456789/345678901234567891")

        // Verify sentinel appears nowhere in stored files on disk.
        for item in items {
            let fileURL = temporary.store.rootDirectory.appending(path: item.id.rawValue)
            let bytes = try Data(contentsOf: fileURL)
            #expect(bytes.range(of: Data(Self.sentinel.utf8)) == nil)
        }

        // Move one item to another reaction folder, then re-import — both entries deduplicate.
        _ = try temporary.store.move(textItem, to: bookmark.id)
        let secondRun = try coordinator.run(archive, in: temporary.store, targetReactionID: love.id)
        #expect(secondRun.importedCount == 0)
        #expect(secondRun.skippedDuplicateCount == 2)
    }

    @Test func detachedMessagesJSONNeverFabricatesGuildPermalinkAndStillSavesText() throws {
        let temporary = try TemporaryStore()
        let detachedJSON = """
            [
              {
                "ID": "345678901234567899",
                "Timestamp": "2026-10-15 15:00:00",
                "Contents": "Standalone note with no sibling channel.json",
                "Attachments": ""
              },
              {
                "ID": "345678901234567899",
                "Timestamp": "2026-10-15 15:00:00",
                "Contents": "Duplicate message ID inside same file",
                "Attachments": ""
              }
            ]
            """
        let data = Data(detachedJSON.utf8)
        #expect(ArchiveImporter.detectFormat(fileName: "messages.json", data: data) == .discordArchiveJSON)
        let archive = try ArchiveImporter.parse(data, format: .discordArchiveJSON, defaultDate: fallbackDate)
        #expect(archive.entries.count == 2)
        #expect(archive.entries[0].url == nil)
        #expect(archive.entries[0].pageURL == nil)
        #expect(archive.entries[0].deduplicationKey == "discord-message:345678901234567899")

        let report = try ArchiveImportCoordinator().run(archive, in: temporary.store, targetReactionID: bookmark.id)
        #expect(report.importedCount == 1)
        #expect(report.skippedDuplicateCount == 1)
        let items = try temporary.store.items()
        #expect(items.count == 1)
        #expect(items[0].reactionIdentifier == bookmark.id)
        #expect(items[0].provenance.sourceURL == nil)
        #expect(items[0].provenance.pageURL == nil)
        if case .text(let savedText) = items[0].payload {
            #expect(savedText == "Standalone note with no sibling channel.json")
        } else {
            Issue.record("Expected .text payload for detached Discord message")
        }
    }

    @Test func parsesLegacyDataPackageCSVWithQuotedMultilineFieldsAndBOM() throws {
        let csv = "\u{FEFF}ID,Timestamp,Contents,Attachments\r\n"
            + "345678901234567801,2025-04-01 09:15:00,\"Line one with \"\"quotes\"\"\nLine two\",https://cdn.discordapp.com/attachments/234567890123456789/999999999999999991/shot.webp?ex=7fffffff&hm=\(Self.sentinel)\r\n"
            + "345678901234567802,2025-04-01 09:16:00,,\r\n"
        let data = Data(csv.utf8)
        #expect(ArchiveImporter.detectFormat(fileName: "messages.csv", data: data) == .discordArchiveJSON)

        let archive = try ArchiveImporter.parse(data, format: .discordArchiveJSON, defaultDate: fallbackDate)
        #expect(archive.entries.count == 1)
        #expect(archive.leftOutCount == 1)
        let text = try #require(archive.entries[0].text)
        #expect(text.contains("Line one with \"quotes\"\nLine two"))
        #expect(text.contains("[Attachment: shot.webp]"))
        #expect(!text.contains(Self.sentinel))
    }

    @Test func parsesDiscordChatExporterJSONWithAuthorEmbedsDMNormalizationAndCrossFormatDeduplication() throws {
        let temporary = try TemporaryStore()
        let exporterJSON = """
            {
              "guild": { "id": "0", "name": "Direct Messages" },
              "channel": { "id": "234567890123456789", "type": "DirectTextChat", "name": "alice" },
              "messages": [
                {
                  "id": "345678901234567895",
                  "type": "Default",
                  "timestamp": "2026-11-01T12:00:00.000+00:00",
                  "content": "Check this color palette",
                  "author": { "name": "alice_dev", "nickname": "Alice" },
                  "attachments": [
                    {
                      "fileName": "palette.png",
                      "url": "https://cdn.discordapp.com/attachments/234567890123456789/888888888888888888/palette.png?ex=7fffffff&hm=\(Self.sentinel)"
                    }
                  ],
                  "embeds": [
                    {
                      "title": "Coolors",
                      "url": "https://coolors.co/palettes",
                      "description": "Palette generator"
                    }
                  ]
                },
                {
                  "id": "345678901234567896",
                  "type": "ChannelPinnedMessage",
                  "timestamp": "2026-11-01T12:01:00.000+00:00",
                  "content": "",
                  "author": { "name": "alice_dev" },
                  "attachments": [],
                  "embeds": []
                }
              ]
            }
            """
        let data = Data(exporterJSON.utf8)
        #expect(ArchiveImporter.detectFormat(fileName: "alice.json", data: data) == .discordArchiveJSON)

        let archive = try ArchiveImporter.parse(data, format: .discordArchiveJSON, defaultDate: fallbackDate)
        #expect(archive.sourceNotice == DiscordArchiveParser.channelExportNotice)
        #expect(archive.suggestedFolderName == "#alice")
        #expect(archive.entries.count == 1)
        #expect(archive.leftOutCount == 1)
        #expect(archive.entries[0].url?.absoluteString == "https://discord.com/channels/@me/234567890123456789/345678901234567895")
        let text = try #require(archive.entries[0].text)
        #expect(text.contains("Alice: Check this color palette"))
        #expect(text.contains("Coolors — Palette generator — https://coolors.co/palettes"))
        #expect(text.contains("[Attachment: palette.png]"))
        #expect(!text.contains(Self.sentinel))

        let coordinator = ArchiveImportCoordinator()
        let first = try coordinator.run(archive, in: temporary.store, targetReactionID: love.id)
        #expect(first.importedCount == 1)

        // Re-importing the exact same DM message via a Data Package directory deduplicates cleanly.
        let dmDir = temporary.directory.appending(path: "c23456789012345678", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dmDir, withIntermediateDirectories: true)
        try Data(#"{"id":"234567890123456789","type":"DM"}"#.utf8).write(to: dmDir.appending(path: "channel.json"))
        try Data(#"[{"ID":"345678901234567895","Timestamp":"2026-11-01 12:00:00","Contents":"Check this color palette","Attachments":""}]"#.utf8)
            .write(to: dmDir.appending(path: "messages.json"))
        let (_, pkgArchive) = try ArchiveImporter.load(from: dmDir)
        let second = try coordinator.run(pkgArchive, in: temporary.store, targetReactionID: bookmark.id)
        #expect(second.importedCount == 0)
        #expect(second.skippedDuplicateCount == 1)
    }

    @Test func rejectsSymlinksInsideDiscordPackageDirectory() throws {
        let temporary = try TemporaryStore()
        let outside = temporary.directory.appending(path: "outside.json")
        try Data(#"[{"ID":"345678901234567895","Timestamp":"2026-11-01 12:00:00","Contents":"hi","Attachments":""}]"#.utf8)
            .write(to: outside)
        let channelDir = temporary.directory.appending(path: "c23456789012345678", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: channelDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: channelDir.appending(path: "messages.json"),
            withDestinationURL: outside
        )

        #expect(throws: (any Error).self) {
            try DiscordArchiveParser.load(from: channelDir)
        }
    }
}
