// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct SharePayloadNormalizerTests {
    private static let minimalPNG = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
    ])

    @Test func resolvesCompoundShareWithBoilerplatePreviewImageAndProductSnapshot() async throws {
        let product = ProductSnapshot(
            price: " $189.00\n",
            currency: "usd",
            brand: "Grovemade",
            merchant: "Etsy"
        )
        let payload = SharePayload(
            text: "Check out this item on Etsy! Walnut Standing Desk Shelf https://etsy.me/3abc123?utm_source=ios_share",
            image: Representation(typeIdentifier: "public.png", data: Self.minimalPNG),
            product: product
        )

        let rawNormalized = await SharePayloadNormalizer.normalize(payload) { shortlink in
            guard shortlink.host == "etsy.me" else { return nil }
            return URL(string: "https://www.etsy.com/listing/987654321/walnut-standing-desk?click_key=track")
        }
        let normalized = try #require(rawNormalized)

        #expect(normalized.wasShortlinkResolved)
        #expect(normalized.resolvedURL?.absoluteString == "https://www.etsy.com/listing/987654321")
        #expect(normalized.capture.title == "Walnut Standing Desk Shelf")
        #expect(normalized.capture.pageURL?.absoluteString == "https://www.etsy.com/listing/987654321")
        #expect(normalized.capture.product == ProductSnapshot(
            price: "$189.00",
            currency: "USD",
            brand: "Grovemade",
            merchant: "Etsy"
        ))
        if case .image(let data, let typeIdentifier) = normalized.capture.content {
            #expect(data == Self.minimalPNG)
            #expect(typeIdentifier == "public.png")
        } else {
            Issue.record("Expected preview image capture to retain pageURL and product metadata")
        }
    }

    @Test func fallsBackToCanonicalInitialURLWhenShortlinkResolutionFailsOrIsUnsafe() async throws {
        let amazonURL = try #require(URL(string: "https://a.co/d/example123"))
        let payload = SharePayload(urls: [amazonURL], title: "Desk Lamp")

        let rawUnresolved = await SharePayloadNormalizer.normalize(payload) { _ in nil }
        let unresolved = try #require(rawUnresolved)
        #expect(!unresolved.wasShortlinkResolved)
        #expect(unresolved.resolvedURL == amazonURL)
        #expect(unresolved.capture.content == .link(amazonURL))

        // Reject resolved URLs carrying userinfo credentials and keep original shortlink.
        let rawUnsafe = await SharePayloadNormalizer.normalize(payload) { _ in
            URL(string: "https://user:secret@www.amazon.com/dp/B09XS7JWHH")
        }
        let unsafeResolved = try #require(rawUnsafe)
        #expect(!unsafeResolved.wasShortlinkResolved)
        #expect(unsafeResolved.resolvedURL == amazonURL)

        // Synchronous normalization canonicalizes direct Amazon/Shopify URLs without network.
        let directPayload = SharePayload(
            text: "I found this on Amazon: Headphones https://www.amazon.com/gp/aw/d/b09xs7jwhh/?tag=aff"
        )
        let direct = try #require(SharePayloadNormalizer.normalize(directPayload))
        let expectedAmazon = try #require(URL(string: "https://www.amazon.com/dp/B09XS7JWHH"))
        #expect(direct.resolvedURL == expectedAmazon)
        #expect(direct.capture.content == .link(expectedAmazon))
        #expect(direct.capture.title == "Headphones")
    }

    @Test func respectsFileThenImageThenLinkThenTextFallbackPrecedence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "ulb-share-normalizer-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempFile = tempDir.appending(path: "spec.txt")
        try Data("hello".utf8).write(to: tempFile)

        // File takes precedence over preview image and URL.
        let shopifyDirty = try #require(URL(string: "https://shop.example/collections/bags/products/tote?utm_medium=app"))
        let withFile = try #require(SharePayloadNormalizer.normalize(SharePayload(
            urls: [shopifyDirty],
            title: "Canvas Tote",
            image: Representation(typeIdentifier: "public.png", data: Self.minimalPNG),
            fileURL: tempFile
        )))
        if case .file(let storedFile) = withFile.capture.content {
            #expect(storedFile.lastPathComponent == "spec.txt")
            #expect(withFile.capture.sourceURL?.absoluteString == "https://shop.example/products/tote")
        } else {
            Issue.record("Expected file capture precedence")
        }

        // Non-image / empty data drops down to canonical link.
        let etsyDirty = try #require(URL(string: "https://www.etsy.com/listing/555444333/vase?fbclid=1"))
        let expectedEtsy = try #require(URL(string: "https://www.etsy.com/listing/555444333"))
        let invalidImageWithLink = try #require(SharePayloadNormalizer.normalize(SharePayload(
            urls: [etsyDirty],
            image: Representation(typeIdentifier: "public.png", data: Data())
        )))
        #expect(invalidImageWithLink.capture.content == .link(expectedEtsy))

        // Text-only share preserves product snapshot and title.
        let textOnly = try #require(SharePayloadNormalizer.normalize(SharePayload(
            text: "Gift idea: linen apron in olive",
            title: "Apron note",
            product: ProductSnapshot(price: "$48", merchant: "Hedley")
        )))
        #expect(textOnly.capture.content == .text("Gift idea: linen apron in olive"))
        #expect(textOnly.capture.product?.merchant == "Hedley")

        // Empty payload produces nil.
        #expect(SharePayloadNormalizer.normalize(SharePayload(text: "   \n  ")) == nil)
    }
}
