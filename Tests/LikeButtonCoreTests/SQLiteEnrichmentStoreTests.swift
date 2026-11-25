import Foundation
import Testing
@testable import LikeButtonCore
#if canImport(SQLite3)
import SQLite3

@Suite struct SQLiteEnrichmentStoreTests {
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func openTestDB(for store: ItemStore, in temporary: TemporaryStore) throws -> (SQLiteEnrichmentStore, URL) {
        let cacheBase = temporary.directory.appending(path: "cache", directoryHint: .isDirectory)
        let dbURL = PlatformDirectories.enrichmentDatabaseFile(for: store.rootDirectory, base: cacheBase)
        return (try SQLiteEnrichmentStore(databaseURL: dbURL), dbURL)
    }

    @Test func syncsOutsideStoreReusesHashOnMoveTracksCtimeAndSurvivesTrashRestore() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]), typeIdentifier: "public.png")),
            reaction: like, method: .drop, date: start
        )
        let (db, dbURL) = try openTestDB(for: temporary.store, in: temporary)

        // Store folder must remain completely clean of SQLite files.
        let storeRootContents = try FileManager.default.contentsOfDirectory(atPath: temporary.store.rootDirectory.path(percentEncoded: false))
        #expect(!storeRootContents.contains { $0.contains(".sqlite") })

        let firstSync = try db.syncCatalog(snapshot: temporary.store.snapshot(), store: temporary.store, now: start)
        #expect(firstSync.upsertedCount == 1)
        #expect(db.statistics().catalogItemCount == 1)
        #expect(db.statistics().pendingOCRCount == 1)

        // Repeat sync sees zero changes.
        let secondSync = try db.syncCatalog(snapshot: temporary.store.snapshot(), store: temporary.store, now: start)
        #expect(secondSync.upsertedCount == 0 && secondSync.unchangedCount == 1)

        let hash = try ContentFingerprint.sha256Hex(of: temporary.store.fileURL(of: saved))
        try db.setContentHash(hash, for: saved.id)
        try db.upsertEnrichment(contentHash: hash, stage: .ocr, version: 1, text: "Quarterly Architecture Diagram", now: start)
        #expect(db.statistics().ocrIndexedCount == 1)
        #expect(db.statistics().pendingOCRCount == 0)
        #expect(db.ocrText(for: saved.id) == "Quarterly Architecture Diagram")

        // Changing xattr metadata updates ctime without changing mtime -> syncCatalog must re-sync, not skip!
        try FileManager.default.setAttributes([:], ofItemAtPath: temporary.store.fileURL(of: saved).path(percentEncoded: false))
        try ExtendedAttribute.set("com.example.note", to: Data("xattr".utf8), on: temporary.store.fileURL(of: saved))
        let afterXattrSync = try db.syncCatalog(snapshot: temporary.store.snapshot(), store: temporary.store, now: start)
        #expect(afterXattrSync.upsertedCount == 1)
        #expect(db.ocrText(for: saved.id) == "Quarterly Architecture Diagram")

        // Same-volume move preserves device+inode+mtime -> transfers content_hash in O(1) without re-OCR!
        let moved = try temporary.store.move(saved, to: love.id)
        let moveSync = try db.syncCatalog(snapshot: temporary.store.snapshot(), store: temporary.store, now: start)
        #expect(moveSync.reusedHashCount == 1)
        #expect(moveSync.removedCount == 1)
        #expect(db.ocrText(for: moved.id) == "Quarterly Architecture Diagram")

        // Trashing marks orphan but keeps enrichment within grace window; restoring reuses it immediately.
        let trashedURL = try #require(try temporary.store.remove(moved))
        let trashSync = try db.syncCatalog(snapshot: temporary.store.snapshot(), store: temporary.store, now: start)
        #expect(trashSync.removedCount == 1)
        #expect(db.statistics().catalogItemCount == 0)

        let restored = try temporary.store.restore(moved, from: trashedURL)
        let restoreSync = try db.syncCatalog(snapshot: temporary.store.snapshot(), store: temporary.store, now: start.addingTimeInterval(60))
        #expect(restoreSync.upsertedCount == 1)
        let restoredHash = try ContentFingerprint.sha256Hex(of: temporary.store.fileURL(of: restored))
        #expect(db.hasEnrichment(contentHash: restoredHash, stage: .ocr, version: 1))
        try db.setContentHash(restoredHash, for: restored.id)
        #expect(db.ocrText(for: restored.id) == "Quarterly Architecture Diagram")

        // Delete/reset and rebuild yields parity.
        try db.reset()
        #expect(db.statistics().catalogItemCount == 0)
        let rebuilt = try db.syncCatalog(snapshot: temporary.store.snapshot(), store: temporary.store, now: start.addingTimeInterval(120))
        #expect(rebuilt.upsertedCount == 1)

        // Orphaned enrichments are preserved within orphanGracePeriod and purged once it expires.
        try db.setContentHash(restoredHash, for: restored.id)
        try db.upsertEnrichment(contentHash: restoredHash, stage: .ocr, version: 1, text: "Quarterly Architecture Diagram", now: start.addingTimeInterval(120))
        _ = try temporary.store.remove(restored)
        _ = try db.syncCatalog(snapshot: temporary.store.snapshot(), store: temporary.store, now: start.addingTimeInterval(180))
        #expect(db.hasEnrichment(contentHash: restoredHash, stage: .ocr, version: 1))
        _ = try db.syncCatalog(
            snapshot: temporary.store.snapshot(),
            store: temporary.store,
            now: start.addingTimeInterval(180 + 8 * 86_400),
            orphanGracePeriod: 7 * 86_400
        )
        #expect(!db.hasEnrichment(contentHash: restoredHash, stage: .ocr, version: 1))
        _ = dbURL
    }

    @Test func fts5SearchGatingSpecialCharactersAndWALReader() throws {
        let temporary = try TemporaryStore()
        let item = try temporary.store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47]), typeIdentifier: "public.png")),
            reaction: like, method: .drop, date: start
        )
        let cacheBase = temporary.directory.appending(path: "cache", directoryHint: .isDirectory)
        let dbURL = PlatformDirectories.enrichmentDatabaseFile(for: temporary.store.rootDirectory, base: cacheBase)

        // Reader returns nil when DB does not exist yet.
        #expect(SQLiteEnrichmentStore.openReaderIfPresent(databaseURL: dbURL) == nil)

        let writer = try SQLiteEnrichmentStore(databaseURL: dbURL, mode: .readWrite)
        _ = try writer.syncCatalog(snapshot: temporary.store.snapshot(), store: temporary.store, now: start)
        let hash = try ContentFingerprint.sha256Hex(of: temporary.store.fileURL(of: item))
        try writer.setContentHash(hash, for: item.id)
        try writer.upsertEnrichment(contentHash: hash, stage: .ocr, version: 1, text: "Café HTTP:200 (OR) Status-OK", now: start)

        // Concurrent WAL reader sees writes immediately and blocks writes via PRAGMA query_only = ON.
        let reader = try #require(SQLiteEnrichmentStore.openReaderIfPresent(databaseURL: dbURL))
        #expect(reader.ocrText(for: item.id) == "Café HTTP:200 (OR) Status-OK")
        #expect(reader.matchingOCRItemIDs(forWords: ["cafe", "HTTP:200"]) == [item.id])
        #expect(reader.matchingOCRItemIDs(forWords: ["(OR)", "Status-OK"]) == [item.id])
        #expect(reader.matchingOCRItemIDs(forWords: ["missing"]) == [])
        #expect(throws: Error.self) {
            try reader.reset()
        }

        // GatedEnrichmentReader vs DynamicSQLiteEnrichmentReader: locked gives proOnly count; unlocked gives matches.
        final class FlagBox: @unchecked Sendable {
            var value = false
        }
        let unlocked = FlagBox()
        let storeRoot = temporary.store.rootDirectory
        let dynamicReader = DynamicSQLiteEnrichmentReader(
            storeRoot: { storeRoot },
            cacheBase: cacheBase,
            isOCRUnlocked: { unlocked.value }
        )
        let queryService = QueryService(store: temporary.store, enrichment: dynamicReader)
        let snapshot = temporary.store.snapshot()

        let lockedResult = queryService.execute(ItemQuery(words: ["status-ok"]), in: snapshot)
        #expect(lockedResult.matches.isEmpty)
        #expect(lockedResult.proOnlyMatchCounts[.ocr] == 1)

        unlocked.value = true
        let unlockedResult = queryService.execute(ItemQuery(words: ["status-ok"]), in: snapshot)
        #expect(unlockedResult.matches.map(\.item.id) == [item.id])
        #expect(unlockedResult.matches.first?.matchedFields == [.ocr])
        #expect(unlockedResult.proOnlyMatchCounts.isEmpty)
    }

    @Test func queryServiceOnlyFetchesOCRTextForFTSMatchedCandidates() throws {
        final class CountingEnrichmentReader: EnrichmentReading, @unchecked Sendable {
            var matchedIDs: Set<ItemID> = []
            var ocrTextLookupIDs: [ItemID] = []

            func ocrText(for itemID: ItemID) -> String? {
                ocrTextLookupIDs.append(itemID)
                return matchedIDs.contains(itemID) ? "OCR target keyword" : nil
            }

            func matchingItemIDs(forWords words: [String]) -> Set<ItemID> {
                matchedIDs
            }

            func proOnlyOCRMatchCount(forWords words: [String], excluding: Set<ItemID>) -> Int {
                0
            }
        }

        let temporary = try TemporaryStore()
        var saved: [Item] = []
        for index in 0..<5 {
            saved.append(try temporary.store.save(
                Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47, UInt8(index)]), typeIdentifier: "public.png")),
                reaction: like, method: .drop, date: start.addingTimeInterval(Double(index))
            ))
        }
        let reader = CountingEnrichmentReader()
        reader.matchedIDs = [saved[2].id]
        let service = QueryService(store: temporary.store, enrichment: reader)
        let result = service.execute(ItemQuery(words: ["keyword"]), in: temporary.store.snapshot())
        #expect(result.matches.map(\.item.id) == [saved[2].id])
        #expect(reader.ocrTextLookupIDs == [saved[2].id])
    }
}
#endif
