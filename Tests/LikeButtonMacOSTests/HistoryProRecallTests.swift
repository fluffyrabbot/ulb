// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import LikeButtonCore
import LikeButtonHost
import os
import SafeFetch
import SwiftUI
import Testing
@testable import LikeButtonMacOS

@MainActor
@Suite struct HistoryProRecallTests {
    private let reactions = Reaction.standard
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private struct StubEnrichment: EnrichmentReading {
        var isMediaTranscriptionAvailable = false
        var ocrByID: [ItemID: String] = [:]
        var linkByID: [ItemID: String] = [:]
        var transcriptByID: [ItemID: String] = [:]
        var cuesByID: [ItemID: [TranscriptCue]] = [:]

        func ocrText(for itemID: ItemID) -> String? { ocrByID[itemID] }
        func linkText(for itemID: ItemID) -> String? { linkByID[itemID] }
        func transcriptText(for itemID: ItemID) -> String? { isMediaTranscriptionAvailable ? transcriptByID[itemID] : nil }
        func transcriptCues(for itemID: ItemID) -> [TranscriptCue] { isMediaTranscriptionAvailable ? (cuesByID[itemID] ?? []) : [] }

        func matchingItemIDs(forWords words: [String]) -> Set<ItemID> {
            matchingItemIDs(forWords: words, stage: .ocr)
        }

        func matchingItemIDs(forWords words: [String], stage: IndexedTextStage) -> Set<ItemID> {
            let folded = words.map { SearchTextFolding.fold($0) }.filter { !$0.isEmpty }
            let map: [ItemID: String]
            switch stage {
            case .ocr: map = ocrByID
            case .linkMarkdown: map = linkByID
            case .transcript:
                guard isMediaTranscriptionAvailable else { return [] }
                map = transcriptByID
            }
            return Set(map.compactMap { id, text in
                let foldedText = SearchTextFolding.fold(text)
                return folded.allSatisfy { foldedText.contains($0) } ? id : nil
            })
        }

        func indexedItemIDs(for stage: IndexedTextStage) -> Set<ItemID> {
            let map: [ItemID: String]
            switch stage {
            case .ocr: map = ocrByID
            case .linkMarkdown: map = linkByID
            case .transcript:
                guard isMediaTranscriptionAvailable else { return [] }
                map = transcriptByID
            }
            return Set(map.compactMap { id, text in
                text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : id
            })
        }
    }

    private struct StubLinkSnapshotter: LinkSnapshotting {
        var isAvailable = true
        var bodyByURL: [String: String] = [:]

        func saveOfflineSnapshot(
            of item: Item,
            reaction: Reaction,
            in store: ItemStore,
            enrichment: any EnrichmentReading
        ) async throws -> LinkSnapshotResult {
            guard isAvailable else { throw ProCapabilityError.unconfigured }
            guard case .link(let url) = item.payload else { throw CocoaError(.fileWriteUnsupportedScheme) }
            if let existing = store.existingOfflineSnapshot(for: item) {
                return LinkSnapshotResult(item: existing, alreadyExisted: true)
            }
            let body = enrichment.linkText(for: item.id) ?? bodyByURL[url.absoluteString] ?? "# Snapshot\n\nSaved offline body."
            let doc = "---\nsource_url: \"\(url.absoluteString)\"\n---\n\n\(body)\n"
            let saved = try store.saveOfflineSnapshot(markdown: doc, for: item)
            return LinkSnapshotResult(item: saved, alreadyExisted: false)
        }
    }

    private struct StubSmartSearchProvider: SmartSearchProviding {
        var isAvailable = true
    }

    private struct StubSemantic: SemanticScoring {
        var isAvailable = true
        var isVisualIntelligenceAvailable = false
        var scoresByQuery: [String: [SemanticScore]] = [:]
        var relatedByID: [ItemID: [RelatedItemMatch]] = [:]
        var clusters: [[ItemID]] = []
        var visualMetadataByID: [ItemID: VisualMetadata] = [:]

        func semanticScores(for query: String, limit: Int) -> [SemanticScore] {
            Array((scoresByQuery[query.lowercased()] ?? []).prefix(limit))
        }

        func relatedItems(to itemID: ItemID, limit: Int) -> [RelatedItemMatch] {
            Array((relatedByID[itemID] ?? []).prefix(limit))
        }

        func nearDuplicateClusters(maximumDistance: Int) -> [[ItemID]] {
            clusters
        }

        func visualMetadata(for itemID: ItemID) -> VisualMetadata? {
            guard isVisualIntelligenceAvailable else { return nil }
            return visualMetadataByID[itemID]
        }

        func matchingVisualItemIDs(for filter: VisualFilter) -> Set<ItemID> {
            guard isVisualIntelligenceAvailable, !filter.isEmpty else { return [] }
            return Set(visualMetadataByID.compactMap { id, meta in filter.matches(meta) ? id : nil })
        }

        func availableSceneLabels(limit: Int) -> [(label: String, count: Int)] {
            guard isVisualIntelligenceAvailable, limit > 0 else { return [] }
            var counts: [String: Int] = [:]
            for meta in visualMetadataByID.values {
                for label in Set(meta.sceneLabels) { counts[label, default: 0] += 1 }
            }
            return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .prefix(limit)
                .map { (label: $0.key, count: $0.value) }
        }
    }

    private func pngData(width: Int, height: Int, color: NSColor = .systemBlue) throws -> Data {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test func searchMatchDetailSurfacesOCRLinkSemanticSanitizesBidiAndMergesStacks() {
        let titleOnly = SearchMatchDetail(matchedFields: [.title])
        #expect(titleOnly.primaryBadge == nil)
        #expect(titleOnly.primarySnippet == nil)
        #expect(!titleOnly.hasPresentation)

        let ocrHit = SearchMatchDetail(
            matchedFields: [.title, .ocr],
            snippets: [.ocr: "Receipt\u{202E}\n  Total\u{0007}   $42.00  "]
        )
        #expect(ocrHit.primaryBadge?.field == .ocr)
        #expect(ocrHit.primaryBadge?.label == "Image text")
        #expect(ocrHit.primarySnippet == "Receipt Total $42.00")

        let linkHit = SearchMatchDetail(
            matchedFields: [.linkText],
            snippets: [.linkText: "Structured concurrency in Swift actors"]
        )
        #expect(linkHit.primaryBadge?.field == .linkText)
        #expect(linkHit.primaryBadge?.label == "Linked page")
        #expect(linkHit.primarySnippet == "Structured concurrency in Swift actors")

        let semanticOnly = SearchMatchDetail(matchedFields: [.semantic], relevanceScore: 0.78)
        #expect(semanticOnly.primaryBadge?.field == .semantic)
        #expect(semanticOnly.primaryBadge?.label == "Related")
        #expect(semanticOnly.primarySnippet == nil)

        let merged = titleOnly.merged(with: ocrHit)
        #expect(merged.primaryBadge?.field == .ocr)
        #expect(merged.primarySnippet == "Receipt Total $42.00")
    }

    @Test func historyQueryPreservesSavedListSortAcrossBestMatchesAndTurnsRelevanceOffOnColumnClick() throws {
        let temporary = try TemporaryStore()
        let photoURL = temporary.directory.appending(path: "invoice.png")
        try pngData(width: 60, height: 60).write(to: photoURL)

        let imageItem = try temporary.store.save(
            Capture(content: .file(photoURL), title: "Scan"),
            reaction: reactions[0], method: .drop, date: start
        )
        let linkItem = try temporary.store.save(
            Capture(content: .link(URL(string: "https://swift.org/docs")!), title: "Swift Docs"),
            reaction: reactions[0], method: .drop, date: start.addingTimeInterval(60)
        )
        let semanticItem = try temporary.store.save(
            Capture(content: .text("Actor isolation patterns"), title: "Concurrency Note"),
            reaction: reactions[1], method: .clipboard, date: start.addingTimeInterval(120)
        )

        let enrichment = StubEnrichment(
            ocrByID: [imageItem.id: "Order summary: ceramic teapot"],
            linkByID: [linkItem.id: "Guide to brewing with a ceramic teapot at home"]
        )
        let semantic = StubSemantic(
            scoresByQuery: ["teapot": [
                SemanticScore(itemID: linkItem.id, similarity: 0.95),
                SemanticScore(itemID: semanticItem.id, similarity: 0.72),
            ]]
        )
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(store: temporary.store, catalog: catalog, enrichment: enrichment, semantic: semantic)

        history.layout = .list
        history.sort(by: .size)
        let savedSizeSort = history.sort
        history.searchText = "teapot"
        #expect(!history.isOrderedByRelevance)
        #expect(history.searchMatch(for: imageItem.id)?.primaryBadge?.field == .ocr)
        #expect(history.searchMatch(for: imageItem.id)?.primarySnippet?.contains("ceramic teapot") == true)
        #expect(history.searchMatch(for: linkItem.id)?.primaryBadge?.field == .linkText)

        // Switching to Best Matches orders List by relevance WITHOUT overwriting saved Size sort.
        history.chooseSearchRanking(.relevance)
        #expect(history.isOrderedByRelevance)
        #expect(history.sort == savedSizeSort)
        #expect(history.visibleItems.contains(where: { $0.id == semanticItem.id }))
        #expect(history.searchMatch(for: semanticItem.id)?.primaryBadge?.field == .semantic)
        #expect(history.visibleItems.first?.id == linkItem.id)

        // Clearing search immediately restores the user's saved Size sort.
        history.searchText = ""
        #expect(!history.hasActiveSearchWords)
        #expect(!history.isOrderedByRelevance)
        #expect(history.sort == savedSizeSort)

        // Whitespace-only query does not trigger search bar or relevance ordering.
        history.searchText = "   "
        #expect(!history.hasActiveSearchWords)
        #expect(!history.isOrderedByRelevance)

        // Clicking any column header during Best Matches turns relevance off cleanly.
        history.searchText = "teapot"
        history.chooseSearchRanking(.relevance)
        #expect(history.isOrderedByRelevance)
        history.sort(by: .title)
        #expect(history.searchRanking == .newestFirst)
        #expect(!history.isOrderedByRelevance)
        #expect(history.sort.column == .title)
    }

    @Test func searchRankingPersistsInPreferences() throws {
        let temporary = try TemporaryStore()
        let (preferences, cleanup) = try temporaryPreferences()
        defer { cleanup() }

        let first = History(store: temporary.store, preferences: preferences)
        #expect(first.searchRanking == .newestFirst)
        first.chooseSearchRanking(.relevance)
        #expect(preferences.historySearchRanking == .relevance)

        let second = History(store: temporary.store, preferences: preferences)
        #expect(second.searchRanking == .relevance)
    }

    @Test func revealItemHandlesAsyncWorkerStackMembersAndUnlistedExternalRecords() async throws {
        let temporary = try TemporaryStore()
        let externalURL = URL(string: "https://x.com/NASA/status/41")!
        let externalSubject = ExternalReaction.Subject(address: externalURL, key: "41")
        let externalRecord = try #require(
            try temporary.store.record(.likeOnX, givenTo: externalSubject, title: "NASA Record", date: start).first
        )
        // Filing an external record copies it to a button reaction and removes the original record from `.all`.
        _ = try temporary.store.copy(externalRecord, to: reactions[0].id)

        let sharedURL = URL(string: "https://x.com/NASA/status/42")!
        let stackedNewer = try temporary.store.save(
            Capture(content: .link(sharedURL), title: "NASA Launch"),
            reaction: reactions[0], method: .browserExtension, date: start.addingTimeInterval(60)
        )
        let stackedOlder = try temporary.store.save(
            Capture(content: .link(sharedURL), title: "NASA Launch"),
            reaction: reactions[1], method: .browserExtension, date: start.addingTimeInterval(30)
        )
        let otherItem = try temporary.store.save(
            Capture(content: .text("Unrelated note"), title: "Gamma"),
            reaction: reactions[2], method: .clipboard, date: start.addingTimeInterval(120)
        )

        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        // Explicit sessionID exercises the live async HistoryQueryWorker path.
        let history = History(store: temporary.store, catalog: catalog, sessionID: UUID())
        await history.waitForQuery()

        // 1. Non-cover stack member maps to its visible stack cover without wiping filters.
        history.revealItem(stackedOlder.id)
        await history.waitForQuery()
        #expect(history.selection == [stackedNewer.id])
        #expect(history.revealedItemID == stackedNewer.id)

        // 2. Unlisted filed external record routes to its external reaction section instead of stranding in `.all`.
        #expect(!history.items(in: .all).contains(where: { $0.id == externalRecord.id }))
        history.revealItem(externalRecord.id)
        await history.waitForQuery()
        #expect(history.section == .reaction(externalRecord.reactionIdentifier))
        #expect(history.selection == [externalRecord.id])

        // 3. Item in another section widens filters and resolves asynchronously.
        history.searchText = "NASA"
        await history.waitForQuery()
        history.revealItem(otherItem.id)
        await history.waitForQuery()
        #expect(history.section == .all)
        #expect(history.searchText.isEmpty)
        #expect(history.selection == [otherItem.id])
    }

    @Test func nearDuplicateScopeDefaultsProtectSiteRecordsOtherReactionsAndCloudFiles() async throws {
        let temporary = try TemporaryStore()
        let smallURL = temporary.directory.appending(path: "small.png")
        let largeURL = temporary.directory.appending(path: "large.png")
        try pngData(width: 40, height: 40, color: .systemRed).write(to: smallURL)
        try pngData(width: 240, height: 180, color: .systemRed).write(to: largeURL)

        let sameReactionSmall = try temporary.store.save(
            Capture(content: .file(smallURL), title: "Poster Low"),
            reaction: reactions[0], method: .drop, date: start
        )
        let sameReactionLarge = try temporary.store.save(
            Capture(content: .file(largeURL), title: "Poster High"),
            reaction: reactions[0], method: .drop, date: start.addingTimeInterval(60)
        )
        let otherReactionCopy = try temporary.store.save(
            Capture(content: .file(smallURL), title: "Poster Other"),
            reaction: reactions[1], method: .drop, date: start.addingTimeInterval(90)
        )
        let post = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/99")!, key: "99")
        let siteRecord = try #require(
            try temporary.store.record(.likeOnX, givenTo: post, title: "NASA Poster", date: start.addingTimeInterval(120)).first
        )

        let smallMetrics = DuplicateItemMetrics.load(
            for: sameReactionSmall, fileURL: temporary.store.fileURL(of: sameReactionSmall),
            knownByteCount: nil, knownDataless: false
        )
        let largeMetrics = DuplicateItemMetrics.load(
            for: sameReactionLarge, fileURL: temporary.store.fileURL(of: sameReactionLarge),
            knownByteCount: nil, knownDataless: false
        )
        #expect(smallMetrics.pixelWidth == 40 && smallMetrics.pixelHeight == 40)
        #expect(largeMetrics.pixelWidth == 240 && largeMetrics.pixelHeight == 180)

        // Cloud-evicted items never read dimensions from disk and are not penalized as 0px thumbnails.
        let datalessMetrics = DuplicateItemMetrics.load(
            for: sameReactionLarge, fileURL: temporary.store.fileURL(of: sameReactionLarge),
            knownByteCount: nil, knownDataless: true
        )
        #expect(datalessMetrics.isDataless)
        #expect(datalessMetrics.pixelArea == nil)

        let cloudRecommended = NearDuplicateRecommender.recommendedKeeperID(
            among: [sameReactionSmall, sameReactionLarge],
            metricsByID: [sameReactionSmall.id: smallMetrics, sameReactionLarge.id: datalessMetrics],
            isRecord: { _ in false }
        )
        // With dimensions/bytes unknown on one side, tie-breaker preserves the older original cleanly.
        #expect(cloudRecommended == sameReactionSmall.id)

        // Symlink named .png is rejected cleanly without hanging or following outside store.
        let symlinkURL = temporary.directory.appending(path: "link.png")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: largeURL)
        let symlinkMetrics = DuplicateItemMetrics.load(
            for: sameReactionLarge, fileURL: symlinkURL, knownByteCount: nil, knownDataless: false
        )
        #expect(symlinkMetrics.pixelWidth == nil)

        let semantic = StubSemantic(clusters: [[sameReactionSmall.id, sameReactionLarge.id, otherReactionCopy.id, siteRecord.id]])
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(store: temporary.store, catalog: catalog, semantic: semantic)

        // Default trash scope ONLY includes same-reaction non-record duplicates.
        let defaults = NearDuplicateRecommender.defaultTrashIDs(
            keeping: sameReactionLarge,
            among: [sameReactionSmall, sameReactionLarge, otherReactionCopy, siteRecord],
            isRecord: history.isRecord
        )
        #expect(defaults == [sameReactionSmall.id])

        // Session mismatch rejects silently via CancellationError without trashing anything.
        await #expect(throws: CancellationError.self) {
            try await history.keepDuplicateAndTrashOthers(
                keeping: sameReactionLarge.id,
                trashing: [sameReactionSmall.id],
                sessionID: UUID()
            )
        }
        #expect(history.items.count == 4)

        // Valid session trashes ONLY the chosen copy, leaves other reaction & site record intact, and supports Command-Z undo.
        try await history.keepDuplicateAndTrashOthers(
            keeping: sameReactionLarge.id,
            trashing: Array(defaults),
            sessionID: history.sessionID
        )
        #expect(Set(history.items.map(\.id)) == [sameReactionLarge.id, otherReactionCopy.id, siteRecord.id])
        #expect(history.undoTitle == "Undo Move to Trash")

        try await history.undo()
        #expect(history.items.count == 4)
    }

    @Test func clusterScopedShareStorageTouchesOnlyPassedItems() throws {
        let temporary = try TemporaryStore()
        let payload = Data(repeating: 0x5A, count: 64 * 1024)
        let fileA = temporary.directory.appending(path: "a.bin")
        let fileB = temporary.directory.appending(path: "b.bin")
        try payload.write(to: fileA)
        try payload.write(to: fileB)

        let item1 = try temporary.store.save(Capture(content: .file(fileA)), reaction: reactions[0], method: .drop, date: start)
        let item2 = try temporary.store.save(Capture(content: .file(fileA)), reaction: reactions[1], method: .drop, date: start.addingTimeInterval(60))
        let unrelated1 = try temporary.store.save(Capture(content: .file(fileB)), reaction: reactions[2], method: .drop, date: start.addingTimeInterval(120))
        let unrelated2 = try temporary.store.save(Capture(content: .file(fileB)), reaction: reactions[3], method: .drop, date: start.addingTimeInterval(180))

        let report = try temporary.store.shareStorage(of: [item1, item2])
        #expect(report.isSupported)
        #expect(report.sharedFileCount + report.alreadySharedFileCount == 1)
        #expect(try temporary.store.items().contains(where: { $0.id == unrelated1.id }))
        #expect(try temporary.store.items().contains(where: { $0.id == unrelated2.id }))
    }

    @Test func storeCommandExplicitStoreDirectoryOverridesProContextStore() throws {
        let temporary = try TemporaryStore()
        let isolatedDir = temporary.directory.appending(path: "isolated-store", directoryHint: .isDirectory)
        let parsed = StoreCommand.explicitStoreDirectory(in: ["Universal Like Button", "serve-mcp", "--store", isolatedDir.path(percentEncoded: false)])
        #expect(parsed?.standardizedFileURL == isolatedDir.standardizedFileURL)
        #expect(StoreCommand.explicitStoreDirectory(in: ["Universal Like Button", "serve-mcp"]) == nil)

        let context = makeProContext(settings: temporary.settings, storeDirectoryOverride: { parsed })
        #expect(context.storeDirectory().standardizedFileURL == isolatedDir.standardizedFileURL)
    }

    @Test func readableMarkdownParserHandlesDividersIndentationBidiSanitizationAndTruncation() {
        let sample = """
        # Swift Concurrency\u{202E}

        Structured tasks stay scoped.
        Second line joins paragraph.

        ---

        ```swift
        actor Store {}
        ```

        > Keep folders plain.

        - Top bullet
          - Nested bullet
        1. Numbered point
        """
        let doc = ReadableMarkdownParser.parseDocument(sample)
        #expect(!doc.isTruncated)
        #expect(doc.blocks == [
            .heading(level: 1, text: "Swift Concurrency", index: 0),
            .paragraph(text: "Structured tasks stay scoped. Second line joins paragraph.", index: 1),
            .divider(index: 2),
            .code(language: "swift", text: "actor Store {}", index: 3),
            .quote(text: "Keep folders plain.", index: 4),
            .bullet(level: 0, text: "Top bullet", index: 5),
            .bullet(level: 1, text: "Nested bullet", index: 6),
            .bullet(level: 0, text: "Numbered point", index: 7),
        ])

        let oversized = String(repeating: "Paragraph line.\n\n", count: ReadableMarkdownParser.maximumBlocks + 20)
        let truncated = ReadableMarkdownParser.parseDocument(oversized)
        #expect(truncated.isTruncated)
        #expect(truncated.blocks.count == ReadableMarkdownParser.maximumBlocks)
    }

    @Test func inspectorAndReviewLinkReaderRenderInWindowAndToggleWithSingleCommandIDispatch() async throws {
        let temporary = try TemporaryStore()
        let linkItem = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/guide")!), title: "Local-First Guide"),
            reaction: reactions[0], method: .browserExtension, date: start
        )
        let enrichment = StubEnrichment(
            linkByID: [linkItem.id: "# Local-First Guide\n\nPlain folders never lock you in.\n"]
        )
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(store: temporary.store, catalog: catalog, enrichment: enrichment, semantic: StubSemantic())
        let window = HistoryWindow(history: history)
        defer { window.close() }
        window.setContentSize(NSSize(width: 960, height: 560))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))

        #expect(!history.isInspecting)
        history.select(linkItem.id)
        try pressKey("i", modifiers: .command, in: window)
        try await Task.sleep(for: .milliseconds(150))
        #expect(history.isInspecting)
        #expect(history.inspectedItem?.id == linkItem.id)

        history.beginReview()
        try await Task.sleep(for: .milliseconds(250))
        #expect(history.isReviewing)
        #expect(history.inspectedItem?.id == linkItem.id)

        // Render the Review window with both offline link reader and Inspector active.
        let rendered = try render(window, named: "review-link-reader-and-inspector")
        #expect(rendered.pixelsWide > 0 && rendered.pixelsHigh > 0)

        try pressKey("i", modifiers: .command, in: window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!history.isInspecting)
    }

    @Test func offlineLinkSnapshotStacksWithWeblocSurvivesExternalWithdrawAndSearchesWithoutCache() async throws {
        let temporary = try TemporaryStore()
        let articleURL = URL(string: "https://example.com/essays/local-first-archive")!
        let articleLink = try temporary.store.save(
            Capture(content: .link(articleURL), title: "Local-First Archive"),
            reaction: reactions[0], method: .browserExtension, date: start
        )
        let xURL = URL(string: "https://x.com/NASA/status/77")!
        let xRecord = try #require(
            try temporary.store.record(
                .likeOnX,
                givenTo: ExternalReaction.Subject(address: xURL, key: "77"),
                title: "NASA Update",
                date: start.addingTimeInterval(60)
            ).first
        )

        let snapshotter = StubLinkSnapshotter(bodyByURL: [
            articleURL.absoluteString: "# Local-First Archive\n\nDurable markdown survives dead domains forever.\n\n---\n\nSecond section.",
            xURL.absoluteString: "# NASA Update\n\nArtemis trajectory notes archived permanently.",
        ])
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(
            store: temporary.store,
            catalog: catalog,
            linkSnapshotting: snapshotter
        )

        let firstResult = try await history.saveOfflineSnapshot(of: articleLink)
        #expect(!firstResult.alreadyExisted)
        #expect(firstResult.item.provenance.method == .offlineSnapshot)
        #expect(firstResult.item.id.rawValue.hasSuffix(".md"))

        // Second save deduplicates cleanly without creating another `.md` file.
        let secondResult = try await history.saveOfflineSnapshot(of: articleLink)
        #expect(secondResult.alreadyExisted)
        #expect(secondResult.item.id == firstResult.item.id)

        // The `.md` snapshot stacks cleanly with the original `.webloc` under one visible History cell.
        let cover = try #require(history.visibleItems.first(where: { $0.id == firstResult.item.id || $0.id == articleLink.id }))
        let stack = try #require(history.stack(of: cover))
        #expect(Set(stack.items.map(\.id)) == [articleLink.id, firstResult.item.id])

        // Frontmatter stripping removes leading YAML while preserving body horizontal rules.
        let fullMarkdown = try #require(temporary.store.fullText(of: firstResult.item))
        let stripped = ReadableMarkdownParser.strippingYAMLFrontmatter(fullMarkdown)
        #expect(!stripped.hasPrefix("---"))
        #expect(stripped.contains("---"))
        #expect(stripped.contains("Durable markdown survives dead domains forever."))

        // Snapshot for an external reaction survives withdrawal of the external like record.
        let xSnapshotResult = try await history.saveOfflineSnapshot(of: xRecord)
        #expect(!xSnapshotResult.alreadyExisted)
        #expect(try temporary.store.withdraw(.likeOnX, from: ExternalReaction.Subject(address: xURL, key: "77")) == 1)

        // Fresh History with NoOpEnrichmentReader (simulating purged Caches) still finds text inside both `.md` snapshots.
        let freshCatalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let freshHistory = History(store: temporary.store, catalog: freshCatalog)
        freshHistory.searchText = "dead domains"
        #expect(freshHistory.visibleItems.contains(where: { $0.id == firstResult.item.id }))

        freshHistory.searchText = "Artemis trajectory"
        #expect(freshHistory.visibleItems.contains(where: { $0.id == xSnapshotResult.item.id }))
    }

    @Test func savedSmartSearchesFilterByRecencyPriceEnrichmentStageAndPersistInSettings() async throws {
        let temporary = try TemporaryStore()
        let now = Date()
        let oldDate = Calendar.current.date(byAdding: .day, value: -45, to: now)!
        let imageURL = temporary.directory.appending(path: "diagram.png")
        try pngData(width: 64, height: 64, color: .systemTeal).write(to: imageURL)

        let recentImage = try temporary.store.save(
            Capture(content: .file(imageURL), title: "Architecture Diagram"),
            reaction: reactions[0], method: .drop, date: now.addingTimeInterval(-3600)
        )
        let cheapProduct = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://shop.example.com/desk-lamp")!),
                title: "Desk Lamp",
                product: ProductSnapshot(price: "$49.00", currency: "USD", brand: "Studio")
            ),
            reaction: reactions[0], method: .browserExtension, date: now.addingTimeInterval(-1800)
        )
        let expensiveProduct = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://shop.example.com/monitor")!),
                title: "Studio Monitor",
                product: ProductSnapshot(price: "$499.00", currency: "USD", brand: "Studio")
            ),
            reaction: reactions[0], method: .browserExtension, date: now.addingTimeInterval(-1200)
        )
        let oldLink = try temporary.store.save(
            Capture(content: .link(URL(string: "https://docs.swift.org/concurrency")!), title: "Swift Concurrency"),
            reaction: reactions[1], method: .browserExtension, date: oldDate
        )
        let offlineDoc = try temporary.store.saveOfflineSnapshot(
            markdown: "---\nsource_url: \"https://docs.swift.org/concurrency\"\n---\n\n# Swift Concurrency\n\nActors isolate mutable state.\n",
            for: oldLink,
            date: now.addingTimeInterval(-600)
        )

        let enrichment = StubEnrichment(
            ocrByID: [recentImage.id: "Actor Isolation Flowchart"],
            linkByID: [oldLink.id: "Swift structured concurrency guide"]
        )
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(
            store: temporary.store,
            catalog: catalog,
            settings: temporary.settings,
            enrichment: enrichment,
            smartSearches: StubSmartSearchProvider(isAvailable: true)
        )

        let under100 = SavedSmartSearch(
            name: "Products Under $100",
            symbolName: "bag",
            productsOnly: true,
            maximumPriceAmount: Decimal(100)
        )
        let ocrImages = SavedSmartSearch(
            name: "Images with Text",
            symbolName: "photo",
            kind: .images,
            requiredEnrichmentStage: .ocr
        )
        let recentWeek = SavedSmartSearch(
            name: "Saved This Week",
            symbolName: "clock",
            recentDays: 7
        )
        let snapshotsOnly = SavedSmartSearch(
            name: "Offline Snapshots",
            symbolName: "doc.text",
            offlineSnapshotsOnly: true
        )

        history.saveSmartSearch(under100)
        history.saveSmartSearch(ocrImages)
        history.saveSmartSearch(recentWeek)
        history.saveSmartSearch(snapshotsOnly)

        #expect(history.count(in: .smartSearch(under100.id)) == 1)
        #expect(history.count(in: .smartSearch(ocrImages.id)) == 1)
        #expect(history.count(in: .smartSearch(recentWeek.id)) == 4)
        #expect(history.count(in: .smartSearch(snapshotsOnly.id)) == 1)

        history.section = .smartSearch(under100.id)
        #expect(history.visibleItems.map(\.id) == [cheapProduct.id])
        #expect(!history.visibleItems.contains(where: { $0.id == expensiveProduct.id }))

        history.section = .smartSearch(ocrImages.id)
        #expect(history.visibleItems.map(\.id) == [recentImage.id])

        // Live toolbar search refines inside the active smart search.
        history.searchText = "Flowchart"
        #expect(history.visibleItems.map(\.id) == [recentImage.id])
        history.searchText = "nonexistent-token"
        #expect(history.visibleItems.isEmpty)
        history.searchText = ""

        history.section = .smartSearch(snapshotsOnly.id)
        #expect(history.visibleItems.map(\.id) == [offlineDoc.id])

        // Smart searches persist in settings.json across fresh History instances without mutating the store folder.
        let reloadedHistory = History(
            store: temporary.store,
            catalog: catalog,
            settings: temporary.settings,
            enrichment: enrichment,
            smartSearches: StubSmartSearchProvider(isAvailable: true)
        )
        #expect(reloadedHistory.savedSmartSearches.map(\.name) == [
            "Products Under $100", "Images with Text", "Saved This Week", "Offline Snapshots"
        ])

        // Render HistoryWindow with Smart Searches in the sidebar and open the editor sheet.
        let window = HistoryWindow(history: history)
        defer { window.close() }
        window.setContentSize(NSSize(width: 960, height: 560))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let rendered = try render(window, named: "history-smart-searches")
        #expect(rendered.pixelsWide > 0 && rendered.pixelsHigh > 0)

        // Deleting the active smart search safely returns to `.all`.
        history.deleteSmartSearch(id: snapshotsOnly.id)
        #expect(history.section == .all)
        #expect(temporary.settings.read().savedSmartSearches.count == 3)
    }

    @Test func visualIntelligenceFiltersHistoryInspectorAndResetsOnStoreSwitch() async throws {
        let temporary = try TemporaryStore()
        let secondStore = try TemporaryStore()
        let like = reactions[0]

        let blueLandscape = try temporary.store.save(
            Capture(content: .image(try pngData(width: 200, height: 100, color: .systemBlue), typeIdentifier: "public.png"), title: "Ocean Horizon"),
            reaction: like, method: .drop, date: start
        )
        let redPortrait = try temporary.store.save(
            Capture(content: .image(try pngData(width: 100, height: 200, color: .systemRed), typeIdentifier: "public.png"), title: "Studio Portrait"),
            reaction: like, method: .drop, date: start.addingTimeInterval(60)
        )

        let visualMeta: [ItemID: VisualMetadata] = [
            blueLandscape.id: VisualMetadata(
                pixelWidth: 2560, pixelHeight: 1440,
                dominantColors: [try #require(ColorSwatch.fromHex("#2563EB", coverage: 0.8))],
                sceneLabels: ["ocean", "sky"]
            ),
            redPortrait.id: VisualMetadata(
                pixelWidth: 900, pixelHeight: 1600,
                dominantColors: [try #require(ColorSwatch.fromHex("#DC2626", coverage: 0.85))],
                sceneLabels: ["portrait", "studio"]
            ),
        ]

        let semanticV2 = StubSemantic(
            isAvailable: true,
            isVisualIntelligenceAvailable: true,
            visualMetadataByID: visualMeta
        )
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(
            store: temporary.store,
            catalog: catalog,
            semantic: semanticV2,
            smartSearches: StubSmartSearchProvider(isAvailable: true)
        )

        #expect(history.isVisualIntelligenceAvailable)
        #expect(history.visibleItems.count == 2)

        // Color + aspect filtering narrows History cleanly.
        history.visualFilter = VisualFilter(targetColorHex: "#3B82F6", aspectRatio: .landscape)
        #expect(history.hasActiveVisualFilter)
        #expect(history.visibleItems.map(\.id) == [blueLandscape.id])

        // Inspector off-main loader returns metadata and scene counts accurately.
        let loadedMeta = await history.loadVisualMetadata(for: blueLandscape.id)
        #expect(loadedMeta?.pixelWidth == 2560)
        #expect(loadedMeta?.dominantColors.first?.hex == "#2563EB")
        let scenes = await history.loadAvailableSceneLabels(limit: 10)
        #expect(scenes.map { $0.label }.contains("ocean"))

        // Revealing a filtered-out item clears visualFilter automatically so selection succeeds.
        history.revealItem(redPortrait.id)
        #expect(history.visualFilter.isEmpty)
        #expect(history.selection == [redPortrait.id])

        // Render HistoryWindow with Inspector + active visual filter bar without crashing.
        history.visualFilter = VisualFilter(targetColorHex: "#DC2626", sceneLabel: "studio")
        history.isInspecting = true
        let window = HistoryWindow(history: history)
        defer { window.close() }
        window.setContentSize(NSSize(width: 960, height: 560))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(160))
        let rendered = try render(window, named: "history-visual-intelligence")
        #expect(rendered.pixelsWide > 0 && rendered.pixelsHigh > 0)

        // Switching stores clears active visual filters cleanly.
        history.setStore(secondStore.store)
        #expect(history.visualFilter.isEmpty)

        // v1 / open-source builds keep visual intelligence gated off cleanly.
        let historyV1 = History(
            store: temporary.store,
            catalog: catalog,
            semantic: StubSemantic(isAvailable: true, isVisualIntelligenceAvailable: false, visualMetadataByID: visualMeta)
        )
        #expect(!historyV1.isVisualIntelligenceAvailable)
        #expect(await historyV1.loadVisualMetadata(for: blueLandscape.id) == nil)
        #expect((await historyV1.loadAvailableSceneLabels(limit: 10)).isEmpty)
    }

    @Test func mediaTranscriptionSurfacesTranscriptBadgeInspectorCuesAndTimestampJumps() async throws {
        let temporary = try TemporaryStore()
        let secondStore = try TemporaryStore()
        let like = reactions[0]

        let ytItem = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://www.youtube.com/watch?v=abcdefghijk"))),
                title: "Compiler Talk"
            ),
            reaction: like, method: .browserExtension, date: start
        )
        let localAudioURL = temporary.directory.appending(path: "clip.m4a")
        try Data([0x00, 0x00, 0x00, 0x18]).write(to: localAudioURL)
        let audioItem = try temporary.store.save(
            Capture(content: .file(localAudioURL), title: "Voice Note"),
            reaction: like, method: .drop, date: start.addingTimeInterval(60)
        )

        let cues = [
            TranscriptCue(startSeconds: 0, text: "Opening", source: .youtubeChapter),
            TranscriptCue(startSeconds: 95, endSeconds: 102, text: "Zero-copy parsing avoids heap churn.", source: .youtubeCaption),
        ]
        let audioCues = [
            TranscriptCue(startSeconds: 14, endSeconds: 20, text: "Remember to benchmark cold launch.", source: .speech),
        ]
        let enrichment = StubEnrichment(
            isMediaTranscriptionAvailable: true,
            transcriptByID: [
                ytItem.id: "[01:35] Zero-copy parsing avoids heap churn.",
                audioItem.id: "[00:14] Remember to benchmark cold launch.",
            ],
            cuesByID: [
                ytItem.id: cues,
                audioItem.id: audioCues,
            ]
        )

        var openedURLs: [URL] = []
        let desktop = Desktop(
            openURL: { openedURLs.append($0) },
            revealInFinder: { _ in },
            presentError: { _ in },
            reloadQuickLook: {},
            toggleQuickLook: {}
        )

        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(
            store: temporary.store,
            catalog: catalog,
            desktop: desktop,
            enrichment: enrichment
        )
        #expect(history.isMediaTranscriptionAvailable)

        // Searching a transcript term surfaces the Transcript badge and snippet.
        history.searchText = "zero-copy"
        #expect(history.visibleItems.map(\.id) == [ytItem.id])
        let match = try #require(history.searchMatch(for: ytItem.id))
        #expect(match.primaryBadge?.field == .transcript)
        #expect(match.primaryBadge?.label == "Transcript")
        #expect(match.primarySnippet?.contains("Zero-copy") == true)
        history.searchText = ""

        // Off-main enrichment loader returns cues; YouTube cue click opens exact timestamp URL.
        let loadedYT = await history.loadEnrichment(for: ytItem.id)
        #expect(loadedYT.transcriptCues == cues)
        history.seekMedia(item: ytItem, to: 95)
        #expect(openedURLs.last?.absoluteString == "https://www.youtube.com/watch?v=abcdefghijk&t=95s")

        // Local audio/video cue click sets pendingMediaSeek and transitions into Review.
        history.seekMedia(item: audioItem, to: 14)
        #expect(history.isReviewing)
        #expect(history.pendingMediaSeek?.itemID == audioItem.id)
        #expect(history.pendingMediaSeek?.seconds == 14)

        // Inspector + Review render transcript cues without crashing.
        history.isInspecting = true
        let window = HistoryWindow(history: history)
        defer { window.close() }
        window.setContentSize(NSSize(width: 960, height: 560))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(160))
        let rendered = try render(window, named: "history-media-transcript")
        #expect(rendered.pixelsWide > 0 && rendered.pixelsHigh > 0)

        // Switching stores clears pendingMediaSeek cleanly.
        history.setStore(secondStore.store)
        #expect(history.pendingMediaSeek == nil)
    }

    @Test func structuredEntitiesAndProductComparisonWorkbenchFilterRenderAndRefreshManually() async throws {
        final class StubEntityProvider: EntityProviding, @unchecked Sendable {
            let isAvailable: Bool
            var summariesByID: [ItemID: ItemEntitySummary]
            var historiesByKey: [String: ProductPriceHistory]
            var refreshedIDs: [ItemID] = []

            init(
                isAvailable: Bool,
                summariesByID: [ItemID: ItemEntitySummary] = [:],
                historiesByKey: [String: ProductPriceHistory] = [:]
            ) {
                self.isAvailable = isAvailable
                self.summariesByID = summariesByID
                self.historiesByKey = historiesByKey
            }

            func entitySummary(for itemID: ItemID) -> ItemEntitySummary {
                guard isAvailable else { return .empty }
                return summariesByID[itemID] ?? .empty
            }

            func matchingItemIDs(for filter: EntityFilter) -> Set<ItemID> {
                guard isAvailable, !filter.isEmpty else { return [] }
                return Set(summariesByID.compactMap { id, summary in
                    summary.entities.contains(where: { filter.matches($0) }) ? id : nil
                })
            }

            func priceHistory(for item: Item) -> ProductPriceHistory? {
                guard isAvailable else { return nil }
                return historiesByKey[ProductPriceHistory.canonicalKey(for: item)]
            }

            func priceHistories(for items: [Item]) -> [ItemID: ProductPriceHistory] {
                guard isAvailable else { return [:] }
                var out: [ItemID: ProductPriceHistory] = [:]
                for item in items {
                    if let h = historiesByKey[ProductPriceHistory.canonicalKey(for: item)] {
                        out[item.id] = h
                    }
                }
                return out
            }

            func refreshPrices(
                for items: [Item],
                onProgress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
            ) async throws -> PriceRefreshSummary {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                var obsByID: [ItemID: PriceObservation] = [:]
                for (idx, item) in items.enumerated() {
                    refreshedIDs.append(item.id)
                    let obs = PriceObservation(
                        observedAt: Date(timeIntervalSince1970: 1_800_005_000),
                        price: "$179.00",
                        currency: "USD",
                        availability: "In Stock",
                        sourceURL: ProductPriceHistory.productURL(for: item)
                    )
                    let key = ProductPriceHistory.canonicalKey(for: item)
                    var existing = historiesByKey[key]?.observations ?? []
                    existing.append(obs)
                    historiesByKey[key] = ProductPriceHistory(itemKey: key, observations: existing)
                    obsByID[item.id] = obs
                    onProgress(idx + 1, items.count)
                }
                return PriceRefreshSummary(
                    checkedCount: items.count,
                    updatedCount: items.count,
                    unchangedCount: 0,
                    failedCount: 0,
                    observationsByItemID: obsByID
                )
            }
        }

        let temporary = try TemporaryStore()
        let secondStore = try TemporaryStore()
        let like = reactions[0]
        let love = reactions[1]

        let paperItem = try temporary.store.save(
            Capture(content: .text("Compiler paper mentioning github.com/apple/swift"), title: "Swift Architecture"),
            reaction: like, method: .clipboard, date: start
        )
        let productUSD = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example.com/keyboard"))),
                title: "Mechanical Keyboard",
                product: ProductSnapshot(price: "$199.00", currency: "USD", brand: "KeyCo", merchant: "Shop")
            ),
            reaction: like, method: .browserExtension, date: start.addingTimeInterval(60)
        )
        let productEUR = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example.eu/stand"))),
                title: "Aluminum Stand",
                product: ProductSnapshot(price: "€89.00", currency: "EUR", brand: "DeskLab")
            ),
            reaction: love, method: .browserExtension, date: start.addingTimeInterval(120)
        )

        let repoEntity = ExtractedEntity(kind: .githubRepo, value: "apple/swift")
        let doiEntity = ExtractedEntity(kind: .doi, value: "10.1145/99999")
        let bib = PDFBibliography(
            title: "Swift Concurrency Architecture",
            authors: ["Jane Doe", "John Roe"],
            abstract: "An overview of actor isolation and deterministic scheduling.",
            doi: "10.1145/99999",
            pageCount: 14
        )
        let provider = StubEntityProvider(
            isAvailable: true,
            summariesByID: [
                paperItem.id: ItemEntitySummary(entities: [repoEntity, doiEntity], bibliography: bib),
            ],
            historiesByKey: [
                ProductPriceHistory.canonicalKey(for: productUSD): ProductPriceHistory(
                    itemKey: ProductPriceHistory.canonicalKey(for: productUSD),
                    observations: [
                        PriceObservation(observedAt: start.addingTimeInterval(300), price: "$189.00", currency: "USD", availability: "In Stock"),
                    ]
                ),
            ]
        )

        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(
            store: temporary.store,
            catalog: catalog,
            entities: provider
        )
        #expect(history.isEntityExtractionAvailable)
        #expect(history.allProductItems.count == 2)

        // Entity filter narrows visible items and toggles cleanly.
        history.filterByEntity(repoEntity)
        #expect(history.hasActiveEntityFilter)
        #expect(history.visibleItems.map(\.id) == [paperItem.id])

        // Revealing a filtered-out item clears entityFilter cleanly.
        history.revealItem(productUSD.id)
        #expect(history.entityFilter.isEmpty)
        #expect(history.selection == [productUSD.id])

        // Off-main loaders return entity summary and durable price history.
        let loadedSummary = await history.loadEntitySummary(for: paperItem.id)
        #expect(loadedSummary.entities == [repoEntity, doiEntity])
        #expect(loadedSummary.bibliography == bib)
        let loadedPrice = await history.loadPriceHistory(for: productUSD)
        #expect(loadedPrice?.latestObservation?.price == "$189.00")

        // Manual price refresh updates observations and bumps enrichmentGeneration.
        let generationBefore = history.enrichmentGeneration
        let progressCount = OSAllocatedUnfairLock(initialState: 0)
        let refreshResult = try await history.refreshProductPrices(for: [productUSD]) { _, _ in
            progressCount.withLock { $0 += 1 }
        }
        #expect(refreshResult.checkedCount == 1)
        #expect(refreshResult.updatedCount == 1)
        #expect(progressCount.withLock { $0 } == 1)
        #expect(history.enrichmentGeneration == generationBefore + 1)

        // Render HistoryWindow with Inspector showing entities/bibliography + entity filter bar.
        history.select(paperItem.id)
        history.filterByEntity(repoEntity)
        history.isInspecting = true
        let window = HistoryWindow(history: history)
        defer { window.close() }
        window.setContentSize(NSSize(width: 960, height: 560))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(180))
        let renderedHistory = try render(window, named: "history-entities-inspector")
        #expect(renderedHistory.pixelsWide > 0 && renderedHistory.pixelsHigh > 0)

        // Render ProductComparisonSheet directly in a hosted NSWindow.
        let sheetWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 580),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        sheetWindow.isReleasedWhenClosed = false
        defer { sheetWindow.close() }
        sheetWindow.contentView = NSHostingView(
            rootView: ProductComparisonSheet(
                request: ProductComparisonRequest(sessionID: history.sessionID, initialReactionID: nil),
                history: history
            )
        )
        sheetWindow.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(160))
        let renderedSheet = try render(sheetWindow, named: "product-comparison-workbench")
        #expect(renderedSheet.pixelsWide > 0 && renderedSheet.pixelsHigh > 0)

        // Switching stores clears active entity filters.
        history.setStore(secondStore.store)
        #expect(history.entityFilter.isEmpty)

        // Open-source / v1 builds keep entity extraction and manual price refresh strictly gated off.
        let lockedHistory = History(
            store: temporary.store,
            catalog: catalog,
            entities: StubEntityProvider(isAvailable: false)
        )
        #expect(!lockedHistory.isEntityExtractionAvailable)
        #expect(await lockedHistory.loadEntitySummary(for: paperItem.id).isEmpty)
        #expect(await lockedHistory.loadPriceHistory(for: productUSD) == nil)
        await #expect(throws: ProCapabilityError.unconfigured) {
            _ = try await lockedHistory.refreshProductPrices(for: [productUSD]) { _, _ in }
        }
        _ = productEUR
    }

    @Test func archiveHealthCockpitLoadsAuditsRepairsRendersAndEnforcesV2Gate() async throws {
        final class StubHealthAuditor: ArchiveHealthAuditing, @unchecked Sendable {
            let isAvailable: Bool
            var cachedRecords: [LinkHealthRecord] = []
            var waybackResult: WaybackSnapshot?

            init(isAvailable: Bool) {
                self.isAvailable = isAvailable
            }

            func overview(for snapshot: StoreSnapshot, in store: ItemStore) -> ArchiveHealthOverview {
                guard isAvailable else { return .empty }
                return ArchiveHealthOverview(
                    storage: store.storageHygieneReport(snapshot: snapshot),
                    provenance: store.auditImageProvenance(snapshot: snapshot),
                    cachedLinkHealth: cachedRecords
                )
            }

            func auditLinks(
                _ items: [Item],
                onProgress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
            ) async throws -> LinkAuditSummary {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                var out: [LinkHealthRecord] = []
                for (index, item) in items.enumerated() {
                    if case .link(let url) = item.payload {
                        out.append(LinkHealthRecord(
                            itemID: item.id,
                            url: url,
                            state: .dying,
                            httpStatusCode: 404,
                            checkedAt: Date(timeIntervalSince1970: 1_800_005_000)
                        ))
                    }
                    onProgress(index + 1, items.count)
                }
                cachedRecords = out
                return LinkAuditSummary(
                    checkedCount: out.count,
                    healthyCount: 0,
                    dyingCount: out.count,
                    restrictedCount: 0,
                    unreachableCount: 0,
                    records: out
                )
            }

            func lookupWaybackSnapshot(for item: Item) async throws -> WaybackSnapshot? {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                if let waybackResult,
                   let idx = cachedRecords.firstIndex(where: { $0.itemID == item.id })
                {
                    cachedRecords[idx].waybackURL = waybackResult.archiveURL
                    cachedRecords[idx].waybackCapturedAt = waybackResult.formattedDate
                }
                return waybackResult
            }

            func repairProvenance(for itemIDs: [ItemID], in store: ItemStore) async throws -> ProvenanceRepairReport {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                return try store.repairImageProvenance(for: itemIDs)
            }

            func shareDuplicateStorage(in store: ItemStore) async throws -> StorageSharingReport {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                return try store.shareStorageOfDuplicates()
            }
        }

        let temporary = try TemporaryStore()
        let like = reactions[0]
        let dyingLink = try temporary.store.save(
            Capture(content: .link(try #require(URL(string: "https://old.example.com/gone"))), title: "Legacy Post"),
            reaction: like, method: .browserExtension, date: start
        )
        let image = try temporary.store.save(
            Capture(content: .image(try pngData(width: 32, height: 32, color: .systemGreen), typeIdentifier: "public.png"), title: "Sample"),
            reaction: like, method: .drop, date: start.addingTimeInterval(30)
        )

        let auditor = StubHealthAuditor(isAvailable: true)
        auditor.waybackResult = WaybackSnapshot(
            originalURL: try #require(URL(string: "https://old.example.com/gone")),
            archiveURL: try #require(URL(string: "https://web.archive.org/web/20240501000000/https://old.example.com/gone")),
            timestamp: "20240501000000"
        )

        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(
            store: temporary.store,
            catalog: catalog,
            archiveHealth: auditor
        )
        #expect(history.isArchiveHealthAvailable)
        #expect(history.allLinkItems.map(\.id) == [dyingLink.id])

        // On-demand audit runs, reports progress, and populates cachedLinkHealth.
        let genBefore = history.enrichmentGeneration
        let progress = OSAllocatedUnfairLock(initialState: 0)
        let summary = try await history.auditSavedLinks(for: history.allLinkItems) { _, _ in
            progress.withLock { $0 += 1 }
        }
        #expect(summary.dyingCount == 1)
        #expect(progress.withLock { $0 } == 1)
        #expect(history.enrichmentGeneration == genBefore + 1)

        // Opt-in Wayback lookup attaches archive URL cleanly.
        let foundWayback = try await history.lookupWaybackSnapshot(for: dyingLink)
        #expect(foundWayback?.formattedDate == "2024-05-01")

        let overview = await history.loadArchiveHealthOverview()
        #expect(overview.storage.totalItems == 2)
        #expect(overview.provenance.scannedImageCount == 1)
        #expect(overview.cachedLinkHealth.first?.waybackCapturedAt == "2024-05-01")

        // Render ArchiveHealthSheet directly in a hosted NSWindow with isReleasedWhenClosed = false.
        let sheetWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        sheetWindow.isReleasedWhenClosed = false
        defer { sheetWindow.close() }
        sheetWindow.contentView = NSHostingView(
            rootView: ArchiveHealthSheet(
                request: ArchiveHealthRequest(sessionID: history.sessionID),
                history: history
            )
        )
        sheetWindow.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(160))
        let rendered = try render(sheetWindow, named: "archive-health-cockpit")
        #expect(rendered.pixelsWide > 0 && rendered.pixelsHigh > 0)

        // Locked / open-source builds keep Archive Health gated off cleanly.
        let lockedHistory = History(
            store: temporary.store,
            catalog: catalog,
            archiveHealth: StubHealthAuditor(isAvailable: false)
        )
        #expect(!lockedHistory.isArchiveHealthAvailable)
        #expect(await lockedHistory.loadArchiveHealthOverview() == .empty)
        await #expect(throws: ProCapabilityError.unconfigured) {
            _ = try await lockedHistory.auditSavedLinks(for: [dyingLink]) { _, _ in }
        }
        await #expect(throws: ProCapabilityError.unconfigured) {
            _ = try await lockedHistory.lookupWaybackSnapshot(for: dyingLink)
        }
        await #expect(throws: ProCapabilityError.unconfigured) {
            _ = try await lockedHistory.repairArchiveProvenance(for: [image.id])
        }
    }

    @Test func smartAutomationSheetAndRediscoverReviewEnforceV2GateAndRenderCleanly() async throws {
        final class StubAutomator: SmartAutomating, @unchecked Sendable {
            let isAvailable: Bool
            private let lock = NSLock()
            private var rules: [FilingRule] = []
            private var journal: [FilingRuleJournalEntry] = []
            private var tagSettings: FinderTagMirrorSettings = .disabled

            init(isAvailable: Bool) { self.isAvailable = isAvailable }

            func filingRules() -> [FilingRule] {
                guard isAvailable else { return [] }
                return lock.withLock { rules }
            }

            func saveFilingRules(_ newRules: [FilingRule]) throws {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                lock.withLock { rules = newRules }
            }

            func filingRuleJournal(limit: Int) -> [FilingRuleJournalEntry] {
                guard isAvailable else { return [] }
                return lock.withLock { Array(journal.prefix(limit)) }
            }

            func finderTagMirrorSettings() -> FinderTagMirrorSettings {
                guard isAvailable else { return .disabled }
                return lock.withLock { tagSettings }
            }

            func saveFinderTagMirrorSettings(_ settings: FinderTagMirrorSettings) throws {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                lock.withLock { tagSettings = settings }
            }

            func previewFilingRules(
                _ rules: [FilingRule],
                snapshot: StoreSnapshot,
                in store: ItemStore,
                enrichment: any EnrichmentReading,
                entities: any EntityProviding
            ) throws -> FilingRulePreview {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                let actions = snapshot.items.compactMap { item -> FilingRulePlannedAction? in
                    guard let rule = rules.first(where: \.isEnabled),
                          let target = rule.targetReactionID,
                          item.reactionIdentifier != target
                    else { return nil }
                    return FilingRulePlannedAction(
                        ruleID: rule.id,
                        ruleName: rule.name,
                        itemID: item.id,
                        itemTitle: item.provenance.title ?? item.id.rawValue,
                        sourceReactionID: item.reactionIdentifier,
                        targetReactionID: target,
                        action: .move
                    )
                }
                return FilingRulePreview(
                    storePath: store.rootDirectory.path(percentEncoded: false),
                    isUbiquitousStore: false,
                    storageCopyNotice: "Local APFS clones supported.",
                    actions: actions
                )
            }

            func applyFilingRulePreview(_ preview: FilingRulePreview, in store: ItemStore) throws -> FilingRuleExecutionReport {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                var movedActions: [FilingRuleJournalAction] = []
                for action in preview.actions {
                    guard let found = store.item(id: action.itemID),
                          let target = action.targetReactionID
                    else { continue }
                    let moved = try store.move(found.item, to: target)
                    movedActions.append(
                        FilingRuleJournalAction(
                            ruleID: action.ruleID,
                            ruleName: action.ruleName,
                            action: .move,
                            originalItemID: found.item.id,
                            originalReactionID: found.item.reactionIdentifier,
                            resultingItemID: moved.id,
                            resultingReactionID: moved.reactionIdentifier
                        )
                    )
                }
                let entry = FilingRuleJournalEntry(
                    storePath: preview.storePath,
                    ruleNames: ["Move Test"],
                    actions: movedActions
                )
                lock.withLock { journal.insert(entry, at: 0) }
                return FilingRuleExecutionReport(journalEntryID: entry.id, movedCount: movedActions.count)
            }

            func undoFilingRuleJournalEntry(id: UUID, in store: ItemStore) throws -> FilingRuleUndoReport {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                let entry = lock.withLock { journal.first(where: { $0.id == id }) }
                guard let entry else { return FilingRuleUndoReport(journalEntryID: id) }
                var movedBack = 0
                for action in entry.actions.reversed() {
                    if let found = store.item(id: action.resultingItemID) {
                        _ = try store.move(found.item, to: action.originalReactionID)
                        movedBack += 1
                    }
                }
                return FilingRuleUndoReport(journalEntryID: id, movedBackCount: movedBack)
            }

            func syncFinderTags(
                snapshot: StoreSnapshot,
                in store: ItemStore,
                settings: FinderTagMirrorSettings,
                dryRun: Bool
            ) throws -> FinderTagSyncReport {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                return store.syncFinderTags(snapshot: snapshot, settings: settings, dryRun: dryRun)
            }

            func generateDigest(
                period: DigestPeriod,
                snapshot: StoreSnapshot,
                enrichment: any EnrichmentReading,
                now: Date
            ) throws -> ArchiveDigestReport {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                return ArchiveDigestGenerator.generate(period: period, snapshot: snapshot, enrichment: enrichment, now: now)
            }

            func rediscoverEntries(
                snapshot: StoreSnapshot,
                enrichment: any EnrichmentReading,
                minimumAgeDays: Int,
                limit: Int,
                now: Date
            ) throws -> [RediscoverEntry] {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                return RediscoverQueueBuilder.build(
                    snapshot: snapshot,
                    enrichment: enrichment,
                    minimumAgeDays: minimumAgeDays,
                    limit: limit,
                    now: now
                )
            }
        }

        let temporary = try TemporaryStore()
        let like = reactions[0]
        let love = reactions[1]
        let now = Date()
        let oldNote = try temporary.store.save(
            Capture(content: .text("Forgotten architecture insight from 3 months ago"), title: "Architecture Insight"),
            reaction: like, method: .offlineSnapshot, date: now.addingTimeInterval(-90 * 86_400)
        )

        let automator = StubAutomator(isAvailable: true)
        let rule = FilingRule(
            name: "Promote Insights",
            condition: FilingRuleCondition(textContains: "architecture"),
            action: .move,
            targetReactionID: love.id
        )
        try automator.saveFilingRules([rule])

        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(
            store: temporary.store,
            catalog: catalog,
            automation: automator
        )
        #expect(history.isSmartAutomationAvailable)

        // Dry-run -> Apply -> Undo journal round-trip on History serialized mutation queue.
        let preview = try await history.previewFilingRules([rule])
        #expect(preview.moveCount == 1)
        let applied = try await history.applyFilingRulePreview(preview)
        #expect(applied.movedCount == 1)
        let journalID = try #require(applied.journalEntryID)
        let undone = try await history.undoFilingRuleJournalEntry(id: journalID)
        #expect(undone.movedBackCount == 1)

        // Rediscover Review Deck surfaces oldNote and enters Review mode with its reason banner!
        await history.beginRediscoverReview(minimumAgeDays: 30, limit: 10, now: now)
        #expect(history.isReviewing)
        #expect(history.section == .rediscover)
        #expect(history.reviewedItem?.id == oldNote.id)
        #expect(history.rediscoverReason(for: oldNote.id)?.contains("Offline snapshot") == true)

        // Render SmartAutomationSheet in a hosted NSWindow with isReleasedWhenClosed = false.
        let sheetWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        sheetWindow.isReleasedWhenClosed = false
        defer { sheetWindow.close() }
        sheetWindow.contentView = NSHostingView(
            rootView: SmartAutomationSheet(
                request: SmartAutomationRequest(sessionID: history.sessionID, initialTab: .digestsAndRediscover),
                history: history
            )
        )
        sheetWindow.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(160))
        let rendered = try render(sheetWindow, named: "smart-automation-sheet")
        #expect(rendered.pixelsWide > 0 && rendered.pixelsHigh > 0)

        // Locked / open-source builds keep Smart Automation strictly gated off.
        let lockedHistory = History(
            store: temporary.store,
            catalog: catalog,
            automation: StubAutomator(isAvailable: false)
        )
        #expect(!lockedHistory.isSmartAutomationAvailable)
        #expect(await lockedHistory.generateArchiveDigest(period: .weekly) == nil)
        #expect(await lockedHistory.loadRediscoverEntries().isEmpty)
        await #expect(throws: ProCapabilityError.unconfigured) {
            _ = try await lockedHistory.previewFilingRules([rule])
        }
        await #expect(throws: ProCapabilityError.unconfigured) {
            _ = try await lockedHistory.syncFinderTags(settings: FinderTagMirrorSettings(isEnabled: true), dryRun: true)
        }
    }

    @Test func askArchiveAndContextPacksEnforceV2GateAndRenderCleanly() async throws {
        final class StubContextPacks: ContextPackProviding, @unchecked Sendable {
            let isAvailable: Bool
            private let lock = NSLock()
            var packs: [MCPContextPack] = []
            var vaults: [NamedVault] = []
            var llm: LocalLLMSettings = .default

            init(isAvailable: Bool) { self.isAvailable = isAvailable }

            func contextPacks() -> [MCPContextPack] { lock.withLock { packs } }
            func contextPack(named name: String) -> MCPContextPack? {
                lock.withLock { packs.first { $0.name == MCPContextPack.normalizedSlug(name) } }
            }
            func saveContextPacks(_ newPacks: [MCPContextPack]) throws {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                lock.withLock { packs = newPacks }
            }
            func localLLMSettings() -> LocalLLMSettings { lock.withLock { llm } }
            func saveLocalLLMSettings(_ settings: LocalLLMSettings) throws {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                lock.withLock { llm = settings }
            }
            func namedVaults() -> [NamedVault] { lock.withLock { vaults } }
            func saveNamedVaults(_ newVaults: [NamedVault]) throws {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                lock.withLock { vaults = newVaults }
            }
            func defaultMCPPackName(for storeDirectory: URL) -> String? {
                guard isAvailable else { return nil }
                let target = StoreLocation.comparablePath(of: storeDirectory)
                return lock.withLock { vaults.first { $0.directoryPath == target }?.defaultMCPPackName }
            }
            func askArchive(
                question: String,
                packName: String?,
                snapshot: StoreSnapshot,
                in store: ItemStore,
                enrichment: any EnrichmentReading,
                semantic: any SemanticScoring,
                entities: any EntityProviding
            ) async throws -> ArchiveAnswer {
                guard isAvailable else { throw ProCapabilityError.unconfigured }
                let first = snapshot.items.first
                let citation = first.map {
                    ArchiveCitation(
                        index: 1,
                        itemID: $0.id,
                        title: $0.provenance.title ?? $0.id.rawValue,
                        reactionTitle: "Like",
                        filePath: store.fileURL(of: $0).nativePath,
                        captureDate: $0.captureDate,
                        excerpt: "Grounded match"
                    )
                }
                return ArchiveAnswer(
                    question: question,
                    answerMarkdown: "Grounded answer citing [1].",
                    citations: citation.map { [$0] } ?? [],
                    backendUsed: LocalLLMBackendKind.extractiveOnly.title,
                    packNameUsed: packName
                )
            }
        }

        let temporary = try TemporaryStore()
        let like = reactions[0]
        let saved = try temporary.store.save(
            Capture(content: .text("Zero-copy APFS notes"), title: "APFS Architecture"),
            reaction: like, method: .clipboard, date: start
        )
        let provider = StubContextPacks(isAvailable: true)
        provider.packs = [MCPContextPack(name: "engineering", title: "Engineering", allowedReactionIDs: [like.id])]
        provider.vaults = [
            NamedVault(name: "Personal", directoryPath: temporary.store.rootDirectory.path(percentEncoded: false), defaultMCPPackName: "engineering"),
        ]

        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(store: temporary.store, catalog: catalog, contextPacks: provider)
        #expect(history.isContextPacksAvailable)
        #expect(history.activeMCPPackName == "engineering")

        let answer = try await history.askArchive(question: "APFS", packName: "engineering")
        #expect(answer.citations.map(\.itemID) == [saved.id])

        // Render AskArchiveSheet & ContextPacksAndVaultsSheet in hosted NSWindows (isReleasedWhenClosed = false).
        let askWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        askWindow.isReleasedWhenClosed = false
        defer { askWindow.close() }
        askWindow.contentView = NSHostingView(
            rootView: AskArchiveSheet(request: AskArchiveRequest(sessionID: history.sessionID), history: history)
        )
        askWindow.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        let askImg = try render(askWindow, named: "ask-archive-sheet")
        #expect(askImg.pixelsWide > 0 && askImg.pixelsHigh > 0)

        let packsWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        packsWindow.isReleasedWhenClosed = false
        defer { packsWindow.close() }
        packsWindow.contentView = NSHostingView(
            rootView: ContextPacksAndVaultsSheet(request: ContextPacksRequest(sessionID: history.sessionID), history: history)
        )
        packsWindow.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        let packsImg = try render(packsWindow, named: "context-packs-vaults-sheet")
        #expect(packsImg.pixelsWide > 0 && packsImg.pixelsHigh > 0)

        // Open-source / v1 builds keep Ask Archive & Context Packs strictly gated off.
        let lockedHistory = History(store: temporary.store, catalog: catalog, contextPacks: StubContextPacks(isAvailable: false))
        #expect(!lockedHistory.isContextPacksAvailable)
        #expect(lockedHistory.activeMCPPackName == nil)
        await #expect(throws: ProCapabilityError.unconfigured) {
            _ = try await lockedHistory.askArchive(question: "APFS")
        }
    }

    /// Automated Multi-Vault Per-Store State Reset Invariant Harness:
    /// Verifies that switching stores via `ApplicationParts.switchToNamedVault` cleanly resets every
    /// per-store state field (`selection`, `activeSheet`, `isInspecting`, `pendingRevealItemID`,
    /// `revealedItemID`, `enrichmentGeneration`, `searchText`, `visualFilter`, `entityFilter`,
    /// `rediscoverEntries`, `isReviewing`, `section`, `undoableChanges`, store-scoped `webhooks`,
    /// and `activeMCPPackName`).
    @Test func storeSwitchResetsAllPerStoreStateFieldsCleanly() async throws {
        final class VaultPackProvider: ContextPackProviding, @unchecked Sendable {
            let isAvailable = true
            let vaults: [NamedVault]
            init(vaults: [NamedVault]) { self.vaults = vaults }
            func namedVaults() -> [NamedVault] { vaults }
            func defaultMCPPackName(for storeDirectory: URL) -> String? {
                let target = StoreLocation.comparablePath(of: storeDirectory)
                return vaults.first { $0.directoryPath == target }?.defaultMCPPackName
            }
        }

        final class InMemoryWebhookSecrets: DiscordWebhookSecretStoring, @unchecked Sendable {
            func save(_ webhookURL: DiscordWebhookURL, for destinationID: UUID) throws {}
            func load(for destinationID: UUID) throws -> DiscordWebhookURL {
                guard let url = DiscordWebhookURL(parsing: "https://discord.com/api/webhooks/123456789012345678/SECRET_TOKEN_ALPHA_12345") else {
                    throw DiscordWebhookKeychainError.notFound
                }
                return url
            }
            func delete(for destinationID: UUID) throws {}
        }

        let vaultA = try TemporaryStore()
        let vaultB = try TemporaryStore()
        let like = reactions[0]
        let itemA = try vaultA.store.save(
            Capture(content: .text("Vault A note"), title: "Personal Note"),
            reaction: like, method: .clipboard, date: start
        )
        _ = try vaultB.store.save(
            Capture(content: .text("Vault B note"), title: "Work Spec"),
            reaction: like, method: .clipboard, date: start
        )

        let destination = DiscordWebhookDestination(name: "Personal Channel")
        try vaultA.settings.mutate { settings in
            settings.discordWebhooks = [destination]
            _ = settings.setWebhookBinding(destination.id, for: like, in: vaultA.store.rootDirectory)
        }

        let namedA = NamedVault(
            name: "Personal",
            directoryPath: StoreLocation.comparablePath(of: vaultA.store.rootDirectory),
            defaultMCPPackName: "personal-pack"
        )
        let namedB = NamedVault(
            name: "Work Engineering",
            directoryPath: StoreLocation.comparablePath(of: vaultB.store.rootDirectory),
            defaultMCPPackName: "engineering-pack"
        )
        let capabilities = ProCapabilities(contextPacks: VaultPackProvider(vaults: [namedA, namedB]))

        let parts = ApplicationParts(
            storeDirectory: vaultA.store.rootDirectory,
            settings: vaultA.settings,
            preferences: Preferences(defaults: UserDefaults(suiteName: "ulb-vault-reset-\(UUID().uuidString)")!),
            capabilities: capabilities,
            discordWebhookSecretStore: InMemoryWebhookSecrets()
        )
        defer { parts.stop() }
        let history = parts.history
        history.apply(vaultA.store.snapshot())
        await history.waitForQuery()

        // Dirty EVERY per-store state field in Vault A!
        history.selection = [itemA.id]
        history.isInspecting = true
        history.searchText = "Personal"
        history.visualFilter = VisualFilter(targetColorHex: "#112233")
        history.entityFilter = EntityFilter(kind: .githubRepo, value: "apple/swift")
        history.revealedItemID = itemA.id
        history.beginAskArchive()
        history.beginReview()
        #expect(history.activeMCPPackName == "personal-pack")
        #expect(parts.discordWebhooks.boundDestination(for: like, in: vaultA.store.rootDirectory)?.id == destination.id)

        // Switch to Named Vault B!
        let switched = parts.switchToNamedVault(namedB)
        #expect(switched)
        #expect(StoreLocation.comparablePath(of: parts.store.rootDirectory) == namedB.directoryPath)

        // Verify EVERY SINGLE per-store state field reset cleanly with zero bleed from Vault A!
        #expect(history.selection.isEmpty)
        #expect(history.activeSheet == nil)
        #expect(!history.isInspecting)
        #expect(history.pendingRevealItemID == nil)
        #expect(history.revealedItemID == nil)
        #expect(history.inspectorScrollTarget == nil)
        #expect(history.pendingMediaSeek == nil)
        #expect(history.enrichmentGeneration == 0)
        #expect(history.searchText.isEmpty)
        #expect(history.visualFilter.isEmpty)
        #expect(history.entityFilter.isEmpty)
        #expect(history.rediscoverEntries.isEmpty)
        #expect(!history.isReviewing)
        #expect(history.section == .all)
        #expect(history.undoableChanges.isEmpty)
        #expect(history.activeMCPPackName == "engineering-pack")
        // Store-scoped webhook binding from Vault A does NOT leak onto Vault B!
        #expect(parts.discordWebhooks.boundDestination(for: like, in: vaultB.store.rootDirectory) == nil)
    }
}
