// SPDX-License-Identifier: MIT

import Foundation
import Testing
#if canImport(ImageIO)
import ImageIO
#endif
@testable import LikeButtonCore

@Suite struct ImageMetadataTests {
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

    // Valid minimal 1x1 JPEG with JFIF APP0 header.
    private static let minimalJPEG = Data([
        0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01,
        0x00, 0x01, 0x00, 0x00, 0xFF, 0xDB, 0x00, 0x43, 0x00, 0x03, 0x02, 0x02, 0x03, 0x02, 0x02, 0x03,
        0x03, 0x03, 0x03, 0x04, 0x03, 0x03, 0x04, 0x05, 0x08, 0x05, 0x05, 0x04, 0x04, 0x05, 0x0A, 0x07,
        0x07, 0x06, 0x08, 0x0C, 0x0A, 0x0C, 0x0C, 0x0B, 0x0A, 0x0B, 0x0B, 0x0D, 0x0E, 0x12, 0x10, 0x0D,
        0x0E, 0x11, 0x0E, 0x0B, 0x0B, 0x10, 0x16, 0x10, 0x11, 0x13, 0x14, 0x15, 0x15, 0x15, 0x0C, 0x0F,
        0x17, 0x18, 0x16, 0x14, 0x18, 0x12, 0x14, 0x15, 0x14, 0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01,
        0x00, 0x01, 0x01, 0x01, 0x11, 0x00, 0xFF, 0xC4, 0x00, 0x14, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x08, 0xFF, 0xC4, 0x00, 0x14,
        0x10, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, 0x7F, 0x00, 0xFF, 0xD9,
    ])

    @Test func pngAndJpegEmbedAndRecoverProvenanceAfterStrippingExtendedAttributes() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let app = SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome")
        let source = URL(string: "https://cdn.example.org/diagram.png")!
        let page = URL(string: "https://example.org/essay")!

        let pngItem = try temporary.store.save(
            Capture(
                content: .image(Self.minimalPNG, typeIdentifier: "public.png"),
                sourceURL: source,
                title: "Architecture Diagram",
                pageURL: page,
                pageTitle: "System Essay"
            ),
            reaction: like,
            method: .browserExtension,
            application: app,
            date: date
        )
        let jpegItem = try temporary.store.save(
            Capture(
                content: .image(Self.minimalJPEG, typeIdentifier: "public.jpeg"),
                sourceURL: URL(string: "https://cdn.example.org/photo.jpg")!,
                title: "Studio Photo",
                pageURL: page,
                pageTitle: "System Essay"
            ),
            reaction: like,
            method: .browserExtension,
            application: app,
            date: date.addingTimeInterval(60)
        )

        let pngURL = temporary.store.fileURL(of: pngItem)
        let jpegURL = temporary.store.fileURL(of: jpegItem)

        // Embedded images stay valid PNG / JPEG containers decodable by system codecs.
        let pngData = try Data(contentsOf: pngURL)
        let jpegData = try Data(contentsOf: jpegURL)
        #expect(ImageFormat.typeIdentifier(ofFileStartingWith: pngData) == "public.png")
        #expect(ImageFormat.typeIdentifier(ofFileStartingWith: jpegData) == "public.jpeg")
        #if canImport(ImageIO)
        let pngSource = try #require(CGImageSourceCreateWithData(pngData as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(pngSource, 0, nil) != nil)
        let jpegSource = try #require(CGImageSourceCreateWithData(jpegData as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(jpegSource, 0, nil) != nil)
        #endif

        // Simulate Dropbox / Google Drive / OneDrive stripping all extended attributes by copying raw bytes to a fresh store.
        let migrated = try TemporaryStore()
        let migratedLikeFolder = migrated.store.folder(of: like)
        try FileManager.default.createDirectory(at: migratedLikeFolder, withIntermediateDirectories: true)
        try pngData.write(to: migratedLikeFolder.appending(path: pngURL.lastPathComponent))
        try jpegData.write(to: migratedLikeFolder.appending(path: jpegURL.lastPathComponent))

        let recovered = migrated.store.snapshot(preparing: false).items
        #expect(recovered.count == 2)
        let recoveredPNG = try #require(recovered.first { $0.id.rawValue.hasSuffix(".png") })
        let recoveredJPEG = try #require(recovered.first { $0.id.rawValue.hasSuffix(".jpeg") })

        #expect(recoveredPNG.provenance == pngItem.provenance)
        #expect(recoveredPNG.captureDate == pngItem.captureDate)
        #expect(recoveredJPEG.provenance == jpegItem.provenance)
        #expect(recoveredJPEG.captureDate == jpegItem.captureDate)
    }

    @Test func externalReactionImageDeduplicatesEvenAfterExtendedAttributesAreStripped() throws {
        let temporary = try TemporaryStore()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let subject = ExternalReaction.Subject(address: URL(string: "https://x.com/nasa/status/884422")!, key: "884422")
        let saved = try temporary.store.record(
            .likeOnX,
            givenTo: subject,
            title: "NASA Photo",
            copies: [.image(Self.minimalPNG, typeIdentifier: "public.png", address: URL(string: "https://pbs.twimg.com/media/abc.png")!)],
            date: date
        )
        let savedURL = try #require(saved.first.map { temporary.store.fileURL(of: $0) })
        let rawBytes = try Data(contentsOf: savedURL)

        // Move raw bytes (without xattrs) into a fresh store with the same external reaction folder.
        let migrated = try TemporaryStore()
        let externalFolder = try migrated.store.ensureReactionFolder(holding: .likeOnX)
        try rawBytes.write(to: migrated.store.folder(of: externalFolder).appending(path: savedURL.lastPathComponent))

        #expect(migrated.store.isOnRecord(subject, of: .likeOnX))
        #expect(try migrated.store.withdraw(.likeOnX, from: subject) == 1)
        #expect(!migrated.store.isOnRecord(subject, of: .likeOnX))
    }

    @Test func reEmbeddingIsIdempotentAndCorruptCRCOrTruncatedBytesFailClosed() throws {
        let record1 = StoreCodec.Record(
            version: StoreCodec.recordVersion,
            captureDate: 1_800_000_000_000,
            provenance: Provenance(method: .drop, title: "First")
        )
        let record2 = StoreCodec.Record(
            version: StoreCodec.recordVersion,
            captureDate: 1_800_000_060_000,
            provenance: Provenance(method: .drop, title: "Second")
        )

        let pngOnce = ImageMetadata.embedding(record: record1, into: Self.minimalPNG, typeIdentifier: "public.png")
        let pngTwice = ImageMetadata.embedding(record: record2, into: pngOnce, typeIdentifier: "public.png")
        #expect(ImageMetadata.readRecord(from: pngTwice) == record2)
        // Replacing did not duplicate chunks.
        #expect(pngTwice.count <= pngOnce.count + 8)

        let jpegOnce = ImageMetadata.embedding(record: record1, into: Self.minimalJPEG, typeIdentifier: "public.jpeg")
        let jpegTwice = ImageMetadata.embedding(record: record2, into: jpegOnce, typeIdentifier: "public.jpeg")
        #expect(ImageMetadata.readRecord(from: jpegTwice) == record2)
        #expect(jpegTwice.count <= jpegOnce.count + 8)

        // Flip a byte inside the PNG iTXt payload -> CRC-32 mismatch must reject cleanly.
        var corruptedPNG = pngOnce
        corruptedPNG[50] ^= 0xFF
        #expect(ImageMetadata.readRecord(from: corruptedPNG) == nil)

        // Synthetic stub headers are left completely untouched.
        let stub = Data([0x89, 0x50, 0x4E, 0x47])
        #expect(ImageMetadata.embedding(record: record1, into: stub, typeIdentifier: "public.png") == stub)
        #expect(ImageMetadata.readRecord(from: stub) == nil)
    }
}
