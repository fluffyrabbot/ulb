# Discord Integration Architecture and Design

> **Status: Shipped.** Milestones 1–3 are implemented in the repository; this document is retained as the architecture and security-constraints reference.

This specification defines how Universal Like Button (`ulb`) integrates with Discord across three dependency-ordered milestones while preserving plain-folder storage, zero hosted infrastructure, explicit user gestures, and the open-core posture declared in [docs/business-posture.md](docs/business-posture.md).

## 1. Governing Invariants and Commercial Boundary

Every Discord capability in this specification obeys six non-negotiable constraints from [ARCHITECTURE.md](ARCHITECTURE.md), [CAPTURE_BAR_ARCHITECTURE.md](CAPTURE_BAR_ARCHITECTURE.md), [RELEASE.md](RELEASE.md), and [docs/business-posture.md](docs/business-posture.md):

1. **Plain Finder folders remain the sole canonical store:** Discord is an edge input or an explicit outbound destination, never a database, sync authority, or mirror target.
2. **Zero backend accounts and `cost_class: zero-local`:** No hosted Discord bot, OAuth application server, or cloud relay is operated by Memory Sync Hub LLC. All network traffic goes directly from the user's machine to Discord endpoints through `SafeFetch`.
3. **Explicit user gestures only:** Capturing from Discord requires a trusted user click, drag, paste, Service invocation, or offline archive file import. Outbound posting requires either an explicit previewed Send action or a drop onto a visibly badged, store-scoped outbound reaction. No background channel polling or passive scraping exists.
4. **Strict custody boundaries for secrets and ephemeral tokens:**
   - Webhook URLs and tokens live exclusively in the macOS login keychain (never in `settings.json`, never inside Finder store folders, never in `.reaction.json`, never in `export` or `serve-mcp`, and never passed via subprocess `argv`).
   - Signed Discord attachment tokens (`ex`, `is`, `hm`) exist strictly in memory during an active fetch and are never persisted to Finder files, `.webloc`/`.url` targets, extended attributes, PNG `iTXt` / JPEG `COM` chunks, `PendingMediaQueue` disk JSON, JSONL `export`, or MCP output.
   - Outbound media uploads strip embedded ULB provenance chunks (`iTXt` / `COM`) before leaving the machine so private capture context (such as DM permalinks, source applications, or page titles) cannot leak inside image bytes.
5. **Truthful privacy disclosures:** Enabling outbound Discord webhooks changes the app's network boundary; [docs/index.html](docs/index.html), [README.md](README.md), [RELEASE.md](RELEASE.md), and Chrome Web Store user-data disclosures must be updated in lockstep before release.
6. **Open-core scope:** All three milestones ship in the MIT / GPL-3.0-only open-core repository with zero `ProCapabilities` gating.

## 2. System Overview

```mermaid
flowchart TD
    DiscordWeb["Discord Web (discord.com)"] --> Ext["BrowserExtension (discordReactions.js + captureBar.js)"]
    DiscordApp["Discord Desktop App (Electron)"] --> MacIntake["LikeButtonMacOS (CaptureController + ServicesShareAdapter)"]
    DiscordExport["Discord Data Package / Channel JSON"] --> Importer["LikeButtonCore (ArchiveImporter + ArchiveImportCoordinator)"]

    Ext --> Host["LikeButtonHost (NativeMessagingHost + MediaDownloader)"]
    MacIntake --> Prep["Shared Async DiscordMediaPreparation (SafeFetch)"]
    Importer --> Core["LikeButtonCore (DiscordAddress)"]

    Host --> Store["Plain Folder Store (Finder + Lossless PNG/JPEG Provenance)"]
    Prep --> Store
    Core --> Store

    Store --> UI["History / Review / ReactionPanel"]
    UI --> Digest["SessionDigestFormatter (Visible Sitting Items)"]
    UI --> Sanitizer["Outbound Share Copy (ULB Metadata Stripped)"]
    Sanitizer --> WebhookClient["SafeFetch DiscordWebhookClient (POST, wait=true, no redirects)"]
    Keychain["macOS Login Keychain (GUI-Only Webhook Secrets)"] --> WebhookClient
    WebhookClient --> DiscordChannel["Discord Channel / Thread Webhook"]
```

---

## 3. Milestone 1: Capture and Anti-Link-Rot

Discord attachment URLs (`cdn.discordapp.com/attachments/...` and `media.discordapp.net/attachments/...`) carry time-limited signed query parameters (`ex`, `is`, `hm`) that expire within roughly a day. Milestone 1 ships in two ordered sub-stages: **M1A** (core domain model, explicit Discord Web pointer capture, desktop attachment rescue, and offline archive import) followed by **M1B** (opt-in trigger-emoji reaction watching gated on a live Discord Web DOM trace).

### 3.1 Discord Address Model, Signed URLs, and Typed Fetch Results (`LikeButtonCore` + `LikeButtonHost`)

Add `DiscordAddress` in `Sources/LikeButtonCore/Domain/DiscordAddress.swift` and extend `ExternalReaction`, `ExternalSiteDescriptor`, and `MediaDownloader`:

- **Canonical message permalink:**
  - Accepts `discord.com`, `ptb.discord.com`, `canary.discord.com`, and legacy `discordapp.com` and normalizes the host to `discord.com`.
  - Matches `/channels/<guild_or_@me>/<channel_snowflake>/<message_snowflake>` where snowflakes are 17–20 ASCII digits (stored as strings, never floating-point numbers) and `<guild_or_@me>` is either a snowflake or `@me`.
  - Exposes `isDirectMessage: Bool` (`guild == "@me"`).
  - Canonical `ExternalReaction.Subject`:
    - `address`: `https://discord.com/channels/<guild_or_@me>/<channel_snowflake>/<message_snowflake>`
    - `key`: `<channel_snowflake>/<message_snowflake>` (used identically across browser capture and offline import; indexed after folder stat reconciliation in `ExternalReactionLedger`).
- **Separation of fetch URL, durable provenance, and fallback target:**
  - Represent Discord media captures with four distinct fields rather than reusing one URL across fetch, provenance, and fallback:
    1. `fetchCandidates: [URL]` (memory-only, never serialized to disk): the exact issued URL from Discord (retaining all query parameters including `ex`, `is`, `hm`, and any unknown parameters), plus—only when the issued URL is on `media.discordapp.net/attachments/...` and no direct `cdn.discordapp.com` URL was supplied—an optional primary full-resolution candidate on `cdn.discordapp.com` preserving the exact path and non-resize query parameters. Because Discord does not publish a formal host-rewrite guarantee, fall back to the exact issued `media.discordapp.net` URL on `403`/`404` (never immediately retrying across hosts on `429`).
    2. `expiryDate: Date?`: parsed from the hex Unix timestamp in `ex` (when present) to reject already-expired URLs before attempting a fetch and to bound any in-memory retry.
    3. `durableSourceURL: URL`: the attachment URL with `ex`, `is`, and `hm` (and proxy resize keys) stripped—suitable strictly as provenance metadata (`Provenance.sourceURL`), never written as a clickable `.webloc`/`.url` shortcut target.
    4. `messagePermalink: URL?`: the canonical `https://discord.com/channels/...` URL when known, stored as `Provenance.pageURL` and used as the sole durable `.webloc`/`.url` fallback if media download fails.
  - **Memory-only signed-URL rule (zero disk leakage):**
    - Failed Discord attachment fetches are **never** serialized into `PendingMediaQueue` JSON on disk, and signed attachment URLs are **never** written into `.webloc`/`.url` files, extended attributes, PNG `iTXt` / JPEG `COM` chunks, `export`, or `serve-mcp`.
    - When a message permalink is known and media download fails, save the durable permalink (and any message text) with a visible failed-attachment note so the user can recapture if needed.
    - When only a bare desktop CDN URL was dropped/pasted (no message permalink) and download fails after a single bounded in-memory retry before `ex`, fail loud with a recoverable capture error asking the user to supply a fresh copy—never saving a broken or secret-bearing `.webloc`.
- **Typed `MediaDownloadResult`:**
  - Extend `MediaDownloader` with a typed result (`case downloaded(DownloadedMedia)`, `case httpError(Int)`, `case expired`, `case sizeExceeded`, `case invalidFormat`, `case transportError`) while keeping existing callers clean, so Discord's host fallback (`403`/`404` only, not `429` or oversize) is exact.
  - **Cross-platform `argv` custody (`SafeHTTPTransport`):** On Linux and Windows, `CurlPinnedTransport` must pass signed Discord attachment URLs via `curl --config -` over a private stdin pipe rather than `process.arguments`, keeping `ex`/`is`/`hm` tokens out of OS process tables while preserving `--connect-to`, `--noproxy *`, and TLS SNI verification.
- **External reaction model (`ExternalReaction.swift` & `ExternalSiteDescriptor.swift`):**
  - Add `ExternalReaction.Site.discord` (`rawValue: "discord"`, `name: "Discord"`).
  - Add `ExternalReaction.saveOnDiscord = "discord-save"` (`gesture: .save`, default emoji `📎`, default folder `📎 Saved on Discord`, icon `ReactionIcon(name: "brand-discord", tint: .indigo)`).
  - `brand-discord` already exists in `Sources/LikeButtonCore/Resources/TablerIcons/tabler-icons.json`; add it to `Sources/LikeButtonScriptGenerator/ScriptGenerator.swift` where rendered on the documentation site and regenerate `docs/tablerIconPaths.js`.
  - Add `ExternalSiteDescriptor` for `.discord`:
    - `keepsWords: true`
    - `mediaRules`:
      - `MediaRule(media: .image, host: "cdn.discordapp.com", pathPrefix: "/attachments/")`
      - `MediaRule(media: .video, host: "cdn.discordapp.com", pathPrefix: "/attachments/")`
      - `MediaRule(media: .image, host: "media.discordapp.net", pathPrefix: "/attachments/")`
      - `MediaRule(media: .video, host: "media.discordapp.net", pathPrefix: "/attachments/")`

### 3.2 Browser Extension: Discord Web (M1A Explicit Capture, M1B Trigger-Emoji Watching)

Discord becomes the 7th statically bundled site in `BrowserExtension/`, with explicit pointer capture shipping first (M1A) and trigger-emoji watching gated on a live Discord Web DOM trace (M1B).

- **Manifest & permission contract (`BrowserExtension/manifest.json`):**
  - Add `"https://discord.com/*"` to `content_scripts` (`["siteScriptCommon.js", "reactionWatcher.js", "discordReactions.js", "captureDetectors.js", "captureBar.js"]`, `run_at: "document_start"`) and to `host_permissions` specifically to support programmatic reinjection into already-open Discord tabs on extension update (`background.js`).
  - Set `"incognito": "not_allowed"` in `manifest.json` (in addition to retaining the existing worker-side incognito rejection) so the no-incognito privacy promise is enforced literally by the browser.
  - Shorten `"description"` (currently 129 of 132 characters) to a concise functional description (e.g. `"Save images, videos, links, text, pages, and reactions from supported sites directly into local folders."`, 104 characters) while keeping the full 7-site list in the Chrome Web Store listing, satisfying `Scripts/package-extension.mjs`.
  - **Origin coverage matrix:** `https://discord.com/*` receives the full Tier-1 extractor and (in M1B) trigger-emoji watching. `ptb.discord.com` and `canary.discord.com` receive generic pointer capture only when `All sites` (`optional_host_permissions`) or `activeTab` (`⌃⇧L`) is invoked—no static `host_permissions` expansion for pre-release hosts.
- **M1A — Tier-1 pointer capture extractor (`globalThis.universalLikeButtonSiteExtractors.discord`):**
  - Extracts from the right-clicked Discord message container without scanning unclicked rows:
    1. **Attachment media (`image` / `video`):** Extracts the exact issued `cdn.discordapp.com` / `media.discordapp.net` URL, message permalink (`https://discord.com/channels/<guild>/<channel>/<message>`), author, and channel/server title.
    2. **Message post (`post`):** Captures message transcript (including code blocks and quoted replies), up to 4 media descriptors (`media`), author, timestamp, and permalink.
    3. **Link / Embed card (`link`):** Extracts external destination URL + embed title/description with the Discord message permalink as `pageURL`.
  - **Required `protocol.js` and `BrowserRequestDispatcher` extensions:**
    - Extend `protocol.js` candidate validation and `save` request construction so Tier-1 candidates (`image`, `video`, `link`, `post`) can supply a validated per-candidate `pageURL` (the message permalink) instead of having `protocol.js` overwrite `pageURL` with the channel tab URL or reject the candidate.
    - Fix `BrowserRequestDispatcher` `post` saving for Discord messages so **"Save message"** preserves the message transcript (`.txt` with permalink provenance) alongside downloaded attachments rather than dropping prose when an attachment succeeds, and tracks each attachment outcome individually instead of abandoning failed siblings after the first success.
  - Respects `CaptureBarConfiguration` editable-target guards (`[role="textbox"]`, Discord's Slate composer).
- **M1B — Opt-in trigger-emoji watcher (`discordReactions.js` + `reactionWatcher.js`):**
  - **Upgrade & enablement posture:** `discord-save` is **off by default on upgrades** from existing installations (added to `excludedExternalReactions` during migration if `recordsExternalReactions` was already enabled without Discord), and first-time enablement in Settings → Browser (and in the extension popup for Linux/Windows users) displays an explicit notice that clicking the trigger emoji adds a visible reaction on Discord.
  - **Trigger emoji configuration:** Default `🔖` (`HostSettings.discordSaveEmoji`, NFC-normalized, mirrored in `HostState` and `chrome.storage.local`). Documented trigger-change rule: changing `discordSaveEmoji` affects future clicks only; previously archived items in `🔖 Saved on Discord` remain untouched and can still be managed in History/Review.
  - **Two-step detached-picker & last-pill withdrawal handling:**
    - Because `reactionWatcher.js`'s single-control `follow(control, gesture)` misses both (a) adding a first-time `🔖` through Discord's portaled emoji picker popover (where the picker item is detached from the message DOM node) and (b) removing the last `🔖` pill (where the pill unmounts before `resolveControl()` can read `false`), `discordReactions.js` implements a bounded Discord interaction state machine:
      - *Inline pill toggle:* Binds the trusted click to `(channelId, messageId)` and settles against the pill's active state **or** the absence of that pill inside a verified, still-mounted message node matching the same `(channelId, messageId)` (distinguishing real removal from virtualized row unmount).
      - *Detached emoji picker add:* Binds a trusted click on a message's "Add Reaction" / quick-react opener to `(channelId, messageId)` with a short timeout (15 seconds); cancels immediately on Escape, backdrop dismiss, channel navigation, or row recycling; accepts a trusted trigger-emoji selection only from that active picker; and verifies the current user's active pill state on the same mounted `(channelId, messageId)` before emitting `{ type: "external-reaction", externalReaction: "discord-save", given: true, ... }`.
    - Gate M1B code on a live Discord Web DOM trace and fixture tests covering first-add via picker, inline toggle on/off, last-pill removal, quick-react bar, picker cancel, and virtualized row recycling.
  - **DM exclusion, counting suppression, and concurrency safety:**
    - `HostSettings.discordIncludeDirectMessages` defaults to `false`, mirrored to `HostState` and enforced **both** in `discordReactions.js` (before extracting any text) **and** in `BrowserRequestDispatcher` against the parsed canonical `DiscordAddress.isDirectMessage` (rejecting DM external-reaction events when disabled, while keeping explicit right-click capture as a deliberate user command).
    - `pageCopy.js` clipboard-origin attribution explicitly excludes `discord.com/channels/@me/` URLs and titles unless `discordIncludeDirectMessages` is enabled.
    - Add an explicit `supportsSeenCounting: false` adapter capability checked by `reactionWatcher.js` so Discord emits neither post-impression counts nor `REACTION_COUNTED_MESSAGE_TYPE` events.
    - Serialize `record-external-reaction` and `withdraw-external-reaction` per `(externalReaction, subjectKey)` in `NativeMessagingHost` (or invalidate in-flight media downloads when a newer withdrawal arrives for the same key) so a slow media fetch can never commit after a fast withdrawal.

### 3.3 Native Discord Desktop Drop, Paste, and Services Rescue (`LikeButtonMacOS` + `LikeButtonHost`)

Electron Discord supplies different pasteboard representations depending on the gesture:

| User Gesture in Discord Desktop | Representations Reaching ULB | Handling Contract |
| --- | --- | --- |
| **Drag image** | Local file URL, promised file (`NSFilePromiseReceiver`), or image bytes; may carry a companion signed CDN URL | Preserve delivered file/image bytes directly; strip `ex`/`is`/`hm` from any companion Discord provenance URL across **all** capture kinds (not just `.link`). |
| **Copy Image** | Image bytes (TIFF converted to PNG by `PasteboardReader`), occasionally with companion URL | Keep durable PNG bytes; strip any companion Discord CDN signature tokens from provenance. Do not claim original animation or message permalink when not supplied. |
| **Copy Media Link** | `.link` containing signed `cdn.discordapp.com` or `media.discordapp.net` URL (no message permalink) | Primary rescue path: download real image/video bytes immediately in memory via `SafeFetch`; store stripped `durableSourceURL` in provenance; fail loud if download fails rather than saving an expiring `.webloc`. |
| **Copy Message Link** (+ optional selected text) | `.link` (`https://discord.com/channels/...`) and/or plain text | Normalize canonical permalink; preserve full copied message text (do not truncate prose into a title-only `.webloc` when substantial text accompanies the permalink). |

- **Unified async preparation seam:**
  - Snapshot `(store, reaction, method, pasteboardCaptures, promisedFiles, sourceApplication)` synchronously at gesture time before AppKit drag/Services callbacks return.
  - Route both `CaptureController` (drag/drop and clipboard) and `ServicesShareAdapter` (macOS Services) through a single async `DiscordMediaPreparation` step that keeps promised files alive until commit, rescues bare signed Discord media URLs through `MediaDownloader`, strips `ex`/`is`/`hm` from all companion provenance, and preserves per-item failure reporting and clipboard change-count deduplication.
  - **Honest application attribution:** Preserve `SourceApplication` when supplied by drag frontmost-app or opted-in `ClipboardOriginController`, and leave it unset (rather than fabricating `"Discord"`) when macOS Services provides no source app—relying on canonical `discord.com` `pageURL` for History's **Group by Site** view.
  - **Pre-implementation gate:** Record sanitized macOS pasteboard type inventories from Discord Stable across all four gestures (including promise-plus-URL drags) before expanding support claims to PTB or Canary.

### 3.4 Offline Discord Archive Importer (`LikeButtonCore` + `LikeButtonMacOS`)

Extend `ArchiveImportFormat` in [ImportTypes.swift](Sources/LikeButtonCore/Import/ImportTypes.swift), `ArchiveImporter` in [ArchiveImporters.swift](Sources/LikeButtonCore/Import/ArchiveImporters.swift), and [ArchiveImportCoordinator.swift](Sources/LikeButtonCore/Import/ArchiveImportCoordinator.swift):

- **Format case:** `ArchiveImportFormat.discordArchiveJSON` (`title: "Discord Channel Export"`).
- **Supported archive producers (labeled distinctly in UI):**
  1. **Official Discord Data Package channel directory (user's own sent messages):** Accepts a channel directory (`Messages/c<channel_id>/`) containing `messages.json` + sibling `channel.json` (and optional parent `Messages/index.json`) so guild/channel identity is verified rather than guessed. Explicitly detects legacy `messages.csv` and parses it or surfaces a clear format notice without misparsing. Never fabricates a guild permalink from an isolated `messages.json` lacking channel/guild metadata.
  2. **Third-party single-channel JSON export (e.g. DiscordChatExporter, may include other authors' messages):** Parses `{ channel: { id, name }, guild?: { id, name }, messages: [...] }` with author attribution preserved in message text.
- **Required `ArchiveImportCoordinator` & `ImportDeduplicator` extensions:**
  - Allow ordinary `.archiveImport` entries to specify an **explicit target reaction folder** (chosen in the import preview, or a newly created folder named after the exported channel) and to save `.text` captures with canonical permalink provenance—fixing the current limitation where ordinary imports target only the first button reaction as `.link(entry.url)`.
  - Extend `ImportDeduplicator` with canonical Discord permalink / message-ID deduplication (`discord.com/channels/...` or channel+message subject key) so re-importing the same channel skips existing items in one pass.
  - Enforce the existing 16 MB / 50,000-record caps cumulatively across `messages.json` and sidecars (`channel.json`, `index.json`).
  - **Zero-network default:** Offline import writes durable `.txt` and `.webloc` files with zero network requests. An opt-in post-plan download pass in `LikeButtonMacOS` / `LikeButtonHost` (*"Download non-expired Discord attachments after import"*, off by default) fetches only validated `cdn.discordapp.com` / `media.discordapp.net` attachment URLs whose `ex` has not passed, reporting counts of downloaded, expired, and non-media attachments without mutating already-written text entries.

### 3.5 Chrome Web Store, Privacy Copy, and 6-Site Test-Gate Synchronization

Before shipping Milestone 1:

1. [BrowserExtension/manifest.json](BrowserExtension/manifest.json): add `"https://discord.com/*"`, set `"incognito": "not_allowed"`, and shorten `"description"` below 132 characters (`Scripts/package-extension.mjs`). Exercise an extension upgrade from the previous manifest version, including withheld-permission recovery.
2. [RELEASE.md](RELEASE.md), [README.md](README.md), and [docs/index.html](docs/index.html): update site counts (6 → 7), document Discord trigger-emoji capture, DM defaults and exceptions, optional attachment downloads, and prepare the CWS Developer Dashboard user-data disclosure for locally processed website content and personal communications.
3. Update all hardcoded 6-site assertions and fixtures in lockstep: `BrowserExtensionTests/xMedia.test.js`, `BrowserExtensionTests/protocol.test.js`, `BrowserExtensionTests/contract.test.js`, `PageTests/release.test.js`, `Tests/LikeButtonCoreTests/ExternalReactionSiteTests.swift`, and `Sources/LikeButtonCore/Domain/ArchiveProfile.swift` (*"All 6 sites"* → *"All 7 sites"*).

---

## 4. Milestone 2: Explicit Outbound Sharing (Webhooks and Sitting Digests)

Milestone 2 ships in two ordered sub-stages: **M2A** (Keychain custody, `SafeFetch` webhook transport, previewed manual Send from History/Review, and standalone **Copy Sitting for Discord**) followed by **M2B** (optional store-scoped per-reaction outbound drop-chute).

### 4.1 Data Model and Secret Custody Boundary

| Data | Storage Location | Scoped By | Synced with Store / `export` / `serve-mcp`? |
| --- | --- | --- | --- |
| `DiscordWebhookDestination` (`id: UUID`, `name: String`, `channelLabel: String?`, `guildLabel: String?`, `hasThreadTarget: Bool`, `createdAt: Date`) | `settings.json` (`HostSettings`) | Host-local | Never |
| `reactionWebhookBindings` (`[StoreScopedReactionKey: UUID]`) | `settings.json` (`HostSettings`) | `(StoreID, ReactionID)` | Never |
| Webhook secret URL (`https://discord.com/api/v10/webhooks/<id>/<token>[?thread_id=<id>]`) | macOS login keychain (`SecItem` generic password, service `com.memorysynchub.universal-like-button.discord-webhooks`, account `<destination.id>`) | Local macOS user login keychain | Never |

- **Store-scoped binding safety:**
  - `StoreScopedReactionKey` pairs the store's identity (`StoreID`, kept in its `.store.json`) with `ReactionID`, so a binding follows its store to another folder. A copy of the store has no identity until the application opens it and gives it its own, so a binding never applies to a copy, nor to a store made where the first was.
  - Bindings saved by version 0.5 and earlier were keyed by `StoreLocation.comparablePath` plus the folder's device and inode. They are still read for the store in that folder, and are replaced by the identity key when next set or cleared.
  - Switching stores in `ApplicationParts.switchStore(to:)` or deleting/replacing a reaction in `ReactionSetChange` never transfers a webhook binding onto another store's standard reaction (`heart`, `bookmark`, etc.). A store without an identity, such as one whose `.store.json` is still in the cloud, has no bindings that apply until it has one.
- **macOS Keychain contract (matching non-sandboxed Hardened Runtime):**
  - Uses the standard file-based macOS login keychain (`kSecClassGenericPassword`, default keychain—*not* the data-protection keychain and *not* `kSecAttrAccessibleAfterFirstUnlock`, which requires provisioning/entitlements absent from non-sandboxed Developer ID builds in [RELEASE.md](RELEASE.md)).
  - Keychain retrieval lives strictly inside `LikeButtonMacOS` GUI send paths—never linked or invoked by `like-button-host`, CLI `export`, `serve-mcp`, or native-messaging dispatch.
  - Handles `errSecInteractionNotAllowed`, `errSecAuthFailed`, `errSecUserCanceled`, and ad-hoc contributor rebuild (`APPLE_SIGNING_IDENTITY=-`) ACL denials explicitly with a user-visible re-authorization/re-save prompt.
  - Linux and Windows preserve `discordWebhooks` and `reactionWebhookBindings` via `HostSettings`'s unknown-field round-trip and keep outbound webhook sending unavailable until native OS secret stores and in-process TLS POST transports exist.

### 4.2 `SafeFetch` Outbound Webhook Transport (`DiscordWebhookClient`)

Extend `Sources/SafeFetch/` with a dedicated, non-redirecting `POST` transport (`SafeHTTPPostTransport` on Darwin `NWConnection`, never via `curl` subprocesses):

- **Component-based URL parsing and canonicalization:**
  - Parse user-supplied webhook URLs into components (`URLComponents`), rejecting userinfo, explicit ports, fragments, encoded path separators, extra path segments, and unknown or duplicate query keys.
  - Scheme must be `https`. Host must be `discord.com` (normalizing recognized input aliases `ptb.discord.com`, `canary.discord.com`, `discordapp.com` to `discord.com`).
  - Path must match `/api/webhooks/<snowflake>/<token>` or `/api/v10/webhooks/<snowflake>/<token>`, where `<snowflake>` is a 17–20 ASCII digit ID and `<token>` is a non-empty bounded opaque single path segment (1–256 URL-safe characters, avoiding brittle narrow regex assumptions).
  - Preserve at most one validated `thread_id=<snowflake>` query parameter (routing to the intended thread rather than silently dropping to the parent channel). Creating new forum/media posts (`thread_name`) is explicitly unsupported in M2.
  - Canonical execution URL: `https://discord.com/api/v10/webhooks/<snowflake>/<token>?wait=true` (plus `&thread_id=<snowflake>` when present).
- **Network and framing invariants:**
  - `allowLoopback` is hard-coded `false` in production (never reading `LIKE_BUTTON_ALLOW_LOOPBACK_DOWNLOADS`; unit tests inject mock `ResolveAddresses` / `HopExecutor`).
  - `maximumRedirects = 0`: every `3xx` response fails closed without replaying the token or body.
  - IP-pinned TLS via `DarwinPinnedTransport` (`preferNoProxies = true`, explicit TLS SNI `discord.com`, `SecTrust` hostname verification, `SafeAddressValidator` public-IP enforcement).
  - Explicit RFC 9112 / RFC 7578 wire framing: single byte-accurate `Content-Length` covering the entire serialized body (no `Transfer-Encoding`), CRLF-delimited `multipart/form-data` with a cryptographically random boundary verified absent from all parts, `payload_json` part for JSON fields, unique `files[0]`..`files[3]` parts with `PortableFileName`-sanitized quoted filenames and matching `attachments` metadata IDs, zero cookies or `Referer`, and Discord's documented User-Agent format: `User-Agent: DiscordBot (https://github.com/fluffyrabbot/ulb, <appVersion>)`.
  - Hard 20-second deadline spanning upload and response read (bounded response cap: 256 KiB); zero background retry daemons.
- **Mention suppression, upload caps, and status semantics:**
  - Every JSON request and multipart `payload_json` sets `"allowed_mentions": { "parse": [] }` (no user/role allowlists), suppressing `@everyone`, `@here`, `<@user>`, and `<@&role>`.
  - **Upload cap:** Enforces a ULB policy budget matching Discord's documented **20 MiB per-file webhook default** and **24 MiB total request budget** (leaving headroom below Discord's 25 MiB Create Message ceiling for multipart overhead), while gracefully handling HTTP `413` if a destination enforces a lower limit.
  - **Confirmed vs. unknown delivery:** Because `wait=true` is set, a send is marked **Confirmed** only on `200` with a valid returned JSON `id` and matching `channel_id`. A timeout or connection drop *after* request transmission began reports **Delivery Unknown** (never silently retrying or recommending blind resend).
  - **Rate limits and error codes:** Extend webhook response handling so HTTP `429` (honoring `Retry-After` / JSON `retry_after` and `X-RateLimit-Bucket`, `X-RateLimit-Remaining`, `X-RateLimit-Reset-After`, `X-RateLimit-Scope`) and `4xx` Discord JSON error bodies are returned cleanly to the caller rather than thrown opaquely. Only Discord error codes `10015` (Unknown Webhook) and `50027` (Invalid Webhook Token) mark a destination revoked in Settings; `10003` (Unknown Channel) or thread errors report a target-channel error without deleting the webhook.
- **Settings test action:** Adding a webhook includes **Send Test Message**, posting `Universal Like Button webhook connected.` with `wait=true` and verifying a confirmed message ID before enabling bindings.

### 4.3 Outbound Privacy Sanitization and Dataless File Safety

Every outbound share (file upload, caption, link fallback, and sitting digest) passes through one unified `OutboundShareSanitizer`:

1. **Lossless ULB provenance stripping (`ImageMetadata.strippingULBRecord`):** Before uploading any archived PNG or JPEG, generate an in-memory share copy with ULB's embedded PNG `iTXt` (`com.memorysynchub.universal-like-button.record`) or JPEG `COM` (`ULB1:`) segment removed without re-encoding pixels. Original EXIF/ICC color profile handling is documented explicitly (color profiles retained; ULB capture record always stripped).
2. **Credential & local-path exclusion:** Never emit `file://` URLs, local filesystem paths, URLs containing `userinfo@`, `discord.com/api/webhooks/...` URLs, or signed `ex`/`is`/`hm` Discord CDN URLs in captions, links, or digests.
3. **DM awareness:** Items whose `pageURL` matches `discord.com/channels/@me/...` display an explicit **"From Discord DM"** indicator in the send preview before dispatch.
4. **TOCTOU-safe dataless file reading on macOS:** Perform outbound local file reads on a dedicated worker thread with dataless materialization disabled (`setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)`), restore the prior thread I/O policy unconditionally, open via `O_NOFOLLOW` regular-file descriptor, verify size against the 20 MiB cap on the open descriptor, and treat `EDEADLK` as "item is evicted in iCloud Drive — download locally before sharing" (never silently faulting cloud files).

### 4.4 M2A: Previewed Manual Send from History and Review (`⌘R`)

- **Entry points:**
  - History Grid/List context menu → **Send to Discord…** (using the active context-menu target selection).
  - Review mode (`⌘R`) toolbar button and shortcut (`⇧⌘D`) opening a compact confirmation popover showing destination name, thread badge (if any), item count, DM warning (if applicable), and **Send**.
  - Multi-selection send batches up to 10 items (up to 4 file attachments per Discord message within the 24 MiB request budget, or grouped link/text messages) and reports per-item **Confirmed / Unsent / Delivery Unknown** outcomes.
- **Formatting:**
  - **Image / Video:** Uploads sanitized attachment + single caption line with title, canonical `pageURL`/`sourceURL` wrapped in `<...>` (avoiding duplicate embeds), and `ProductSnapshot` (`$price · Brand · Merchant`) when present. Files > 20 MiB fall back to canonical web URL + caption when available, or report a clear size-limit error when local-only.
  - **Link / Product:** Sends canonical URL (allowing Discord rich embed) preceded by title and `ProductSnapshot` line when present.
  - **Text / Post:** Formats quoted text bounded within Discord's 2,000-character limit with canonical source attribution.

### 4.5 M2B: Optional Store-Scoped Per-Reaction Outbound Drop-Chute

Ships strictly after M2A's previewed Send path is proven:

- **Binding UI & signifiers:** Users may optionally bind a personal button reaction to a `DiscordWebhookDestination` in Settings → Reactions. Bound reactions display a distinct outbound badge on both the floating `ReactionPanel` cell (tested in collapsed first-cell mode and all 9 cells in horizontal/vertical layouts alongside the saved checkmark) and the History sidebar row, with tooltip `Saves locally and sends to <destination.name>`.
- **Strict gesture authorization:**
  - Outbound publication triggers **only** on an explicit drop onto the badged `ReactionPanel` cell (showing destination name and dropped item count on hover before release).
  - Clipboard hotkey (`⌃⌥⌘L`), browser extension saves, History sidebar moves, Review number keys (`1`–`9`), `⌘Z` undo/redo, archive imports, `FSEventStream` Finder drags, and background media upgrades **never** trigger an outbound webhook send.
  - External-reaction folders (`Given Elsewhere`) cannot be bound.
- **Local-first execution with immutable delivery snapshot:**

```mermaid
sequenceDiagram
    participant User
    participant Panel as ReactionPanel (Badged Drop)
    participant Store as ItemStore (Finder)
    participant Sanitizer as OutboundShareSanitizer
    participant Client as DiscordWebhookClient (wait=true)
    participant Discord as Discord Webhook

    User->>Panel: Hover & drop item(s) onto badged reaction
    Panel->>Store: Snapshot (store, reaction, destination) & save canonically
    Store-->>Panel: Saved file path(s)
    Panel-->>User: Mark saved locally
    Panel->>Sanitizer: Read verified FD (no dataless fault) & strip ULB metadata
    Sanitizer-->>Client: Immutable in-memory delivery payload
    Client->>Discord: HTTPS POST ?wait=true (IP-pinned, no redirects, allowed_mentions=[])
    alt 200 OK with verified message ID
        Discord-->>Client: Confirmed (message id)
        Client-->>Panel: Confirmed
        Panel-->>User: Non-blocking outbound confirmation
    else Pre-send error / 4xx / 429
        Discord-->>Client: Unsent (reason / retry_after)
        Client-->>Panel: Unsent
        Panel-->>User: Persistent notification with Retry (local file untouched)
    else Post-send timeout / dropped socket
        Client-->>Panel: Delivery Unknown
        Panel-->>User: Warning banner ("Check channel before resending"; local file untouched)
    end
```

- **Undo clarity:** Local `⌘Z` in History/Review explicitly labels local undo (*"Undo Local Move/Delete — Discord messages already sent are not deleted"*).

### 4.6 "Share Sitting" Session Digests (`SessionDigestFormatter`)

Built directly on `SessionClustering` and History's visible section model (pure formatter + Copy flow ship in M2A independently of webhook transport):

- **Exact visible membership:**
  - Invoked from a History Grid sitting section header, `SessionDigestFormatter` formats the **exact visible `ItemID` list** currently displayed under that header (honoring active search/reaction filters rather than reconstructing from time bounds or MCP sample subsets).
  - In flat History List view, the same formatter is accessible via **Copy Selected as Discord Digest** / **Send Selected as Discord Digest…**.
- **Output & clipboard safety:**
  - Header with sitting time window, item count, and top reactions; bulleted lines with sanitized title, optional `ProductSnapshot`, and `<canonical_url>` (angle-bracketed to suppress embed walls; local-only items render title only with zero file paths).
  - **Clipboard mention neutralization:** Because pasted Discord messages cannot attach `allowed_mentions`, clipboard output inserts a zero-width space (`\u{200B}`) immediately after `@` in `@everyone`, `@here`, `<@…>`, and `<@&…>` within untrusted titles/labels.
  - **Chunking:** Deterministically splits digests exceeding 1,900 characters into numbered parts. Clipboard flow presents a compact preview with numbered **Copy Part 1 / Copy Part 2** buttons so multi-part pastes work cleanly; webhook flow posts sequential chunks with `"allowed_mentions": { "parse": [] }` and `wait=true`.

### 4.7 Privacy Disclosure Synchronization for Outbound Webhooks

Before enabling Milestone 2 in any release:
- Update [docs/index.html](docs/index.html) (replacing *"nothing else leaves your Mac"* with an accurate statement that items remain strictly local unless the user explicitly invokes an outbound Discord webhook send or drops onto a configured outbound reaction).
- Update [README.md](README.md) Privacy and Permission Model and [RELEASE.md](RELEASE.md) to document macOS Keychain webhook storage and direct `discord.com` webhook delivery.

---

## 5. Milestone 3: Expressive and Community Polish

### 5.1 Discord Custom Emoji to `.reaction.png` Artwork (`ReactionRow` + `ReactionArtwork`)

- **Correct UI & storage seam:** Accept dropped/pasted `https://cdn.discordapp.com/emojis/<snowflake>.{png,webp,gif}` URLs on the existing artwork drop target in [ReactionRow.swift](Sources/LikeButtonMacOS/Settings/ReactionRow.swift) (and an optional URL paste field in `SymbolPicker`), feeding verified bytes through the existing `ReactionArtwork` → `ReactionCatalog.setPicture` → `ReactionRepository.setImage` coordinated write pipeline (which replaces `.reaction.png` under store lock and updates the Finder folder icon—not `ExclusiveRename` item placement).
- **Bounded fetch & decode:**
  - Validate strict `https://cdn.discordapp.com/emojis/<17-20_digit_snowflake>.(png|webp|gif)` host/path.
  - Append `?size=128` on fetch and enforce a dedicated **5 MiB streaming byte cap** (passing a custom byte cap into `SafeFetch`, not inheriting `MediaDownloader`'s 50 MiB image limit).
  - Verify decoded pixel dimensions (≤ 4096×4096) via `CGImageSource` before decoding frame 0 into a fresh sRGB PNG thumbnail via `ReactionArtwork`. Store only the local `.reaction.png` with zero runtime network dependency.

### 5.2 Shareable `ReactionSet` Discord Formatting

- **Copy for Discord on the existing share card (`ReactionPicker.swift`):** Add a **Copy for Discord** button alongside existing link copy and **Copy Picture** actions. Formats the `ReactionSet`'s registry reactions plus an explicit custom-reaction count (matching `ReactionSet`'s real data model, which intentionally omits custom names/images), neutralizes any mention-like tokens, and appends the shared reaction-set fragment link on `memorysynchub.com/universal-like-button/` (`#set=<code>`).
- **Static Open Graph metadata (`docs/index.html`):** Ensure `docs/index.html` carries accurate generic `og:title`, `og:description`, `og:image`, and `theme-color` tags (since `#set=<code>` is a URL fragment, all shared set links unfurl the same static page; users wanting a visual card of their exact set use existing **Copy Picture**). Deep links preserve the preview-before-confirm invariant.

---

## 6. Security, Privacy, and Failure-Mode Matrix

| Risk | Mitigation |
| --- | --- |
| Signed CDN URL (`ex`/`is`/`hm`) leaking to disk | Kept strictly in memory; never written to `PendingMediaQueue`, `.webloc`/`.url`, xattrs, PNG `iTXt` / JPEG `COM`, `export`, or `serve-mcp`; verified by sentinel leakage tests across every sink. |
| Private ULB provenance leaking inside uploaded PNG/JPEG | `ImageMetadata.strippingULBRecord` removes ULB `iTXt`/`COM` chunks into an in-memory share copy before webhook upload. |
| Webhook binding firing in the wrong store | Keyed by `(StoreID, ReactionID)` in `settings.json`; never applies to a copy or a replacing store, which have identities of their own; cleared on reaction deletion; authorized strictly on badged `ReactionPanel` drops. |
| Webhook secrets leaking into iCloud/Dropbox/Git or `argv` | Stored only in macOS login keychain (GUI-only read paths); never in store files or `curl` `process.arguments`; production loopback hard-disabled. |
| SSRF, open redirects, or thread misrouting on webhooks | Component-parsed `https://discord.com/api/v10/webhooks/<snowflake>/<token>` preserving validated `thread_id`; IP-pinned TLS; `maximumRedirects = 0`. |
| Unconfirmed or duplicated webhook delivery | `wait=true` verifies returned message ID; post-transmission timeouts report **Delivery Unknown** without auto-retry. |
| Untrusted text triggering `@everyone` / `@here` / role pings | `"allowed_mentions": { "parse": [] }` on every JSON/multipart webhook request; zero-width-space neutralization on clipboard-pasted digests and sets. |
| DM archival or clipboard leakage | `discordIncludeDirectMessages` defaults to `false`; enforced in JS, `BrowserRequestDispatcher`, and `pageCopy.js`; explicit DM badge in outbound share previews. |
| Cloud-evicted (`SF_DATALESS`) file faulting on upload | Dedicated macOS thread with `IOPOL_MATERIALIZE_DATALESS_FILES_OFF`, `O_NOFOLLOW` regular-file FD read, and explicit `EDEADLK` download-required error. |
| First-time `🔖` add or last-pill removal missed on Discord Web | Bounded two-step opener→picker state machine and mounted-message missing-pill verification in `discordReactions.js` (M1B), with explicit pointer capture as primary M1A path. |

---

## 7. Explicit Non-Goals (Out of Core)

- **BYO-token bot inbox puller:** Managing long-lived Discord bot tokens and channel polling belongs outside core `ulb`. Users who want cross-device mobile capture before Milestone 4's iOS Share Sheet can run an external self-hosted script writing plain files into `~/Universal Like Button/<Reaction>/` (detected automatically by `FSEventStream`).
- **Self-bots or user-token automation:** Violates Discord's Terms of Service and puts user accounts at risk.
- **Hosted ULB Discord bot or cloud relay:** Violates `cost_class: zero-local` and local data custody in [docs/business-posture.md](docs/business-posture.md).
- **Passive channel mirroring or background history sync:** Contradicts ULB's explicit, per-gesture curation model.
- **Forum/media post creation (`thread_name`) via webhooks:** Out of scope for M2; users target existing channels or threads (`?thread_id=`).

---

## 8. Dependency Order and Verification Gates

```mermaid
flowchart LR
    M1A1["M1A.1 DiscordAddress + Typed MediaDownloadResult + SafeFetch stdin curl"] --> M1A2["M1A.2 BrowserExtension Tier-1 Capture + protocol.js pageURL + CWS Disclosures"]
    M1A1 --> M1A3["M1A.3 Unified Async Desktop Rescue (CaptureController + ServicesShareAdapter)"]
    M1A1 --> M1A4["M1A.4 Offline Discord Importer + ArchiveImportCoordinator Text/Folder Support"]
    M1A2 --> M1B["M1B Trigger-Emoji Watcher (Two-Step Picker + Live DOM Trace Gate)"]

    M2A1["M2A.1 Login Keychain Custody + Store-Scoped Bindings + SafeFetch POST"] --> M2A2["M2A.2 OutboundShareSanitizer (ULB Chunk Strip + Dataless FD Guard)"]
    M2A2 --> M2A3["M2A.3 Previewed History / Review Manual Send"]
    M2A3 --> M2B["M2B Store-Scoped Badged Per-Reaction Drop-Chute"]
    M2A4["M2A.4 Visible Sitting SessionDigestFormatter + Copy Part"] --> M2A3

    M1A1 --> M3A["M3.1 ReactionRow Custom Emoji -> ReactionArtwork -> setImage"]
    M3B["M3.2 ReactionPicker Copy for Discord + Static OG Hygiene"]
```

### Required Verification Gates

- **Milestone 1A & 1B:**
  - `swift test`: `DiscordAddress` parsing/permalink/expiry/sanitization; sentinel leakage tests asserting `ex`/`is`/`hm` never appear in `.webloc`/`.url`, xattrs, PNG `iTXt` / JPEG `COM`, `PendingMediaQueue`, JSONL `export`, or MCP output; `MediaDownloader` typed error fallback (`403`/`404` vs `429`); `ArchiveImporter` + `ArchiveImportCoordinator` directory/CSV/DiscordChatExporter fixtures; `ExternalReactionSiteTests` updated for 7 sites; per-subject record-vs-withdraw serialization test; `ExternalReactionLedger` cold-cache rebuild & withdrawal tests.
  - `npm --workspace=BrowserExtensionTests test`: Playwright Chromium fixtures for Tier-1 Discord pointer capture (`pageURL` preservation, message prose + multi-attachment handling, editable composer guard), M1B two-step detached-picker first-add, inline toggle, last-pill removal, DM exclusion in JS + host, counting suppression, and 7-site parity across `contract.test.js`, `xMedia.test.js`, and `protocol.test.js`.
  - `node Scripts/package-extension.mjs`: verifies ≤ 132-character description, `"incognito": "not_allowed"`, and zip asset integrity.
  - Pre-code runtime traces: sanitized macOS Discord Stable pasteboard inventory (4 gestures) for M1A desktop rescue, and signed-in Discord Web DOM trace for M1B trigger-emoji watching.
  - `npm --workspace=PageTests test`, `sh Scripts/verify-macos.sh`, `sh Scripts/verify-linux.sh`, `powershell -ExecutionPolicy Bypass -File Scripts\verify-windows.ps1`.
- **Milestone 2A & 2B:**
  - `swift test`: `DiscordWebhookClient` component URL allowlist + `thread_id` preservation + redirect refusal + production loopback refusal + CRLF `multipart/form-data` `Content-Length` + `DiscordBot (...)` User-Agent + `"allowed_mentions": { "parse": [] }` + `wait=true` / `Delivery Unknown` / `429` / `10015` vs `10003` handling; `ImageMetadata.strippingULBRecord` sentinel test verifying zero leaked DM/provenance strings in uploaded bytes; store-scoped binding isolation across two stores with identical `heart`/`bookmark` IDs; macOS `EDEADLK` dataless-disabled FD read test; `SessionDigestFormatter` visible-ID membership, 1,900-char chunking, and clipboard mention neutralization tests.
  - Manual/GUI verification: macOS Login Keychain add/read/replace/delete/rebuild behavior under both Developer ID and ad-hoc signing; `ReactionPanel` outbound badge across collapsed and 9-cell horizontal/vertical layouts; `⌘Z` local-undo copy; and live `docs/index.html` privacy copy review.
- **Milestone 3:**
  - `swift test`: bounded 5 MiB + `size=128` + decoded-dimension-checked emoji fetch into `ReactionArtwork` → `ReactionRepository.setImage` (PNG, WebP, animated GIF frame 0); `ReactionSet` **Copy for Discord** registry + custom-count formatting with mention neutralization.
  - `npm --workspace=PageTests test`: 320px and desktop verification of `docs/index.html` static Open Graph tags and preview flows.
