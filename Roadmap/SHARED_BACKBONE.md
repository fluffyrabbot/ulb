# Shared Backbone: Stages 1–3 (Robust to Both Level 2 & Level 3)

Everything in Stages 1 and 2 is **100% shared infrastructure** required by both Level 2 (Vault) and Level 3 (AI Context). Stage 3 runs two lightweight, parallel probes to generate real market signal before committing to either heavy Stage 5 track.

---

## Stage 1: Common Launch Gate
*Goal: Ship a signed, notarized, trustworthy `v1.0` with clean pricing, high-trust onboarding, zero silent capture failures, and deliberate dual-angle signal collection.*

### 1.1 Release, Capture Hardening & Distribution Plumbing (from `RELEASE.md`)
- [ ] Provision `Developer ID Application` certificate and generate Sparkle EdDSA keypair. *(External gate: Apple Developer verification.)*
- [ ] Upload Chrome Web Store draft zip via `npm run package-extension`, capture permanent 32-character `storeExtensionIdentifier`, and wire it into `BrowserIntegration.swift` (and update `LikeButtonHostCommand/main.swift` so it no longer hardcodes "Load unpacked" once published; add Arc/Vivaldi/Opera to `macOSBrowsers`). *(External gate: CWS review.)*
- [ ] **Live-verify & harden `BrowserExtension/redditReactions.js`** (written unseen): verify `www.reddit.com` (`shreddit-post`) and `old.reddit.com` live; explicitly decide whether to add modern `www.reddit.com` Save detection or document `reddit-save` as `old.reddit.com` + Stage 2.2 Scroll Rescue.
- [ ] **Fix low-cost cross-browser & locale landmines now:**
  - Fix `isShowingRetryItem()` callback/`lastError` Promise bug in `BrowserExtension/background.js`.
  - Feature-detect `element.checkVisibility` in `BrowserExtension/mediaBar.js` (prevents `TypeError` on macOS 14.0–14.3 / Safari 17.0) and guard `api.management?.getSelf` / `api.runtime.getContexts`.
  - Fix English-only quoted-post image filter (`[aria-label^='Post by ']`) in `BrowserExtension/blueskyReactions.js`.
  - Add an opt-in **"Test this page / Copy selector diagnostic"** helper in `popup.html` (zero user content) so DOM breakage reports are immediately actionable.
- [ ] Build, inside-out sign, notarize, staple, and host `.dmg` + Ed25519-signed `appcast.xml` via `Scripts/package-macos.mjs` and `Scripts/generate-appcast.mjs`.
- [ ] Populate `diskImageAddress`, `extensionAddress`, and `sourceAddress` in `docs/release.js` and pass `PageTests`, `BrowserExtensionTests`, and `swift test`.
- [ ] Clean-account macOS smoke test: zero TCC prompt in `~/Universal Like Button`, store relocation, Sparkle update check, and browser native-messaging handshake.
- [ ] Publish Homebrew Cask formula.

### 1.2 Licensing, Pricing & First-Launch Experience
- [ ] Set up Merchant of Record (Polar or Paddle) with stateless Cloudflare Worker signing Ed25519 `ULB1-...` offline license keys verified via `CryptoKit` (zero phone-home from `LikeButtonMacOS`). *(External gate: MoR approval.)*
- [ ] **Avoid `$5` PWYW anchoring:** Launch `v1.x` Pro at **`$19` one-time (`$12` launch-week)** or **`$25` regular (`$15` launch)**, explicitly scoped to `v1.x` updates (preserving `v2.0` pricing runway for L2 annual-updates or L3 Pro Context).
- [ ] Add a single optional post-checkout survey question on the receipt/thank-you page (zero app telemetry):
  - *"What are you mainly using Universal Like Button for?"* (`Local archive / Finder vault` · `AI / MCP personal memory` · `Backfilling X / GitHub / Reddit / Bluesky likes` · `Floating drag-and-drop button` · `Other`).
- [ ] **Fix first-launch priority inversion in `LikeButtonMacOS`:**
  - Stop forcing `ReactionPickerWindow` in front of `GettingStartedWindow` on first launch; make reaction-set picking an opt-in step inside Getting Started / Settings.
  - Persist `isButtonVisible` in `Preferences` so passive-archiver and MCP-first users aren't forced to see the floating pill on every launch.
  - Keep Pro licensing strictly calm: one understated `License` row in `Settings → General → Application` beside Sparkle Updates (no dedicated "Pro" tab).
- [ ] Enforce the `MIT` (`LICENSE-MIT`) + `GPL-3.0-only` (root `LICENSE`) split + Trademark notice in `README.md`.

### 1.3 Dual-Angle Landing Page & Launch Assets (Respecting `PageTests/release.test.js`)
- [ ] Tighten hero copy in `docs/index.html` to lead with the dual hook + explicit desktop-browser scope: *"Remember everything you care to remember — local copies of what you like across X, Bluesky, Reddit, YouTube, GitHub & Pinterest as ordinary files in Finder, searchable by you and your AI."*
- [ ] Add a compact **`#ai` / MCP section** to `docs/index.html` showcasing the already-shipped local read-only `serve-mcp` server in the same anti-hype privacy voice as `#privacy` (updating `docs/tablerIconPaths.js` to keep exact 1:1 icon parity with `PageTests/release.test.js`).
- [ ] Add a **"Share this button"** (`#set=`) link/preview button to `#reactions` (`docs/ui/reactionEditor.js`) to activate a zero-backend viral loop using the existing `#shared-set` renderer.
- [ ] Replace misleading `"Safari"` source labels in `docs/ui/demonstrationExamples.js` (keeping seed item counts/titles compatible with `PageTests/page.test.js`) so visitors aren't confused about Chromium vs. Safari extension support.
- [ ] Record and **self-host inside `docs/`** (zero external URLs per `PageTests/release.test.js`) the 35-second silent, captioned demo `<video>` covering **both** hooks:
  - Drag/drop + passive X/GitHub/Reddit capture → real files in Finder + Quick Look + `Command-R` Review (L2 hook).
  - Claude Desktop / Cursor answering a real question from liked posts & screenshots via `serve-mcp` (L3 hook).
- [ ] Execute organic launch sequence: Show HN, `r/macapps`, `r/DataHoarder`, Obsidian/PKM forums, Claude/Cursor/MCP communities, X/Bluesky video thread, and indie Mac press notes.

---

## Stage 2: Shared Keystone — 2-Tier `EnrichmentStore`, Unified `QueryService` & Archive Import
*Goal: Eliminate the 10k-item scale cliff and ship the core paid Pro wedge that makes the product indispensable to both human archivists (L2) and AI agent users (L3).*

### 2.1 Scale-Safe `EnrichmentStore`, `QueryService` & Composition Root
- [ ] Wire `ProCapabilities` injection in `Application.swift` **above** `HeadlessCommand.isRequested` so both `ApplicationParts` (GUI) and `serve-mcp` share identical capabilities and read-only `EnrichmentStore` access.
- [ ] Move `.store.lock` (`StoreLock.swift`) out of `rootDirectory` into local app/runtime state keyed by store path hash.
- [ ] Build 2-tier **`EnrichmentStore`** (`catalog_items` stat-validated read-through cache with `ctime_ns` + `content_enrichments` content-addressed cache + FTS5) in `Application Support/<storeRootHash>/enrichment.sqlite` using system `SQLite3` in WAL mode (`SQLITE_OPEN_READWRITE` + `PRAGMA query_only = ON` for `serve-mcp` readers).
- [ ] Make `StoreWatcher` emit changed `eventPaths` (with batch/pause mode during bulk import) and eliminate synchronous `@MainActor` `History.reload()` after `move`/`trash`/`restore`/`make` so `HistoryReview` stays instant at 10k+ items; stop calling `ReactionArtwork.invalidatePictures()` on item-only updates.
- [ ] Implement background `EnrichmentPipeline` (QoS `.utility`, low-power aware, resumable) with **On-Device Apple Vision OCR** (`VNRecognizeTextRequest`) for saved images, screenshots, diagrams, and PDFs.
- [ ] Promote unified **`QueryService`** + evolved `ItemQuery` + `SessionClustering` into `LikeButtonCore`; retire duplicated search/folding/`fullText` logic in `HistoryQuery.swift` and `ItemDescription.swift`.
- [ ] Wire `LikeButtonMacOS` History (`⌘F`, debounced async off-main) to `QueryService`, showing calm indexing status and *"Also found in N images (Pro OCR)"* in `HistoryGridBar` (and `HistoryList` footer when active).
- [ ] Fix `ModelContextServer` fundamentals:
  - Resolve `StoreLocationSetting` dynamically per request (`resolveStore` closure matching `NativeMessagingHost`) instead of freezing at startup.
  - Move stdio `readLine()` off Swift Concurrency's cooperative pool.
  - Eliminate **2× JSON payload bloat** in `Self.success(_:)` (compact text summary + `structuredContent`, default `limit` ~20–25, match-centered snippets with `matchedIn`, `includeImage: Bool` + explicit omission reason for >3 MB/HEIC images, cursor pagination, and `ReactionGroup` filtering).
- [ ] Add automated tests verifying: cache deletion & full rebuild parity, WAL concurrent reader/writer safety, zero files written into the store folder, and 10k-item query latency.

### 2.2 Personal Archive Import & "Archive as I Scroll" Rescue Mode
- [ ] Add `Provenance.Method.archiveImport` (so backfills don't distort `HistoryGrouping.sessions` or `ReactionRates`) and fix `UniqueNameAllocator`'s 1,000-attempt cap for undated imports (support stable stem/ID disambiguators).
- [ ] Fix `ExternalReactionLedger.record()` multi-copy partial-failure bug (stage/track per-copy completeness) and add `ImportDeduplicator` backed by `catalog_items` checking `(ExternalReaction, Subject.key)` **across all folders** (including items moved to user button folders), canonicalized general URLs (stripping `utm_*`/`fbclid`), and Bluesky DID+handle normalization.
- [ ] Implement `ArchiveImportCoordinator` with dry-run preview, resumable checkpoints, `StoreWatcher` batch coalescing, honest *"Imported N of M"* summary, and free **50-item test import** straight into Finder; surface in a new **`Settings → Archive`** pane (alongside OCR index status & `"Rebuild Index"`).
- [ ] **GitHub Stars importer** (API / PAT or public username).
- [ ] **Bluesky Likes & Saved Posts importer** (ATProto, storing both DID and handle).
- [ ] **Browser Bookmarks HTML importer** (Chrome, Safari, Firefox standard export).
- [ ] **Offline X `like.js` archive importer** (instant local text/link import + optional throttled media recovery).
- [ ] **User-Scrolled "Archive as I Scroll" Rescue Mode:**
  - Refactor `BrowserExtension/*Reactions.js` to expose post-rooted `extractPost(postElement)` + `isGivenIn(postElement, gesture)` helpers.
  - Add `list-external-keys` host action + optional `postedAt` timestamp support (`<time datetime>`) + silent rescue flag (suppressing toolbar badge spam) and add `record-external-reaction` to `IDEMPOTENT_ACTIONS` in `hostClient.js`.
  - Build dedicated `rescueMode.js` state machine (strictly separate from `seenCount.js`'s privacy contract) with Shadow-DOM pause/progress HUD and a rate-limited concurrency/backoff queue for `cdn.syndication.twimg.com` (with graceful text+poster fallback for protected/age-gated posts).

---

## Stage 3: Parallel Dual-Signal Probes
*Goal: Ship two lean, high-leverage probes simultaneously to measure real market pull toward Level 2 vs. Level 3 before committing to heavy investments (iOS app vs. local multimodal ML pipelines).*

### 3A. Level 3 Probe — Frictionless AI / MCP Experience
- [ ] Add a calm **`Settings → AI & MCP`** pane (mirroring `BrowserSettingsView`'s status grammar):
  - Live `serve-mcp` health status + indexed item/OCR counts.
  - **One-click auto-configuration** for Claude Desktop, Cursor, and Claude Code (plus copyable stdio JSON disclosure).
- [ ] Add high-utility MCP tools & prompts over `QueryService` + `SessionClustering` + `ReactionRateFile`:
  - `search_items` (OCR + text + metadata + reaction/group/site/app/date filters + match-centered snippets).
  - `get_recent_activity` (30-minute session clusters + day/week/site digests + `ReactionRates` selectivity metrics).
  - Curated MCP prompts (`prompts/list`, `prompts/get`: *"Summarize what I liked this week"*, *"Find saved references related to [topic]"*).
- [ ] Add quiet **`Connect to AI…`** and **`Import Past Likes…`** buttons to Step 5 of `GettingStartedWindow.swift`.
- [ ] Publish a focused demo + setup guide for Claude Desktop, Cursor, and Claude Code communities.

### 3B. Level 2 Probe — PKM / Obsidian & Sync Readiness
- [ ] Ship **Obsidian / Markdown Export** in `Settings → Archive` (plus `"Copy Markdown"` / `"Copy Text & Source"` context actions in `HistoryView`): export any reaction, group, or date range into clean Markdown notes with YAML frontmatter and links to the original local media.
- [ ] Harden `ItemStore` for **iCloud Drive / Dropbox / Syncthing**:
  - Detect `.icloud` placeholders & macOS 14+ `SF_DATALESS` files (`Item.CloudState`), prevent download storms during scans, and protect evicted `.reaction.json` from being overwritten.
  - Verify FileProvider `#S` xattr sync behavior across two Macs and implement format-native provenance fallback where xattrs are stripped.
  - Normalize `ItemID` via `PortableFileName.composed(...)` across NFD/NFC boundaries.
- [ ] Add a clean, zero-hype **"Vote / Notify for Safari Extension & iOS Share Sheet"** link on the landing page / About footer to measure concrete mobile + Safari demand.
- [ ] Share the Obsidian + Finder-vault + `HistoryReview` workflow in `r/macapps`, Obsidian forums, and PKM communities.

---

## Exit Criteria to Enter Stage 4 (Decision Gate)
- [ ] Public `v1.0` shipped (notarized DMG + CWS live + Homebrew Cask live).
- [ ] Stage 2 (2-tier `EnrichmentStore` + Vision OCR + unified `QueryService` + Archive Import / Scroll Rescue) shipped and live in Pro.
- [ ] Both Stage 3 probes (One-Click MCP + Obsidian/iCloud hardening) shipped and exposed to their respective communities.
- [ ] Sufficient real-world post-launch signal collected across checkout surveys, GitHub issues/discussions, and direct user emails to evaluate [DECISION_GATE.md](DECISION_GATE.md).
