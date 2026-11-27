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
  - `NativeMessagingHost.run(input:output:)` reserves half of its 8-request concurrency budget for fast actions (`list-reactions`, `set-*`, `note-copy`, `count-seen`, `withdraw-external-reaction`) while bounding concurrent media-fetching actions (`save`, `record-external-reaction`) to 4.
  - Requests without `requestId` drain in-flight tasks and execute sequentially in strict FIFO order to preserve compatibility with pipelined callers.
  - `BrowserExtension/hostClient.js` correlates replies by `requestId`, discards late replies after per-request timeouts without disrupting healthy concurrent requests, and resets the port if a fast control action times out or disconnects.
- **Read-only MCP `sessions` tool (`ModelContextServer`):**
  - Exposes `SessionClustering` 30-minute contiguous saving sittings over stdio MCP with time window, item counts, top reactions, top sites, kind counts, and up to 5 marker-neutralized sample items per sitting (`includeArchiveImports` defaults to `false`).
  - Reduces LLM context tokens and tool calls required to answer temporal synthesis queries (*"what have I been researching this week?"*).

---

## Milestone 3: Detached App-Owned Async Media Archival and Durable Provenance

### Problem

Even with multiplexed native messaging, Chromium MV3 terminates idle extension service workers after 30 seconds, which kills any child `like-button-host` process still downloading large videos or slow CDN images. Additionally, YouTube likes and GitHub stars currently store only `.webloc` links, and non-iCloud cloud sync services (Dropbox, Google Drive, OneDrive) strip extended attributes.

### Architecture

1. **Instant-ACK write + atomic upgrade pipeline:**
   - When `save` or `record-external-reaction` includes remote media URLs and the desktop app's background transfer coordinator is active:
     1. Write an immediate durable `.webloc` link (or post `.txt`) with full provenance metadata and return `{ ok: true, saved: "link", archivalState: "queued" }` in `< 50 ms`.
     2. Enqueue a bounded job (`storePath`, `itemID`, `mediaURLs`, `externalReaction`, `pageURL`) in an OS-Cache-backed transfer queue (`~/Library/Caches/.../pending-downloads.json`, protected by `FileLock`).
     3. The desktop application (or a detached short-lived `like-button-host drain-downloads` worker on Linux/Windows) runs `SafeFetch` independent of the browser service worker's lifecycle.
     4. On success, stage the downloaded media in `.incoming/<uuid>/`, copy provenance metadata, place via `ExclusiveRename`, and trash/replace the initial placeholder atomically if unchanged.
   - *Decision rationale:* Keeps extension saves instantaneous and immune to MV3 kills while leaving a valid, usable item on disk even if the download later fails or the machine sleeps.
2. **In-browser rendered-DOM text capture (opt-in for articles and posts):**
   - For `posts-and-cards` and `article` candidates in `captureDetectors.js`, extract bounded clean text/Markdown directly from the live DOM (including YouTube title/channel/description and GitHub repository description/topics) and send it as `text` in `save` / `record-external-reaction`.
   - *Decision rationale:* Captures content behind user logins and client-rendered SPAs with zero extra network roundtrips and zero host SSRF exposure.
3. **Portable embedded provenance fallback:**
   - Continue writing `StoreCodec.Record` to platform extended attributes as the primary fast metadata path.
   - For saved JPEG/PNG/WebP images, write compact JSON provenance (`sourceURL`, `pageURL`, `captureDate`, `externalReaction`) into a standard XMP/EXIF `UserComment` / `tEXt` chunk using `ImageIO` on Darwin (or lightweight chunk framing cross-platform).
   - When `StoreCodec.readRecord(of:)` finds no extended attribute on an image, fall back to reading embedded provenance once on cache miss.
   - *Decision rationale:* Preserves provenance across Dropbox, Google Drive, OneDrive, Git, and external drives without creating sidecar clutter inside Finder folders.

---

## Milestone 4: Safari Web Extension and Thin iOS Share Sheet

### Problem

Universal Like Button is a native macOS application whose browser extension currently targets only Chromium browsers, leaving Safari users and iOS mobile browsing uncaptured despite `LikeButtonCore` being pure cross-platform Swift (`Foundation`).

### Architecture

1. **Bundled Safari Web Extension (`Application/SafariExtension`):**
   - Package the existing `BrowserExtension/` JavaScript files inside a `SafariWebExtension` target embedded in `Universal Like Button.app` via `project.yml`.
   - Implement `SafariWebExtensionHandler` (`NSExtensionRequestHandling`) delegating directly to `BrowserRequestDispatcher.live(...)` with an App Group container (`group.com.memorysynchub.universal-like-button`) sharing `settings.json` and bookmark-scoped store access.
   - *Decision rationale:* Eliminates native-messaging manifest installation completely for Safari users (enabling the extension in Safari Settings connects immediately) while reusing 100% of `captureDetectors.js`, `captureBar.js`, and all six site adapters.
2. **Thin iOS Companion and Share Extension (`iOS/`):**
   - Depend directly on `LikeButtonCore` (already `Foundation`-only; add `.iOS(.v17)` platform declaration to `Package.swift`).
   - Point `ItemStore` at the user's selected iCloud Drive folder (`NSFileCoordinator` path already implemented in `FileCoordination`).
   - The Share Extension accepts URLs, images, videos, files, and selected text from X, Bluesky, Reddit, YouTube, Pinterest, Safari, and Photos, presenting the user's reaction strip (read from `.reaction-order` and `.reaction.json` without faulting item files) and writing directly into the matching reaction folder using `ExclusiveRename` + `StoreCodec` + embedded image provenance.
   - *Decision rationale:* Captures mobile saves into the exact same folder layout with zero cloud backend, zero accounts, and zero new sync protocols.

---

## Milestone 5: Pro Local Multimodal Semantic Index (`ProCapabilities`)

### Architecture

Extend the existing `ProCapabilities` boundary (`EnrichmentReading` + `StoreIndexing`) in `Sources/LikeButtonCore/Pro/ProCapabilities.swift` while keeping the open-source core dependency-free:

1. **Derived index storage:** All derived Pro state (SQLite FTS5 over OCR + link Markdown, compact quantized CoreML embeddings, and 64-bit perceptual image hashes `dHash`) stays strictly under `~/Library/Caches/com.memorysynchub.universal-like-button/enrichment.sqlite`, keyed by `(itemID, FileFingerprint)`.
2. **Hybrid retrieval (`QueryService` + `ModelContextServer`):**
   - Add an optional `SemanticScoring` capability to `ProCapabilities` that accepts a query string and returns `(ItemID, cosineSimilarity)` pairs computed on Apple Neural Engine (thermal/battery-gated background indexing, paused on low-power mode).
   - Fuse exact/BM25 lexical rank and semantic rank using Reciprocal Rank Fusion (RRF):
     $$\text{RRF}(d) = \frac{1}{k + r_{\text{lexical}}(d)} + \frac{1}{k + r_{\text{semantic}}(d)}, \quad k = 60$$
   - Expose perceptual near-duplicate clustering in `Review` mode and a read-only `related` tool in `ModelContextServer` returning top-K visually or conceptually similar items for an `ItemID`.
3. **Evaluation harness:**
   - Gate every ranking and embedding change against an expanded golden retrieval suite in `QueryRelevanceEvalTests.swift` tracking **Top-1 Accuracy**, **MRR@5**, **Recall@5** on visual/conceptual queries, and **P99 query latency** at 50,000 items.

---

## Dependency Order

```mermaid
flowchart LR
    M1["M1: Disposable Catalog + O(1) External Index + Trigram Search (Done)"] --> M2["M2: Multiplexed IPC + MCP Sessions Tool (Done)"]
    M2 --> M3["M3: Detached Async Media Queue + Live-DOM Snapshot + Portable Provenance"]
    M1 --> M4["M4: Bundled Safari Web Extension + Thin iOS Share Sheet"]
    M1 --> M5["M5: Pro Multimodal Embeddings + RRF Hybrid Search + Related MCP Tool"]
    M2 --> M5
```
