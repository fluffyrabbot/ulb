import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct ArchiveImportTests {
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func deduplicatesAcrossLockedBatchesAndRetriesFailedEntries() throws {
        let temporary = try TemporaryStore()
        let entries = try (1...65).map { number in
            try #require(ImportedEntry(
                recording: .likeOnX, at: URL(string: "https://x.com/user/status/\(number)")!,
                title: "Post \(number)", captureDate: start
            ))
        }
        let retryURL = URL(string: "https://example.com/retry%0A")!
        // Link files reject percent-encoded control characters. Saving text with that
        // URL as provenance succeeds, so the failed placement must leave the key free.
        let failing = ImportedEntry(url: retryURL, title: "Rejected link", captureDate: start)
        let retry = ImportedEntry(url: retryURL, title: "Retry", text: "Archived text", captureDate: start)
        let archive = ParsedArchive(entries: [failing, retry] + entries + [entries[0]])

        let report = try ArchiveImportCoordinator().run(archive, in: temporary.store)
        #expect(report.importedCount == 66)
        #expect(report.skippedDuplicateCount == 1)
        #expect(report.failures.count == 1)
        #expect(try temporary.store.items().count == 66)
    }

    @Test func blueskyFeedImportUsesTheRepositoryFromThePostURI() throws {
        let data = Data("""
            {"feed":[{"post":{"uri":"at://did:plc:original/app.bsky.feed.post/same",
            "author":{"handle":"named.bsky.social","did":"did:plc:other"}}}]}
            """.utf8)
        let archive = try BlueskyLikesParser.parse(data)
        let entry = try #require(archive.entries.first)
        #expect(entry.external?.subject.key == "did:plc:original/same")
    }

    @Test func parsesNetscapeBookmarksXLikesGitHubStarsAndBlueskyLikes() throws {
        let html = """
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <DL><p>
              <DT><A HREF="https://swift.org/?utm_source=hn" ADD_DATE="1800000000">Swift &amp; Friends</A>
              <DT><A HREF="javascript:void(0)" ADD_DATE="1800000000">Ignore Bookmarklet</A>
            </DL><p>
            """
        let bookmarkArchive = try NetscapeBookmarkParser.parse(Data(html.utf8))
        let bookmarks = bookmarkArchive.entries
        #expect(bookmarks.count == 1)
        #expect(bookmarkArchive.leftOutCount == 1)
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
        let xEntries = try XLikeArchiveParser.parse(Data(xJS.utf8), defaultDate: start).entries
        #expect(xEntries.count == 1)
        #expect(xEntries[0].external?.reaction == .likeOnX)
        #expect(xEntries[0].external?.subject.key == "1234567890")
        #expect(xEntries[0].url?.absoluteString == "https://x.com/user/status/1234567890")
        // A number given before X numbered posts by time says no date.
        #expect(xEntries[0].captureDate == start)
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
        let ghEntries = try GitHubStarsParser.parse(Data(ghJSON.utf8)).entries
        #expect(ghEntries.count == 1)
        #expect(ghEntries[0].external?.reaction == .starOnGitHub)
        #expect(ghEntries[0].external?.subject.key == "apple/swift")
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
        let bskyEntries = try BlueskyLikesParser.parse(Data(bskyJSON.utf8)).entries
        #expect(bskyEntries.count == 1)
        #expect(bskyEntries[0].external?.reaction == .likeOnBluesky)
        #expect(bskyEntries[0].external?.subject.key == "did:plc:abc123/3l5xyz")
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

        let entries = ParsedArchive(entries: [
            try #require(ImportedEntry(
                recording: .likeOnX,
                at: URL(string: "https://twitter.com/NASA/status/999")!,
                title: "Duplicate X",
                text: "Duplicate X text",
                captureDate: start
            )),
            ImportedEntry(
                url: URL(string: "https://example.com/article?utm_source=rss&fbclid=xyz")!,
                title: "Tracking param duplicate",
                captureDate: start
            ),
            ImportedEntry(
                url: URL(string: "https://example.com/fresh-one")!,
                title: "Fresh Bookmark",
                captureDate: start.addingTimeInterval(60)
            ),
            ImportedEntry(
                url: URL(string: "https://example.com/fresh-one?utm_medium=email")!,
                title: "In-batch duplicate",
                captureDate: start.addingTimeInterval(120)
            ),
        ])

        let coordinator = ArchiveImportCoordinator()
        let dryRun = try coordinator.run(entries, in: temporary.store, dryRun: true)
        #expect(dryRun.totalCandidates == 4)
        #expect(dryRun.importedCount == 1)
        #expect(dryRun.skippedDuplicateCount == 3)
        #expect(dryRun.importedItemIDs.isEmpty)

        let realRun = try coordinator.run(entries, in: temporary.store)
        #expect(realRun.importedCount == 1)
        #expect(realRun.skippedDuplicateCount == 3)
        #expect(realRun.importedItemIDs.count == 1)
        let saved = try #require(temporary.store.item(id: realRun.importedItemIDs[0])?.item)
        #expect(saved.provenance.method == .archiveImport)

        let rerun = try coordinator.run(entries, in: temporary.store)
        #expect(rerun.importedCount == 0)
        #expect(rerun.skippedDuplicateCount == 4)
    }

    @Test func importedItemsDoNotBridgeSittingsAndCollidingNamesFallBack() throws {
        let temporary = try TemporaryStore()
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

    @Test func aStarRecordedInTheBrowserIsFoundWhateverTheCaseOfItsName() throws {
        let temporary = try TemporaryStore()
        let repository = try #require(ExternalReaction.starOnGitHub.subject(at: URL(string: "https://github.com/SwiftUIX/SwiftUIX")!))
        try temporary.store.record(.starOnGitHub, givenTo: repository, title: "SwiftUIX", date: start)
        let stars = """
            [{ "repo": { "full_name": "SwiftUIX/SwiftUIX", "html_url": "https://github.com/swiftuix/swiftuix" } }]
            """
        let archive = try GitHubStarsParser.parse(Data(stars.utf8), defaultDate: start)

        let report = try ArchiveImportCoordinator().run(archive, in: temporary.store)
        #expect(report.importedCount == 0)
        #expect(report.skippedDuplicateCount == 1)

        // Saving a URL manually under a button reaction does not prevent importing its GitHub Star record.
        _ = try temporary.store.save(
            Capture(content: .link(URL(string: "https://github.com/apple/swift")!)),
            reaction: like,
            method: .drop,
            date: start
        )
        let appleStar = try GitHubStarsParser.parse(
            Data(#"[{"repo":{"full_name":"apple/swift","html_url":"https://github.com/apple/swift"}}]"#.utf8),
            defaultDate: start
        )
        let starReport = try ArchiveImportCoordinator().run(appleStar, in: temporary.store)
        #expect(starReport.importedCount == 1)
    }

    @Test func aReactionOnASiteIsImportedIntoItsFolderAsTheBrowserRecordsIt() throws {
        let temporary = try TemporaryStore()
        let likes = """
            [{ "like": { "tweetId": "1585841080431321088", "fullText": "Words of the post", "expandedUrl": "https://twitter.com/NASA/status/1585841080431321088" } }]
            """
        let archive = try XLikeArchiveParser.parse(Data(likes.utf8), defaultDate: start)
        let entry = try #require(archive.entries.first)
        // The post's number says when it was posted.
        #expect(abs(entry.captureDate.timeIntervalSince1970 - 1_666_928_951.734) < 0.001)

        let report = try ArchiveImportCoordinator().run(archive, in: temporary.store)
        #expect(report.importedCount == 1)
        let saved = try #require(temporary.store.item(id: report.importedItemIDs[0])?.item)
        #expect(saved.provenance.method == .archiveImport)
        #expect(saved.provenance.externalReaction == ExternalReaction.likeOnX.rawValue)
        #expect(saved.provenance.pageURL?.absoluteString == "https://x.com/NASA/status/1585841080431321088")
        #expect(saved.reactionIdentifier == temporary.store.reaction(holding: .likeOnX)?.id)
        let post = try #require(entry.external?.subject)
        #expect(temporary.store.isOnRecord(post, of: .likeOnX))
    }

    @Test func recordsThatNameNoWebPageAreCountedAsLeftOut() throws {
        let stars = """
            [
              { "repo": { "full_name": "apple/swift", "html_url": "https://github.com/apple/swift" } },
              { "repo": { "full_name": "no/address" } },
              { "repo": { "full_name": "elsewhere/repo", "html_url": "https://example.com/elsewhere/repo" } }
            ]
            """
        let starArchive = try GitHubStarsParser.parse(Data(stars.utf8))
        #expect(starArchive.entries.compactMap(\.url?.absoluteString) == ["https://github.com/apple/swift"])
        #expect(starArchive.leftOutCount == 2)

        let likes = """
            [{ "like": { "fullText": "No number" } }, { "like": { "tweetId": "not-a-number" } }]
            """
        let likeArchive = try XLikeArchiveParser.parse(Data(likes.utf8))
        #expect(likeArchive.entries.isEmpty)
        #expect(likeArchive.leftOutCount == 2)

        let records = """
            { "records": [{ "value": { "subject": { "uri": "https://bsky.app/not-an-at-uri" } } }] }
            """
        let recordArchive = try BlueskyLikesParser.parse(Data(records.utf8))
        #expect(recordArchive.entries.isEmpty)
        #expect(recordArchive.leftOutCount == 1)
    }

    @Test func eachCharacterReferenceIsReadOnce() {
        #expect(NetscapeBookmarkParser.unescapeHTML("&amp;lt;b&amp;gt;") == "&lt;b&gt;")
        #expect(NetscapeBookmarkParser.unescapeHTML("Tom &amp; Jerry &#x41;&#66; &QUOT;") == "Tom & Jerry AB \"")
        #expect(NetscapeBookmarkParser.unescapeHTML("&unknown; & &#xZZ;") == "&unknown; & &#xZZ;")
    }

    @Test func preservesDistinctHashAndHashbangRoutesWhileDeduplicatingTrackingParams() throws {
        let html = """
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <DL><p>
              <DT><A HREF="https://shop.example/#/a">Product A</A>
              <DT><A HREF="https://shop.example/#/b">Product B</A>
              <DT><A HREF="https://shop.example/#!/a">Hashbang A</A>
              <DT><A HREF="https://shop.example/#!/b">Hashbang B</A>
              <DT><A HREF="https://www.shop.example/?utm_source=feed#/a?fbclid=xyz">Duplicate Route A</A>
              <DT><A HREF="https://shop.example/plain#section-1">Plain 1</A>
              <DT><A HREF="https://shop.example/plain?gclid=1#section-2">Plain 2</A>
            </DL><p>
            """
        let archive = try NetscapeBookmarkParser.parse(Data(html.utf8), defaultDate: start)
        #expect(archive.entries.count == 7)
        let temporary = try TemporaryStore()
        let coordinator = ArchiveImportCoordinator()

        let dryRun = try coordinator.run(archive, in: temporary.store, dryRun: true)
        #expect(dryRun.totalCandidates == 7)
        #expect(dryRun.importedCount == 5)
        #expect(dryRun.skippedDuplicateCount == 2)

        let commit = try coordinator.run(archive, in: temporary.store)
        #expect(commit.importedCount == 5)
        #expect(commit.skippedDuplicateCount == 2)
        let storedItems = try temporary.store.items()
        #expect(storedItems.count == 5)
        let subjects = Set(storedItems.map { SubjectKey(of: $0) })
        #expect(subjects.count == 5)
        #expect(subjects.contains(.address("https://shop.example/#/a")))
        #expect(subjects.contains(.address("https://shop.example/#/b")))
        #expect(subjects.contains(.address("https://shop.example/#!/a")))
        #expect(subjects.contains(.address("https://shop.example/#!/b")))
        #expect(subjects.contains(.address("https://shop.example/plain")))

        let repeatRun = try coordinator.run(archive, in: temporary.store)
        #expect(repeatRun.importedCount == 0)
        #expect(repeatRun.skippedDuplicateCount == 7)
    }

    @Test func anEntryThatCannotBeSavedIsReportedWithItsReason() throws {
        let temporary = try TemporaryStore()
        // A file where saves are staged, so no save can be made there, whatever the
        // process may write.
        try Data().write(to: temporary.store.incomingDirectory)
        let archive = ParsedArchive(entries: [ImportedEntry(url: URL(string: "https://example.com/page")!, captureDate: start)])

        let report = try ArchiveImportCoordinator().run(archive, in: temporary.store)
        #expect(report.importedCount == 0)
        #expect(report.failures.compactMap(\.url?.absoluteString) == ["https://example.com/page"])
        #expect(report.failures.first?.reason.isEmpty == false)
    }
}
