import Foundation
#if canImport(SQLite3)
import SQLite3

/// Derived enrichment stages stored in `content_enrichments`, keyed by content hash.
public enum EnrichmentStage: String, Sendable, CaseIterable {
    case ocr
    case transcript
    case linkMarkdown = "link_markdown"
    case embedding
}

/// Summary counts reported by `SQLiteEnrichmentStore.statistics(ocrVersion:)`.
public struct EnrichmentStatistics: Sendable, Equatable {
    public var catalogItemCount: Int
    public var ocrIndexedCount: Int
    public var pendingOCRCount: Int

    public init(catalogItemCount: Int = 0, ocrIndexedCount: Int = 0, pendingOCRCount: Int = 0) {
        self.catalogItemCount = catalogItemCount
        self.ocrIndexedCount = ocrIndexedCount
        self.pendingOCRCount = pendingOCRCount
    }
}

/// An item in `catalog_items` needing enrichment work for a target stage/version.
public struct CatalogEnrichmentCandidate: Sendable, Equatable {
    public var itemID: ItemID
    public var kind: ItemKind
    public var contentHash: String?

    public init(itemID: ItemID, kind: ItemKind, contentHash: String?) {
        self.itemID = itemID
        self.kind = kind
        self.contentHash = contentHash
    }
}

/// Counts from a `syncCatalog(snapshot:store:)` pass.
public struct CatalogSyncResult: Sendable, Equatable {
    public var upsertedCount: Int
    public var unchangedCount: Int
    public var removedCount: Int
    public var reusedHashCount: Int

    public init(upsertedCount: Int = 0, unchangedCount: Int = 0, removedCount: Int = 0, reusedHashCount: Int = 0) {
        self.upsertedCount = upsertedCount
        self.unchangedCount = unchangedCount
        self.removedCount = removedCount
        self.reusedHashCount = reusedHashCount
    }
}

/// Errors raised while opening or querying the SQLite enrichment database.
public enum SQLiteEnrichmentError: Error, LocalizedError, Equatable {
    case openFailed(String)
    case statementFailed(String)
    case databaseMissing(URL)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let message): "Could not open enrichment database: \(message)"
        case .statementFailed(let message): "Enrichment database error: \(message)"
        case .databaseMissing(let url): "Enrichment database does not exist at \(url.path(percentEncoded: false))."
        }
    }
}

/// Two-tier WAL SQLite cache and FTS5 index kept strictly outside the user's store folder:
/// 1. `catalog_items`: stat-validated cache (including `ctime_ns`) keyed by NFC `relative_path`.
/// 2. `content_enrichments` + `ocr_fts`: content-addressed derived text/metadata reused across moves and restores.
public final class SQLiteEnrichmentStore: @unchecked Sendable {
    public enum OpenMode: Sendable {
        case readWrite
        case readOnlyWAL
    }

    public let databaseURL: URL
    public let mode: OpenMode

    private let lock = NSLock()
    private var db: OpaquePointer?
    private let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Opens an existing WAL database in read-only mode without creating files or running migrations,
    /// returning `nil` if the database file is not yet present on disk.
    public static func openReaderIfPresent(databaseURL: URL) -> SQLiteEnrichmentStore? {
        guard FileManager.default.fileExists(atPath: databaseURL.path(percentEncoded: false)) else {
            return nil
        }
        return try? SQLiteEnrichmentStore(databaseURL: databaseURL, mode: .readOnlyWAL)
    }

    public init(databaseURL: URL, mode: OpenMode = .readWrite) throws {
        self.databaseURL = databaseURL
        self.mode = mode

        let path = databaseURL.path(percentEncoded: false)
        switch mode {
        case .readWrite:
            try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            var handle: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
            let rc = sqlite3_open_v2(path, &handle, flags, nil)
            guard rc == SQLITE_OK, let handle else {
                let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 returned \(rc)"
                if let handle { sqlite3_close_v2(handle) }
                throw SQLiteEnrichmentError.openFailed(message)
            }
            self.db = handle
            do {
                try execUnlocked("""
                    PRAGMA journal_mode = WAL;
                    PRAGMA synchronous = NORMAL;
                    PRAGMA busy_timeout = 5000;
                    PRAGMA foreign_keys = ON;
                    """)
                try createSchemaUnlocked()
            } catch {
                sqlite3_close_v2(handle)
                self.db = nil
                throw error
            }

        case .readOnlyWAL:
            guard FileManager.default.fileExists(atPath: path) else {
                throw SQLiteEnrichmentError.databaseMissing(databaseURL)
            }
            var handle: OpaquePointer?
            // Open WAL readers with SQLITE_OPEN_READWRITE + query_only = ON (never SQLITE_OPEN_READONLY,
            // which fails in WAL mode when -shm/-wal sidecars are absent).
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
            let rc = sqlite3_open_v2(path, &handle, flags, nil)
            guard rc == SQLITE_OK, let handle else {
                let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 returned \(rc)"
                if let handle { sqlite3_close_v2(handle) }
                throw SQLiteEnrichmentError.openFailed(message)
            }
            self.db = handle
            do {
                try execUnlocked("""
                    PRAGMA busy_timeout = 5000;
                    PRAGMA query_only = ON;
                    """)
            } catch {
                sqlite3_close_v2(handle)
                self.db = nil
                throw error
            }
        }
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
        lock.unlock()
    }

    // MARK: - Catalog Sync

    private struct ExistingCatalogRow {
        let relativePath: String
        let deviceID: Int64
        let inode: Int64
        let fileSize: Int64
        let mtimeNs: Int64
        let ctimeNs: Int64
        let reactionID: String
        let contentHash: String?
    }

    private struct FileContentKey: Hashable {
        let deviceID: Int64
        let inode: Int64
        let fileSize: Int64
        let mtimeNs: Int64
    }

    public func syncCatalog(
        snapshot: StoreSnapshot,
        store: ItemStore,
        now: Date = Date(),
        orphanGracePeriod: TimeInterval = 7 * 86_400
    ) throws -> CatalogSyncResult {
        try withLock {
            let nowMs = now.unixMilliseconds
            try execUnlocked("BEGIN IMMEDIATE;")
            do {
                var existingByPath: [String: ExistingCatalogRow] = [:]
                var hashByFileKey: [FileContentKey: String] = [:]
                try queryUnlocked(
                    "SELECT relative_path, device_id, inode, file_size, mtime_ns, ctime_ns, reaction_id, content_hash FROM catalog_items;"
                ) { stmt in
                    let path = columnString(stmt, 0) ?? ""
                    let row = ExistingCatalogRow(
                        relativePath: path,
                        deviceID: sqlite3_column_int64(stmt, 1),
                        inode: sqlite3_column_int64(stmt, 2),
                        fileSize: sqlite3_column_int64(stmt, 3),
                        mtimeNs: sqlite3_column_int64(stmt, 4),
                        ctimeNs: sqlite3_column_int64(stmt, 5),
                        reactionID: columnString(stmt, 6) ?? "",
                        contentHash: columnString(stmt, 7)
                    )
                    existingByPath[path] = row
                    if let hash = row.contentHash, !hash.isEmpty {
                        let key = FileContentKey(
                            deviceID: row.deviceID, inode: row.inode, fileSize: row.fileSize, mtimeNs: row.mtimeNs
                        )
                        hashByFileKey[key] = hash
                    }
                }

                var result = CatalogSyncResult()
                var activePaths: Set<String> = []
                activePaths.reserveCapacity(snapshot.items.count)

                let upsertSQL = """
                    INSERT INTO catalog_items (
                        relative_path, device_id, inode, file_size, mtime_ns, ctime_ns,
                        reaction_id, kind, capture_date_ms, provenance_json, external_reaction,
                        external_subject_key, site, link_url, text_preview, searchable_text,
                        content_hash, updated_at_ms
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(relative_path) DO UPDATE SET
                        device_id = excluded.device_id,
                        inode = excluded.inode,
                        file_size = excluded.file_size,
                        mtime_ns = excluded.mtime_ns,
                        ctime_ns = excluded.ctime_ns,
                        reaction_id = excluded.reaction_id,
                        kind = excluded.kind,
                        capture_date_ms = excluded.capture_date_ms,
                        provenance_json = excluded.provenance_json,
                        external_reaction = excluded.external_reaction,
                        external_subject_key = excluded.external_subject_key,
                        site = excluded.site,
                        link_url = excluded.link_url,
                        text_preview = excluded.text_preview,
                        searchable_text = excluded.searchable_text,
                        content_hash = excluded.content_hash,
                        updated_at_ms = excluded.updated_at_ms;
                    """
                let upsertStmt = try prepareUnlocked(upsertSQL)
                defer { sqlite3_finalize(upsertStmt) }

                let clearOrphanStmt = try prepareUnlocked(
                    "UPDATE content_enrichments SET orphaned_at_ms = NULL WHERE content_hash = ? AND orphaned_at_ms IS NOT NULL;"
                )
                defer { sqlite3_finalize(clearOrphanStmt) }

                let encoder = StoreCodec.encoder

                for item in snapshot.items {
                    let normalizedPath = PortableFileName.composed(item.id.rawValue)
                    activePaths.insert(normalizedPath)
                    let fileURL = store.fileURL(of: item)
                    guard let stat = FileStatFingerprint.of(fileURL) else { continue }

                    if let existing = existingByPath[normalizedPath],
                       existing.deviceID == stat.deviceID,
                       existing.inode == stat.inode,
                       existing.fileSize == stat.fileSize,
                       existing.mtimeNs == stat.mtimeNs,
                       existing.ctimeNs == stat.ctimeNs,
                       existing.reactionID == item.reactionIdentifier.rawValue
                    {
                        result.unchangedCount += 1
                        continue
                    }

                    let fileKey = FileContentKey(
                        deviceID: stat.deviceID, inode: stat.inode, fileSize: stat.fileSize, mtimeNs: stat.mtimeNs
                    )
                    var preservedHash: String? = nil
                    if let samePath = existingByPath[normalizedPath],
                       samePath.deviceID == stat.deviceID,
                       samePath.inode == stat.inode,
                       samePath.fileSize == stat.fileSize,
                       samePath.mtimeNs == stat.mtimeNs
                    {
                        preservedHash = samePath.contentHash
                    } else if let movedHash = hashByFileKey[fileKey] {
                        preservedHash = movedHash
                        result.reusedHashCount += 1
                    }

                    let provenanceJSON = (try? encoder.encode(item.provenance)).flatMap { String(data: $0, encoding: .utf8) }
                    let externalKey = Self.externalSubjectKey(for: item)
                    let linkURL: String? = if case .link(let url) = item.payload { url.absoluteString } else { nil }
                    let textPreview: String? = if case .text(let preview) = item.payload { preview } else { nil }

                    sqlite3_reset(upsertStmt)
                    sqlite3_clear_bindings(upsertStmt)
                    bindText(upsertStmt, index: 1, value: normalizedPath)
                    sqlite3_bind_int64(upsertStmt, 2, stat.deviceID)
                    sqlite3_bind_int64(upsertStmt, 3, stat.inode)
                    sqlite3_bind_int64(upsertStmt, 4, stat.fileSize)
                    sqlite3_bind_int64(upsertStmt, 5, stat.mtimeNs)
                    sqlite3_bind_int64(upsertStmt, 6, stat.ctimeNs)
                    bindText(upsertStmt, index: 7, value: item.reactionIdentifier.rawValue)
                    bindText(upsertStmt, index: 8, value: ItemKind(of: item).name)
                    sqlite3_bind_int64(upsertStmt, 9, item.captureDate.unixMilliseconds)
                    bindOptionalText(upsertStmt, index: 10, value: provenanceJSON)
                    bindOptionalText(upsertStmt, index: 11, value: item.provenance.externalReaction)
                    bindOptionalText(upsertStmt, index: 12, value: externalKey)
                    bindOptionalText(upsertStmt, index: 13, value: item.site)
                    bindOptionalText(upsertStmt, index: 14, value: linkURL)
                    bindOptionalText(upsertStmt, index: 15, value: textPreview)
                    bindText(upsertStmt, index: 16, value: item.searchableText)
                    bindOptionalText(upsertStmt, index: 17, value: preservedHash)
                    sqlite3_bind_int64(upsertStmt, 18, nowMs)
                    try stepDoneUnlocked(upsertStmt)
                    result.upsertedCount += 1

                    if let preservedHash {
                        sqlite3_reset(clearOrphanStmt)
                        sqlite3_clear_bindings(clearOrphanStmt)
                        bindText(clearOrphanStmt, index: 1, value: preservedHash)
                        try stepDoneUnlocked(clearOrphanStmt)
                    }
                }

                let stalePaths = existingByPath.keys.filter { !activePaths.contains($0) }
                if !stalePaths.isEmpty {
                    let deleteStmt = try prepareUnlocked("DELETE FROM catalog_items WHERE relative_path = ?;")
                    defer { sqlite3_finalize(deleteStmt) }
                    for stale in stalePaths {
                        sqlite3_reset(deleteStmt)
                        sqlite3_clear_bindings(deleteStmt)
                        bindText(deleteStmt, index: 1, value: stale)
                        try stepDoneUnlocked(deleteStmt)
                        result.removedCount += 1
                    }
                }

                // Mark enrichments whose content_hash has no active catalog_items rows as orphaned,
                // while retaining them for `orphanGracePeriod` so Trash restores reuse them cleanly.
                let markOrphanStmt = try prepareUnlocked("""
                    UPDATE content_enrichments
                    SET orphaned_at_ms = ?
                    WHERE orphaned_at_ms IS NULL
                      AND content_hash NOT IN (
                          SELECT DISTINCT content_hash FROM catalog_items WHERE content_hash IS NOT NULL
                      );
                    """)
                defer { sqlite3_finalize(markOrphanStmt) }
                sqlite3_bind_int64(markOrphanStmt, 1, nowMs)
                try stepDoneUnlocked(markOrphanStmt)

                // Clear orphan timestamp if any active catalog row points to the hash.
                try execUnlocked("""
                    UPDATE content_enrichments
                    SET orphaned_at_ms = NULL
                    WHERE orphaned_at_ms IS NOT NULL
                      AND content_hash IN (
                          SELECT DISTINCT content_hash FROM catalog_items WHERE content_hash IS NOT NULL
                      );
                    """)

                let cutoffMs = nowMs - Int64((orphanGracePeriod * 1000).rounded())
                let purgeFTSStmt = try prepareUnlocked("""
                    DELETE FROM ocr_fts
                    WHERE content_hash IN (
                        SELECT DISTINCT content_hash FROM content_enrichments
                        WHERE orphaned_at_ms IS NOT NULL AND orphaned_at_ms <= ?
                    );
                    """)
                defer { sqlite3_finalize(purgeFTSStmt) }
                sqlite3_bind_int64(purgeFTSStmt, 1, cutoffMs)
                try stepDoneUnlocked(purgeFTSStmt)

                let purgeEnrichmentsStmt = try prepareUnlocked(
                    "DELETE FROM content_enrichments WHERE orphaned_at_ms IS NOT NULL AND orphaned_at_ms <= ?;"
                )
                defer { sqlite3_finalize(purgeEnrichmentsStmt) }
                sqlite3_bind_int64(purgeEnrichmentsStmt, 1, cutoffMs)
                try stepDoneUnlocked(purgeEnrichmentsStmt)

                try execUnlocked("COMMIT;")
                return result
            } catch {
                try? execUnlocked("ROLLBACK;")
                throw error
            }
        }
    }

    public func setContentHash(_ contentHash: String, for itemID: ItemID) throws {
        try withLock {
            let normalizedPath = PortableFileName.composed(itemID.rawValue)
            try execUnlocked("BEGIN IMMEDIATE;")
            do {
                let updateCatalog = try prepareUnlocked("UPDATE catalog_items SET content_hash = ? WHERE relative_path = ?;")
                defer { sqlite3_finalize(updateCatalog) }
                bindText(updateCatalog, index: 1, value: contentHash)
                bindText(updateCatalog, index: 2, value: normalizedPath)
                try stepDoneUnlocked(updateCatalog)

                let clearOrphan = try prepareUnlocked(
                    "UPDATE content_enrichments SET orphaned_at_ms = NULL WHERE content_hash = ? AND orphaned_at_ms IS NOT NULL;"
                )
                defer { sqlite3_finalize(clearOrphan) }
                bindText(clearOrphan, index: 1, value: contentHash)
                try stepDoneUnlocked(clearOrphan)

                try execUnlocked("COMMIT;")
            } catch {
                try? execUnlocked("ROLLBACK;")
                throw error
            }
        }
    }

    public func hasEnrichment(contentHash: String, stage: EnrichmentStage, version: Int) -> Bool {
        withLockNoThrow {
            let stmt = try? prepareUnlocked(
                "SELECT 1 FROM content_enrichments WHERE content_hash = ? AND stage = ? AND version = ? LIMIT 1;"
            )
            guard let stmt else { return false }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: contentHash)
            bindText(stmt, index: 2, value: stage.rawValue)
            sqlite3_bind_int(stmt, 3, Int32(version))
            return sqlite3_step(stmt) == SQLITE_ROW
        }
    }

    public func upsertEnrichment(
        contentHash: String,
        stage: EnrichmentStage,
        version: Int,
        text: String,
        metadataJSON: String? = nil,
        now: Date = Date()
    ) throws {
        try withLock {
            let nowMs = now.unixMilliseconds
            try execUnlocked("BEGIN IMMEDIATE;")
            do {
                let upsert = try prepareUnlocked("""
                    INSERT INTO content_enrichments (
                        content_hash, stage, version, text_content, metadata_json, updated_at_ms, orphaned_at_ms
                    ) VALUES (?, ?, ?, ?, ?, ?, NULL)
                    ON CONFLICT(content_hash, stage, version) DO UPDATE SET
                        text_content = excluded.text_content,
                        metadata_json = excluded.metadata_json,
                        updated_at_ms = excluded.updated_at_ms,
                        orphaned_at_ms = NULL;
                    """)
                defer { sqlite3_finalize(upsert) }
                bindText(upsert, index: 1, value: contentHash)
                bindText(upsert, index: 2, value: stage.rawValue)
                sqlite3_bind_int(upsert, 3, Int32(version))
                bindText(upsert, index: 4, value: text)
                bindOptionalText(upsert, index: 5, value: metadataJSON)
                sqlite3_bind_int64(upsert, 6, nowMs)
                try stepDoneUnlocked(upsert)

                if stage == .ocr {
                    let deleteFTS = try prepareUnlocked("DELETE FROM ocr_fts WHERE content_hash = ?;")
                    defer { sqlite3_finalize(deleteFTS) }
                    bindText(deleteFTS, index: 1, value: contentHash)
                    try stepDoneUnlocked(deleteFTS)

                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let insertFTS = try prepareUnlocked("INSERT INTO ocr_fts (content_hash, text_content) VALUES (?, ?);")
                        defer { sqlite3_finalize(insertFTS) }
                        bindText(insertFTS, index: 1, value: contentHash)
                        bindText(insertFTS, index: 2, value: text)
                        try stepDoneUnlocked(insertFTS)
                    }
                }
                try execUnlocked("COMMIT;")
            } catch {
                try? execUnlocked("ROLLBACK;")
                throw error
            }
        }
    }

    public func itemsNeedingEnrichment(
        stage: EnrichmentStage,
        version: Int,
        kinds: Set<ItemKind>,
        limit: Int = 64
    ) -> [CatalogEnrichmentCandidate] {
        guard !kinds.isEmpty, limit > 0 else { return [] }
        return withLockNoThrow {
            let placeholders = Array(repeating: "?", count: kinds.count).joined(separator: ", ")
            let sql = """
                SELECT c.relative_path, c.kind, c.content_hash
                FROM catalog_items c
                WHERE c.kind IN (\(placeholders))
                  AND (
                      c.content_hash IS NULL
                      OR NOT EXISTS (
                          SELECT 1 FROM content_enrichments e
                          WHERE e.content_hash = c.content_hash AND e.stage = ? AND e.version >= ?
                      )
                  )
                ORDER BY c.capture_date_ms DESC
                LIMIT ?;
                """
            guard let stmt = try? prepareUnlocked(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            let sortedKinds = kinds.map(\.name).sorted()
            var index: Int32 = 1
            for kindName in sortedKinds {
                bindText(stmt, index: index, value: kindName)
                index += 1
            }
            bindText(stmt, index: index, value: stage.rawValue)
            index += 1
            sqlite3_bind_int(stmt, index, Int32(version))
            index += 1
            sqlite3_bind_int(stmt, index, Int32(limit))

            var candidates: [CatalogEnrichmentCandidate] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let path = columnString(stmt, 0),
                      let kindName = columnString(stmt, 1),
                      let kind = ItemKind(name: kindName)
                else { continue }
                candidates.append(CatalogEnrichmentCandidate(
                    itemID: ItemID(path),
                    kind: kind,
                    contentHash: columnString(stmt, 2)
                ))
            }
            return candidates
        }
    }

    public func ocrText(for itemID: ItemID) -> String? {
        let normalizedPath = PortableFileName.composed(itemID.rawValue)
        return withLockNoThrow {
            let sql = """
                SELECT e.text_content
                FROM catalog_items c
                JOIN content_enrichments e
                  ON e.content_hash = c.content_hash AND e.stage = ?
                WHERE c.relative_path = ?
                ORDER BY e.version DESC
                LIMIT 1;
                """
            guard let stmt = try? prepareUnlocked(sql) else { return nil }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: EnrichmentStage.ocr.rawValue)
            bindText(stmt, index: 2, value: normalizedPath)
            guard sqlite3_step(stmt) == SQLITE_ROW, let text = columnString(stmt, 0), !text.isEmpty else {
                return nil
            }
            return text
        }
    }

    public func matchingOCRItemIDs(forWords words: [String]) -> Set<ItemID> {
        let cleanedWords = words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanedWords.isEmpty else { return [] }
        let foldedWords = cleanedWords.map { SearchTextFolding.fold($0) }.filter { !$0.isEmpty }
        guard !foldedWords.isEmpty else { return [] }

        return withLockNoThrow {
            if let ftsQuery = Self.fts5Query(forWords: cleanedWords) {
                let sql = """
                    SELECT DISTINCT c.relative_path, e.text_content
                    FROM ocr_fts f
                    JOIN content_enrichments e
                      ON e.content_hash = f.content_hash AND e.stage = ?
                    JOIN catalog_items c
                      ON c.content_hash = f.content_hash
                    WHERE ocr_fts MATCH ?;
                    """
                if let stmt = try? prepareUnlocked(sql) {
                    defer { sqlite3_finalize(stmt) }
                    bindText(stmt, index: 1, value: EnrichmentStage.ocr.rawValue)
                    bindText(stmt, index: 2, value: ftsQuery)
                    var matches: Set<ItemID> = []
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        guard let path = columnString(stmt, 0),
                              let text = columnString(stmt, 1)
                        else { continue }
                        let foldedText = SearchTextFolding.fold(text)
                        if foldedWords.allSatisfy({ foldedText.contains($0) }) {
                            matches.insert(ItemID(path))
                        }
                    }
                    return matches
                }
            }

            // Fallback when a word consists purely of symbols or FTS5 syntax cannot express a punctuation-only query.
            let fallbackSQL = """
                SELECT c.relative_path, e.text_content
                FROM catalog_items c
                JOIN content_enrichments e
                  ON e.content_hash = c.content_hash AND e.stage = ?
                WHERE length(e.text_content) > 0;
                """
            guard let stmt = try? prepareUnlocked(fallbackSQL) else { return [] }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: EnrichmentStage.ocr.rawValue)
            var matches: Set<ItemID> = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let path = columnString(stmt, 0),
                      let text = columnString(stmt, 1)
                else { continue }
                let foldedText = SearchTextFolding.fold(text)
                if foldedWords.allSatisfy({ foldedText.contains($0) }) {
                    matches.insert(ItemID(path))
                }
            }
            return matches
        }
    }

    public func statistics(ocrVersion: Int = 1) -> EnrichmentStatistics {
        withLockNoThrow {
            var stats = EnrichmentStatistics()
            if let stmt = try? prepareUnlocked("SELECT COUNT(*) FROM catalog_items;") {
                defer { sqlite3_finalize(stmt) }
                if sqlite3_step(stmt) == SQLITE_ROW {
                    stats.catalogItemCount = Int(sqlite3_column_int64(stmt, 0))
                }
            }
            if let stmt = try? prepareUnlocked("""
                SELECT
                    SUM(CASE WHEN EXISTS (
                        SELECT 1 FROM content_enrichments e
                        WHERE e.content_hash = c.content_hash AND e.stage = ? AND e.version >= ?
                    ) THEN 1 ELSE 0 END),
                    SUM(CASE WHEN c.kind = 'image' AND (
                        c.content_hash IS NULL OR NOT EXISTS (
                            SELECT 1 FROM content_enrichments e
                            WHERE e.content_hash = c.content_hash AND e.stage = ? AND e.version >= ?
                        )
                    ) THEN 1 ELSE 0 END)
                FROM catalog_items c;
                """)
            {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, index: 1, value: EnrichmentStage.ocr.rawValue)
                sqlite3_bind_int(stmt, 2, Int32(ocrVersion))
                bindText(stmt, index: 3, value: EnrichmentStage.ocr.rawValue)
                sqlite3_bind_int(stmt, 4, Int32(ocrVersion))
                if sqlite3_step(stmt) == SQLITE_ROW {
                    stats.ocrIndexedCount = Int(sqlite3_column_int64(stmt, 0))
                    stats.pendingOCRCount = Int(sqlite3_column_int64(stmt, 1))
                }
            }
            return stats
        }
    }

    public func externalSubjectKeys(for external: ExternalReaction) -> Set<String> {
        withLockNoThrow {
            let sql = """
                SELECT DISTINCT external_subject_key
                FROM catalog_items
                WHERE external_reaction = ? AND external_subject_key IS NOT NULL;
                """
            guard let stmt = try? prepareUnlocked(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: external.rawValue)
            var keys: Set<String> = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let key = columnString(stmt, 0), !key.isEmpty {
                    keys.insert(key)
                }
            }
            return keys
        }
    }

    public func reset() throws {
        try withLock {
            try execUnlocked("""
                BEGIN IMMEDIATE;
                DELETE FROM ocr_fts;
                DELETE FROM content_enrichments;
                DELETE FROM catalog_items;
                COMMIT;
                """)
        }
    }

    // MARK: - Helpers

    private func createSchemaUnlocked() throws {
        try execUnlocked("""
            CREATE TABLE IF NOT EXISTS meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            INSERT OR IGNORE INTO meta (key, value) VALUES ('schema_version', '1');

            CREATE TABLE IF NOT EXISTS catalog_items (
                relative_path TEXT PRIMARY KEY,
                device_id INTEGER NOT NULL,
                inode INTEGER NOT NULL,
                file_size INTEGER NOT NULL,
                mtime_ns INTEGER NOT NULL,
                ctime_ns INTEGER NOT NULL,
                reaction_id TEXT NOT NULL,
                kind TEXT NOT NULL,
                capture_date_ms INTEGER NOT NULL,
                provenance_json TEXT,
                external_reaction TEXT,
                external_subject_key TEXT,
                site TEXT,
                link_url TEXT,
                text_preview TEXT,
                searchable_text TEXT NOT NULL,
                content_hash TEXT,
                updated_at_ms INTEGER NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_catalog_items_identity
                ON catalog_items (device_id, inode, file_size, mtime_ns);
            CREATE INDEX IF NOT EXISTS idx_catalog_items_external
                ON catalog_items (external_reaction, external_subject_key);
            CREATE INDEX IF NOT EXISTS idx_catalog_items_hash
                ON catalog_items (content_hash);

            CREATE TABLE IF NOT EXISTS content_enrichments (
                content_hash TEXT NOT NULL,
                stage TEXT NOT NULL,
                version INTEGER NOT NULL,
                text_content TEXT NOT NULL,
                metadata_json TEXT,
                updated_at_ms INTEGER NOT NULL,
                orphaned_at_ms INTEGER,
                PRIMARY KEY (content_hash, stage, version)
            );

            CREATE VIRTUAL TABLE IF NOT EXISTS ocr_fts USING fts5(
                content_hash UNINDEXED,
                text_content,
                tokenize = 'unicode61 remove_diacritics 2'
            );
            """)
    }

    static func fts5Query(forWords words: [String]) -> String? {
        var clauses: [String] = []
        for word in words {
            let tokens = word.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            guard !tokens.isEmpty else { return nil }
            for token in tokens {
                let escaped = token.replacingOccurrences(of: "\"", with: "\"\"")
                clauses.append("\"\(escaped)\"*")
            }
        }
        return clauses.isEmpty ? nil : clauses.joined(separator: " AND ")
    }

    private static func externalSubjectKey(for item: Item) -> String? {
        guard let rawExternal = item.provenance.externalReaction,
              let external = ExternalReaction(rawValue: rawExternal)
        else { return nil }
        if case .link(let url) = item.payload, let key = external.subject(at: url)?.key {
            return key
        }
        return item.provenance.pageURL.flatMap { external.subject(at: $0)?.key }
    }

    private func withLock<Result>(_ body: () throws -> Result) throws -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func withLockNoThrow<Result>(_ body: () -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func execUnlocked(_ sql: String) throws {
        guard let db else { throw SQLiteEnrichmentError.openFailed("Database is closed.") }
        var errorMessage: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errorMessage)
        if rc != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            if let errorMessage { sqlite3_free(errorMessage) }
            throw SQLiteEnrichmentError.statementFailed(message)
        }
    }

    private func prepareUnlocked(_ sql: String) throws -> OpaquePointer {
        guard let db else { throw SQLiteEnrichmentError.openFailed("Database is closed.") }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw SQLiteEnrichmentError.statementFailed(String(cString: sqlite3_errmsg(db)))
        }
        return stmt
    }

    private func stepDoneUnlocked(_ stmt: OpaquePointer) throws {
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_step returned \(rc)"
            throw SQLiteEnrichmentError.statementFailed(message)
        }
    }

    private func queryUnlocked(_ sql: String, row: (OpaquePointer) -> Void) throws {
        let stmt = try prepareUnlocked(sql)
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            row(stmt)
        }
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, transientDestructor)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, transientDestructor)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let pointer = sqlite3_column_text(stmt, index)
        else { return nil }
        return String(cString: pointer)
    }
}

/// Exposes full OCR search when unlocked and teaser `proOnlyOCRMatchCount` when locked.
public struct GatedEnrichmentReader: EnrichmentReading {
    public let store: SQLiteEnrichmentStore
    public let isOCRUnlocked: @Sendable () -> Bool

    public init(store: SQLiteEnrichmentStore, isOCRUnlocked: @escaping @Sendable () -> Bool) {
        self.store = store
        self.isOCRUnlocked = isOCRUnlocked
    }

    public func ocrText(for itemID: ItemID) -> String? {
        guard isOCRUnlocked() else { return nil }
        return store.ocrText(for: itemID)
    }

    public func matchingItemIDs(forWords words: [String]) -> Set<ItemID> {
        guard isOCRUnlocked() else { return [] }
        return store.matchingOCRItemIDs(forWords: words)
    }

    public func proOnlyOCRMatchCount(forWords words: [String], excluding excludedIDs: Set<ItemID>) -> Int {
        guard !isOCRUnlocked() else { return 0 }
        return store.matchingOCRItemIDs(forWords: words).subtracting(excludedIDs).count
    }
}

/// Lazily opened read-only WAL reader that follows dynamic `StoreLocationSetting` resolution for `serve-mcp`.
public final class DynamicSQLiteEnrichmentReader: EnrichmentReading, @unchecked Sendable {
    private let resolveStoreRoot: @Sendable () -> URL
    private let cacheBase: URL?
    private let isOCRUnlocked: @Sendable () -> Bool
    private let lock = NSLock()
    private var cachedURL: URL?
    private var cachedStore: SQLiteEnrichmentStore?

    public init(
        storeRoot: @escaping @Sendable () -> URL,
        cacheBase: URL? = nil,
        isOCRUnlocked: @escaping @Sendable () -> Bool
    ) {
        self.resolveStoreRoot = storeRoot
        self.cacheBase = cacheBase
        self.isOCRUnlocked = isOCRUnlocked
    }

    private func currentReader() -> SQLiteEnrichmentStore? {
        let databaseURL = PlatformDirectories.enrichmentDatabaseFile(for: resolveStoreRoot(), base: cacheBase)
        lock.lock()
        defer { lock.unlock() }
        if cachedURL == databaseURL, let cachedStore {
            return cachedStore
        }
        guard let opened = SQLiteEnrichmentStore.openReaderIfPresent(databaseURL: databaseURL) else {
            cachedURL = databaseURL
            cachedStore = nil
            return nil
        }
        cachedURL = databaseURL
        cachedStore = opened
        return opened
    }

    public func ocrText(for itemID: ItemID) -> String? {
        guard isOCRUnlocked(), let store = currentReader() else { return nil }
        return store.ocrText(for: itemID)
    }

    public func matchingItemIDs(forWords words: [String]) -> Set<ItemID> {
        guard isOCRUnlocked(), let store = currentReader() else { return [] }
        return store.matchingOCRItemIDs(forWords: words)
    }

    public func proOnlyOCRMatchCount(forWords words: [String], excluding excludedIDs: Set<ItemID>) -> Int {
        guard !isOCRUnlocked(), let store = currentReader() else { return 0 }
        return store.matchingOCRItemIDs(forWords: words).subtracting(excludedIDs).count
    }
}
#endif
