// SPDX-License-Identifier: MIT

import AppKit
#if canImport(Darwin)
import Darwin
#endif
import Foundation
import LikeButtonCore
@testable import LikeButtonMacOS
import LikeButtonShare
import Testing
import UniformTypeIdentifiers

@MainActor
@Suite struct ServicesShareAdapterTests {
    private let like = Reaction.standard[0]

    @Test func servicePasteboardAndApplicationControllerSaveCanonicalShareSheetCapture() async throws {
        let temporary = try TemporaryStore()
        let (preferences, removePreferences) = try temporaryPreferences()
        defer { removePreferences() }

        let shortURL = try #require(URL(string: "https://a.co/d/example123"))
        let pasteboard = temporaryPasteboard([
            (.URL, Data(shortURL.absoluteString.utf8)),
            (.string, Data("I found this on Amazon: Headphones \(shortURL.absoluteString)".utf8)),
        ])

        let extracted = try #require(ServicesShareAdapter.stagedBatch(from: pasteboard))
        #expect(extracted.payloads.map(\.urls) == [[shortURL]])
        #expect(extracted.stagingDirectory == nil)

        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: preferences
        )
        let windows = ApplicationWindows(parts: parts)
        let controller = ApplicationController(parts: parts, windows: windows)
        defer { parts.stop() }

        let task = controller.handleServicePasteboard(pasteboard) { url in
            guard url.host == "a.co" else { return nil }
            return URL(string: "https://www.amazon.com/dp/B09XS7JWHH/ref=cm_sw_r_cp_api?tag=share")
        }
        let saved = try #require(await task.value)
        #expect(saved.payload == .link(try #require(URL(string: "https://www.amazon.com/dp/B09XS7JWHH"))))
        #expect(saved.provenance.method == .shareSheet)
        #expect(saved.sourceApplicationLabel == "Share Sheet")
        #expect(saved.provenance.title == "Headphones")

        let stored = try temporary.store.items()
        #expect(stored.contains(where: { $0.id == saved.id }))
    }

    @Test func projectConfigDeclaresMacOSServicesIntegrationSafely() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let projectYaml = try String(contentsOf: repoRoot.appending(path: "project.yml"), encoding: .utf8)
        #expect(projectYaml.contains("NSServices:"))
        #expect(projectYaml.contains("NSMessage: saveFromService"))
        #expect(projectYaml.contains("NSPortName: Universal Like Button"))
    }


    @Test func rejectsParentDirectorySymlinksStagesRegularFilesWithQuarantineAndCleansUpBatch() async throws {
        let temporary = try TemporaryStore()
        let realDirectory = temporary.directory.appending(path: "real", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: realDirectory, withIntermediateDirectories: true)
        let realFile = realDirectory.appending(path: "notes.txt")
        try Data("quarantined text".utf8).write(to: realFile)
        #if canImport(Darwin)
        let quarantine = Data("0081;00000000;Safari;|com.apple.Safari".utf8)
        let quarantineStatus = realFile.path(percentEncoded: false).withCString { path in
            quarantine.withUnsafeBytes { raw in
                setxattr(path, "com.apple.quarantine", raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
            }
        }
        #expect(quarantineStatus == 0)
        #endif

        // A file reached through a linked parent directory is left out, and says why.
        let linkedParent = temporary.directory.appending(path: "linked-parent")
        try FileManager.default.createSymbolicLink(at: linkedParent, withDestinationURL: realDirectory)
        let unsafePasteboard = temporaryPasteboard([
            (.fileURL, Data(linkedParent.appending(path: "notes.txt").absoluteString.utf8)),
        ])
        let unsafeBatch = try #require(ServicesShareAdapter.stagedBatch(from: unsafePasteboard))
        #expect(unsafeBatch.payloads.isEmpty)
        #expect(unsafeBatch.stagingDirectory == nil)
        #expect(unsafeBatch.rejectedCount == 1)
        #expect(unsafeBatch.firstRejection == .fileUnreadable)

        // A regular file is staged; a payload that fails to save is counted; staging is removed.
        let safePasteboard = temporaryPasteboard([
            (.fileURL, Data(realFile.absoluteString.utf8)),
        ])
        var batch = try #require(ServicesShareAdapter.stagedBatch(from: safePasteboard))
        let stagedFile = try #require(batch.payloads.first?.fileURL)
        let stagingDirectory = try #require(batch.stagingDirectory)
        #expect(FileManager.default.fileExists(atPath: stagedFile.path))
        #expect(stagedFile.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == stagingDirectory.standardizedFileURL)
        batch.payloads.append(SharePayload(fileURL: temporary.directory.appending(path: "missing-file.txt")))
        let outcome = await batch.save(to: like, in: temporary.store)
        #expect(outcome.savedItems.count == 1)
        #expect(outcome.failedCount == 1)
        #expect(outcome.firstError != nil)
        #expect(!FileManager.default.fileExists(atPath: stagingDirectory.path))
        #if canImport(Darwin)
        let archivedPath = temporary.store.fileURL(of: try #require(outcome.savedItems.first)).path(percentEncoded: false)
        let quarantineSize = getxattr(archivedPath, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW)
        #expect(quarantineSize > 0)
        var buffer = [UInt8](repeating: 0, count: max(0, quarantineSize))
        let readSize = buffer.withUnsafeMutableBytes { raw in
            getxattr(archivedPath, "com.apple.quarantine", raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
        }
        #expect(readSize == quarantineSize)
        #expect(String(decoding: buffer, as: UTF8.self).contains("com.apple.Safari"))
        #endif

        // A payload that normalizes to nothing is a failure, not a silent skip.
        let emptyOutcome = StagedShareBatch(payloads: [SharePayload()]).saveSynchronously(to: like, in: temporary.store)
        #expect(emptyOutcome.savedItems.isEmpty)
        #expect(emptyOutcome.failedCount == 1)
        #expect(emptyOutcome.firstError != nil)
    }

    @Test func registeredSaveFromServiceSelectorSavesSynchronouslyAndReportsEmptyPasteboardError() async throws {
        let temporary = try TemporaryStore()
        let (preferences, removePreferences) = try temporaryPreferences()
        defer { removePreferences() }

        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: preferences
        )
        let windows = ApplicationWindows(parts: parts)
        var reportedFailures: [SaveFailure] = []
        windows.presentSaveFailure = { reportedFailures.append($0) }
        let controller = ApplicationController(parts: parts, windows: windows)
        defer { parts.stop() }

        // Valid non-shortlink Service save runs synchronously with nil error and persists item.
        let goodURL = try #require(URL(string: "https://shop.example/products/wool-coat?variant=42&utm_source=ios"))
        let goodPasteboard = temporaryPasteboard([
            (.URL, Data(goodURL.absoluteString.utf8)),
            (.string, Data("Wool Coat".utf8)),
        ])
        var serviceError: NSString?
        controller.saveFromService(goodPasteboard, userData: nil, error: &serviceError)
        #expect(serviceError == nil)
        let saved = try temporary.store.items()
        #expect(saved.count == 1)
        #expect(saved.first?.payload == .link(try #require(URL(string: "https://shop.example/products/wool-coat?variant=42"))))

        // Empty pasteboard fails synchronously with non-nil Services error message.
        let emptyPasteboard = NSPasteboard.withUniqueName()
        defer { emptyPasteboard.releaseGlobally() }
        var emptyError: NSString?
        controller.saveFromService(emptyPasteboard, userData: nil, error: &emptyError)
        #expect(emptyError != nil)

        // Mixed valid + unreadable Services selection saves the valid file and still surfaces the failure count and error.
        let mixedTemp = try TemporaryStore()
        let readableFile = mixedTemp.directory.appending(path: "readable-receipt.txt")
        try Data("valid receipt".utf8).write(to: readableFile)
        let missingFile = mixedTemp.directory.appending(path: "missing-receipt.txt")
        let mixedItemOne = NSPasteboardItem()
        mixedItemOne.setString(readableFile.absoluteString, forType: .fileURL)
        let mixedItemTwo = NSPasteboardItem()
        mixedItemTwo.setString(missingFile.absoluteString, forType: .fileURL)
        let mixedPasteboard = NSPasteboard.withUniqueName()
        defer { mixedPasteboard.releaseGlobally() }
        #expect(mixedPasteboard.writeObjects([mixedItemOne, mixedItemTwo]))

        let mixedBatch = try #require(ServicesShareAdapter.stagedBatch(from: mixedPasteboard))
        #expect(mixedBatch.payloads.count == 1)
        #expect(mixedBatch.rejectedCount == 1)
        #expect(mixedBatch.firstRejection == .fileUnreadable)
        let mixedSaveStore = try TemporaryStore()
        let mixedOutcome = mixedBatch.saveSynchronously(to: like, in: mixedSaveStore.store)
        #expect(mixedOutcome.savedItems.count == 1)
        #expect(mixedOutcome.failedCount == 1)
        #expect(mixedOutcome.firstError != nil)

        var mixedServiceError: NSString?
        controller.saveFromService(mixedPasteboard, userData: nil, error: &mixedServiceError)
        await Task.yield()
        #expect(mixedServiceError != nil)
        #expect((try temporary.store.items()).count == 2)
        #expect(reportedFailures.count == 1)
        #expect(reportedFailures.first?.failedCount == 1)
        #expect(reportedFailures.first?.captureCount == 2)
    }


    @Test func rejectedSelectionsAndOversizedImagesReportTheirReason() async throws {
        let temporary = try TemporaryStore()
        let (preferences, removePreferences) = try temporaryPreferences()
        defer { removePreferences() }
        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: preferences
        )
        let windows = ApplicationWindows(parts: parts)
        var reportedFailures: [SaveFailure] = []
        windows.presentSaveFailure = { reportedFailures.append($0) }
        let controller = ApplicationController(parts: parts, windows: windows)
        defer { parts.stop() }

        let missingFileURL = temporary.directory.appending(path: "missing-service-file.txt")
        let allRejectedPasteboard = temporaryPasteboard([
            (.fileURL, Data(missingFileURL.absoluteString.utf8)),
        ])
        var allRejectedError: NSString?
        controller.saveFromService(allRejectedPasteboard, userData: nil, error: &allRejectedError)
        await Task.yield()
        #expect(allRejectedError as String? == ShareExtractionFailure.fileUnreadable.localizedDescription)
        #expect(reportedFailures.count == 1)
        #expect(reportedFailures.first?.failedCount == 1)
        #expect(reportedFailures.first?.captureCount == 1)

        // A PNG whose header claims a width past the limit is refused without decoding it.
        var oversizedPNG = imageData(.png)
        var oversizedWidth = UInt32(ShareLimits.maximumImageDimension + 1).bigEndian
        withUnsafeBytes(of: &oversizedWidth) { oversizedPNG.replaceSubrange(16..<20, with: $0) }
        var headerChecksum = crc32(oversizedPNG[12..<29]).bigEndian
        withUnsafeBytes(of: &headerChecksum) { oversizedPNG.replaceSubrange(29..<33, with: $0) }
        let oversizedPNGBatch = try #require(ServicesShareAdapter.stagedBatch(from: temporaryPasteboard([(.png, oversizedPNG)])))
        #expect(oversizedPNGBatch.payloads.isEmpty)
        #expect(oversizedPNGBatch.firstRejection == .payloadTooLarge)

        // A compressed TIFF whose raster exceeds the limit is refused even though its bytes fit.
        let tiffRep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 64,
            pixelsHigh: 64,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: tiffRep)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 64, height: 64).fill()
        NSGraphicsContext.restoreGraphicsState()
        let compactTIFF = try #require(tiffRep.tiffRepresentation(using: .lzw, factor: 1.0))
        #expect(compactTIFF.count <= 2048)
        let tiffPasteboard = temporaryPasteboard([
            (.tiff, compactTIFF),
        ])
        let rasterRejectedBatch = try #require(ServicesShareAdapter.stagedBatch(from: tiffPasteboard, maximumTotalBytes: 2048))
        #expect(rasterRejectedBatch.payloads.isEmpty)
        #expect(rasterRejectedBatch.rejectedCount == 1)
        #expect(rasterRejectedBatch.firstRejection == .payloadTooLarge)
    }
}

/// The CRC-32 of `bytes`, as a PNG chunk carries it.
private func crc32(_ bytes: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in bytes {
        crc ^= UInt32(byte)
        for _ in 0..<8 {
            crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
        }
    }
    return ~crc
}
