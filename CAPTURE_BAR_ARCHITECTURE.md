# Pointer Capture Bar Architecture

This specification defines the unified configuration, candidate-resolution pipeline, UX anatomy, and protocol contract for Universal Like Button's left-hand browser pointer capture bar (`BrowserExtension/captureBar.js` and `BrowserExtension/captureDetectors.js`).

## Design Goals

1. **One configuration across desktop and browser:** `CaptureBarConfiguration` lives in `LikeButtonCore`, persists in `HostSettings` (`settings.json`), projects onto every native-messaging `HostState`, and mirrors read-only to `chrome.storage.local` for synchronous content-script reads. Browser host permissions (`optional_host_permissions`) represent capability only, never a separate copy of policy.
2. **Liberal availability without silent ambiguity:** Right-clicking any commonly saved web target (selection, image/SVG/canvas/CSS background, video, site post/card, link/document, code block, quote, embed, or bare page) opens the left-hand bar with an explicit context strip showing what will be saved and allowing one-click switching when multiple candidates overlap.
3. **One adapter per site:** Bundled site adapters (`x`, `bluesky`, `reddit`, `youtube`, `github`, `pinterest`) power both passive external-reaction recording and active pointer-bar capture through `globalThis.universalLikeButtonSiteExtractors`.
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
| `siteScope` | `"all-sites"` \| `"integrated-sites-only"` \| `"disabled"` | Where the pointer bar is permitted to run. `"all-sites"` dynamically registers `captureBar.js` across `http://*/*` and `https://*/*` whenever browser host permission is granted. `"integrated-sites-only"` restricts the bar to the six statically bundled site adapters without requiring optional host permissions. |
| `availability` | `"everywhere"` \| `"content-only"` \| `"media-and-selections"` \| `"custom"` | High-level coverage preset determining `enabledTargets`. |
| `enabledTargets` | Subset of `["media", "selection", "posts-and-cards", "links", "blocks", "page"]` | Canonical ordered list of enabled target families. Setting a non-`"custom"` `availability` resets `enabledTargets` to that preset. Toggling individual targets recomputes `availability` to the matching preset or `"custom"`. |
| `orientation` | `"horizontal"` \| `"vertical"` | Row or column layout of the reaction strip. Replaces legacy top-level `reactionBarOrientation`. |
| `modifierBehavior` | `"suppress-with-option"` \| `"require-option"` \| `"always"` | Interaction with the Option/Alt key on right-click. Default `"suppress-with-option"` keeps normal right-clicks liberal while letting Option+Right-click bypass the bar for a single click. |
| `hostRules` | Map of normalized lowercase hostname -> `"excluded"` \| `"included"` | Per-host overrides evaluated before built-in editor exclusions (`docs.google.com`, `figma.com`, `miro.com`, `canva.com`, `overleaf.com`, `vscode.dev`, `github.dev`, `excalidraw.com`, etc.). Bounded to 500 entries. |

### Host Precedence

1. Editable DOM targets (`input`, `textarea`, `isContentEditable`, `[role="textbox"]`, `[role="combobox"]`, `.monaco-editor`, `.CodeMirror`, `.cm-editor`, `.ProseMirror`) always suppress the bar.
2. `hostRules[normalizedHost]` takes precedence over `defaultExcludedHosts` (including parent-domain suffix matching on built-in editor hosts is intentionally avoided; exact normalized host matching prevents accidental suppression on unrelated subdomains).
3. Incognito/private contexts never inject or open the bar.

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
| `label` | `string` | Short literal chip title (`Selection`, `Image`, `Video`, `Post`, `Repository`, `Pin`, `Link`, `Document`, `Code`, `Quote`, `Embed`, `Article`, `Page`). |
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
3. `posts-and-cards` (site post/video/repository/pin from bundled adapters; built-in zero-permission reading/research recognizers for Hacker News articles/discussions/comments, arXiv & Highwire Press scholarly papers, direct PDF viewer pages, and Substack essays/cards/notes; or semantic `<article>` / Schema.org `Article`/`BlogPosting`/`NewsArticle` card)
4. `links` (hyperlinks and downloadable document/audio/media links)
5. `blocks` (`<pre>` fenced Markdown code blocks with auto-sized backtick fences and language detection, `<blockquote>` quotes with `<cite>`/`cite`/`<figcaption>` attribution, embedded media `<iframe>`)
6. `page` (canonical page URL + `og:title` / `twitter:title` / `document.title` fallback)

At most four candidates are presented in the context strip.

## 3. UX Anatomy and Placement

- **Context strip:** Compact header directly above the reaction cells displaying the active candidate chip (with discriminator) and any secondary candidate chips. Clicking a reaction immediately saves the active candidate. Clicking another chip switches the active candidate without closing the bar. Trailing actions keep the explicit `Hide on site` button (`aria-label="Hide on <host>"`, recording `hostRules[host] = "excluded"` in one click) separate from the `×` close button (`Close`), which dismisses the bar without changing site rules.
- **Reaction strip:** Preserves 52×52px cells in horizontal row or vertical column orientation, hover/focus ring, saved confirmation highlight, and status pill. When focused, `[` / `]` (or `ArrowLeft` / `ArrowRight` on chips) cycles between capture candidates, keys `1`–`9` save directly under the corresponding reaction, and `Escape` dismisses (restoring prior focus after keyboard invocation).
- **Spatial anchoring:** Anchors to the left of the pointer (`x - MARGIN - width`), flipping right if near the left viewport edge. When `viewportWidth - x < 260` (where Chromium flips its native OS context menu to the left of the pointer), anchors **above** the pointer (`y - MARGIN - height`, or **below** if near the top edge) so the native menu never covers the bar. Always clamps within viewport margins including 320px viewports.
- **Keyboard capture (`open-capture-bar`):** Pressing `⌃⇧L` on macOS (`Alt+Shift+S` elsewhere) triggers `chrome.commands.onCommand` in `background.js`. If `captureBar.js` is already loaded in the active tab, it opens immediately; otherwise `background.js` injects `siteScriptCommon.js`, `captureDetectors.js`, and `captureBar.js` on demand via Chromium's temporary `activeTab` permission (working on any web page without broad host permissions, including PDF viewer tabs where Chromium's PDF plugin consumes pointer right-clicks). `resolveKeyboardCandidates` targets the active selection, focused element, or page, centers the bar on the anchor, shows a compact `[ / ] switch · 1–9 save` hint when multiple candidates exist, and focuses the first reaction so `[` / `]` and `1`–`9` complete the save hands-free.

## 4. Protocol v2 Extensions

### `set-capture-bar-configuration`

Replaces `set-reaction-bar-orientation`. Accepts a partial `captureBar` patch object so macOS Settings, the popup, and one-click per-host mute can update fields atomically under `HostSettingsStore`'s `FileLock`:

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

Replaces `HostState.reactionBarOrientation`. Every `BrowserReply.state` carries the full normalized `captureBar` configuration object.
