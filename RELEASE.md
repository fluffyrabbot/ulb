# Release, Packaging & Launch Plan

This document tracks the north-star positioning, monetization model, and pre-launch
engineering gates for shipping Universal Like Button (`ulb`) to external users.

## North-star positioning

- **Primary hook:** *"Remember everything you care to remember"* — a native floating drag-and-drop
  reaction button for macOS plus automatic local archival of what you like, bookmark,
  upvote, star, or pin across **X, Bluesky, Reddit, YouTube, GitHub, and Pinterest**,
  saved as ordinary files in Finder (`~/Universal Like Button`, or any folder chosen) with no
  account and no lock-in.
- **Secondary hooks:**
  - Keyboard-driven `Command-R` Review triage (`1`–`9` to file/copy, `Delete` to Trash,
    `Command-Z` to undo) and session/day/site/app groupings.
  - Cross-site grouping under *Given Elsewhere* without merging folders on disk.
  - Optional *Reaction Rates* pane (`Count Posts Seen`, off by default) for X, Bluesky,
    and Reddit.
- **Non-negotiables:**
  - Zero cloud database, zero telemetry, zero recurring subscription.
  - Every permission claim in `docs/index.html` and `README.md` must stay exact against
    `BrowserExtension/manifest.json` (enforced by `PageTests/release.test.js`).

## Monetization & licensing plan

See [MONETIZATION_STRATEGY.md](MONETIZATION_STRATEGY.md) for the full pricing, licensing, and portfolio rationale.

### Open-Core (`MIT` + `GPL-3.0-only`) + Closed `LikeButtonPro`

- **Free Core (Open-Core, forever):** Everything documented on `docs/index.html` today stays free forever (floating button, unlimited Finder-folder reactions, 6-site passive capture, `Command-R` Review triage, Quick Look, JSONL `export`, keyword `serve-mcp`, and headless Linux/Windows `like-button-host`).
- **Public Repo Licensing:** `MIT` (`LICENSE-MIT`) for `BrowserExtension/`, `LikeButtonCore`, `LikeButtonHost`, `CLinuxFileSystem`, `CWindowsSystem`, `docs/`, and tests (zero-CLA community DOM-fix PRs); unmodified `GPL-3.0-only` (root `LICENSE`) for `Sources/LikeButtonMacOS/` and `Application/` to keep 100% OSI open-source status while blocking closed-source Mac App Store subscription clones, paired with a trademark carve-out for the name and icon.
- **Day-1 Pro (`$10` default, `$5` floor Pay-What-You-Want, `v1.x` perpetual):** Closed `LikeButtonPro` linked into official notarized builds behind a clean `ProFeatures` Swift seam (`NoOpProFeatures` in standalone open builds). Unlocks on-device Apple Vision OCR (`VNRecognizeTextRequest`) in History & `MCP Pro` plus unlimited Personal Archive Import (GitHub Stars, Bluesky Likes/Saved, Browser Bookmarks HTML, user-scrolled Bookmark Rescue, and offline `like.js` import), surfaced calmly via inline OCR match counts and a 50-item test import with zero countdown timers.
- **Zero-Server Offline Licensing:** Merchant of Record (Polar / Paddle) checkout → stateless Cloudflare Worker signing Ed25519 `ULB1-...` keys verified 100% offline via `CryptoKit` (preserving zero outbound license calls from the Mac app).
- **Post-v1 Expansion:** Apply to **Setapp** once signed, notarized, and validated; evaluate Obsidian Markdown export and Safari Web Extension next. Hosted cloud sync, Team vaults, paid Linux/Windows GUIs, Pocket import, and `yt-dlp` hooks are explicitly cut.

---

## Pre-launch engineering & distribution checklist

### 0. Track 1 — Native macOS app polish
- [x] Native macOS `AppIcon.appiconset` + `docs/icon.png` generated from bundled Tabler
  outline (`Scripts/render_icons.swift`, which renders the extension's icons too),
  wired via `project.yml`.
- [x] Opt-in **Start at login** (`SMAppService.mainApp`) in Settings → General.
- [x] Automatic refresh on launch when existing browser registration points to a moved or
  deleted copy of the app, plus pre-populated registration status in Settings → Browser.
- [x] **About Universal Like Button** in the menu bar menu (version, build, Tabler MIT
  attribution).

### 1. macOS code signing, notarization, Sparkle updates, and DMG release

Currently `project.yml` sets `CODE_SIGN_IDENTITY: "-"` and `ENABLE_HARDENED_RUNTIME: false`,
and the local keychain only has an `Apple Development` certificate (`SR2RFBB8D6`). Because
builds are signed ad hoc, macOS re-prompts for folder access on every rebuild where the store
is in a guarded folder (a store in the Downloads folder, say; a new store in the home folder asks nothing).

- [x] **Sparkle 2 updater & gentle menu-bar reminders:** `SparkleUpdateDriver` + `UpdateController`
  wire **Check for Updates…** in the menu bar menu and the **Updates** controls in Settings →
  General, deferring scheduled update popups while inactive and leaving the updater inactive
  on unconfigured ad-hoc builds (`SUFeedURL`/`SUPublicEDKey` empty) and browser native-messaging
  invocations (`Package.swift` remains dependency-free).
- [x] **Automated DMG & appcast tooling:** `Scripts/package-macos.mjs` builds `.app`, verifies
  `Sparkle.framework` embedding, supports inside-out Sparkle signing + `notarytool`/`stapler`,
  and packages `.dmg` via `ditto` + `hdiutil`; `Scripts/generate-appcast.mjs` emits Ed25519-signed
  `appcast.xml`.
- [ ] Provision a `Developer ID Application` certificate in Apple Developer (once entity/tax check settles).
- [ ] Generate Sparkle EdDSA signing keypair (`build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys`)
  once and keep the private key in the macOS Keychain (or export safely for CI).
- [ ] Run release build, inside-out Hardened Runtime signing, DMG notarization, and appcast generation:
  ```bash
  node Scripts/package-macos.mjs \
    --sign-identity "Developer ID Application: <Entity> (<TeamID>)" \
    --team-id "<TeamID>" \
    --copyright "© 2026 <Entity>" \
    --notary-profile "<notarytool-profile>" \
    --feed-url "https://<host>/appcast.xml" \
    --public-ed-key "<base64-ed25519-public-key>" \
    --download-url "https://<host>/UniversalLikeButton-0.1.0.dmg"
  ```
  (Or generate `appcast.xml` separately via `node Scripts/generate-appcast.mjs --archive <dmg> --url <https-url>`.)
- [ ] Smoke-test a first launch with no folder prompt (store in `~/Universal Like Button`), a move of the
  store to another folder from Settings → General, Sparkle update check, and browser
  native-messaging launch on a clean macOS user account.
- [ ] Host the notarized `.dmg` and `appcast.xml`, then populate `diskImageAddress` in `docs/release.js`.

### Linux host package

`sh Scripts/package-linux.sh` builds the host and packages its SwiftPM icon bundle
and the unpacked Chromium extension. Follow the [per-user installation steps](README.md#on-linux-and-windows).

On November 22, 2026, the x86-64 archive passed a fresh-account install on CachyOS
with Btrfs and native Chromium 157 on a virtual X display. Chromium loaded the
extension through its directory picker. Saving a page and an image through its
context menu preserved both files' contents and Linux extended attributes across
a full browser restart. The host reconnected and rendered a bundled Tabler icon.

### 2. Chrome Web Store (CWS) submission & native-messaging ID fix

Currently `BrowserExtension/manifest.json` carries `"key"` to pin extension ID
`jbjfjeoghdlmejoehppmpbckijpiheoj`, which is the development origin in
`Sources/LikeButtonHost/Host/BrowserIntegration.swift` (`allowed_origins`).

- [x] **Strip `"key"` for CWS packaging:** `Scripts/package-extension.mjs` (and
  `npm run package-extension`) strips `"key"`, removes
  hidden/test/PEM files, builds `build/cws/universal-like-button-extension-<version>.zip`,
  and validates every manifest-referenced file with `unzip`. (`BrowserExtension/updateCheck.js`
  already disables self-reloading whenever `installType !== "development"`.)
- [x] **Multi-origin `allowed_origins` mechanism ready:** `BrowserIntegration` accepts
  `storeExtensionIdentifier` alongside `extensionIdentifier` and automatically upgrades
  existing manifests on launch (`RegistrationStatus.outdatedOrigins`).
- [ ] **Populate `storeExtensionIdentifier` before shipping the DMG:** Upload a CWS draft
  zip first to capture the permanent CWS extension ID, set
  `BrowserIntegration.storeExtensionIdentifier` to that 32-character ID, and rebuild
  before notarizing the public `.dmg`.
- [x] **Reddit nested shadow-DOM hardening:** Updated `BrowserExtension/redditReactions.js`
  to walk nested open shadow roots while ignoring nested `shreddit-comment` subtrees
  (covered in `BrowserExtensionTests/siteReactions.test.js`).
- [ ] **Live-verify Reddit (manual signed-in browser check):** Run the checklist below on
  live `reddit.com` and `old.reddit.com` before publishing to CWS.
- [ ] Publish the CWS listing and set `extensionAddress` in `docs/release.js`.
- [ ] Run `Scripts/verify-macos.sh`, and `Scripts/verify-linux.sh` and
  `Scripts/verify-windows.ps1` if cross-platform host changes are included.

#### Chrome Web Store submission & permission reference

- **Single-purpose statement:** Save images, videos, links, text, and pages—along with
  posts you react to on supported sites—into your local Universal Like Button Finder
  folders on your own computer.
- **Static and optional host permissions:** The six static `content_scripts` stay in
  `manifest.json`, so automatic archival works as soon as the app is connected. Every
  other site is in `optional_host_permissions`, asked once from the welcome page at
  install, for the reaction bar; declined, the extension reads no other site.

| Permission / Host | CWS Review Justification |
| --- | --- |
| `contextMenus` | Adds the right-click "Save with reaction" menu for images, videos, selections, links, and pages. |
| `nativeMessaging` | Sends saved captures and user-triggered reaction records directly to the local `Universal Like Button` / `like-button-host` app on the user's computer; no remote server exists. |
| `activeTab` | Reads the current tab's URL/title when clicking the toolbar popup, and reads DOM elements on click for "Save image behind link". |
| `scripting` | Injects the on-demand DOM helper when the user clicks "Save image behind link" to find an overlapped image URL, registers the reaction bar's script on every site once the user has allowed it, and registers `pageCopy.js` only while the user has turned on Note Where Copies Come From in the local app. |
| `alarms` | Schedules periodic host capability/menu sync checks and development unpacked reload checks. |
| `storage` | Stores cached menu/recording flags and whether the reaction bar is wanted on every site in `storage.local`, and in-memory daily seen-post deduplication IDs in `storage.session` (if enabled). |
| `https://cdn.syndication.twimg.com/*` | Resolves the direct MP4 media URL when the user explicitly saves or reacts to a video on X/Twitter. |
| `http://*/*`, `https://*/*` (optional) | Asked once, from the welcome page at install or the popup's switch, never required. Lets the reaction bar's script run on each page so a right-click on an image, video, link or selection shows the user's reactions beside the pointer; it reads only what is under the pointer, and sends it to the local app only when the user clicks a reaction. |
| `pageCopy.js` (registered only while Note Where Copies Come From is on in the local app; off by default) | On a copy or cut in a page, sends the local app the page's URL, title and the time, so a clipboard the user later saves says where it was copied. It never reads the selection or the clipboard, is inactive in incognito, and runs on every site only if the optional host access above was granted, otherwise on the six sites below. |
| 6 static `content_scripts` sites (`x.com`/`twitter.com`, `youtube.com`, `reddit.com`, `github.com`, `bsky.app`, `pinterest.*`) | Listens for trusted user clicks/keys on each site's native Like/Bookmark/Upvote/Star/Save buttons to archive local copies (and on X, renders the right-click media reaction bar). Inactive in incognito and toggleable per gesture or globally off. The same six sites are also `host_permissions`, only so that after an update the extension can put these scripts back into tabs already open on them (Chrome does not); this adds no install warning, as content-script sites already carry the same one. |

#### Manual live Reddit verification checklist (60 seconds)

Load the unpacked `BrowserExtension/` and click **Register** in Settings → Browser, then
check signed-in:
1. **`www.reddit.com` feed & post page:** Upvote a text post and an image post (`i.redd.it`) → verify both archive into `⬆️ Upvoted on Reddit` (text `.txt` and fetched image) and un-upvoting moves them to Trash; upvote a comment → verify nothing is recorded.
2. **`www.reddit.com` Reaction Rates (optional):** Turn on **Count Posts Seen** → scroll feed briefly → verify the Reddit count increases in Settings → Rates.
3. **`old.reddit.com`:** Upvote and Save a post → verify `⬆️ Upvoted on Reddit` and `📥 Saved on Reddit` each record separately and un-saving moves only the save record to Trash.

### 3. Launch assets (35-second demo video)

Record a 35-second silent, captioned screen capture (1280×720 or 1920×1080, dark & light
friendly):
1. **0–10s:** Drag a picture, quote, and link onto the floating button → reveal the real
   timestamped files created immediately in Finder (`~/Universal Like Button`).
2. **10–25s:** Like an X video + star a GitHub repo + upvote on Reddit → open History →
   show the local MP4 and archived posts playing/previewing offline via Quick Look.
3. **25–35s:** Press `Command-R` for Review mode, triage rapidly with `1`–`9`, `Delete`,
   and `Command-Z`.

### 4. Launch sequence & `thanksgoodjob` dogfood tie-in

1. **Custom domain & `thanksgoodjob` proxy:** Before launch, serve `docs/` on a custom
   domain (or Cloudflare Pages/Worker route) and optionally wire `thanksgoodjob` through
   its first-party `/tgj/*` path proxy so zero third-party network requests are introduced
   (preserving the `PageTests/release.test.js` invariant while generating `thanksgoodjob`'s
   first high-adblock dogfood dataset).
2. **Show HN:** Lead with local-first architecture (*"folders as source of truth, no DB,
   extended attributes / `Where from` / NTFS streams"*) and the live interactive page.
3. **X & Bluesky:** Post the 35-second demo video directly into conversations about
   disappearing likes/bookmarks and media linkrot.
4. **Communities:** `r/macapps`, `r/DataHoarder`, and Obsidian / PKM forums.
5. **Indie Mac press:** Short personal notes to MacStories, Six Colors, Daring Fireball,
   and TidBITS pointing to the interactive demo on `docs/index.html`.
