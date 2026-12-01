import Foundation
import Testing
@testable import LikeButtonCore
#if canImport(Darwin)
import Darwin
#endif

@Suite struct CloudVaultHardeningTests {
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let date = Date(timeIntervalSince1970: 1_800_000_000.25)

    #if canImport(Darwin)
    @Test func primaryRecordAttributeUsesSyncableSuffixWithoutLegacyFallback() throws {
        #expect(ItemStore.recordAttributeName == "com.memorysynchub.universal-like-button.record#S")

        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .text("synced"), sourceURL: URL(string: "https://example.com/a"), title: "Syncable"),
            reaction: love,
            method: .clipboard,
            date: date
        )
        let savedURL = temporary.store.fileURL(of: saved)
        #expect(ExtendedAttribute.value(ItemStore.recordAttributeName, of: savedURL) != nil)

        // Corrupt #S yields clean nil provenance without resurrecting stale attributes.
        try ExtendedAttribute.set(ItemStore.recordAttributeName, to: Data("corrupt".utf8), on: savedURL)
        let damaged = try #require(temporary.store.item(id: saved.id)?.item)
        #expect(damaged.provenance.method == nil)
        #expect(damaged.provenance.title == nil)
    }

    @Test func weblocProvenanceAndCaptureDateSurviveWithoutExtendedAttributes() throws {
        let temporary = try TemporaryStore()
        let source = URL(string: "https://example.com/article.pdf")!
        let page = URL(string: "https://example.com/feed")!
        let app = SourceApplication(identifier: "com.apple.Safari", name: "Safari")
        let saved = try temporary.store.save(
            Capture(content: .link(source), sourceURL: source, title: "Full Roundtrip", pageURL: page, pageTitle: "Feed"),
            reaction: love,
            method: .externalReaction,
            externalReaction: .likeOnBluesky,
            application: app,
            date: date
        )
        let file = temporary.store.fileURL(of: saved)
        file.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = removexattr(path, ItemStore.recordAttributeName, XATTR_NOFOLLOW)
            _ = removexattr(path, WhereFrom.attributeName, XATTR_NOFOLLOW)
        }
        #expect(ExtendedAttribute.value(ItemStore.recordAttributeName, of: file) == nil)
        #expect(ExtendedAttribute.value(WhereFrom.attributeName, of: file) == nil)

        let reloaded = try #require(temporary.store.item(id: saved.id)?.item)
        #expect(reloaded.payload == .link(source))
        #expect(reloaded.captureDate == Date.fromUnixMilliseconds(date.unixMilliseconds))
        #expect(reloaded.provenance == Provenance(
            method: .externalReaction,
            externalReaction: ExternalReaction.likeOnBluesky.rawValue,
            application: app,
            sourceURL: source,
            title: "Full Roundtrip",
            pageURL: page,
            pageTitle: "Feed"
        ))
    }
    #endif

    @Test func shortcutAuthoredWeblocDateFormatsAreParsedCleanly() throws {
        let temporary = try TemporaryStore()
        let folder = temporary.store.folder(of: love)

        // Standard ISO-8601 string (without fractional seconds), minimal Shortcut keys.
        let isoFile = folder.appending(path: "shortcut-iso.webloc")
        try PropertyListSerialization.data(
            fromPropertyList: [
                "URL": "https://example.com/iso",
                LinkFile.ProvenanceKey.title: "Shortcut ISO",
                LinkFile.ProvenanceKey.sourceURL: "https://example.com/iso",
                LinkFile.ProvenanceKey.recordedAt: "2027-01-15T08:00:00Z",
            ],
            format: .xml,
            options: 0
        ).write(to: isoFile)

        // Native plist <date> object.
        let dateFile = folder.appending(path: "shortcut-date.webloc")
        let expectedDate = Date(timeIntervalSince1970: 1_800_000_000)
        try PropertyListSerialization.data(
            fromPropertyList: [
                "URL": "https://example.com/date",
                LinkFile.ProvenanceKey.title: "Plist Date",
                LinkFile.ProvenanceKey.recordedAt: expectedDate,
            ] as [String: Any],
            format: .xml,
            options: 0
        ).write(to: dateFile)

        // Unix milliseconds integer + non-date boolean ignored safely.
        let msFile = folder.appending(path: "shortcut-ms.webloc")
        try PropertyListSerialization.data(
            fromPropertyList: [
                "URL": "https://example.com/ms",
                LinkFile.ProvenanceKey.recordedAt: 1_800_000_000_250,
                LinkFile.ProvenanceKey.title: "Millis",
            ] as [String: Any],
            format: .xml,
            options: 0
        ).write(to: msFile)

        let boolFile = folder.appending(path: "shortcut-bool.webloc")
        try PropertyListSerialization.data(
            fromPropertyList: [
                "URL": "https://example.com/bool",
                LinkFile.ProvenanceKey.recordedAt: true,
                LinkFile.ProvenanceKey.title: "Bool Ignored",
            ] as [String: Any],
            format: .xml,
            options: 0
        ).write(to: boolFile)

        let items = Dictionary(uniqueKeysWithValues: try temporary.store.items().map { ($0.id, $0) })

        let isoItem = try #require(items["❤️ Love/shortcut-iso.webloc"])
        #expect(isoItem.provenance.title == "Shortcut ISO")
        #expect(isoItem.provenance.sourceURL == URL(string: "https://example.com/iso"))
        #expect(isoItem.captureDate == expectedDate)

        let dateItem = try #require(items["❤️ Love/shortcut-date.webloc"])
        #expect(dateItem.provenance.title == "Plist Date")
        #expect(abs(dateItem.captureDate.timeIntervalSince(expectedDate)) < 1.0)

        let msItem = try #require(items["❤️ Love/shortcut-ms.webloc"])
        #expect(msItem.captureDate == Date(timeIntervalSince1970: 1_800_000_000.25))

        let boolItem = try #require(items["❤️ Love/shortcut-bool.webloc"])
        #expect(boolItem.provenance.title == "Bool Ignored")
        #expect(boolItem.captureDate > Date(timeIntervalSinceNow: -60))
    }

    @Test(arguments: ["evicted", "placeholder", "damaged", "unsupported"])
    func reactionMetadataMutationsPreserveUnavailableFiles(state: String) throws {
        let temporary = try TemporaryStore()
        let original = temporary.store
        let first = try original.ensureReactionFolder(holding: .likeOnX)
        let second = try original.ensureReactionFolder(holding: .likeOnBluesky)
        let order = original.reactionOrderFile
        let groups = original.reactionGroupsFile
        let originalOrder = try Data(contentsOf: order)
        let store = ItemStore(rootDirectory: original.rootDirectory, isFileDataless: {
            state == "evicted" && ($0.lastPathComponent == order.lastPathComponent || $0.lastPathComponent == groups.lastPathComponent)
        })
        let groupBytes = Data((state == "unsupported" ? #"{"version":999,"groups":[]}"# : "corrupt").utf8)
        if state == "placeholder" {
            try FileManager.default.moveItem(at: order, to: FileAvailability.cloudPlaceholderURL(for: order))
            try groupBytes.write(to: FileAvailability.cloudPlaceholderURL(for: groups))
        } else {
            try groupBytes.write(to: groups)
            if state == "damaged" { try Data([0xff]).write(to: order) }
        }

        #expect(throws: (any Error).self) { try store.groupReactions([first.id], with: second.id) }
        #expect(throws: (any Error).self) { try store.removeReactionFromGroup(first.id) }
        if state != "unsupported" {
            #expect(throws: (any Error).self) { try store.reorderReactions([first.id]) }
            #expect(throws: (any Error).self) { try store.removeReaction(first.id) }
            #expect(FileManager.default.fileExists(atPath: store.folder(of: first).nativePath))
        }
        if state == "placeholder" {
            #expect(!FileManager.default.fileExists(atPath: order.nativePath))
            #expect(!FileManager.default.fileExists(atPath: groups.nativePath))
            #expect(try Data(contentsOf: FileAvailability.cloudPlaceholderURL(for: order)) == originalOrder)
            #expect(try Data(contentsOf: FileAvailability.cloudPlaceholderURL(for: groups)) == groupBytes)
        } else {
            #expect(try Data(contentsOf: groups) == groupBytes)
            #expect(try Data(contentsOf: order) == (state == "damaged" ? Data([0xff]) : originalOrder))
        }
    }

    @Test func evictedReactionMetadataIsNeverOverwrittenWhileDamagedLocalMetadataStillRepairs() throws {
        let temporary = try TemporaryStore()
        let xReaction = try temporary.store.ensureReactionFolder(holding: .likeOnX)
        let xFolder = temporary.store.folder(of: xReaction)
        let xRecordFile = xFolder.appending(path: ".reaction.json")
        let originalBytes = try Data(contentsOf: xRecordFile)

        let star = try #require(temporary.store.reactions().first { $0.id == "star" })
        let starRecordFile = temporary.store.folder(of: star).appending(path: ".reaction.json")
        try Data("not valid json".utf8).write(to: starRecordFile)

        // Treat only the X folder's `.reaction.json` and `.reaction-order` as dataless/evicted.
        let evictedRecord = xRecordFile.standardizedFileURL
        let evictedOrder = temporary.store.reactionOrderFile.standardizedFileURL
        let cloudStore = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            isFileDataless: { url in
                let standardized = url.standardizedFileURL
                return standardized == evictedRecord || standardized == evictedOrder
            }
        )

        #expect(cloudStore.reactionOrder().isEmpty)
        let prepared = try cloudStore.prepareReactions()
        #expect(prepared.contains { $0.id == "star" })

        // Evicted `.reaction.json` remained untouched (its externalIdentifier/icon bytes were not clobbered),
        // while the locally damaged `star` `.reaction.json` was repaired.
        #expect(try Data(contentsOf: xRecordFile) == originalBytes)
        #expect(temporary.store.reactionRecord(of: xFolder)?.external == ExternalReaction.likeOnX.rawValue)
        #expect(temporary.store.reactionRecord(of: temporary.store.folder(of: star))?.id == "star")
    }

    @Test func cloudPlaceholderFilesAreRecognizedAsStoreWithoutClobbering() throws {
        let temporary = try TemporaryStore()
        let root = temporary.store.rootDirectory
        let loveFolder = temporary.store.folder(of: love)

        // Simulate a vault whose `.reaction-order` and one `.reaction.json` materialized only as `.icloud` placeholders.
        try FileManager.default.removeItem(at: temporary.store.reactionOrderFile)
        try Data("placeholder".utf8).write(to: FileAvailability.cloudPlaceholderURL(for: temporary.store.reactionOrderFile))

        let loveRecord = temporary.store.reactionRecordFile(in: loveFolder)
        try FileManager.default.removeItem(at: loveRecord)
        try Data("placeholder".utf8).write(to: FileAvailability.cloudPlaceholderURL(for: loveRecord))

        #expect(StoreFolderContents.of(root) == .store)

        _ = try temporary.store.prepareReactions()
        #expect(!FileManager.default.fileExists(atPath: temporary.store.reactionOrderFile.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: loveRecord.path(percentEncoded: false)))
    }

    @Test func evictedItemsAvoidContentReadsKeepProvenanceAndAppearInSnapshotDatalessSet() throws {
        let temporary = try TemporaryStore()
        let postURL = URL(string: "https://x.com/NASA/status/42")!
        let textItem = try temporary.store.save(
            Capture(content: .text("long body should not be opened while evicted"), title: "Evicted Note"),
            reaction: love,
            method: .clipboard,
            date: date
        )
        let imageItem = try temporary.store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47]), typeIdentifier: "public.png"), title: "Evicted Image"),
            reaction: love,
            method: .drop,
            date: date
        )
        let externalItems = try temporary.store.record(
            .likeOnX,
            givenTo: ExternalReaction.Subject(address: postURL, key: "42"),
            title: "NASA launch",
            pageURL: postURL,
            date: date
        )
        let externalItem = try #require(externalItems.first)

        // Evict all item files on a cloud-aware store instance.
        let evictedURLs: Set<URL> = [
            temporary.store.fileURL(of: textItem).standardizedFileURL,
            temporary.store.fileURL(of: imageItem).standardizedFileURL,
            temporary.store.fileURL(of: externalItem).standardizedFileURL,
        ]
        let cloudStore = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            isFileDataless: { evictedURLs.contains($0.standardizedFileURL) }
        )

        let snapshot = cloudStore.snapshot()
        #expect(snapshot.datalessItems == [textItem.id, imageItem.id, externalItem.id])

        let byID = Dictionary(uniqueKeysWithValues: snapshot.items.map { ($0.id, $0) })
        let readText = try #require(byID[textItem.id])
        let readImage = try #require(byID[imageItem.id])
        let readExternal = try #require(byID[externalItem.id])

        // Evicted text and link files are not opened while dataless, yet retain their true ItemKind via `#S` xattr metadata.
        #expect(readText.payload == .text(""))
        #expect(ItemKind(of: readText) == .text)
        #expect(readText.provenance.title == "Evicted Note")
        #expect(readText.captureDate == Date.fromUnixMilliseconds(date.unixMilliseconds))

        #expect(readImage.payload == .image(fileName: temporary.store.fileURL(of: imageItem).lastPathComponent))
        #expect(readImage.provenance.title == "Evicted Image")

        #expect(readExternal.payload == .link(postURL))
        #expect(ItemKind(of: readExternal) == .links)
        #expect(readExternal.provenance.pageURL == postURL)

        // Calling `fullText` on an item already holding its `.text(preview)` returns the preview if evicted on disk.
        #expect(cloudStore.fullText(of: textItem) == "long body should not be opened while evicted")

        // External reaction ledger deduplication still matches the evicted `.webloc` via its xattr provenance.
        let subject = try #require(ExternalReaction.likeOnX.subject(at: postURL))
        #expect(cloudStore.isOnRecord(subject, of: .likeOnX))

        // Imported bookmarks that become dataless retain `linkURL` in `#S` xattr and do not duplicate on re-import.
        let bookmarkArchive = ParsedArchive(entries: [
            ImportedEntry(url: URL(string: "https://example.com/evicted-bookmark")!, title: "Evicted Bookmark", captureDate: date)
        ])
        let firstImport = try ArchiveImportCoordinator().run(bookmarkArchive, in: temporary.store)
        #expect(firstImport.importedCount == 1)
        let bookmarkURL = temporary.store.fileURL(of: try #require(temporary.store.item(id: firstImport.importedItemIDs[0])?.item)).standardizedFileURL
        let evictedBookmarkStore = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            isFileDataless: { $0.standardizedFileURL == bookmarkURL }
        )
        let secondImport = try ArchiveImportCoordinator().run(bookmarkArchive, in: evictedBookmarkStore)
        #expect(secondImport.importedCount == 0)
        #expect(secondImport.skippedDuplicateCount == 1)
    }

    @Test func strictMetadataWriteThrowsOnMissingTargetInsteadOfSwallowingError() {
        let missing = FileManager.default.temporaryDirectory.appending(path: "ulb-missing-\(UUID().uuidString).txt")
        let record = StoreCodec.Record(version: StoreCodec.recordVersion, captureDate: 0, provenance: Provenance(method: nil))
        #expect(throws: (any Error).self) {
            try StoreCodec.writeMetadata(record: record, on: missing, allowLackOfRoom: false)
        }
    }
}
