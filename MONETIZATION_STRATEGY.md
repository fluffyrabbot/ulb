# Universal Like Button (`ulb`) — Monetization, Open-Core & Portfolio Strategy

> **Status:** Locked `v1` strategy balancing local-first trust, organic discovery, career/portfolio signal, and low-maintenance indie Mac income.  
> **North Star:** Public open-core macOS showcase + closed `LikeButtonPro` add-on (`$10` default, `$5` floor Pay-What-You-Want) with strict caps on support/maintenance drag.

---

## 1. Core Thesis & Non-Negotiable Guardrails

### Positioning
**"Remember everything you care to remember."**  
Universal Like Button is a native macOS floating drag-and-drop reaction button paired with automatic local archival of reactions given across **X, Bluesky, Reddit, YouTube, GitHub, and Pinterest**—stored as ordinary files in Finder (`~/Universal Like Button/<emoji + reaction>/`, or any chosen folder) with OS-native provenance (`xattrs` + Finder *"Where from"*), built-in read-only MCP access (`serve-mcp`), no account, no cloud database, and no lock-in.

### Architectural & Brand Invariants
- **Folders remain the source of truth:** Never cap reaction counts (folders in Finder *are* reactions) and never gate basic saving, History viewing, `Command-R` Review, JSONL `export`, or Finder access behind a paywall.
- **Zero app phone-home:** `LikeButtonMacOS` makes zero outbound analytics or license-activation calls, preserving the exact privacy claims in `docs/index.html` (`#privacy`) and `PageTests/release.test.js`.
- **Manifest-to-copy parity:** Every permission in `BrowserExtension/manifest.json` stays documented word-for-word on `docs/index.html`.

---

## 2. Open-Core Architecture & Portfolio Leverage

Because ULB connects to Chromium via `nativeMessaging`, runs scripts across 6 sites, and optionally observes pasteboard change counts, **making the entire core app and extension auditable on GitHub** eliminates privacy skepticism on Show HN / `r/macapps`, unlocks open-source Mac directories, and puts 100% of the systems and AppKit/SwiftUI craft in public view as a hiring/portfolio artifact.

### Repository Boundary & Clean Swift Seam (Tweak 1)

| Repository | Contents | Role |
|---|---|---|
| **Public Repo (`UniversalLikeButton`)** | `BrowserExtension/`, `LikeButtonCore`, `LikeButtonHost`, `LikeButtonMacOS`, `CLinuxFileSystem`, `CWindowsSystem`, `Tests/`, `BrowserExtensionTests/`, `PageTests/`, `docs/` | Compiles cleanly out of the box and passes `swift test` + Playwright suites standalone via a lightweight `ProFeatures` protocol seam defaulting to `NoOpProFeatures`. Enables community DOM-fix PRs and serves as a complete public systems/macOS portfolio showcase. |
| **Private Release Repo (`LikeButtonPro`)** | Vision OCR indexer, `MCP Pro` semantic/OCR extensions, Personal Archive Import workflows, Ed25519 offline license verifier, and Developer ID / Sparkle release pipeline | Links `UniversalLikeButton` + `LikeButtonPro` to build the signed, notarized `.dmg` and Sparkle `appcast.xml` (avoiding ad-hoc rebuild TCC folder re-prompts for end users). |

### Public Repo Licensing: `MIT` + `GPLv3` Split (Tweak 2 — Locked)
Use a **100% OSI-approved Open Source** split across the public repository so you can call ULB **"Open Source"** without asterisks on Show HN, resumes, and strict directories (`open-source-mac-os-apps`), while still blocking closed-source Mac App Store subscription clones:

| Scope | License | Why |
|---|---|---|
| **`BrowserExtension/`, `Sources/LikeButtonCore/`, `Sources/LikeButtonHost/`, `Sources/LikeButtonHostCommand/`, `Sources/CLinuxFileSystem/`, `Sources/CWindowsSystem/`, `docs/`, Tests** | **`MIT`** (`LICENSE-MIT` + `BrowserExtension/LICENSE`) | **Zero-CLA community PRs** on broken site DOM selectors (`xReactions.js`, `redditReactions.js`, etc.) and cross-platform host fixes—MIT contributions can be shipped inside your commercial binary automatically without copyright assignment. Maximizes library portability signal for hiring. |
| **`Sources/LikeButtonMacOS/`, `Application/`** | **`GPL-3.0-only`** (unmodified root `LICENSE`) | Blocks opportunistic Mac App Store `$9.99/week` clone scammers (Apple's FairPlay DRM violates `GPLv3` without the copyright holder's grant, giving clean takedown grounds), while allowing you as copyright owner to link private `LikeButtonPro` in official DMG and Setapp builds. |

**Four Operational Nuances to Keep This Airtight:**
1. **Keep Root `LICENSE` Unmodified for GitHub's Scanner:** Place the exact, unmodified `GPL-3.0` text in root `LICENSE` and unmodified `MIT` text in `LICENSE-MIT` (explaining the directory split in `README.md`, never by prepending prose to `LICENSE`), so GitHub's `licensee` parser automatically badges the repo as OSI `GPL-3.0` rather than *"Unknown"*.
2. **CLA Only on `Sources/LikeButtonMacOS/`:** External PRs to `BrowserExtension/` or `LikeButtonCore`/`LikeButtonHost` need no paperwork (they are `MIT`). Only PRs touching `Sources/LikeButtonMacOS/` or `Application/` require a 1-click GitHub CLA (granting permission to include in official `LikeButtonPro` / Setapp builds) or a clean re-implementation by you.
3. **Trademark & Name Carve-Out:** Add a two-line Trademark notice in `README.md` reserving the name **"Universal Like Button"**, bundle identifier (`io.github.fluffyrabbot.universal-like-button`), and official app icon for official builds—requiring redistributed forks to rename themselves and giving instant trademark takedown grounds on the Mac App Store and Chrome Web Store.
4. **Preserve Bundled Icon Notices:** Keep existing MIT notices in `Sources/LikeButtonCore/Resources/TablerIcons/LICENSE` and `FluentEmoji/LICENSE` intact alongside `AboutPanel.swift` attribution.

### README "Engineering Highlights" Callout (Tweak 3)
Add a concise ~10-line **Engineering Highlights** jump-table near the top of `README.md` so skimming engineers, hiring managers, and Show HN readers immediately spot the strongest technical work buried deep in `Decisions`:
- Cross-platform filesystem concurrency (`flock` / `LockFileEx`) & the 1-in-4 Windows directory-listing race fix.
- Platform-independent TrueType glyph outline extraction (`TrueTypeOutlines.swift`) rendering identical Tabler icons across Core Text and browser SVG without platform font APIs.
- OS-native file provenance across three kernels (macOS `xattrs` + *"Where from"*, Linux `xdg.origin.url`, Windows NTFS alternate data streams + `Zone.Identifier`) and NFC/Windows-safe portable filenames.
- Zero-dependency stdio JSON-RPC `ModelContextServer` (`serve-mcp`) + cross-language Swift↔JS SSOT contract tests.
- Perceptual ink-density measurement (`ThumbnailBacking`) and block-aware browser text-fragment deep links (`PassageAddress`).

---

## 3. Pricing, Optics & Zero-Nag UX

### Why `$10` Default / `$5` Floor PWYW Works Best Here
1. **"Tip Jar With Real Teeth":** Passive donation links convert at ~0.1%. Tying appreciation to concrete, genuinely useful Pro upgrades (OCR + `MCP Pro` + Archive Import) plus signed/notarized Sparkle convenience converts **10×–20× better than a tip jar**—including among Homebrew Cask installers who never visit the website.
2. **Zero Price Friction & Global Goodwill:** `$10` default (`$10` / `$15` / `$25` buttons) sits right in the *GoodLinks* / *Dropover* *"instant buy"* sweet spot, while sliding down to a **`$5` floor** keeps Merchant-of-Record fixed fees reasonable (~14% vs ~30% at `$2`), filters out `$2` support noise, and gives students or global buyers an effortless goodwill price.
3. **`v1.x` Perpetual (No 1-Year Cutoff Trap):** One purchase covers all `v1.x` updates (charge again only at a major `v2.0`), avoiding Sparkle 2 downgrade traps and Chrome Web Store protocol mismatches.

### Tier Breakdown

| Tier | Price | What's Included |
|---|---|---|
| **Core (Open-Core, Free Forever)** | **$0** | Everything showcased on `docs/index.html` today: floating drag-and-drop button, unlimited Finder-folder reactions, 6-site passive capture, History grid/list/sessions, `Command-R` Review triage, Quick Look, clipboard passage deep-links, `ReactionRates`, shareable `#set=` `ReactionCard`, JSONL `export`, keyword `serve-mcp`, and headless Linux/Windows host. |
| **Pro (`v1.x` Perpetual PWYW)** | **`$10` default, `$5` minimum** *(`$10` / `$15` / `$25` presets, slider/input down to `$5`)* | Unlocks **Vision OCR Search**, **`MCP Pro` image-text retrieval**, and **unlimited Personal Archive Import** across all `1.x` releases, plus upcoming `1.x` Pro additions (e.g., Obsidian/PKM Markdown export, Safari support). |

### Calm, Timer-Free In-App Discovery
- **No countdown banners, nag modals, or crippled core features.**
- **Inline OCR Preview:** History search runs local Vision OCR and quietly notes *"Also found in N images (Pro OCR)"* so users see real matches in their own screenshots before unlocking Pro.
- **50-Item Test Import:** **Personal Archive Import** lets any user run a free **50-item sample import** straight into Finder so they verify real files and provenance on disk before paying `$5–$10+`.

---

## 4. Lean Day-1 Pro Wedge (1–2 Week Pre-Launch Build)

Ship a compact, zero-fragility Pro layer *before* the public Show HN launch so launch-week appreciation converts immediately:

### Pillar 1 — On-Device Apple Vision OCR + `MCP Pro`
- Uses macOS built-in `VNRecognizeTextRequest` (zero external ML model downloads, zero network calls, milliseconds per image) stored in a lightweight local cache outside visible reaction items.
- Makes text inside screenshots, diagrams, receipts, memes, and slides searchable both in **History (`⌘F`)** and via **`serve-mcp` (`MCP Pro`)** for Claude Desktop, Claude Code, and Cursor.

### Pillar 2 — Personal Archive Import (Safe Backfill)
Framed calmly as **"Personal Archive Import"** (never marketed as an "X scraper" or "video downloader"):
- **Clean API / File Importers:** **GitHub Stars**, **Bluesky Likes & Saved Posts** (ATProto), and **Browser Bookmarks HTML**.
- **X / Saved-Feed Rescue:**
  1. **User-Scrolled "Archive as I Scroll" Mode:** Triggered from `LikeButtonMacOS` while the user manually scrolls `x.com/i/bookmarks` (or Bluesky/Reddit Saved tabs) in their signed-in Chromium browser—reusing `xReactions.js` / `xDom.js` at human scroll speed with zero 24-hour archive wait and zero automated bot scraping.
  2. **Offline `like.js` Archive Import:** Parses X's official data export (`like.js`) immediately into dated local text/link items (with optional slow, throttled media recovery and an honest *"Recovered N of M"* summary).

---

## 5. Checkout & Zero-Server Offline Licensing

- **Merchant of Record:** **Polar** or **Paddle** (handles global VAT/sales tax and `$10` default / `$5` floor PWYW).
- **Stateless Ed25519 License Keys (`ULB1-...`):**
  - On checkout completion, a ~40-line **database-free Cloudflare Worker** signs `{email, edition: "v1", issuedAt}` with an Ed25519 private key and displays/emails the portable key.
  - `LikeButtonPro` verifies the signature **100% offline** via Apple `CryptoKit` (`Curve25519.Signing`)—zero license database to maintain and zero outbound network requests from the Mac app.

---

## 6. Landing Page, Launch Channels & Deferred Scope

- **Landing Page (`docs/index.html`):** Keep *"Remember everything you care to remember"* + the live interactive floating button hero intact, surface the public GitHub repository (`sourceAddress` in `docs/release.js`) + engineering highlights, add a calm `$10` (`$5+` PWYW) Pro section, and show a clean *"On iPhone? Send this link to your Mac"* state for mobile visitors.
- **Organic Launch First:** Show HN, `r/macapps`, `r/DataHoarder`, `awesome-mac` / open-source Mac lists, Homebrew Cask, Obsidian/PKM & Claude/MCP communities, 35-second silent workflow video on X/Bluesky, `#set=` `ReactionCard` sharing, and indie Mac press outreach (*MacStories*, *Six Colors*, *Daring Fireball*, *TidBITS*).
- **Post-v1 Expansion:** Apply to **Setapp** once signed, notarized, and validated; defer paid ad experiments until organic baselines are established; prioritize Obsidian Markdown export and Safari Web Extension next.
- **Explicitly Cut:** Hosted cloud sync, Team/Studio shared vaults, paid Windows/Linux desktop GUIs, Pocket importer, and `yt-dlp` hooks.
