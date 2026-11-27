// SPDX-License-Identifier: MIT

import AppKit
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
            notifyHost: false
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

        let extracted = await ShareExtensionAdapter.payload(from: [unsafeItem])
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
}
