# Release, Packaging, and Verification

This document covers reproducible builds, code signing, packaging, and Chrome Web Store distribution for Universal Like Button (`ulb`).

## Open-Source & Official Builds

- Everything in the core desktop application, browser extension, CLI/MCP host, and storage core builds directly from this repository (`ProCapabilities.openSource`).
- Official signed macOS releases link the sibling `ulb-pro` module (`ApplicationAdditions`: its `ProCapabilities`, added store commands, and History window commands/sheets declared in `MIT` `LikeButtonApplicationInterface`) into `runApplication(makeAdditions:)` using `Scripts/package-macos.mjs` (`--repo-dir`, `--project-name`, `--scheme`, `--license-public-key`). That produces one unified binary where all free features work without a key and an optional `$19` one-time offline Ed25519 key unlocks the 11 Pro tools.
- Built directly from this repository, the app has no license UI, no background OCR/link indexing, and no external license-server dependencies.

## macOS Code Signing, Notarization, and Packaging

`project.yml`, `Scripts/signing-identity.mjs`, and `Scripts/package-macos.mjs` read `APPLE_SIGNING_IDENTITY`, `APPLE_TEAM_ID`, and `APPLE_NOTARY_PROFILE` from environment variables and store no team IDs or certificates in the repository.

- **Local contributor builds:** `Scripts/signing-identity.mjs` selects `APPLE_SIGNING_IDENTITY` if set, or the keychain's first `Apple Development` identity when unset. Contributors without an Apple certificate can pass `APPLE_SIGNING_IDENTITY=-` to `xcodebuild` for an ad-hoc local build (note that macOS folder permissions only persist across rebuilds when signed with a stable certificate).
- **Hardened Runtime, Safari Sandbox, Keychain & Sparkle:** Release builds enable `ENABLE_HARDENED_RUNTIME: true` with no entitlements on the main `.app`, while the embedded `Universal Like Button Safari Extension.appex` runs inside `ENABLE_APP_SANDBOX: true` with its team-prefixed App Group entitlement (`Application/SafariExtension/SafariExtension.entitlements`) preserved during inside-out signing. Optional Discord webhook secret URLs (`com.memorysynchub.universal-like-button.discord-webhooks`) and optional Pro Backlog Rescue API tokens (`com.memorysynchub.universal-like-button.backlog-token`, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) use the standard file-based macOS login keychain (`kSecClassGenericPassword`) strictly inside GUI/backfill paths (never linked into `like-button-host`, CLI `export`, or `serve-mcp`), delivering directly over IP-pinned TLS (`https://discord.com/api/v10/webhooks/...` with `wait=true` and zero redirects for Discord; SSRF/DNS-pinned `SafeFetch` for GitHub Stars and Bluesky Likes). Sparkle 2 updates activate only when both `SUFeedURL` and `SUPublicEDKey` are non-empty, and never activate during native-messaging or CLI invocations.
- **Automated DMG & Appcast:** `Scripts/package-macos.mjs` builds `.app`, verifies embedded `Sparkle.framework`, nested bundles, and version/build parity on `Universal Like Button Safari Extension.appex`, signs inside out (never `codesign --deep`), and builds a compressed `.dmg` via `ditto` + `hdiutil`.
- **Official `ulb-pro` Release Flow:** Export `APPLE_SIGNING_IDENTITY` (`Developer ID Application: ...`), `APPLE_TEAM_ID`, and `APPLE_NOTARY_PROFILE`, then build, sign, notarize, staple, and generate the Sparkle appcast from the unified `ulb-pro` checkout:

```bash
node Scripts/package-macos.mjs --release \
  --repo-dir ../ulb-pro \
  --project-name UniversalLikeButtonPro \
  --scheme UniversalLikeButtonPro \
  --license-public-key "<base64-ed25519-public-key>" \
  --copyright "© 2026 Memory Sync Hub LLC" \
  --feed-url "https://github.com/fluffyrabbot/ulb/releases/latest/download/appcast.xml" \
  --download-url "https://github.com/fluffyrabbot/ulb/releases/download/v<version>/UniversalLikeButton-<version>.dmg"
```

The script validates signing credentials, checks the keychain Sparkle Ed25519 key against `SPARKLE_PUBLIC_ED_KEY` in `project.yml`, signs inside out, packages and signs the `.dmg`, notarizes and staples it, signs the Sparkle appcast (`build/release/appcast.xml`), and verifies both artifacts with `spctl --assess`.

For an open-source-only macOS release build, omit `--repo-dir`, `--project-name`, `--scheme`, and `--license-public-key`.

### Release Publishing Choreography

1. **Generate `SHA256SUMS`:** Compute SHA-256 digests for every release artifact (`UniversalLikeButton-<version>.dmg`, `appcast.xml`, and optional Linux tarball) into `SHA256SUMS`:
   ```bash
   shasum -a 256 UniversalLikeButton-<version>.dmg appcast.xml > SHA256SUMS
   ```
2. **Publish GitHub Release assets:** Upload `UniversalLikeButton-<version>.dmg`, the canonical Sparkle `appcast.xml`, and `SHA256SUMS` together to the tagged `fluffyrabbot/ulb` GitHub Release `v<version>` so `releases/latest/download/appcast.xml` always points at the latest notarized build.
3. **Update Homebrew cask:** Update `~/apps/homebrew-tap/Casks/universal-like-button.rb` to the new `version` and `.dmg` SHA-256 so `brew install --cask fluffyrabbot/tap/universal-like-button` installs the exact GitHub Release artifact.
4. **Update `docs/release.js` & verify site:** Set `diskImageAddress` to the published GitHub Releases DMG URL (and `checkoutAddress` / `extensionAddress` only when live), run `npm --workspace=PageTests test`, and verify the site with `Scripts/verify-site.mjs` (when present in the release checkout) or `npm --workspace=PageTests test` plus live HTTP/range checks.
5. **Pin & deploy the canonical subsite:** From `memorysynchub-placeholder` (`memorysynchub.com`), run:
   ```bash
   node subsites.mjs pin /universal-like-button/
   CLOUDFLARE_ACCOUNT_ID=edc30d8f8e11aaf6c06393f7b611a7a7 wrangler deploy
   node check_live_site.mjs
   ```
   Confirm `diskImageAddress`, `appcast.xml`, and video byte-range playback signed out after deploy.

If notarization rejects an artifact, inspect the log with:

```bash
xcrun notarytool log <submission-id> --keychain-profile "$APPLE_NOTARY_PROFILE"
```

## Linux and Windows Host Packaging

On Linux, `sh Scripts/package-linux.sh` builds `like-button-host` with `--static-swift-stdlib`, bundles `UniversalLikeButton_LikeButtonCore` resources (`TablerIcons` and `FluentEmoji`) alongside the binary, and copies `BrowserExtension/` into `build/linux/universal-like-button-<version>-linux-<arch>.tar.gz`.

To verify cross-platform hosts:

```bash
sh Scripts/verify-linux.sh
powershell -ExecutionPolicy Bypass -File Scripts\verify-windows.ps1
```

## Chrome Web Store Extension Packaging

`BrowserExtension/manifest.json` carries a pinned development `"key"` (`jbjfjeoghdlmejoehppmpbckijpiheoj`) for unpacked local runs alongside the Chrome Web Store ID `ebolahjpimdoggellhhphincnkkgnfaj` listed in `BrowserIntegration.storeExtensionIdentifier`.

Package the store archive with:

```bash
npm run package-extension
```

`Scripts/package-extension.mjs` strips `"key"`, excludes hidden/test/`.pem` files, validates the 132-character Chrome Web Store description limit, creates `build/cws/universal-like-button-extension-<version>.zip`, and verifies every manifest-declared and runtime-imported file inside the zip.

### Chrome Web Store Permission Reference

- **Single-purpose statement:** Save images, videos, links, text, and pages—along with posts you react to on supported sites—into your local Universal Like Button folders on your own computer.

| Permission / Host | Justification |
| --- | --- |
| `contextMenus` | Adds the right-click **Save with reaction** menu for images, videos, selections, links, and pages. |
| `nativeMessaging` | Communicates directly with the local `Universal Like Button` / `like-button-host` process on the user's computer; no remote backend exists. |
| `activeTab` | Reads the active tab URL/title from the popup, injects the on-demand helper for **Save image behind link**, and supports on-demand keyboard capture (`⌃⇧L` / `Alt+Shift+S`). |
| `scripting` | Injects **Save image behind link**, on-demand keyboard capture (`activeTab`), optional all-sites pointer capture bar when granted, and `pageCopy.js` only when clipboard-origin attribution is enabled in the local app. |
| `alarms` | Flushes batched daily post counts (when enabled), retries native host connection while disconnected, sends reactions kept while the application could not be reached once a minute until it can be, and checks unpacked `manifest.json` updates only in `development` installs. |
| `storage` | Mirrors local app toggles (`storage.local`), keeps reactions given on a site while the application could not be reached until it can record them (`storage.local`, at most 500 for at most a week, without signed Discord attachment addresses), and caches menu reactions plus volatile daily post-impression FNV-1a digests (`storage.session`, when enabled). |
| `https://cdn.syndication.twimg.com/*` | Resolves direct MP4 URLs when the user explicitly saves or reacts to a video on X. |
| `http://*/*`, `https://*/*` (`optional_host_permissions`) | Optional and off until granted on the welcome page or popup; revoked via `chrome.permissions.remove` when switching away from **All sites**. Powers the right-click pointer capture bar across non-bundled sites. |
| 7 static `content_scripts` sites (`x.com`/`twitter.com`, `youtube.com`, `reddit.com`, `github.com`, `bsky.app`, `pinterest.*`, `discord.com`) | Watches trusted clicks/keys on native site reaction controls, powers the pointer capture bar (including Discord message/attachment capture with canonical permalinks and no post-impression counting), and loads Pro-gated `rescueMode.js` on X, Reddit, and Bluesky (staying inert unless licensed and never auto-scrolling, with zero added permissions); `"incognito": "not_allowed"` disables all execution in private windows. |

### Chrome Web Store Privacy Practices

Answers for the Developer Dashboard **Privacy practices** tab. Every item below is handled on the user's device and passed only to the local native host over `nativeMessaging`; the extension has no server and transmits nothing to the developer.

- **Host permission justification (`https://discord.com/*`):** Runs the content script that, on the user's right-click or keyboard shortcut, extracts the clicked Discord message's text, attachments, and permalink for a local save, and, when the user enables it, records messages the user reacts to with their chosen trigger emoji. Direct Messages are excluded from reaction recording unless the user includes them.
- **Data types to declare:** *Website content* (page titles, addresses, text, images, and video the user saves or reacts to) and *Personal communications* (Discord message text and attachments the user saves or reacts to).
- **Certifications:** user data is not sold to third parties, not used or transferred for purposes unrelated to the single purpose, and not used or transferred to determine creditworthiness or for lending.
- **Update review:** adding a host permission makes Chrome show existing users a "Read and change your data on discord.com" prompt and disable the extension until they accept it. Say so in the release notes, and after publishing, install the previous store version, update it, and confirm the prompt and re-enable path.

## Full Verification Gate

Run all unit, integration, and browser suites on macOS with:

```bash
sh Scripts/verify-macos.sh
```
