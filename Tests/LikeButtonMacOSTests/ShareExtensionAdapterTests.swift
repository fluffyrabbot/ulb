// SPDX-License-Identifier: MIT

import AppKit
#if canImport(Darwin)
import Darwin
#endif
import Foundation
import LikeButtonCore
@testable import LikeButtonMacOS
import Testing
import UniformTypeIdentifiers

@MainActor
@Suite struct ShareExtensionAdapterTests {
    private let like = Reaction.standard[0]
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func ingestExtensionItemsResolvesShortlinkStripsBoilerplateAndSavesPreviewImage() async throws {
        let temporary = try TemporaryStore()
        let item = NSExtensionItem()
        item.attributedTitle = NSAttributedString(string: "  Walnut Standing Desk Shelf  ")
        item.attributedContentText = NSAttributedString(string: "Check out this item on Etsy! Walnut Standing Desk Shelf https://etsy.me/3abc123")

        let urlProvider = NSItemProvider(object: try #require(URL(string: "https://etsy.me/3abc123?utm_source=ios_share")) as NSURL)
        let pngData = imageData(.png)
        let imageProvider = NSItemProvider(item: pngData as NSData, typeIdentifier: UTType.png.identifier)
        item.attachments = [urlProvider, imageProvider]

        let saved = try #require(await ShareExtensionAdapter.ingest(
            extensionItems: [item],
            reaction: like,
            in: temporary.store,
            resolveShortlink: { shortlink in
                guard shortlink.host == "etsy.me" else { return nil }
                return URL(string: "https://www.etsy.com/listing/987654321/walnut-standing-desk?click_key=track")
            },
            date: start,
            notifyHost: false,
            providerLoadTimeout: .seconds(30)
        ))

        if case .image = saved.payload {
            // Expected preview image saved with canonical page provenance.
        } else {
            Issue.record("Expected preview image payload")
        }
        #expect(saved.provenance.method == .shareSheet)
        #expect(saved.sourceApplicationLabel == "Share Sheet")
        #expect(saved.provenance.title == "Walnut Standing Desk Shelf")
        #expect(saved.provenance.pageURL?.absoluteString == "https://www.etsy.com/listing/987654321")
    }

    @Test func extensionPayloadConvertsTIFFToPNGAndRejectsUnsafeURLsAndSymlinks() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "ulb-share-adapter-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let targetFile = tempDir.appending(path: "secret.txt")
        try Data("secret".utf8).write(to: targetFile)
        let symlinkFile = tempDir.appending(path: "symlink.txt")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: targetFile)

        // Symlink file URL and userinfo credentials URL must both be dropped.
        let unsafeItem = NSExtensionItem()
        let symlinkProvider = NSItemProvider(object: symlinkFile as NSURL)
        let credsProvider = NSItemProvider(object: try #require(URL(string: "https://user:pass@shop.example/products/coat")) as NSURL)
        let tiffProvider = NSItemProvider(item: imageData(.tiff) as NSData, typeIdentifier: UTType.tiff.identifier)
        unsafeItem.attachments = [symlinkProvider, credsProvider, tiffProvider]

        let extracted = await ShareExtensionAdapter.payload(from: [unsafeItem], providerLoadTimeout: .seconds(30))
        #expect(extracted.fileURL == nil)
        #expect(extracted.urls.isEmpty)
        let representation = try #require(extracted.image)
        #expect(representation.typeIdentifier == UTType.png.identifier)
        #expect(ImageFormat.typeIdentifier(ofFileStartingWith: representation.data) == UTType.png.identifier)
    }

    @Test func servicePasteboardAndApplicationControllerSaveCanonicalShareSheetCapture() async throws {
        let temporary = try TemporaryStore()
        let (preferences, removePreferences) = try temporaryPreferences()
        defer { removePreferences() }

        let shortURL = try #require(URL(string: "https://a.co/d/example123"))
        let pasteboard = temporaryPasteboard([
            (.URL, Data(shortURL.absoluteString.utf8)),
            (.string, Data("I found this on Amazon: Headphones \(shortURL.absoluteString)".utf8)),
        ])

        let extracted = try #require(ShareExtensionAdapter.payload(fromServicePasteboard: pasteboard))
        #expect(extracted.urls == [shortURL])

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

    @Test func rejectsParentDirectorySymlinksStagesRegularFilesAndCleansUpBatch() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appending(path: "ulb-share-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let realDir = rootDir.appending(path: "real", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        let realFile = realDir.appending(path: "notes.txt")
        try Data("hello staging".utf8).write(to: realFile)

        let parentSymlink = rootDir.appending(path: "linked-parent")
        try FileManager.default.createSymbolicLink(at: parentSymlink, withDestinationURL: realDir)
        let traversedFile = parentSymlink.appending(path: "notes.txt")

        // Parent-directory symlink must be rejected in both Services and NSExtensionItem paths, preserving failure reason.
        let unsafePasteboard = temporaryPasteboard([
            (.fileURL, Data(traversedFile.absoluteString.utf8)),
        ])
        let unsafeServiceBatch = try #require(ShareExtensionAdapter.stagedPayloads(fromServicePasteboard: unsafePasteboard))
        #expect(unsafeServiceBatch.payloads.isEmpty)
        #expect(unsafeServiceBatch.rejectedCount == 1)
        #expect(unsafeServiceBatch.firstRejection == .fileUnreadable)

        let unsafeExtensionItem = NSExtensionItem()
        unsafeExtensionItem.attachments = [NSItemProvider(object: traversedFile as NSURL)]
        let unsafeBatch = await ShareExtensionAdapter.stagedPayloads(from: [unsafeExtensionItem], providerLoadTimeout: .seconds(30))
        defer { unsafeBatch.cleanup() }
        #expect(unsafeBatch.payloads.isEmpty)

        // Regular non-symlink file stages cleanly and cleanup removes the temporary folder.
        let safeExtensionItem = NSExtensionItem()
        safeExtensionItem.attachments = [NSItemProvider(object: realFile as NSURL)]
        let stagedBatch = await ShareExtensionAdapter.stagedPayloads(from: [safeExtensionItem], providerLoadTimeout: .seconds(30))
        let stagedFileURL = try #require(stagedBatch.payloads.first?.fileURL)
        let stagingDir = try #require(stagedBatch.stagingDirectory)
        #expect(FileManager.default.fileExists(atPath: stagedFileURL.path))
        #expect(stagedFileURL.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == stagingDir.standardizedFileURL)

        let temporary = try TemporaryStore()
        let savedItems = try await ShareExtensionAdapter.normalizeAndSaveBatch(stagedBatch, reaction: like, in: temporary.store)
        #expect(savedItems.count == 1)
        #expect(!FileManager.default.fileExists(atPath: stagingDir.path))
    }

    @Test func preservesPerItemPayloadsLoadsURLAndImageFromSingleProviderEnforcesBudgetsAndTimeouts() async throws {
        // 1. Multi-item NSExtensionItem preserves two independent items AND multi-rep provider loads both URL & PNG.
        final class MultiRepProvider: NSItemProvider, @unchecked Sendable {
            private let webURL: URL
            private let pngData: Data
            init(webURL: URL, pngData: Data) {
                self.webURL = webURL
                self.pngData = pngData
                super.init()
            }
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.url.identifier || typeIdentifier == UTType.png.identifier
            }
            override func loadItem(forTypeIdentifier typeIdentifier: String, options: [AnyHashable: Any]? = nil, completionHandler: NSItemProvider.CompletionHandler? = nil) {
                if typeIdentifier == UTType.url.identifier {
                    completionHandler?(webURL as NSURL, nil)
                } else {
                    completionHandler?(nil, nil)
                }
            }
            override func loadDataRepresentation(forTypeIdentifier typeIdentifier: String, completionHandler: @escaping (Data?, (any Error)?) -> Void) -> Progress {
                if typeIdentifier == UTType.png.identifier {
                    completionHandler(pngData, nil)
                } else {
                    completionHandler(nil, nil)
                }
                return Progress(totalUnitCount: 1)
            }
        }

        let item1 = NSExtensionItem()
        item1.attributedTitle = NSAttributedString(string: "Product One")
        item1.attachments = [
            MultiRepProvider(webURL: try #require(URL(string: "https://shop.example/products/one?utm_source=ig")), pngData: imageData(.png)),
        ]
        let item2 = NSExtensionItem()
        item2.attributedTitle = NSAttributedString(string: "Product Two")
        item2.attachments = [
            NSItemProvider(object: try #require(URL(string: "https://shop.example/products/two")) as NSURL),
        ]

        let multiBatch = await ShareExtensionAdapter.stagedPayloads(from: [item1, item2], providerLoadTimeout: .seconds(30))
        defer { multiBatch.cleanup() }
        #expect(multiBatch.payloads.count == 2)
        #expect(multiBatch.payloads[0].urls.first?.host == "shop.example")
        #expect(multiBatch.payloads[0].image != nil)
        #expect(multiBatch.payloads[1].urls.first?.path == "/products/two")

        // 2. Oversized loadDataRepresentation never falls back to loadItem.
        final class OversizedProvider: NSItemProvider, @unchecked Sendable {
            var fallbackLoadItemCount = 0
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.png.identifier
            }
            override func loadDataRepresentation(forTypeIdentifier typeIdentifier: String, completionHandler: @escaping (Data?, (any Error)?) -> Void) -> Progress {
                completionHandler(Data(count: ShareExtensionAdapter.maximumImageBytes + 1), nil)
                return Progress(totalUnitCount: 1)
            }
            override func loadItem(forTypeIdentifier typeIdentifier: String, options: [AnyHashable: Any]? = nil, completionHandler: NSItemProvider.CompletionHandler? = nil) {
                fallbackLoadItemCount += 1
                completionHandler?(nil, nil)
            }
        }
        let oversizedProvider = OversizedProvider()
        let oversizedItem = NSExtensionItem()
        oversizedItem.attachments = [oversizedProvider]
        let oversizedBatch = await ShareExtensionAdapter.stagedPayloads(from: [oversizedItem])
        defer { oversizedBatch.cleanup() }
        #expect(oversizedBatch.payloads.isEmpty)
        #expect(oversizedProvider.fallbackLoadItemCount == 0)

        // 3. Pixel-bomb PNG header (> maximumImageDimension) is rejected without decoding pixels.
        var bombPNG = imageData(.png)
        if bombPNG.count >= 29 {
            var badWidth = UInt32(ShareExtensionAdapter.maximumImageDimension + 1).bigEndian
            withUnsafeBytes(of: &badWidth) { bombPNG.replaceSubrange(16..<20, with: $0) }
        }
        let bombItem = NSExtensionItem()
        bombItem.attachments = [NSItemProvider(item: bombPNG as NSData, typeIdentifier: UTType.png.identifier)]
        let bombBatch = await ShareExtensionAdapter.stagedPayloads(from: [bombItem])
        defer { bombBatch.cleanup() }
        #expect(bombBatch.payloads.first?.image == nil)

        // 4. Hung NSItemProvider cancels Progress and enforces a single cumulative deadline without fallback or UTI retries.
        final class HungProvider: NSItemProvider, @unchecked Sendable {
            let progress = Progress(totalUnitCount: 1)
            var dataRepresentationCallCount = 0
            var fallbackLoadItemCount = 0
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.png.identifier || typeIdentifier == UTType.jpeg.identifier
            }
            override func loadDataRepresentation(forTypeIdentifier typeIdentifier: String, completionHandler: @escaping (Data?, (any Error)?) -> Void) -> Progress {
                dataRepresentationCallCount += 1
                return progress
            }
            override func loadItem(forTypeIdentifier typeIdentifier: String, options: [AnyHashable: Any]? = nil, completionHandler: NSItemProvider.CompletionHandler? = nil) {
                fallbackLoadItemCount += 1
                completionHandler?(nil, nil)
            }
        }
        let hungProvider = HungProvider()
        let hungItem = NSExtensionItem()
        hungItem.attachments = [hungProvider]
        let hungBatch = await ShareExtensionAdapter.stagedPayloads(from: [hungItem], providerLoadTimeout: .milliseconds(50))
        defer { hungBatch.cleanup() }
        #expect(hungBatch.payloads.isEmpty)
        #expect(hungProvider.progress.isCancelled)
        #expect(hungProvider.dataRepresentationCallCount == 1)
        #expect(hungProvider.fallbackLoadItemCount == 0)

        // 4b. Oversized .file byte count (fileTotalCount == 1, totalUnitCount > limit) and delayed KVO byte-count growth
        // cancel immediately without calling fallback, while non-.file arbitrary unit scales do not trigger false cancellation.
        final class ProgressQuotaProvider: NSItemProvider, @unchecked Sendable {
            let progress: Progress
            var fallbackLoadItemCount = 0
            private let responseData: Data?

            init(kind: ProgressKind?, fileTotalCount: Int?, totalUnitCount: Int64, responseData: Data? = nil) {
                let p = Progress(totalUnitCount: totalUnitCount)
                if let kind {
                    p.kind = kind
                }
                if let fileTotalCount {
                    p.fileTotalCount = fileTotalCount
                }
                self.progress = p
                self.responseData = responseData
                super.init()
            }
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.png.identifier
            }
            override func loadDataRepresentation(forTypeIdentifier typeIdentifier: String, completionHandler: @escaping (Data?, (any Error)?) -> Void) -> Progress {
                if let responseData {
                    completionHandler(responseData, nil)
                }
                return progress
            }
            override func loadItem(forTypeIdentifier typeIdentifier: String, options: [AnyHashable: Any]? = nil, completionHandler: NSItemProvider.CompletionHandler? = nil) {
                fallbackLoadItemCount += 1
                completionHandler?(nil, nil)
            }
        }
        let quotaProvider = ProgressQuotaProvider(
            kind: .file,
            fileTotalCount: 1,
            totalUnitCount: Int64(ShareExtensionAdapter.maximumImageBytes + 4096)
        )
        let quotaItem = NSExtensionItem()
        quotaItem.attachments = [quotaProvider]
        let quotaBatch = await ShareExtensionAdapter.stagedPayloads(from: [quotaItem], providerLoadTimeout: .seconds(30))
        defer { quotaBatch.cleanup() }
        #expect(quotaBatch.payloads.isEmpty)
        #expect(quotaBatch.rejectedCount == 1)
        #expect(quotaBatch.firstRejection == .payloadTooLarge)
        #expect(quotaProvider.progress.isCancelled)
        #expect(quotaProvider.fallbackLoadItemCount == 0)

        let delayedQuotaProvider = ProgressQuotaProvider(kind: .file, fileTotalCount: 1, totalUnitCount: 0)
        let delayedQuotaItem = NSExtensionItem()
        delayedQuotaItem.attachments = [delayedQuotaProvider]
        Task {
            try? await Task.sleep(for: .milliseconds(25))
            delayedQuotaProvider.progress.totalUnitCount = Int64(ShareExtensionAdapter.maximumImageBytes + 8192)
        }
        let delayedQuotaBatch = await ShareExtensionAdapter.stagedPayloads(from: [delayedQuotaItem], providerLoadTimeout: .seconds(30))
        defer { delayedQuotaBatch.cleanup() }
        #expect(delayedQuotaBatch.payloads.isEmpty)
        #expect(delayedQuotaBatch.rejectedCount == 1)
        #expect(delayedQuotaBatch.firstRejection == .payloadTooLarge)
        #expect(delayedQuotaProvider.progress.isCancelled)
        #expect(delayedQuotaProvider.fallbackLoadItemCount == 0)

        let unitScaleProvider = ProgressQuotaProvider(
            kind: nil,
            fileTotalCount: nil,
            totalUnitCount: Int64(ShareExtensionAdapter.maximumImageBytes + 9999),
            responseData: imageData(.png)
        )
        let unitScaleItem = NSExtensionItem()
        unitScaleItem.attachments = [unitScaleProvider]
        let unitScaleBatch = await ShareExtensionAdapter.stagedPayloads(from: [unitScaleItem], providerLoadTimeout: .seconds(30))
        defer { unitScaleBatch.cleanup() }
        #expect(unitScaleBatch.payloads.first?.image != nil)
        #expect(!unitScaleProvider.progress.isCancelled)

        // 5. Two independent URL providers stay distinct, and a duplicate URL carrying media attaches to its matching URL payload.
        let urlA = try #require(URL(string: "https://shop.example/products/first"))
        let urlB = try #require(URL(string: "https://shop.example/products/second"))
        let duplicateMediaItem = NSExtensionItem()
        duplicateMediaItem.attachments = [
            NSItemProvider(object: urlA as NSURL),
            NSItemProvider(object: urlB as NSURL),
            MultiRepProvider(webURL: urlB, pngData: imageData(.png)),
        ]
        let dualBatch = await ShareExtensionAdapter.stagedPayloads(from: [duplicateMediaItem], providerLoadTimeout: .seconds(30))
        defer { dualBatch.cleanup() }
        #expect(dualBatch.payloads.count == 2)
        #expect(dualBatch.payloads[0].urls == [urlA])
        #expect(dualBatch.payloads[0].image == nil)
        #expect(dualBatch.payloads[1].urls == [urlB])
        #expect(dualBatch.payloads[1].image != nil)

        // Title-only items are never admitted as standalone payloads, and non-normalizable payloads count as failures in saveBatch.
        let titleOnlyItem = NSExtensionItem()
        titleOnlyItem.attributedTitle = NSAttributedString(string: "Lonely Title Only")
        let titleOnlyBatch = await ShareExtensionAdapter.stagedPayloads(from: [titleOnlyItem])
        defer { titleOnlyBatch.cleanup() }
        #expect(titleOnlyBatch.payloads.isEmpty)

        var emptyPayloadBatch = await ShareExtensionAdapter.stagedPayloads(from: [])
        emptyPayloadBatch.payloads = [SharePayload()]
        let emptyStore = try TemporaryStore()
        let emptyOutcome = await ShareExtensionAdapter.saveBatch(emptyPayloadBatch, reaction: like, in: emptyStore.store)
        #expect(emptyOutcome.savedItems.isEmpty)
        #expect(emptyOutcome.failedCount == 1)
        #expect(emptyOutcome.firstError != nil)

        // 6. Partial batch save preserves successful items, counts failures accurately, and cleans up staging.
        let batchTemp = try TemporaryStore()
        let stagedRealSource = batchTemp.directory.appending(path: "quarantined.txt")
        try Data("quarantined text".utf8).write(to: stagedRealSource)
        #if canImport(Darwin)
        let quarantineData = Data("0081;00000000;Safari;|com.apple.Safari".utf8)
        let qStatus = stagedRealSource.path(percentEncoded: false).withCString { path in
            quarantineData.withUnsafeBytes { raw in
                setxattr(path, "com.apple.quarantine", raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
            }
        }
        #expect(qStatus == 0)
        let expectedQuarantineLen = getxattr(stagedRealSource.path(percentEncoded: false), "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW)
        #expect(expectedQuarantineLen > 0)
        #endif
        let quarantinedItem = NSExtensionItem()
        quarantinedItem.attachments = [NSItemProvider(object: stagedRealSource as NSURL)]
        var partialBatch = await ShareExtensionAdapter.stagedPayloads(from: [quarantinedItem], providerLoadTimeout: .seconds(30))
        let stagedDirToClean = try #require(partialBatch.stagingDirectory)
        partialBatch.payloads.append(SharePayload(fileURL: batchTemp.directory.appending(path: "missing-file.txt")))
        let batchOutcome = await ShareExtensionAdapter.saveBatch(partialBatch, reaction: like, in: batchTemp.store)
        #expect(batchOutcome.savedItems.count == 1)
        #expect(batchOutcome.failedCount == 1)
        #expect(batchOutcome.firstError != nil)
        #expect(!FileManager.default.fileExists(atPath: stagedDirToClean.path))
        #if canImport(Darwin)
        let archivedURL = batchTemp.store.fileURL(of: try #require(batchOutcome.savedItems.first))
        let archivedPath = archivedURL.path(percentEncoded: false)
        let qSize = getxattr(archivedPath, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW)
        #expect(qSize > 0)
        var qBuffer = [UInt8](repeating: 0, count: max(0, qSize))
        let qRead = qBuffer.withUnsafeMutableBytes { raw in
            getxattr(archivedPath, "com.apple.quarantine", raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
        }
        #expect(qRead == qSize)
        #expect(String(decoding: qBuffer, as: UTF8.self).contains("com.apple.Safari"))
        #endif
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

        let mixedBatch = try #require(ShareExtensionAdapter.stagedPayloads(fromServicePasteboard: mixedPasteboard))
        #expect(mixedBatch.payloads.count == 1)
        #expect(mixedBatch.rejectedCount == 1)
        #expect(mixedBatch.firstRejection == .fileUnreadable)
        let mixedSaveStore = try TemporaryStore()
        let mixedOutcome = ShareExtensionAdapter.saveBatchSynchronously(mixedBatch, reaction: like, in: mixedSaveStore.store)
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

    @Test func stagedPayloadsRejectsOversizedSparseImageFileViaFileRepresentationAndHandlesLateCallbacks() async throws {
        let temporary = try TemporaryStore()
        let sparseURL = temporary.directory.appending(path: "oversized-sparse.png")
        try imageData(.png).write(to: sparseURL)
        let handle = try FileHandle(forUpdating: sparseURL)
        try handle.truncate(atOffset: 256 * 1024 * 1024)
        try handle.close()

        let osProvider = try #require(NSItemProvider(contentsOf: sparseURL))
        let osItem = NSExtensionItem()
        osItem.attachments = [osProvider]
        let osBatch = await ShareExtensionAdapter.stagedPayloads(from: [osItem], providerLoadTimeout: .seconds(30))
        defer { osBatch.cleanup() }
        #expect(osBatch.payloads.isEmpty)
        #expect(osBatch.rejectedCount == 1)
        #expect(osBatch.firstRejection == .payloadTooLarge)

        // Spy provider verifies fstat rejection stops before loadDataRepresentation or loadItem fallbacks.
        final class SparseFileSpyProvider: NSItemProvider, @unchecked Sendable {
            let fileURL: URL
            var dataRepresentationCallCount = 0
            var loadItemCallCount = 0
            init(fileURL: URL) {
                self.fileURL = fileURL
                super.init()
            }
            override var registeredTypeIdentifiers: [String] {
                [UTType.png.identifier]
            }
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.png.identifier
            }
            override func loadFileRepresentation(forTypeIdentifier typeIdentifier: String, completionHandler: @escaping @Sendable (URL?, (any Error)?) -> Void) -> Progress {
                completionHandler(fileURL, nil)
                return Progress(totalUnitCount: 1)
            }
            override func loadDataRepresentation(forTypeIdentifier typeIdentifier: String, completionHandler: @escaping (Data?, (any Error)?) -> Void) -> Progress {
                dataRepresentationCallCount += 1
                completionHandler(nil, nil)
                return Progress(totalUnitCount: 1)
            }
            override func loadItem(forTypeIdentifier typeIdentifier: String, options: [AnyHashable: Any]? = nil, completionHandler: NSItemProvider.CompletionHandler? = nil) {
                loadItemCallCount += 1
                completionHandler?(nil, nil)
            }
        }
        let spy = SparseFileSpyProvider(fileURL: sparseURL)
        let spyItem = NSExtensionItem()
        spyItem.attachments = [spy]
        let spyBatch = await ShareExtensionAdapter.stagedPayloads(from: [spyItem], providerLoadTimeout: .seconds(5))
        defer { spyBatch.cleanup() }
        #expect(spyBatch.payloads.isEmpty)
        #expect(spyBatch.rejectedCount == 1)
        #expect(spyBatch.firstRejection == .payloadTooLarge)
        #expect(spy.dataRepresentationCallCount == 0)
        #expect(spy.loadItemCallCount == 0)

        // Late file-representation callback firing after deadline is ignored cleanly without crash or leaked files.
        final class DelayedFileProvider: NSItemProvider, @unchecked Sendable {
            var delayedCompletion: (@Sendable (URL?, (any Error)?) -> Void)?
            override var registeredTypeIdentifiers: [String] {
                [UTType.png.identifier]
            }
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.png.identifier
            }
            override func loadFileRepresentation(forTypeIdentifier typeIdentifier: String, completionHandler: @escaping @Sendable (URL?, (any Error)?) -> Void) -> Progress {
                delayedCompletion = completionHandler
                return Progress(totalUnitCount: 1)
            }
        }
        let delayedProvider = DelayedFileProvider()
        let delayedItem = NSExtensionItem()
        delayedItem.attachments = [delayedProvider]
        let timedOutBatch = await ShareExtensionAdapter.stagedPayloads(from: [delayedItem], providerLoadTimeout: .milliseconds(30))
        defer { timedOutBatch.cleanup() }
        #expect(timedOutBatch.payloads.isEmpty)
        #expect(timedOutBatch.rejectedCount == 1)
        #expect(timedOutBatch.firstRejection == .providerTimedOut)
        delayedProvider.delayedCompletion?(sparseURL, nil)
    }

    @Test func enforcesDuplicateURLOverflowBytesSynchronousCancelRaceWebURLTimeoutAndAllRejectedServices() async throws {
        // 1. Synchronous cancellation handler firing during quota cancellation must not clobber .payloadTooLarge.
        final class SyncCancelQuotaProvider: NSItemProvider, @unchecked Sendable {
            let progress: Progress
            var fallbackLoadItemCount = 0
            private var storedCompletion: ((Data?, (any Error)?) -> Void)?

            init(totalUnitCount: Int64) {
                let p = Progress(totalUnitCount: totalUnitCount)
                p.kind = .file
                self.progress = p
                super.init()
            }
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.png.identifier
            }
            override func loadDataRepresentation(forTypeIdentifier typeIdentifier: String, completionHandler: @escaping (Data?, (any Error)?) -> Void) -> Progress {
                storedCompletion = completionHandler
                progress.cancellationHandler = { [weak self] in
                    self?.storedCompletion?(nil, nil)
                }
                return progress
            }
            override func loadItem(forTypeIdentifier typeIdentifier: String, options: [AnyHashable: Any]? = nil, completionHandler: NSItemProvider.CompletionHandler? = nil) {
                fallbackLoadItemCount += 1
                completionHandler?(nil, nil)
            }
        }
        let syncCancelProvider = SyncCancelQuotaProvider(totalUnitCount: Int64(ShareExtensionAdapter.maximumImageBytes + 4096))
        let syncCancelItem = NSExtensionItem()
        syncCancelItem.attachments = [syncCancelProvider]
        let syncCancelBatch = await ShareExtensionAdapter.stagedPayloads(from: [syncCancelItem], providerLoadTimeout: .seconds(5))
        defer { syncCancelBatch.cleanup() }
        #expect(syncCancelBatch.payloads.isEmpty)
        #expect(syncCancelBatch.rejectedCount == 1)
        #expect(syncCancelBatch.firstRejection == .payloadTooLarge)
        #expect(syncCancelSyncCancelled(syncCancelProvider.progress))
        #expect(syncCancelProvider.fallbackLoadItemCount == 0)

        // 2. Duplicate-URL overflow payloads charge URL bytes and count trailing attachments skipped at remainingBytes == 0.
        final class URLAndPNGProvider: NSItemProvider, @unchecked Sendable {
            private let webURL: URL
            private let png: Data
            init(webURL: URL, png: Data) {
                self.webURL = webURL
                self.png = png
                super.init()
            }
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.url.identifier || typeIdentifier == UTType.png.identifier
            }
            override func loadItem(forTypeIdentifier typeIdentifier: String, options: [AnyHashable: Any]? = nil, completionHandler: NSItemProvider.CompletionHandler? = nil) {
                completionHandler?(typeIdentifier == UTType.url.identifier ? (webURL as NSURL) : nil, nil)
            }
            override func loadDataRepresentation(forTypeIdentifier typeIdentifier: String, completionHandler: @escaping (Data?, (any Error)?) -> Void) -> Progress {
                completionHandler(typeIdentifier == UTType.png.identifier ? png : nil, nil)
                return Progress(totalUnitCount: 1)
            }
        }
        let png = imageData(.png)
        let urlA = try #require(URL(string: "https://shop.example/a"))
        let urlB = try #require(URL(string: "https://shop.example/b"))
        let singlePayloadCost = urlA.absoluteString.utf8.count + png.count

        // Primary overflow: 1 byte short of second URL must reject overflow instead of leaking URL bytes past budget.
        let primaryOverflowItem = NSExtensionItem()
        primaryOverflowItem.attachments = [
            URLAndPNGProvider(webURL: urlA, png: png),
            URLAndPNGProvider(webURL: urlA, png: png),
        ]
        let shortPrimaryBatch = await ShareExtensionAdapter.stagedPayloads(
            from: [primaryOverflowItem],
            providerLoadTimeout: .seconds(30),
            maximumTotalBytes: singlePayloadCost * 2 - 1
        )
        defer { shortPrimaryBatch.cleanup() }
        #expect(shortPrimaryBatch.payloads.count == 1)
        #expect(shortPrimaryBatch.rejectedCount == 1)
        #expect(shortPrimaryBatch.firstRejection == .payloadTooLarge)

        // Exact fit for 2 primary payloads + 3rd trailing attachment skipped when remainingBytes hits 0.
        let cappedPrimaryItem = NSExtensionItem()
        cappedPrimaryItem.attachments = [
            URLAndPNGProvider(webURL: urlA, png: png),
            URLAndPNGProvider(webURL: urlA, png: png),
            URLAndPNGProvider(webURL: urlA, png: png),
        ]
        let exactPrimaryBatch = await ShareExtensionAdapter.stagedPayloads(
            from: [cappedPrimaryItem],
            providerLoadTimeout: .seconds(30),
            maximumTotalBytes: singlePayloadCost * 2
        )
        defer { exactPrimaryBatch.cleanup() }
        #expect(exactPrimaryBatch.payloads.count == 2)
        #expect(exactPrimaryBatch.rejectedCount == 1)
        #expect(exactPrimaryBatch.firstRejection == .payloadTooLarge)

        // Secondary overflow (URL A, URL B + PNG, URL B + PNG) also charges URL B bytes on unmergeable emission.
        let secondaryCostShort = urlA.absoluteString.utf8.count + (urlB.absoluteString.utf8.count + png.count) * 2 - 1
        let secondaryItem = NSExtensionItem()
        secondaryItem.attachments = [
            NSItemProvider(object: urlA as NSURL),
            URLAndPNGProvider(webURL: urlB, png: png),
            URLAndPNGProvider(webURL: urlB, png: png),
        ]
        let secondaryBatch = await ShareExtensionAdapter.stagedPayloads(
            from: [secondaryItem],
            providerLoadTimeout: .seconds(30),
            maximumTotalBytes: secondaryCostShort
        )
        defer { secondaryBatch.cleanup() }
        #expect(secondaryBatch.payloads.count == 2)
        #expect(secondaryBatch.rejectedCount == 1)
        #expect(secondaryBatch.firstRejection == .payloadTooLarge)

        // 3. Timed-out web-URL provider records .providerTimedOut instead of dropping silently.
        final class HungWebURLProvider: NSItemProvider, @unchecked Sendable {
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.url.identifier
            }
            override func loadItem(forTypeIdentifier typeIdentifier: String, options: [AnyHashable: Any]? = nil, completionHandler: NSItemProvider.CompletionHandler? = nil) {
                // Intentionally never invoke completionHandler.
            }
        }
        let hungURLItem = NSExtensionItem()
        hungURLItem.attachments = [HungWebURLProvider()]
        let hungURLBatch = await ShareExtensionAdapter.stagedPayloads(from: [hungURLItem], providerLoadTimeout: .milliseconds(30))
        defer { hungURLBatch.cleanup() }
        #expect(hungURLBatch.payloads.isEmpty)
        #expect(hungURLBatch.rejectedCount == 1)
        #expect(hungURLBatch.firstRejection == .providerTimedOut)

        // 4. All-rejected Services selection surfaces ExtractionFailure instead of "Nothing to save".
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
        #expect(allRejectedError as String? == ShareExtensionAdapter.ExtractionFailure.fileUnreadable.localizedDescription)
        #expect(reportedFailures.count == 1)
        #expect(reportedFailures.first?.failedCount == 1)
        #expect(reportedFailures.first?.captureCount == 1)

        // 5. Synchronous .unavailable callback BEFORE returning an oversized .file Progress must still reject as .payloadTooLarge without falling back.
        final class EarlyUnavailableQuotaProvider: NSItemProvider, @unchecked Sendable {
            let progress: Progress
            let fallbackPNG: Data
            var dataRepresentationCallCount = 0
            var loadItemCallCount = 0

            init(fallbackPNG: Data) {
                let p = Progress(totalUnitCount: Int64(ShareExtensionAdapter.maximumImageBytes + 4096))
                p.kind = .file
                self.progress = p
                self.fallbackPNG = fallbackPNG
                super.init()
            }
            override var registeredTypeIdentifiers: [String] {
                [UTType.png.identifier]
            }
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.png.identifier
            }
            override func loadFileRepresentation(forTypeIdentifier typeIdentifier: String, completionHandler: @escaping @Sendable (URL?, (any Error)?) -> Void) -> Progress {
                completionHandler(nil, nil)
                return progress
            }
            override func loadDataRepresentation(forTypeIdentifier typeIdentifier: String, completionHandler: @escaping (Data?, (any Error)?) -> Void) -> Progress {
                dataRepresentationCallCount += 1
                completionHandler(fallbackPNG, nil)
                return Progress(totalUnitCount: 1)
            }
            override func loadItem(forTypeIdentifier typeIdentifier: String, options: [AnyHashable: Any]? = nil, completionHandler: NSItemProvider.CompletionHandler? = nil) {
                loadItemCallCount += 1
                completionHandler?(nil, nil)
            }
        }
        let earlyProvider = EarlyUnavailableQuotaProvider(fallbackPNG: imageData(.png))
        let earlyItem = NSExtensionItem()
        earlyItem.attachments = [earlyProvider]
        let earlyBatch = await ShareExtensionAdapter.stagedPayloads(from: [earlyItem], providerLoadTimeout: .seconds(5))
        defer { earlyBatch.cleanup() }
        #expect(earlyBatch.payloads.isEmpty)
        #expect(earlyBatch.rejectedCount == 1)
        #expect(earlyBatch.firstRejection == .payloadTooLarge)
        #expect(earlyProvider.progress.isCancelled)
        #expect(earlyProvider.dataRepresentationCallCount == 0)
        #expect(earlyProvider.loadItemCallCount == 0)

        // 6. Compressed Services TIFF exceeding raster budget preserves .payloadTooLarge even when encoded bytes fit budget.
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
        let rasterRejectedBatch = try #require(ShareExtensionAdapter.stagedPayloads(fromServicePasteboard: tiffPasteboard, maximumTotalBytes: 2048))
        #expect(rasterRejectedBatch.payloads.isEmpty)
        #expect(rasterRejectedBatch.rejectedCount == 1)
        #expect(rasterRejectedBatch.firstRejection == .payloadTooLarge)

        // 7. Outer budget-exhaustion loop respects maximumAttachmentsPerShare across later items.
        let fillerURL = try #require(URL(string: "https://shop.example/a"))
        let firstBudgetItem = NSExtensionItem()
        firstBudgetItem.attachments = [NSItemProvider(object: fillerURL as NSURL)]
        let overflowingItem = NSExtensionItem()
        overflowingItem.attachments = (0..<40).map { _ in NSItemProvider(object: urlB as NSURL) }
        let cappedBatch = await ShareExtensionAdapter.stagedPayloads(
            from: [firstBudgetItem, overflowingItem],
            providerLoadTimeout: .seconds(30),
            maximumTotalBytes: fillerURL.absoluteString.utf8.count
        )
        defer { cappedBatch.cleanup() }
        #expect(cappedBatch.payloads.count == 1)
        #expect(cappedBatch.rejectedCount == ShareExtensionAdapter.maximumAttachmentsPerShare - 1)
        #expect(cappedBatch.firstRejection == .payloadTooLarge)

        // 8. Attachment cap still preserves a later item's inline attributedContentText when bytes remain.
        let saturatedItem = NSExtensionItem()
        saturatedItem.attachments = (0..<ShareExtensionAdapter.maximumAttachmentsPerShare).map { index in
            NSItemProvider(object: URL(string: "https://shop.example/item-\(index)")! as NSURL)
        }
        let trailingTextItem = NSExtensionItem()
        trailingTextItem.attributedContentText = NSAttributedString(string: "Keep this text note")
        let trailingTextBatch = await ShareExtensionAdapter.stagedPayloads(
            from: [saturatedItem, trailingTextItem],
            providerLoadTimeout: .seconds(30)
        )
        defer { trailingTextBatch.cleanup() }
        #expect(trailingTextBatch.payloads.flatMap(\.urls).count == ShareExtensionAdapter.maximumAttachmentsPerShare)
        #expect(trailingTextBatch.payloads.contains { $0.text == "Keep this text note" })

        // 9. Synchronous start blocking past the deadline times out cleanly rather than committing a late completion.
        final class SlowSyncStartProvider: NSItemProvider, @unchecked Sendable {
            let slowURL: URL
            init(url: URL) {
                self.slowURL = url
                super.init()
            }
            override var registeredTypeIdentifiers: [String] {
                [UTType.url.identifier]
            }
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.url.identifier
            }
            override func loadItem(
                forTypeIdentifier typeIdentifier: String,
                options: [AnyHashable: Any]? = nil,
                completionHandler: NSItemProvider.CompletionHandler? = nil
            ) {
                Thread.sleep(forTimeInterval: 0.08)
                completionHandler?(slowURL as NSURL, nil)
            }
        }
        let slowItem = NSExtensionItem()
        slowItem.attachments = [SlowSyncStartProvider(url: try #require(URL(string: "https://shop.example/slow-sync")))]
        let slowSyncBatch = await ShareExtensionAdapter.stagedPayloads(
            from: [slowItem],
            providerLoadTimeout: .milliseconds(20)
        )
        defer { slowSyncBatch.cleanup() }
        #expect(slowSyncBatch.payloads.isEmpty)
        #expect(slowSyncBatch.rejectedCount == 1)
        #expect(slowSyncBatch.firstRejection == .providerTimedOut)

        // 10. payloadTooLarge user message stays accurate for both share-size and image-limit rejections.
        #expect(!ShareExtensionAdapter.ExtractionFailure.payloadTooLarge.localizedDescription.contains("64 MiB"))

        // 11. Async callback arriving after the absolute deadline is rejected even before timeoutTask runs on @MainActor.
        final class UncheckedCompletionBox: @unchecked Sendable {
            let call: NSItemProvider.CompletionHandler?
            init(_ call: NSItemProvider.CompletionHandler?) {
                self.call = call
            }
        }
        final class LateAsyncAfterDeadlineProvider: NSItemProvider, @unchecked Sendable {
            let lateURL: URL
            init(url: URL) {
                self.lateURL = url
                super.init()
            }
            override var registeredTypeIdentifiers: [String] {
                [UTType.url.identifier]
            }
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.url.identifier
            }
            override func loadItem(
                forTypeIdentifier typeIdentifier: String,
                options: [AnyHashable: Any]? = nil,
                completionHandler: NSItemProvider.CompletionHandler? = nil
            ) {
                let url = lateURL
                let box = UncheckedCompletionBox(completionHandler)
                DispatchQueue.main.async {
                    Thread.sleep(forTimeInterval: 0.06)
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(30)) {
                    box.call?(url as NSURL, nil)
                }
            }
        }
        let lateAsyncItem = NSExtensionItem()
        lateAsyncItem.attachments = [LateAsyncAfterDeadlineProvider(url: try #require(URL(string: "https://shop.example/late-async")))]
        let lateAsyncBatch = await ShareExtensionAdapter.stagedPayloads(
            from: [lateAsyncItem],
            providerLoadTimeout: .milliseconds(20)
        )
        defer { lateAsyncBatch.cleanup() }
        #expect(lateAsyncBatch.payloads.isEmpty)
        #expect(lateAsyncBatch.rejectedCount == 1)
        #expect(lateAsyncBatch.firstRejection == .providerTimedOut)

        // 12. Overdue .file progress arriving after the absolute deadline cancels progress once and reports .providerTimedOut.
        final class CancelCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }
        final class SpyProgress: Progress, @unchecked Sendable {
            let cancelCounter = CancelCounter()
            override func cancel() {
                cancelCounter.increment()
                super.cancel()
            }
        }
        final class UncheckedProgressBox: @unchecked Sendable {
            let progress: SpyProgress
            init(_ progress: SpyProgress) {
                self.progress = progress
            }
        }
        final class LateProgressAfterDeadlineProvider: NSItemProvider, @unchecked Sendable {
            let progress = SpyProgress()
            override init() {
                progress.totalUnitCount = 0
                progress.kind = .file
                super.init()
            }
            override var registeredTypeIdentifiers: [String] {
                [UTType.png.identifier]
            }
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.png.identifier
            }
            override func loadFileRepresentation(
                forTypeIdentifier typeIdentifier: String,
                completionHandler: @escaping @Sendable (URL?, (any Error)?) -> Void
            ) -> Progress {
                let box = UncheckedProgressBox(progress)
                DispatchQueue.main.async {
                    Thread.sleep(forTimeInterval: 0.06)
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(30)) {
                    box.progress.totalUnitCount = Int64(ShareExtensionAdapter.maximumImageBytes + 4096)
                }
                return progress
            }
        }
        let lateProgressProvider = LateProgressAfterDeadlineProvider()
        let lateProgressItem = NSExtensionItem()
        lateProgressItem.attachments = [lateProgressProvider]
        let lateProgressBatch = await ShareExtensionAdapter.stagedPayloads(
            from: [lateProgressItem],
            providerLoadTimeout: .milliseconds(20)
        )
        defer { lateProgressBatch.cleanup() }
        #expect(lateProgressBatch.payloads.isEmpty)
        #expect(lateProgressBatch.rejectedCount == 1)
        #expect(lateProgressBatch.firstRejection == .providerTimedOut)
        #expect(lateProgressProvider.progress.isCancelled)
        #expect(lateProgressProvider.progress.cancelCounter.count == 1)
    }

    @Test func cancelledLoadsReleaseProgressAndCancellationHandlerCycle() async throws {
        final class CancelCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }
        final class CycleSpyProgress: Progress, @unchecked Sendable {
            private let cancelCounter: CancelCounter
            init(cancelCounter: CancelCounter) {
                self.cancelCounter = cancelCounter
                super.init(parent: nil, userInfo: nil)
                self.totalUnitCount = 100
                self.kind = .file
            }
            override func cancel() {
                cancelCounter.increment()
                super.cancel()
            }
        }
        final class WeakProgressRef: @unchecked Sendable {
            weak var value: CycleSpyProgress?
        }

        // Captures the provider completionHandler inside cancellationHandler to exercise the
        // state -> progress -> cancellationHandler -> state lifetime cycle on timeout and quota paths.
        final class CycleTestProvider: NSItemProvider, @unchecked Sendable {
            let weakRef: WeakProgressRef
            let cancelCounter: CancelCounter
            let handlerCounter: CancelCounter
            let exceedsQuota: Bool
            init(weakRef: WeakProgressRef, cancelCounter: CancelCounter, handlerCounter: CancelCounter, exceedsQuota: Bool) {
                self.weakRef = weakRef
                self.cancelCounter = cancelCounter
                self.handlerCounter = handlerCounter
                self.exceedsQuota = exceedsQuota
                super.init()
            }
            override var registeredTypeIdentifiers: [String] {
                [UTType.png.identifier]
            }
            override func hasItemConformingToTypeIdentifier(_ typeIdentifier: String) -> Bool {
                typeIdentifier == UTType.png.identifier
            }
            override func loadFileRepresentation(
                forTypeIdentifier typeIdentifier: String,
                completionHandler: @escaping @Sendable (URL?, (any Error)?) -> Void
            ) -> Progress {
                let progress = CycleSpyProgress(cancelCounter: cancelCounter)
                let counter = handlerCounter
                progress.cancellationHandler = {
                    counter.increment()
                    _ = completionHandler
                }
                weakRef.value = progress
                if exceedsQuota {
                    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(10)) { [weak progress] in
                        progress?.totalUnitCount = Int64(ShareExtensionAdapter.maximumImageBytes + 4096)
                    }
                }
                return progress
            }
        }

        @MainActor
        func runCycleLoad(exceedsQuota: Bool) async -> (WeakProgressRef, CancelCounter, CancelCounter) {
            let weakRef = WeakProgressRef()
            let cancelCounter = CancelCounter()
            let handlerCounter = CancelCounter()
            let item = NSExtensionItem()
            item.attachments = [CycleTestProvider(
                weakRef: weakRef,
                cancelCounter: cancelCounter,
                handlerCounter: handlerCounter,
                exceedsQuota: exceedsQuota
            )]
            let batch = await ShareExtensionAdapter.stagedPayloads(
                from: [item],
                providerLoadTimeout: exceedsQuota ? .seconds(5) : .milliseconds(20)
            )
            defer { batch.cleanup() }
            #expect(batch.payloads.isEmpty)
            #expect(batch.rejectedCount == 1)
            #expect(batch.firstRejection == (exceedsQuota ? .payloadTooLarge : .providerTimedOut))
            return (weakRef, cancelCounter, handlerCounter)
        }

        let (timeoutWeakRef, timeoutCancelCounter, timeoutHandlerCounter) = await runCycleLoad(exceedsQuota: false)
        let (quotaWeakRef, quotaCancelCounter, quotaHandlerCounter) = await runCycleLoad(exceedsQuota: true)

        for _ in 0..<50 {
            if timeoutHandlerCounter.count == 1 && quotaHandlerCounter.count == 1 && timeoutWeakRef.value == nil && quotaWeakRef.value == nil {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(timeoutCancelCounter.count == 1)
        #expect(timeoutHandlerCounter.count == 1)
        #expect(timeoutWeakRef.value == nil)
        #expect(quotaCancelCounter.count == 1)
        #expect(quotaHandlerCounter.count == 1)
        #expect(quotaWeakRef.value == nil)
    }
}

private func syncCancelSyncCancelled(_ progress: Progress) -> Bool {
    progress.isCancelled
}
