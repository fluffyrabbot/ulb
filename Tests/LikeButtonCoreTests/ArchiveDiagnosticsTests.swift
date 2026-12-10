// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
// Swift's module of the C library leaves out the calls on extended attributes.
import CLinuxFileSystem
#endif

@Suite struct ArchiveDiagnosticsTests {
    #if !os(Windows)
    private static func removeExtendedAttribute(_ name: String, from url: URL) throws {
        let platformName = ExtendedAttribute.platformName(name)
        #if canImport(Darwin)
        let status = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return removexattr(path, platformName, XATTR_NOFOLLOW)
        }
        #expect(status == 0)
        #elseif canImport(Glibc)
        let status = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return lremovexattr(path, platformName)
        }
        #expect(status == 0)
        #endif
    }
    #endif
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// Minimal valid 1x1 PNG file (8-byte signature + IHDR + IDAT + IEND).
    private static func minimalPNGData(extraTag: UInt8 = 0) -> Data {
        // Valid 1x1 transparent PNG with a tiny deterministic trailing ancillary tEXt chunk if extraTag != 0
        // so tests can create distinct or identical real PNG images without AppKit.
        let baseBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
        var data = Data(base64Encoded: baseBase64)!
        if extraTag != 0 {
            // Insert a valid padding payload before IEND by repeating data deterministically?
            // Simpler: embed an ImageMetadata-unrelated byte inside a valid PNG tEXt chunk or keep 1x1 PNG.
            // Here we only need distinct sizes/bytes by writing a valid PNG comment chunk before IEND (last 12 bytes).
            let iend = data.suffix(12)
            let prefix = data.dropLast(12)
            let payload = Data("tag\0\(extraTag)".utf8)
            var chunk = Data()
            var lengthBE = UInt32(payload.count).bigEndian
            withUnsafeBytes(of: &lengthBE) { chunk.append(contentsOf: $0) }
            let typeBytes = Data("tEXt".utf8)
            chunk.append(typeBytes)
            chunk.append(payload)
            let crc = Self.crc32(typeBytes + payload)
            var crcBE = crc.bigEndian
            withUnsafeBytes(of: &crcBE) { chunk.append(contentsOf: $0) }
            data = Data(prefix) + chunk + Data(iend)
        }
        return data
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            var c = (crc ^ UInt32(byte)) & 0xFF
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            crc = c ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    @Test func storageHygieneReportComputesBreakdownsDatalessAndAPFSReclaimablePreview() throws {
        let temporary = try TemporaryStore()
        // Use a realistic 8 KB payload so file size > 0 and APFS cloning is unmistakable.
        let duplicatedBytes = Data(repeating: 0x42, count: 8192)
        let firstFile = temporary.directory.appending(path: "asset-a.bin")
        let secondFile = temporary.directory.appending(path: "asset-b.bin")
        try duplicatedBytes.write(to: firstFile)
        try duplicatedBytes.write(to: secondFile)

        _ = try temporary.store.save(
            Capture(content: .file(firstFile), title: "Asset Copy One", pageURL: URL(string: "https://cdn.example.com/a")),
            reaction: like, method: .drop, date: start
        )
        _ = try temporary.store.save(
            Capture(content: .file(secondFile), title: "Asset Copy Two", pageURL: URL(string: "https://cdn.example.com/b")),
            reaction: love, method: .drop, date: start.addingTimeInterval(10)
        )
        let evicted = try temporary.store.save(
            Capture(content: .text("Cloud text"), title: "Cloud Note"),
            reaction: like, method: .clipboard, date: start.addingTimeInterval(20)
        )

        let rawSnapshot = temporary.store.snapshot()
        let snapshotWithDataless = StoreSnapshot(
            reactions: rawSnapshot.reactions,
            groups: rawSnapshot.groups,
            items: rawSnapshot.items,
            fileSizes: rawSnapshot.fileSizes,
            modificationDates: rawSnapshot.modificationDates,
            datalessItems: [evicted.id]
        )

        let reportBefore = temporary.store.storageHygieneReport(snapshot: snapshotWithDataless)
        #expect(reportBefore.totalItems == 3)
        #expect(reportBefore.localItemCount == 2)
        #expect(reportBefore.datalessItemCount == 1)
        #expect(reportBefore.datalessItemIDs == [evicted.id])
        #expect(reportBefore.duplicateGroupCount == 1)
        #expect(reportBefore.reclaimableDuplicateFileCount == 1)
        #expect(reportBefore.reclaimableDuplicateBytes == 8192)
        #expect(reportBefore.byReaction.count == 2)
        #expect(reportBefore.bySite.first?.label == "cdn.example.com")

        // After APFS storage sharing, reclaimable bytes drop to 0 and alreadyShared count increments.
        let shareReport = try temporary.store.shareStorageOfDuplicates()
        if shareReport.isSupported {
            #expect(shareReport.sharedFileCount == 1)
            // Only APFS says which files share their storage; on Btrfs and XFS the report
            // still counts every duplicate as reclaimable.
            #if canImport(Darwin)
            let reportAfter = temporary.store.storageHygieneReport(snapshot: snapshotWithDataless)
            #expect(reportAfter.reclaimableDuplicateFileCount == 0)
            #expect(reportAfter.reclaimableDuplicateBytes == 0)
            #expect(reportAfter.alreadySharedDuplicateFileCount == 1)
            #endif
        }
    }

    // Windows keeps the record in a stream of the file, which this test has no call to
    // remove, and the repair of an embedded record is not made there.
    #if !os(Windows)
    @Test func imageProvenanceAuditAndRepairFixesMissingXattrMissingChunkAndSkipsDataless() throws {
        let temporary = try TemporaryStore()
        let healthy = try temporary.store.save(
            Capture(
                content: .image(Self.minimalPNGData(extraTag: 1), typeIdentifier: "public.png"),
                sourceURL: URL(string: "https://example.com/healthy.png"),
                title: "Healthy Image"
            ),
            reaction: like, method: .browserExtension, date: start
        )
        let missingXattr = try temporary.store.save(
            Capture(
                content: .image(Self.minimalPNGData(extraTag: 2), typeIdentifier: "public.png"),
                sourceURL: URL(string: "https://example.com/xattr.png"),
                title: "Stripped Xattr Image"
            ),
            reaction: like, method: .browserExtension, date: start.addingTimeInterval(10)
        )
        let missingChunk = try temporary.store.save(
            Capture(
                content: .image(Self.minimalPNGData(extraTag: 3), typeIdentifier: "public.png"),
                sourceURL: URL(string: "https://example.com/chunk.png"),
                title: "Stripped Chunk Image"
            ),
            reaction: like, method: .browserExtension, date: start.addingTimeInterval(20)
        )
        let evicted = try temporary.store.save(
            Capture(
                content: .image(Self.minimalPNGData(extraTag: 4), typeIdentifier: "public.png"),
                sourceURL: URL(string: "https://example.com/evicted.png"),
                title: "Evicted Image"
            ),
            reaction: like, method: .browserExtension, date: start.addingTimeInterval(30)
        )

        // 1. Strip extended attribute from `missingXattr` (simulating Dropbox/Git copy).
        let missingXattrURL = temporary.store.fileURL(of: missingXattr)
        try Self.removeExtendedAttribute(StoreCodec.recordAttributeName, from: missingXattrURL)
        #expect(StoreCodec.readRecord(of: missingXattrURL) == nil)
        #expect(ImageMetadata.readRecord(of: missingXattrURL) != nil)

        // 2. Strip embedded iTXt chunk from `missingChunk` while preserving xattr and a known mtime.
        let missingChunkURL = temporary.store.fileURL(of: missingChunk)
        let originalChunkRecord = try #require(StoreCodec.readRecord(of: missingChunkURL))
        let strippedBytes = ImageMetadata.strippingULBRecord(from: try Data(contentsOf: missingChunkURL))
        try strippedBytes.write(to: missingChunkURL, options: Data.WritingOptions.atomic)
        try StoreCodec.writeMetadata(record: originalChunkRecord, on: missingChunkURL, allowLackOfRoom: false)
        let knownModDate = Date(timeIntervalSince1970: 1_750_000_000)
        try FileManager.default.setAttributes([.modificationDate: knownModDate], ofItemAtPath: missingChunkURL.nativePath)
        #expect(StoreCodec.readRecord(of: missingChunkURL) != nil)
        #expect(ImageMetadata.readRecord(of: missingChunkURL) == nil)

        // 3. Also strip xattr on `evicted` so we prove dataless files are strictly skipped during audit & repair!
        let evictedURL = temporary.store.fileURL(of: evicted)
        try Self.removeExtendedAttribute(StoreCodec.recordAttributeName, from: evictedURL)

        let datalessStore = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            isFileDataless: { $0.standardizedFileURL == evictedURL.standardizedFileURL }
        )
        let rawSnap = datalessStore.snapshot(preparing: false)
        let snapshot = StoreSnapshot(
            reactions: rawSnap.reactions,
            groups: rawSnap.groups,
            items: rawSnap.items,
            fileSizes: rawSnap.fileSizes,
            modificationDates: rawSnap.modificationDates,
            datalessItems: [evicted.id]
        )

        let auditBefore = datalessStore.auditImageProvenance(snapshot: snapshot)
        #expect(auditBefore.scannedImageCount == 3)
        #expect(auditBefore.healthyImageCount == 1)
        #expect(auditBefore.skippedDatalessCount == 1)
        #expect(auditBefore.issues.count == 2)
        let missingXattrIssue = auditBefore.issues.first { $0.itemID == missingXattr.id }
        let missingChunkIssue = auditBefore.issues.first { $0.itemID == missingChunk.id }
        #expect(missingXattrIssue?.kind == .missingExtendedAttribute)
        #expect(missingChunkIssue?.kind == .missingEmbeddedChunk)

        let repairReport = try datalessStore.repairImageProvenance(for: [missingXattr.id, missingChunk.id, evicted.id, healthy.id])
        #expect(repairReport.repairedCount == 2)
        #expect(repairReport.skippedCount == 2)
        #expect(repairReport.failedCount == 0)

        // Both repaired files now have matching xattr + embedded chunk, and mtime was preserved on missingChunk!
        #expect(StoreCodec.readRecord(of: missingXattrURL) == ImageMetadata.readRecord(of: missingXattrURL))
        #expect(StoreCodec.readRecord(of: missingChunkURL) == originalChunkRecord)
        #expect(ImageMetadata.readRecord(of: missingChunkURL) == originalChunkRecord)
        let preservedModDate = (try FileManager.default.attributesOfItem(atPath: missingChunkURL.nativePath)[.modificationDate] as? Date)
        #expect(abs((preservedModDate?.timeIntervalSince1970 ?? 0) - knownModDate.timeIntervalSince1970) < 2)
        // Evicted image was untouched!
        #expect(StoreCodec.readRecord(of: evictedURL) == nil)

        let auditAfter = datalessStore.auditImageProvenance(snapshot: snapshot)
        #expect(auditAfter.issues.isEmpty)
        #expect(auditAfter.healthyImageCount == 3)
        #expect(auditAfter.skippedDatalessCount == 1)
    }
    #endif
}
