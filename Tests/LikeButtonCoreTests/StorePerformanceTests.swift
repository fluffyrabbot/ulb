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

        // Use a fresh ItemStore instance so the first snapshot is genuinely cold.
        let store = ItemStore(rootDirectory: temporary.store.rootDirectory)
        let clock = ContinuousClock()

        let coldStart = clock.now
        let coldSnapshot = store.snapshot(preparing: false)
        let coldDuration = clock.now - coldStart
        #expect(coldSnapshot.items.count == itemCount)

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

        // Measure multi-word QueryService execution across the snapshot.
        let queryService = QueryService(store: store)
        let queryStart = clock.now
        let queryResult = queryService.execute(
            ItemQuery(words: ["architecture", "benchmark"]),
            in: warmSnapshot
        )
        let queryDuration = clock.now - queryStart
        #expect(queryResult.totalCount == (itemCount / 25) + 1)

        let coldMs = Self.milliseconds(of: coldDuration)
        let warmMs = Self.milliseconds(of: warmDuration)
        let queryMs = Self.milliseconds(of: queryDuration)
        let speedup = warmMs > 0 ? coldMs / warmMs : 0

        print(String(
            format: "[BENCHMARK] items=%d coldSnapshotMs=%.2f warmSnapshotAfterOneAddMs=%.2f queryMs=%.2f speedup=%.2fx",
            warmSnapshot.items.count,
            coldMs,
            warmMs,
            queryMs,
            speedup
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
        #expect(afterFingerprint.mtimeNs == beforeFingerprint.mtimeNs)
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
}
