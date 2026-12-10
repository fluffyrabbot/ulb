// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonHost
@testable import LikeButtonMacOS
import LikeButtonShare

@MainActor
@Suite struct DiscordDesktopRescueTests {
    private static let sentinel = "SENTINEL_DESKTOP_HMAC_SECRET_555"
    private static let pngBytes = Data([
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
    private let reactions = Reaction.standard

    @Test func captureControllerRescuesSignedDiscordImageAndVideoLinksAndStripsSentinel() async throws {
        let temporary = try TemporaryStore()
        let discordApp = SourceApplication(identifier: "com.hnc.Discord", name: "Discord")
        let videoTempDir = temporary.directory.appending(path: "downloaded-video", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: videoTempDir, withIntermediateDirectories: true)
        let videoFile = videoTempDir.appending(path: "video.mp4")
        try Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x6D, 0x70, 0x34, 0x32]).write(to: videoFile)

        let png = Self.pngBytes
        let downloader = MediaDownloader(download: { request in
            if request.media == .video {
                return .downloaded(.video(file: videoFile))
            }
            return .downloaded(.image(png, typeIdentifier: "public.png"))
        })
        let controller = CaptureController(store: temporary.store, downloader: downloader)

        // 1. Copy Media Link (image on media.discordapp.net)
        let imageLink = "https://media.discordapp.net/attachments/123456789012345678/234567890123456789/concept.png?ex=7fffffff&is=60000000&hm=\(Self.sentinel)&width=800&format=webp"
        let imagePasteboard = temporaryPasteboard([(.string, Data(imageLink.utf8))])
        defer { imagePasteboard.releaseGlobally() }

        let imageSaved = await controller.save(
            contentsOf: imagePasteboard,
            reaction: reactions[1],
            method: .clipboard,
            application: discordApp
        ).value
        #expect(imageSaved.count == 1)
        let imageItem = try #require(imageSaved.first)
        if case .image = imageItem.payload {
            // Expected local image copy
        } else {
            Issue.record("Expected rescued local .image, got \(imageItem.payload)")
        }
        #expect(imageItem.provenance.sourceURL?.absoluteString == "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/concept.png")
        #expect(imageItem.provenance.application == discordApp)
        let rawImageBytes = try Data(contentsOf: temporary.store.rootDirectory.appending(path: imageItem.id.rawValue))
        #expect(rawImageBytes.range(of: Data(Self.sentinel.utf8)) == nil)

        // 2. Copy Media Link (video on cdn.discordapp.com) — also verifies temp directory cleanup.
        let videoLink = "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456790/demo.mp4?ex=7fffffff&is=60000000&hm=\(Self.sentinel)"
        let videoPasteboard = temporaryPasteboard([(.string, Data(videoLink.utf8))])
        defer { videoPasteboard.releaseGlobally() }

        let videoSaved = await controller.save(
            contentsOf: videoPasteboard,
            reaction: reactions[1],
            method: .drop,
            application: discordApp
        ).value
        #expect(videoSaved.count == 1)
        if case .file(let name) = videoSaved[0].payload {
            #expect(name.hasSuffix(".mp4"))
        } else {
            Issue.record("Expected rescued local .file(.mp4), got \(videoSaved[0].payload)")
        }
        #expect(!FileManager.default.fileExists(atPath: videoTempDir.path(percentEncoded: false)))
    }

    @Test func expiredBareDiscordAttachmentFailsLoudWithoutWritingSignedWebloc() async throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(
            store: temporary.store,
            downloader: MediaDownloader(download: { _ in .expired })
        )
        var failures: [SaveFailure] = []
        controller.saveDidFail = { failures.append($0) }

        let expiredLink = "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/expired.png?ex=60000000&is=5ffff000&hm=\(Self.sentinel)"
        let pasteboard = temporaryPasteboard([(.string, Data(expiredLink.utf8))])
        defer { pasteboard.releaseGlobally() }

        let saved = await controller.save(
            contentsOf: pasteboard,
            reaction: reactions[0],
            method: .clipboard,
            application: nil
        ).value

        #expect(saved.isEmpty)
        #expect(try temporary.store.items().isEmpty)
        #expect(failures.count == 1)
        #expect(failures[0].error as? DiscordMediaPreparationError == .expiredAttachment)
    }

    @Test func synchronousImageDropStripsCompanionSignedDiscordProvenanceURL() async throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store, downloader: MediaDownloader(download: { _ in .transportError }))
        let signedCompanion = "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/dragged.png?ex=7fffffff&is=60000000&hm=\(Self.sentinel)"
        let pasteboard = temporaryPasteboard([
            (.png, Self.pngBytes),
            (.URL, Data(signedCompanion.utf8)),
        ])
        defer { pasteboard.releaseGlobally() }

        let saved = await controller.save(
            contentsOf: pasteboard,
            reaction: reactions[0],
            method: .drop,
            application: nil
        ).value

        #expect(saved.count == 1)
        let item = try #require(saved.first)
        #expect(item.provenance.sourceURL?.absoluteString == "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/dragged.png")
        let rawBytes = try Data(contentsOf: temporary.store.rootDirectory.appending(path: item.id.rawValue))
        #expect(rawBytes.range(of: Data(Self.sentinel.utf8)) == nil)
    }

    @Test func shareBatchPreservesDiscordMessageProseAndRescuesSignedAttachmentLinks() async throws {
        let temporary = try TemporaryStore()
        let permalink = URL(string: "https://ptb.discord.com/channels/123456789012345678/234567890123456789/345678901234567890")!

        // 1. Discord message permalink + prose preserves full text instead of truncating into a .webloc.
        let prosePayload = SharePayload(
            urls: [permalink],
            text: "Full architecture explanation from #engineering.\nSecond line preserved verbatim."
        )
        let proseBatch = StagedShareBatch(payloads: [prosePayload])
        #expect(!proseBatch.requiresAsyncResolution)
        let proseOutcome = proseBatch.saveSynchronously(to: reactions[0], in: temporary.store)
        #expect(proseOutcome.failedCount == 0)
        let proseItem = try #require(proseOutcome.savedItems.first)
        if case .text(let body) = proseItem.payload {
            #expect(body == "Full architecture explanation from #engineering.\nSecond line preserved verbatim.")
        } else {
            Issue.record("Expected .text payload for Discord message prose, got \(proseItem.payload)")
        }
        #expect(proseItem.provenance.pageURL?.absoluteString == "https://discord.com/channels/123456789012345678/234567890123456789/345678901234567890")
        #expect(proseItem.provenance.application == nil)

        // 2. Bare signed Discord attachment URL triggers async resolution and saves rescued local image bytes.
        let signedAttachmentURL = URL(
            string: "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/shared.png?ex=7fffffff&is=60000000&hm=\(Self.sentinel)"
        )!
        let attachmentPayload = SharePayload(urls: [signedAttachmentURL])
        let attachmentBatch = StagedShareBatch(payloads: [attachmentPayload])
        #expect(attachmentBatch.requiresAsyncResolution)
        let png = Self.pngBytes
        let unsavedOutcome = attachmentBatch.saveSynchronously(to: reactions[1], in: temporary.store)
        #expect(unsavedOutcome.savedItems.isEmpty)
        #expect(unsavedOutcome.firstError as? DiscordMediaPreparationError == .downloadFailed)
        let rescuedOutcome = await attachmentBatch.save(
            to: reactions[1],
            in: temporary.store,
            downloader: MediaDownloader(download: { _ in .downloaded(.image(png, typeIdentifier: "public.png")) })
        )
        #expect(rescuedOutcome.failedCount == 0)
        let rescuedItem = try #require(rescuedOutcome.savedItems.first)
        if case .image = rescuedItem.payload {
            // Expected local image
        } else {
            Issue.record("Expected rescued .image from a share batch, got \(rescuedItem.payload)")
        }
        #expect(rescuedItem.provenance.sourceURL?.absoluteString == "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/shared.png")
        let rawBytes = try Data(contentsOf: temporary.store.rootDirectory.appending(path: rescuedItem.id.rawValue))
        #expect(rawBytes.range(of: Data(Self.sentinel.utf8)) == nil)
    }

    @Test func inFlightDiscordRescueCommitsToGestureSnapshottedStoreAfterStoreSwitch() async throws {
        let first = try TemporaryStore()
        let second = try TemporaryStore()
        let png = Self.pngBytes

        let controller = CaptureController(
            store: first.store,
            downloader: MediaDownloader(download: { _ in
                try? await Task.sleep(for: .milliseconds(40))
                return .downloaded(.image(png, typeIdentifier: "public.png"))
            })
        )
        let signedLink = "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/inflight.png?ex=7fffffff&is=60000000&hm=\(Self.sentinel)"
        let pasteboard = temporaryPasteboard([(.string, Data(signedLink.utf8))])
        defer { pasteboard.releaseGlobally() }

        let task = controller.save(contentsOf: pasteboard, reaction: reactions[0], method: .drop, application: nil)
        controller.setStore(second.store)
        let saved = await task.value

        #expect(saved.count == 1)
        #expect(try first.store.items().count == 1)
        #expect(try second.store.items().isEmpty)
    }
}
