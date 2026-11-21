# Release, Packaging & Launch Plan

This document tracks the north-star positioning, monetization model, and pre-launch
engineering gates for shipping Universal Like Button (`ulb`) to external users.

## North-star positioning

- **Primary hook:** *"Own every like you give"* — a native floating drag-and-drop
  reaction button for macOS plus automatic local archival of what you like, bookmark,
  upvote, star, or pin across **X, Bluesky, Reddit, YouTube, GitHub, and Pinterest**,
  saved as ordinary files in Finder (`~/Downloads/ulb`) with no account and no lock-in.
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

## Monetization plan

### v0.1: Free release + optional donations

Ship v0.1 completely free (no paywall, no trial clock, and no license key gating) with an
optional donation link (e.g., Ko-fi / Stripe payment link / GitHub Sponsors) for users
who want to support ongoing development. Removing friction on day one maximizes adoption
on Show HN, `r/macapps`, `r/DataHoarder`, and X/Bluesky while validating organic retention
and demand.

### v0.2+: Optional Pro features (post-validation)

Evaluate paid tiers only after v0.1 demonstrates clear organic pull. Likely candidates for
an optional paid upgrade or subscription (while keeping the local Finder-folder core free):
- Encrypted/convenient cloud backup & cross-device sync
- Optional social sharing / curated collections
- Safari extension and drag-button-onto-content accessibility tier
- Setapp submission once signed, notarized, and validated with initial users

---

## Pre-launch engineering & distribution checklist

### 0. Track 1 — Native macOS app polish
- [x] Native macOS `AppIcon.appiconset` + `docs/icon.png` generated from bundled Tabler
  outline (`Scripts/render_app_icon.swift`), wired via `project.yml`.
- [x] Opt-in **Start at login** (`SMAppService.mainApp`) in Settings → General.
- [x] Automatic refresh on launch when existing browser registration points to a moved or
  deleted copy of the app, plus pre-populated registration status in Settings → Browser.
- [x] **About Universal Like Button** in the menu bar menu (version, build, Tabler MIT
  attribution).

### 1. macOS code signing, notarization, and DMG release

Currently `project.yml` sets `CODE_SIGN_IDENTITY: "-"` and `ENABLE_HARDENED_RUNTIME: false`,
and the local keychain only has an `Apple Development` certificate (`SR2RFBB8D6`). Because
builds are signed ad hoc, macOS re-prompts for Downloads folder access on every rebuild.

- [ ] Provision a `Developer ID Application` certificate in Apple Developer.
- [ ] Update release build configuration for `Developer ID Application` signing with
  `ENABLE_HARDENED_RUNTIME: true` (verify AppKit/Finder/URL-fetching and native messaging
  still pass under Hardened Runtime).
- [ ] Archive, sign, package into a `.dmg`, submit via `xcrun notarytool submit --wait`,
  and staple the notarization ticket (`xcrun stapler staple`).
- [ ] Smoke-test first-launch Downloads permission prompt and browser native-messaging
  launch on a clean macOS user account.
- [ ] Host the notarized `.dmg` and populate `diskImageAddress` in `docs/release.js`.

### 2. Chrome Web Store (CWS) submission & native-messaging ID fix

Currently `BrowserExtension/manifest.json` carries `"key"` to pin extension ID
`jbjfjeoghdlmejoehppmpbckijpiheoj`, which is the sole origin listed in
`Sources/LikeButtonHost/BrowserIntegration.swift` (`allowed_origins`).

- [ ] **Strip `"key"` for CWS packaging:** Chrome Web Store rejects extension zips
  containing `"key"` and assigns a store-generated extension ID. Add a build/zip script
  that strips `"key"` cleanly for store uploads while preserving `"key"` in the repo for
  local unpacked tests. (`BrowserExtension/updateCheck.js` already disables
  self-reloading whenever `installType !== "development"`.)
- [ ] **Dual `allowed_origins` before shipping the DMG:** Upload a CWS draft first to
  capture the permanent CWS extension ID, then include **both** the CWS extension ID and
  the unpacked development ID (`jbjfjeoghdlmejoehppmpbckijpiheoj`) in
  `BrowserIntegration.swift` before building and notarizing the public `.dmg`.
- [ ] **Live-verify Reddit:** `README.md` notes that `BrowserExtension/redditReactions.js`
  has not yet been exercised against live Reddit in a real browser. Verify signed-in
  upvotes/saves and `Count Posts Seen` on live `reddit.com` and `old.reddit.com` before
  CWS submission.
- [ ] **Permissions review:** Prepare concise CWS single-purpose and permission
  justifications (`contextMenus`, `nativeMessaging`, `activeTab`, `scripting`, `alarms`,
  `storage`, `https://cdn.syndication.twimg.com/*`, and the six `content_scripts` hosts),
  or evaluate switching the six sites to `optional_host_permissions` with dynamic
  registration if CWS reviewers request narrower install-time grants.
- [ ] Publish the CWS listing and set `extensionAddress` in `docs/release.js`.
- [ ] Run `Scripts/verify-linux.sh` and `Scripts/verify-windows.ps1` if cross-platform host
  changes are included.

### 3. Launch assets (35-second demo video)

Record a 35-second silent, captioned screen capture (1280×720 or 1920×1080, dark & light
friendly):
1. **0–10s:** Drag a picture, quote, and link onto the floating button → reveal the real
   timestamped files created immediately in Finder (`~/Downloads/ulb`).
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
