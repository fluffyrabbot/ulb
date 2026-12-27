// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite("Archival Campaign M4 (Layouts, Inert Web Extraction, Export Filters)")
struct ArchivalM4CoreTests {
    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "ulb-m4-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Per-bucket YYYY-MM and Site write layouts nest new saves, enable recursion, preserve display fields, and restore cleanly")
    func yearMonthAndSiteWriteLayoutsNestNewSavesAndEnableRecursiveReads() throws {
        let dir = try makeTempDir("layouts")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ItemStore(rootDirectory: dir, enableCatalogCache: false)
        let reactions = try store.prepareReactions()
        let first = try #require(reactions.first)
        let second = try #require(reactions.dropFirst().first)

        // Seed an unknown future key in `.reaction-display.json` before setting writeLayout.
        let displayFile = store.folder(of: first).appending(path: ".reaction-display.json")
        try Data(#"{"version":1,"futureCustomFlag":"keep-me"}"#.utf8).write(to: displayFile)

        try store.setWriteLayout(.yearMonth, of: first.id)
        try store.setWriteLayout(.bySite, of: second.id)

        let reloaded = store.reactions()
        let updatedFirst = try #require(reloaded.first(where: { $0.id == first.id }))
        let updatedSecond = try #require(reloaded.first(where: { $0.id == second.id }))
        #expect(updatedFirst.writeLayout == .yearMonth)
        #expect(updatedFirst.writeLayout.requiresRecursiveRead)
        #expect(updatedFirst.writeLayout.mixedVersionWarning != nil)
        #expect(updatedSecond.writeLayout == .bySite)
        #expect(BucketWriteLayout.flat.mixedVersionWarning == nil)

        // Confirm unknown future key survived the update.
        let displayText = try String(contentsOf: displayFile, encoding: .utf8)
        #expect(displayText.contains("futureCustomFlag"))
        #expect(displayText.contains("keep-me"))

        // Save into YYYY-MM bucket on a fixed date (2026-05-15).
        let calendar = Calendar(identifier: .gregorian)
        let fixedDate = try #require(calendar.date(from: DateComponents(year: 2026, month: 5, day: 15, hour: 10, minute: 30)))
        let savedMonthly = try store.save(
            Capture(content: .text("Monthly archival entry"), title: "May Log"),
            reaction: updatedFirst,
            method: .clipboard,
            date: fixedDate
        )
        let monthlyLocator = try #require(ItemLocator(itemID: savedMonthly.id))
        #expect(monthlyLocator.relativeComponents.count == 2)
        #expect(monthlyLocator.relativeComponents.first == "2026-05")
        #expect(FileManager.default.fileExists(atPath: store.fileURL(of: savedMonthly).path))

        // Lookup by ID, snapshot scan, and itemCount must all see the nested primary file.
        let foundMonthly = try #require(store.item(id: savedMonthly.id))
        #expect(foundMonthly.item.id == savedMonthly.id)
        #expect(try store.itemCount(of: updatedFirst) == 1)

        // Save into Site/ bucket: mobile.twitter.com canonicalizes to x.com, local note lands in Local/.
        let tweetURL = URL(string: "https://mobile.twitter.com/alice/status/999001")!
        let savedTweet = try store.save(
            Capture(content: .link(tweetURL), sourceURL: tweetURL, title: "Alice Post"),
            reaction: updatedSecond,
            method: .browserExtension,
            date: fixedDate
        )
        let savedLocal = try store.save(
            Capture(content: .text("Offline scratchpad"), title: "Scratch"),
            reaction: updatedSecond,
            method: .clipboard,
            date: fixedDate
        )
        let tweetLocator = try #require(ItemLocator(itemID: savedTweet.id))
        let localLocator = try #require(ItemLocator(itemID: savedLocal.id))
        #expect(tweetLocator.relativeComponents.first == "x.com")
        #expect(localLocator.relativeComponents.first == "Local")

        let snapshot = store.snapshot()
        let ids = Set(snapshot.items.map(\.id))
        #expect(ids.contains(savedMonthly.id))
        #expect(ids.contains(savedTweet.id))
        #expect(ids.contains(savedLocal.id))
        #expect(snapshot.isComplete)
        #expect(try store.itemCount(of: updatedSecond) == 2)

        // Removing and restoring a nested item places it back inside its original subfolder.
        let trashDir = try makeTempDir("trash")
        defer { try? FileManager.default.removeItem(at: trashDir) }
        let trashStore = ItemStore(
            rootDirectory: dir,
            moveToTrash: { url in
                let dest = trashDir.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)")
                try FileManager.default.moveItem(at: url, to: dest)
                return dest
            },
            enableCatalogCache: false
        )
        let trashed = try #require(try trashStore.remove(savedMonthly))
        #expect(!FileManager.default.fileExists(atPath: trashStore.fileURL(of: savedMonthly).path))
        let restored = try trashStore.restore(savedMonthly, from: trashed)
        #expect(restored.id == savedMonthly.id)
        #expect(FileManager.default.fileExists(atPath: trashStore.fileURL(of: restored).path))

        // Resetting back to flat on a bucket that STILL has nested subdirectories keeps
        // `readsRecursively = true` so previously nested items never disappear or collapse.
        try store.setWriteLayout(.flat, of: second.id)
        let afterFlatSwitch = try #require(store.reactions().first(where: { $0.id == second.id }))
        #expect(afterFlatSwitch.writeLayout == .flat)
        #expect(afterFlatSwitch.readsRecursively == true)
        let snapshotAfterFlat = store.snapshot()
        let idsAfterFlat = Set(snapshotAfterFlat.items.map(\.id))
        #expect(idsAfterFlat.contains(savedTweet.id))
        #expect(idsAfterFlat.contains(savedLocal.id))
        #expect(try store.itemCount(of: afterFlatSwitch) == 2)

        // Resetting back to flat on a bucket with NO nested subdirectories removes `.reaction-display.json`.
        let third = try #require(reactions.dropFirst(2).first)
        try store.setWriteLayout(.yearMonth, of: third.id)
        try store.setWriteLayout(.flat, of: third.id)
        let thirdDisplayFile = store.folder(of: third).appending(path: ".reaction-display.json")
        #expect(!FileManager.default.fileExists(atPath: thirdDisplayFile.path))
    }

    @Test("Naming presets format Date+Site+ID and Preserve Original Filename on new saves")
    func namingPresetsFormatDateSiteIDAndPreserveOriginalFilename() throws {
        let dir = try makeTempDir("naming")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ItemStore(rootDirectory: dir, enableCatalogCache: false)
        let reactions = try store.prepareReactions()
        let first = try #require(reactions.first)
        let second = try #require(reactions.dropFirst().first)

        try store.setNamingPreset(.dateAndSiteID, of: first.id)
        try store.setNamingPreset(.preserveOriginalFileName, of: second.id)

        let reloaded = store.reactions()
        let dateSiteReaction = try #require(reloaded.first(where: { $0.id == first.id }))
        let preserveReaction = try #require(reloaded.first(where: { $0.id == second.id }))
        #expect(dateSiteReaction.namingPreset == .dateAndSiteID)
        #expect(preserveReaction.namingPreset == .preserveOriginalFileName)

        let postURL = URL(string: "https://x.com/archivist/status/1234567890")!
        let savedPost = try store.save(
            Capture(content: .link(postURL), sourceURL: postURL, title: "Ignored Title"),
            reaction: dateSiteReaction,
            method: .browserExtension
        )
        let postFileName = store.fileURL(of: savedPost).lastPathComponent
        #expect(postFileName.contains("x.com"))
        #expect(postFileName.contains("1234567890"))

        let sourceDir = try makeTempDir("source-media")
        defer { try? FileManager.default.removeItem(at: sourceDir) }
        let originalFile = sourceDir.appending(path: "my_original_clip_042.mp4")
        try Data("fake-mp4-bytes".utf8).write(to: originalFile)

        let savedClip = try store.save(
            Capture(content: .file(originalFile), title: "Should Not Replace Name"),
            reaction: preserveReaction,
            method: .drop
        )
        #expect(store.fileURL(of: savedClip).lastPathComponent == "my_original_clip_042.mp4")
    }

    @Test("InertWebArchiveExtractor parses HTML and binary-plist WebArchive offline, sanitizes captures, and feeds offline search")
    func inertWebArchiveExtractorStripsScriptsExtractsHTMLAndWebArchiveAndFeedsSearch() throws {
        let dir = try makeTempDir("inert-web")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ItemStore(rootDirectory: dir, enableCatalogCache: false)
        let reaction = try #require(try store.prepareReactions().first)
        let folder = store.folder(of: reaction)

        // 1. Untrusted HTML file with scripts, styles, iframes, external trackers, and HTML entities.
        let htmlSample = """
        <!doctype html>
        <html>
        <head>
          <title>Archival Guide &amp; Notes</title>
          <style>.hidden { display: none; } body { background: url(https://cdn.example/bg.png); }</style>
          <script>window.exfiltrate("xss_secret_payload_never_indexed");</script>
          <link rel="stylesheet" href="https://cdn.example/site.css">
        </head>
        <body>
          <h1>Archival Principles</h1>
          <iframe src="https://evil.example/embed"></iframe>
          <img src="https://tracker.example/pixel.png" alt="tracker">
          <p onclick="evilClick()">Preserved offline body text &#x2014; zero network.</p>
          <a href="javascript:alert(1)">Click me</a>
        </body>
        </html>
        """
        let htmlFile = folder.appending(path: "guide.html")
        try Data(htmlSample.utf8).write(to: htmlFile)

        let htmlExtracted = try #require(InertWebArchiveExtractor.extract(from: htmlFile))
        #expect(htmlExtracted.title == "Archival Guide & Notes")
        #expect(htmlExtracted.plainText.contains("Archival Principles"))
        #expect(htmlExtracted.plainText.contains("Preserved offline body text — zero network."))
        #expect(!htmlExtracted.plainText.contains("xss_secret_payload_never_indexed"))
        #expect(!htmlExtracted.plainText.contains("display: none"))
        #expect(htmlExtracted.omittedResourceCount >= 4) // script + link + iframe + img
        #expect(!htmlExtracted.wasTruncated)

        // Refuses cloud-evicted dataless files without faulting.
        #expect(InertWebArchiveExtractor.extract(from: htmlFile, isFileDataless: { _ in true }) == nil)

        // Refuses symlinks cleanly.
        let symlinkHTML = folder.appending(path: "link.html")
        try FileManager.default.createSymbolicLink(at: symlinkHTML, withDestinationURL: htmlFile)
        #expect(InertWebArchiveExtractor.extract(from: symlinkHTML) == nil)
        try FileManager.default.removeItem(at: symlinkHTML)

        // 2. Real binary-plist Safari `.webarchive` parsed strictly via PropertyListSerialization.
        let webArchiveHTML = """
        <html>
          <head><title>Safari Saved Essay</title><script>bad_webarchive_script()</script></head>
          <body><article><p>UniqueWebArchiveToken42 lives strictly inside plist data.</p></article></body>
        </html>
        """
        let plistObject: [String: Any] = [
            "WebMainResource": [
                "WebResourceData": Data(webArchiveHTML.utf8),
                "WebResourceURL": "https://example.org/essay",
                "WebResourceMIMEType": "text/html",
                "WebResourceTextEncodingName": "UTF-8",
            ],
            "WebSubresources": [
                ["WebResourceURL": "https://example.org/style.css", "WebResourceData": Data("body{}".utf8)],
                ["WebResourceURL": "https://example.org/hero.png", "WebResourceData": Data([0x89, 0x50, 0x4E, 0x47])],
            ],
        ]
        let webArchiveData = try PropertyListSerialization.data(
            fromPropertyList: plistObject,
            format: .binary,
            options: 0
        )
        let webArchiveFile = folder.appending(path: "essay.webarchive")
        try webArchiveData.write(to: webArchiveFile)

        let waExtracted = try #require(InertWebArchiveExtractor.extract(from: webArchiveFile))
        #expect(waExtracted.title == "Safari Saved Essay")
        #expect(waExtracted.sourceURL?.absoluteString == "https://example.org/essay")
        #expect(waExtracted.plainText.contains("UniqueWebArchiveToken42"))
        #expect(!waExtracted.plainText.contains("bad_webarchive_script"))
        #expect(waExtracted.omittedResourceCount >= 3) // 2 subresources + 1 script

        // 3. Explicit bounded HTML snapshot sanitization + size caps.
        #expect(throws: InertWebArchiveError.emptyInput) {
            _ = try InertWebArchiveExtractor.sanitizeBoundedHTML(Data())
        }
        let oversized = Data(repeating: 0x41, count: InertWebArchiveExtractor.maximumBoundedCaptureBytes + 1)
        #expect(throws: InertWebArchiveError.exceedsSizeLimit(
            actualBytes: oversized.count,
            maximumBytes: InertWebArchiveExtractor.maximumBoundedCaptureBytes
        )) {
            _ = try InertWebArchiveExtractor.sanitizeBoundedHTML(oversized)
        }

        let (savedBounded, omitted) = try store.saveBoundedHTMLSnapshot(
            html: Data(htmlSample.utf8),
            sourceURL: URL(string: "https://example.org/guide")!,
            title: nil,
            reaction: reaction
        )
        #expect(omitted >= 4)
        let sanitizedDiskHTML = try String(contentsOf: store.fileURL(of: savedBounded), encoding: .utf8)
        #expect(sanitizedDiskHTML.contains("Content-Security-Policy"))
        #expect(!sanitizedDiskHTML.contains("<script"))
        #expect(!sanitizedDiskHTML.contains("<iframe"))
        #expect(!sanitizedDiskHTML.contains("onclick="))
        #expect(!sanitizedDiskHTML.contains("javascript:"))

        // 4. Offline search via QueryService matches extracted text inside .html and .webarchive,
        //    and NEVER matches stripped <script> bodies.
        let snapshot = store.snapshot()
        let queryService = QueryService(store: store)

        let waMatches = queryService.items(matching: ItemQuery(words: ["UniqueWebArchiveToken42"]), in: snapshot)
        #expect(waMatches.count == 1)
        #expect(waMatches.first?.id.rawValue.hasSuffix("/essay.webarchive") == true)

        let htmlMatches = queryService.items(matching: ItemQuery(words: ["Preserved", "offline", "body"]), in: snapshot)
        #expect(htmlMatches.count >= 1)

        let scriptMatches = queryService.items(matching: ItemQuery(words: ["xss_secret_payload_never_indexed"]), in: snapshot)
        #expect(scriptMatches.isEmpty)

        // 5. Truncation bound enforces maximumExtractedTextChars.
        let hugeParagraph = "<p>" + String(repeating: "archival ", count: 12_000) + "</p>"
        let truncated = InertWebArchiveExtractor.extractHTMLString(hugeParagraph, sourceURL: nil, baseOmittedResourceCount: 0)
        #expect(truncated.wasTruncated)
        #expect(truncated.plainText.count <= InertWebArchiveExtractor.maximumExtractedTextChars)
    }

    @Test("yt-dlp sidecars stack onto .webloc links via SubjectKey and ItemExport.Filter normalizes canonical site aliases")
    func ytDlpSidecarStacksWithWeblocAndExportFilterMatchesCanonicalAliases() throws {
        let dir = try makeTempDir("interop-filter")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ItemStore(rootDirectory: dir, enableCatalogCache: false)
        let reaction = try #require(try store.prepareReactions().first)
        let folder = store.folder(of: reaction)

        // Save a short youtu.be link and a twitter.com link.
        let ytShort = URL(string: "https://youtu.be/dQw4w9WgXcQ")!
        let ytLinkItem = try store.save(
            Capture(content: .link(ytShort), sourceURL: ytShort, title: "Watch Later Video"),
            reaction: reaction,
            method: .browserExtension
        )
        let twitterURL = URL(string: "https://twitter.com/alice/status/424242")!
        let twitterItem = try store.save(
            Capture(content: .link(twitterURL), sourceURL: twitterURL, title: "Old Tweet"),
            reaction: reaction,
            method: .browserExtension
        )
        let fp = try store.placeholderFingerprint(of: twitterItem)
        _ = try store.markMediaNotFetched(
            twitterItem.id,
            reaction: reaction.id,
            fingerprint: fp,
            addresses: [URL(string: "https://pbs.twimg.com/media/missing.jpg")!]
        )

        // Drop a user-run yt-dlp .mp4 + .info.json for the canonical youtube.com URL.
        let videoFile = folder.appending(path: "downloaded_video.mp4")
        try Data("mp4-bytes".utf8).write(to: videoFile)
        let infoJSON = """
        {
          "id": "dQw4w9WgXcQ",
          "title": "Downloaded Video",
          "webpage_url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
          "extractor": "youtube",
          "uploader": "ChannelName"
        }
        """
        try Data(infoJSON.utf8).write(to: folder.appending(path: "downloaded_video.info.json"))

        let snapshot = store.snapshot()
        let videoItem = try #require(snapshot.items.first(where: { $0.id.rawValue.hasSuffix("/downloaded_video.mp4") }))

        // SubjectKey stacks the yt-dlp .mp4 + .info.json onto the .webloc link!
        #expect(snapshot.subjectKeys[ytLinkItem.id] == snapshot.subjectKeys[videoItem.id])

        // Filter: linkOnly returns only the two links (not the mp4).
        let linkLines = ItemExport.lines(of: snapshot, store: store, filter: .init(linkOnly: true))
        #expect(linkLines.count == 2)

        // Filter: site "youtube.com" matches both the youtu.be link AND the yt-dlp video via sidecar webpage_url.
        let ytLines = ItemExport.lines(of: snapshot, store: store, filter: .init(site: "youtube.com"))
        #expect(ytLines.count == 2)

        // Filter: site "x.com" matches the twitter.com item via canonical host alias.
        let xLines = ItemExport.lines(of: snapshot, store: store, filter: .init(site: "x.com"))
        #expect(xLines.count == 1)

        // Filter: incompleteOnly matches the item marked with mediaNotFetched.
        let incompleteLines = ItemExport.lines(of: snapshot, store: store, filter: .init(incompleteOnly: true))
        #expect(incompleteLines.count == 1)
    }
}
