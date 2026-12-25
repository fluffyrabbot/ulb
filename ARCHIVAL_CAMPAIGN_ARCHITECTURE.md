# Archival Adoption, Custody Transparency, and Interop Campaign

> **Status: Revised after dual independent audits (Claude Opus `opus[1m]` xhigh + Codex `gpt-6.3-astra` xhigh); `M0` core/host prerequisites implemented and verified.** This specification defines the campaign to make Universal Like Button (`ulb`) feature-complete for filesystem-first personal archivists and digital collectors—while remaining backwards-compatible with pre-existing folder trees, radically transparent about what is saved (when, where, and how durably), and strictly faithful to the plain-folder, cloud-eviction, and security invariants in [ARCHITECTURE.md](ARCHITECTURE.md), [SCALING_AND_EXPANSION_ARCHITECTURE.md](SCALING_AND_EXPANSION_ARCHITECTURE.md), [DISCORD_ARCHITECTURE.md](DISCORD_ARCHITECTURE.md), and [docs/business-posture.md](docs/business-posture.md).

## 1. Target Archetype, Core Architectural Model, and Commercial Boundary

### Target User Archetype
The **Filesystem-First Personal Archivist / Collector**: a user who curates cross-platform internet ephemera (images, short clips, posts, links, quotes, references, code, products), refuses SaaS lock-in and opaque `.library`/hash-bucket databases, often maintains years of existing folders on local disks, NAS shares, or synced drives (frequently alongside `gallery-dl`, `yt-dlp`, SingleFile, Obsidian, or Finder tags), and wants zero-friction capture, verifiable byte preservation, and fast visual/lexical/AI retrieval without reorganizing their existing archive.

### Core Architectural Principle: Additive External Roots + Verified Replication First
Every reaction **always keeps its ordinary in-store folder** inside `rootDirectory`. An external folder designated by the user **adds to** a reaction (or collection) rather than replacing its in-store directory, separating four independent choices: primary capture location, external read visibility, replica placement, and optional retirement of the original:

1. **`library` (read-only external root — M2b):** Mounts an existing folder tree (local disk, NAS/SMB, Obsidian vault, `gallery-dl` / `yt-dlp` archive) — or disjoint logical projections of a single physical library root — into History, Search, Review, `export`, `serve-mcp`, and Pro indexing. Participating ULB clients write **zero bytes and zero dotfiles** into `library` roots (and never store ULB bindings inside paths older clients treat as writable stores).
2. **`replica` (verified managed copy — M3a default):** Captures land first in the ordinary in-store reaction folder (preserving browser capture without `/Volumes` TCC issues, iCloud/iOS visibility, `ExternalReactionLedger` deduplication, and pending media completion). Once a capture reaches a verified terminal state, the app replicates finalized items to the bound external root using a crash-safe, raw-SHA-256-verified transfer transaction while **retaining the canonical in-store copy**.
3. **`migration` (explicit opt-in original retirement — M3b):** Moving and retiring the in-store copy is a separate, explicitly enabled mode unlocked **only** after durable per-capture lifecycle records (surviving cache deletion and device sync), 6-state recovery transactions, and a disclosed durable recovery directory for non-Trash volumes are proven across real filesystems.

### Governing Invariants (Non-Negotiable)
1. **Plain-file custody with three explicit storage classes:**
   - **Canonical & durable:** Captured files, embedded/attached records, required companions, and durable per-capture lifecycle/pending-work state.
   - **Durable local configuration:** Host-local root bindings, store associations, permissions, and unresolved local transactions.
   - **Rebuildable or disposable:** Parsed binary catalog (`StoreCatalogCache`), derived Pro search indexes (`enrichment.sqlite`), thumbnails, and bounded historical Activity receipts (`CaptureReceiptLog`).
2. **Fail-closed non-destructive custody:**
   - Read-only `library` immutability is enforced centrally in Core through resolved root capabilities (blocking `ensureItemUUID`, Finder-tag mirroring, move metadata synthesis, `share-storage`, and `repairImageProvenance` on `library` roots).
   - Unreadable, cloud-evicted, or damaged `.reaction-display.json` protection records **fail closed** (`isDetachOnly = true` and destructive mutations refused).
   - Automatic empty-folder removal checks **physical directory emptiness** (every raw entry including hidden dotfiles, `UF_HIDDEN`, symlinks, and non-component names), never relying on visible History counts.
   - Site un-reactions (`withdraw`) require verified **live reaction membership** (never trashing hand-placed files, library items, or unrelated copies).
3. **Operation-wide cloud-eviction (`SF_DATALESS` + Windows `FILE_ATTRIBUTE_OFFLINE`) safety:** Every scan, recursive walk, sidecar read, Finder-tag read, digest, export, inspection, thumbnail, and MCP read runs under the local-only no-materialization contract (`IOPOL_MATERIALIZE_DATALESS_FILES_OFF` on Darwin; Windows offline attribute propagation via `windows_file_fingerprint`).
4. **Symlink refusal, atomic no-replace placement, and end-to-end fault isolation:**
   - All roots, recursive traversals, and `ItemLocator` lookups enforce `O_NOFOLLOW` / `VerifiedPath` checks.
   - Never fall back to `O_CREAT|O_EXCL` reservation + rename-over-reservation (which breaks the no-overwrite invariant); require native atomic no-replace placement or restrict the target to read-only `.library`.
   - Root-specific I/O execution policy propagates end-to-end outside the shared 4-thread `LocalFileWorker` pool and outside store locks so one hung NAS mount can never stall primary captures or History.
5. **Truthful durability, trust boundaries, and preview isolation:**
   - Capture behavior and UI matrices execute from one shared `SitePreservationPolicy`; receipts store opaque IDs/counters only (zero filenames, zero clipboard text, zero Discord signed tokens `ex`/`is`/`hm`).
   - Existing Pro Context Packs **never** auto-expand to newly attached external roots; every mounted root requires explicit per-root consent.
   - Untrusted `.html` / `.webarchive` preview exclusion ships in **M2a** (before library adoption), never waiting for M4.
6. **Open-core boundary ([docs/business-posture.md](docs/business-posture.md)):**
   - **Open-Source Core (`MIT` / `GPL-3.0-only`):** All `M0` correctness/recovery prerequisites, `SitePreservationPolicy`, Activity receipts & Incomplete Saves UI, Custody Inspector, `ItemLocator`, Archive-Only buckets, read-only `library` roots & projections, bounded recursion, sidecar & Finder-tag ingestion, streaming checksum verification (`export --manifest` & `verify`), portable `.ulb.json` schema, existing free `share-storage` CLI, single-target verified replication (`M3a`) + recovery/reconciliation of interrupted ULB operations, and offline HTML/WebArchive text extraction.
   - **Pro (`ulb-pro`, `$19` one-time offline key):** Derived OCR, semantic/visual search, near-duplicate resolution & reclamation UI, offline `.md` snapshots, Context Pack creation/management (with mandatory enforcement wherever a pack is active), Account Backfill, optional bulk `repairImageProvenance` maintenance UI, automated Finder-tag write mirroring, periodic verification scheduling, and multi-destination replication rules.

---

## 2. Current Codebase Baseline and Verified Friction Map

| Seam | Exact Citation | Baseline Constraint / Status |
| --- | --- | --- |
| Words dropped when media succeeds; partial failures silent | `Sources/LikeButtonHost/Host/BrowserRequestDispatcher.swift`, `Sources/LikeButtonHost/Host/MediaArchiveCoordinator.swift` | Fixed in `M0`: `SitePreservationPolicy` retains post prose alongside media for `keepsWords` sites and manual `.post` saves; partial failures queue retryables in supplement mode (`replacesPlaceholder: false`) and mark permanent failures + token-free Discord `mediaNotFetchedCount` immediately; replacement retries with mixed outcomes carry forward failures and reschedule remaining retryables against the newly saved anchor. |
| Permanent media failures lost on cold start | `Sources/LikeButtonCore/Storage/StoreCatalogCache.swift` | Fixed in `M0`: bumped to binary catalog schema `v5` persisting `mediaNotFetched`, `mediaNotFetchedKinds`, `mediaNotFetchedCount`, and `ExternalFileEntry.isOwnedRecord` (verified via direct `StoreCatalogCache.load` + corrupt-segment tests). |
| `withdraw` matches hand-placed links; `.url` lacks ULB metadata | `Sources/LikeButtonCore/Storage/ExternalReactionLedger.swift`, `Sources/LikeButtonCore/PlatformFS/LinkFile.swift` | Split in `M0` into `matchesSubject` vs. `isOwnedRecord`, and embedded `ULBRecordedAt`/`ULBExternalReaction`/provenance keys in `.url` files (Note: older ULB builds reject unknown `.url` keys; mixed-version readers must be handled via format capability tests, and full live capture-membership IDs complete withdrawal authority before `M3b`). |
| Reaction removal & preset `apply` risk trashing user folders | `Sources/LikeButtonCore/Storage/ReactionRepository.swift`, `Sources/LikeButtonCore/Storage/ItemRepository.swift`, `Sources/LikeButtonCore/Domain/ReactionSetChange.swift` | Hardened in `M0`: `.reaction-display.json` preserves unknown fields, fails closed on cloud-evicted/damaged reads, prevents `prepareReactions()` resurrection after detach, throws on unreadable `itemCount`, and requires `isPhysicallyEmpty` (inspecting hidden dotfiles/symlinks) before preset folder removal. |
| Queue overflow silent; `ctime` cancels upgrades; Windows identity zeroed | `Sources/LikeButtonHost/Host/PendingMediaQueue.swift`, `Sources/LikeButtonCore/Storage/ItemStore.swift`, `Sources/LikeButtonCore/Storage/StoreCodec.swift` | Hardened in `M0`: overflow (> 500) routes through `giveUp`; `PlaceholderFingerprint` ignores `ctimeNs`; `StoreCodec.fileFingerprint` uses `SnapshotEntryCache.FileFingerprint.of` (real `windows_file_fingerprint` volume/index on Windows). Durable operational persistence beyond cache files follows in `M1`/`M2`. |
| 2-part `ItemID`, silent export skips, single-root watcher & global cache pruning | `Sources/LikeButtonCore/Storage/ItemRepository.swift`, `Sources/LikeButtonCore/Storage/ItemExport.swift`, `Sources/LikeButtonCore/Storage/SnapshotEntryCache.swift`, `Sources/LikeButtonMacOS/Application/StoreWatcher.swift`, `Sources/LikeButtonCore/Pro/ProCapabilities.swift` | Addressed in `M2a` via typed `ItemLocator`, partitioned per-root cache ownership, explicit snapshot coverage contracts, root-capability authorization, and isolated I/O lanes. |
| Shared `LocalFileWorker`, NAS digesting, `share-storage` abort | `Sources/LikeButtonCore/PlatformFS/FileAvailability.swift`, `Sources/LikeButtonCore/Storage/ContentDigesting.swift` | Addressed in `M2a`–`M2b`: root-scoped I/O executors, disabled auto-digesting on external roots, per-volume grouping excluding `library` roots in `share-storage`. |
| Preview isolation & existing `FinderTagStore` | `Sources/LikeButtonMacOS/History/HistoryWindow.swift`, `Sources/LikeButtonMacOS/History/ThumbnailLoader.swift`, `Sources/LikeButtonCore/PlatformFS/FinderTags.swift` | Addressed in `M2a`–`M2b`: exclude `.html`/`.webarchive` from Quick Look and thumbnailers before library adoption; wire existing `FinderTagStore.readTagNames` into scan/search/Inspector. |

---

## 3. Milestone 0: Correctness & Safety Prerequisites (Core — Implemented Baseline + Hardening)

### Completed in Initial `M0` Slice
- **M0.1 (`SitePreservationPolicy` & Mixed-Outcome Convergence):** Single-source `SitePreservationPolicy` (accurate per-site caps including Pinterest = 1); text retained alongside media on X/Bluesky/Reddit and manual `.post` saves; partial failures queue retryables in supplement mode (`replacesPlaceholder: false`) and mark permanent failures immediately; replacement retries with mixed outcomes carry forward failures and reschedule pending siblings against the new anchor; all-failed mixed batches commit permanent rejections before rescheduling retryables; Discord partial failures record token-free `Provenance.mediaNotFetchedCount` alongside the message note without persisting signed URLs.
- **M0.2 (`StoreCatalogCache` v5):** Persists `mediaNotFetched`, `mediaNotFetchedKinds`, `mediaNotFetchedCount`, and `ExternalFileEntry.isOwnedRecord`, verified directly via `StoreCatalogCache.load` and checksum-corruption tests.
- **M0.3 (`ExternalReactionLedger` & `.url` Provenance):** Splits `matchesSubject` (deduplication) from `isOwnedRecord` (withdrawal), persists ownership in catalog v5, and embeds/parses `ULBRecordedAt` / `ULBExternalReaction` / provenance keys in `.url` shortcuts while still rejecting unknown keys.
- **M0.4 (`detachOnly` Fail-Closed & Physical Emptiness):** `.reaction-display.json` preserves unknown fields, fails closed when cloud-evicted or corrupt, writes `detached: true` on detach so `prepareReactions()` never resurrects detached folders, refuses item relocation out of `detachOnly` folders, makes `itemCount` throw on unreadable directories, and gates preset removal on raw-directory `isPhysicallyEmpty` (catching hidden dotfiles like `.env`/`.git`).
- **M0.5 (`PendingMediaQueue` & Fingerprints):** Queue overflow (> 500) routes evicted jobs through `giveUp`; `PlaceholderFingerprint` compares content identity without `ctimeNs`; `StoreCodec.fileFingerprint` uses native `windows_file_fingerprint` volume/file IDs on Windows.

### Remaining `M0` Convergence Items (Required Before `M3`)
- **Durable Capture Membership & Cross-Process Generation Protocol:** Introduce explicit `(captureID, memberID, reactionGeneration)` records so:
  - Cross-process `record` / `withdraw` / `retry` / `dismiss` / `replay` share one lock-validated generation ledger (closing multi-process race windows across Chromium host, Safari bridge, and macOS app),
  - `withdraw` checks live capture membership (never trashing imported historical records, independently duplicated copies, or ambiguous Bluesky collisions),
  - `PendingMediaQueue` pending intent and byte-budget exhaustion (4 MiB cap) live in durable operational storage rather than disposable caches (so cache rebuilds never erase unresolved downloads),
  - Additive typed capture summaries (`BrowserReply` summary counts + dispositions) flow into `M1` receipts without breaking v2 `ok`/`saved` clients, and
  - `MediaArchiveCoordinator` uses bounded backoff for offline/moving deferrals rather than zero-delay spin retries.

---

## 4. Milestone 1: Radical Capture and Custody Transparency (Core)

**Goal:** Surface truthful, evidence-backed visibility into *what* is saved, *when* (distinguishing source publication time, gesture time, local commit time, retry time, and replication time), *where*, and *how durably*.

### M1.1 Executable Preservation Contract Matrix & CLI Inspection
- Project `SitePreservationPolicy` (covering both site reactions and manual post capture) into:
  - `SiteRecordingSettingsView`: configured durability tier (**Local Media + Text**, **Local Images + Text**, **Local Image (1)**, **Link Only**), observed latest capture outcome, resolved in-store/mounted locations, and `site-checks.json` health.
  - `BrowserExtension` popup via `HostState`: durability tier and labels only (**never** host absolute filesystem paths).
  - CLI (`StoreCommand.names`): register `status` and `inspect` (never falling through to GUI launch on macOS) and return explicit unavailable counts (never collapsing thrown `itemCount` errors to `0` in `ModelContextServer` or Settings).

### M1.2 Privacy-Safe `CaptureReceiptLog` Across Every Producer & Incomplete Saves UI
- Emit structured capture events from a shared Core transaction boundary consumed by every producer (`BrowserRequestDispatcher`, `MediaArchiveCoordinator`, `CaptureController`, `StagedShareBatchSaving`, `ArchiveImportCoordinator`, `SafariWebExtensionBridge`, `iOS` Share/Safari extensions).
- **Strict projection schema:** Versioned bounded ring buffer (default 500 events, `FileLock`, atomic `0o600` outside the store, clearly labeled device-local; bulk imports write one summary event). Stores only `captureID`, `timestamp`, `method`/`externalReaction`, `reactionID`, `itemUUIDs`, `itemKind`, `byteCount`, fixed outcome/disposition enums, and sanitized error codes — **never** filenames, clipboard text, localized raw OS error strings, or Discord signed CDN tokens.
- **Store identity isolation:** Key durable receipts by verified `StoreID`; when `StoreID` is unresolved (copied, unreadable, or evicted store), keep activity strictly session-local rather than merging into another store's history via path hash. Resolve display names/paths live only on unique UUID match (reporting `ambiguous`, `offline`, `moved`, or `removed` distinctly).
- **Incomplete Saves view:** Union of durable unresolved retry jobs, items with non-empty `Provenance.mediaNotFetched`, and items with `Provenance.mediaNotFetchedCount > 0` (covering expired Discord attachments without URL leakage; Retry Now re-validates via `SafeFetch` and is omitted for Discord).
- Update [README.md](README.md) Privacy & Permission Model in lockstep.

### M1.3 Three-Class "Storage & Custody" Inspector
Present custody cleanly under three distinct classes (never promising Activity can be rebuilt from files):
1. **Canonical & Durable:** Primary store root, reaction folders, mounted `library`/`replica` roots (local vs. cloud-evicted counts, bytes), durable unresolved work.
2. **Durable Local Configuration:** `settings.json`, `known-stores.json`, `site-checks.json`, `reaction-rates.json`, host-local root bindings, Keychain labels (never secrets).
3. **Rebuildable / Disposable:** `StoreCatalogCache`, thumbnails, bounded Activity history, and discoverable Pro caches (`enrichment.sqlite`, shown even after license deactivation; provider cleanup invoked only through a supported maintenance hook).

---

## 5. Milestone 2: Root-Aware Foundation, Read-Only Adoption, and Verification Primitives (Core)

### M2a: Typed `ItemLocator`, Root Capabilities, Snapshot Coverage, and Preview Isolation
- **Typed `ItemLocator`:** Single parser/validator/builder enum with two explicit cases:
  - `.primary(reactionFolder, relativeComponents)` → `"<reactionFolder>/<relativeComponents...>"` (flat items unchanged),
  - `.mounted(reactionFolder, bindingID, relativeComponents)` → `"<reactionFolder>/.mount/<bindingID>/<relativeComponents...>"`, where `bindingID` is an immutable, never-reused, randomly assigned lowercase identifier (`[a-z0-9]{12}`, no ambiguity with dot-prefixed scans, safely rejected by older builds).
- **Centralized Core Root Capability Enforcement (`H4`):** Every Core write API (`ensureItemUUID`, `move`, `copy`, `remove`, `restore`, `repairImageProvenance`, `share-storage`, Finder-tag mirroring, `prepareExportDirectory`) checks resolved root capabilities first—making read-only `library` immutability impossible to bypass across any consumer.
- **Explicit Three-Identity Model (`H6`):** Separate:
  1. **Occurrence:** `(storeID, bindingID, exactRelativeSpelling)` — detects case/Unicode collisions before dictionary insertion and excludes ambiguous pairs from lookup/export/mutation until resolved.
  2. **Physical file version:** `(volumeIdentity, fileID, size, mtime, ctime)` — volume UUID on APFS/ext4/NTFS (or `(server, share, fsType)` on network mounts), preventing `st_dev` remount churn without conflating hard-linked occurrences.
  3. **Logical member:** `(captureID, memberID, itemUUID)`.
- **Partitioned Cache & Explicit Snapshot Coverage (`H5`):** Partition `StoreCatalogCache` ownership by `(rootBindingID, bindingGeneration)`. Every `StoreSnapshot` carries explicit per-root coverage (`current`, `scanning`, `stale`, `unavailable`, `denied`, `replaced`, `truncated`, `failed`) — never pruning entries for non-`current` roots and extending `StoreIndexing` / `ProCapabilities` with coverage & explicit removal sets before enabling mounted Pro indexing.
- **End-to-End I/O & Cloud Isolation (`H7`, `H8`):** Propagate root-scoped I/O executors outside the 4-thread `LocalFileWorker` pool; forbid foreign-root I/O while holding the primary store lock (10s POSIX timeout); enforce `IOPOL_MATERIALIZE_DATALESS_FILES_OFF` and Windows `FILE_ATTRIBUTE_OFFLINE` across every directory walk, read, thumbnail, export, and MCP call.
- **Explicit Per-Root Context Pack Consent (`H11`):** Existing Pro Context Packs remain strictly scoped to the primary store; attaching a `library` root never auto-expands an existing pack without an explicit `(storeID, reactionID, bindingID, bindingGeneration)` grant. Unscoped local `serve-mcp` requires explicit opt-in during adoption; MCP and `ItemExport` surface `unreadableFolders` / incomplete coverage and return non-zero on skipped canonical items.
- **Early Preview Isolation (`H15`):** Exclude `.html` and `.webarchive` from Quick Look (`QLPreviewPanel`) and system thumbnailers **in M2a**, before read-only library adoption can expose existing web archives in History.
- **Shared Button-Membership Projection:** Separate pinned button reactions (`Reaction.maximumCount = 9`) from unlimited **Archive-Only** buckets consistently across `ReactionCatalog`, `ReactionsView`, `ReactionSetChange`, `BrowserRequestDispatcher` menu/revision, and `iOS` Share Extension.

### M2b: Read-Only `library` Adoption, Bounded Recursion, Sidecar Overlays, and Finder Tags
- **Single Physical Library + Disjoint Logical Projections:** Solve the Adoption Wizard parent/child overlap cleanly: selecting an existing tree (e.g. `~/Archive/` with 300 subfolders and loose top-level files) mounts **one physical library root** with disjoint logical projections (selected subfolders, files-only top-level projection, optional links to button reactions) — avoiding 300 physical reaction folders, redundant walkers/watchers, and any overlap conflicts. Validate bidirectional ancestor `PlatformFileIdentity` overlap across all known stores, export dirs, and recovery dirs (refusing Windows UNC paths cleanly while supporting mapped drive letters).
- **Deterministic Bounded Recursion:** Single shared directory walker used by History, counts, export, diagnostics, and verification: `O_NOFOLLOW`, `(deviceID, inode)` cycle guard, configurable depth (default 8 with explicit `truncated` coverage—never silent), cross-platform package extension allowlist, and fallback dates using sidecar date or `min(creationDate, modificationDate)`. Disable auto-digesting (`ContentDigesting`) on external roots by default.
- **Read-Only Sidecar Overlays (`gallery-dl` / `yt-dlp`) & Finder Tags (`H10`):**
  - Probe `<fileName>.<ext>.json` → `<fileName>.json` → `<stem>.info.json` → `<stem>.json` (8 MiB file cap + aggregate scan budget + strict allowlisted scalar fields, distinguishing `webpage_url` from transient media `url`).
  - Track all candidate sidecar fingerprints (including higher-priority absence) in cache invalidation. Hide a sidecar only after positive format recognition and **unique** media association. Leave third-party companions untouched by default (explicit paired move/trash only).
  - Store imported metadata in an attributed `.sidecar` overlay: never used for Context Pack admission or `withdraw` ownership, never flattened into ULB's canonical record on move/copy/UUID backfill.
  - Wire existing `FinderTagStore.readTagNames(of:)` (`Sources/LikeButtonCore/PlatformFS/FinderTags.swift`) into scans, Inspector, and search.
- **Subject Stacking Safety (`H9`):** Keep `SubjectStack` strictly visual; default Delete targets only the selected save/files (never silently sweeping mixed stacks containing library items or user files).

### M2c: Streaming Raw-SHA-256 Verification & Portable `.ulb.json` Record Schema (Advanced Ahead of M3)
- **Versioned Checksum Manifests (`export --manifest` & `verify`):**
  - Distinct digests: exact stored-file raw SHA-256, logical ULB `ContentDigest`, companion integrity, and (when captured) original acquisition SHA-256.
  - Manifest records logical root IDs (independent of host-local paths), relative components, inclusion/filter scope, package member rules, byte lengths, and explicit excluded/unverifiable entries.
  - `verify` streams with before/after fingerprint validation and exits with four explicit statuses: `Verified` (0), `Changed` (corrupt/missing/unexpected), `Incomplete` (offline/evicted/unreadable/truncated/changed-during-read), and `Invalid` (malformed/unsupported/ambiguous).
- **Portable `<fileName>.ulb.json` Companion Schema:** Versioned schema (capture/member ID, dates, provenance, media kind, failed-member dispositions, media association, raw byte digest) with explicit conflict detection against xattr/embedded metadata (never silent overwrite) and joint filename-length budget allocation (`PortableFileName` 255-byte limit).

---

## 6. Milestone 3: Managed External Delivery (`M3a` Replication → `M3b` Opt-In Migration) (Core)

### M3a: Verified Replica Delivery (Default Delivery Mode)
- **Capability Probe:** Verify native atomic no-replace placement (`RENAME_EXCL` / `RENAME_NOREPLACE` or independently verified equivalent — **no** `O_CREAT|O_EXCL` rename-over-reservation fallback), stable volume/share identity, and native xattr vs. opt-in `.ulb.json` sidecar support. Filesystems failing the probe remain eligible as read-only `.library` roots.
- **Eligibility:** Defaults strictly to new, registered captures after binding activation (never auto-sweeping pre-existing reaction items without an explicit dry-run plan) once their durable capture-completeness state is terminal.
- **Managed Subdirectory / Registered Occurrence Scope:** Default to a dedicated managed subdirectory or explicitly registered occurrence set so mixed directories (e.g. an Obsidian vault) keep pre-existing user files untouched.
- **6-State Crash-Safe Transaction (`Prepared` → `Staged` → `Published` → `Source Retained` → `Committed` → `Reconciled`):** Uses durable operation IDs, raw SHA-256 verification, per-root `NSFileCoordinator` when ubiquitous, host-local temp-file cleanup journal (and watcher internal prefix), and explicit replica records — keeping the primary in-store copy canonical (preserving iCloud/iOS visibility, offline deduplication, and Scroll Rescue).

### M3b: Opt-In Destructive Migration & Recoverable Remote Removal
Unlocked only after `M3a` + durable primary-store lifecycle records are verified across APFS, exFAT, SMB, iCloud, Linux, and Windows:
- **Durable Primary-Store Lifecycle Records:** Small versioned files in the primary store retaining capture membership, delivery generation, destination binding, and withdrawal disposition after source retirement so offline drives, cache clears, and iOS never mistake a migrated capture for "never existed."
- **Safe Recovery Directory (Replacing Copy-to-Primary-Trash):** On volumes without reliable Trash (e.g. SMB, or Windows where Recycle Bin returns `nil`), move originals into a separately disclosed, non-evicted, quota-bounded durable recovery directory preserving relative hierarchy and explicit restore — otherwise disallow automatic remote deletion.
- **Continuity Across Moves:** Expose old-to-new occurrence mapping (`ItemLocator`, preserved `itemUUID`, old/new fingerprints, content digests) so `HistoryUndoStack` rebases inverses cleanly (preserving offline inverses as pending and verifying occurrence identity before reversal) and Pro `enrichment.sqlite` reconciles references without silent data loss or redundant re-indexing.

---

## 7. Milestone 4: Layouts, Interop, and Bounded Inert Web Capture (Core)

- **Optional Per-Bucket Write Layouts (new saves only):** `Flat` (default), `YYYY-MM/`, or `Site/` (auto-enabling bucket recursion with a mixed-version peer warning), plus Standard / `Date + Site ID` / `Preserve Original Filename` naming presets.
- **Bounded Inert HTML & WebArchive Text Extraction:** Route both search and Review/Inspector previews through one bounded, offline, script-stripping extraction pass (keeping `.webarchive` text-only; `.html` explicit-click capture as a bounded gesture respecting `NativeMessageFraming`'s 64 MiB incoming / 1 MiB outgoing limits with omitted-resource reporting).
- **External-Downloader Interop & CLI Filters:** Proper argument parser in `StoreCommand` for `export --incomplete`, `--link-only`, `--site <host>` (matching `Item.site` canonical host aliases); canonical `webpage_url` sidecar attribution enabling `SubjectKey` stacking of user-run `yt-dlp` `.mp4`/`.mkv`/`.webm` + `.info.json` onto `.webloc` links.
- **Open Research Avenue:** Format-native lossless metadata embedding (MP4/WebP/XMP) remains deferred—not permanently ruled out—until round-trip and failure-recovery evidence warrants it beyond `.ulb.json`.

---

## 8. Dependency Order and Verification Gates

```mermaid
flowchart LR
    M0["M0: Capture Policy + Catalog v5 + Ownership + detachOnly/Physical Empty + Durable Capture Membership"] --> M1["M1: Receipts + Custody 3-Class Inspector + CLI status/inspect"]
    M0 --> M2A["M2a: ItemLocator (.mount/id) + Root Capabilities + Coverage + I/O Isolation + Pack Consent + HTML Preview Exclusion"]
    M2A --> M2B["M2b: Read-Only library Projections + Safe Recursion + Sidecar Overlays + FinderTagStore"]
    M2A --> M2C["M2c: Streaming Raw-SHA-256 Manifest/Verify + Portable .ulb.json Schema"]
    M2B --> M3A["M3a: Verified Replica Delivery (Capability Probe + 6-State Transaction)"]
    M2C --> M3A
    M3A --> M3B["M3b: Opt-In Migration + Durable Lifecycle Records + Recovery Dir + Undo/Pro Continuity"]
    M2C --> M4["M4: Layouts + Inert HTML/WebArchive Extraction & Capture + CLI Filters"]
```

### Required Release Evidence
- **M0:** Mixed permanent/retryable convergence across replacement and append retries, direct `StoreCatalogCache.load` v5 + corrupt/v4 rejection, `detachOnly` fail-closed + non-resurrection + unknown-field preservation, physical hidden-dotfile protection, Windows native fingerprint, and cross-process generation tests.
- **M1:** Multi-producer receipts, unresolved-`StoreID` session isolation, zero filename/clipboard/Discord-token leakage, queue reconstruction, and 3-class custody view.
- **M2:** Before/after byte-and-metadata inventory proving zero writes to `library` roots; partial-snapshot coverage + stale-generation rejection; remount/denied/evicted root tests; Context Pack non-expansion; HTML/WebArchive Quick Look & thumbnailer exclusion; `verify` 4-state exit matrix (`Verified`/`Changed`/`Incomplete`/`Invalid`); 50k/100k mixed-root performance gates (including 2 MiB catalog segment pressure).
- **M3:** Crash-injection tests at every 6-state transaction boundary; real-volume matrix (APFS, exFAT, SMB/NAS, iCloud File Provider, Linux, Windows); offline withdrawal + re-like replay; undo rebase and Pro `StoreIndexing` continuity.
- **Cross-platform & iOS:** `Scripts/verify-macos.sh`, `Scripts/verify-linux.sh`, `Scripts/verify-windows.ps1`, plus explicit iOS qualification (`iOS/Tests/IOSShareAndBookmarkTests.swift`).
