// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import ImageIO
import LikeButtonCore
@testable import LikeButtonHost
@testable import LikeButtonMacOS
import Testing
import UniformTypeIdentifiers

@Suite struct DiscordEmojiArtworkTests {
    private static func makePNGData(width: Int, height: Int, color: NSColor = .systemIndigo) throws -> Data {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        color.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private static func makeTwoFrameGIFData(width: Int, height: Int) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 2, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let firstPNG = try makePNGData(width: width, height: height, color: .systemBlue)
        let secondPNG = try makePNGData(width: width, height: height, color: .systemRed)
        for frameData in [firstPNG, secondPNG] {
            let source = try #require(CGImageSourceCreateWithData(frameData as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            CGImageDestinationAddImage(destination, image, nil)
        }
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func fetchPNGDataRendersValidPNGAndAnimatedGIFFrameZero() async throws {
        let samplePNG = try Self.makePNGData(width: 96, height: 96)
        let pngOutput = try await DiscordEmojiArtwork.fetchPNGData(
            from: "https://cdn.discordapp.com/emojis/123456789012345678.png?size=64",
            fetch: { emoji in
                #expect(emoji.identifier == "123456789012345678")
                #expect(emoji.fileExtension == "png")
                return .downloaded(.image(samplePNG, typeIdentifier: UTType.png.identifier))
            }
        )
        let pngSource = try #require(CGImageSourceCreateWithData(pngOutput as CFData, nil))
        #expect(CGImageSourceGetType(pngSource) as String? == UTType.png.identifier)

        let sampleGIF = try Self.makeTwoFrameGIFData(width: 64, height: 64)
        let gifOutput = try await DiscordEmojiArtwork.fetchPNGData(
            from: "https://cdn.discordapp.com/emojis/234567890123456789.gif",
            fetch: { emoji in
                #expect(emoji.identifier == "234567890123456789")
                #expect(emoji.fileExtension == "gif")
                return .downloaded(.image(sampleGIF, typeIdentifier: UTType.gif.identifier))
            }
        )
        let gifSource = try #require(CGImageSourceCreateWithData(gifOutput as CFData, nil))
        #expect(CGImageSourceGetType(gifSource) as String? == UTType.png.identifier)
        #expect(CGImageSourceGetCount(gifSource) == 1)
    }

    @Test func fetchPNGDataRejectsNonEmojiURLOversizePayloadOversizeDimensionsAndHTTPError() async throws {
        await #expect(throws: DiscordEmojiArtworkError.invalidEmojiURL) {
            try await DiscordEmojiArtwork.fetchPNGData(
                from: "https://example.com/emojis/123456789012345678.png",
                fetch: { _ in .transportError }
            )
        }

        await #expect(throws: DiscordEmojiArtworkError.fileTooLarge) {
            try await DiscordEmojiArtwork.fetchPNGData(
                from: "https://cdn.discordapp.com/emojis/123456789012345678.png",
                fetch: { _ in .sizeExceeded }
            )
        }

        let oversizedPNG = try Self.makePNGData(width: ReactionArtwork.maximumPixelDimension + 1, height: 16)
        await #expect(throws: DiscordEmojiArtworkError.invalidImageOrDimensions) {
            try await DiscordEmojiArtwork.fetchPNGData(
                from: "https://cdn.discordapp.com/emojis/123456789012345678.png",
                fetch: { _ in .downloaded(.image(oversizedPNG, typeIdentifier: UTType.png.identifier)) }
            )
        }

        await #expect(throws: DiscordEmojiArtworkError.downloadFailed) {
            try await DiscordEmojiArtwork.fetchPNGData(
                from: "https://cdn.discordapp.com/emojis/123456789012345678.png",
                fetch: { _ in .httpError(404) }
            )
        }
    }

    @MainActor
    @Test func reactionPickerCopiesDiscordSummaryToPasteboard() throws {
        let temporary = try TemporaryStore()
        try temporary.store.prepareReactions()
        try temporary.store.addReaction(emoji: "🦊", title: "Foxes", icon: ReactionIcon(name: "paw", tint: .orange))
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let page = try #require(URL(string: "https://example.com/ulb/"))
        let picker = ReactionPicker(catalog: catalog, pageAddress: page)

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        #expect(picker.copyForDiscord(to: pasteboard))
        let copied = try #require(pasteboard.string(forType: .string))
        #expect(copied.contains("**Universal Like Button — Reaction Set**"))
        #expect(copied.contains("👍 Like"))
        #expect(copied.contains("+ 1 custom reaction"))
        #expect(copied.contains("Preview & import: https://example.com/ulb/#set=\(picker.buttonSet.code)"))
    }
}
