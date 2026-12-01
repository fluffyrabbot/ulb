// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct OutboundMetadataSanitizationTests {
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

    private static let minimalJPEG = Data([
        0xFF, 0xD8,
        0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
        0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, 0xD2, 0xCF, 0x20,
        0xFF, 0xD9,
    ])

    @Test func strippingULBRecordLosslesslyRemovesPNGAndJPEGProvenance() throws {
        let sentinel = "PRIVATE_DM_SENTINEL_42"
        let record = StoreCodec.Record(
            version: StoreCodec.recordVersion,
            captureDate: 1_800_000_000_000,
            provenance: Provenance(
                method: .browserExtension,
                sourceURL: URL(string: "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/secret.png"),
                title: sentinel,
                pageURL: URL(string: "https://discord.com/channels/@me/234567890123456789/345678901234567890")
            )
        )

        // PNG round-trip
        let embeddedPNG = ImageMetadata.embedding(record: record, into: Self.minimalPNG, typeIdentifier: "public.png")
        #expect(ImageMetadata.readRecord(from: embeddedPNG)?.provenance.title == sentinel)
        #expect(embeddedPNG.range(of: Data(sentinel.utf8)) != nil)

        let strippedPNG = ImageMetadata.strippingULBRecord(from: embeddedPNG)
        #expect(ImageMetadata.readRecord(from: strippedPNG) == nil)
        #expect(strippedPNG.range(of: Data(sentinel.utf8)) == nil)
        #expect(strippedPNG.range(of: Data("channels/@me".utf8)) == nil)
        #expect(strippedPNG == Self.minimalPNG)

        // JPEG round-trip
        let embeddedJPEG = ImageMetadata.embedding(record: record, into: Self.minimalJPEG, typeIdentifier: "public.jpeg")
        #expect(ImageMetadata.readRecord(from: embeddedJPEG)?.provenance.title == sentinel)
        #expect(embeddedJPEG.range(of: Data(sentinel.utf8)) != nil)

        let strippedJPEG = ImageMetadata.strippingULBRecord(from: embeddedJPEG)
        #expect(ImageMetadata.readRecord(from: strippedJPEG) == nil)
        #expect(strippedJPEG.range(of: Data(sentinel.utf8)) == nil)
        #expect(strippedJPEG.range(of: Data("channels/@me".utf8)) == nil)
        #expect(strippedJPEG == Self.minimalJPEG)
    }

    @Test func localPrefixReadsOnlyItsBoundAndRejectsSymlinkedParents() throws {
        let temporary = try TemporaryStore()
        let folder = temporary.store.rootDirectory
        let file = folder.appending(component: "prefix.txt")
        try Data("abcdef".utf8).write(to: file)

        #expect(try VerifiedPath.localPrefix(file, count: 3) == Data("abc".utf8))
        #expect(try VerifiedPath.localData(file, limit: 6) == Data("abcdef".utf8))
        #expect(throws: (any Error).self) { try VerifiedPath.localData(file, limit: 5) }
        #if !os(Windows)
        let alias = temporary.directory.appending(component: "alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        #expect(throws: (any Error).self) {
            try VerifiedPath.localPrefix(alias.appending(component: file.lastPathComponent), count: 3)
        }
        #endif
    }

    @Test func readLocalFileWithoutMaterializingEnforcesRegularFileAndByteCap() throws {
        let temporary = try TemporaryStore()
        let file = temporary.directory.appending(path: "sample.bin")
        let payload = Data(repeating: 0xAB, count: 2048)
        try payload.write(to: file)

        let read = try FileAvailability.readLocalFileWithoutMaterializing(file, maximumBytes: 4096)
        #expect(read == payload)

        #expect(throws: LocalFileReadError.fileTooLarge(maximumBytes: 1024)) {
            try FileAvailability.readLocalFileWithoutMaterializing(file, maximumBytes: 1024)
        }

        let symlink = temporary.directory.appending(path: "link.bin")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: file)
        #expect(throws: (any Error).self) {
            try FileAvailability.readLocalFileWithoutMaterializing(symlink, maximumBytes: 4096)
        }
    }
}
