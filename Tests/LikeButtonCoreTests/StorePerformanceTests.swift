import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct StorePerformanceTests {
    private static let minimalPNG = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
    ])

    private final class AtomicBool: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool

        init(_ initialValue: Bool) {
            self.value = initialValue
        }

        func get() -> Bool {
            lock.withLock { value }
        }

        func set(_ newValue: Bool) {
            lock.withLock { value = newValue }
        }
    }

    private static func milliseconds(of duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1e15
    }

    @Test func benchmarkTwoThousandItemStoreSnapshotAndQuery() throws {
        let temporary = try TemporaryStore()
        let reactions = temporary.store.reactions()
        #expect(!reactions.isEmpty)

        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let safari = SourceApplication(identifier: "com.apple.Safari", name: "Safari")
        let itemCount = 2_000

        for index in 0..<itemCount {
            let reaction = reactions[index % reactions.count]
            let date = baseDate.addingTimeInterval(Double(index))
            let hasSearchMarker = (index % 25 == 0)
            let marker = hasSearchMarker ? " architecture benchmark" : ""

            switch index % 3 {
            case 0:
                let url = URL(string: "https://example.org/articles/\(index)")!
                let pageURL = URL(string: "https://example.org/feed/\(index % 17)")!
                try temporary.store.save(
                    Capture(
                        content: .link(url),
                        sourceURL: url,
                        title: "Article \(index)\(marker)",
                        pageURL: pageURL,
                        pageTitle: "Engineering Digest \(index % 17)"
                    ),
                    reaction: reaction,
                    method: .browserExtension,
                    application: safari,
                    date: date
                )
            case 1:
                try temporary.store.save(
                    Capture(
                        content: .text("Synthetic note \(index) covering storage layout\(marker) and metadata."),
                        title: "Note \(index)",
                        pageURL: URL(string: "https://notes.example.org/\(index)")
                    ),
                    reaction: reaction,
                    method: .clipboard,
                    date: date
                )
            default:
                try temporary.store.save(
                    Capture(
                        content: .image(Self.minimalPNG, typeIdentifier: "public.png"),
                        sourceURL: URL(string: "https://cdn.example.org/img/\(index).png"),
                        title: "Diagram \(index)\(marker)",
                        pageTitle: "Gallery \(index % 13)"
                    ),
                    reaction: reaction,
                    method: .drop,
                    application: safari,
                    date: date
                )
            }
        }

        let cacheDirectory = temporary.directory.appending(path: "disposable-benchmark.catalog")

        // Use a fresh ItemStore instance so the first snapshot is genuinely cold.
        let store = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: cacheDirectory)
        let clock = ContinuousClock()

        let coldStart = clock.now
        let coldSnapshot = store.snapshot(preparing: false)
        let coldDuration = clock.now - coldStart
        #expect(coldSnapshot.items.count == itemCount)
        store.snapshotCache.flushPersistence()

        // Fresh process simulation reading from the disposable on-disk catalog cache.
        let persistedStore = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: cacheDirectory)
        let persistedColdStart = clock.now
        let persistedColdSnapshot = persistedStore.snapshot(preparing: false)
        let persistedColdDuration = clock.now - persistedColdStart
        #expect(persistedColdSnapshot == coldSnapshot)

        // Add 1 new item, then measure warm snapshot.
        try store.save(
            Capture(
                content: .text("Incremental note after cold snapshot architecture benchmark"),
                title: "Incremental Note"
            ),
            reaction: reactions[0],
            method: .clipboard,
            date: baseDate.addingTimeInterval(Double(itemCount + 1))
        )

        let warmStart = clock.now
        let warmSnapshot = store.snapshot(preparing: false)
        let warmDuration = clock.now - warmStart
        #expect(warmSnapshot.items.count == itemCount + 1)

        // Measure multi-word QueryService execution across the snapshot (first query builds lazy SearchIndex, second uses warm index).
        let queryService = QueryService(store: store)
        let firstQueryStart = clock.now
        let queryResult = queryService.execute(
            ItemQuery(words: ["architecture", "benchmark"]),
            in: warmSnapshot
        )
        let firstQueryDuration = clock.now - firstQueryStart
        #expect(queryResult.totalCount == (itemCount / 25) + 1)

        let indexedQueryStart = clock.now
        let indexedResult = queryService.execute(
            ItemQuery(words: ["architecture", "benchmark"]),
            in: warmSnapshot,
            ranking: .relevance
        )
        let indexedQueryDuration = clock.now - indexedQueryStart
        #expect(indexedResult.totalCount == queryResult.totalCount)

        let coldMs = Self.milliseconds(of: coldDuration)
        let persistedColdMs = Self.milliseconds(of: persistedColdDuration)
        let warmMs = Self.milliseconds(of: warmDuration)
        let firstQueryMs = Self.milliseconds(of: firstQueryDuration)
        let indexedQueryMs = Self.milliseconds(of: indexedQueryDuration)
        let speedup = warmMs > 0 ? coldMs / warmMs : 0
        let persistedSpeedup = persistedColdMs > 0 ? coldMs / persistedColdMs : 0

        print(String(
            format: "[BENCHMARK] items=%d coldMs=%.2f persistedColdMs=%.2f warmAfterAddMs=%.2f firstQueryMs=%.2f indexedQueryMs=%.2f warmSpeedup=%.2fx persistedSpeedup=%.2fx",
            warmSnapshot.items.count,
            coldMs,
            persistedColdMs,
            warmMs,
            firstQueryMs,
            indexedQueryMs,
            speedup,
            persistedSpeedup
        ))
    }

    @Test func benchmarkExternalReactionLookupAtScale() throws {
        let temporary = try TemporaryStore()
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let configuredCount = ProcessInfo.processInfo.environment["LIKE_BUTTON_STRESS_ITEM_COUNT"].flatMap(Int.init)
        let existingCount = max(100, configuredCount ?? 1_500)
        let reaction = try temporary.store.ensureReactionFolder(holding: .likeOnX)

        for index in 0..<existingCount {
            let subject = ExternalReaction.Subject(
                address: URL(string: "https://x.com/author/status/\(1_000_000 + index)")!,
                key: "\(1_000_000 + index)"
            )
            _ = try temporary.store.withStoreLock {
                try temporary.store.externalLedger.recordInBatch(
                    .likeOnX, in: reaction, givenTo: subject, title: "Post \(index)",
                    date: baseDate.addingTimeInterval(Double(index))
                )
            }
        }

        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory, moveToTrash: temporary.store.externalLedger.moveToTrash
        )
        let clock = ContinuousClock()
        let existingSubject = ExternalReaction.Subject(
            address: URL(string: "https://x.com/author/status/\(1_000_000 + existingCount / 2)")!,
            key: "\(1_000_000 + existingCount / 2)"
        )
        let freshSubject = ExternalReaction.Subject(
            address: URL(string: "https://x.com/author/status/999999999")!,
            key: "999999999"
        )

        let firstLookupStart = clock.now
        let firstFound = store.isOnRecord(existingSubject, of: .likeOnX)
        let firstLookupMs = Self.milliseconds(of: clock.now - firstLookupStart)
        #expect(firstFound)

        let secondLookupStart = clock.now
        let secondFound = store.isOnRecord(existingSubject, of: .likeOnX)
        let secondLookupMs = Self.milliseconds(of: clock.now - secondLookupStart)
        #expect(secondFound)

        let recordStart = clock.now
        let saved = try store.record(
            .likeOnX,
            givenTo: freshSubject,
            title: "Fresh Post",
            date: baseDate.addingTimeInterval(Double(existingCount + 1))
        )
        let recordMs = Self.milliseconds(of: clock.now - recordStart)
        #expect(saved.count == 1)

        let withdrawStart = clock.now
        let removed = try store.withdraw(.likeOnX, from: freshSubject)
        let withdrawMs = Self.milliseconds(of: clock.now - withdrawStart)
        #expect(removed == 1)

        print(String(
            format: "[BENCHMARK-EXTERNAL] existing=%d firstLookupMs=%.2f warmLookupMs=%.2f recordMs=%.2f withdrawMs=%.2f",
            existingCount,
            firstLookupMs,
            secondLookupMs,
            recordMs,
            withdrawMs
        ))
    }

    @Test func warmCachedSnapshotMatchesFreshUncachedStoreItemForItem() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let love = Reaction.standard[1]
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let link = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://example.org/parity")!),
                sourceURL: URL(string: "https://example.org/parity")!,
                title: "Parity Link",
                pageURL: URL(string: "https://example.org")!,
                pageTitle: "Example"
            ),
            reaction: like,
            method: .browserExtension,
            date: date
        )
        let note = try temporary.store.save(
            Capture(content: .text("Parity text body"), title: "Parity Note"),
            reaction: love,
            method: .clipboard,
            date: date.addingTimeInterval(60)
        )
        let image = try temporary.store.save(
            Capture(content: .image(Self.minimalPNG, typeIdentifier: "public.png"), title: "Parity Image"),
            reaction: like,
            method: .drop,
            date: date.addingTimeInterval(120)
        )
        let subfolder = temporary.store.folder(of: like).appending(path: "Subfolder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: false)

        let datalessFileName = temporary.store.fileURL(of: note).lastPathComponent
        let isDataless: @Sendable (URL) -> Bool = { url in
            url.lastPathComponent == datalessFileName
        }

        let cachedStore = ItemStore(rootDirectory: temporary.store.rootDirectory, isFileDataless: isDataless)
        let cold = cachedStore.snapshot(preparing: false)
        let warm = cachedStore.snapshot(preparing: false)

        let freshStore = ItemStore(rootDirectory: temporary.store.rootDirectory, isFileDataless: isDataless)
        let fresh = freshStore.snapshot(preparing: false)

        #expect(cold == fresh)
        #expect(warm == fresh)
        #expect(warm.items == fresh.items)
        #expect(warm.fileSizes == fresh.fileSizes)
        #expect(warm.modificationDates == fresh.modificationDates)
        #expect(warm.datalessItems == fresh.datalessItems)
        #expect(warm.datalessItems == [note.id])
        #expect(warm.items.count == 4)
        #expect(warm.items.contains(where: { $0.id == link.id }))
        #expect(warm.items.contains(where: { $0.id == image.id }))
        #expect(cachedStore.snapshotCache.count == 4)
    }

    @Test func inPlaceSetXattrMetadataChangeInvalidatesImmediately() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let saved = try temporary.store.save(
            Capture(content: .text("xattr invalidation note"), title: "Original Title"),
            reaction: like,
            method: .clipboard,
            date: date
        )
        let fileURL = temporary.store.fileURL(of: saved)

        // Warm cache.
        let before = temporary.store.snapshot(preparing: false)
        let beforeItem = try #require(before.items.first(where: { $0.id == saved.id }))
        #expect(beforeItem.provenance.title == "Original Title")
        let beforeFingerprint = try #require(SnapshotEntryCache.FileFingerprint.of(fileURL))

        // Mutate extended attribute in-place (updates ctime without changing mtime).
        let updatedRecord = StoreCodec.Record(
            version: StoreCodec.recordVersion,
            captureDate: date.unixMilliseconds,
            provenance: Provenance(method: .clipboard, title: "Updated Xattr Title")
        )
        try ExtendedAttribute.set(
            StoreCodec.recordAttributeName,
            to: StoreCodec.encoder.encode(updatedRecord),
            on: fileURL
        )

        let afterFingerprint = try #require(SnapshotEntryCache.FileFingerprint.of(fileURL))
        #if !os(Windows)
        #expect(afterFingerprint.mtimeNs == beforeFingerprint.mtimeNs)
        #endif
        #expect(afterFingerprint.ctimeNs != beforeFingerprint.ctimeNs)

        let after = temporary.store.snapshot(preparing: false)
        let afterItem = try #require(after.items.first(where: { $0.id == saved.id }))
        #expect(afterItem.provenance.title == "Updated Xattr Title")

        let fresh = ItemStore(rootDirectory: temporary.store.rootDirectory).snapshot(preparing: false)
        #expect(after == fresh)
    }

    @Test func inPlaceTextEditInvalidatesImmediately() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let saved = try temporary.store.save(
            Capture(content: .text("original text body"), title: "Editable Note"),
            reaction: like,
            method: .clipboard,
            date: date
        )
        let fileURL = temporary.store.fileURL(of: saved)

        let before = temporary.store.snapshot(preparing: false)
        #expect(before.items.first(where: { $0.id == saved.id })?.payload == .text("original text body"))

        // Same-length in-place overwrite to prove timestamp validation, not just size.
        try Data("modified text body".utf8).write(to: fileURL)

        let after = temporary.store.snapshot(preparing: false)
        #expect(after.items.first(where: { $0.id == saved.id })?.payload == .text("modified text body"))

        let fresh = ItemStore(rootDirectory: temporary.store.rootDirectory).snapshot(preparing: false)
        #expect(after == fresh)
    }

    @Test func inPlaceWeblocURLEditInvalidatesImmediately() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let originalURL = URL(string: "https://example.org/original")!
        let updatedURL = URL(string: "https://example.org/updated")!

        let saved = try temporary.store.save(
            Capture(content: .link(originalURL), sourceURL: originalURL, title: "Editable Link"),
            reaction: like,
            method: .browserExtension,
            date: date
        )
        let fileURL = temporary.store.fileURL(of: saved)

        let before = temporary.store.snapshot(preparing: false)
        #expect(before.items.first(where: { $0.id == saved.id })?.payload == .link(originalURL))

        try LinkFile.contents(linkingTo: updatedURL, record: nil).write(to: fileURL)

        let after = temporary.store.snapshot(preparing: false)
        #expect(after.items.first(where: { $0.id == saved.id })?.payload == .link(updatedURL))

        let fresh = ItemStore(rootDirectory: temporary.store.rootDirectory).snapshot(preparing: false)
        #expect(after == fresh)
    }

    @Test func reactionFolderRenameInvalidatesItemIDsAndPrunesOldKeys() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let saved = try temporary.store.save(
            Capture(content: .text("rename test"), title: "Rename Item"),
            reaction: like,
            method: .clipboard,
            date: date
        )

        let before = temporary.store.snapshot(preparing: false)
        #expect(before.items.map(\.id) == [saved.id])
        #expect(temporary.store.snapshotCache.count == 1)

        var renamed = like
        renamed.title = "Favorites"
        let updatedReaction = try temporary.store.updateReaction(renamed)

        let after = temporary.store.snapshot(preparing: false)
        #expect(after.items.count == 1)
        let item = try #require(after.items.first)
        #expect(item.id.rawValue.hasPrefix("\(updatedReaction.folderName)/"))
        #expect(item.id != saved.id)
        #expect(temporary.store.snapshotCache.count == 1)

        let fresh = ItemStore(rootDirectory: temporary.store.rootDirectory).snapshot(preparing: false)
        #expect(after == fresh)
    }

    @Test func itemDeletionInvalidatesAndPrunesCache() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let first = try temporary.store.save(
            Capture(content: .text("first"), title: "First"),
            reaction: like,
            method: .clipboard,
            date: date
        )
        let second = try temporary.store.save(
            Capture(content: .text("second"), title: "Second"),
            reaction: like,
            method: .clipboard,
            date: date.addingTimeInterval(60)
        )
        let third = try temporary.store.save(
            Capture(content: .text("third"), title: "Third"),
            reaction: like,
            method: .clipboard,
            date: date.addingTimeInterval(120)
        )

        let before = temporary.store.snapshot(preparing: false)
        #expect(before.items.count == 3)
        #expect(temporary.store.snapshotCache.count == 3)

        // Delete one through ItemStore and one directly on disk.
        _ = try temporary.store.remove(first)
        try FileManager.default.removeItem(at: temporary.store.fileURL(of: second))

        let after = temporary.store.snapshot(preparing: false)
        #expect(after.items.map(\.id) == [third.id])
        #expect(temporary.store.snapshotCache.count == 1)

        let fresh = ItemStore(rootDirectory: temporary.store.rootDirectory).snapshot(preparing: false)
        #expect(after == fresh)
    }

    @Test func isDatalessToggleInvalidatesImmediately() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let saved = try temporary.store.save(
            Capture(content: .text("cloud document contents"), title: "Cloud Note"),
            reaction: like,
            method: .clipboard,
            date: date
        )

        let datalessFlag = AtomicBool(false)
        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            isFileDataless: { _ in datalessFlag.get() }
        )

        let localSnapshot = store.snapshot(preparing: false)
        #expect(localSnapshot.items.first(where: { $0.id == saved.id })?.payload == .text("cloud document contents"))
        #expect(localSnapshot.datalessItems.isEmpty)

        // Toggle dataless state without modifying the file on disk (identical lstat fingerprint).
        datalessFlag.set(true)
        let evictedSnapshot = store.snapshot(preparing: false)
        #expect(evictedSnapshot.items.first(where: { $0.id == saved.id })?.payload == .text(""))
        #expect(evictedSnapshot.datalessItems == [saved.id])

        // Toggle back to materialized.
        datalessFlag.set(false)
        let restoredSnapshot = store.snapshot(preparing: false)
        #expect(restoredSnapshot.items.first(where: { $0.id == saved.id })?.payload == .text("cloud document contents"))
        #expect(restoredSnapshot.datalessItems.isEmpty)
    }

    @Test func persistentDisposableCatalogCacheHandlesCorruptionDeletionAndTempExclusion() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try temporary.store.save(
            Capture(content: .text("Persistent cache verification note"), title: "Cache Note"),
            reaction: like,
            method: .clipboard,
            date: date
        )
        _ = try temporary.store.record(
            .likeOnX,
            givenTo: ExternalReaction.Subject(address: URL(string: "https://x.com/nasa/status/4242")!, key: "4242"),
            title: "NASA Post",
            date: date
        )

        // Temporary store paths and disabled env never resolve a default user cache file.
        #expect(StoreCatalogCache.defaultCatalogDirectory(for: temporary.store.rootDirectory) == nil)
        let nonTempPath = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Universal Like Button", directoryHint: .isDirectory)
        #expect(StoreCatalogCache.defaultCatalogDirectory(for: nonTempPath) != nil)
        #expect(StoreCatalogCache.defaultCatalogDirectory(
            for: nonTempPath,
            environment: [StoreCatalogCache.disableEnvironmentKey: "1"]
        ) == nil)

        let cacheDirectory = temporary.directory.appending(path: "isolated.catalog")
        let writer = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: cacheDirectory)
        let expected = writer.snapshot(preparing: false)
        #expect(writer.isOnRecord(ExternalReaction.Subject(address: URL(string: "https://x.com/nasa/status/4242")!, key: "4242"), of: .likeOnX))
        writer.snapshotCache.flushPersistence()
        #expect(FileManager.default.fileExists(atPath: cacheDirectory.path(percentEncoded: false)))

        // Fresh reader loads persisted entries and matches uncached snapshot exactly.
        let reader = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: cacheDirectory)
        #expect(reader.snapshot(preparing: false) == expected)
        #expect(reader.isOnRecord(ExternalReaction.Subject(address: URL(string: "https://x.com/nasa/status/4242")!, key: "4242"), of: .likeOnX))

        let segments = try FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "catalog" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let corrupted = try #require(segments.first)
        let deleted = try #require(segments.last)
        #expect(corrupted != deleted)
        var corruptedBytes = try Data(contentsOf: corrupted)
        corruptedBytes[corruptedBytes.index(before: corruptedBytes.endIndex)] ^= 1
        try corruptedBytes.write(to: corrupted)
        try FileManager.default.removeItem(at: deleted)
        let remaining = try #require(StoreCatalogCache.load(
            from: cacheDirectory,
            expectedStorePath: StoreLocation.comparablePath(of: writer.rootDirectory.resolvingSymlinksInPath())
        ))
        #expect(remaining.entries.count < expected.items.count)
        let recovered = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: cacheDirectory)
        #expect(recovered.snapshot(preparing: false) == expected)
        #expect(recovered.isOnRecord(
            ExternalReaction.Subject(address: URL(string: "https://x.com/nasa/status/4242")!, key: "4242"), of: .likeOnX
        ))
        recovered.snapshotCache.flushPersistence()
        #expect(FileManager.default.fileExists(atPath: deleted.path))
        let rebuilt = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: cacheDirectory)
        #expect(rebuilt.snapshot(preparing: false) == expected)
    }

    @Test func externalReactionCacheInvalidatesOnInPlaceEditAndMatchesBlueskyDIDHandle() throws {
        let temporary = try TemporaryStore()
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let originalSubject = ExternalReaction.Subject(address: URL(string: "https://x.com/alice/status/111")!, key: "111")
        let editedSubject = ExternalReaction.Subject(address: URL(string: "https://x.com/alice/status/222")!, key: "222")
        let recorded = try temporary.store.record(.likeOnX, givenTo: originalSubject, title: "Original", date: date)
        let fileURL = try #require(recorded.first.map { temporary.store.fileURL(of: $0) })

        #expect(temporary.store.isOnRecord(originalSubject, of: .likeOnX))
        #expect(!temporary.store.isOnRecord(editedSubject, of: .likeOnX))

        // Overwrite .webloc in place with another X post URL; mtime/ctime change must invalidate external cache immediately.
        try LinkFile.contents(linkingTo: editedSubject.address, record: nil).write(to: fileURL)
        #expect(!temporary.store.isOnRecord(originalSubject, of: .likeOnX))
        #expect(temporary.store.isOnRecord(editedSubject, of: .likeOnX))

        // Bluesky DID vs handle cross-matching via rkey index.
        let handleSubject = ExternalReaction.Subject(
            address: URL(string: "https://bsky.app/profile/alice.bsky.social/post/3kabc123")!,
            key: "alice.bsky.social/3kabc123"
        )
        let didSubject = ExternalReaction.Subject(
            address: URL(string: "https://bsky.app/profile/did:plc:xyz987/post/3kabc123")!,
            key: "did:plc:xyz987/3kabc123"
        )
        _ = try temporary.store.record(.likeOnBluesky, givenTo: handleSubject, title: "Sky Post", date: date)
        #expect(temporary.store.isOnRecord(handleSubject, of: .likeOnBluesky))
        #expect(temporary.store.isOnRecord(didSubject, of: .likeOnBluesky))
        #expect(try temporary.store.withdraw(.likeOnBluesky, from: didSubject) == 1)
        #expect(!temporary.store.isOnRecord(handleSubject, of: .likeOnBluesky))
    }

    @Test func searchIndexMatchesLinearScanAcrossUnicodeOversizedTextAndCrossFieldEnrichment() throws {
        struct StubEnrichment: EnrichmentReading {
            let ocr: [Item.ID: String]
            let link: [Item.ID: String]
            func ocrText(for itemID: ItemID) -> String? { ocr[itemID] }
            func linkText(for itemID: ItemID) -> String? { link[itemID] }
            func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { matchingItemIDs(forWords: words, stage: .ocr) }
            func matchingItemIDs(forWords words: [String], stage: IndexedTextStage) -> Set<ItemID> {
                let folded = words.map { SearchTextFolding.fold($0) }.filter { !$0.isEmpty }
                let map = stage == .ocr ? ocr : link
                return Set(map.compactMap { id, text in
                    let f = SearchTextFolding.fold(text)
                    return folded.allSatisfy({ f.contains($0) }) ? id : nil
                })
            }
        }

        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let cafe = try temporary.store.save(
            Capture(content: .text("Résumé at Café Montréal — 日本語テスト"), title: "Café Note"),
            reaction: like, method: .clipboard, date: date
        )
        let longBody = String(repeating: "filler text block ", count: 400) + "needle_beyond_preview_limit"
        let oversized = try temporary.store.save(
            Capture(content: .text(longBody), title: "Long Document"),
            reaction: like, method: .clipboard, date: date.addingTimeInterval(60)
        )
        let crossFieldImage = try temporary.store.save(
            Capture(content: .image(Self.minimalPNG, typeIdentifier: "public.png"), title: "Diagram Alpha"),
            reaction: like, method: .drop, date: date.addingTimeInterval(120)
        )

        let snapshot = temporary.store.snapshot(preparing: false)
        let enrichment = StubEnrichment(
            ocr: [crossFieldImage.id: "Hidden OCR token: supercapacitor"],
            link: [:]
        )
        let service = QueryService(store: temporary.store, enrichment: enrichment)
        let externalIDs = Set(snapshot.reactions.filter(\.isExternal).map(\.id))

        let queries: [[String]] = [
            ["cafe", "resume"],
            ["日本語"],
            ["needle_beyond_preview_limit"],
            ["diagram", "supercapacitor"],
            ["at"],
            ["nonexistent_xyz"],
        ]

        for words in queries {
            let query = ItemQuery(words: words)
            let indexed = service.execute(query, in: snapshot, ranking: .relevance)
            let linear = service.execute(
                query,
                among: snapshot.items,
                externalReactionIDs: externalIDs,
                fileSizes: snapshot.fileSizes,
                searchIndex: nil,
                ranking: .relevance
            )
            #expect(indexed == linear, "mismatch for words \(words)")
        }

        #expect(service.execute(ItemQuery(words: ["cafe", "resume"]), in: snapshot).matches.map(\.item.id) == [cafe.id])
        #expect(service.execute(ItemQuery(words: ["needle_beyond_preview_limit"]), in: snapshot).matches.map(\.item.id) == [oversized.id])
        #expect(service.execute(ItemQuery(words: ["diagram", "supercapacitor"]), in: snapshot).matches.map(\.item.id) == [crossFieldImage.id])
    }
}
