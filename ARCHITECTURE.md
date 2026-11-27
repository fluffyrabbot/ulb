# Architecture

Universal Like Button treats plain filesystem directories and files as the sole source of truth, pairing a cross-platform Swift storage and protocol core (`LikeButtonCore` + `LikeButtonHost`) with a native macOS AppKit/SwiftUI interface (`LikeButtonMacOS`) and a Chromium Manifest V3 extension (`BrowserExtension/`).

## Module Boundaries

```mermaid
flowchart TD
    App["Application (macOS .app + Sparkle)"] --> MacOS["LikeButtonMacOS"]
    MacOS --> Host["LikeButtonHost"]
    MacOS --> Core["LikeButtonCore"]
    HostCmd["LikeButtonHostCommand (like-button-host)"] --> Host
    HostCmd --> Core
    PageCmd["LikeButtonPageAssetsCommand"] --> PageAssets["LikeButtonPageAssets"]
    PageAssets --> Core
    Host --> SafeFetch["SafeFetch (SSRF/DNS-pinned HTTP)"]
    Host --> Core
    SafeFetch --> Core
    Host -. "Windows only" .-> WinHost["CWindowsHost (advapi32, ws2_32)"]
    SafeFetch -. "Windows only" .-> WinHost
    Core -. "Linux only" .-> LinuxFS["CLinuxFileSystem (renameat2)"]
    Core -. "Windows only" .-> WinFS["CWindowsSystem (NTFS ADS, LockFileEx, Shell32)"]
```

- **`LikeButtonCore`** depends only on `Foundation` plus minimal platform C shims (`CLinuxFileSystem` on Linux, `CWindowsSystem` on Windows). It owns domain identifiers (`StringIdentifier`), `Reaction`, `Item`, `ItemDescription` (including optional `ocrText` and `extractedLinkText`), `Provenance`, `ReactionRegistry`, `ReactionSet`, `ArchiveProfile`, `ItemStore`, `SnapshotEntryCache`, `StoreCatalogCache` (disposable OS-cache binary catalog strictly outside the store), `SearchIndex` (pure-Swift trigram inverted index), `FileAvailability`, `Ed25519PublicKeyValidation`, `QueryService` (including `MatchField.linkText`), `ArchiveImportCoordinator`, `TablerIconSet` (pure-Swift TrueType `glyf`/`loca`/`cmap` outline parser), `FluentEmojiSet`, and `ProCapabilities` (`EnrichmentReading`, `LicenseProviding`, `StoreIndexing`, `MarkdownExporting`, `ProContext`).
- **`SafeFetch`** exports `SafeWebFetcher`, `SafeAddressValidator`, and `SafeHTTPTransport` as a standalone library product for SSRF- and DNS-pinning-hardened HTTP fetches shared by `MediaDownloader` and optional Pro link indexing.
- **`CWindowsSystem` vs `CWindowsHost`** split privileges cleanly on Windows: `LikeButtonCore` links only filesystem primitives (`CWindowsSystem`), while registry mutation (`advapi32`), `CreateToolhelp32Snapshot` parent-process lookup, and WinSock `GetAddrInfoW` (`ws2_32`) live exclusively in `CWindowsHost` for `SafeFetch` and `LikeButtonHost`.
- **`LikeButtonHost`** implements Native Messaging v2 framing and validation, `HostSettingsStore`, `SafeFetch`-backed `MediaDownloader`, `BrowserIntegration` (`install` / `uninstall` / `registrationStatus`, including permanent CWS `storeExtensionIdentifier`), `StoreCommand` (`export`), and `ModelContextServer` (`serve-mcp`).
- **`LikeButtonPageAssets`** generates `docs/tablerIconPaths.js`, `docs/reactionRegistry.js`, and `docs/archiveProfiles.js` at development time (`swift run like-button-page-assets docs`) so static-site code generation is never linked into shipping binaries.
- **`LikeButtonMacOS`** owns the AppKit/SwiftUI presentation layer: `ApplicationParts`, `ApplicationWindows`, `ReactionPanel`, `HistoryWindow`, `SettingsWindow`, `GettingStartedWindow`, `ReactionPickerWindow`, `StoreCoordinator`, and `StoreWatcher`.

## On-Disk Store Layout and Concurrency Invariants

A store root (`~/Universal Like Button` by default) contains one directory per reaction (`<emoji> <title>/` or `<title>/`) and dot-prefixed metadata files ignored as items on all platforms:

| Path | Role |
| --- | --- |
| `<Reaction>/.reaction.json` | Stable `ReactionID`, `ReactionIcon` (`name`, `tint`), and optional `external` (`ExternalReaction` raw ID). |
| `<Reaction>/.reaction.png` | Optional custom 128×128 PNG artwork (also applied as Finder folder icon on macOS). |
| `.reaction-order` | Newline-delimited `ReactionID` list ordering button reactions; unlisted folders sort by NFC name. |
| `.reaction-groups` | JSON list of visual *Given Elsewhere* sidebar groups (`ReactionGroup`); folders on disk remain separate. |
| `.store.lock` | Cross-process advisory lock file (`flock` on Darwin/Linux, `LockFileEx` on Windows). |
| `.incoming/` | Per-operation staging directories for crash-safe writes before atomic placement. |
| `.moving` | Timestamp heartbeat written every 2 seconds while `StoreRelocator` copies a store across volumes. |

### Locking, Symlink/Reparse Defenses, and Atomic Placement

1. **Lock safety (`FileLock`):** On POSIX, `FileLock` opens the parent directory with `O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC` and opens `.store.lock` via `openat(..., O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)`. On Windows, lock files are opened with `FILE_FLAG_OPEN_REPARSE_POINT` and verified to lack `FILE_ATTRIBUTE_REPARSE_POINT`. Re-entrant acquisitions within the same thread are tracked in thread-local storage so nested repository operations never self-deadlock.
2. **Staging and non-overwriting placement (`ExclusiveRename`):** Every item save and new external-reaction folder creation writes its complete payload and metadata inside `.incoming/<uuid>/`, then moves it into the destination folder using non-replacing kernel primitives (`renamex_np(..., RENAME_EXCL)` on Darwin, `renameat2(..., RENAME_NOREPLACE)` on Linux, `MoveFileExW(..., 0)` without `MOVEFILE_REPLACE_EXISTING` on Windows), incrementing `<stem> 2`, `<stem> 3`, … on collision. Abandoned `.incoming/` directories older than one hour are swept on startup.
3. **Race-tolerant directory listing (`DirectoryEntries`):** On Linux and Windows, `Foundation` directory enumeration with pre-fetched resource keys aborts the entire listing if a concurrent process unlinks `.store.lock` or trashes a file mid-scan. `DirectoryEntries` enumerates names first and stats each entry individually, ignoring entries that disappeared concurrently.
4. **Cross-volume store moves (`StoreRelocator`):** Moving a store rejects destinations equal to or inside `rootDirectory`, acquires `.store.lock`, writes a `.moving` heartbeat containing only `"moving\n"` (never filesystem paths) judged by modification timestamp, copies items and extended attributes, performs a final catch-up pass for writes that started immediately before `.moving` appeared, and blocks mutations while `.moving` is fresh (< 10 seconds old) while keeping reads available.
5. **Cloud-synced vault safety (`ItemRepository`, `ReactionFolders`):** When a store resides in iCloud Drive or a FileProvider domain, dataless evicted files (`ubiquitousItemDownloadingStatus == .notDownloaded`) are never opened to read `.webloc`/`.url` or `.txt` bodies during scans or queries. `StoreCodec.Record` caches `linkURL` in the extended attribute so link destinations remain available while evicted, and evicted `.reaction.json` files preserve folder-derived identity without overwriting cloud state.

## Cross-Platform Provenance and Portable Naming

- **Item metadata (`StoreCodec`, `ExtendedAttribute`, `WhereFrom`):** Capture timestamp, `Provenance.Method`, `ExternalReaction`, `SourceApplication`, `title`, `sourceURL`, `pageURL`, `pageTitle`, and `linkURL` are stored as versioned JSON in `com.memorysynchub.universal-like-button.record#S` on Darwin (`#S` preserves the attribute across iCloud sync), `user.com.memorysynchub.universal-like-button.record` on Linux, and NTFS stream `:com.memorysynchub.universal-like-button.record` on Windows (rejecting reparse points on stream read/write). Browser-compatible origin metadata is written in parallel to `com.apple.metadata:kMDItemWhereFroms`, `user.xdg.origin.url` / `user.xdg.referrer.url`, or `:Zone.Identifier`. If a filesystem rejects extended attributes for lack of space (`ENOSPC`, `EDQUOT`, `E2BIG`, `ERANGE`, `ENOTSUP`), the file itself is still kept.
- **Link files (`LinkFile`):** Written as binary/XML `.webloc` plists on macOS and INI `.url` files on Linux/Windows; both formats are read on every platform with a 64 KB size cap. Only valid `http`, `https`, and local-host `file` URLs (rejecting remote UNC `file://host/share` paths that could trigger involuntary SMB authentication on Windows) up to 8 KB are accepted.
- **Filenames (`PortableFileName`):** All generated item and reaction folder names normalize to Unicode NFC, strip Windows-forbidden characters (`/ \ : * ? " < > |` and control characters), trim trailing dots/spaces, and avoid reserved DOS device names (`CON`, `NUL`, `COM1`–`COM9`, `LPT1`–`LPT9`) so any store folder copies cleanly across APFS, ext4/Btrfs, and NTFS.

## Native Messaging Host and Security Controls

### Protocol v2 and Shared Settings

`BrowserExtension` communicates with `NativeMessagingHost` (`Universal Like Button` on macOS, `like-button-host` on Linux/Windows) using 32-bit native-endian length-prefixed JSON messages (`version: 2`).
- **`HostSettingsStore` (`settings.json`):** Stores `recordingChoice`, `symbolStyle`, `captureBar` (`CaptureBarConfiguration`: site scope, target availability preset and families, horizontal/vertical orientation, Option-key modifier behavior, and per-host allow/exclude rules), `notesClipboardOrigin`, `linkIndexingEnabled` (default `false`), `storeDirectory`, and `storeDirectoryBookmark` under `.lock` advisory locking, preserving unknown JSON keys across mutations. Per-browser connection timestamps live in a separate companion `browser-contacts.json` (throttled to once every 30 seconds per browser) so extension heartbeats never rewrite `settings.json`. See [CAPTURE_BAR_ARCHITECTURE.md](CAPTURE_BAR_ARCHITECTURE.md) for the pointer capture bar architecture and shared cross-language contract.
- **Single-read dispatch, store-free fast path, and multiplexed framing:** `NativeMessagingHost.reply(to:)` reads `settings.json` once per request and reuses a process-local `ItemStore` cache across pooled requests. Non-store actions (`note-copy`, `count-seen`, `set-*`) omit `state.revision` and skip scanning or preparing the store directory; `list-reactions` accepts `knownRevision` (64-bit FNV-1a digest of reactions + artwork metadata) to omit base64/SVG artwork payloads when unchanged. Headless stdio loops (`HeadlessCommand` / `StoreCommand`) run on a dedicated POSIX `Thread` off Swift Concurrency's cooperative thread pool. Requests carrying a validated `requestId` dispatch concurrently across bounded fast and media lanes (up to 8 total, 4 concurrent media fetches) with lock-serialized frame writes so slow downloads never head-of-line block fast control requests; requests without `requestId` execute sequentially in strict FIFO order. See [SCALING_AND_EXPANSION_ARCHITECTURE.md](SCALING_AND_EXPANSION_ARCHITECTURE.md) for the disposable catalog cache, search indexing, and Safari/iOS/multimodal roadmap.
- **Process-scoped IPC (`HostAnnouncements`):** Cross-process notifications on `DistributedNotificationCenter` carry `settingsFileNotificationKey` (`settingsFile`) and `storePath`, preventing isolated test or multi-profile processes from cross-talk.

### Untrusted Input, SSRF, and Active-Content Defenses

Every browser message is treated as untrusted input:
1. **Typed validation (`ValidatedBrowserRequest`):** Requests can never specify local filesystem paths. Only `http:` and `https:` URLs pass `WebURL`, and external-reaction media copies are restricted to HTTPS on per-site CDN allowlists (`pbs.twimg.com`, `video.twimg.com`, `cdn.bsky.app`, `i.redd.it`, `i.pinimg.com`).
2. **Network & DNS pinning checks (`SafeFetch` / `MediaDownloader`):**
   - `SafeAddressValidator` and `SafeWebFetcher` block loopback, link-local, RFC 1918, CGNAT (`100.64.0.0/10`), multicast, Teredo (`2001:0000::/32`), documentation (`192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24`, `2001:db8::/32`), site-local (`fec0::/10`), discard (`100::/64`), local NAT64 (`64:ff9b:1::/48`), and private IPv4 embedded in IPv4-mapped, IPv4-translated, 6to4 (`2002::/16`), or well-known NAT64 (`64:ff9b::/96`, preserving public DNS64 targets).
   - Resolves hostnames on initial requests and every HTTP redirect (`max 5`, blocking HTTPS→HTTP downgrades and `file://` URLs) via `getaddrinfo` / `GetAddrInfoW` and rejects any hostname with a private/reserved record. On Darwin, `DarwinPinnedTransport` connects directly over an IP-pinned `NWConnection` (`preferNoProxies = true`) with explicit TLS SNI, `SecTrust` hostname verification, and fail-closed peer-endpoint validation; on Linux and Windows, `URLSessionHopTransport` validates resolved addresses before connect, pins `http://` hops directly to the resolved IP, and uses an ephemeral session with cookies, credentials, and URL caches disabled (`https://` hops on Linux/Windows rely on `URLSession`/`libcurl` TLS connect).
   - Enforces a 20-second deadline across redirects and multi-IP attempts and streaming byte limits (50 MB images, 250 MB videos), falling back to saving a link if a download fails or exceeds limits.
3. **Magic-byte & SVG verification:** Both downloaded media and inline `data:` images verify binary signatures (`ImageFormat`, `VideoFormat`) rather than trusting `Content-Type` or URL extensions. SVG payloads require valid full-file UTF-8 with no NUL bytes, no internal `<!DOCTYPE ... [` DTD subsets, no `<?xml-stylesheet` processing instructions, no `<script>`, `<foreignObject>`, `<handler>`, `<iframe>`/`<embed>`/`<object>`, `on*=` attributes, external network references, or entity-encoded `javascript:`/`vbscript:`/`data:` active URIs.
4. **Bounded MCP server (`ModelContextServer`):** Reads JSON-RPC 2.0 lines in 64 KB chunks with a hard 10 MB per-line cap (draining oversized lines without unbounded allocation), reuses a canonical-path-keyed `ItemStore` (`SnapshotEntryCache` + disposable `StoreCatalogCache` + lazy `SearchIndex`) across queries, exposes four read-only tools (`reactions`, `sessions`, `items`, `item`), resolves items strictly against `ItemStore`'s enumerated items by `Item.ID` rather than path concatenation, checks `FileAvailability.isDataless` before reading image bytes so cloud-evicted files are never faulted, batches enrichment lookups via `QueryService` (`bulkTexts(for:)`), includes `ocrText` and bounded delimited `extractedLinkText` (with `MatchField.linkText` snippet support) when Pro enrichment is active, neutralizes forged untrusted-content boundary markers across titles, snippets, session samples, OCR, and link text, and instructs MCP clients to treat item text/titles as untrusted web data.

## macOS Application Architecture

- **Composition root (`ApplicationParts`, `ApplicationWindows`):** Constructs `ReactionCatalog`, `CaptureController`, `History`, `ClickController`, `RecordingController`, `ClipboardOriginController`, `StoreLocationController`, and `BrowserConnection` once on `@MainActor`, injecting `ProCapabilities` above headless/CLI command dispatch so GUI, `export`, and `serve-mcp` share identical capabilities. Derived Pro state (`enrichment.sqlite`) lives strictly outside the store folder under the OS Caches directory (`~/Library/Caches/...`).
- **Off-main store scanning & incremental History (`StoreCoordinator`, `StoreWatcher`, `HistoryContents`):** `StoreCoordinator` (an actor) coalesces bursty `FSEventStream` events and host notifications into at most one active scan plus one queued pass, building `StoreSnapshot` and `HistoryIndex` off the main actor before applying diffs to `ReactionCatalog` and `History`. Optimistic mutations update `HistoryIndex` incrementally without full `@MainActor` rebuilds.
- **In-process store switching:** Choosing or moving to another store folder in `StoreLocationController` tears down the active `StoreWatcher` and `StoreCoordinator` in `ApplicationParts.switchStore(to:)` and rebinds `store`, `ReactionCatalog`, `CaptureController`, `History`, and `ArchiveSettingsController` in-process without terminating or spawning helper shells.
- **Event-driven clipboard provenance (`ClipboardOriginController`):** When enabled, observes `NSWorkspace.didActivateApplicationNotification` and checks `NSPasteboard.changeCount` on focus transitions, browser `PageCopy` notifications, and clipboard saves — reading no clipboard data and running no background timers.

## Browser Extension and Cross-Language Parity

- **Service worker (`BrowserExtension/background.js`):** Uses a pooled multiplexed `connectNative` client (`hostClient.js`) with `requestId` correlation and dedicated fast/media concurrency lanes alongside serialized state queues (`createSerialQueue()`), caches reaction menus in `storage.session` by FNV-1a revision without periodic polling alarms, synchronizes dynamic `captureBar.js` + `captureDetectors.js` and `pageCopy.js` content-script registration against both optional host permissions and `CaptureBarConfiguration`, and hashes daily seen-post keys with 64-bit FNV-1a in `seenCount.js`.
- **Unified pointer capture bar (`captureDetectors.js` + `captureBar.js`):** Bundled statically on all six integrated sites and dynamically registered across all other sites when enabled, combining Tier 1 site extractors (`universalLikeButtonSiteExtractors` + `xDom`) with Tier 2 generic web detectors (selection, media/SVG/canvas/CSS background, links/documents, code blocks/quotes/embeds/article cards, and page) into a ranked Shadow DOM bar with candidate switcher chips and one-click per-host muting.
- **Trusted-gesture reaction watching (`reactionWatcher.js` + `*Reactions.js`):** Site scripts run inside isolated IIFEs, ignore untrusted synthetic clicks and Incognito contexts, snapshot control state on capture-phase user clicks/keys, verify post identity across SPA DOM mutations, and report transitions only after the site control settles into the opposite state.
- **Cross-language contract tests:** `TestSupport/storeRules.json`, `TestSupport/captureBarContract.json`, and `PageTests/reactionSets.json` enforce identical filename sanitization, deduplication, `CaptureBarConfiguration` defaults/presets, and `ReactionStyle` classification between Swift (`LikeButtonCoreTests`) and JavaScript (`BrowserExtensionTests` / `PageTests`), while `BrowserExtensionTests/contract.test.js` verifies protocol v2 request/reply schemas and Pinterest host lists directly against Swift sources.
