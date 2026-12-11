// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct StoreScalingTests {
    @Test func reverseIndexUpdatesSubjectAndBlueskyAliases() {
        let cache = SnapshotEntryCache()
        let folder = SnapshotEntryCache.ExternalFolderKey(reactionID: ReactionID("bluesky"), folderName: "Bluesky")
        let fingerprint = SnapshotEntryCache.FileFingerprint(deviceID: 1, inode: 2, fileSize: 3, mtimeNs: 4, ctimeNs: 5)
        func matches(_ key: String) -> [String] {
            cache.matchingExternalFileNames(in: folder, subjectKey: key, external: .likeOnBluesky)
        }

        cache.recordExternalEntry(
            .init(fingerprint: fingerprint, isDataless: false, subjectKey: "did:plc:first/old"),
            fileName: "post.txt", in: folder
        )
        #expect(matches("did:plc:first/old") == ["post.txt"])
        #expect(matches("alice.bsky.social/old") == ["post.txt"])

        cache.recordExternalEntry(
            .init(fingerprint: fingerprint, isDataless: false, subjectKey: "did:plc:second/new"),
            fileName: "post.txt", in: folder
        )
        #expect(matches("did:plc:first/old").isEmpty)
        #expect(matches("alice.bsky.social/old").isEmpty)
        #expect(matches("alice.bsky.social/new") == ["post.txt"])
        cache.removeExternalEntries(fileNames: ["post.txt"], in: folder)
        #expect(matches("did:plc:second/new").isEmpty)
        #expect(matches("alice.bsky.social/new").isEmpty)
        #expect(cache.externalEntries(for: folder).1.isEmpty)
    }

    @Test func catalogRewritesOnlyDirtySegmentsAndRejectsStoreDescendants() throws {
        let temporary = try TemporaryStore()
        let root = temporary.store.rootDirectory
        let inside = root.appending(path: "cache", directoryHint: .isDirectory)
        let rejected = ItemStore(rootDirectory: root, catalogCacheDirectory: inside)
        let directory = temporary.directory.appending(path: "catalog", directoryHint: .isDirectory)
        let writer = ItemStore(rootDirectory: root, catalogCacheDirectory: directory)
        let reaction = Reaction.standard[0]
        for number in 0..<20 {
            _ = try writer.save(
                Capture(content: .text("Catalog item \(number)"), title: "Item \(number)"),
                reaction: reaction, method: .clipboard
            )
        }
        let snapshot = writer.snapshot()
        writer.snapshotCache.flushPersistence()
        _ = rejected.snapshot()
        rejected.snapshotCache.flushPersistence()
        #expect(!FileManager.default.fileExists(atPath: inside.path))
        #expect(StoreCatalogCache.validatedDirectory(root, outside: root) == nil)

        let changed = try #require(snapshot.items.first)
        let key = SnapshotEntryCache.Key(reactionID: reaction.id, relativePath: changed.id.rawValue)
        let dirtySegment = StoreCatalogCache.segmentFile(StoreCatalogCache.segment(for: key), in: directory)
        let segments = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(segments.count > 1)
        let sentinel = Date(timeIntervalSince1970: 1_600_000_000)
        for segment in segments {
            try FileManager.default.setAttributes([.modificationDate: sentinel], ofItemAtPath: segment.nativePath)
        }
        try Data("Updated catalog content".utf8).write(to: writer.fileURL(of: changed))
        _ = writer.snapshot()
        writer.snapshotCache.flushPersistence()
        for segment in segments {
            let attributes = try FileManager.default.attributesOfItem(atPath: segment.nativePath)
            let date = try #require(attributes[.modificationDate] as? Date)
            #expect((date != sentinel) == (segment.lastPathComponent == dirtySegment.lastPathComponent))
        }
    }

    @Test func oversizedCatalogRecordLeavesOtherRecordsAndSegmentsReadable() throws {
        let temporary = try TemporaryStore()
        let directory = temporary.directory.appending(path: "catalog", directoryHint: .isDirectory)
        let reaction = Reaction.standard[0]
        let storePath = StoreLocation.comparablePath(of: temporary.store.rootDirectory)
        func key(_ name: String) -> SnapshotEntryCache.Key {
            .init(reactionID: reaction.id, folderName: reaction.folderName, fileName: name)
        }
        func entry(for key: SnapshotEntryCache.Key, rawText: String) -> SnapshotEntryCache.Entry {
            .init(
                fingerprint: .init(deviceID: 1, inode: 2, fileSize: 3, mtimeNs: 4, ctimeNs: 5),
                isDataless: false,
                item: Item(
                    id: ItemID("\(key.folderName)/\(key.fileName)"), reactionIdentifier: key.reactionID,
                    payload: .text("body"), provenance: Provenance(method: nil), captureDate: Date()
                ),
                fileSize: 3, modificationDate: nil, rawSearchableText: rawText, foldedSearchableText: ""
            )
        }

        let large = key("oversized.txt")
        let segment = StoreCatalogCache.segment(for: large)
        let others = (0..<4000).map { key("item-\($0).txt") }
        let small = try #require(others.first { StoreCatalogCache.segment(for: $0) == segment })
        let other = try #require(others.first { StoreCatalogCache.segment(for: $0) != segment })
        let cache = SnapshotEntryCache(cacheDirectory: directory, storePath: storePath)
        let revision = cache.snapshotEntries().0
        cache.replaceAll(with: [
            large: entry(for: large, rawText: String(repeating: "x", count: StoreCatalogCache.maximumSegmentBytes + 1)),
            small: entry(for: small, rawText: "small"),
            other: entry(for: other, rawText: "another shard"),
        ], from: revision)
        cache.flushPersistence()

        let loaded = try #require(StoreCatalogCache.load(from: directory, expectedStorePath: storePath))
        #expect(Set(loaded.entries.keys) == [small, other])
        let file = StoreCatalogCache.segmentFile(segment, in: directory)
        let size = try #require(FileManager.default.attributesOfItem(atPath: file.nativePath)[.size] as? NSNumber)
        #expect(size.intValue <= StoreCatalogCache.maximumSegmentBytes)
    }

    @Test func desktopProtectionAndMobileDirectoryPolicy() {
        #expect(!StoreLocation.permitsStorePath("/private/var/mobile/Containers/Shared", appliesDesktopProtection: true))
        #expect(StoreLocation.permitsStorePath("/private/var/mobile/Containers/Shared", appliesDesktopProtection: false))
        #expect(!StoreLocation.permitsStorePath("/private/var/db", appliesDesktopProtection: true))
        #expect(StoreLocation.permitsStorePath("/private/var/folders/example", appliesDesktopProtection: true))
        #expect(!StoreLocation.permitsStorePath("/System/Library", appliesDesktopProtection: true))
        #if os(macOS)
        #expect(!StoreLocation.isSelectableDirectory(URL(fileURLWithPath: "/private/var/db", isDirectory: true)))
        #endif
    }

    @Test func rankedPagesAndMismatchedOrdinalSourcesMatchLinearScan() throws {
        let reaction = Reaction.standard[0]
        let items = (0..<90).map { number in
            Item(
                id: ItemID("item-\(number)"), reactionIdentifier: reaction.id,
                payload: .text("shared match"), provenance: Provenance(method: nil),
                captureDate: Date(timeIntervalSinceReferenceDate: Double(number % 3))
            )
        }
        let snapshot = StoreSnapshot(reactions: [reaction], groups: [], items: items)
        let service = QueryService()
        let query = ItemQuery(words: ["shared"])
        let linear = service.execute(query, among: items, externalReactionIDs: [], ranking: .relevance)
        for (offset, limit) in [(0, 1), (2, 17), (75, 30), (200, 7), (Int.max, Int.max)] {
            let result = service.execute(query, in: snapshot, offset: offset, limit: limit, ranking: .relevance)
            #expect(result.totalCount == linear.totalCount)
            #expect(result.matches == Array(linear.matches.dropFirst(offset).prefix(limit)))
        }

        let differentItems = [items[89], items[2]]
        let stale = service.execute(
            query, among: differentItems, externalReactionIDs: [], searchIndex: snapshot.searchIndex
        )
        #expect(stale.matches.map(\.item) == differentItems)
        let reordered = Array(items.reversed())
        #expect(service.execute(
            query, among: reordered, externalReactionIDs: [], searchIndex: snapshot.searchIndex
        ).matches.map(\.item) == reordered)
    }

    @Test func newestPageOnlyFetchesEnrichmentForVerificationAndReturnedItems() {
        final class Reader: EnrichmentReading, @unchecked Sendable {
            private let lock = NSLock()
            private var batches: [[ItemID]] = []
            let ids: Set<ItemID>

            init(ids: Set<ItemID>) { self.ids = ids }

            var requestedBatches: [[ItemID]] { lock.withLock { batches } }
            func ocrText(for itemID: ItemID) -> String? { nil }
            func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { ids }
            func bulkTexts(for itemIDs: [ItemID]) -> [ItemID: EnrichmentTexts] {
                lock.withLock { batches.append(itemIDs) }
                return Dictionary(uniqueKeysWithValues: itemIDs.map { ($0, EnrichmentTexts(ocrText: "shared")) })
            }
        }
        let reaction = Reaction.standard[0]
        let items = (0..<100).map { number in
            Item(
                id: ItemID("item-\(number)"), reactionIdentifier: reaction.id,
                payload: .text(number == 99 ? "enrichment only" : "shared metadata"),
                provenance: Provenance(method: nil), captureDate: Date()
            )
        }
        let reader = Reader(ids: Set(items.map(\.id)))
        let snapshot = StoreSnapshot(reactions: [reaction], groups: [], items: items)
        let result = QueryService(enrichment: reader).execute(ItemQuery(words: ["shared"]), in: snapshot, offset: 3, limit: 2)
        #expect(result.totalCount == 100)
        #expect(result.matches.map(\.item) == Array(items[3..<5]))
        #expect(result.matches.allSatisfy { $0.snippets[.ocr] == "shared" })
        #expect(reader.requestedBatches == [[items[99].id], [items[3].id, items[4].id]])

        let itemReader = Reader(ids: Set(items.map(\.id)))
        let selected = QueryService(enrichment: itemReader).items(matching: ItemQuery(words: ["shared"]), in: snapshot)
        #expect(selected == items)
        #expect(itemReader.requestedBatches == [[items[99].id]])
    }

    @Test func residentBodyPostingsAvoidRepeatedContentReadsAndInvalidateOnChange() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let reaction = Reaction.standard[0]
        let prefix = String(repeating: "filler ", count: 800)
        let item = try store.save(
            Capture(content: .text(prefix + "needle-original"), title: "Long Note"),
            reaction: reaction, method: .clipboard
        )
        let snapshot = store.snapshot()
        let index = snapshot.searchIndex
        let ordinal = try #require(snapshot.items.firstIndex(where: { $0.id == item.id }))
        let current = index.validateBodies(in: store)
        #expect(current.texts[ordinal]?.hasSuffix("needle-original") == true)
        #expect(index.candidateIndices(forFoldedWords: ["missing"], extraMatchingIDs: []) == [])
        let service = QueryService(store: store)
        let original = ItemQuery(words: ["needle-original"])
        for _ in 0..<3 {
            #expect(service.items(matching: original, in: snapshot).map(\.id) == [item.id])
        }

        try Data((prefix + "needle-changed").utf8).write(to: store.fileURL(of: item))
        #expect(index.validateBodies(in: store).staleOrdinals == [ordinal])
        #expect(service.items(matching: original, in: snapshot).isEmpty)
        #expect(service.items(matching: ItemQuery(words: ["needle-changed"]), in: snapshot).map(\.id) == [item.id])
    }
}
