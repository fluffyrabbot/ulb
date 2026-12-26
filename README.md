# Universal Like Button

<p align="left">
  <img src="docs/icon.png" alt="Universal Like Button icon" width="72" height="72">
</p>

Drag a photo, link, file or passage onto a floating button on your Mac. Choose a reaction and find the result in its own Finder folder. Search your saves in History or open them in any app.

**[Download free for Mac](https://github.com/fluffyrabbot/ulb/releases/download/v0.6.0/UniversalLikeButton-0.6.0.dmg)** · [Try the interactive demo](https://memorysynchub.com/universal-like-button/) · [Watch the walkthrough](docs/demo.mp4)

The signed and notarized 0.6.0 release requires **Apple silicon and macOS 14 or later**. Open the disk image, drag Universal Like Button to Applications and launch it. No account or license is needed. Or install on macOS via Homebrew:

```bash
brew install --cask fluffyrabbot/tap/universal-like-button
```

To save from Safari, enable Universal Like Button in Safari → Settings → Extensions and allow the sites you choose. The Chrome Web Store listing is currently unavailable.

The official download is one unified binary: all free features work without a key, and an optional **$19 one-time** offline key unlocks the 11 Pro tools (see [Privacy and Permission Model](#privacy-and-permission-model)). This repository builds the open-source edition with no license UI or proprietary modules. See [release notes and checksums](https://github.com/fluffyrabbot/ulb/releases/tag/v0.6.0) for the packaged version. The rest of this README describes the current source tree.

For a first save, drop a file onto a reaction on the floating button. With the button hidden, copy some text and choose **Save Clipboard As** and a reaction from the menu bar. Use **Show History** to open the saved item or **Show in Finder** to browse its folder.

Open **Getting Started…** from the menu bar or Settings → General. Choosing a card applies its settings immediately, including site recording. Reopening the window keeps your current choices. The last applied setup remains marked after you edit reactions. In General, **Reveal App in Finder** shows the copy you launched and **Show in Finder** opens the archive. This helps when a development build and the installed app share preferences and saved files.

The desktop button and History window target macOS 14+. The storage engine (`LikeButtonCore`) and native messaging / MCP host (`like-button-host`) also build and run natively on Linux and Windows, saving into the same portable folder layout. See [ARCHITECTURE.md](ARCHITECTURE.md) for module boundaries, storage codecs, and security invariants, [SCALING_AND_EXPANSION_ARCHITECTURE.md](SCALING_AND_EXPANSION_ARCHITECTURE.md) for scale caching, multiplexed IPC, and Safari/iOS/multimodal expansion, [RELEASE.md](RELEASE.md) for code signing, packaging, and Chrome Web Store release verification, and [SECURITY.md](SECURITY.md) for the threat model and vulnerability reporting.

## Capabilities

- **Desktop drag-and-drop and clipboard capture:** Drop content onto up to nine reactions on the floating button (horizontal row or vertical column), press `⌃⌥⌘L` to save the clipboard under the first reaction, or use **Save Clipboard As** from the menu bar item.
- **Folder-first storage:** Each reaction is a plain folder (`❤️ Love/<timestamp> <title>.<ext>`), links are `.webloc` on macOS (`.url` on Linux and Windows), text captures are `.txt` (with `.md`/`.markdown` offline snapshots also read as full-text items), and saved PNG/JPEG images also carry lossless embedded provenance chunks (`iTXt`/`COM`) so origin metadata survives cloud drives that strip extended attributes. Content-identical copies across reaction folders can share disk blocks transparently via copy-on-write cloning (`clonefile` on APFS, `FICLONE` on Linux) while remaining independent files (`share-storage`). Creating, renaming, or moving files and folders in Finder updates History automatically.
- **Search, grouping, subject stacking, Inspector, and keyboard Review:** Browse items in a responsive thumbnail grid or sortable list; switch active searches between **Newest First** and **Best Matches** with match-field badges and centered excerpts across Grid and List (lexical metadata/body matches in open-source Core; adding Vision OCR, opt-in linked-page text, semantic matches, and pinned Saved Smart Searches in Pro); press `⌘I` for the trailing Item Inspector (full provenance and `ProductSnapshot` details in Core; adding selectable OCR/link text, clickable Related Items, and one-click durable `.md` Offline Link Snapshots in Pro); multiple files saved for the same post, identical content, or a link plus its offline `.md` snapshot stack into a single cell; group by sitting (30-minute session), day, week, month, site, or source application; press `Space` for Quick Look; or press `⌘R` for full-size Review triage (adding an offline Markdown reader for extracted link text and saved `.md` snapshots plus a side-by-side Near-Duplicate Resolver with safe reaction/site-record defaults, undoable cleanup, and cluster-scoped APFS block sharing in Pro; `↑`/`↓` to step through files in a stack, `1`–`9` to move or copy into a reaction, `Delete` to move to Trash, and `⌘Z` to undo moves and restore from Trash).
- **Seven-site reaction archival:** Records reactions given with each site's own controls into dedicated external-reaction folders under *Given Elsewhere*, archiving media copies where available so deleted posts or closed accounts do not lose your copy:

  | Site | Recorded gestures | Folder | Stored representation |
  | --- | --- | --- | --- |
  | X | Like (heart or `L`), Bookmark (`B`) | `🤍 Liked on X`, `📑 Bookmarked on X` | Full-size images, best MP4 within 250 MB, or post `.txt` |
  | Bluesky | Like, Save (53 locales) | `🩵 Liked on Bluesky`, `🦋 Saved on Bluesky` | Full-size images or post `.txt` |
  | Reddit | Post upvote, post save | `⬆️ Upvoted on Reddit`, `📥 Saved on Reddit` | Post image, post `.txt`, or link |
  | Pinterest | Quick Save (English UI) | `📍 Saved on Pinterest` | Pin image (or link fallback) |
  | YouTube | Video or Short like | `▶️ Liked on YouTube` | Link with video title and URL |
  | GitHub | Repository star | `🌟 Starred on GitHub` | Link with repository title and description |
  | Discord Web | Opt-in trigger emoji (`🔖` by default) | `📎 Saved on Discord` | Message transcript, local attachment copies, or canonical message link |

  Discord Web records only the configured trigger emoji. Direct Messages are excluded from reaction recording unless **Include Discord direct messages** is enabled.

  Un-reacting on a site moves its record to the Trash while leaving any copy you filed under your own button reactions untouched. Dragging one external reaction onto another in the sidebar groups them visually without merging folders on disk.
- **Starting setups and shareable reaction sets:** Choose from seven non-destructive `ArchiveProfile` presets in Getting Started (`universal-like-button://profile/<id>`) or build a custom button from the 142-entry `ReactionRegistry` (`#set=<code>` / `universal-like-button://set/<code>`). Deep links only preview choices and never mutate your store until confirmed.
- **Import & Export** Settings → Import & Export imports browser bookmarks HTML, X `like.js`, GitHub Stars JSON, Bluesky Likes JSON, and Discord Channel Exports with dry-run previews and single-pass URL/subject deduplication, and hosts optional Pro Markdown/Obsidian export and Account Backfill (one-click GitHub Stars / Bluesky Likes sync and browser Scroll Rescue) tabs (with on-device OCR and opt-in link/README indexing under Settings → Search & Indexing).
- **Local AI and CLI access:** Export your history as JSON Lines (`export`), inspect three-class storage custody and per-site preservation contracts (`status`, `inspect`, with `--json`), search saved items (`search`), or expose read-only tools over stdio Model Context Protocol (`serve-mcp`) for Claude Desktop, Claude Code, Cursor, or local scripts.
- **Transparency, Incomplete Saves, and Capture Activity:** Settings → Site Recording displays each site's preservation tier (`Local Media + Text`, `Local Images + Text`, `Local Image`, or `Link Only`) and destination folder; Settings → General includes a **Storage & Custody…** sheet separating canonical archive folders and durable retry queues from local configuration and rebuildable caches (with a safe **Rebuild Catalog Cache** button); History surfaces an **Incomplete Saves** section whenever captures have missing, expired, or retrying media; and the menu bar's **Capture Activity…** window shows active retries and privacy-projected device-local capture receipts.

## Privacy and Permission Model

- **Local files only (with optional explicit Discord webhooks, opt-in Pro indexing/LLM, and manual checks):** Items live in `~/Universal Like Button` (or your chosen folder). Shared host settings live in `settings.json`, unresolved background media retries in `pending-media.json` (kept under Application Support outside OS Caches so cache rebuilds never drop pending downloads), cross-process reaction ordering generations in `reaction-generations.json`, privacy-projected device-local capture receipts in `capture-receipts.json` (opaque UUIDs, counts, byte sizes, and fixed outcome/error codes—never filenames, clipboard prose, or signed Discord tokens), per-browser connection timestamps in `browser-contacts.json`, optional daily rate tallies in `reaction-rates.json`, and the calendar days on which each site's reaction buttons were or were not found (never page addresses) in `site-checks.json`. When an offline Pro key is active inside the unified official Mac binary, the rebuildable search index lives in your Mac's Caches folder (`~/Library/Caches/...`), strictly outside your store folder, and optional Scoped MCP policy/token hashes, local append-only MCP read audit logs, manual price history, and filing rules/undo journals stay under Application Support (`0o600`, strictly on disk and never transmitted). Optional Discord channel/thread webhook URLs (`com.memorysynchub.universal-like-button.discord-webhooks`) and optional Pro Backlog Rescue API tokens (`com.memorysynchub.universal-like-button.backlog-token`, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) are stored exclusively in the macOS login keychain—never in store folders, `settings.json`, `export`, or `serve-mcp`. Outbound Discord uploads strip embedded ULB PNG/JPEG provenance chunks and send directly to `discord.com` only on an explicit previewed Send (`⇧⌘D`) or drop onto a badged bound reaction. The optional warm Streamable HTTP MCP server is off by default, binds strictly to `127.0.0.1`, enforces `Origin`/`Host` DNS-rebinding rejection, and requires a minted bearer token; Ask Your Archive (`⌘K`) restricts Ollama/LM Studio endpoints to loopback (`127.0.0.1` / `localhost`) unless you explicitly opt in to a remote LLM host. Optional $19 Pro checkout uses Polar with email key fulfillment from `licenses@memorysynchub.com`; activation verifies Ed25519 keys 100% offline with zero license-server calls. No analytics or telemetry exist; other network access occurs only when downloading media you saved or reacted to, when you explicitly opt in to link/README indexing (off by default) or trigger manual Pro Account Backfill, manual **Refresh Prices Now**, manual **Audit Links Now**, or explicit **Wayback** lookup (all over SSRF/DNS-pinned `SafeFetch`, with zero background polling), or for Sparkle appcast checks in signed release builds (toggleable in Settings → General).
- **Browser registration** is separate from extension activity. Use **Register** in Getting Started or Settings → Browser for the listed Chromium browsers. After moving the app, launch can repair an obsolete path. If another copy is still present, check its path before selecting **Use This Copy**. **Unregister** in Browser settings removes this copy’s registrations.
- **macOS permissions:** Saving needs none: no Accessibility, no Screen Recording. **Start at login** (Getting Started and Settings → General, off until turned on) registers the application as a login item; where macOS holds it for approval, a guide beside System Settings ([PermissionGuide](https://github.com/fluffyrabbot/permissionguide)) says which switch to turn on under Login Items. The Pro build asks for Speech Recognition only from Getting Started, while its license unlocks transcription, and transcribes saved clips on this Mac alone (`requiresOnDeviceRecognition`); after a refusal the same guide leads to Privacy & Security → Speech Recognition.
- **Scoped extension access:** Static content scripts run only on X, YouTube, Reddit, GitHub, Bluesky, Pinterest, and Discord (`https://discord.com/*`), providing external-reaction recording and the unified right-click pointer capture bar (including Discord message transcripts, local downloads of expiring CDN attachments, and canonical message permalinks). On Discord, a reaction is recorded only when you click the trigger emoji (`🔖` by default, chosen in Settings → Site Recording), which adds a visible reaction on Discord; it is off after upgrading from a version without Discord, and Direct Messages are excluded from reaction recording and clipboard-origin attribution unless **Include Discord direct messages** is on. The manifest declares `"incognito": "not_allowed"` so the extension never runs in Incognito/private windows. Enabling the pointer capture bar across **All sites** uses `optional_host_permissions` (`http://*/*`, `https://*/*`), requested only when you opt in on the welcome page or popup; switching away from **All sites** in the popup revokes that host permission via `chrome.permissions.remove`. Interactive canvas/editor hosts (such as Figma, Google Docs, and Miro) are excluded by default and can be toggled per host from the bar or popup. Without all-sites access, right-click context menus and the on-demand keyboard capture shortcut (`⌃⇧L` on macOS, `Alt+Shift+S` elsewhere) still work everywhere via `contextMenus` and `activeTab`.
- **Minimal background alarms:** Released store builds run no periodic polling while connected. Unpacked (`development`) extension installs check `manifest.json` every 30 seconds for live reload; disconnected hosts retry every 30 seconds until reconnected; reactions saved while the app could not be reached stay in `storage.local` (up to 500 for up to a week, excluding signed Discord attachment addresses) and retry once a minute via `alarms` until recorded; and `nativeMessaging` talks directly to the local app or `like-button-host` with no remote backend. **Note where copies come from** (off by default) checks `NSPasteboard.changeCount` only when application focus changes or a clipboard save occurs, never reading clipboard contents until you save. **Count posts seen** (off by default) deduplicates daily impressions in volatile `storage.session` using 64-bit FNV-1a digests (capped at 10,000 keys/day) rather than storing post URLs, flushing only aggregate daily counts to `reaction-rates.json`. **Site checks** run only on a site where a reaction is recorded, 3, 10, and 30 seconds after a page opens and on the post the pointer rests on, looking for posts and for a reaction button the extension can read; the application receives only the site and what was found, at most once a day for each finding, and `site-checks.json` keeps calendar days, never addresses. After three such days without a working button, the popup and Settings → Site Recording say the site may have changed.

## Build, Verify, and Package

### macOS

Generate `UniversalLikeButton.xcodeproj` from `project.yml` with XcodeGen and build signed with your `Apple Development` (or `APPLE_SIGNING_IDENTITY`) certificate so macOS folder permissions persist across rebuilds. Contributors without an Apple certificate can pass `APPLE_SIGNING_IDENTITY=-` for an ad-hoc local build (folder permissions will re-prompt across rebuilds):

```bash
xcodegen generate
xcodebuild -project UniversalLikeButton.xcodeproj -scheme UniversalLikeButton \
  -derivedDataPath build -quiet \
  APPLE_SIGNING_IDENTITY="$(node Scripts/signing-identity.mjs)" build
open "build/Build/Products/Debug/Universal Like Button.app"
```

Install root Node dependencies once (shared by `BrowserExtensionTests` and `PageTests`), then run individual suites or the full verification gate (`swift test`, signed `xcodebuild` into `.build/xcode`, Chromium extension integration tests, and 320px + desktop Playwright journeys across Chromium and WebKit):

```bash
npm ci
swift test
npm --workspace=BrowserExtensionTests test
npm --workspace=PageTests test
sh Scripts/verify-macos.sh
```

Developer maintenance commands:

```bash
# Bump BrowserExtension/manifest.json and BrowserExtensionTests/extension-version.json after extension edits:
node BrowserExtensionTests/recordExtensionVersion.js

# Regenerate docs/{tablerIconPaths,reactionRegistry,archiveProfiles}.js and BrowserExtension/requestDefinition.js:
swift run like-button-script-generator

# Build Chrome Web Store zip (strips development "key" and validates entries):
node Scripts/package-extension.mjs

# Build signed macOS .dmg (add --release for Developer ID + notarization + Sparkle appcast):
node Scripts/package-macos.mjs
```

Environment and launch overrides for isolated runs:
- `-StoreDirectory <path>` or `LIKE_BUTTON_STORE_DIRECTORY=<path>`: override the store directory for a single process run without mutating `settings.json`.
- `LIKE_BUTTON_SETTINGS_FILE=<path>`: point the app or host at an isolated settings file.
- `LIKE_BUTTON_HOST_EXECUTABLE=<path>` and `LIKE_BUTTON_EVERY_TEST_REQUIRED=1`: target a specific host binary and fail hard if Playwright browsers or the host binary are missing.

### On Linux and Windows

On Linux, install from a release archive (requires no Swift runtime) or build `like-button-host` from source:

```sh
mkdir -p "$HOME/.local/lib"
tar -xzf universal-like-button-<version>-linux-x86_64.tar.gz -C "$HOME/.local/lib"
"$HOME/.local/lib/universal-like-button/like-button-host" install
```

Then open `chrome://extensions`, enable **Developer mode**, click **Load unpacked**, and select `~/.local/lib/universal-like-button/BrowserExtension`. Run `like-button-host uninstall` to remove all native messaging manifests (and current-user registry keys on Windows).

To build from source on Linux or Windows (omit `--static-swift-stdlib` on Windows, where FoundationNetworking links dynamically against the toolchain runtime, and keep the generated `UniversalLikeButton_LikeButtonCore` resource bundle beside the executable):

```bash
swift build -c release --product like-button-host --static-swift-stdlib
"$(swift build -c release --show-bin-path)/like-button-host" install
```

Linux release packaging requires Node.js alongside Swift and uses the same extension runtime file selection as the Chrome Web Store package.

Cross-platform verification scripts:

```bash
sh Scripts/verify-linux.sh
powershell -ExecutionPolicy Bypass -File Scripts\verify-windows.ps1
```

## CLI Export and Model Context Protocol (`serve-mcp`)

On macOS, invoke the app binary (`"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button"`); on Linux and Windows, invoke `like-button-host`. Pass `--store <folder>` to read a specific folder instead of the configured store.

```bash
# Stream all items newest-first as JSON Lines (id, file, reaction, kind, provenance, URLs, text, fileSize):
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" export > items.jsonl

# Inspect store health, reaction counts (flagging unreadable folders), three-class storage custody, and site contracts:
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" status
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" inspect --json

# Search saved items (lexical + OCR/link text when indexed; in Pro add --semantic, --color/--scene/--aspect/--min-width/--min-height, or --entity-kind/--entity; --jsonl default or --markdown):
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" search "shader" --reaction Love --limit 20 --markdown

# Commands the unified official build adds when a Pro key is active (not present in a build of this repository): related items, indexed OCR text, audio/video/YouTube transcripts, structured entities, archive health, digests & dry-run filing rules, incremental Obsidian/Markdown vault export:
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" related "<item-id-or-uuid>" --limit 10
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" ocr "<item-id-or-uuid>"
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" transcript "<item-id-or-uuid>" --timestamps
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" entities "<item-id-or-uuid>"
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" health
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" digest --period weekly
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" rules --json
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" export-markdown ~/ObsidianVault --clone-media --reaction-subfolders

# Drain any deferred background media upgrades (runs automatically in the macOS app):
like-button-host drain-media

# Share disk blocks across content-identical copies on APFS / Btrfs / XFS (keeps separate files):
"/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" share-storage

# Register the read-only local MCP server with Claude Code (free baseline; add --pack <name> or --http [--port <port>] in Pro):
claude mcp add universal-like-button -- \
  "/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" serve-mcp
```

`serve-mcp` exposes five read-only tools, four `ulb://` resources, and three curated synthesis prompts over stdio JSON-RPC 2.0 (or, with Pro, an opt-in `127.0.0.1` Streamable HTTP endpoint via `--http [--port <port>]` protected by `Origin`/`Host` validation and `0o600` per-client bearer tokens, and deny-by-default `--pack <name>` allowlists with best-effort secret/PII redaction and a local append-only audit log) and marks saved web content as untrusted data.

- **Tools:** `reactions`, `sessions`, `items`, `item`, `related`.
- **Free resources (`ulb://`):** `ulb://reactions`, `ulb://sessions/recent`, `ulb://digest/weekly`, and `ulb://item/{id}`.
- **Free synthesis prompts:** `synthesize_recent_sittings`, `compare_saved_products`, and `research_brief_on_topic`.
- `reactions`: lists button and external reactions with item counts plus *Given Elsewhere* groups.
- `sessions`: summarizes contiguous 30-minute saving sittings newest-first (with time bounds, item counts, top reactions, top sites, kind counts, sample items, and optional `maxChars` response budget, excluding bulk archive imports by default).
- `items`: searches items newest-first (or ranked by `relevance`) by `words`, `reaction` or `group`, `kind`, `site`, `application`, `since`, `until`, `limit` (default 25, max 200), `offset`, and optional `maxChars`, returning `total`, `matchedFields`, and match `snippet` (including OCR and opt-in extracted link text when Pro enrichment is active).
- `item`: reads a single item by `id` (with optional `maxChars`), returning full text, optional `ocrText` and bounded delimited `extractedLinkText` when available, and inline image bytes (PNG/JPEG/GIF/WebP up to 3 MB unless `includeImage` is `false`, disallowed by an active Context Pack, or evicted/dataless in cloud storage).
- `related` takes an item's `id` (and optional `maxChars`) and returns related items with scores and match reasons when a semantic index is available. The `limit` defaults to 10 and is clamped to 1–50. Open-source builds return `available: false` and an empty item list.

When a build supplies a semantic index (Pro), `items` with `sort: "relevance"` and macOS History's **Best Matches** search order combine lexical and semantic matches under the same filters, surfacing match-field badges and excerpts in Grid and List. The `⌘I` Inspector adds clickable Related Items across the store, and macOS Review renders extracted link text offline and opens a side-by-side Near-Duplicate Resolver (protecting other reaction folders and site records by default) when the index finds near-duplicate images in the store.

## Repository Layout

| Path | Purpose |
| --- | --- |
| `Sources/LikeButtonCore` | Cross-platform domain models, folder store (`ItemStore`), `FileAvailability`, `Ed25519PublicKeyValidation`, OS locks, extended attributes / Finder tags / NTFS streams, archive importers, query/session clustering/digests, `MCPSecretRedactor`, Tabler TrueType outline parser, Fluent UI Emoji vector shapes, and `ProCapabilities` extension points (`EnrichmentReading`, `LicenseProviding`, `StoreIndexing`, `MarkdownExporting`, `SemanticScoring`, `LinkSnapshotting`, `SmartSearchProviding`, `BacklogRescuing`, `EntityProviding`, `ContextPackProviding`): the ones the open code itself calls. |
| `Sources/SafeFetch` | SSRF- and DNS-pinning-hardened HTTP fetcher (`SafeWebFetcher`, `SafeAddressValidator`, `SafeHTTPTransport`) shared by `MediaDownloader` and optional Pro link/README indexing. |
| `Sources/CLinuxFileSystem` | Minimal C shim exposing Linux `renameat2` (`RENAME_NOREPLACE`). |
| `Sources/CWindowsSystem` | Minimal C shim for `LikeButtonCore` on Windows: NTFS alternate data streams, non-replacing rename, `LockFileEx`, file identity, and Recycle Bin (`IFileOperation`), rejecting reparse points. |
| `Sources/CWindowsHost` | Windows C shim scoped strictly to `SafeFetch` and `LikeButtonHost`: per-user registry manifest keys (`advapi32`), parent browser executable lookup, and `GetAddrInfoW` DNS resolution (`ws2_32`). |
| `Sources/SafariBridgeTransport` | Resource-free Safari App Group socket client (`SafariBridgeLocation`/`SafariBridgeClient`) and native messaging size limits; the only module the Safari `.appex` links. |
| `Sources/LikeButtonHost` | Native Messaging v2 protocol, Safari App Group socket server (`SafariBridgeServer`), `SafeFetch`-backed `MediaDownloader`, `PendingMediaQueue` + `MediaArchiveCoordinator` (`drain-media`), `HostSettingsStore`, browser registration/uninstallation (`storeExtensionIdentifier` `ebolahjpimdoggellhhphincnkkgnfaj`), `StoreCommand` (`export`, `share-storage`, `search`), `AdditionalStoreCommand` (the public registration point through which a private build adds commands of its own), `ModelContextServer` (`serve-mcp`), and `LocalhostMCPServer` (`127.0.0.1` Streamable HTTP MCP). |
| `Sources/LikeButtonHostCommand` | Standalone `like-button-host` CLI executable (`install`, `uninstall`, `export`, `share-storage`, `search`, `serve-mcp`, `drain-media`, plus native-messaging stdio loop). |
| `Sources/BrowserHistory` | Standalone macOS library reading Chromium `History`, Firefox `places.sqlite`, and Safari `History.db` snapshots into a rebuildable cache outside the reaction store. |
| `Sources/ArchiveQuery` | Joins imported browser visit archives with saved `ItemStore` items (`sameSubject` and `capturedFromPage`). |
| `Sources/BrowserHistoryCommand` | Unbundled development CLI (`browser-history`) for querying local browser visits alongside saved items on macOS. |
| `Sources/LikeButtonApplicationInterface` | `ApplicationAdditions`: what a private build adds to the macOS application (its `ProCapabilities`, its `AdditionalStoreCommand`s, and its `HistoryWindowAdditions`: commands placed in the History window, given the window as `HistoryWindowContext`, which present their own sheets), given to `runApplication(makeAdditions:)`. `MIT`, so that a private build is made against this module and never against the `GPL-3.0-only` application. |
| `Sources/LikeButtonScriptGenerator` | Development-time generator emitting `docs/{tablerIconPaths,reactionRegistry,archiveProfiles}.js` from `LikeButtonCore` and `BrowserExtension/requestDefinition.js` from `BrowserRequest` (excluded from runtime app/host binaries). |
| `Sources/LikeButtonScriptGeneratorCommand` | `like-button-script-generator` CLI entry point. |
| `Sources/LikeButtonShare` | What a share brings in, read and saved the same way on macOS and iOS: `ShareLimits`, `ShareStaging` (symlink-safe file staging), `ShareContent` (web address, text, and ImageIO image bounds), and `StagedShareBatch` saving with retail shortlink resolution and `DiscordMediaPreparation`. Used by macOS Services (`ServicesShareAdapter`) and the iOS Share Extension (`IOSShareExtractor`). |
| `Sources/LikeButtonMacOS` | macOS menu bar app, floating `ReactionPanel`, `HistoryWindow`, `Review` triage, `SettingsWindow`, `GettingStartedWindow`, `ReactionPicker`, in-process store switching, and `FSEventStream` watcher. |
| `Application` | Xcode macOS application target entry point wiring `SparkleUpdateDriver`, `Info.plist`, `AppIcon`, and the bundled sandboxed `UniversalLikeButtonSafariExtension`. |
| `iOS` | XcodeGen iOS 17 companion app (`UniversalLikeButtoniOS`), Share Extension (`UniversalLikeButtoniOSShareExtension`), Safari Web Extension (`UniversalLikeButtoniOSSafariExtension`), shared App Group entitlements, and iOS unit tests (`UniversalLikeButtoniOSTests`). |
| `BrowserExtension` | Chromium Manifest V3 extension: service worker, pooled native host client, context menus, unified pointer capture bar (`captureDetectors.js` + `captureBar.js`), X syndication resolver, Pro-gated Scroll Rescue HUD (`rescueMode.js`), and seven-site reaction watchers. |
| `docs` | Dependency-free interactive product demo and documentation site served directly from `docs/`. |
| `Scripts` | Packaging, code-signing, appcast, icon/label import, and platform verification scripts (`verify-macos.sh`, `verify-linux.sh`, `verify-windows.ps1`). |
| `Tests`, `BrowserExtensionTests`, `PageTests`, `TestSupport` | Swift unit/UI-rendering suites, Node + Playwright Chromium extension suites, 320px/desktop web page + text-fragment suites, and shared cross-language parity fixtures. |

## License and Trademarks

Source files carry explicit `SPDX-License-Identifier` headers matching the directory split below (see [SECURITY.md](SECURITY.md) for security reporting):

- **`MIT`** ([`LICENSE-MIT`](LICENSE-MIT) and [`BrowserExtension/LICENSE`](BrowserExtension/LICENSE)) covers `BrowserExtension/`, `Sources/LikeButtonCore/`, `Sources/SafeFetch/`, `Sources/LikeButtonHost/`, `Sources/LikeButtonHostCommand/`, `Sources/LikeButtonApplicationInterface/`, `Sources/LikeButtonScriptGenerator/`, `Sources/LikeButtonScriptGeneratorCommand/`, `Sources/CLinuxFileSystem/`, `Sources/CWindowsSystem/`, `Sources/CWindowsHost/`, `Scripts/`, `Package.swift`, `project.yml`, `package.json`, `docs/`, and all test suites (`Tests/`, `BrowserExtensionTests/`, `PageTests/`, `TestSupport/`).
- **`GPL-3.0-only`** ([`LICENSE`](LICENSE)) covers `Sources/LikeButtonMacOS/`, `Sources/LikeButtonShare/`, `Application/`, and `iOS/`. See [CONTRIBUTING.md](CONTRIBUTING.md) for contributor licensing terms and [Application/LICENSES.txt](Application/LICENSES.txt) for bundled third-party notices.

**Trademarks:** The name "Universal Like Button", bundle identifier `com.memorysynchub.universal-like-button`, and official app icon are reserved by Memory Sync Hub LLC for official builds.
Redistributed forks or modified builds must rename themselves and use a distinct bundle identifier and app icon.

## Appendix: Unbundled `browser-history` CLI (macOS Development Tool)

From a source checkout on macOS, the standalone `browser-history` command (not bundled in the desktop app, extension, or `serve-mcp`) searches imported browser visits alongside saved items. Choose a dedicated local folder outside your reaction store, and supply a standalone database copy made after the browser has closed and written pending changes to disk. The reader opens only the selected file and never reads a companion write-ahead log.

```sh
archive="$HOME/Browser History"
store="$HOME/Universal Like Button"
swift run browser-history import "$archive" "Chrome Personal" "/path/to/copied/History"
swift run browser-history visits "$archive" --search "sqlite" --limit 20
swift run browser-history activity "$archive" "$store" --subject "https://example.org/page"
swift run browser-history activity "$archive" "$store" --all > "$HOME/activity.jsonl"
```

The reader recognizes Chromium `History`, Firefox `places.sqlite`, and Safari-family `History.db` schemas. Reuse the same label for later copies of one profile and distinct labels for different profiles. Repeated files are identified by SHA-256 and repeated visits by browser family, normalized profile label, and native ID; an inconsistent ID stops the import. Each copy is capped at 100 MiB, 250,000 accepted visits, and 32 MiB of decoded address and title text.

Queries return JSON Lines, newest first (default 50 events; `--limit` for 1–1,000 or `--all` to stream every match). A visit's `sameSubject` lists saved items about that page or post; `capturedFromPage` lists other items captured there. Matching preserves the original visit addresses, and any archive change during export stops the command with an error.

Keep the original numbered JSON Lines files together in the archive folder; they let the command reconstruct its SQLite index under `~/Library/Caches/UniversalLikeButton/BrowserHistory/`. Both the archive and the cache contain plaintext browsing data; delete the cache directory when the command is stopped to remove it.
