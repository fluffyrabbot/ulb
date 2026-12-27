// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import ImageIO
import LikeButtonCore
import LikeButtonHost
import LikeButtonShare
import UniformTypeIdentifiers
@testable import UniversalLikeButtoniOS
import XCTest

final class IOSShareAndBookmarkTests: XCTestCase {
    private var temporaryDirectory: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appending(path: "ulb-ios-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defaultsSuiteName = "com.memorysynchub.universal-like-button.ios.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: temporaryDirectory)
    }

    func testStoreBookmarkRoundTripAndFallback() throws {
        let fallback = temporaryDirectory.appending(path: "Fallback", directoryHint: .isDirectory)
        let initial = try StoreBookmark.resolveStore(defaults: defaults, fallbackDirectory: fallback)
        defer { initial.endAccess() }
        XCTAssertFalse(initial.isCustomFolder)
        XCTAssertEqual(initial.directory.standardizedFileURL, fallback.standardizedFileURL)

        let chosen = temporaryDirectory.appending(path: "CustomStore", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        try StoreBookmark.saveSelection(chosen, defaults: defaults)

        let resolved = try StoreBookmark.resolveStore(defaults: defaults, fallbackDirectory: fallback)
        defer { resolved.endAccess() }
        XCTAssertTrue(resolved.isCustomFolder)
        XCTAssertEqual(resolved.directory.resolvingSymlinksInPath(), chosen.resolvingSymlinksInPath())
        XCTAssertEqual(resolved.displayName, "CustomStore")

        StoreBookmark.clearSelection(defaults: defaults)
        let reset = try StoreBookmark.resolveStore(defaults: defaults, fallbackDirectory: fallback)
        defer { reset.endAccess() }
        XCTAssertFalse(reset.isCustomFolder)
    }

    func testLostOrCorruptBookmarkFailsLoudInsteadOfSilentLocalFallback() throws {
        let fallback = temporaryDirectory.appending(path: "Fallback", directoryHint: .isDirectory)
        defaults.set(Data("corrupt-bookmark-data".utf8), forKey: "storeFolderBookmark")
        defaults.set("My iCloud Archive", forKey: "storeFolderBookmarkName")

        switch StoreBookmark.resolveStoreStatus(defaults: defaults, fallbackDirectory: fallback) {
        case .available:
            XCTFail("Corrupt saved bookmark must not silently fall back to the on-device folder")
        case .unavailableBookmark(let savedName, let reason):
            XCTAssertEqual(savedName, "My iCloud Archive")
            XCTAssertFalse(reason.isEmpty)
        }

        XCTAssertThrowsError(try StoreBookmark.resolveStore(defaults: defaults, fallbackDirectory: fallback))
    }

    func testShareExtractorExtractsAndSavesCompoundRetailShare() async throws {
        let storeDir = temporaryDirectory.appending(path: "Store", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        let store = ItemStore(rootDirectory: storeDir)
        let reactions = try store.prepareReactions()
        let reaction = try XCTUnwrap(reactions.first)

        let pngData = makeOneByOnePNG()
        let item = NSExtensionItem()
        item.attributedTitle = NSAttributedString(string: "Check out this product: Cast Iron Skillet")
        item.attributedContentText = NSAttributedString(string: "https://a.co/d/example123")
        item.attachments = [
            NSItemProvider(item: pngData as NSData, typeIdentifier: UTType.png.identifier),
            NSItemProvider(item: URL(string: "https://a.co/d/example123")! as NSURL, typeIdentifier: UTType.url.identifier),
        ]

        let batch = await IOSShareExtractor.extract(from: [item])
        XCTAssertEqual(batch.payloads.count, 1)
        XCTAssertEqual(batch.rejectedCount, 0)

        let outcome = await batch.save(
            to: reaction,
            in: store,
            resolveShortlink: { _ in
                URL(string: "https://www.amazon.com/dp/B00006JSUA?utm_source=share&ref=cm_sw_r")
            }
        )
        XCTAssertEqual(outcome.failedCount, 0)
        XCTAssertEqual(outcome.savedItems.count, 1)
        let saved = try XCTUnwrap(outcome.savedItems.first)
        XCTAssertEqual(saved.provenance.method, .shareSheet)
        XCTAssertEqual(saved.provenance.pageURL?.absoluteString, "https://www.amazon.com/dp/B00006JSUA")
    }

    func testShareExtractorDropsCredentialedAddressesAndCountsAttachmentsPastTheLimit() async throws {
        let item = NSExtensionItem()
        item.attachments = [
            NSItemProvider(item: URL(string: "https://user:secret@shop.example/products/coat")! as NSURL, typeIdentifier: UTType.url.identifier),
        ] + (0..<ShareLimits.maximumAttachments).map { index in
            NSItemProvider(item: URL(string: "https://shop.example/item-\(index)")! as NSURL, typeIdentifier: UTType.url.identifier)
        }

        let batch = await IOSShareExtractor.extract(from: [item])
        defer { batch.cleanup() }
        let urls = batch.payloads.flatMap(\.urls)
        XCTAssertEqual(urls.count, ShareLimits.maximumAttachments - 1)
        XCTAssertFalse(urls.contains { $0.user() != nil })
        XCTAssertEqual(batch.rejectedCount, 1)
        XCTAssertEqual(batch.firstRejection, .payloadTooLarge)
    }

    func testShareExtractorRejectsSymlinkFileAttachment() async throws {
        let target = temporaryDirectory.appending(path: "secret.txt")
        try Data("secret".utf8).write(to: target)
        let link = temporaryDirectory.appending(path: "symlink.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let item = NSExtensionItem()
        item.attachments = [
            NSItemProvider(item: link as NSURL, typeIdentifier: UTType.url.identifier),
        ]

        let batch = await IOSShareExtractor.extract(from: [item])
        defer { batch.cleanup() }
        XCTAssertTrue(batch.payloads.isEmpty)
        XCTAssertEqual(batch.rejectedCount, 1)
        XCTAssertEqual(batch.firstRejection, .fileUnreadable)

        let fileProvider = NSItemProvider()
        fileProvider.registerFileRepresentation(
            forTypeIdentifier: UTType.data.identifier,
            fileOptions: [],
            visibility: .all
        ) { completion in
            completion(link, false, nil)
            return nil
        }
        let fileItem = NSExtensionItem()
        fileItem.attachments = [fileProvider]
        let fileBatch = await IOSShareExtractor.extract(from: [fileItem])
        defer { fileBatch.cleanup() }
        XCTAssertTrue(fileBatch.payloads.isEmpty)
        XCTAssertEqual(fileBatch.rejectedCount, 1)
        XCTAssertEqual(fileBatch.firstRejection, .fileUnreadable)
    }

    func testButtonReactionsExcludeExternalFoldersAndListedCountMatchesQueryService() throws {
        let storeDir = temporaryDirectory.appending(path: "FilteredStore", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        let store = ItemStore(rootDirectory: storeDir)
        let reactions = try store.prepareReactions()
        let buttonReaction = try XCTUnwrap(reactions.first)
        let postURL = try XCTUnwrap(URL(string: "https://x.com/ada/status/999"))

        let subject = try XCTUnwrap(ExternalReaction.likeOnX.subject(at: postURL))
        let recorded = try store.record(.likeOnX, givenTo: subject, title: "Post", pageURL: postURL)
        let externalItem = try XCTUnwrap(recorded.first)
        _ = try store.copy(externalItem, to: buttonReaction.id)

        let snapshot = store.snapshot(preparing: false)
        let buttonOnly = StoreBookmark.buttonReactions(from: snapshot.reactions)
        XCTAssertFalse(buttonOnly.isEmpty)
        XCTAssertTrue(buttonOnly.allSatisfy { !$0.isExternal })

        let externalOnly = snapshot.reactions.filter(\.isExternal)
        XCTAssertFalse(externalOnly.isEmpty)
        XCTAssertEqual(StoreBookmark.buttonReactions(from: externalOnly), externalOnly)

        let queriedAll = QueryService().items(matching: ItemQuery(), in: snapshot)
        XCTAssertEqual(snapshot.items.count, 2)
        XCTAssertEqual(queriedAll.count, 1)
        XCTAssertEqual(StoreViewModel.listedItemCount(in: snapshot), queriedAll.count)
    }

    func testSafariWebExtensionBridgeSavesToExplicitIOSStore() async throws {
        let storeDir = temporaryDirectory.appending(path: "SafariStore", directoryHint: .isDirectory)
        let settingsFile = temporaryDirectory.appending(path: "settings.json")
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        let store = ItemStore(rootDirectory: storeDir)
        let reactions = try store.prepareReactions()
        let reaction = try XCTUnwrap(reactions.first)

        let bridge = SafariWebExtensionBridge(storeDirectory: storeDir, settingsFile: settingsFile)
        let listReply = await bridge.handle(message: [
            "version": 2,
            "action": "list-reactions",
        ])
        XCTAssertEqual(listReply["ok"] as? Bool, true)

        let saveReply = await bridge.handle(message: [
            "version": 2,
            "action": "save",
            "reaction": reaction.id.rawValue,
            "kind": "link",
            "url": "https://example.com/ios-safari",
            "title": "iOS Safari Link",
        ])
        XCTAssertEqual(saveReply["ok"] as? Bool, true)

        let savedItems = try store.items()
        XCTAssertEqual(savedItems.count, 1)
        XCTAssertEqual(savedItems.first?.provenance.application?.identifier, "com.apple.Safari")
    }

    private func makeOneByOnePNG() -> Data {
        Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
    }
}
