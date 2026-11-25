# Architectural Seams for Dual-Track Robustness

To ensure every investment in **Level 2 (Human Vault)** and **Level 3 (AI Context Engine)** compounds rather than forks the codebase, hold these six architectural invariants strictly across `Sources/LikeButtonCore`, `Sources/LikeButtonHost`, `Sources/LikeButtonMacOS`, `Application/`, and `BrowserExtension/`.

---

## Invariant 1: Folders Remain the Source of Truth; Derived State Uses a 2-Tier Rebuildable SQLite Index

- **Rule:** `~/Universal Like Button` (or any user-chosen store folder) contains *only* ordinary user files and reaction folders. Never write SQLite databases, vector blobs, or cache directories inside the store folder—and move `.store.lock` (`Sources/LikeButtonCore/Storage/StoreLock.swift`) out of `rootDirectory` into local app state so synced folders never churn lockfiles.
- **2-Tier Schema in `enrichment.sqlite`** (stored in `~/Library/Application Support/io.github.fluffyrabbot.universal-like-button/<storeRootHash>/enrichment.sqlite` on macOS, `$XDG_CACHE_HOME` on Linux, `%LOCALAPPDATA%` on Windows):
  1. **`catalog_items` (stat-validated read-through cache, keyed by NFC-normalized `relative_path`):**
     - Stat fingerprint: `(device_id, inode, file_size, mtime_ns, ctime_ns)` — explicitly includes `ctime` (`.attributeModificationDateKey`) because `setxattr` updates `ctime`, not `mtime`.
     - Cached store fields: `reaction_id`, `kind`, `capture_date_ms`, `provenance_json`, `external_reaction`, `external_subject_key`, `site`, `link_url`, `text_preview`, `cloud_state`, `content_hash`.
     - **Why this matters:** Eliminates full-store eager `getxattr`/`.webloc`/`.txt` rescans at 10k–50k items, eliminates `ExternalReactionLedger`'s O(N²) folder scan during bulk Archive Import via an index on `(reaction_id, external_subject_key)`, and keeps `serve-mcp` fast on large stores.
  2. **`content_enrichments` (content-addressed, keyed by `(content_hash, stage, version)`):**
     - Stores expensive derived artifacts (`ocr`, `transcript`, `link_markdown`, `embedding`) plus FTS5 virtual tables (`items_fts`).
     - **Zero-cost rename/move reuse:** When path A disappears and path B appears, match `(device_id, inode, file_size, mtime_ns)` in `catalog_items` to transfer `content_hash` in O(1) without re-hashing; for cross-volume moves/copies, hash asynchronously (full SHA-256 ≤ 16 MB; sampled head/mid/tail SHA-256 for large videos) and hit `content_enrichments` directly.
     - Retain orphaned `content_hash` rows for a short grace period so `Command-Z` Trash restore (`ItemStore.restore`) reuses enrichments immediately.
- **Multi-Client SQLite WAL Discipline:**
  - Single writer (`LikeButtonMacOS` `EnrichmentPipeline`, or advisory-locked headless CLI pass); `serve-mcp` processes are strictly readers and never run migrations.
  - Configure `PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA busy_timeout = 5000;`.
  - **Critical WAL reader rule:** Open `enrichment.sqlite` in `serve-mcp` with `SQLITE_OPEN_READWRITE` (without `SQLITE_OPEN_CREATE`) + `PRAGMA query_only = ON;` — **never** `SQLITE_OPEN_READONLY`, which fails in WAL mode when `-shm`/`-wal` are absent. Use short per-call read transactions (never hold open transactions across idle stdio waits) and fall back transparently to live `ItemStore` if the DB is absent or mid-rebuild.
  - Use system `import SQLite3` (macOS 14+ ships SQLite 3.43+ with FTS5 built in) so `Package.swift` stays zero-external-dependency.

---

## Invariant 2: One `QueryService` in `LikeButtonCore` Feeds Both `LikeButtonMacOS` and `ModelContextServer`

- **Rule:** Eliminate the existing search/filtering split between `ItemQuery` (`Domain/ItemDescription.swift`, used only by MCP) and `HistoryIndex`/`HistoryQuery`/`HistoryGrouping` (`LikeButtonMacOS`, which currently diverges on `.widthInsensitive` folding, duplicates >4 KB `fullText` fallback, and traps `ReactionGroup` + 30-minute `sessions` inside the GUI).
- **Implementation seam (`Sources/LikeButtonCore/Query/`):**
  - Evolve `ItemQuery` to support:
    - Keyword `words` + optional `semanticQuery` (graceful FTS5 fallback)
    - `reactions: Set<ReactionID>?` (covers single reactions, `ReactionGroup.members`, and L3 Context Pack allowlists) + `excludedReactions: Set<ReactionID>`
    - `externalReactions`, `externalSites`, `kinds`, `sites`, `excludedSites`, `sourceApplication`, `dateRange`
    - `matchFields: Set<MatchField>?`, `sort: ItemSort`, cursor/offset pagination
  - Return `QueryResult { totalCount, matches: [QueryMatch], facets: QueryFacets, proOnlyMatchCounts: [MatchField: Int] }` where each `QueryMatch` carries `matchedFields` and match-centered `snippets`.
  - Promote `SessionClustering` (from `HistoryGrouping.sessions`) and `Item.sourceApplicationLabel` (from `HistoryGrouping.application(of:)`) into `LikeButtonCore` so both History UI and MCP `get_activity_window` share identical session boundaries.
  - Both `LikeButtonMacOS` History (`⌘F`, debounced async off-main) and `ModelContextServer` call `QueryService.execute(_:)`.

---

## Invariant 3: Capture & UI Stay Fast, Non-Blocking, and Decoupled from Enrichment

- **Rule:** Capture (`BrowserExtension/`, `BrowserRequestDispatcher`) only validates, fetches immediate media, and writes files + provenance to disk. Heavy work (Vision OCR, embeddings, transcription, link hydration) runs asynchronously off the hot path.
- **Concrete seams to fix in existing code:**
  - **Path-aware, batch-pausable `StoreWatcher`:** Pass changed `eventPaths` out of `StoreWatcher` instead of discarding them so `EnrichmentPipeline` and incremental `StoreCoordinator` only re-stat touched files—and coalesce/pause full reloads during bulk `ArchiveImportCoordinator` runs (stopping `ReactionArtwork.invalidatePictures()` storms on item-only changes).
  - **No synchronous `@MainActor` `reload()`:** Replace synchronous `History.reload()` after `move`/`trash`/`restore`/`make` (`History.swift`) with optimistic in-memory mutation + off-main reconciliation so `HistoryReview` stays instant at 10k+ items.
  - **No blocking `readLine()` on Swift Concurrency's cooperative pool:** Move `ModelContextServer`'s stdio read loop off `Task.detached` onto a dedicated POSIX/thread reader feeding an `async` dispatcher, and resolve `StoreLocationSetting` dynamically per request (matching `NativeMessagingHost`) instead of freezing `storeDirectory()` at `StoreCommand` startup.

---

## Invariant 4: Capability-Scoped `ProCapabilities` Injected Above Both GUI and Headless (`serve-mcp`)

- **Rule:** Never gate core views or host logic on marketing tier booleans (`isPro`, `isLevel2`). Inject capability-scoped protocols once at the single composition root in `Application/main.swift` → `runApplication(...)` (`Application.swift`).
- **Implementation seam:**
  - Define zero-dependency protocols in `LikeButtonCore` (`EnrichmentReading`, `OCRProviding`, `ArchiveImporting`, `SemanticSearchProviding`, `TranscriptProviding`, `ExportBridging`, `LicenseProviding`) and in `LikeButtonHost` (`MCPAdvancedProviding`), grouped in `ProCapabilities` with `ProCapabilities.openSource` returning `NoOp` defaults so the public repo compiles and passes `swift test` standalone.
  - **Critical composition-root placement:** Resolve `ProCapabilities` (including offline Ed25519 `CryptoKit` license state persisted in `Application Support` beside `settings.json`, mirroring `SUPublicEDKey` in `project.yml`) **above** `HeadlessCommand.isRequested(in: arguments)` in `Application.swift` so both `ApplicationParts` (GUI) and `serve-mcp` receive identical capabilities and read-only `SQLiteEnrichmentStore` access.
  - Replacing direct Ed25519 licensing with Setapp (Phase L2.2) then swaps only `LicenseProviding` in `Application/main.swift`.

---

## Invariant 5: Sync-Safe & Cross-Platform File Handling (Solving the iCloud / xattr Paradox)

- **Rule:** Treat iCloud Drive, Dropbox, Syncthing, and external volumes as first-class store locations without corrupting metadata or triggering download storms.
- **Concrete gaps to resolve before advertising cloud-folder sync (Stage 3B / Phase L2.3):**
  1. **Evicted `.icloud` & macOS 14+ dataless FileProvider files:** `DirectoryEntries.swift` (`[.skipsHiddenFiles]`) and `ItemRepository.swift` (`name.hasPrefix(".")`) currently make evicted files silently vanish—and an evicted `..reaction.json.icloud` causes `ReactionRepository.prepareReactions()` to overwrite `.reaction.json` and permanently strip `externalIdentifier`. Add `Item.CloudState` (`.local`, `.evictedPlaceholder`, `.downloading`) using `.isUbiquitousItemKey` / `.ubiquitousItemDownloadingStatusKey` / `SF_DATALESS`; never read contents of dataless files during `snapshot()`; never overwrite `.reaction.json` when a placeholder exists (request download of tiny control files instead).
  2. **Custom xattr stripping across sync:** `ExternalReactionLedger` and `Provenance` rely on custom xattrs (`io.github.fluffyrabbot.universal-like-button.record`) for images, videos, and `.txt` posts, which iCloud Drive (especially iOS), Dropbox, and default Syncthing often drop. Explicitly test FileProvider `#S` sync flags on macOS/iOS and define format-native provenance fallbacks (e.g., lossless PNG `iTXt` / JPEG-WebP XMP `UserComment` / `.webloc` extra plist keys) while keeping zero extra sidecar files in Finder.
  3. **Move `.store.lock` out of `rootDirectory`:** Relocate local advisory locks to `Application Support` / `XDG_RUNTIME_DIR` keyed by store path hash.
  4. **NFC canonical `ItemID`:** Always normalize `ItemID` through `PortableFileName.composed(...)` so macOS NFD and Linux/Windows NFC never diverge in `enrichment.sqlite`.

---

## Invariant 6: Transport-Agnostic Host & Browser Capture Boundaries

- **Rule:** Keep browser capture logic decoupled from Chromium-specific native messaging and site DOM quirks.
- **Implementation seams:**
  - **Extract `BrowserRequestDispatcher` from `NativeMessagingHost.swift`:** Separate stdio framing / `isHostInvocation` from pure `async` `BrowserRequest → BrowserReply` handling so Chromium stdio, Firefox stdio, and a future sandboxed Safari `.appex` (`SFSafariWebExtensionHandler` bridged via App Group + XPC/Mach to the unsandboxed Developer ID app) share 100% of validation and store logic.
  - **Post-rooted site adapters:** Refactor `BrowserExtension/*Reactions.js` to expose pure `extractPost(postElement)` + `mutationRoot(control)` helpers (removing site leaks like GitHub's `.starring-container` from `reactionWatcher.js`) so live clicks, Stage 2.2 Scroll Rescue, and real-DOM fixture tests share one implementation.

---

## Pre-Divergence Architecture Checklist

- [ ] `enrichment.sqlite` uses the 2-tier `catalog_items` + `content_enrichments` schema outside the store folder, passes a delete-and-rebuild test, and opens WAL readers via `SQLITE_OPEN_READWRITE` + `PRAGMA query_only = ON`.
- [ ] `.store.lock` lives outside `rootDirectory` in local app/runtime state.
- [ ] `QueryService` in `LikeButtonCore` is the sole search/filter/session engine used by both `LikeButtonMacOS` History and `ModelContextServer`.
- [ ] `StoreWatcher` passes changed `eventPaths`, pauses/coalesces cleanly during bulk import, and `History` mutations never run synchronous `@MainActor` full-store reloads.
- [ ] `ModelContextServer` resolves store location dynamically per request and runs stdio I/O off Swift Concurrency's cooperative pool.
- [ ] `ProCapabilities` is injected above `HeadlessCommand.isRequested` in `Application.swift` and builds cleanly with `NoOp` defaults in the public repo.
- [ ] `ItemStore` handles `.icloud` / dataless files without dropping items or overwriting evicted `.reaction.json` files.
