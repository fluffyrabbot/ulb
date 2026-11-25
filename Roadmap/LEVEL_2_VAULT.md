# Stage 5A: Level 2 Roadmap — Prosumer Local-First Knowledge & Media Vault

**North Star:** Become the premier local-first, zero-lock-in personal archive and visual reference vault on Apple platforms—competing head-to-head with *MyMind*, *Raindrop Pro*, *Eagle*, and *Readwise* while keeping ordinary files in Finder as the sole source of truth.

**Prerequisites:** Stages 1–3 complete ([SHARED_BACKBONE.md](SHARED_BACKBONE.md)) and Decision Gate favors Level 2 or Hybrid ([DECISION_GATE.md](DECISION_GATE.md)).

---

## Phase L2.1: Complete Desktop Capture & Linkrot Immunity
*Make the Mac experience airtight for people who refuse to lose articles, images, or browser bookmarks.*

### Transport-Agnostic Host & Multi-Browser Extensions
- [ ] Extract transport-agnostic **`BrowserRequestDispatcher`** from `NativeMessagingHost.swift` so Chromium stdio, Firefox stdio, and Safari `.appex` share 100% of request validation, media download, and store-write logic; add additive `capabilities: [String]` negotiation in `HostState`.
- [ ] **Safari Web Extension (macOS):**
  - Package shared `BrowserExtension/` site scripts and reaction bar inside a macOS Safari Web Extension `.appex` (`SFSafariWebExtensionHandler`) using `sendNativeMessage` transport in `hostClient.js`.
  - Solve the **sandboxed `.appex` ↔ unsandboxed Developer ID app** boundary cleanly via an **App Group + XPC/Mach service** bridge so the extension saves into the user's arbitrary Finder store folder without requiring Mac App Store sandboxing of the main app.
  - Add Safari onboarding detection in `Settings → Browser` and verify `applyReactionBar()` / `applyPageCopyScript()` re-sync on popup open & startup.
- [ ] **Firefox WebExtension (macOS / Linux / Windows):**
  - Update `NativeMessagingHost.isHostInvocation(arguments:)` to recognize Firefox's manifest-path / Gecko ID argv format (not only `chrome-extension://`).
  - Add `ManifestFormat` (`.chromium(allowedOrigins:)` vs. `.firefox(allowedExtensions:)`) and per-browser `RootKind` (`.supportDirectory`, `.homeDirectory` for `~/.mozilla/native-messaging-hosts` on Linux, `.roamingAppData` for `%APPDATA%\Mozilla` on Windows) in `BrowserIntegration.swift`.
  - Add a multi-target manifest generator in `Scripts/package-extension.mjs` (stripping `"key"` / `"minimum_chrome_version"`, adding `browser_specific_settings.gecko`, and adding a Firefox MV3 `host_permissions` opt-in flow in `welcome.html`).

### Full-Page Offline Snapshots (Opt-In)
- [ ] Add opt-in **Article / Page Snapshot** capture for saved links (`.webloc` / `.url`), storing a clean readable Markdown copy or self-contained offline HTML snapshot so dead URLs remain readable forever.
- [ ] Render offline snapshots cleanly inside Quick Look and `LikeButtonMacOS` `HistoryReview` (`Command-R`).

### PKM & Power-User Ecosystem
- [ ] Upgrade **Obsidian / Logseq Bridge** from one-shot export to optional live-synced Markdown vault folder (incremental updates driven by path-aware `StoreWatcher`, preserving user edits/notes in frontmatter or body).
- [ ] Ship a lightweight **Raycast Extension** (and/or Alfred workflow) calling `like-button-host` / `QueryService` for instant system-wide search and paste of any saved quote, image, or link.
- [ ] Add a clean **History Inspector popover/drawer** surfacing provenance (`pageURL`, `sourceURL`, capture app, OCR text) and quick copy actions (`Copy Path`, `Copy Markdown`, `Copy Text & Source`).

---

## Phase L2.2: Distribution Expansion (External Gates)
*Expand beyond direct-download developers into mainstream indie Mac prosumers.*

- [ ] **Setapp Integration & Submission:** Swap only the `LicenseProviding` implementation in `Application/main.swift` (behind the `ProCapabilities` seam) for Setapp's licensing framework and submit for curation. *(External gate: Setapp review & onboarding.)*
- [ ] **Mac App Store evaluation (optional):** Decide whether to stay direct + Setapp (recommended while `nativeMessaging` + arbitrary Finder folder access are core) or ship a companion Safari-only MAS shell.
- [ ] Refresh `docs/index.html` with dedicated **Vault / PKM / Designer** workflow showcases (visual grid, Quick Look, `Command-R` Review triage, Obsidian sync, zero-subscription comparison).

---

## Phase L2.3: Solving the Mobile Gap (iOS / iPadOS Companion)
*Close the biggest objection to "Remember everything you care to remember" without ever building a custom cloud database.*

### Cross-Platform Core & Sync Foundation
- [ ] Add `.iOS(.v17)` platform support to `LikeButtonCore` in `Package.swift` (already ~95% iOS-ready via `#if canImport(Darwin)`).
- [ ] Coordinate iCloud Drive writes using `NSFileCoordinator` when `rootDirectory` is inside a ubiquitous container; harden conflict resolution for `.reaction-order`, `.reaction-groups`, and concurrent offline external-folder creation (never stripping `externalIdentifier` on duplicate folder names).
- [ ] Verify provenance round-tripping across macOS ↔ iOS via FileProvider `#S` xattr sync flags + format-native embedded fallbacks (PNG `iTXt`, JPEG/WebP XMP, `.webloc` plist keys).

### Native iOS / iPadOS App (SwiftUI)
- [ ] **iOS Share Sheet Extension:** Share any link, image, video, text selection, or social post (X, Reddit, YouTube, Bluesky, Pinterest, Safari) directly into a chosen reaction folder in iCloud Drive, preserving source URL and timestamp.
- [ ] **Mobile History & Search Viewer:** Browse reactions, kinds, sources, and sessions over the shared iCloud Drive folder with fast offline search over local `EnrichmentStore` / Vision OCR.
- [ ] **Mobile Triage Mode:** Swipe/tap equivalent of macOS `Command-R` `HistoryReview` for filing inbox items into reactions on the go.
- [ ] Distribute via TestFlight beta → iOS App Store release. *(External gate: Apple App Store review.)*

---

## Phase L2.4: Visual Intelligence & Vault Hygiene
*Match and beat cloud visual-bookmarking tools using strictly on-device Apple Silicon capabilities.*

- [ ] **On-Device Visual & Semantic Search:** Index saved images using Apple Vision feature prints / local CoreML CLIP embeddings inside `content_enrichments` so users can search by visual concept (*"minimalist poster"*, *"green chair"*, *"architecture diagram"*) without manual tagging.
- [ ] **Smart Saved Searches & Dynamic Collections:** Saved `ItemQuery` views in the History sidebar (e.g., *"Unread links from this week"*, *"Screenshots with code"*, *"High-res images from Pinterest + X"*) without moving files on disk.
- [ ] **Duplicate Detection & Media Hygiene:** Content-hash and perceptual-hash deduplication for images/videos, broken-link checker for `.webloc`/`.url` items, and storage-usage breakdown by site/reaction.
- [ ] **Finder Tags Interop:** Two-way sync between macOS Finder Tags and `QueryService` filters so organizational metadata stays 100% OS-native.

---

## Phase L2.5: `v2.0` Pricing & Business Model Graduation
- [ ] Graduate from `v1.x` one-time (`$19–$25`) to **`v2.0` Pro Vault**: **`$39–$59` with 1 year of updates included + perpetual fallback** (optional `$25–$29/yr` renewal for ongoing site-adapter updates and new features).
- [ ] Honor all `v1.x` buyers with permanent `v1.x` access plus a generous loyalty upgrade discount to `v2.0`.
- [ ] Keep **Setapp** running in parallel as a recurring passive distribution channel.
