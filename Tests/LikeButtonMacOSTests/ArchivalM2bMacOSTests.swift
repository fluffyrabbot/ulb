// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
import LikeButtonHost
@testable import LikeButtonMacOS
import Testing

/// M2b macOS tests:
/// - Safe `SubjectStack` default Delete (`H9`): never sweeps read-only library items or un-owned
///   hand-placed files inside mixed stacks
/// - `History.move` copies read-only library items into primary reaction folders without mutating source
@MainActor
@Suite struct ArchivalM2bMacOSTests {
    @Test func mixedSubjectStackDeleteProtectsReadOnlyLibraryItemsAndCopiesOutSafely() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)
        let love = try #require(temporary.store.reactions().dropFirst().first)

        // Mount an external read-only library containing a yt-dlp video + .info.json for a YouTube URL.
        let libRoot = temporary.directory.appending(path: "VideoLib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libRoot, withIntermediateDirectories: true)
        let videoURL = libRoot.appending(path: "talk.mp4")
        let infoURL = libRoot.appending(path: "talk.info.json")
        try Data("mp4-payload".utf8).write(to: videoURL)
        let ytdlp = """
        {
          "extractor": "youtube",
          "id": "abc123XYZ00",
          "title": "Systems Talk",
          "webpage_url": "https://www.youtube.com/watch?v=abc123XYZ00",
          "upload_date": "20240201"
        }
        """
        try Data(ytdlp.utf8).write(to: infoURL)

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        _ = try bindingStore.attachLibrary(
            directory: libRoot,
            to: storeID,
            primaryStoreDirectory: temporary.store.rootDirectory,
            projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)]
        )

        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: nil,
            rootBindingStore: bindingStore
        )

        // Save a primary .webloc link to the SAME YouTube video at a newer date so both stack together!
        let savedLink = try store.save(
            Capture(content: .link(URL(string: "https://www.youtube.com/watch?v=abc123XYZ00")!), title: "Systems Talk"),
            reaction: like,
            method: .browserExtension,
            date: Date()
        )

        let history = History(store: store)
        await history.waitUntilShown()

        // The primary link and mounted yt-dlp video collapse into ONE visual SubjectStack cell.
        #expect(history.visibleItems.count == 1)
        let cover = try #require(history.visibleItems.first)
        #expect(cover.id == savedLink.id)
        let stack = try #require(history.stack(of: cover))
        #expect(stack.items.count == 2)

        // Safe SubjectStack delete (`H9`): removableItems contains ONLY the writable primary link,
        // NEVER the read-only mounted library video!
        let removable = history.removableItems(for: [cover])
        #expect(removable.map(\.id) == [savedLink.id])
        #expect(HistoryActions.moveToTrashTitle(of: [cover], in: history) == "Move to Trash")

        // Removing the cover deletes ONLY the primary link; the library video and sidecar remain intact!
        try await history.remove([cover])
        await history.waitUntilShown()
        #expect(FileManager.default.fileExists(atPath: videoURL.nativePath))
        #expect(FileManager.default.fileExists(atPath: infoURL.nativePath))

        // Now the mounted library video itself is the sole visible item: cannot be trashed, CAN be copied out!
        #expect(history.visibleItems.count == 1)
        let remainingVideo = try #require(history.visibleItems.first)
        #expect(!history.canDelete(remainingVideo))
        #expect(history.removableItems(for: [remainingVideo]).isEmpty)

        try await history.move([remainingVideo], to: love.id)
        await history.waitUntilShown()
        #expect(FileManager.default.fileExists(atPath: videoURL.nativePath))
        let primaryLoveFiles = try FileManager.default.contentsOfDirectory(atPath: store.folder(of: love).nativePath)
        #expect(primaryLoveFiles.contains { $0.contains("talk") && $0.hasSuffix(".mp4") })
    }

    @Test func mixedStackContainingHandPlacedFileRestrictsDefaultDeleteToCoverSaveOnly() async throws {
        let temporary = try TemporaryStore()
        let like = try #require(temporary.store.reactions().first)
        let love = try #require(temporary.store.reactions().dropFirst().first)
        let url = URL(string: "https://example.com/shared-article")!

        // Hand-placed .webloc in `love` (provenance.method == nil) at an earlier time.
        let handPlacedURL = temporary.store.folder(of: love).appending(path: "hand-placed.webloc")
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["URL": url.absoluteString],
            format: .xml,
            options: 0
        )
        try plist.write(to: handPlacedURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3600)],
            ofItemAtPath: handPlacedURL.nativePath
        )

        // Newer ULB browser capture of the same URL in `like`.
        // Offset well past APFS's sub-millisecond `addedToDirectoryDate` fallback used for
        // `hand-placed.webloc` (which `setAttributes([.modificationDate: ...])` leaves untouched).
        let captured = try temporary.store.save(
            Capture(content: .link(url), title: "Article"),
            reaction: like,
            method: .browserExtension,
            date: Date(timeIntervalSinceNow: 60)
        )

        let history = History(store: temporary.store)
        await history.waitUntilShown()
        #expect(history.visibleItems.count == 1)
        let cover = try #require(history.visibleItems.first)
        #expect(cover.id == captured.id)
        #expect(history.stack(of: cover)?.items.count == 2)

        // Mixed stack (contains hand-placed file without ULB capture provenance): default Delete
        // removes ONLY the cover save, protecting the hand-placed file!
        let removable = history.removableItems(for: [cover])
        #expect(removable.map(\.id) == [captured.id])
    }
}
