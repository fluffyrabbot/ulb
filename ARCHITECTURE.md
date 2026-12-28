# Architecture

Universal Like Button saves what a person reacts to as ordinary files, one folder per reaction. A Swift core reads and writes that folder on macOS, Linux and Windows. A host process serves the browser extension, the command line and Model Context Protocol clients. The macOS application adds the button, the History window and the settings. A private build kept in another repository adds the paid features.

This document records the decisions the design rests on, the invariants each decision asks the code to keep, and the types that keep them. It does not list every type; the code is the inventory.

## Parts

```mermaid
flowchart TD
    App["Application target (main.swift, Sparkle)"] --> MacOS["LikeButtonMacOS"]
    App --> SafariExtension["Safari extension (.appex)"]
    SafariExtension --> Transport["SafariBridgeTransport"]
    MacOS --> Interface["LikeButtonApplicationInterface"]
    MacOS --> Share["LikeButtonShare"]
    MacOS --> Host["LikeButtonHost"]
    Private["Private build (ulb-pro)"] -.-> Interface
    Interface --> Host
    Share --> Host
    HostCommand["LikeButtonHostCommand (like-button-host)"] --> Host
    ScriptGenerator["LikeButtonScriptGenerator"] --> Host
    Host --> Transport
    Host --> SafeFetch["SafeFetch"]
    Host --> Core["LikeButtonCore"]
    SafeFetch --> Core
    Core -. "Linux" .-> LinuxFS["CLinuxFileSystem"]
    Core -. "Windows" .-> WindowsFS["CWindowsSystem"]
    Host -. "Windows" .-> WindowsHost["CWindowsHost"]
    SafeFetch -. "Windows" .-> WindowsHost
```

| Part | License | Owns |
| --- | --- | --- |
| `LikeButtonCore` | MIT | The store: reading and writing items, reactions and their records; the domain types; search and queries; the protocols of the paid capabilities. Depends on Foundation and two C shims only. |
| `SafeFetch` | MIT | HTTP fetching that refuses addresses that are not public: media downloads, link reading, and the paid capabilities' fetches. |
| `SafariBridgeTransport` | MIT | The App Group socket client the sandboxed Safari extension links, and the native messaging size limits. Depends on Foundation only and carries no resources. |
| `LikeButtonHost` | MIT | The browser protocol, the settings file, media downloads and their queue, the store commands, and the MCP servers. |
| `LikeButtonHostCommand` | MIT | `like-button-host`: native messaging on Linux and Windows, and the store commands everywhere. |
| `LikeButtonApplicationInterface` | MIT | `ApplicationAdditions`: everything a private build may add to the macOS application. |
| `LikeButtonShare` | GPL-3.0-only | Reading and saving what a share brings in, for macOS Services and the iOS Share extension alike. |
| `LikeButtonMacOS` | GPL-3.0-only | The application: button, panels, History window, settings, Getting Started, store watching. |
| `LikeButtonScriptGenerator` | MIT | The JavaScript files generated from Swift, at development time only. |
| `BrowserExtension/` | MIT | The Manifest V3 extension shared by Chromium browsers and Safari. |
| `iOS/` | GPL-3.0-only | A companion application that opens a store folder in iCloud Drive or Files, a Share extension and a Safari extension. |

SwiftPM declares macOS 14 and iOS 17. Linux and Windows build `LikeButtonCore`, `SafeFetch`, `SafariBridgeTransport`, `LikeButtonHost` and `like-button-host`. The only packages from outside the repository are Sparkle, in the application target, and [PermissionGuide](https://github.com/fluffyrabbot/permissionguide) (MIT), in the macOS modules.

## Decisions and invariants

### 1. The folder is the store

The store is a folder of ordinary files that the person owns, reads in Finder and can copy anywhere. Nothing else holds a saved item, so nothing else can lose one.

- Every saved item is one file or folder inside a reaction's folder. A reaction is a folder; its stable `ReactionID` is in the folder's `.reaction.json`, so renaming the folder keeps the reaction. A reaction added in the application gets an identifier of its own, not one made from its placeholder title, so no reaction added later is given a removed one's identifier and what was allowed for it. A folder without a record, as one made in Finder, is known by an identifier made from its title.
- Rebuildable caches live strictly outside the store, in the system's cache directory (`StoreCatalogCache`, the persisted segments of `SnapshotEntryCache`, and the private build's `enrichment.sqlite`); deleting any of them loses no saved item and rebuilds cleanly from the files. Durable local operational state (`PendingMediaQueue`, `root-bindings.json`, `replica-journal.json`, `reaction-generations.json`, and device-local `capture-receipts.json`) lives under Application Support outside OS Caches so clearing caches never erases unresolved downloads, replica journals, or mounted-root configuration.
- A store has an identity apart from its folder, a `StoreID` kept in `.store.json`, which the application gives a store when it opens it. What is kept outside the store for it is kept by its identity, so it follows the store to another folder and never applies to another store made where it was: its Context Packs, its webhook bindings, and the private build's enrichment. A copy carries the file too, so `KnownStores`, beside the settings, notes the folder each store was last opened or moved to on this computer: a store holding the identifier of a store still in that folder is a copy, has no identity until the application opens it, and is then given its own. The scan caches and the media queue are still kept by folder: a scan cache is checked against each file and rebuilt by one scan, and the queue names the folder to write into.
- A name beginning with `.` is never an item, on any platform. The store's own files all begin with one:

| Path | Role |
| --- | --- |
| `<reaction>/.reaction.json` | The reaction's `ReactionID`, its icon, and the external reaction it records, if any. |
| `<reaction>/.reaction-display.json` | Optional display, custody (`detachOnly`, `detached`), `archiveOnly`, `writeLayout`, `readsRecursively`, and `namingPreset` flags. |
| `<reaction>/.reaction.png` | Optional custom artwork, also set as the folder's Finder icon on macOS. |
| `.reaction-order` | The order of the button's reactions, one `ReactionID` per line. |
| `.reaction-groups` | Groups of Given Elsewhere reactions shown together; their folders stay separate. |
| `.store.json` | The store's identity (`StoreID`), by which what is kept outside the store for it is found. |
| `.ulb-lifecycle/` | Durable per-capture lifecycle records (`captureID`, `memberID`, live withdrawal membership, pending media, replica tracking). |
| `.store.lock` | The cross-process lock. |
| `.incoming/` | Staging for writes not yet placed. |
| `.moving` | Present while the store is being moved to another volume. |

### 2. An item is its file, and its path is its identity

An item's identity is its path in the store, `"<reaction folder>/<file name>"`: what Finder shows, what every query, selection, command and MCP answer names, and what changes when the item moves to another reaction or is renamed in Finder. The application treats such a change as one item removed and another added, and undoes it as a move. Three other values sit beside the path, each for another question, and none stands in for it:

- **`itemUUID`**, in the item's record, is a reference that outlives moves and renames, for what is kept outside the store (Markdown notes). Every save writes a new one, a move keeps it, and the application's own copy gets a new one; a file that came in another way is given one when the application first moves or exports it. A file in the cloud keeps its record on this computer, so its UUID is read without downloading it; one that has none yet is given none until it is here, and the export leaves it out and counts it (`notDownloadedCount`). Only on a volume that keeps no extended attributes is a UUID made from the item's path and capture date, which a move changes. A copy made outside the application (Finder's Duplicate, `cp`, `ditto`) keeps its original's record, UUID and, for Finder, creation date included, so a UUID can name two items and the store cannot tell which is the original. Whoever holds a UUID with the path it had decides: the Markdown export matches a note naming both an item's UUID and its path first, and a UUID alone only when no other item has it. The UUID is not re-minted on a copy, because an image carries its record inside the file too.
- **`ContentDigest`** is what the file holds: a picture's bytes less the record embedded in them, and any other file's bytes. It survives a rename, and identical copies and every save of one picture share it, so they share what the private build finds in them, which is kept under it (`ContentDigest.ofContent`).
- **`SubjectKey`** is what a save is of (a post, a picture, a page), so saves of one subject show together. A site's subject is told by one rule, `Site.subjectIdentity(of:)`, which deduplication, History's grouping and the extension's rescue mode all keep (`TestSupport/subjectRules.json` checks Swift and JavaScript against it). A Bluesky post is told by its record key alone, since an archive names its author by DID and a page by a handle that can change. `SubjectKey.ruleVersion` rises when the rule does.

### 3. An item's record travels with its file

What the file cannot say for itself (when it was saved, how, from which page and application, which external reaction) is kept in a versioned JSON record attached to the file, so it moves, copies and syncs with it.

- The record is an extended attribute, `com.memorysynchub.universal-like-button.record` (with `#S` on macOS so iCloud keeps it, and the `user.` prefix on Linux), or a named stream on Windows. `StoreCodec` defines it; `ExtendedAttribute` reads and writes it on each platform.
- The page an item came from is also written where the system and browsers look for it (`kMDItemWhereFroms` on macOS, `user.xdg.origin.url` on Linux, `Zone.Identifier` on Windows).
- A saved PNG or JPEG also carries the record inside the file (`ImageMetadata`: an `iTXt` chunk or a `COM` segment, pixels untouched), so a sync tool that strips extended attributes loses nothing. The scan reads the embedded copy when the attribute is missing.
- A file system without room for the attribute still keeps the file.
- A link is a `.webloc` file on macOS and a `.url` file elsewhere, and both are read everywhere (`LinkFile`). Only `http`, `https` and local `file` addresses are accepted.

### 4. Every write is staged and placed without replacing anything

A save never leaves a partial file in a reaction folder and never overwrites another file, whatever crashes or runs at the same time.

- Each save is written whole into `.incoming/<uuid>/`, then moved into place by a rename that fails rather than replace (`renameatx_np` with `RENAME_EXCL` on macOS, `renameat2` with `RENAME_NOREPLACE` on Linux, `MoveFileExW` without `MOVEFILE_REPLACE_EXISTING` on Windows; `ExclusiveRename.swift`). A name already taken becomes `<stem> 2`, `<stem> 3` (`UniqueNameAllocator`). Staging older than an hour is removed when the application opens the store.
- Writers in any process take `.store.lock` (`FileLock`), which is opened without following links or reparse points.
- A listing that meets a file removed while it reads skips that file rather than fail (`DirectoryEntries.swift`).
- While `StoreRelocator` moves a store to another volume, `.moving` stays fresh and every write is refused (`StoreError.beingMoved`); reads continue.

### 5. A read never downloads a cloud file

A store in iCloud Drive or another File Provider location may hold files whose contents are not on the Mac. Scans, queries, exports and the MCP server never open such a file, because opening it would download it.

- `FileAvailability` tells whether a file's contents are local before anything reads them.
- The record keeps a link's address (`linkURL`), so a link shows and searches while its file is not downloaded.
- A reaction whose `.reaction.json` is in the cloud is shown from its folder's name, with an identifier made from its title and no site: a guess, which nothing writes. A change that would write it, or that tells reactions by their identifier or site (editing that reaction; adding, removing, reordering or grouping reactions; recording or withdrawing an external reaction), asks for every such record and is refused with `StoreError.notDownloaded` until they are here; the host tries a like or its withdrawal again for up to eight seconds while they download. Without that, recording a like would make a second "Liked on X" folder beside the one in the cloud, and withdrawing it would find nothing. A store with no `.reaction-order` writes one only when every record is here.

### 6. Names are portable

A store folder copies to APFS, ext4, Btrfs and NTFS without a rename. Every name the application makes for an item or a reaction is in Unicode NFC, has no character Windows forbids, no trailing dot or space and no reserved device name (`PortableFileName`). Swift and JavaScript apply the same rules, checked against `TestSupport/storeRules.json`.

### 7. Everything a browser sends is untrusted

A browser page can be hostile, and the host runs with the person's file access. So a message is validated before it is acted on, and the host fetches only what is safe to fetch.

- A request is decoded into `ValidatedBrowserRequest` and can never name a local path. Only `http` and `https` addresses pass.
- Media for an external reaction is fetched only over HTTPS from the hosts its site's rules name (`ExternalSiteDescriptor`).
- Every fetch the host makes for a request goes through `SafeFetch`. `SafeAddressValidator` refuses every address that is not public, including private ranges embedded in IPv6 forms, for the first request and every redirect. The connection is pinned to the address that was checked (`DarwinPinnedTransport` on macOS, `CurlPinnedTransport` with `--connect-to` on Linux and Windows), redirects are limited and never go from HTTPS to HTTP, and every fetch has a deadline and a size limit.
- A fetch that runs out of time saves the link or the post's text at once and queues the media (`PendingMediaQueue`); `MediaArchiveCoordinator` fetches it later and checks every address again first. A failed fetch is tried again 15, 60 and 300 seconds later; the coordinator wakes for the earliest retry due, so a retry does not wait for the next save or launch. A job given up on, after its tries, after a day or because its media was refused, is kept in the queue's file until its placeholder says so: the coordinator writes the addresses into the placeholder's record beside the file (`Provenance.mediaNotFetched`), never into its bytes, and History marks the item and names them.
- Downloaded and inline images and videos are identified by their bytes, never by `Content-Type` or extension (`ImageFormat`, `VideoFormat`). An SVG is refused if it carries scripts, event attributes, external references, document type definitions or active `javascript:`, `vbscript:` or `data:` addresses.
- What a share or a Service brings in from another application is bounded by `ShareLimits` and copied into staging without following links (`LikeButtonShare`).
- The Safari extension runs in the App Sandbox and reaches the application only over a Unix socket that only the same user can open (`0600`, checked again with `getpeereid`; `SafariBridgeServer`).

### 8. One protocol definition, and the host says what it can do

The extension and the host change at different times, so the protocol is defined once and each side can tell what the other supports.

- `BrowserRequest` defines the protocol version, the envelope (`version`, `requestId`, `action`) and each action's fields, whether it may be retried and whether it fetches media. `LikeButtonScriptGenerator` writes the extension's copy, `BrowserExtension/requestDefinition.js`; the extension refuses to send a field its action does not define.
- The host reads the version before the action, so a peer of another version is told which side to update, and refuses an action it does not define by name.
- Every reply lists the actions the host performs now (`HostState.actions`). The popup and Scroll Rescue offer only what is listed.
- The version changes only when a request or a reply changes meaning. A new action or a new optional field is added within the version and advertised; a field the host does not define is ignored.
- Native messaging frames are 32-bit length-prefixed JSON. Requests carrying a `requestId` run concurrently in bounded fast and media lanes, so a slow download never holds up a quick request; requests without one run in order.

### 9. The application holds the settings

The person looks for settings and results in the application, so the settings live there and the extension only asks to change them.

- `settings.json` is the one source of every setting, read and written under a lock by `HostSettingsStore`, which keeps keys it does not know. The host enforces each setting and reports it in its replies; the extension's switches send `set-*` requests.
- Frequent writes go to their own files so they never rewrite the settings: `browser-contacts.json` for when each browser was last heard from, `site-checks.json` for whether each site's reaction controls were found.
- Notifications between processes carry the settings file and the store path (`HostAnnouncements`), so a test or a second profile never reacts to another's changes.

### 10. Nothing is captured without the person's gesture

The application saves what a person chose to save: a click, a key, a drag, a paste, a share, a Service, an import, or a page of their likes they scroll through with Scroll Rescue. Nothing is saved that such a gesture did not start.

- Site scripts act only on trusted events (`event.isTrusted`), and record a site's reaction only after its control has settled into the opposite state. The extension does not run in private windows (`"incognito": "not_allowed"`).
- Scroll Rescue does nothing on a page (no element, no observer) unless the host lists `list-external-keys`, which only the private build offers.
- Noting where a copy came from reads only the pasteboard's change count, on application switches and copy events, never its contents, and runs no timer (`ClipboardOriginController`).
- The extension's worker caches the reaction menu by revision and runs no periodic polling while connected; it sets alarms only to flush batched daily post counts (when enabled), retry disconnected native-host connections, resend reactions queued while the app was unreachable (once a minute until recorded, up to a week), and check unpacked `manifest.json` updates in `development` installs.

### 11. The open core is whole, and the private build enters by one door

Saving, the Finder folders, JSONL `export` and the local `serve-mcp` server are free and stay complete in this repository ([docs/business-posture.md](docs/business-posture.md)). The paid features are built in a private repository against an MIT interface, never against the GPL application.

- `LikeButtonApplicationInterface` is the only door. A private build supplies `ApplicationAdditions`: its `ProCapabilities`, its added store commands (`AdditionalStoreCommand`), its History window commands and sheets (`HistoryCommand`, shown through `HistoryWindowContext`), and the system permissions its capabilities need (`SettingsPermission`). The private build and `LikeButtonMacOS` meet only in the application target's `main.swift`.
- `runApplication(makeAdditions:)` takes the additions before it runs any headless command, so the application, `export`, `serve-mcp`, native messaging and the added commands all work with one set of capabilities.
- `ProCapabilities` holds a protocol only while open code calls it: the History window, the settings, the browser host and the MCP server. A workflow only the private build has declares its own protocol there. Core keeps only the computations over the store's own files that such a workflow asks for.
- In the application, `ProFeatures` is the one place that asks whether a paid capability is available, and the only observer of the license. The headless host and MCP server, which nothing observes, ask the engines directly.
- The private build's caches live outside the store, keyed by store, and a command's `--store` is asked for each time, so one store's enrichment never reaches another.

### 12. The MCP server reads and never writes

An MCP client is a program acting for the person, and what it reads may include hostile web text. The server gives it read access only, within limits, and marks web text as untrusted.

- `serve-mcp` (`ModelContextServer`) offers five read-only tools (`reactions`, `sessions`, `items`, `item`, `related`), `ulb://` resources and prompts. Lines are read in bounded chunks with a 10 MB limit.
- An item is found among the store's enumerated items by its `ItemID`, never by joining a path. Cloud files are never opened (decision 5).
- Text from the web is wrapped in untrusted-content markers, and markers forged inside it are neutralized, however their words are spaced or broken by invisible characters.
- With a context pack, only the reactions the pack allows are visible, an item outside it is answered as if it did not exist, and secrets are redacted (`MCPSecretRedactor`).
- A context pack names the store it was made for by its identity, so it follows the store to another folder and is refused while any other store is open, a copy included: every store has reactions of the same identifiers, and switching vaults changes the store the warm server reads. A pack saved before packs named their store is refused everywhere until it is saved again. Pack names are unique across stores, because a client token names its pack. Removing a reaction in the application takes it out of its store's packs.
- The localhost HTTP server (`LocalhostMCPServer`), which the application runs while a license allows context packs and `serve-mcp --http` runs on its own, listens on `127.0.0.1` only, refuses foreign `Host` and `Origin` headers, and requires a bearer token bound to one pack, compared in constant time.

### 13. The History window reads through one session and one query path

The History window must stay responsive with large stores and must never show a reading older than a change the person just made.

- `History` and `ReactionCatalog` are always open on the same `StoreSession`, which reads the store off the main actor; opening another store moves both to its session. `StoreCoordinator` coalesces file events into at most one scan running and one queued.
- A scan is read against the history's mutation revision. A scan that a change overtook is refused and read again (`History.acceptsScan(sessionID:revision:)`), so no reading asked for during a change is lost.
- What the window shows is worked out off the main actor by `HistoryQueryWorker` and published only while it is still the latest. The application's own changes and the tests wait for it the same way.
- A change the person makes is shown at once and the scan that follows confirms it.
- Switching to another store rebinds every part in the running process (`ApplicationParts.switchStore(to:)`).

### 14. Swift and JavaScript share one set of rules

The extension and the core are written in two languages and must agree. Where they share a rule, one side generates it or both test against one fixture.

- `LikeButtonScriptGenerator` writes `docs/tablerIconPaths.js`, `docs/reactionRegistry.js`, `docs/archiveProfiles.js` and `BrowserExtension/requestDefinition.js` from Swift; `ScriptGeneratorTests` fails while any of them differs from what would be generated.
- `TestSupport/storeRules.json`, `TestSupport/captureBarContract.json` and `PageTests/reactionSets.json` are read by the Swift and the JavaScript tests alike.
- `BrowserExtensionTests/contract.test.js` checks that the extension's requests carry only the fields `requestDefinition.js` defines and reads the replies of the built host.

### 15. External roots are additive and verified replication keeps the primary copy canonical

A reaction always keeps its ordinary in-store folder. External folders add read visibility or verified copies without turning ULB into a destructive sync tool or writing into user-managed trees.

- **Read-only `library` roots:** An existing tree (local disk, NAS/SMB, Obsidian vault, `gallery-dl`/`yt-dlp` archive) mounts as one physical root with disjoint logical projections (`ItemLocator.mounted`, `.mount/<bindingID>/...`). Participating ULB clients write zero bytes and zero dotfiles into `library` roots; `RootCapabilities` enforces immutability centrally across every Core write API. Traversals use `O_NOFOLLOW`, cycle guards, and explicit depth limits (`truncated` coverage rather than silent skips), run on per-binding isolated workers (`RootIOExecutor`) outside store locks so a hung mount never stalls primary captures, and read third-party sidecars (`gallery-dl`/`yt-dlp`) and Finder tags as attributed read-only overlays. Existing Pro Context Packs never auto-expand to mounted libraries without explicit per-root consent, and `.html`/`.webarchive` files are excluded from Quick Look and system thumbnailers (routed through bounded inert text extraction instead).
- **Verified `replica` destinations:** Finalized captures can be replicated to a probed external target (`ReplicaCapabilityProbe` requiring native atomic no-replace placement—never an `O_CREAT|O_EXCL` overwrite fallback) via a 6-state raw-SHA-256 crash-safe transaction journal (`replica-journal.json`) while retaining the canonical primary copy. Live drift verification (`replicate --verify`) and guided non-destructive repair (`replicate --repair`) never overwrite or delete externally modified files.
- **Fail-closed custody and verification:** `.reaction-display.json` (`detachOnly`, `detached`, per-bucket write layouts and naming presets) preserves unknown fields and fails closed when unreadable or cloud-evicted; automatic folder removal checks physical directory emptiness (including hidden dotfiles); live capture membership in `.ulb-lifecycle/` ensures site un-reactions (`withdraw`) never trash hand-placed files or independent Finder duplicates; and `export --manifest` / `verify` stream raw SHA-256 checks with explicit four-state exit status (`Verified`, `Changed`, `Incomplete`, `Invalid`) alongside optional `.ulb.json` companions.

### 16. Rebuildable indexes scale reads without becoming authoritative

- **Catalog, external ledger, and search:** `StoreCatalogCache` persists `lstat`-validated (`deviceID`, `inode`, `fileSize`, `mtimeNs`, `ctimeNs`, `isDataless`) snapshots partitioned by root binding outside the store. `ExternalReactionLedger` maintains `lstat`-validated per-folder subject maps for `O(1)` lookup, and `SearchIndex` builds a lazy trigram inverted index per snapshot fused with optional Pro semantic scores via Reciprocal Rank Fusion (`k = 60`).
- **Cross-device capture:** The macOS Safari Web Extension runs sandboxed and bridges via a `0o600`, same-UID App Group Unix socket; the iOS companion app, Share Extension, and iOS Safari Web Extension open an iCloud Drive or Files folder via security-scoped bookmarks (`StoreBookmark`) and `NSFileCoordinator`, sharing `LikeButtonShare` staging limits and `SafeRedirectResolver` retail shortlink resolution. Optional `ProductSnapshot` metadata is captured point-in-time at save time with zero background price polling.

### 17. Discord secrets and ephemeral attachment tokens never touch the archive

- **Signed CDN URLs stay memory-only:** Discord attachment URLs carrying expiring query parameters (`ex`, `is`, `hm`) exist strictly in memory during an active fetch and are never written to `PendingMediaQueue`, `.webloc`/`.url` files, extended attributes, embedded image chunks, `export`, or `serve-mcp`. On Linux and Windows, `CurlPinnedTransport` passes signed URLs over stdin (`curl --config -`) so tokens never appear in process `argv`.
- **DM exclusion:** Direct Messages (`discord.com/channels/@me/...`) are excluded from reaction recording and clipboard-origin attribution unless `discordIncludeDirectMessages` is enabled, and Discord never emits post-impression counts.
- **Explicit outbound webhooks:** Webhook URLs live exclusively in the macOS login keychain inside GUI send paths (never in store folders, `settings.json`, `like-button-host`, `export`, or `serve-mcp`). `DiscordWebhookClient` validates canonical `discord.com` webhook URLs (preserving validated `thread_id`), uses IP-pinned TLS with `maximumRedirects = 0` and `wait=true`, sets `"allowed_mentions": { "parse": [] }`, strips embedded ULB PNG/JPEG provenance chunks (`ImageMetadata.strippingULBRecord`) before upload, reads local files via `O_NOFOLLOW` under `IOPOL_MATERIALIZE_DATALESS_FILES_OFF` (never faulting cloud files), and authorizes automatic drop-chute sends solely on explicit drops onto a badged `ReactionPanel` cell keyed by `(StoreID, ReactionID)`.

## Where the rest is written

- [CAPTURE_BAR_ARCHITECTURE.md](CAPTURE_BAR_ARCHITECTURE.md): the pointer capture bar, site recognizers and contract between Swift and JavaScript.
- [RELEASE.md](RELEASE.md): signing, notarization, packaging and the Chrome Web Store.
- [docs/business-posture.md](docs/business-posture.md): what is free, what is paid, and where each lives.
