// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

/// M2c Core tests:
/// - `PortableCompanion`: joint 255-byte filename budgeting, round-trip read/write,
///   explicit conflict detection against xattr/embedded records, provenance restoration
///   when xattrs are absent, unique hiding vs orphaned visibility
/// - `ArchiveManifest` & `ArchiveVerifier`: streaming raw-SHA-256 vs logical `ContentDigest`,
///   original acquisition SHA-256, package member hashing, host-path independence (relocated copy),
///   cloud-eviction safety, and all 4 explicit verification statuses (`verified`/`changed`/`incomplete`/`invalid`)
@Suite struct ArchivalM2cCoreTests {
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

    @Test func portableCompanionBudgets255BytesDetectsConflictsAndRestoresStrippedMetadata() throws {
        // 1. Joint 255-byte filename budgeting with multi-byte Unicode stem.
        let longStem = String(repeating: "アーカイブ🎨", count: 40)
        let budgeted = PortableCompanion.budgetedFileName(stem: longStem, suffix: " (2)", fileExtension: "png")
        let companionName = PortableCompanion.companionFileName(for: budgeted)
        #expect(budgeted.hasSuffix(" (2).png"))
        #expect(budgeted.utf8.count <= PortableFileName.maximumFileNameUTF8Bytes - PortableCompanion.fileSuffix.utf8.count)
        #expect(companionName.utf8.count <= PortableFileName.maximumFileNameUTF8Bytes)

        // 2. Round-trip write/read + explicit conflict detection.
        let temporary = try TemporaryStore()
        let like = try #require(temporary.store.reactions().first)
        let folder = temporary.store.folder(of: like)
        let noteURL = folder.appending(path: "restored.txt")
        try Data("Migrated from exFAT without xattrs".utf8).write(to: noteURL)

        let captureDate = Date(timeIntervalSince1970: 1_750_000_000)
        let itemUUID = UUID()
        let captureID = UUID()
        let memberID = UUID()
        let provenance = Provenance(
            method: .browserExtension,
            sourceURL: URL(string: "https://example.com/post/42")!,
            title: "Companion Restored Title"
        )
        let companion = PortableCompanion(
            captureID: captureID,
            memberID: memberID,
            itemUUID: itemUUID,
            captureDateMs: captureDate.unixMilliseconds,
            provenance: provenance,
            mediaKind: "text",
            failedMembers: [.init(mediaKind: "video", disposition: .permanent, omittedCount: 1)],
            associatedFileName: "restored.txt",
            rawSHA256: ContentDigest(of: Data("Migrated from exFAT without xattrs".utf8)).description,
            originalAcquisitionSHA256: String(repeating: "a", count: 64)
        )
        let compURL = try PortableCompanion.write(companion, alongside: noteURL)
        let readBack = try #require(PortableCompanion.read(from: compURL))
        #expect(readBack == companion)

        // Orphaned .ulb.json without a matching sibling must remain visible.
        let orphanURL = folder.appending(path: "ghost.png.ulb.json")
        let orphan = PortableCompanion(
            captureDateMs: captureDate.unixMilliseconds,
            provenance: provenance,
            associatedFileName: "ghost.png"
        )
        try JSONEncoder().encode(orphan).write(to: orphanURL)

        // Snapshot restores provenance/date from companion, hides matched restored.txt.ulb.json, keeps orphan visible.
        let snapshot = temporary.store.snapshot()
        let names = Set(snapshot.items.compactMap { ItemLocator(itemID: $0.id)?.fileName })
        #expect(names.contains("restored.txt"))
        #expect(!names.contains("restored.txt.ulb.json"))
        #expect(names.contains("ghost.png.ulb.json"))
        let restoredItem = try #require(snapshot.items.first { $0.id.rawValue.hasSuffix("/restored.txt") })
        #expect(restoredItem.provenance.title == "Companion Restored Title")
        #expect(restoredItem.provenance.sourceURL == URL(string: "https://example.com/post/42"))
        #expect(restoredItem.captureDate.unixMilliseconds == captureDate.unixMilliseconds)

        // Explicit conflict detection between StoreCodec.Record and PortableCompanion.
        let matchingRecord = StoreCodec.Record(
            version: StoreCodec.recordVersion,
            captureDate: captureDate.unixMilliseconds,
            provenance: provenance,
            itemUUID: itemUUID
        )
        #expect(!PortableCompanion.resolve(record: matchingRecord, companion: companion, expectedFileName: "restored.txt").hasConflict)

        let conflictingRecord = StoreCodec.Record(
            version: StoreCodec.recordVersion,
            captureDate: captureDate.unixMilliseconds + 5_000,
            provenance: Provenance(method: .clipboard, title: "Different Title"),
            itemUUID: UUID()
        )
        let conflict = PortableCompanion.resolve(record: conflictingRecord, companion: companion, expectedFileName: "restored.txt")
        #expect(conflict.hasConflict)
        #expect(conflict.conflictDetails.count >= 3)
    }

    @Test func manifestRecordsDistinctDigestsPackagesAndVerifiesAllFourExitStates() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = try #require(temporary.store.reactions().first)

        // 1. Save a PNG (receives embedded ULB iTXt metadata so rawSHA256 != logicalContentSHA256!)
        let savedPNG = try temporary.store.save(
            Capture(
                content: .image(Self.minimalPNG, typeIdentifier: "public.png"),
                sourceURL: URL(string: "https://example.com/art.png")!,
                title: "Embedded Provenance Art"
            ),
            reaction: like,
            method: .browserExtension
        )
        let pngURL = temporary.store.fileURL(of: savedPNG)
        let pngRawBytes = try Data(contentsOf: pngURL)
        let pngRecord = try #require(StoreCodec.readRecord(of: pngURL))
        let pngCompanion = PortableCompanion(
            itemUUID: pngRecord.itemUUID,
            captureDateMs: pngRecord.captureDate,
            provenance: pngRecord.provenance,
            mediaKind: "image",
            associatedFileName: pngURL.lastPathComponent,
            rawSHA256: ContentDigest(of: pngRawBytes).description,
            logicalContentSHA256: ContentDigest(of: Self.minimalPNG).description,
            originalAcquisitionSHA256: ContentDigest(of: Self.minimalPNG).description
        )
        let compURL = try PortableCompanion.write(pngCompanion, alongside: pngURL)

        // 2. Add a package bundle (.rtfd) inside the primary reaction folder.
        let pkgURL = temporary.store.folder(of: like).appending(path: "ResearchNote.rtfd", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: pkgURL, withIntermediateDirectories: true)
        try Data("rtf content".utf8).write(to: pkgURL.appending(path: "TXT.rtf"))

        // 3. Mount a read-only external library folder.
        let libRoot = temporary.directory.appending(path: "AdoptedDocs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libRoot, withIntermediateDirectories: true)
        let libFile = libRoot.appending(path: "paper.txt")
        try Data("important archival paper".utf8).write(to: libFile)
        let bindingID = RootBindingID.generate()
        let binding = MountedRootBinding(
            bindingID: bindingID,
            generation: 1,
            reactionID: like.id,
            rootDirectory: libRoot,
            capabilities: .readOnlyLibrary
        )

        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: nil,
            mountedRoots: [binding]
        )

        let manifest = ArchiveVerifier.generateManifest(for: store, includeMountedRoots: true)
        #expect(manifest.isComplete)
        #expect(manifest.entries.count == 3)
        #expect(manifest.excluded.isEmpty)

        // Manifest must NOT contain host absolute paths.
        let manifestData = try JSONEncoder().encode(manifest)
        let manifestText = try #require(String(data: manifestData, encoding: .utf8))
        #expect(!manifestText.contains(temporary.store.rootDirectory.nativePath))
        #expect(!manifestText.contains(libRoot.nativePath))

        // PNG entry distinguishes exact rawSHA256 from logicalContentSHA256 & carries originalAcquisitionSHA256 + companion.
        let pngEntry = try #require(manifest.entries.first { $0.itemID == savedPNG.id })
        #expect(pngEntry.rawSHA256 == ContentDigest(of: pngRawBytes).description)
        #expect(pngEntry.logicalContentSHA256 == ContentDigest(of: Self.minimalPNG).description)
        #expect(pngEntry.rawSHA256 != pngEntry.logicalContentSHA256)
        #expect(pngEntry.originalAcquisitionSHA256 == ContentDigest(of: Self.minimalPNG).description)
        #expect(pngEntry.companion?.hasMetadataConflict == false)

        // Package entry records member digests.
        let pkgEntry = try #require(manifest.entries.first { $0.relativeComponents == ["ResearchNote.rtfd"] })
        #expect(pkgEntry.packageMembers?.count == 1)
        #expect(pkgEntry.packageMembers?.first?.relativeComponents == ["TXT.rtf"])

        // STATUS 0: VERIFIED
        let verified = ArchiveVerifier.verify(manifestData: manifestData, against: store)
        #expect(verified.status == .verified)
        #expect(verified.status.exitCode == 0)
        #expect(verified.verifiedEntryCount == 3)
        #expect(verified.findings.isEmpty)

        // STATUS 2: INCOMPLETE when a file is cloud-evicted (dataless) without materializing.
        let datalessStore = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            isFileDataless: { url in url.lastPathComponent == "paper.txt" },
            catalogCacheDirectory: nil,
            mountedRoots: [binding]
        )
        let incompleteDataless = ArchiveVerifier.verify(manifestData: manifestData, against: datalessStore)
        #expect(incompleteDataless.status == .incomplete)
        #expect(incompleteDataless.status.exitCode == 2)
        #expect(incompleteDataless.findings.contains { $0.kind == .datalessCloudFile })

        // STATUS 2: INCOMPLETE when mounted root is detached / unavailable.
        let primaryOnlyStore = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: nil)
        let incompleteDetached = ArchiveVerifier.verify(manifestData: manifestData, against: primaryOnlyStore)
        #expect(incompleteDetached.status == .incomplete)
        #expect(incompleteDetached.status.exitCode == 2)

        // STATUS 1: CHANGED when payload bytes are corrupted (bit rot).
        try Data("important archival CORRUPTED".utf8).write(to: libFile)
        let changedCorrupt = ArchiveVerifier.verify(manifestData: manifestData, against: store)
        #expect(changedCorrupt.status == .changed)
        #expect(changedCorrupt.status.exitCode == 1)
        #expect(changedCorrupt.findings.contains { $0.kind == .byteLengthMismatch || $0.kind == .digestMismatch })

        // Restore libFile, then corrupt companion metadata -> CHANGED (companionMismatch + companionMetadataConflict).
        try Data("important archival paper".utf8).write(to: libFile)
        var alteredComp = pngCompanion
        alteredComp.captureDateMs += 9999
        try PortableCompanion.write(alteredComp, alongside: pngURL)
        let changedCompanion = ArchiveVerifier.verify(manifestData: manifestData, against: store)
        #expect(changedCompanion.status == .changed)
        #expect(changedCompanion.findings.contains { $0.kind == .companionMismatch })
        #expect(changedCompanion.findings.contains { $0.kind == .companionMetadataConflict })

        // Restore companion, add an unexpected extra file -> CHANGED (unexpectedFile).
        try PortableCompanion.write(pngCompanion, alongside: pngURL)
        #expect(ArchiveVerifier.verify(manifestData: manifestData, against: store).status == .verified)
        let extraURL = libRoot.appending(path: "rogue.txt")
        try Data("unexpected".utf8).write(to: extraURL)
        let changedUnexpected = ArchiveVerifier.verify(manifestData: manifestData, against: store)
        #expect(changedUnexpected.status == .changed)
        #expect(changedUnexpected.findings.contains { $0.kind == .unexpectedFile })
        try FileManager.default.removeItem(at: extraURL)
        _ = compURL

        // STATUS 3: INVALID for malformed JSON, unsupported schemaVersion, or traversal paths.
        let invalidJSON = ArchiveVerifier.verify(manifestData: Data("{not valid json".utf8), against: store)
        #expect(invalidJSON.status == .invalid)
        #expect(invalidJSON.status.exitCode == 3)

        var badVersion = manifest
        badVersion.schemaVersion = 99
        let invalidVersion = ArchiveVerifier.verify(manifestData: try JSONEncoder().encode(badVersion), against: store)
        #expect(invalidVersion.status == .invalid)

        var traversal = manifest
        traversal.entries[0].relativeComponents = ["..", "etc", "passwd"]
        let invalidTraversal = ArchiveVerifier.verify(manifestData: try JSONEncoder().encode(traversal), against: store)
        #expect(invalidTraversal.status == .invalid)
    }
}
