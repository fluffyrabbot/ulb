// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
import LikeButtonHost
@testable import LikeButtonMacOS
import Testing

/// M2a macOS tests:
/// - `PreviewSafety` excludes `.html`/`.htm`/`.xhtml`/`.mhtml`/`.webarchive` from Quick Look
///   (`HistoryWindow.previewFiles`) and `ThumbnailLoader`
/// - `ReactionCatalog` manages unlimited Archive-Only buckets while capping `buttonReactions` at 9
@MainActor
@Suite struct ArchivalM2aMacOSTests {
    @Test func previewSafetyExcludesActiveWebFormatsFromQuickLookAndThumbnails() async throws {
        let temporary = try TemporaryStore()
        let like = try #require(temporary.store.reactions().first)
        let folder = temporary.store.folder(of: like)

        let htmlURL = folder.appending(path: "page.html")
        let webarchiveURL = folder.appending(path: "saved.webarchive")
        let pdfURL = folder.appending(path: "manual.pdf")
        try Data("<html><script>alert(1)</script></html>".utf8).write(to: htmlURL)
        try Data("bplist00".utf8).write(to: webarchiveURL)
        try Data("%PDF-1.4\n".utf8).write(to: pdfURL)

        let snapshot = temporary.store.snapshot()
        let htmlItem = try #require(snapshot.items.first { $0.id.rawValue.hasSuffix("/page.html") })
        let webarchiveItem = try #require(snapshot.items.first { $0.id.rawValue.hasSuffix("/saved.webarchive") })
        let pdfItem = try #require(snapshot.items.first { $0.id.rawValue.hasSuffix("/manual.pdf") })

        #expect(PreviewSafety.isExcludedFromSystemPreview(item: htmlItem))
        #expect(PreviewSafety.isExcludedFromSystemPreview(item: webarchiveItem))
        #expect(!PreviewSafety.isExcludedFromSystemPreview(item: pdfItem))

        // HistoryWindow Quick Look helper must omit .html and .webarchive while retaining .pdf.
        let previewFiles = HistoryWindow.previewFiles(
            for: [htmlItem, webarchiveItem, pdfItem],
            in: temporary.store
        )
        #expect(previewFiles.count == 1)
        #expect(previewFiles.first?.lastPathComponent == "manual.pdf")

        // ThumbnailLoader must mark excluded web formats unavailable and never invoke its generator on them.
        var generatedFiles: [String] = []
        let loader = ThumbnailLoader(generate: { file, _, _ in
            generatedFiles.append(file.lastPathComponent)
            return nil
        })
        if case .unavailable = loader.lookup(of: htmlURL, side: 120, scale: 2).state {
            // expected
        } else {
            Issue.record("Expected .unavailable for page.html")
        }
        if case .unavailable = loader.lookup(of: webarchiveURL, side: 120, scale: 2).state {
            // expected
        } else {
            Issue.record("Expected .unavailable for saved.webarchive")
        }
        if case .miss = loader.lookup(of: pdfURL, side: 120, scale: 2).state {
            // expected
        } else {
            Issue.record("Expected .miss for manual.pdf")
        }
        _ = await loader.load(of: htmlURL, side: 120, scale: 2)
        _ = await loader.load(of: webarchiveURL, side: 120, scale: 2)
        _ = await loader.load(of: pdfURL, side: 120, scale: 2)
        #expect(generatedFiles == ["manual.pdf"])
    }

    @Test func reactionCatalogSupportsUnlimitedArchiveOnlyBucketsAlongsideNineButtonSlots() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)

        while catalog.buttonReactions.count < Reaction.maximumCount {
            #expect(catalog.addReaction() != nil)
        }
        #expect(catalog.buttonReactions.count == Reaction.maximumCount)
        #expect(catalog.archiveOnlyReactions.isEmpty)

        // Adding a 10th pinned reaction is rejected, while adding Archive-Only buckets succeeds.
        #expect(catalog.addReaction() == nil)
        #expect(catalog.lastProblem != nil)

        let bucket = try #require(catalog.addReaction(archiveOnly: true))
        #expect(bucket.isArchiveOnly)
        #expect(catalog.lastProblem == nil)
        #expect(catalog.buttonReactions.count == Reaction.maximumCount)
        #expect(catalog.archiveOnlyReactions.map(\.id) == [bucket.id])
        #expect(catalog.reactions.count == Reaction.maximumCount + 1)

        // Unpinning one button reaction frees a slot so the archive-only bucket can be pinned.
        let firstPinned = try #require(catalog.buttonReactions.first)
        catalog.setArchiveOnly(true, of: firstPinned)
        #expect(catalog.buttonReactions.count == Reaction.maximumCount - 1)
        catalog.setArchiveOnly(false, of: bucket)
        #expect(catalog.buttonReactions.count == Reaction.maximumCount)
        #expect(catalog.buttonReactions.contains(where: { $0.id == bucket.id }))
    }
}
