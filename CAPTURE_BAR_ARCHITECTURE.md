# Pointer Capture Bar Architecture

This specification defines the unified configuration, candidate-resolution pipeline, UX anatomy, and protocol contract for Universal Like Button's left-hand browser pointer capture bar (`BrowserExtension/captureBar.js`, `BrowserExtension/captureDetectors.js`, and its helper modules `captureDOM.js`, `captureText.js`, `captureProduct.js`, and `captureReading.js`).

## Design Goals

1. **One configuration across desktop and browser:** `CaptureBarConfiguration` lives in `LikeButtonCore`, persists in `HostSettings` (`settings.json`), projects onto every native-messaging `HostState`, and mirrors read-only to `chrome.storage.local` for synchronous content-script reads. Browser host permissions (`optional_host_permissions`) represent capability only, never a separate copy of policy.
2. **Liberal availability without silent ambiguity:** Right-clicking any commonly saved web target (selection, image/SVG/canvas/CSS background, video, site post/card, link/document, code block, quote, embed, or bare page) opens the left-hand bar with an explicit context strip showing what will be saved and allowing one-click switching when multiple candidates overlap.
3. **One adapter per site:** Bundled site adapters (`x`, `bluesky`, `reddit`, `youtube`, `github`, `pinterest`, `discord`) power both passive external-reaction recording and active pointer-bar capture through `globalThis.universalLikeButtonSiteExtractors`. Discord Web captures message transcripts, attachments, and permalinks. Discord reaction recording is opt-in and uses the configured trigger emoji (`🔖` by default). Direct Messages are excluded from reaction recording unless **Include Discord direct messages** is enabled.
4. **Zero-polling and security invariants preserved:** Detection runs strictly on right-click (`contextmenu`, capture phase, passive, never calling `preventDefault()` or `stopPropagation()`). All reaction clicks and candidate switches require `event.isTrusted`. Remote fetches continue through `SafeFetch` (SSRF + DNS pinning + magic-byte checks), and inline SVGs continue through `MediaDownloader.imageType` active-content scrubbing.

## 1. Configuration Contract (`CaptureBarConfiguration`)

Shared enum raw values, preset mappings, default excluded hosts, and defaults are locked in [`TestSupport/captureBarContract.json`](TestSupport/captureBarContract.json) and verified by both `LikeButtonCoreTests` and `BrowserExtensionTests/contract.test.js`.

```json
{
  "siteScope": "all-sites",
  "availability": "everywhere",
  "enabledTargets": ["media", "selection", "posts-and-cards", "links", "blocks", "page"],
  "orientation": "horizontal",
  "modifierBehavior": "suppress-with-option",
  "hostRules": {}
}
```

### Fields

| Field | Values | Semantics |
| --- | --- | --- |
| `siteScope` | `"all-sites"` \| `"integrated-sites-only"` \| `"disabled"` | Where the pointer bar is permitted to run. `"all-sites"` dynamically registers `captureBar.js` across `http://*/*` and `https://*/*` whenever browser host permission is granted. `"integrated-sites-only"` restricts the bar to the seven statically bundled site adapters without requiring optional host permissions. |
| `availability` | `"everywhere"` \| `"content-only"` \| `"media-and-selections"` \| `"custom"` | High-level coverage preset determining `enabledTargets`. |
| `enabledTargets` | Subset of `["media", "selection", "posts-and-cards", "links", "blocks", "page"]` | Canonical ordered list of enabled target families. Setting a non-`"custom"` `availability` resets `enabledTargets` to that preset. Toggling individual targets recomputes `availability` to the matching preset or `"custom"`. |
| `orientation` | `"horizontal"` \| `"vertical"` | Row or column layout of the reaction strip. |
| `modifierBehavior` | `"suppress-with-option"` \| `"require-option"` \| `"always"` | Interaction with the Option/Alt key on right-click. Default `"suppress-with-option"` keeps normal right-clicks liberal while letting Option+Right-click bypass the bar for a single click. |
| `hostRules` | Map of normalized lowercase hostname -> `"excluded"` \| `"included"` | Per-host overrides evaluated before built-in editor exclusions (`docs.google.com`, `figma.com`, `miro.com`, `canva.com`, `overleaf.com`, `vscode.dev`, `github.dev`, `excalidraw.com`, etc.). Bounded to 500 entries. |

### Host Precedence

1. Editable DOM targets (`input`, `textarea`, `isContentEditable`, `[role="textbox"]`, `[role="combobox"]`, `.monaco-editor`, `.CodeMirror`, `.cm-editor`, `.ProseMirror`) always suppress the bar.
2. `hostRules[normalizedHost]` takes precedence over `defaultExcludedHosts` (including parent-domain suffix matching on built-in editor hosts is intentionally avoided; exact normalized host matching prevents accidental suppression on unrelated subdomains).
3. Incognito/private contexts never inject or open the bar.
4. Checkout, cart, billing, and payment pages (`isCheckoutOrPaymentURL` matching dedicated hosts such as `checkout.stripe.com`, `pay.google.com`, `pay.shopify.com`, `checkout.shopify.com`, `checkout.paypal.com`, plus `/checkout`, `/checkouts`, `/cart`, `/basket`, `/bag`, `/payment`, `/billing`, `/order-confirmation`, Shopify `/\d+/checkouts`, Amazon `/gp/buy`/`/gp/cart`, and PayPal `/checkoutnow`) suppress both right-click and keyboard capture so sensitive payment surfaces are never touched.

## 2. Candidate Resolution Pipeline

```mermaid
flowchart LR
    Event["contextmenu (capture, passive)"] --> Guard["Scope, Host, Modifier, Editable Guards"]
    Guard --> Site["Tier 1: Site Adapter (universalLikeButtonSiteExtractors)"]
    Guard --> Generic["Tier 2: Generic Detectors (selection, media, link, block, page)"]
    Site --> Rank["Filter by enabledTargets, Deduplicate, Rank (max 4)"]
    Generic --> Rank
    Rank --> UI["Shadow DOM Pointer Bar (Context Strip + Reactions)"]
```

### Candidate Schema (`CaptureCandidate`)

| Property | Type | Description |
| --- | --- | --- |
| `id` | `string` | Stable per-click deduplication key (canonical kind + URL/content digest). |
| `family` | `TargetFamily` | Configuration target family (`media`, `selection`, `posts-and-cards`, `links`, `blocks`, `page`). |
| `kind` | `BrowserRequest.Kind` | Host save kind (`image`, `video`, `link`, `text`, `page`, `post`). |
| `label` | `string` | Short literal chip title (`Selection`, `Image`, `Video`, `Post`, `Repository`, `Pin`, `Link`, `Document`, `Code`, `Quote`, `Embed`, `Article`, `Section`, `Trope`, `Folder`, `Question`, `Answer`, `Topic`, `Product`, `Page`). |
| `detail` | `string?` | Concise discriminator (`1600×900`, `@nasa`, `24 words`, `swift`, `github.com`). |
| `source` | `"site"` \| `"generic"` | Site-adapter candidates supersede generic candidates with the same canonical target. |
| `address` | `string?` | Canonical `http(s):` or `data:image/*;base64,*` URL for `image`, `video`, `link`, `page`, or `post`. |
| `title` | `string?` | Candidate-specific title passed to the host (post title, anchor text, code block title, clean video/repo title). |
| `text` | `string?` | Text payload for `text` or post words for `post`. |
| `media` | `Array?` | Ordered media descriptors (up to 4) for `post` captures, resolved in the service worker before native-host dispatch. |
| `videoDescriptor` | `object?` | Site-specific streamed-video descriptor (e.g. X `{ source, poster, post }`) resolved in the service worker. |

### Ranking Order

Candidates passing `enabledTargets` are deduplicated (site adapter over generic) and sorted by pointer specificity:

1. `selection` (explicit highlighted text under the pointer)
2. Direct `media` (`video`, `image`, CSS `background-image`, `data:image/*`, standalone `<svg>` ≥ 48×48px, untainted `<canvas>` ≥ 48×48px)
3. `posts-and-cards` (site post/video/repository/pin from bundled adapters; built-in zero-permission reading and research recognizers for Hacker News articles/discussions/comments, arXiv & Highwire Press scholarly papers, direct PDF viewer pages, Substack essays/cards/notes, MediaWiki sections/articles with Wikimedia raster image upgrades, TV Tropes tropes/articles/folders, Stack Exchange answers/questions, and Discourse forum posts/topics; zero-permission `Product` recognizer parsing hovered Microdata product cards, Schema.org JSON-LD `Product`/`ProductGroup`, OpenGraph product tags, and Amazon DOM fallback with marketplace URL canonicalization, single hero image capture, and structured price/brand/availability text fallback; or semantic `<article>` / Schema.org `Article`/`BlogPosting`/`NewsArticle` card)
4. `links` (hyperlinks and downloadable document/audio/media links)
5. `blocks` (`<pre>` fenced Markdown code blocks with auto-sized backtick fences and language detection, `<blockquote>` quotes with `<cite>`/`cite`/`<figcaption>` attribution, embedded media `<iframe>`)
6. `page` (canonical page URL + `og:title` / `twitter:title` / `document.title` fallback)

At most four candidates are presented in the context strip.

## 3. UX Anatomy and Placement

- **Context strip:** Compact header directly above the reaction cells displaying the active candidate chip (with discriminator) and any secondary candidate chips. Clicking a reaction immediately saves the active candidate. Clicking another chip switches the active candidate without closing the bar. Trailing actions keep the explicit `Hide on site` button (`aria-label="Hide on <host>"`, recording `hostRules[host] = "excluded"` in one click) separate from the `×` close button (`Close`), which dismisses the bar without changing site rules.
- **Reaction strip:** Preserves 52×52px cells in horizontal row or vertical column orientation, hover/focus ring, saved confirmation highlight, and status pill. When focused, `[` / `]` (or `ArrowLeft` / `ArrowRight` on chips) cycles between capture candidates, keys `1`–`9` save directly under the corresponding reaction, and `Escape` dismisses (restoring prior focus after keyboard invocation).
- **Spatial anchoring:** Anchors to the left of the pointer (`x - MARGIN - width`), flipping right if near the left viewport edge. When `viewportWidth - x < 260` (where Chromium flips its native OS context menu to the left of the pointer), anchors **above** the pointer (`y - MARGIN - height`, or **below** if near the top edge) so the native menu never covers the bar. Always clamps within viewport margins including 320px viewports.
- **Keyboard capture (`open-capture-bar`):** Pressing `⌃⇧L` on macOS (`Alt+Shift+S` elsewhere) triggers `chrome.commands.onCommand` in `background.js`. If `captureBar.js` is already loaded in the active tab, it opens immediately; otherwise `background.js` injects `siteScriptCommon.js`, `captureDOM.js`, `captureText.js`, `captureProduct.js`, `captureReading.js`, `captureDetectors.js`, and `captureBar.js` on demand via Chromium's temporary `activeTab` permission (working on any web page without broad host permissions, including PDF viewer tabs where Chromium's PDF plugin consumes pointer right-clicks). `resolveKeyboardCandidates` targets the active selection, focused element, or page, centers the bar on the anchor, shows a compact `[ / ] switch · 1–9 save` hint when multiple candidates exist, and focuses the first reaction so `[` / `]` and `1`–`9` complete the save hands-free.

## 4. Protocol v2 Extensions

### `set-capture-bar-configuration`

Replaces legacy `set-reaction-bar-orientation`. Accepts a partial `captureBar` patch object so macOS Settings, the popup, and one-click per-host mute can update fields atomically under `HostSettingsStore`'s `FileLock`:

```json
{
  "version": 2,
  "action": "set-capture-bar-configuration",
  "captureBar": {
    "siteScope": "all-sites",
    "availability": "content-only",
    "enabledTargets": ["media", "selection", "posts-and-cards", "links", "blocks"],
    "orientation": "vertical",
    "modifierBehavior": "suppress-with-option",
    "hostRules": {},
    "hostRule": { "host": "figma.com", "policy": "excluded" }
  }
}
```

At least one patch field must be present; `hostRule.policy: null` removes an explicit rule for `host`.

### Extended `save` Action

`BrowserRequest.Kind` adds `"post"`, and `.save` accepts optional `title` and `media`:

- `title`: Used by `ItemRepository.title(of:)` for links, text/code/quote captures, pages, and posts.
- `kind: "post"`: Requires canonical web `url` plus optional `title`, `media` (up to 4 `image`/`video` URLs fetched in parallel via `SafeFetch`), and `text`. Stores fetched media copies if available, falling back to `text`, then to a canonical `.webloc`/`.url` link—sharing the same download and fallback pipeline as external-reaction archival while filing directly into the chosen button reaction folder.

### `HostState.captureBar`

Every `BrowserReply.state` carries the full normalized `captureBar` configuration object.

### Helper Modules

| File | Responsibility |
| --- | --- |
| `BrowserExtension/captureDOM.js` | Shared DOM helpers, visibility/editable guards, URL normalization, and bounded element traversal. |
| `BrowserExtension/captureText.js` | Selection, fenced Markdown code blocks, blockquotes with citations, and rendered article prose extraction (`extractLiveArticleText`). |
| `BrowserExtension/captureProduct.js` | Zero-permission `Product` recognizer parsing Microdata, Schema.org JSON-LD `Product`/`ProductGroup`, OpenGraph product tags, and marketplace URL canonicalization. |
| `BrowserExtension/captureReading.js` | Zero-permission reading/research recognizers (Hacker News, arXiv & Highwire Press papers, PDFs, Substack, MediaWiki + Wikimedia raster upgrades, TV Tropes, Stack Exchange, Discourse). |
| `BrowserExtension/captureDetectors.js` | Orchestrates Tier 1A site adapters and Tier 1B helper modules into deduplicated, ranked `CaptureCandidate` lists (max 4). |
| `BrowserExtension/captureBar.js` | Shadow DOM pointer/keyboard capture UI, candidate chip strip, focus management, and viewport-safe anchoring. |

## 5. Site Recognizer Architecture and Admission Criteria

Universal Like Button separates active capture recognizers from passive external-reaction adapters to minimize browser host permissions and maintenance burden:

- **Tier 1A — Bundled Passive + Active Site Adapters (`manifest.json` + Swift `ExternalReaction`):** Reserved for sites with high passive Save/Like/Bookmark/Upvote volume and high link-rot or purge risk where watching native controls adds immediate archival coverage. Requires static `host_permissions`, Swift CDN allowlists in `ValidatedBrowserRequest`, `ReferrerPolicy` rules where required, and cross-language contract entries.
- **Tier 1B — Zero-Permission Live-DOM Recognizers (`BrowserExtension/captureDetectors.js`):** Runs strictly inside `readingSiteCandidatesAt` after Tier 1A site adapters yield no candidates. Requires zero additional `manifest.json` permissions, zero network calls, zero live-DOM mutations, bounded traversal (`TreeWalker` / `matchingElements` budgets), and same-origin validation for extracted permalinks and canonical URLs. Platform-engine fingerprints (`MediaWiki`, `Discourse`, `Stack Exchange`, Schema.org JSON-LD) are preferred over per-domain selectors when one recognizer covers an entire ecosystem.

### Image-Upgrade Rules

| Site / Origin | Pattern | Target Upgrade | Constraints |
| --- | --- | --- | --- |
| **X** (`pbs.twimg.com`) | `/media/...` | `?format=jpg&name=orig` (or native animated GIF / highest-bitrate MP4 via syndication) | Restricted to X media hosts. |
| **Bluesky** (`cdn.bsky.app`) | `/img/feed_thumbnail/...` | `/img/feed_fullsize/...` | Preserves post media order; excludes avatar and link-card thumbnails. |
| **Reddit** (`i.redd.it` / `preview.redd.it`) | Post `content-href` / `data-url` | Direct `i.redd.it` original when single-image post matches | Verified via `SafeFetch` allowlist. |
| **Pinterest** (`i.pinimg.com`) | Highest-width `srcset` entry | Original image candidate | Bounded `srcset` parse (max 64 entries). |
| **Wikimedia** (`upload.wikimedia.org`) | `https://upload.wikimedia.org/wikipedia/<project>/thumb/<h1>/<h2>/<file>/<thumb>` | `https://upload.wikimedia.org/wikipedia/<project>/<h1>/<h2>/<file>` | Raster originals only (`.png`, `.jpg`, `.jpeg`, `.gif`, `.webp`); exact origin and MD5 prefix check (`h2` starts with `h1`); excludes `.svg`, `.pdf`, `.tif`, `.tiff`, `.djvu`, `.xcf`, and video thumbnails. |

### Site Recognizer Catalog

1. **Batch 1 — Shipped Zero-Permission Recognizers (Tier 1B):** Hacker News (articles, discussions, comments), arXiv & Highwire Press scholarly papers, direct PDF viewer tabs, Substack (essays, archive cards, notes), MediaWiki (sections, articles, Wikimedia raster upgrades across Wikipedia/Commons/ArchWiki/Wiki.gg/Miraheze/Fandom), TV Tropes (tropes, articles, folders with spoiler text preserved), Stack Exchange Network (answers with fenced code, questions), and Discourse forums (posts, opening topics).
2. **Batch 2 — Planned Zero-Permission Recognizers (Tier 1B):** Archive of Our Own (works, chapters, EPUB/PDF download links), Schema.org `Recipe` JSON-LD, Are.na (blocks, channels), ArtStation, Bandcamp (albums, tracks, full-res cover art), Internet Archive / Wayback Machine (unwrapped snapshot metadata and file assets), and media catalogs (Letterboxd, IMDb, Goodreads).
3. **Batch 3 — Planned Bundled Passive Adapters (Tier 1A):** Tumblr (Likes/Saves and `media.tumblr.com` high-res copies), Pixiv (Bookmarks/Likes with `Referer` policy for `i.pximg.net`), and Archive of Our Own passive Bookmark/Kudos recording.
