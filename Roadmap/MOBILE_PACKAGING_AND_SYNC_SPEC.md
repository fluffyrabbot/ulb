# Mobile History Packaging & Sync Architecture Specification

> **Status:** Architectural specification (companion to [ARCHITECTURE_SEAMS.md](ARCHITECTURE_SEAMS.md) and **Memory Sync Hub**).  
> **Scope:** Cross-device recall, capture, triage, and durable provenance between macOS Finder vaults (`ItemStore`) and mobile/portable clients (iOS/iPadOS SwiftUI app, Apple Shortcut Share Sheet, offline PWA, and headless peers).

---

## 1. Purpose, Constraints & Core Decisions

Mobile access to a Universal Like Button store faces three structural constraints that break naïve folder-level mirroring:

1. **Extended-attribute stripping across consumer sync:** Cloud providers (iCloud Drive FileProvider, Dropbox, Syncthing defaults) frequently strip custom xattrs (`io.github.fluffyrabbot.universal-like-button.record`) and Apple `kMDItemWhereFroms` attributes during cross-OS or mobile transfers.
2. **Media weight vs. query utility:** Full-resolution videos and PNG screenshots dominate storage (tens of GB), while instant mobile search requires metadata, link targets, text bodies, and OCR (~0.2% of total bytes).
3. **Directory mutation races:** Direct folder moves, `.reaction-order` rewrites, or `.reaction.json` recreation from disconnected phones produce Finder conflict duplicates and accidental external-reaction stripping.

### Settled Architectural Decisions

| Topic | Decision | Rationale |
|---|---|---|
| **Desktop source of truth** | Finder reaction folders (`ItemStore`) remain canonical on macOS; sync artifacts never break human Finder browsing. | Preserves ULB's core zero-lock-in guarantee while keeping sync derived and rebuildable. |
| **Metadata serialization** | Canonical deterministic CBOR (`mesh-cbor` / RFC 8949) for `.ulb/` logs and manifests; UTF-8 JSON allowed strictly for OS Shortcut `Inbox/` drops. | Matches Memory Sync Hub's binary wire model for signed/hashed digests while letting Day-1 iOS Shortcuts emit plain JSON. |
| **Media thumb format** | 240px max-edge WebP (`lossy q=72`) inside a concatenated `thumbs.pack` blob indexed by byte offset. | Yields ~4–6 KB per thumbnail (~50 MB per 10,000 items) and replaces 10,000 random file reads with sequential offset reads. |
| **Conflict-free mobile writes** | Asymmetric CQRS: mobile never mutates reaction folders directly; it writes append-only ULID envelopes into `Inbox/`. | Eliminates iCloud/Syncthing move conflicts and lets macOS `InboxMaterializer` preserve native OS xattrs and index updates. |
| **Large-file mobile hydration** | Always sync events, metadata, FTS5/OCR text, and micro-thumbnails; hydrate originals `> 500 KB` on demand or per pinned reaction. | Keeps multi-year vaults fits-anywhere on mobile storage and battery without sacrificing search completeness. |
| **Offline-first transport** | Tier 1 works over AirDrop / file transfer (`.ulbpack`); Tier 2–3 over iCloud/Syncthing; Tier 4 over LAN Bonjour / Tailscale / Memory Sync Hub relay. | Each tier delivers standalone value without waiting on or mandating a hosted cloud account. |

---

## 2. Four-Tier Architecture Overview

```mermaid
flowchart LR
    Store["macOS Finder Vault\n(ItemStore + xattrs)"]
    SQLite["enrichment.sqlite\n(catalog_items + content_enrichments + ocr_fts)"]
    Ledger[".ulb/ledger.cbor\n(Portable Provenance Ledger)"]
    Capsule[".ulbpack Capsule\n(manifest + index.sqlite + thumbs.pack)"]
    Inbox["Inbox/\n(Append-only ULID captures & ops)"]
    Mobile["iOS / iPadOS / PWA\n(LikeButtonCore QueryService + Thumbs)"]
    Mesh["Memory Sync Hub\n(HLC mesh-cbor Log + 4 MB E2EE Packs)"]

    Store -->|"FileStatFingerprint + ctime"| SQLite
    Store <-->|"Heal stripped xattrs"| Ledger
    SQLite -->|"ulb pack-mobile"| Capsule
    Capsule -->|"AirDrop / offline read"| Mobile
    Mobile -->|"Share Sheet Shortcut / App"| Inbox
    Inbox -->|"Path-aware StoreWatcher -> InboxMaterializer"| Store
    Store <-->|"LAN / Tailscale / Relay"| Mesh
    Mesh <-->|"Delta frames + lazy blob fetch"| Mobile
```

---

## 3. Tier 1 — Pocket Archive Capsule (`.ulbpack`)

A `.ulbpack` capsule is a self-contained, read-only portable snapshot generated from `ItemStore` + `SQLiteEnrichmentStore` via `like-button-host pack-mobile` (and future GUI export).

### 3.1 Container Layout

Stored either as an Apple/POSIX bundle directory (`MyVault.ulbpack/`) or an uncompressed ZIP archive with `.ulbpack` extension (so StoreKit/Files/browsers open without extraction):

```text
Archive.ulbpack/
├── manifest.cbor          # Version, store_id, generated_at_ms, query_scope, item_count, sha256 checksums
├── index.sqlite           # Self-contained SQLite (DELETE journal mode for read-only transport, FTS5 enabled)
├── thumbs.pack            # Concatenated 240px WebP thumbnails sorted by (capture_date_ms DESC)
└── blobs/                 # Optional: present only when --pin-originals or --include-media is requested
    └── <sha256[0..1]>/<sha256>
```

### 3.2 `index.sqlite` Capsule Schema

Built directly as a portable projection of [SQLiteEnrichmentStore.swift](file:///Users/fluffypro/apps/ulb/Sources/LikeButtonCore/Enrichment/SQLiteEnrichmentStore.swift) (`journal_mode = DELETE`, vacuumed cleanly before distribution so `-wal`/`-shm` sidecars are absent):

- **`reactions`**: `(reaction_id TEXT PRIMARY KEY, title TEXT NOT NULL, emoji TEXT, icon_name TEXT NOT NULL, icon_tint TEXT NOT NULL, is_external INTEGER NOT NULL, sort_order INTEGER NOT NULL)`
- **`reaction_groups`**: `(group_id TEXT PRIMARY KEY, members_json TEXT NOT NULL)`
- **`items`**: `(relative_path TEXT PRIMARY KEY, reaction_id TEXT NOT NULL, kind TEXT NOT NULL, capture_date_ms INTEGER NOT NULL, title TEXT, page_title TEXT, site TEXT, source_url TEXT, page_url TEXT, link_url TEXT, text_body TEXT, application_name TEXT, external_reaction TEXT, external_subject_key TEXT, method TEXT, file_size INTEGER, content_hash TEXT, thumb_offset INTEGER, thumb_length INTEGER)`
- **`items_fts` (`fts5`)**: indexes `(relative_path UNINDEXED, title, page_title, site, application_name, url_text, text_body, ocr_text)` using `unicode61 remove_diacritics 2`.
- **`blobs`** *(when `blobs/` is populated)*: `(content_hash TEXT PRIMARY KEY, relative_blob_path TEXT NOT NULL, media_type TEXT NOT NULL, byte_count INTEGER NOT NULL)`

### 3.3 Query-Scoped Packaging & Subsets

`pack-mobile` reuses `ItemQuery` + `QueryService` in `LikeButtonCore` so users can package either their whole index or curated subsets (e.g., all items under `📚 Reading`, last year of `github-star`, or everything matching a site) for trips, offline reading, or device transfer.

---

## 4. Tier 2 — Asymmetric CQRS `Inbox/` Drop-Log & `InboxMaterializer`

### 4.1 Directory Convention inside Store Root

Two ignored top-level subtrees inside the synced store root allow uncoordinated appends from mobile without corrupting Finder folders:

- `Inbox/captures/`: new mobile captures waiting to be materialized on macOS.
- `Inbox/ops/`: lightweight mobile triage intents (`move`, `trash`, `create_reaction`).

*(Hidden staging names remain `.incoming/`, `.preparing`, `.moving`; `Inbox/` is intentionally user-visible and ignored by `ItemStore.snapshot()` unless invoked by `InboxMaterializer`.)*

### 4.2 Envelope Formats

Every file uses a monotonic lexicographic **ULID** filename (`01JFXYZ...`) so parallel captures from multiple phones never collide:

1. **Capture Envelope (`Inbox/captures/<ulid>.json` or `.cbor`):**
   ```json
   {
     "version": 1,
     "id": "01JFXYZ...",
     "createdAtMs": 1800000000000,
     "reactionHint": "read-later",
     "kind": "link",
     "url": "https://example.com/article",
     "title": "Article Title",
     "text": null,
     "pageURL": "https://example.com/article",
     "pageTitle": "Article Title",
     "attachmentFileName": null,
     "sourceApplication": "Mobile Share Sheet"
   }
   ```
   - **Zero-App Day-1 iOS Integration:** A macOS/iOS Apple Shortcut targeting iCloud Drive writes `<ulid>.json` (and optional image file `<ulid>.jpg`) straight into `Inbox/captures/` without requiring an installed iOS binary.

2. **Triage Operation Envelope (`Inbox/ops/<ulid>.cbor`):**
   - `op`: `"move"` (`itemID`, `targetReactionID`, `baseContentHash`) | `"trash"` (`itemID`, `baseContentHash`) | `"create_reaction"` (`title`, `emoji`, `icon`).

### 4.3 `InboxMaterializer` Execution Flow

1. `StoreWatcher` (which now delivers store-relative paths in [StoreWatcher.swift](file:///Users/fluffypro/apps/ulb/Sources/LikeButtonMacOS/Application/StoreWatcher.swift)) detects paths prefixed with `Inbox/`.
2. `InboxMaterializer` waits briefly for paired `attachmentFileName` arrival, acquires `StoreLock`, validates URL schemes (`http`/`https`) and relative attachment paths (no traversal), and writes items into target reaction folders via `ItemRepository` + native OS extended attributes.
3. Consumed envelopes are removed (or moved to a short-lived local cache ring for idempotency tracking using `id`), preventing replay on sync lag, and `EnrichmentPipeline` indexes the new file immediately.

---

## 5. Tier 3 — Xattr-Immune `.ulb/ledger.cbor` & Evicted Cloud File Safety

### 5.1 Self-Healing Provenance Ledger (`.ulb/ledger.cbor`)

- Hidden directory `.ulb/` inside `rootDirectory` holds an append-only, periodically compacted **CBOR provenance ledger** (`ledger.cbor`) mapping `(normalized_relative_path, content_hash)` → `(capture_date_ms, Provenance)`.
- **Dual-write & auto-heal:**
  - Whenever macOS saves, moves, or copies an item, `StoreCodec` writes the native OS xattr AND appends an entry to `.ulb/ledger.cbor`.
  - Optional format-native provenance (PNG `iTXt` chunk / JPEG & WebP XMP `UserComment` / Finder `.webloc` keys) embeds `Record` JSON inside media bytes when enabled in sync mode.
  - When `ItemRepository.itemEntry(...)` reads a file whose OS xattr is missing (`StoreCodec.readRecord(of:) == nil`), it checks `.ulb/ledger.cbor` (matching by `relativePath` or `contentHash`) and lazily restores the OS xattr + in-memory `Provenance`, recovering `captureDate`, `sourceURL`, `pageURL`, and `externalReaction` automatically.

### 5.2 Evicted `.icloud` & Dataless File Safety

To harden [DirectoryEntries.swift](file:///Users/fluffypro/apps/ulb/Sources/LikeButtonCore/PlatformFS/DirectoryEntries.swift) and [ReactionRepository.swift](file:///Users/fluffypro/apps/ulb/Sources/LikeButtonCore/Storage/ReactionRepository.swift) before enabling iCloud Drive stores:

- Add `Item.CloudState` (`.local`, `.evictedPlaceholder`, `.downloading`) inspecting `.isUbiquitousItemKey`, `.ubiquitousItemDownloadingStatusKey`, and Darwin `SF_DATALESS`.
- Preserve `..reaction.json.icloud`, `..reaction-order.icloud`, and `..reaction-groups.icloud`: `prepareReactions()` MUST request download of tiny control files and abort/defer rather than overwriting missing-looking folder records with new UUIDs.
- Never open contents of dataless/placeholder media files during `StoreSnapshot` or `EnrichmentPipeline`; derive `ItemKind`, title, and filename metadata from placeholder filename + ledger/xattr until hydrated locally.

---

## 6. Tier 4 — Memory Sync Hub E2EE Mesh & LAN/Tailscale Delta Sync

Unifies ULB with the `mesh-cbor` / HLC replication model used across Memory Sync Hub clients:

### 6.1 Logical HLC Event Stream vs. Content-Addressed Pack Blobs

| Stream | Format | Typical Size | Sync Policy |
|---|---|---|---|
| **Event Log (`events/*.cbor`)** | Length-prefixed `mesh-cbor` records signed/encrypted per identity (`HlcTimestamp`, `ActorID`, `Event`) | `~150–400 bytes/event` | Always synced across all desktop and mobile nodes. |
| **Thumbnails (`packs/thumbs/*.pack`)** | Concatenated 240px WebP frames sealed into `<= 4 MB` encrypted pack segments | `~50 MB per 10k images` | Always synced to mobile (bounded LRU cap configurable). |
| **Originals (`packs/blobs/*.pack`)** | `<= 4 MB` BLAKE3/SHA-256 content-addressed chunks referencing `content_hash` | Full original bytes | Always on desktop/NAS; on-demand or per-reaction pin on mobile. |

Logical event types map 1-to-1 to `ItemStore` transitions:
- `ItemSaved(itemUID, contentHash, reactionID, payloadSummary, provenance, captureDateMs)`
- `ItemMoved(itemUID, targetReactionID, folderNameHint)` *(120-byte delta — zero media re-transfer)*
- `ItemRemoved(itemUID)`
- `ReactionUpdated(reactionID, title, emoji, icon, sortOrder, externalIdentifier)`
- `EnrichmentAdded(contentHash, stage, version, textContent)` *(desktop OCR / transcripts sync straight to mobile FTS5 without running heavy inference on phone battery)*

### 6.2 Local Peer Sync Endpoint (`like-button-host sync-serve`)

- `LikeButtonCore` compiles for `.iOS(.v17)` cleanly once POSIX file identity and SQLite WAL modules already active on Darwin are included under iOS targets in [Package.swift](file:///Users/fluffypro/apps/ulb/Package.swift), letting iOS import `Item`, `ItemQuery`, `QueryService`, `SessionClustering`, `SearchTextFolding`, and `SQLiteEnrichmentStore` verbatim.
- `like-button-host` (or in-process macOS companion service) advertises `_ulb._tcp` over Bonjour (mDNS) and binds cleanly on Tailscale interfaces with mutual-auth pairing tokens:
  - `GET /v1/delta?since_hlc=...` → streams `mesh-cbor` events + newly indexed OCR rows.
  - `GET /v1/thumbs/<content_hash>` → serves cached 240px WebP thumbnail bytes.
  - `GET /v1/blobs/<content_hash>` → serves range-capable full-resolution media on demand.
  - `POST /v1/inbox` → accepts signed mobile `Capture` or triage `Op` envelopes directly without waiting for cloud drive propagation.

---

## 7. Dependency-Ordered Milestones

1. **Stage M1 — Sync-Safe Vault Foundation (Desktop + Day-1 Shortcut):**
   - Implement `Item.CloudState` (`.icloud` / `SF_DATALESS` awareness and control-file protection in `ReactionRepository` + `DirectoryEntries`).
   - Implement `.ulb/ledger.cbor` dual-write & xattr auto-healing in `ItemRepository` / `StoreCodec`.
   - Ship `InboxMaterializer` in `LikeButtonCore` wired to path-aware `StoreWatcher` + documented Day-1 Apple Shortcut JSON drop template.
2. **Stage M2 — `.ulbpack` Pocket Compiler & Shared `LikeButtonCore` iOS Target:**
   - Add `like-button-host pack-mobile` exporting `manifest.cbor`, vacuumed `index.sqlite` (FTS5 + OCR), and 240px `thumbs.pack`.
   - Add `.iOS(.v17)` platform declaration to [Package.swift](file:///Users/fluffypro/apps/ulb/Package.swift) and verify `LikeButtonCoreTests` on iOS Simulator.
3. **Stage M3 — Native iOS / iPadOS Companion & LAN/Tailscale Sync:**
   - Ship SwiftUI Pocket History Browser (`QueryService` + `thumbs.pack`), iOS Share Sheet Extension writing `Inbox/captures/`, and swipe triage writing `Inbox/ops/`.
   - Add Bonjour/Tailscale incremental delta sync (`sync-serve`) for sub-second home/VPN transfers.
4. **Stage M4 — Full Memory Sync Hub `mesh-cbor` Fabric:**
   - Connect ULB nodes to `mesh-identity` + E2EE `mesh-cbor` event replication and 4 MB content-addressed `.pack` blob relays.
