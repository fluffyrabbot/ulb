import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct ArchiveImportTests {
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func parsesNetscapeBookmarksXLikesGitHubStarsAndBlueskyLikes() throws {
        let html = """
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <DL><p>
              <DT><A HREF="https://swift.org/?utm_source=hn" ADD_DATE="1800000000">Swift &amp; Friends</A>
              <DT><A HREF="javascript:void(0)" ADD_DATE="1800000000">Ignore Bookmarklet</A>
            </DL><p>
            """
        let bookmarks = try NetscapeBookmarkParser.parse(Data(html.utf8))
        #expect(bookmarks.count == 1)
        #expect(bookmarks[0].title == "Swift & Friends")
        #expect(bookmarks[0].canonicalURL == "https://swift.org/")
        #expect(bookmarks[0].captureDate == start)

        let xJS = """
            window.YTD.like.part0 = [
              {
                "like": {
                  "tweetId": "1234567890",
                  "fullText": "Local-first archives outlive platforms.",
                  "expandedUrl": "https://x.com/user/status/1234567890"
                }
              }
            ];
            """
        let xEntries = try XLikeArchiveParser.parse(Data(xJS.utf8), defaultDate: start)
        #expect(xEntries.count == 1)
        #expect(xEntries[0].externalReaction == .likeOnX)
        #expect(xEntries[0].subjectKey == "1234567890")
        #expect(xEntries[0].text == "Local-first archives outlive platforms.")

        let ghJSON = """
            [
              {
                "starred_at": "2027-01-15T08:00:00Z",
                "repo": {
                  "full_name": "apple/swift",
                  "html_url": "https://github.com/apple/swift",
                  "description": "The Swift Programming Language"
                }
              }
            ]
            """
        let ghEntries = try GitHubStarsParser.parse(Data(ghJSON.utf8))
        #expect(ghEntries.count == 1)
        #expect(ghEntries[0].externalReaction == .starOnGitHub)
        #expect(ghEntries[0].subjectKey == "apple/swift")
        #expect(ghEntries[0].title == "apple/swift — The Swift Programming Language")

        let bskyJSON = """
            {
              "feed": [
                {
                  "post": {
                    "uri": "at://did:plc:abc123/app.bsky.feed.post/3l5xyz",
                    "author": { "did": "did:plc:abc123", "handle": "alice.bsky.social" },
                    "record": { "text": "Hello Bluesky vault", "createdAt": "2027-01-15T08:00:00.000Z" }
                  }
                }
              ]
            }
            """
        let bskyEntries = try BlueskyLikesParser.parse(Data(bskyJSON.utf8))
        #expect(bskyEntries.count == 1)
        #expect(bskyEntries[0].externalReaction == .likeOnBluesky)
        #expect(bskyEntries[0].subjectKey == "alice.bsky.social/3l5xyz")
        #expect(bskyEntries[0].text == "Hello Bluesky vault")
    }

    @Test func deduplicatesAcrossMovedFoldersTrackingParamsAndReImports() throws {
        let temporary = try TemporaryStore()
        let post = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/999")!, key: "999")
        let recorded = try #require(try temporary.store.record(.likeOnX, givenTo: post, title: "NASA post", date: start).first)
        // User filed the external record into Love — deduplication must still recognize key "999".
        _ = try temporary.store.move(recorded, to: love.id)
        _ = try temporary.store.save(
            Capture(content: .link(URL(string: "https://www.example.com/article/")!)),
            reaction: like, method: .drop, date: start
        )

        let entries = [
            ImportedEntry(
                externalReaction: .likeOnX,
                subjectKey: "999",
                url: URL(string: "https://twitter.com/NASA/status/999")!,
                title: "Duplicate X",
                text: "Duplicate X text",
                captureDate: start,
                sourceName: "x-like.js"
            ),
            ImportedEntry(
                url: URL(string: "https://example.com/article?utm_source=rss&fbclid=xyz")!,
                title: "Tracking param duplicate",
                captureDate: start,
                sourceName: "bookmarks"
            ),
            ImportedEntry(
                url: URL(string: "https://example.com/fresh-one")!,
                title: "Fresh Bookmark",
                captureDate: start.addingTimeInterval(60),
                sourceName: "bookmarks"
            ),
            ImportedEntry(
                url: URL(string: "https://example.com/fresh-one?utm_medium=email")!,
                title: "In-batch duplicate",
                captureDate: start.addingTimeInterval(120),
                sourceName: "bookmarks"
            ),
        ]

        let coordinator = ArchiveImportCoordinator()
        let dryRun = coordinator.preview(entries: entries, in: temporary.store)
        #expect(dryRun.totalCandidates == 4)
        #expect(dryRun.importedCount == 1)
        #expect(dryRun.skippedDuplicateCount == 3)
        #expect(dryRun.importedItemIDs.isEmpty)

        let realRun = try coordinator.run(entries: entries, in: temporary.store)
        #expect(realRun.importedCount == 1)
        #expect(realRun.skippedDuplicateCount == 3)
        #expect(realRun.importedItemIDs.count == 1)
        let saved = try #require(temporary.store.item(id: realRun.importedItemIDs[0])?.item)
        #expect(saved.provenance.method == .archiveImport)

        let rerun = try coordinator.run(entries: entries, in: temporary.store)
        #expect(rerun.importedCount == 0)
        #expect(rerun.skippedDuplicateCount == 4)
    }

    @Test func capsAtLimitDoesNotBridgeSessionsAndHandlesNameCollisionFallback() throws {
        let temporary = try TemporaryStore()
        var entries: [ImportedEntry] = []
        for index in 0..<60 {
            entries.append(ImportedEntry(
                url: URL(string: "https://example.com/item/\(index)")!,
                title: "Item \(index)",
                captureDate: start.addingTimeInterval(Double(index)),
                sourceName: "bookmarks"
            ))
        }

        let coordinator = ArchiveImportCoordinator()
        let limited = try coordinator.run(
            entries: entries,
            in: temporary.store,
            options: ImportOptions(destinationReactionID: like.id, itemLimit: ArchiveImportCoordinator.freeSampleLimit)
        )
        #expect(limited.importedCount == ArchiveImportCoordinator.freeSampleLimit)
        #expect(limited.wasCappedByLimit)

        // Archive import items never bridge live saves into one sitting.
        let liveBefore = try temporary.store.save(Capture(content: .text("before")), reaction: like, method: .drop, date: start)
        let importedBetween = try temporary.store.save(
            Capture(content: .link(URL(string: "https://imported.example/post")!)),
            reaction: like, method: .archiveImport, date: start.addingTimeInterval(600)
        )
        let liveAfter = try temporary.store.save(Capture(content: .text("after")), reaction: like, method: .drop, date: start.addingTimeInterval(1200))
        let sessions = SessionClustering.sessions(of: [liveAfter, importedBetween, liveBefore])
        #expect(sessions[liveBefore.id] != sessions[liveAfter.id])
        #expect(sessions[importedBetween.id]?.duration == 0)

        // UniqueNameAllocator UUID fallback after small maximumAttempts exhaustion.
        let stagingDir = temporary.directory.appending(path: "allocator-test", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        var placedURLs: [URL] = []
        for index in 0..<5 {
            let src = temporary.directory.appending(path: "src-\(index).txt")
            try Data("hello".utf8).write(to: src)
            placedURLs.append(try UniqueNameAllocator.place(src, in: stagingDir, stem: "same", fileExtension: "txt", maximumAttempts: 2))
        }
        #expect(Set(placedURLs.map(\.lastPathComponent)).count == 5)
    }
}
