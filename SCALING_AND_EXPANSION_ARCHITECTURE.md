# Scaling and Expansion Architecture

This specification defines the Pareto-optimal architecture and dependency-ordered milestones for scaling Universal Like Button to 100,000-item personal archives, eliminating browser head-of-line blocking, expanding capture coverage across macOS Safari and iOS, and raising human and AI retrieval recall without compromising plain-folder storage or security invariants.

## Governing Objective and Hard Constraints

Universal Like Button optimizes a constrained lexicographic objective:

1. **Hard floor constraints (never traded away):**
   - Plain folders remain the sole canonical source of truth; no authoritative database or index file is written inside the store directory.
   - Deleting the operating system's cache directory loses zero user data and triggers transparent reconstruction.
   - Cloud-evicted (`SF_DATALESS` / `.notDownloaded`) files are never opened or faulted during scans, external-reaction deduplication, search, or MCP reads.
   - All network fetches enforce `SafeFetch` SSRF/DNS-pinning rules; all inline SVGs enforce passive allowlist validation; all MCP output enforces read-only boundaries and untrusted-content marker neutralization.
2. **Primary hillclimb objective:** **Effort-Adjusted Recall Yield** across both human browsing (`History` / `Review`) and local AI retrieval (`serve-mcp`).
3. **Primary coverage multiplier:** Capture completeness across a macOS user's actual reading and browsing surfaces (Chromium + Safari + iOS).

---

## Milestone 1: Disposable Catalog Cache, O(1) External Lookup, and Trigram Search *(Implemented)*

### Implemented Components

- **Disposable binary catalog (`StoreCatalogCache` + `SnapshotEntryCache`):**
  - Persists parsed item metadata, prefolded searchable text, and external-reaction subject keys in a compact, bounds-checked little-endian binary catalog file strictly outside the store directory (`~/Library/Caches/com.memorysynchub.universal-like-button/store-catalogs/` on macOS, `$XDG_CACHE_HOME/universal-like-button/store-catalogs/` on Linux, `%LOCALAPPDATA%\UniversalLikeButton\Cache\store-catalogs\` on Windows).
  - Every entry is validated against POSIX `lstat` (`deviceID`, `inode`, `fileSize`, `mtimeNs`, `ctimeNs`) plus `isDataless`. In-place file edits, `setxattr` updates, renames, deletions, and cloud eviction transitions invalidate immediately.
  - Writes coalesce asynchronously onto a dedicated utility queue so snapshot reads, saves, and withdrawals never stall on catalog serialization.
  - Temporary directories and `LIKE_BUTTON_DISABLE_CATALOG_CACHE=1` bypass user cache persistence automatically.
- **Stat-validated external-reaction index (`ExternalReactionLedger`):**
  - Replaces per-click full-folder `.webloc`/xattr parsing with `lstat`-validated per-folder `ExternalFolderIndex` maps (`subjectKey -> Set<fileName>` and `blueskyRkey -> Set<fileName>`), eliminating `O(N)` file reads during `isOnRecord`, `record`, and `withdraw`.
- **Pure-Swift trigram inverted index (`SearchIndex` + `QueryService` + `HistoryQuery`):**
  - Packs 3-scalar windows of NFC-normalized folded text losslessly into `UInt64` keys (21 bits per scalar) and intersects posting lists rarest-first.
  - Unions trigram intersections with oversized `.txt` files (`> 4096` bytes) and `EnrichmentReading` OCR/link candidate sets before running exact verification and relevance scoring, guaranteeing bit-for-bit identical results to linear scans across all Unicode scripts and cross-field queries.
  - Lazily constructed once per `StoreSnapshot` (and per `HistoryContents.generation`), avoiding any overhead on non-search reloads.

---

## Milestone 2: Multiplexed Native Messaging and MCP Session Digest *(Implemented)*

### Implemented Components

- **Dual-lane multiplexed native messaging (`BrowserRequest`, `BrowserReply`, `NativeMessagingHost`, `BrowserExtension/hostClient.js`):**
  - Requests carry an optional validated `requestId` (up to 64 ASCII `[A-Za-z0-9._-]` characters) echoed verbatim on replies.
  - `NativeMessagingHost.run(input:output:)` reserves half of its 8-request concurrency budget for fast actions (`list-reactions`, `set-*`, `note-copy`, `count-seen`, `withdraw-external-reaction`) while bounding concurrent media-fetching actions (those whose `BrowserRequest.Action.fetchesMedia` is true: `save`, `record-external-reaction`) to 4.
  - Requests without `requestId` drain in-flight tasks and execute sequentially in strict FIFO order to preserve compatibility with pipelined callers.
  - `BrowserExtension/hostClient.js` correlates replies by `requestId`, discards late replies after per-request timeouts without disrupting healthy concurrent requests, and resets the port if a fast control action times out or disconnects.
- **Read-only MCP `sessions` tool (`ModelContextServer`):**
  - Exposes `SessionClustering` 30-minute contiguous saving sittings over stdio MCP with time window, item counts, top reactions, top sites, kind counts, and up to 5 marker-neutralized sample items per sitting (`includeArchiveImports` defaults to `false`).
  - Reduces LLM context tokens and tool calls required to answer temporal synthesis queries (*"what have I been researching this week?"*).

---

## Milestone 3: Detached App-Owned Async Media Archival, Live-DOM Capture, and Portable Provenance *(Implemented)*

### Implemented Components

1. **Detached app-owned async media upgrade queue (`PendingMediaQueue` + `MediaArchiveCoordinator` + `HeadlessCommand` `drain-media`):**
   - Inline browser captures keep their fast 20-second MV3-safe fetch path and immediately persist a durable `.webloc` link or `.txt` fallback when a slow video or CDN image fails or times out.
   - Whenever an inline media fetch falls back to a placeholder in a non-temporary store, `BrowserRequestDispatcher` enqueues a bounded `PendingMediaJob` (max 500 entries, 4 MB cap, 24-hour TTL, 3 attempts with 15 s / 60 s / 300 s backoff) into a strictly disposable OS-cache queue file (`pending-media.json`, serialized via `FileLock` and atomic `O_NOFOLLOW` `0o600` `VerifiedPath` writes) and posts `NativeMessagingHost.pendingMediaDidChangeNotification` scoped to `settingsFile`.
   - `ApplicationParts` on macOS drains queued jobs on app launch, store switch, and host announcements (zero periodic timers) using `MediaDownloader.background` (120-second timeout); Linux and Windows users can invoke `like-button-host drain-media [--store <folder>]`.
   - Every queued URL and external-reaction CDN target is re-validated fail-closed through `BrowserCapturePlanner` and `SafeAddressValidator` before fetching; before committing, `MediaArchiveCoordinator` re-checks that the placeholder item still exists unchanged, saves the downloaded media with the original `captureDate`, `provenance`, `externalReaction`, and `application`, and then trashes the placeholder atomically.
   - `like-button-host` now reuses `NativeMessagingHost.live`'s cached `ItemStore` and `StoreCatalogCache` rather than bypassing store caching on Linux and Windows.
2. **Live-DOM rendered prose capture (`BrowserExtension/captureDetectors.js`):**
   - Adds `extractLiveArticleText`, stripping navigation, footer, form, button, subscribe-widget, paywall, and hidden chrome directly from the already-rendered DOM without extra network fetches.
   - Upgrades full Substack essays (`.body.markup` / `.available-content` with substantial rendered prose) and generic full-page `<article>` / Schema.org `Article` views to `kind: "post"` captures with durable offline text alongside canonical source URLs, while leaving short or paywalled preview stubs as links.
3. **Lossless embedded PNG and JPEG provenance (`ImageMetadata` + `ItemRepository` + `ExternalReactionLedger`):**
   - Pure-Swift `Foundation`-only framing embeds compact `StoreCodec.Record` JSON losslessly into PNG `iTXt` chunks (keyword `com.memorysynchub.universal-like-button.record`, IEEE CRC-32 verified, placed directly after `IHDR`) and JPEG `COM` (`0xFF 0xFE`) segments (`ULB1:` prefix, placed after `SOI` / leading `APP0`) without re-encoding image pixels.
   - `ItemRepository` and `ExternalReactionLedger` fall back to reading a bounded 64 KB prefix via `ImageMetadata.readRecord(of:)` only when platform extended attributes are absent on non-dataless image files, preserving provenance and external-reaction deduplication across Dropbox, Google Drive, OneDrive, Git, and FAT volumes without creating sidecar files.

---

## Milestone 4: Safari Web Extension and Thin iOS Share Sheet *(Implemented)*

The bundled macOS Safari Web Extension, iOS 17 SwiftPM support (`LikeButtonCore`, `SafeFetch`, and `LikeButtonHost`), and the `iOS/` companion app, Share Extension, and iOS Safari Web Extension are implemented.

### Architecture

1. **Bundled macOS Safari Web Extension (`Application/SafariExtension`):**
   - XcodeGen embeds `UniversalLikeButtonSafariExtension` in `Universal Like Button.app`. `Scripts/stage-safari-extension.mjs` stages the shared Manifest V3 runtime, including all seven site adapters, and removes Chrome's development key.
   - `SafariWebExtensionHandler` receives one-shot native messages inside the macOS App Sandbox (`ENABLE_APP_SANDBOX: true`, team-prefixed App Group `$(TeamIdentifierPrefix)com.memorysynchub.ulb`) and forwards them via `SafariBridgeClient` over a `0o600`, same-UID (`getpeereid`) App Group Unix domain socket (`s.sock`) to `SafariBridgeServer` hosted by the running unsandboxed containing macOS app, which executes `SafariWebExtensionBridge` / `BrowserRequestDispatcher` against the configured store.
   - Safari routes messages to the bundled extension directly. Users enable the extension in Safari Settings.
2. **Thin iOS Companion, Share Extension, and Safari Web Extension (`iOS/`):**
   - `iOS/project.yml` builds `UniversalLikeButtoniOS`, `UniversalLikeButtoniOSShareExtension`, `UniversalLikeButtoniOSSafariExtension`, and `UniversalLikeButtoniOSTests` against the iOS 17 `LikeButtonShare` product in `Package.swift`, which carries `LikeButtonCore`, `LikeButtonHost`, and `SafeFetch`; the Safari extension links `LikeButtonHost` alone.
   - `StoreBookmark` persists the user's selected iCloud Drive or Files folder via security-scoped bookmarks (falling back to the App Group container or on-device Documents folder) and balances `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()` around every `ItemStore` operation (`NSFileCoordinator` coordination is automatic inside `ItemStore` via `FileCoordination`).
   - `UniversalLikeButtoniOSShareExtension` (`ShareViewController` + `IOSShareExtractor`) accepts URLs, images, videos, files, and selected text from X, Bluesky, Reddit, YouTube, Pinterest, Safari, Photos, and native iOS shopping apps (Amazon, Etsy, eBay, Shop, Depop, Target, IKEA) under strict attachment/size/dimension/timeout bounds, resolves retail shortlinks through `SafeRedirectResolver` + `SharePayloadNormalizer`, presents the user's reaction strip from `ItemStore.prepareReactions()`, and writes directly into the chosen reaction folder with embedded image provenance.
   - `UniversalLikeButtoniOSSafariExtension` stages the shared MV3 runtime via `Scripts/stage-safari-extension.mjs` and forwards Safari native messages to `SafariWebExtensionBridge(storeDirectory:settingsFile:)` while holding security-scoped access to the active store.
   - **Shopping-App Share Sheet and macOS Services Capture (Implemented in `LikeButtonCore`, `SafeFetch`, `LikeButtonShare`, and `LikeButtonMacOS`; sandboxed macOS `.appex` target remaining):**
     - `SharePayloadNormalizer` normalizes compound `NSItemProvider` payloads combining a product title/blurb, shortlink (`a.co/d/...`, `amzn.to/...`, `etsy.me/...`, `ebay.us/...`) or referral-laden URL, and preview image: it strips mobile boilerplate, pairs any shared preview image as the primary visual payload alongside canonical `pageURL` provenance (falling back to `.webloc`/`.url` when no image is provided), and strips tracking/referral parameters while preserving variant identifiers.
     - `SafeRedirectResolver.resolveRetailShortlink` + `ProductURLCanonicalizer` resolve known mobile retail shortlink hosts (`a.co`, `amzn.to`, `etsy.me`, `ebay.us`) strictly through `SafeFetch` (SSRF/DNS pinning, max 5 redirects, 0 body bytes, HTTPS downgrade blocking, no cookies or credentials, bounded timeout) and fall back cleanly to the original URL on failure, followed by marketplace canonicalization (`/dp/<ASIN>`, `/listing/<id>`, `/itm/<id>`, `/products/<handle>`).
     - `ServicesShareAdapter` (`LikeButtonMacOS`) reads macOS `NSServices` (`saveFromService` via `NSApplication.shared.servicesProvider`, declared in `project.yml`) and `IOSShareExtractor` reads the iOS Share Extension's `[NSExtensionItem]` / `[NSItemProvider]`; both produce a `LikeButtonShare` `StagedShareBatch` under the same attachment/byte limits and symlink rejection, saved under `Provenance.Method.shareSheet`. Adding a standalone macOS `com.apple.share-services` `.appex` target would move `IOSShareExtractor`'s item reading into `LikeButtonShare`, and requires enabling the macOS App Sandbox and provisioning an Apple Developer Portal App Group container (`com.apple.security.application-groups`) across both the containing Developer ID app and extension bundle.
   - **Optional Backward-Compatible `ProductSnapshot` Metadata (Implemented across Core, Host, Extension, macOS History UI, and MCP):**
     - `ProductSnapshot` (`price`, `currency`, `brand`, `merchant`, `sku`, `availability`) is persisted on `StoreCodec.Record` / `Provenance`, `.webloc` `ULBProduct*` keys, lossless PNG `iTXt` / JPEG `COM` metadata, disposable `StoreCatalogCache` schema v4, `Item.searchableText`, `QueryService` (`MatchField.product`), `BrowserRequest`/`BrowserCapturePlanner`/`PendingMediaQueue`, `BrowserExtension` (`captureDetectors.js` + `protocol.js`), `ItemDescription`, native macOS History Grid/List/Review views (`ItemFormatter` badges, subtitles, and metadata strips), and `ModelContextServer` `items`/`item` tools with untrusted-content marker neutralization.
     - Captures a point-in-time price snapshot at save time only: no authoritative store database, no sidecar files inside the folder store, and no periodic background price polling.
   - *Decision rationale:* Captures mobile saves and native shopping-app wishlists into the exact same folder layout with zero cloud backend, zero accounts, and zero new sync protocols.

---

## Milestone 5: Pro Local Text Semantic & Perceptual `dHash` Index (`ProCapabilities`) *(Shipped in `v0.2.0`–`v0.3.0`)*

### Architecture

Extend the existing `ProCapabilities` boundary (`EnrichmentReading` + `StoreIndexing`) in `Sources/LikeButtonCore/Pro/ProCapabilities.swift` while keeping the open-source core dependency-free:

1. **Derived index storage:** All derived Pro state (SQLite FTS5 over OCR + link Markdown, compact quantized CoreML embeddings, and 64-bit perceptual image hashes `dHash`) stays strictly under `~/Library/Caches/com.memorysynchub.universal-like-button/enrichment.sqlite`, keyed by `(itemID, FileFingerprint)`.
2. **Hybrid retrieval (`QueryService` + `ModelContextServer`):**
   - The optional `SemanticScoring` capability in `ProCapabilities` accepts a query string and returns `SemanticScore` values containing an item ID and similarity. The open-source build provides a no-op scorer. A Pro provider can use Apple Neural Engine embeddings with thermal- and battery-gated background indexing that pauses in Low Power Mode.
   - Fuse exact/BM25 lexical rank and semantic rank using Reciprocal Rank Fusion (RRF):
     $$\text{RRF}(d) = \frac{1}{k + r_{\text{lexical}}(d)} + \frac{1}{k + r_{\text{semantic}}(d)}, \quad k = 60$$
   - Both candidate sets must satisfy the same non-word filters. Relevance ranking fuses them before pagination and marks semantic hits with `MatchField.semantic`.
   - macOS History exposes **Newest First** / **Best Matches** search ordering across Grid and List (lexical in Core; hybrid lexical + semantic in Pro), renders `SearchMatchDetail` match-field badges and centered excerpts, displays Pro extracted `linkText` and durable `.md` offline link snapshots (`Provenance.Method.offlineSnapshot`, stacked with `.webloc` via `SubjectKey` and readable natively even when OS Caches are cleared) in `ReviewLinkReaderView`, pins composable Pro `SavedSmartSearch` filters in the sidebar (stored in `settings.json`), surfaces provenance in the `⌘I` `ItemInspectorView` (adding selectable OCR/link text, clickable `Related Items`, and one-click offline snapshotting in Pro), and opens `NearDuplicateResolverSheet` from Review, Inspector, or context menus (reading bounded local headers via `VerifiedPath.localPrefix` so cloud-evicted `SF_DATALESS` files never download, keeping cross-reaction copies and site records safe by default, with undoable `⌘Z` cleanup and cluster-scoped APFS block sharing). Unified Pro also ships visual search hooks (`--color`/`--scene`/`--aspect`/`--min-width`/`--min-height` via `EnrichmentReading` and `QueryService`) and structured entity/product filters (`--entity-kind`/`--entity`). The read-only `related` MCP tool resolves IDs against the current snapshot and returns semantic, visual, and near-duplicate matches.
3. **Evaluation harness:**
   - Gate every ranking and embedding change against an expanded golden retrieval suite in `QueryRelevanceEvalTests.swift` tracking **Top-1 Accuracy**, **MRR@5**, **Recall@5** on visual/conceptual queries, and **P99 query latency** at 50,000 items.

---

## Dependency Order

```mermaid
flowchart LR
    M1["M1: Disposable Catalog + O(1) External Index + Trigram Search (Done)"] --> M2["M2: Multiplexed IPC + MCP Sessions Tool (Done)"]
    M2 --> M3["M3: Detached Async Media Queue + Live-DOM Snapshot + Portable Provenance (Done)"]
    M1 --> M4["M4: Bundled Safari Web Extension + Thin iOS Companion & Extensions (Done)"]
    M1 --> M5["M5: Text Semantic + dHash Index + Related MCP (v0.2.0) & Mac Pro Recall UI (main / v0.3.0)"]
    M2 --> M5
```
