// SPDX-License-Identifier: MIT
// Shared classic-script utilities, protocol constants, and CaptureBarConfiguration normalization
// exposed on `globalThis.universalLikeButtonCommon` so content scripts (`captureDetectors.js`,
// `captureBar.js`, `reactionWatcher.js`, `pageCopy.js`, `xDom.js`, and per-site adapters)
// share one implementation with zero build step.

(() => {
  // A copy left in a page by the extension as it was before an update or a reload may
  // hold a dead connection or speak an older protocol. Only a copy that still reaches
  // the extension and was loaded with this same version is kept; any other is replaced,
  // so the scripts put into the page after this one are given this version's copy.
  const api = globalThis.browser ?? globalThis.chrome;
  const EXTENSION_VERSION = api?.runtime?.getManifest?.()?.version ?? null;
  const existing = globalThis.universalLikeButtonCommon;
  if (existing?.api?.runtime?.id && existing.EXTENSION_VERSION === EXTENSION_VERSION) return;

  const CAPTURE_BAR_REACTIONS_MESSAGE_TYPE = "capture-bar-reactions";
  const CAPTURE_BAR_SAVE_MESSAGE_TYPE = "capture-bar-save";
  const CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE = "capture-bar-hide-host";
  const CAPTURE_BAR_OPEN_KEYBOARD_MESSAGE_TYPE = "capture-bar-open-keyboard";
  const CAPTURE_BAR_SETTING_KEY = "captureBarConfiguration";
  const ALL_SITES_ACCESS_KEY = "allSitesAccessGranted";
  const CLIPBOARD_ORIGIN_SETTING_KEY = "notesClipboardOrigin";
  const PAGE_COPY_MESSAGE_TYPE = "page-copy";
  const EXTERNAL_REACTION_MESSAGE_TYPE = "external-reaction";
  const EXTERNAL_REACTIONS_SETTING_KEY = "externalReactions";
  const RECORDED_CHECK_MESSAGE_TYPE = "external-reactions-recorded-check";
  const POSTS_SEEN_SETTING_KEY = "countsPostsSeen";
  const POSTS_SEEN_MESSAGE_TYPE = "posts-seen";
  const REACTION_COUNTED_MESSAGE_TYPE = "reaction-counted";
  const SITE_CHECK_MESSAGE_TYPE = "site-check";
  /** What a check of a site's page may find, from least to most (see `SiteCheckFinding`). */
  const SITE_CHECK_FINDINGS = Object.freeze(["nothing", "post", "control"]);
  const DISCORD_SAVE_EMOJI_SETTING_KEY = "discordSaveEmoji";
  const DISCORD_INCLUDE_DMS_SETTING_KEY = "discordIncludeDirectMessages";
  const DEFAULT_DISCORD_SAVE_EMOJI = "🔖";
  const BACKLOG_RESCUE_AVAILABLE_KEY = "backlogRescueAvailable";
  const RESCUE_LIST_KEYS_MESSAGE_TYPE = "rescue-list-keys";
  const RESCUE_START_MESSAGE_TYPE = "rescue-start";

  const MAXIMUM_SEEN_ADDRESSES = 200;
  const MAXIMUM_COPY_COUNT = 4;
  const MAXIMUM_TEXT_LENGTH = 200;
  const CAPTURE_BAR_MAXIMUM_CANDIDATES = 4;
  const CAPTURE_BAR_MAXIMUM_HOST_RULES = 500;
  const PRODUCT_FIELD_LIMITS = Object.freeze([
    ["price", 200],
    ["currency", 16],
    ["brand", 200],
    ["merchant", 200],
    ["sku", 200],
    ["availability", 200],
  ]);
  const GRAPHEME_SEGMENTER =
    typeof Intl !== "undefined" && typeof Intl.Segmenter === "function"
      ? new Intl.Segmenter(undefined, { granularity: "grapheme" })
      : null;
  const TEXT_ENCODER = typeof TextEncoder === "function" ? new TextEncoder() : null;

  const CAPTURE_BAR_SITE_SCOPES = ["all-sites", "integrated-sites-only", "disabled"];
  const CAPTURE_BAR_AVAILABILITIES = ["everywhere", "content-only", "media-and-selections", "custom"];
  const CAPTURE_BAR_TARGET_FAMILIES = ["media", "selection", "posts-and-cards", "links", "blocks", "page"];
  const CAPTURE_BAR_MODIFIER_BEHAVIORS = ["suppress-with-option", "require-option", "always"];
  const CAPTURE_BAR_HOST_POLICIES = ["excluded", "included"];

  const CAPTURE_BAR_AVAILABILITY_PRESETS = {
    everywhere: ["media", "selection", "posts-and-cards", "links", "blocks", "page"],
    "content-only": ["media", "selection", "posts-and-cards", "links", "blocks"],
    "media-and-selections": ["media", "selection", "links"],
  };

  const CAPTURE_BAR_DEFAULT_EXCLUDED_HOSTS = [
    "canva.com",
    "docs.google.com",
    "excalidraw.com",
    "figma.com",
    "github.dev",
    "miro.com",
    "overleaf.com",
    "sheets.google.com",
    "slides.google.com",
    "vscode.dev",
    "www.canva.com",
    "www.figma.com",
    "www.overleaf.com",
  ];
  const DEFAULT_EXCLUDED_HOST_SET = new Set(CAPTURE_BAR_DEFAULT_EXCLUDED_HOSTS);

  const CAPTURE_BAR_DEFAULTS = {
    siteScope: "all-sites",
    availability: "everywhere",
    enabledTargets: [...CAPTURE_BAR_AVAILABILITY_PRESETS.everywhere],
    orientation: "horizontal",
    modifierBehavior: "suppress-with-option",
    hostRules: {},
  };

  /** Parses `href` (optionally against `base`), returning `null` instead of throwing. */
  function parseURL(href, base) {
    if (typeof href !== "string" || !href.trim() || href.length > 8192 || /[\\\x00-\x1f\x7f]/.test(href)) return null;
    if (/^[a-z][a-z\d+.-]*:/i.test(href) && !/^https?:\/\/[^/\s]/i.test(href)) return null;
    try {
      const url = base === undefined ? new URL(href) : new URL(href, base);
      return isWebAddress(url.href) ? url : null;
    } catch {
      return null;
    }
  }

  /** Whether an address is one the application can fetch: http or https. */
  function isWebAddress(address) {
    if (typeof address !== "string" || address.length > 8192 || !/^https?:\/\/[^/\\\s]/i.test(address) || /[\s\\\x00-\x1f\x7f]/.test(address)) return false;
    try {
      const url = new URL(address);
      return Boolean(url.hostname) && !url.username && !url.password;
    } catch {
      return false;
    }
  }

  /** Whether an address is an inline base64-encoded image data URL. */
  function rasterArtwork(address) {
    return typeof address === "string" && address.length <= 4_000_000 && /^data:image\/(?:png|jpeg|gif|webp);base64,[A-Za-z0-9+/]+={0,2}$/i.test(address);
  }

  function isInlineImageAddress(address) {
    if (!rasterArtwork(address)) return false;
    const [mime, bytes] = address.split(",", 2);
    switch (mime.toLowerCase()) {
      case "data:image/png;base64": return /^iVBORw0KGg[opqr]/.test(bytes);
      case "data:image/jpeg;base64": return bytes.startsWith("/9j/");
      case "data:image/gif;base64": return bytes.startsWith("R0lGODdh") || bytes.startsWith("R0lGODlh");
      case "data:image/webp;base64": {
        try {
          const header = atob(bytes.slice(0, 16));
          return header.startsWith("RIFF") && header.slice(8) === "WEBP";
        } catch { return false; }
      }
      default: return false;
    }
  }

  function matchingElements(root, selector) {
    if (!root) return [];
    const matches = [];
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
    for (let visited = 0; visited < 8192 && matches.length < 1024; visited++) {
      const element = walker.nextNode();
      if (!element) break;
      if (element.matches(selector)) matches.push(element);
    }
    return matches;
  }

  /** An address without its query or hash, for telling whether two name the same file. */
  function withoutQuery(address) {
    const url = parseURL(address);
    return url ? url.origin + url.pathname : null;
  }

  /** Normalizes a hostname for host-rule comparison, matching Swift `CaptureBarConfiguration.normalizeHost`. */
  function normalizeHost(raw) {
    if (typeof raw !== "string") return null;
    // Foundation's whitespacesAndNewlines also includes U+200B.
    const host = raw.replace(/^[\p{White_Space}\u200b]+|[\p{White_Space}\u200b]+$/gu, "")
      .toLowerCase().replace(/\.+$/, "");
    if (!host || host.length > 253 || host.startsWith(".") || host.includes("..")) return null;
    return /[^a-z0-9.-]/.test(host) ? null : host;
  }

  function isDefaultExcludedHost(rawHost) {
    return DEFAULT_EXCLUDED_HOST_SET.has(normalizeHost(rawHost));
  }

  /** Deduplicates and orders target families in canonical contract order. */
  function canonicalCaptureTargets(targets) {
    if (!Array.isArray(targets)) return [...CAPTURE_BAR_DEFAULTS.enabledTargets];
    const set = new Set(targets.filter((target) => CAPTURE_BAR_TARGET_FAMILIES.includes(target)));
    return CAPTURE_BAR_TARGET_FAMILIES.filter((target) => set.has(target));
  }

  /** Resolves the named availability preset matching a canonical target list, or `"custom"`. */
  function availabilityForTargets(targets) {
    const canonical = canonicalCaptureTargets(targets);
    for (const [preset, presetTargets] of Object.entries(CAPTURE_BAR_AVAILABILITY_PRESETS)) {
      if (canonical.length === presetTargets.length && canonical.every((value, index) => value === presetTargets[index])) {
        return preset;
      }
    }
    return "custom";
  }

  /** Normalizes a raw `CaptureBarConfiguration` object with resilient fallbacks. */
  function normalizeCaptureBarConfiguration(raw) {
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
      return {
        ...CAPTURE_BAR_DEFAULTS,
        enabledTargets: [...CAPTURE_BAR_DEFAULTS.enabledTargets],
        hostRules: {},
      };
    }
    const siteScope = CAPTURE_BAR_SITE_SCOPES.includes(raw.siteScope) ? raw.siteScope : CAPTURE_BAR_DEFAULTS.siteScope;
    const orientation = raw.orientation === "vertical" || raw.orientation === "horizontal" ? raw.orientation : CAPTURE_BAR_DEFAULTS.orientation;
    const modifierBehavior = CAPTURE_BAR_MODIFIER_BEHAVIORS.includes(raw.modifierBehavior)
      ? raw.modifierBehavior
      : CAPTURE_BAR_DEFAULTS.modifierBehavior;

    const rawTargets = raw.enabledTargets;
    let enabledTargets;
    let availability;
    // Swift decodes the entire array as [String] before dropping unknown families.
    if (Array.isArray(rawTargets) && [...rawTargets].every((target) => typeof target === "string")) {
      enabledTargets = canonicalCaptureTargets(rawTargets);
      availability = raw.availability === "custom" ? "custom" : availabilityForTargets(enabledTargets);
    } else {
      availability = CAPTURE_BAR_AVAILABILITIES.includes(raw.availability) ? raw.availability : CAPTURE_BAR_DEFAULTS.availability;
      enabledTargets = [...(CAPTURE_BAR_AVAILABILITY_PRESETS[availability] ?? CAPTURE_BAR_DEFAULTS.enabledTargets)];
    }

    const hostRules = {};
    const rawHostRules = raw.hostRules;
    // Swift likewise decodes the entire dictionary as [String: String].
    if (rawHostRules && typeof rawHostRules === "object" && !Array.isArray(rawHostRules) &&
        Object.values(rawHostRules).every((policy) => typeof policy === "string")) {
      let count = 0;
      // Swift compares strings in canonical Unicode order.
      const keys = Object.keys(rawHostRules).sort((left, right) => {
        const first = left.normalize("NFC");
        const second = right.normalize("NFC");
        return first < second ? -1 : first > second ? 1 : 0;
      });
      for (const key of keys) {
        const policy = rawHostRules[key];
        if (!CAPTURE_BAR_HOST_POLICIES.includes(policy)) continue;
        const normalized = normalizeHost(key);
        if (!normalized) continue;
        if (!Object.hasOwn(hostRules, normalized)) {
          if (count >= CAPTURE_BAR_MAXIMUM_HOST_RULES) break;
          count += 1;
        }
        hostRules[normalized] = policy;
      }
    }

    return { siteScope, availability, enabledTargets, orientation, modifierBehavior, hostRules };
  }

  function bundledSiteMatches(manifest = api?.runtime?.getManifest?.()) {
    return [...new Set((manifest?.content_scripts ?? []).flatMap((script) => script.matches ?? []))];
  }

  function matchesPattern(url, pattern) {
    if (!isWebAddress(url)) return false;
    const match = /^(https?|\*):\/\/(\*\.)?([^/]+)\/\*$/i.exec(pattern);
    if (!match) return false;
    const [, scheme, wildcard, host] = match;
    const parsed = new URL(url);
    return (scheme === "*" || parsed.protocol === `${scheme.toLowerCase()}:`) &&
      (parsed.hostname === host.toLowerCase() || (Boolean(wildcard) && parsed.hostname.endsWith(`.${host.toLowerCase()}`)));
  }

  function isIntegratedSite(url, manifest) {
    return bundledSiteMatches(manifest).some((pattern) => matchesPattern(url, pattern));
  }

  function isPassiveSiteAllowed(config, address, allSitesAccess, manifest) {
    if (!isWebAddress(address) || config.siteScope === "disabled") return false;
    return (config.siteScope === "all-sites" && allSitesAccess === true) || isIntegratedSite(address, manifest);
  }

  function isDiscordDirectMessagePage(address) {
    const url = parseURL(address);
    return url?.origin === "https://discord.com" && /^\/channels\/(?:@|%40)me(?:\/|$)/.test(url.pathname);
  }

  // Read once, then apply changes by key so a delayed initial read cannot restore old policy.
  function observeLocalSettings(keys, apply) {
    const values = {};
    const changed = new Set();
    let disposed = false;
    let initialized = false;
    const update = (changes, area) => {
      if (area !== "local" || disposed) return;
      const affected = keys.filter((key) => Object.hasOwn(changes, key));
      if (affected.length === 0) return;
      for (const key of affected) {
        changed.add(key);
        values[key] = changes[key].newValue;
      }
      if (initialized) apply(values);
    };

    api.storage?.onChanged?.addListener(update);
    const pending = api.storage?.local?.get(keys);
    const ready = (pending?.then
      ? pending.then((stored) => {
          if (disposed || !stored) return;
          for (const key of keys) {
            if (!changed.has(key)) values[key] = stored[key];
          }
          initialized = true;
          apply(values);
        })
      : Promise.resolve()
    ).catch(() => {});
    return {
      ready,
      dispose() {
        disposed = true;
        try { api.storage?.onChanged?.removeListener(update); } catch {}
      },
    };
  }

  /** Whether the pointer capture bar is allowed on `rawHost` under `config`. */
  function isHostAllowedByCaptureBar(config, rawHost, address = `https://${normalizeHost(rawHost)}/`) {
    const normalizedConfig = normalizeCaptureBarConfiguration(config);
    if (normalizedConfig.siteScope === "disabled") return false;
    const host = normalizeHost(rawHost);
    if (!host) return false;
    if (normalizedConfig.siteScope === "integrated-sites-only" && !isIntegratedSite(address)) return false;
    if (Object.hasOwn(normalizedConfig.hostRules, host)) {
      return normalizedConfig.hostRules[host] === "included";
    }
    return !DEFAULT_EXCLUDED_HOST_SET.has(host);
  }

  /** Whether a right-click's Option/Alt modifier satisfies `config.modifierBehavior`. */
  function isModifierSatisfied(config, altKey) {
    const behavior = config?.modifierBehavior ?? CAPTURE_BAR_DEFAULTS.modifierBehavior;
    if (behavior === "require-option") return Boolean(altKey);
    if (behavior === "always") return true;
    return !altKey;
  }

  // Host vector icons consist solely of filled paths. Reconstruct those primitives
  // explicitly, so markup and URL-bearing attributes never become part of the page.
  function vectorFace(picture, doc) {
    const prefix = "data:image/svg+xml;base64,";
    if (typeof picture !== "string" || picture.length > 256_000 || !picture.startsWith(prefix) ||
        typeof DOMParser !== "function") return null;
    let source;
    try { source = atob(picture.slice(prefix.length)); } catch { return null; }
    if (source.includes("<!") || source.includes("<?")) return null;
    const namespace = "http://www.w3.org/2000/svg";
    const root = new DOMParser().parseFromString(source, "image/svg+xml").documentElement;
    const viewBox = root.getAttribute("viewBox");
    if (root.localName !== "svg" || root.namespaceURI !== namespace || !viewBox ||
        !/^[\d. +eE,-]{1,100}$/.test(viewBox) || !root.children.length || root.children.length > 256) return null;
    const icon = doc.createElementNS(namespace, "svg");
    icon.setAttribute("viewBox", viewBox);
    icon.setAttribute("class", "picture");
    icon.setAttribute("aria-hidden", "true");
    for (const element of root.children) {
      const data = element.getAttribute("d");
      const fill = element.getAttribute("fill");
      if (element.localName !== "path" || element.children.length || !data || !fill ||
          !/^[aAcChHlLmMqQsStTvVzZ0-9eE+.,\s-]+$/.test(data) || !/^#[a-f0-9]{6}$/i.test(fill)) return null;
      const path = doc.createElementNS(namespace, "path");
      path.setAttribute("d", data);
      path.setAttribute("fill", fill);
      if (element.getAttribute("fill-rule") === "evenodd") path.setAttribute("fill-rule", "evenodd");
      icon.append(path);
    }
    return icon;
  }

  /** The element drawing a reaction: the picture the application sent, or the symbol. */
  function reactionFace(reaction, doc = document) {
    if (rasterArtwork(reaction?.picture)) {
      const image = doc.createElement("img");
      // The native host supplies raster artwork. Keep the image source attribute unset.
      if (image.style) {
        image.style.backgroundImage = `url("${reaction.picture}")`;
        image.style.backgroundSize = "contain";
        image.style.backgroundRepeat = "no-repeat";
        image.style.backgroundPosition = "center";
      }
      image.alt = "";
      image.className = "picture";
      return image;
    }
    const icon = vectorFace(reaction?.picture, doc);
    if (icon) return icon;
    const symbol = doc.createElement("span");
    symbol.textContent = reaction?.symbol ?? "";
    return symbol;
  }

  /**
   * Truncates `text` to at most `maxCodeUnits` UTF-16 code units without splitting
   * surrogate pairs or extended grapheme clusters (matching Swift's Unicode-safe bounds
   * across the native messaging boundary).
   */
  function truncateUnicode(text, maxCodeUnits) {
    if (typeof text !== "string") return "";
    const limit = Math.max(0, Math.floor(Number(maxCodeUnits) || 0));
    if (limit === 0) return "";
    if (text.length <= limit) return text;
    if (GRAPHEME_SEGMENTER) {
      let end = 0;
      for (const { index, segment } of GRAPHEME_SEGMENTER.segment(text)) {
        if (index + segment.length > limit) break;
        end = index + segment.length;
      }
      return text.slice(0, end);
    }
    let out = "";
    for (const codePoint of text) {
      if (out.length + codePoint.length > limit) break;
      out += codePoint;
    }
    return out;
  }

  /** Text with every run of blank space made one space, and none at its ends. */
  function collapsed(text) {
    return (typeof text === "string" ? truncateUnicode(text, 100_000) : "").replace(/\s+/g, " ").trim();
  }

  /** Text cut to a length on a Unicode grapheme boundary, with a mark that more followed. */
  function shortened(text, length) {
    if (typeof text !== "string") return "";
    return text.length > length ? `${truncateUnicode(text, Math.max(0, length - 1)).trimEnd()}…` : text;
  }

  /** Picks the highest-resolution valid URL from an image element's `srcset`, or null. */
  function bestSrcsetAddress(image, baseURI, accept = null) {
    const srcset = image?.getAttribute?.("srcset") ?? "";
    if (typeof srcset !== "string" || srcset.length > 16384 || srcset.toLowerCase().includes("data:") || !srcset.trim()) {
      return null;
    }
    const widthCandidates = [];
    const densityCandidates = [];
    for (const candidate of srcset.split(",", 64)) {
      const [rawUrl, descriptor] = candidate.trim().split(/\s+/);
      const parsed = parseURL(rawUrl, baseURI);
      if (!parsed || (accept && !accept(parsed))) continue;
      if (!descriptor) {
        densityCandidates.push({ address: parsed.href, size: 1 });
        continue;
      }
      const widthMatch = /^(\d+(?:\.\d+)?)w$/i.exec(descriptor);
      if (widthMatch) {
        widthCandidates.push({ address: parsed.href, size: Number.parseFloat(widthMatch[1]) });
        continue;
      }
      const densityMatch = /^(\d+(?:\.\d+)?)x$/i.exec(descriptor);
      if (densityMatch) {
        densityCandidates.push({ address: parsed.href, size: Number.parseFloat(densityMatch[1]) });
      }
    }
    const pool = widthCandidates.length > 0 ? widthCandidates : densityCandidates;
    let bestAddress = null;
    let bestSize = 0;
    for (const entry of pool) {
      if (entry.size > bestSize) {
        bestAddress = entry.address;
        bestSize = entry.size;
      }
    }
    return bestAddress;
  }

  /** Registers a site extractor and wraps its reaction gestures for capture bar and rescue use. */
  function registerSiteExtractor(identifier, { gestures, ...spec }) {
    const registered = { identifier, ...spec };
    if (Array.isArray(gestures)) {
      registered.gestures = Object.fromEntries(
        gestures.map((each) => [
          each.externalReaction,
          {
            controlIn: each.controlIn,
            isGivenIn(post) {
              const control = each.controlIn(post);
              return control ? each.isGiven(control) : null;
            },
          },
        ]),
      );
    }
    (globalThis.universalLikeButtonSiteExtractors ??= {})[identifier] = registered;
    return registered;
  }

  /** Normalizes a Discord trigger emoji to NFC, keeping only the first grapheme cluster. */
  function normalizeDiscordSaveEmoji(raw) {
    if (typeof raw !== "string") return DEFAULT_DISCORD_SAVE_EMOJI;
    const trimmed = raw.trim().normalize("NFC");
    if (!trimmed) return DEFAULT_DISCORD_SAVE_EMOJI;
    let single;
    if (GRAPHEME_SEGMENTER) {
      const iterator = GRAPHEME_SEGMENTER.segment(trimmed)[Symbol.iterator]();
      single = iterator.next().value?.segment ?? "";
    } else {
      single = Array.from(trimmed)[0] ?? "";
    }
    if (!single) return DEFAULT_DISCORD_SAVE_EMOJI;
    const byteLength = TEXT_ENCODER ? TEXT_ENCODER.encode(single).length : single.length * 4;
    return byteLength <= 32 ? single : DEFAULT_DISCORD_SAVE_EMOJI;
  }

  const CHECKOUT_PAYMENT_HOSTS = new Set([
    "checkout.stripe.com",
    "pay.google.com",
    "pay.shopify.com",
    "checkout.shopify.com",
    "checkout.paypal.com",
  ]);
  const CHECKOUT_PAYMENT_PATH_PATTERN =
    /^\/(?:[a-z]{2}(?:-[a-z]{2})?\/){0,2}(?:checkout|checkouts|cart|carts|basket|bag|payment|payments|pay|billing|order-confirmation|orders\/checkout)(?:\/|$)/i;
  const SHOPIFY_CHECKOUT_PATH_PATTERN = /^\/\d+\/checkouts(?:\/|$)/i;
  const AMAZON_CHECKOUT_PATH_PATTERN = /^\/gp\/(?:buy|cart|checkout|aw\/c)(?:\/|$)/i;
  const PAYPAL_CHECKOUT_PATH_PATTERN = /^\/(?:checkoutnow|webapps\/hermes|cgi-bin\/webscr)(?:\/|$)/i;

  function isCheckoutPath(path, host) {
    if (!path) return false;
    if ((host === "paypal.com" || host === "www.paypal.com") && PAYPAL_CHECKOUT_PATH_PATTERN.test(path)) {
      return true;
    }
    if (/^(?:www\.|m\.|smile\.)?amazon\.[a-z]{2,3}(?:\.[a-z]{2})?$/.test(host) && AMAZON_CHECKOUT_PATH_PATTERN.test(path)) {
      return true;
    }
    if (SHOPIFY_CHECKOUT_PATH_PATTERN.test(path)) return true;
    return CHECKOUT_PAYMENT_PATH_PATTERN.test(path);
  }

  function hashRoutePath(parsed) {
    if (!parsed || !parsed.hash || parsed.hash.length < 2) return "";
    let fragment = parsed.hash.slice(1);
    if (fragment.startsWith("!")) fragment = fragment.slice(1);
    if (!fragment.startsWith("/")) return "";
    const queryStart = fragment.indexOf("?");
    return queryStart >= 0 ? fragment.slice(0, queryStart) : fragment;
  }

  function safeDecodeURIComponent(value) {
    try {
      return decodeURIComponent(value);
    } catch {
      return value;
    }
  }

  function decodedHashRoutePath(hash) {
    if (!hash || hash.length < 2) return "";
    let fragment = safeDecodeURIComponent(hash.slice(1));
    if (fragment.startsWith("!")) fragment = fragment.slice(1);
    if (!fragment.startsWith("/")) return "";
    const queryStart = fragment.indexOf("?");
    return queryStart >= 0 ? fragment.slice(0, queryStart) : fragment;
  }

  function isCheckoutOrPaymentURL(address) {
    const parsed = parseURL(address);
    if (!parsed || !isWebAddress(parsed.href)) return false;
    const host = normalizeHost(parsed.hostname);
    if (CHECKOUT_PAYMENT_HOSTS.has(host)) return true;
    const rawPath = parsed.pathname;
    const decodedPath = safeDecodeURIComponent(rawPath);
    if (isCheckoutPath(rawPath, host) || isCheckoutPath(decodedPath, host)) return true;
    const rawFragmentRoute = hashRoutePath(parsed);
    const decodedFragmentRoute = decodedHashRoutePath(parsed.hash);
    return Boolean(
      (rawFragmentRoute && isCheckoutPath(rawFragmentRoute, host))
      || (decodedFragmentRoute && isCheckoutPath(decodedFragmentRoute, host)),
    );
  }

  const X_RESERVED_TOP_SEGMENTS = new Set([
    "i", "home", "explore", "search", "messages", "notifications", "settings", "compose", "login", "signup",
  ]);

  /**
   * Detects whether `address` is a supported backlog page for explicit user-scrolled rescue
   * (X Bookmarks/Likes, Bluesky Saved/Likes, or Reddit Saved/Upvoted).
   */
  function detectBacklogRescueTarget(address) {
    const parsed = parseURL(address);
    if (!parsed || parsed.protocol !== "https:") return null;
    const host = normalizeHost(parsed.hostname);
    const parts = parsed.pathname.split("/").filter(Boolean);
    if (host === "x.com" || host === "twitter.com" || host === "mobile.x.com" || host === "mobile.twitter.com") {
      if (parts[0] === "i" && parts[1] === "bookmarks") {
        return { site: "x", externalReaction: "x-bookmark", label: "X Bookmarks" };
      }
      if (parts.length >= 2 && parts[1].toLowerCase() === "likes" && !X_RESERVED_TOP_SEGMENTS.has(parts[0].toLowerCase())) {
        return { site: "x", externalReaction: "x-like", label: "X Likes" };
      }
      return null;
    }
    if (host === "bsky.app") {
      if (parts[0]?.toLowerCase() === "saved") {
        return { site: "bluesky", externalReaction: "bluesky-save", label: "Bluesky Saved" };
      }
      if (parts[0] === "profile" && parts[1] && parts[2]?.toLowerCase() === "likes") {
        return { site: "bluesky", externalReaction: "bluesky-like", label: "Bluesky Likes" };
      }
      return null;
    }
    if (host === "reddit.com" || host === "www.reddit.com" || host === "old.reddit.com" || host === "new.reddit.com" || host === "sh.reddit.com") {
      if ((parts[0] === "user" || parts[0] === "u") && parts[1]) {
        const tab = parts[2]?.toLowerCase();
        if (tab === "saved") {
          return { site: "reddit", externalReaction: "reddit-save", label: "Reddit Saved" };
        }
        if (tab === "upvoted") {
          return { site: "reddit", externalReaction: "reddit-upvote", label: "Reddit Upvoted" };
        }
      }
      return null;
    }
    return null;
  }

  /**
   * Computes the canonical external-reaction subject key matching Swift `ExternalSiteDescriptor`.
   */
  function externalSubjectKey(externalReactionId, address) {
    const parsed = parseURL(address);
    if (!parsed || parsed.protocol !== "https:") return null;
    const parts = parsed.pathname.split("/").filter(Boolean).map(safeDecodeURIComponent);
    if (externalReactionId === "x-like" || externalReactionId === "x-bookmark") {
      const statusIndex = parts[0] === "i" && parts[1] === "web" ? 2 : 1;
      const number = parts[statusIndex + 1];
      return parts[statusIndex] === "status" && /^\d{1,20}$/.test(number ?? "") ? number : null;
    }
    if (externalReactionId === "bluesky-like" || externalReactionId === "bluesky-save") {
      if (parts[0] !== "profile" || parts[2] !== "post" || !parts[1] || !parts[3]) return null;
      const author = parts[1];
      const repo = author.slice(0, 4).toLowerCase() === "did:" ? `did:${author.slice(4)}` : author.toLowerCase();
      return `${repo}/${parts[3]}`;
    }
    if (externalReactionId === "reddit-save" || externalReactionId === "reddit-upvote") {
      const index = ["r", "user", "u"].includes(parts[0]) ? 2 : 0;
      const id = parts[index + 1];
      return parts[index] === "comments" && /^[a-z0-9]{1,12}$/i.test(id ?? "") ? id.toLowerCase() : null;
    }
    return null;
  }

  /**
   * What tells one subject from another, of its key, as Swift `Site.subjectIdentity(of:)`
   * has it (`TestSupport/subjectRules.json`): a Bluesky post by its record key alone, since
   * an archive names its repository by DID and a page by handle.
   */
  function subjectIdentity(externalReactionId, key) {
    if (typeof key !== "string") return key;
    if (externalReactionId !== "bluesky-like" && externalReactionId !== "bluesky-save") return key;
    const slash = key.indexOf("/");
    return slash > 0 && slash < key.length - 1 ? key.slice(slash + 1) : key;
  }

  // Shared 5-locale extension message catalog (`en`, `zh-Hans`, `zh-Hant`, `es-419`, `vi`).
  const EXTENSION_MESSAGES = Object.freeze({
    en: Object.freeze({
      "menu.root": "Save with reaction",
      "menu.image.title": "Save image",
      "menu.image.saved": "Image saved",
      "menu.video.title": "Save video",
      "menu.video.saved": "Video saved",
      "menu.text.title": "Save selected text",
      "menu.text.saved": "Selected text saved",
      "menu.page.title": "Save page",
      "menu.page.saved": "Page saved",
      "menu.link.title": "Save link",
      "menu.link.saved": "Link saved",
      "menu.image-behind-link.title": "Save image behind link",
      "menu.image-behind-link.saved": "Image behind link saved",
      "menu.post.saved": "Post saved",
      "menu.saved": "Saved",
      "menu.retry": "Universal Like Button is not connected. Click to retry.",
      "menu.loadFailed": "Universal Like Button could not load reactions",
      "menu.none": "Universal Like Button has no reactions",
      "action.title": "React to this page",
      "action.grantAllSites": "Universal Like Button — open to grant browser access for all sites",
      "host.timeout": "The Universal Like Button application did not answer in time. What was asked may not have been done.",
      "host.notConnected": "The Universal Like Button application is not connected. Open its settings and click Register in the Browser pane.",
      "host.notConnectedSafari": "The Universal Like Button application is not connected. Confirm Universal Like Button is open and the Safari extension is enabled in Safari → Settings → Extensions.",
      "host.invalidRequest": "Invalid application request.",
      "host.noAnswer": "The extension did not answer.",
      "host.unreachable": "The extension could not reach the application.",
      "host.anotherVersion": "This page was opened with another version of the extension. Reload the page.",
      "host.nothingToSave": "The page did not give the browser that content, so nothing was saved.",
      "host.noImageBehindLink": "No image was found behind that link, so nothing was saved.",
      "host.pageNotReadable": "The browser did not allow this page to be searched, so nothing was saved.",
      "host.privateNoSave": "Nothing is saved in a private window.",
      "host.privateNoRecord": "Nothing is recorded in a private window.",
      "host.privateNoRecordFrom": "Nothing is recorded from a private window.",
      "host.privateNoChange": "Nothing is changed in a private window.",
      "host.noReactionChosen": "No reaction was chosen, so nothing was saved.",
      "host.invalidHost": "The host name is not valid.",
      "host.dmOff": "Direct message recording is turned off.",
      "host.recordOff": "The record of that reaction is turned off in the application, so nothing was recorded.",
      "host.nothingToRecord": "The page named nothing to record.",
      "host.unsupportedBacklog": "Unsupported backlog reaction.",
      "outcome.notSaved": "Not saved",
      "outcome.notRecorded": "Not recorded",
      "outcome.recorded": "Recorded",
      "outcome.withdrawn": "Withdrawn",
      "outcome.attachment.one": "1 attachment",
      "outcome.attachment.many": "{count} attachments",
      "outcome.partialBoth": "Partially saved: {failed} unavailable, {queued} retrying",
      "outcome.partialFailed": "Partially saved: {failed} could not be downloaded",
      "outcome.queuedLink": "Saved as a link — retrying the {kind} in the background",
      "outcome.queuedMedia": "Saved — retrying {queued} in the background",
      "outcome.mediaWord": "media",
      "outcome.linkFallbackKind": "Saved as a link: the {kind} itself could not be fetched",
      "outcome.linkFallback": "Saved as a link: media could not be fetched",
      "outcome.externalBoth": "{base} ({failed} unavailable, {queued} retrying)",
      "outcome.externalFailed": "{base} ({failed} could not be downloaded)",
      "outcome.externalQueued": "{base} (retrying {queued} in the background)",
      "external.given": "{one} on {site} recorded",
      "external.present": "{one} on {site} already on record",
      "external.withdrawn": "{one} on {site} withdrawn from the record",
      "external.onSite": "On {site}",
      "external.label.Likes": "Likes",
      "external.label.Bookmarks": "Bookmarks",
      "external.label.Upvotes": "Upvotes",
      "external.label.Saves": "Saves",
      "external.label.Stars": "Stars",
      "external.one.Like": "Like",
      "external.one.Bookmark": "Bookmark",
      "external.one.Upvote": "Upvote",
      "external.one.Save": "Save",
      "external.one.Star": "Star",
      "site.notFound": "{subject} not found since {date}. The site may have changed, so reactions given there may not be recorded.",
      "site.buttons": "Buttons",
      "site.posts": "Posts",
      "tier.local-media-and-text": "Local Media + Text",
      "tier.local-images-and-text": "Local Images + Text",
      "tier.local-image": "Local Image",
      "tier.link-only": "Link Only",
      "tier.saves": "Saves: {label}",
      "kind.image": "image",
      "kind.video": "video",
      "kind.link": "link",
      "kind.text": "text",
      "kind.page": "page",
      "kind.post": "post",
      "bar.label.image": "Save image with reaction",
      "bar.label.video": "Save video with reaction",
      "bar.label.link": "Save link with reaction",
      "bar.label.selection": "Save selected text with reaction",
      "bar.label.text": "Save {label} with reaction",
      "bar.label.post": "Save post with reaction",
      "bar.label.page": "Save page with reaction",
      "bar.label.default": "Save with reaction",
      "bar.ariaTarget": "Capture target",
      "bar.ariaReactions": "Reactions",
      "bar.kbdHintMulti": "[ / ] switch · 1–9 save",
      "bar.kbdHintSingle": "1–9 save",
      "bar.hideOnSite": "Hide on site",
      "bar.hideOnHost": "Hide on {host}",
      "bar.close": "Close",
      "bar.saving": "Saving…",
      "bar.savedUnder": "Saved under {reaction}.",
      "bar.nothingSaved": "Nothing was saved.",
      "bar.partiallySaved": "Partially saved.",
      "bar.loading": "Loading reactions…",
      "bar.loadFailed": "The reactions could not be loaded.",
      "bar.noAnswer": "The extension did not answer. Reload this page.",
      "bar.reloaded": "The extension was reloaded. Reload this page to save from it.",
      "rescue.dismiss": "Dismiss Scroll Rescue",
      "rescue.title": "Scroll Rescue · {label}",
      "rescue.idle": "Scroll through this list manually to archive unrecorded posts locally.",
      "rescue.loading": "Checking already archived items…",
      "rescue.running": "Saved: {saved} · Already archived: {archived} · Queued: {queued}",
      "rescue.runningFailed": "Saved: {saved} · Already archived: {archived} · Queued: {queued} · Failed: {failed}",
      "rescue.paused": "Paused · Saved: {saved} · Already archived: {archived} · Queued: {queued}",
      "rescue.error": "Scroll Rescue stopped due to an error.",
      "rescue.retry": "Retry",
      "rescue.start": "Start Rescue",
      "rescue.cancel": "Cancel",
      "rescue.resume": "Resume",
      "rescue.pause": "Pause",
      "rescue.stop": "Stop",
      "rescue.requiresPro": "Scroll Rescue requires Pro.",
      "rescue.unsupportedPage": "Open a supported Bookmarks or Saved page first.",
      "rescue.unreachable": "Could not reach Universal Like Button.",
      "rescue.unavailable": "Scroll Rescue is unavailable.",
      "rescue.notConnected": "Universal Like Button is not connected.",
      "popup.title": "Universal Like Button",
      "popup.heading": "React to this page",
      "popup.rescueHeading": "Scroll Rescue",
      "popup.rescueStartDefault": "Start Scroll Rescue on this page",
      "popup.rescueStart": "Start Scroll Rescue ({label})",
      "popup.rescueNote": "Saves visible posts as you scroll through this list, skipping items already saved.",
      "popup.rescueError": "Could not start Scroll Rescue on this page.",
      "popup.rescueReload": "Reload the page and try Scroll Rescue again.",
      "popup.tabsLabel": "Extension settings",
      "popup.tabCapture": "Capture Bar",
      "popup.tabSites": "Sites",
      "popup.tabMore": "More",
      "popup.captureHeading": "Pointer capture bar",
      "popup.showOn": "Show on",
      "popup.scopeAll": "All sites",
      "popup.scopeIntegrated": "Supported sites only",
      "popup.scopeOff": "Off",
      "popup.permissionWarning": "Right-click bar is limited to supported sites until you grant browser access for all sites.",
      "popup.grantAllSites": "Grant browser access for all sites",
      "popup.openFor": "Open for",
      "popup.availEverywhere": "Everything",
      "popup.availContent": "Content only",
      "popup.availMedia": "Media, links & selection",
      "popup.availCustom": "Custom",
      "popup.layoutLegend": "Lay them out",
      "popup.layoutRow": "In a row",
      "popup.layoutColumn": "In a column",
      "popup.hideHostDefault": "Hide on this site",
      "popup.hideHost": "Hide on {host}",
      "popup.captureNote": "Right-click media, text, posts, links, or pages. Hold Option (Alt on Windows/Linux) to bypass. All sites requests browser permission; switching away revokes it. Off in private windows. Shared with Browser in Settings.",
      "popup.externalHeading": "Reactions given on sites",
      "popup.recordThem": "Record them",
      "popup.recordAria": "Record reactions given on sites",
      "popup.externalNote": "Saves copies or links for site reactions; taking one back moves it to the Trash. Nothing is recorded in a private window. The switches are the application's own, also under Site Recording in its settings.",
      "popup.switchesUnavailable": "The switches are the application's setting, so they work once the application is connected.",
      "popup.ratesHeading": "Reaction rates",
      "popup.countPosts": "Count posts seen",
      "popup.ratesNote": "Counts daily posts seen and reactions on X, Bluesky and Reddit without storing post links or text. Nothing is counted in a private window. Rates appear under Rates in Settings.",
      "popup.clipboardHeading": "Clipboard",
      "popup.noteClipboard": "Note where copies come from",
      "popup.clipboardNote": "Includes the source app and page address when you save from the clipboard—never what you copy, and never from private windows. Also under Button & Clipboard in Settings.",
      "popup.diagnostics": "Diagnostics",
      "popup.copyDiagnostic": "Copy page diagnostic",
      "popup.diagnosticCopied": "Copied page diagnostic to clipboard.",
      "popup.diagnosticFailed": "Could not copy diagnostic to clipboard.",
      "popup.pageNotSaved": "The page was not saved.",
      "popup.savedUnder": "Saved under {reaction}.",
      "popup.accessGrantedEnabled": "Browser access granted. The application enabled the capture bar on all sites.",
      "popup.accessGrantedFailed": "Browser access granted. The application did not change the setting. {error}",
      "popup.accessGranted": "Browser access granted.",
      "popup.accessDeclined": "The browser was not given leave to read the sites you visit, so the reactions stay in the right-click menu.",
      "popup.scopeError": "The capture bar scope was not changed.",
      "popup.targetsError": "The capture bar targets were not changed.",
      "popup.layoutError": "The bar's layout was not changed.",
      "popup.hostRuleError": "The site rule was not changed.",
      "popup.recordError": "The record was not turned on or off.",
      "popup.countError": "The count was not turned on or off.",
      "popup.clipboardError": "Noting where copies come from was not turned on or off.",
      "popup.loadFailed": "The reactions could not be loaded.",
      "popup.privateNotice": "Universal Like Button does not run in private windows.",
      "popup.httpOnlyNotice": "Only pages with an http or https address can be saved.",
      "welcome.title": "Welcome to Universal Like Button",
      "welcome.heading": "Universal Like Button is added",
      "welcome.intro": "Right-click an image, video, link, post, code block, quote, selection, or page on any site, and your reactions appear beside the pointer. Click one to save what you clicked.",
      "welcome.permission": "For that, the browser must let the extension run on the sites you visit (also used for page-copy origin attribution if turned on in Settings). It inspects only what is under the pointer when you right-click, sends nothing until you choose a reaction, and does not run in private windows. Without all-sites access, the bar still works on X, Bluesky, Reddit, YouTube, GitHub, Pinterest, and Discord, and the same reactions remain in the right-click menu everywhere.",
      "welcome.allow": "Show reactions on every site",
      "welcome.decline": "Not now",
      "welcome.footer": "The extension saves into the Universal Like Button application, which must be installed on this computer. You can change this later in the extension's toolbar popup or Browser in Settings.",
      "welcome.granted": "Browser access granted. The application enabled the capture bar on all sites.",
      "welcome.declined": "The reactions stay in the right-click menu under Save with reaction, and the bar works on X, Bluesky, Reddit, YouTube, GitHub, Pinterest, and Discord. To enable all sites later, use the extension's toolbar popup.",
      "welcome.waiting": "Browser access granted. Waiting for the application.",
      "welcome.failed": "Browser access granted. The application did not enable the capture bar on all sites. {error}",
      "welcome.error": "Browser access could not be requested.",
      "welcome.alreadyGranted": "Browser access is already granted. Click “Show reactions on every site” to turn on the capture bar in Universal Like Button.",
    }),
    "zh-Hans": Object.freeze({
      "menu.root": "用反应保存",
      "menu.image.title": "保存图片",
      "menu.image.saved": "已保存图片",
      "menu.video.title": "保存视频",
      "menu.video.saved": "已保存视频",
      "menu.text.title": "保存所选文字",
      "menu.text.saved": "已保存所选文字",
      "menu.page.title": "保存页面",
      "menu.page.saved": "已保存页面",
      "menu.link.title": "保存链接",
      "menu.link.saved": "已保存链接",
      "menu.image-behind-link.title": "保存链接后的图片",
      "menu.image-behind-link.saved": "已保存链接后的图片",
      "menu.post.saved": "已保存帖子",
      "menu.saved": "已保存",
      "menu.retry": "Universal Like Button 未连接，点击重试。",
      "menu.loadFailed": "Universal Like Button 无法加载反应",
      "menu.none": "Universal Like Button 没有可用反应",
      "action.title": "对此页面作出反应",
      "action.grantAllSites": "Universal Like Button — 打开以授予所有网站访问权限",
      "host.timeout": "Universal Like Button 应用未及时响应，操作可能未完成。",
      "host.notConnected": "Universal Like Button 应用未连接。请打开应用设置，在“浏览器”面板中点击“注册”。",
      "host.notConnectedSafari": "Universal Like Button 应用未连接。请确认应用已打开，并在 Safari → 设置 → 扩展中启用扩展。",
      "host.invalidRequest": "应用请求无效。",
      "host.noAnswer": "扩展未响应。",
      "host.unreachable": "扩展无法连接到应用。",
      "host.anotherVersion": "此页面由另一版本的扩展打开，请刷新页面。",
      "host.nothingToSave": "页面未向浏览器提供该内容，因此未保存。",
      "host.noImageBehindLink": "未在该链接后找到图片，因此未保存。",
      "host.pageNotReadable": "浏览器不允许检索此页面，因此未保存。",
      "host.privateNoSave": "无痕窗口中不会保存内容。",
      "host.privateNoRecord": "无痕窗口中不会记录反应。",
      "host.privateNoRecordFrom": "不会记录来自无痕窗口的反应。",
      "host.privateNoChange": "无痕窗口中不会更改设置。",
      "host.noReactionChosen": "未选择反应，因此未保存。",
      "host.invalidHost": "网站域名无效。",
      "host.dmOff": "私信记录已关闭。",
      "host.recordOff": "应用中已关闭该反应的记录，因此未记录。",
      "host.nothingToRecord": "页面未提供可记录的内容。",
      "host.unsupportedBacklog": "不支持的回溯反应类型。",
      "outcome.notSaved": "未保存",
      "outcome.notRecorded": "未记录",
      "outcome.recorded": "已记录",
      "outcome.withdrawn": "已撤回",
      "outcome.attachment.one": "1 个附件",
      "outcome.attachment.many": "{count} 个附件",
      "outcome.partialBoth": "部分保存：{failed} 无法获取，{queued} 正在重试",
      "outcome.partialFailed": "部分保存：{failed} 无法下载",
      "outcome.queuedLink": "已保存为链接 — 正在后台重试{kind}",
      "outcome.queuedMedia": "已保存 — 正在后台重试{queued}",
      "outcome.mediaWord": "媒体",
      "outcome.linkFallbackKind": "已保存为链接：无法获取{kind}",
      "outcome.linkFallback": "已保存为链接：无法获取媒体",
      "outcome.externalBoth": "{base}（{failed} 无法获取，{queued} 正在重试）",
      "outcome.externalFailed": "{base}（{failed} 无法下载）",
      "outcome.externalQueued": "{base}（正在后台重试{queued}）",
      "external.given": "已记录 {site} 上的{one}",
      "external.present": "{site} 上的{one}已在记录中",
      "external.withdrawn": "已撤回 {site} 上的{one}记录",
      "external.onSite": "在 {site} 上",
      "external.label.Likes": "赞",
      "external.label.Bookmarks": "书签",
      "external.label.Upvotes": "赞成票",
      "external.label.Saves": "收藏",
      "external.label.Stars": "星标",
      "external.one.Like": "赞",
      "external.one.Bookmark": "书签",
      "external.one.Upvote": "赞成票",
      "external.one.Save": "收藏",
      "external.one.Star": "星标",
      "site.notFound": "自 {date} 起未检测到{subject}。网站可能已改版，该处的反应可能无法记录。",
      "site.buttons": "按钮",
      "site.posts": "帖子",
      "tier.local-media-and-text": "本地媒体 + 文字",
      "tier.local-images-and-text": "本地图片 + 文字",
      "tier.local-image": "本地图片",
      "tier.link-only": "仅链接",
      "tier.saves": "保存内容：{label}",
      "kind.image": "图片",
      "kind.video": "视频",
      "kind.link": "链接",
      "kind.text": "文字",
      "kind.page": "页面",
      "kind.post": "帖子",
      "bar.label.image": "用反应保存图片",
      "bar.label.video": "用反应保存视频",
      "bar.label.link": "用反应保存链接",
      "bar.label.selection": "用反应保存所选文字",
      "bar.label.text": "用反应保存{label}",
      "bar.label.post": "用反应保存帖子",
      "bar.label.page": "用反应保存页面",
      "bar.label.default": "用反应保存",
      "bar.ariaTarget": "保存目标",
      "bar.ariaReactions": "反应",
      "bar.kbdHintMulti": "[ / ] 切换 · 1–9 保存",
      "bar.kbdHintSingle": "1–9 保存",
      "bar.hideOnSite": "在此网站隐藏",
      "bar.hideOnHost": "在 {host} 上隐藏",
      "bar.close": "关闭",
      "bar.saving": "正在保存…",
      "bar.savedUnder": "已保存到“{reaction}”。",
      "bar.nothingSaved": "未保存任何内容。",
      "bar.partiallySaved": "部分已保存。",
      "bar.loading": "正在加载反应…",
      "bar.loadFailed": "无法加载反应。",
      "bar.noAnswer": "扩展未响应，请刷新此页面。",
      "bar.reloaded": "扩展已重新加载，请刷新此页面后再保存。",
      "rescue.dismiss": "关闭滚动救援",
      "rescue.title": "滚动救援 · {label}",
      "rescue.idle": "手动滚动浏览此列表，即可将未记录的帖子归档到本地。",
      "rescue.loading": "正在检查已归档项目…",
      "rescue.running": "已保存：{saved} · 已归档：{archived} · 排队：{queued}",
      "rescue.runningFailed": "已保存：{saved} · 已归档：{archived} · 排队：{queued} · 失败：{failed}",
      "rescue.paused": "已暂停 · 已保存：{saved} · 已归档：{archived} · 排队：{queued}",
      "rescue.error": "滚动救援因错误而停止。",
      "rescue.retry": "重试",
      "rescue.start": "开始救援",
      "rescue.cancel": "取消",
      "rescue.resume": "继续",
      "rescue.pause": "暂停",
      "rescue.stop": "停止",
      "rescue.requiresPro": "滚动救援需要 Pro 版本。",
      "rescue.unsupportedPage": "请先打开受支持的书签或收藏页面。",
      "rescue.unreachable": "无法连接到 Universal Like Button。",
      "rescue.unavailable": "滚动救援当前不可用。",
      "rescue.notConnected": "Universal Like Button 未连接。",
      "popup.title": "Universal Like Button",
      "popup.heading": "对此页面作出反应",
      "popup.rescueHeading": "滚动救援",
      "popup.rescueStartDefault": "在此页面开始滚动救援",
      "popup.rescueStart": "开始滚动救援（{label}）",
      "popup.rescueNote": "在你滚动列表时保存可见帖子，并跳过已保存的项目。",
      "popup.rescueError": "无法在此页面启动滚动救援。",
      "popup.rescueReload": "请刷新页面后重试滚动救援。",
      "popup.tabsLabel": "扩展设置",
      "popup.tabCapture": "采集栏",
      "popup.tabSites": "网站",
      "popup.tabMore": "更多",
      "popup.captureHeading": "指针采集栏",
      "popup.showOn": "显示范围",
      "popup.scopeAll": "所有网站",
      "popup.scopeIntegrated": "仅受支持网站",
      "popup.scopeOff": "关闭",
      "popup.permissionWarning": "在授予所有网站访问权限前，右键采集栏仅在受支持网站上可用。",
      "popup.grantAllSites": "授予所有网站访问权限",
      "popup.openFor": "适用对象",
      "popup.availEverywhere": "全部内容",
      "popup.availContent": "仅正文内容",
      "popup.availMedia": "媒体、链接与选区",
      "popup.availCustom": "自定义",
      "popup.layoutLegend": "排列方式",
      "popup.layoutRow": "横向排列",
      "popup.layoutColumn": "纵向排列",
      "popup.hideHostDefault": "在此网站隐藏",
      "popup.hideHost": "在 {host} 上隐藏",
      "popup.captureNote": "右键点击媒体、文字、帖子、链接或页面即可触发。按住 Option（Windows/Linux 为 Alt）可临时跳过。“所有网站”会申请浏览器权限，切走时会收回。无痕窗口中关闭。与设置中的“浏览器”同步。",
      "popup.externalHeading": "网站上的反应",
      "popup.recordThem": "自动记录",
      "popup.recordAria": "记录网站上的反应",
      "popup.externalNote": "为网站反应保存副本或链接；取消反应时移到废纸篓。无痕窗口中不记录。此开关与应用设置中的“网站记录”同步。",
      "popup.switchesUnavailable": "这些开关属于应用设置，连接应用后即可操作。",
      "popup.ratesHeading": "反应率",
      "popup.countPosts": "统计浏览的帖子数",
      "popup.ratesNote": "仅统计在 X、Bluesky 和 Reddit 每日浏览的帖子数与反应数，不保存链接或文字。无痕窗口中不统计。统计可在设置 → 比率中查看。",
      "popup.clipboardHeading": "剪贴板",
      "popup.noteClipboard": "记录复制来源",
      "popup.clipboardNote": "从剪贴板保存时附带来源应用与页面地址——绝不保存复制内容，也不在无痕窗口中运行。可在设置 → 按钮与剪贴板中调整。",
      "popup.diagnostics": "诊断",
      "popup.copyDiagnostic": "复制页面诊断",
      "popup.diagnosticCopied": "已复制页面诊断到剪贴板。",
      "popup.diagnosticFailed": "无法复制诊断到剪贴板。",
      "popup.pageNotSaved": "页面未保存。",
      "popup.savedUnder": "已保存到“{reaction}”。",
      "popup.accessGrantedEnabled": "已授予浏览器权限，应用已在所有网站上启用采集栏。",
      "popup.accessGrantedFailed": "已授予浏览器权限，但应用未能更改设置。{error}",
      "popup.accessGranted": "已授予浏览器权限。",
      "popup.accessDeclined": "未授予访问所浏览网站的权限，反应将仅保留在右键菜单中。",
      "popup.scopeError": "采集栏显示范围未更改。",
      "popup.targetsError": "采集栏目标范围未更改。",
      "popup.layoutError": "采集栏排列方式未更改。",
      "popup.hostRuleError": "网站规则未更改。",
      "popup.recordError": "未能切换记录开关。",
      "popup.countError": "未能切换统计开关。",
      "popup.clipboardError": "未能切换剪贴板来源开关。",
      "popup.loadFailed": "无法加载反应。",
      "popup.privateNotice": "Universal Like Button 不在无痕窗口中运行。",
      "popup.httpOnlyNotice": "只能保存 http 或 https 地址的页面。",
      "welcome.title": "欢迎使用 Universal Like Button",
      "welcome.heading": "已添加 Universal Like Button",
      "welcome.intro": "在任意网站上右键点击图片、视频、链接、帖子、代码块、引用、所选文字或页面，反应栏会出现在指针旁。点击一个即可保存。",
      "welcome.permission": "为此，浏览器需要允许扩展在你访问的网站上运行（若开启，也用于记录剪贴板来源）。它仅在右键时检查指针下的目标，选择反应前不会发送任何数据，也不在无痕窗口中运行。未授予全部网站权限时，采集栏仍可在 X、Bluesky、Reddit、YouTube、GitHub、Pinterest 和 Discord 使用，右键菜单在所有网站均可用。",
      "welcome.allow": "在所有网站上显示反应",
      "welcome.decline": "暂不开启",
      "welcome.footer": "此扩展会保存到本机安装的 Universal Like Button 应用中。你稍后可在扩展弹窗或应用设置的“浏览器”面板中更改。",
      "welcome.granted": "已授予浏览器权限，应用已在所有网站上启用采集栏。",
      "welcome.declined": "反应会保留在右键菜单的“用反应保存”中，采集栏在 X、Bluesky、Reddit、YouTube、GitHub、Pinterest 和 Discord 上仍可用。以后可在扩展工具栏弹窗中开启所有网站。",
      "welcome.waiting": "已授予浏览器权限，正在等待应用响应。",
      "welcome.failed": "已授予浏览器权限，但应用未能在所有网站上启用采集栏。{error}",
      "welcome.error": "无法请求浏览器权限。",
      "welcome.alreadyGranted": "已授予浏览器权限。点击“在所有网站上显示反应”即可在 Universal Like Button 中开启采集栏。",
    }),
    "zh-Hant": Object.freeze({
      "menu.root": "用反應儲存",
      "menu.image.title": "儲存圖片",
      "menu.image.saved": "已儲存圖片",
      "menu.video.title": "儲存影片",
      "menu.video.saved": "已儲存影片",
      "menu.text.title": "儲存選取文字",
      "menu.text.saved": "已儲存選取文字",
      "menu.page.title": "儲存頁面",
      "menu.page.saved": "已儲存頁面",
      "menu.link.title": "儲存連結",
      "menu.link.saved": "已儲存連結",
      "menu.image-behind-link.title": "儲存連結後的圖片",
      "menu.image-behind-link.saved": "已儲存連結後的圖片",
      "menu.post.saved": "已儲存貼文",
      "menu.saved": "已儲存",
      "menu.retry": "Universal Like Button 未連線，按一下重試。",
      "menu.loadFailed": "Universal Like Button 無法載入反應",
      "menu.none": "Universal Like Button 沒有可用反應",
      "action.title": "對此頁面作出反應",
      "action.grantAllSites": "Universal Like Button — 開啟以授予所有網站存取權限",
      "host.timeout": "Universal Like Button App 未及時回應，操作可能未完成。",
      "host.notConnected": "Universal Like Button App 未連線。請開啟 App 設定，在「瀏覽器」面板中按「註冊」。",
      "host.notConnectedSafari": "Universal Like Button App 未連線。請確認 App 已開啟，並在 Safari → 設定 → 延伸功能中啟用延伸功能。",
      "host.invalidRequest": "App 請求無效。",
      "host.noAnswer": "延伸功能未回應。",
      "host.unreachable": "延伸功能無法連線到 App。",
      "host.anotherVersion": "此頁面由另一版本的延伸功能開啟，請重新載入頁面。",
      "host.nothingToSave": "頁面未向瀏覽器提供該內容，因此未儲存。",
      "host.noImageBehindLink": "未在該連結後找到圖片，因此未儲存。",
      "host.pageNotReadable": "瀏覽器不允許搜尋此頁面，因此未儲存。",
      "host.privateNoSave": "私密瀏覽視窗中不會儲存內容。",
      "host.privateNoRecord": "私密瀏覽視窗中不會記錄反應。",
      "host.privateNoRecordFrom": "不會記錄來自私密瀏覽視窗的反應。",
      "host.privateNoChange": "私密瀏覽視窗中不會變更設定。",
      "host.noReactionChosen": "未選擇反應，因此未儲存。",
      "host.invalidHost": "網站網域無效。",
      "host.dmOff": "私訊記錄已關閉。",
      "host.recordOff": "App 中已關閉該反應的記錄，因此未記錄。",
      "host.nothingToRecord": "頁面未提供可記錄的內容。",
      "host.unsupportedBacklog": "不支援的回溯反應類型。",
      "outcome.notSaved": "未儲存",
      "outcome.notRecorded": "未記錄",
      "outcome.recorded": "已記錄",
      "outcome.withdrawn": "已撤回",
      "outcome.attachment.one": "1 個附件",
      "outcome.attachment.many": "{count} 個附件",
      "outcome.partialBoth": "部分儲存：{failed} 無法取得，{queued} 正在重試",
      "outcome.partialFailed": "部分儲存：{failed} 無法下載",
      "outcome.queuedLink": "已儲存為連結 — 正在背景重試{kind}",
      "outcome.queuedMedia": "已儲存 — 正在背景重試{queued}",
      "outcome.mediaWord": "媒體",
      "outcome.linkFallbackKind": "已儲存為連結：無法取得{kind}",
      "outcome.linkFallback": "已儲存為連結：無法取得媒體",
      "outcome.externalBoth": "{base}（{failed} 無法取得，{queued} 正在重試）",
      "outcome.externalFailed": "{base}（{failed} 無法下載）",
      "outcome.externalQueued": "{base}（正在背景重試{queued}）",
      "external.given": "已記錄 {site} 上的{one}",
      "external.present": "{site} 上的{one}已在記錄中",
      "external.withdrawn": "已撤回 {site} 上的{one}記錄",
      "external.onSite": "在 {site} 上",
      "external.label.Likes": "讚",
      "external.label.Bookmarks": "書籤",
      "external.label.Upvotes": "贊成票",
      "external.label.Saves": "收藏",
      "external.label.Stars": "星標",
      "external.one.Like": "讚",
      "external.one.Bookmark": "書籤",
      "external.one.Upvote": "贊成票",
      "external.one.Save": "收藏",
      "external.one.Star": "星標",
      "site.notFound": "自 {date} 起未偵測到{subject}。網站可能已改版，該處的反應可能無法記錄。",
      "site.buttons": "按鈕",
      "site.posts": "貼文",
      "tier.local-media-and-text": "本機媒體 + 文字",
      "tier.local-images-and-text": "本機圖片 + 文字",
      "tier.local-image": "本機圖片",
      "tier.link-only": "僅連結",
      "tier.saves": "儲存內容：{label}",
      "kind.image": "圖片",
      "kind.video": "影片",
      "kind.link": "連結",
      "kind.text": "文字",
      "kind.page": "頁面",
      "kind.post": "貼文",
      "bar.label.image": "用反應儲存圖片",
      "bar.label.video": "用反應儲存影片",
      "bar.label.link": "用反應儲存連結",
      "bar.label.selection": "用反應儲存選取文字",
      "bar.label.text": "用反應儲存{label}",
      "bar.label.post": "用反應儲存貼文",
      "bar.label.page": "用反應儲存頁面",
      "bar.label.default": "用反應儲存",
      "bar.ariaTarget": "儲存目標",
      "bar.ariaReactions": "反應",
      "bar.kbdHintMulti": "[ / ] 切換 · 1–9 儲存",
      "bar.kbdHintSingle": "1–9 儲存",
      "bar.hideOnSite": "在此網站隱藏",
      "bar.hideOnHost": "在 {host} 上隱藏",
      "bar.close": "關閉",
      "bar.saving": "正在儲存…",
      "bar.savedUnder": "已儲存至「{reaction}」。",
      "bar.nothingSaved": "未儲存任何內容。",
      "bar.partiallySaved": "部分已儲存。",
      "bar.loading": "正在載入反應…",
      "bar.loadFailed": "無法載入反應。",
      "bar.noAnswer": "延伸功能未回應，請重新載入此頁面。",
      "bar.reloaded": "延伸功能已重新載入，請重新載入此頁面後再儲存。",
      "rescue.dismiss": "關閉捲動救援",
      "rescue.title": "捲動救援 · {label}",
      "rescue.idle": "手動捲動瀏覽此清單，即可將未記錄的貼文封存到本機。",
      "rescue.loading": "正在檢查已封存項目…",
      "rescue.running": "已儲存：{saved} · 已封存：{archived} · 佇列：{queued}",
      "rescue.runningFailed": "已儲存：{saved} · 已封存：{archived} · 佇列：{queued} · 失敗：{failed}",
      "rescue.paused": "已暫停 · 已儲存：{saved} · 已封存：{archived} · 佇列：{queued}",
      "rescue.error": "捲動救援因錯誤而停止。",
      "rescue.retry": "重試",
      "rescue.start": "開始救援",
      "rescue.cancel": "取消",
      "rescue.resume": "繼續",
      "rescue.pause": "暫停",
      "rescue.stop": "停止",
      "rescue.requiresPro": "捲動救援需要 Pro 版本。",
      "rescue.unsupportedPage": "請先開啟支援的書籤或收藏頁面。",
      "rescue.unreachable": "無法連線到 Universal Like Button。",
      "rescue.unavailable": "捲動救援目前無法使用。",
      "rescue.notConnected": "Universal Like Button 未連線。",
      "popup.title": "Universal Like Button",
      "popup.heading": "對此頁面作出反應",
      "popup.rescueHeading": "捲動救援",
      "popup.rescueStartDefault": "在此頁面開始捲動救援",
      "popup.rescueStart": "開始捲動救援（{label}）",
      "popup.rescueNote": "在您捲動清單時儲存可見貼文，並略過已儲存的項目。",
      "popup.rescueError": "無法在此頁面啟動捲動救援。",
      "popup.rescueReload": "請重新載入頁面後再試捲動救援。",
      "popup.tabsLabel": "延伸功能設定",
      "popup.tabCapture": "擷取列",
      "popup.tabSites": "網站",
      "popup.tabMore": "更多",
      "popup.captureHeading": "指標擷取列",
      "popup.showOn": "顯示範圍",
      "popup.scopeAll": "所有網站",
      "popup.scopeIntegrated": "僅支援網站",
      "popup.scopeOff": "關閉",
      "popup.permissionWarning": "在授予所有網站存取權限前，右鍵擷取列僅在支援網站上可用。",
      "popup.grantAllSites": "授予所有網站存取權限",
      "popup.openFor": "適用對象",
      "popup.availEverywhere": "全部內容",
      "popup.availContent": "僅正文內容",
      "popup.availMedia": "媒體、連結與選取",
      "popup.availCustom": "自訂",
      "popup.layoutLegend": "排列方式",
      "popup.layoutRow": "橫向排列",
      "popup.layoutColumn": "直向排列",
      "popup.hideHostDefault": "在此網站隱藏",
      "popup.hideHost": "在 {host} 上隱藏",
      "popup.captureNote": "右鍵點擊媒體、文字、貼文、連結或頁面即可觸發。按住 Option（Windows/Linux 為 Alt）可暫時略過。「所有網站」會申請瀏覽器權限，切換後會收回。私密視窗中關閉。與設定中的「瀏覽器」同步。",
      "popup.externalHeading": "網站上的反應",
      "popup.recordThem": "自動記錄",
      "popup.recordAria": "記錄網站上的反應",
      "popup.externalNote": "為網站反應儲存副本或連結；取消反應時移到垃圾桶。私密視窗中不記錄。此開關與 App 設定中的「網站記錄」同步。",
      "popup.switchesUnavailable": "這些開關屬於 App 設定，連線 App 後即可操作。",
      "popup.ratesHeading": "反應率",
      "popup.countPosts": "統計瀏覽的貼文數",
      "popup.ratesNote": "僅統計在 X、Bluesky 和 Reddit 每日瀏覽的貼文數與反應數，不儲存連結或文字。私密視窗中不統計。統計可在設定 → 比率中查看。",
      "popup.clipboardHeading": "剪貼簿",
      "popup.noteClipboard": "記錄複製來源",
      "popup.clipboardNote": "從剪貼簿儲存時附帶來源 App 與頁面網址——絕不儲存複製內容，也不在私密視窗中執行。可在設定 → 按鈕與剪貼簿中調整。",
      "popup.diagnostics": "診斷",
      "popup.copyDiagnostic": "複製頁面診斷",
      "popup.diagnosticCopied": "已複製頁面診斷至剪貼簿。",
      "popup.diagnosticFailed": "無法複製診斷至剪貼簿。",
      "popup.pageNotSaved": "頁面未儲存。",
      "popup.savedUnder": "已儲存至「{reaction}」。",
      "popup.accessGrantedEnabled": "已授予瀏覽器權限，App 已在所有網站上啟用擷取列。",
      "popup.accessGrantedFailed": "已授予瀏覽器權限，但 App 未能變更設定。{error}",
      "popup.accessGranted": "已授予瀏覽器權限。",
      "popup.accessDeclined": "未授予存取所瀏覽網站的權限，反應將僅保留在右鍵選單中。",
      "popup.scopeError": "擷取列顯示範圍未變更。",
      "popup.targetsError": "擷取列目標範圍未變更。",
      "popup.layoutError": "擷取列排列方式未變更。",
      "popup.hostRuleError": "網站規則未變更。",
      "popup.recordError": "未能切換記錄開關。",
      "popup.countError": "未能切換統計開關。",
      "popup.clipboardError": "未能切換剪貼簿來源開關。",
      "popup.loadFailed": "無法載入反應。",
      "popup.privateNotice": "Universal Like Button 不在私密瀏覽視窗中執行。",
      "popup.httpOnlyNotice": "只能儲存 http 或 https 網址的頁面。",
      "welcome.title": "歡迎使用 Universal Like Button",
      "welcome.heading": "已加入 Universal Like Button",
      "welcome.intro": "在任意網站上右鍵點擊圖片、影片、連結、貼文、程式碼區塊、引用、選取文字或頁面，反應列會出現在指標旁。點擊一個即可儲存。",
      "welcome.permission": "為此，瀏覽器需要允許延伸功能在您造訪的網站上執行（若開啟，也用於記錄剪貼簿來源）。它僅在右鍵時檢查指標下的目標，選擇反應前不會傳送任何資料，也不在私密視窗中執行。未授予全部網站權限時，擷取列仍可在 X、Bluesky、Reddit、YouTube、GitHub、Pinterest 和 Discord 使用，右鍵選單在所有網站皆可用。",
      "welcome.allow": "在所有網站上顯示反應",
      "welcome.decline": "暫不開啟",
      "welcome.footer": "此延伸功能會儲存到本機安裝的 Universal Like Button App 中。您稍後可在延伸功能彈出視窗或 App 設定的「瀏覽器」面板中變更。",
      "welcome.granted": "已授予瀏覽器權限，App 已在所有網站上啟用擷取列。",
      "welcome.declined": "反應會保留在右鍵選單的「用反應儲存」中，擷取列在 X、Bluesky、Reddit、YouTube、GitHub、Pinterest 和 Discord 上仍可用。日後可在延伸功能工具列彈出視窗中開啟所有網站。",
      "welcome.waiting": "已授予瀏覽器權限，正在等待 App 回應。",
      "welcome.failed": "已授予瀏覽器權限，但 App 未能在所有網站上啟用擷取列。{error}",
      "welcome.error": "無法請求瀏覽器權限。",
      "welcome.alreadyGranted": "已授予瀏覽器權限。按「在所有網站上顯示反應」即可在 Universal Like Button 中開啟擷取列。",
    }),
    "es-419": Object.freeze({
      "menu.root": "Guardar con reacción",
      "menu.image.title": "Guardar imagen",
      "menu.image.saved": "Imagen guardada",
      "menu.video.title": "Guardar video",
      "menu.video.saved": "Video guardado",
      "menu.text.title": "Guardar texto seleccionado",
      "menu.text.saved": "Texto seleccionado guardado",
      "menu.page.title": "Guardar página",
      "menu.page.saved": "Página guardada",
      "menu.link.title": "Guardar enlace",
      "menu.link.saved": "Enlace guardado",
      "menu.image-behind-link.title": "Guardar imagen detrás del enlace",
      "menu.image-behind-link.saved": "Imagen detrás del enlace guardada",
      "menu.post.saved": "Publicación guardada",
      "menu.saved": "Guardado",
      "menu.retry": "Universal Like Button no está conectado. Haz clic para reintentar.",
      "menu.loadFailed": "Universal Like Button no pudo cargar las reacciones",
      "menu.none": "Universal Like Button no tiene reacciones",
      "action.title": "Reaccionar a esta página",
      "action.grantAllSites": "Universal Like Button — abre para permitir acceso a todos los sitios",
      "host.timeout": "La aplicación Universal Like Button no respondió a tiempo. Es posible que la acción no se haya completado.",
      "host.notConnected": "La aplicación Universal Like Button no está conectada. Abre sus ajustes y haz clic en Registrar en el panel Navegador.",
      "host.notConnectedSafari": "La aplicación Universal Like Button no está conectada. Confirma que Universal Like Button esté abierta y que la extensión de Safari esté activada en Safari → Configuración → Extensiones.",
      "host.invalidRequest": "Solicitud no válida para la aplicación.",
      "host.noAnswer": "La extensión no respondió.",
      "host.unreachable": "La extensión no pudo comunicarse con la aplicación.",
      "host.anotherVersion": "Esta página se abrió con otra versión de la extensión. Recarga la página.",
      "host.nothingToSave": "La página no proporcionó ese contenido al navegador, así que no se guardó nada.",
      "host.noImageBehindLink": "No se encontró ninguna imagen detrás de ese enlace, así que no se guardó nada.",
      "host.pageNotReadable": "El navegador no permitió buscar en esta página, así que no se guardó nada.",
      "host.privateNoSave": "No se guarda nada en una ventana privada.",
      "host.privateNoRecord": "No se registra nada en una ventana privada.",
      "host.privateNoRecordFrom": "No se registra nada desde una ventana privada.",
      "host.privateNoChange": "No se cambia nada en una ventana privada.",
      "host.noReactionChosen": "No se eligió ninguna reacción, así que no se guardó nada.",
      "host.invalidHost": "El nombre del sitio no es válido.",
      "host.dmOff": "El registro de mensajes directos está desactivado.",
      "host.recordOff": "El registro de esa reacción está desactivado en la aplicación, así que no se registró nada.",
      "host.nothingToRecord": "La página no indicó nada para registrar.",
      "host.unsupportedBacklog": "Reacción de rescate no compatible.",
      "outcome.notSaved": "No guardado",
      "outcome.notRecorded": "No registrado",
      "outcome.recorded": "Registrado",
      "outcome.withdrawn": "Retirado",
      "outcome.attachment.one": "1 adjunto",
      "outcome.attachment.many": "{count} adjuntos",
      "outcome.partialBoth": "Guardado parcialmente: {failed} no disponible, {queued} reintentando",
      "outcome.partialFailed": "Guardado parcialmente: no se pudo descargar {failed}",
      "outcome.queuedLink": "Guardado como enlace — reintentando {kind} en segundo plano",
      "outcome.queuedMedia": "Guardado — reintentando {queued} en segundo plano",
      "outcome.mediaWord": "archivos multimedia",
      "outcome.linkFallbackKind": "Guardado como enlace: no se pudo obtener {kind}",
      "outcome.linkFallback": "Guardado como enlace: no se pudo obtener el contenido multimedia",
      "outcome.externalBoth": "{base} ({failed} no disponible, {queued} reintentando)",
      "outcome.externalFailed": "{base} (no se pudo descargar {failed})",
      "outcome.externalQueued": "{base} (reintentando {queued} en segundo plano)",
      "external.given": "{one} en {site} registrado",
      "external.present": "{one} en {site} ya estaba registrado",
      "external.withdrawn": "{one} en {site} retirado del registro",
      "external.onSite": "En {site}",
      "external.label.Likes": "Me gusta",
      "external.label.Bookmarks": "Guardados",
      "external.label.Upvotes": "Votos a favor",
      "external.label.Saves": "Guardados",
      "external.label.Stars": "Estrellas",
      "external.one.Like": "Me gusta",
      "external.one.Bookmark": "Guardado",
      "external.one.Upvote": "Voto a favor",
      "external.one.Save": "Guardado",
      "external.one.Star": "Estrella",
      "site.notFound": "No se encontraron {subject} desde el {date}. Es posible que el sitio haya cambiado y las reacciones dadas ahí no se registren.",
      "site.buttons": "botones",
      "site.posts": "publicaciones",
      "tier.local-media-and-text": "Multimedia local + texto",
      "tier.local-images-and-text": "Imágenes locales + texto",
      "tier.local-image": "Imagen local",
      "tier.link-only": "Solo enlace",
      "tier.saves": "Guarda: {label}",
      "kind.image": "imagen",
      "kind.video": "video",
      "kind.link": "enlace",
      "kind.text": "texto",
      "kind.page": "página",
      "kind.post": "publicación",
      "bar.label.image": "Guardar imagen con reacción",
      "bar.label.video": "Guardar video con reacción",
      "bar.label.link": "Guardar enlace con reacción",
      "bar.label.selection": "Guardar texto seleccionado con reacción",
      "bar.label.text": "Guardar {label} con reacción",
      "bar.label.post": "Guardar publicación con reacción",
      "bar.label.page": "Guardar página con reacción",
      "bar.label.default": "Guardar con reacción",
      "bar.ariaTarget": "Objetivo de captura",
      "bar.ariaReactions": "Reacciones",
      "bar.kbdHintMulti": "[ / ] cambiar · 1–9 guardar",
      "bar.kbdHintSingle": "1–9 guardar",
      "bar.hideOnSite": "Ocultar en este sitio",
      "bar.hideOnHost": "Ocultar en {host}",
      "bar.close": "Cerrar",
      "bar.saving": "Guardando…",
      "bar.savedUnder": "Guardado en {reaction}.",
      "bar.nothingSaved": "No se guardó nada.",
      "bar.partiallySaved": "Guardado parcialmente.",
      "bar.loading": "Cargando reacciones…",
      "bar.loadFailed": "No se pudieron cargar las reacciones.",
      "bar.noAnswer": "La extensión no respondió. Recarga esta página.",
      "bar.reloaded": "La extensión se recargó. Recarga esta página para guardar desde ella.",
      "rescue.dismiss": "Cerrar Rescate por desplazamiento",
      "rescue.title": "Rescate · {label}",
      "rescue.idle": "Desplázate manualmente por esta lista para archivar localmente las publicaciones no registradas.",
      "rescue.loading": "Comprobando elementos ya archivados…",
      "rescue.running": "Guardados: {saved} · Ya archivados: {archived} · En cola: {queued}",
      "rescue.runningFailed": "Guardados: {saved} · Ya archivados: {archived} · En cola: {queued} · Fallidos: {failed}",
      "rescue.paused": "En pausa · Guardados: {saved} · Ya archivados: {archived} · En cola: {queued}",
      "rescue.error": "El rescate se detuvo debido a un error.",
      "rescue.retry": "Reintentar",
      "rescue.start": "Iniciar rescate",
      "rescue.cancel": "Cancelar",
      "rescue.resume": "Reanudar",
      "rescue.pause": "Pausar",
      "rescue.stop": "Detener",
      "rescue.requiresPro": "El rescate requiere Pro.",
      "rescue.unsupportedPage": "Abre primero una página compatible de Guardados o Marcadores.",
      "rescue.unreachable": "No se pudo conectar con Universal Like Button.",
      "rescue.unavailable": "El rescate no está disponible.",
      "rescue.notConnected": "Universal Like Button no está conectado.",
      "popup.title": "Universal Like Button",
      "popup.heading": "Reaccionar a esta página",
      "popup.rescueHeading": "Rescate por desplazamiento",
      "popup.rescueStartDefault": "Iniciar rescate en esta página",
      "popup.rescueStart": "Iniciar rescate ({label})",
      "popup.rescueNote": "Guarda publicaciones visibles mientras recorres esta lista y omite las ya guardadas.",
      "popup.rescueError": "No se pudo iniciar el rescate en esta página.",
      "popup.rescueReload": "Recarga la página e intenta el rescate de nuevo.",
      "popup.tabsLabel": "Ajustes de la extensión",
      "popup.tabCapture": "Barra",
      "popup.tabSites": "Sitios",
      "popup.tabMore": "Más",
      "popup.captureHeading": "Barra de captura del puntero",
      "popup.showOn": "Mostrar en",
      "popup.scopeAll": "Todos los sitios",
      "popup.scopeIntegrated": "Solo sitios compatibles",
      "popup.scopeOff": "Desactivada",
      "popup.permissionWarning": "La barra de clic derecho está limitada a sitios compatibles hasta que otorgues acceso a todos los sitios.",
      "popup.grantAllSites": "Permitir acceso a todos los sitios",
      "popup.openFor": "Abrir para",
      "popup.availEverywhere": "Todo",
      "popup.availContent": "Solo contenido",
      "popup.availMedia": "Multimedia, enlaces y selección",
      "popup.availCustom": "Personalizado",
      "popup.layoutLegend": "Disposición",
      "popup.layoutRow": "En fila",
      "popup.layoutColumn": "En columna",
      "popup.hideHostDefault": "Ocultar en este sitio",
      "popup.hideHost": "Ocultar en {host}",
      "popup.captureNote": "Haz clic derecho en multimedia, texto, publicaciones, enlaces o páginas. Mantén Option (Alt en Windows/Linux) para omitirla. Todos los sitios pide permiso del navegador; al cambiar se revoca. Desactivada en ventanas privadas. Compartido con Navegador en Configuración.",
      "popup.externalHeading": "Reacciones dadas en sitios",
      "popup.recordThem": "Registrarlas",
      "popup.recordAria": "Registrar reacciones dadas en sitios",
      "popup.externalNote": "Guarda copias o enlaces de las reacciones del sitio; al retirar una se mueve al Basurero. No se registra nada en ventanas privadas. Los interruptores son los de la aplicación, también en Grabación de sitios.",
      "popup.switchesUnavailable": "Los interruptores son ajustes de la aplicación, así que funcionan cuando está conectada.",
      "popup.ratesHeading": "Tasas de reacción",
      "popup.countPosts": "Contar publicaciones vistas",
      "popup.ratesNote": "Cuenta publicaciones vistas y reacciones diarias en X, Bluesky y Reddit sin guardar enlaces ni texto. No se cuenta nada en ventanas privadas. Las tasas aparecen en Tasas en Configuración.",
      "popup.clipboardHeading": "Portapapeles",
      "popup.noteClipboard": "Anotar de dónde provienen las copias",
      "popup.clipboardNote": "Incluye la app de origen y la dirección de la página al guardar desde el portapapeles; nunca lo que copias ni en ventanas privadas. También en Botón y portapapeles en Configuración.",
      "popup.diagnostics": "Diagnóstico",
      "popup.copyDiagnostic": "Copiar diagnóstico de la página",
      "popup.diagnosticCopied": "Diagnóstico copiado al portapapeles.",
      "popup.diagnosticFailed": "No se pudo copiar el diagnóstico al portapapeles.",
      "popup.pageNotSaved": "No se guardó la página.",
      "popup.savedUnder": "Guardado en {reaction}.",
      "popup.accessGrantedEnabled": "Acceso concedido. La aplicación activó la barra de captura en todos los sitios.",
      "popup.accessGrantedFailed": "Acceso concedido. La aplicación no cambió el ajuste. {error}",
      "popup.accessGranted": "Acceso concedido.",
      "popup.accessDeclined": "No se otorgó permiso para leer los sitios que visitas, así que las reacciones siguen en el menú contextual.",
      "popup.scopeError": "No se cambió el alcance de la barra de captura.",
      "popup.targetsError": "No se cambiaron los objetivos de la barra de captura.",
      "popup.layoutError": "No se cambió la disposición de la barra.",
      "popup.hostRuleError": "No se cambió la regla del sitio.",
      "popup.recordError": "No se pudo activar o desactivar el registro.",
      "popup.countError": "No se pudo activar o desactivar el conteo.",
      "popup.clipboardError": "No se pudo activar o desactivar el origen del portapapeles.",
      "popup.loadFailed": "No se pudieron cargar las reacciones.",
      "popup.privateNotice": "Universal Like Button no funciona en ventanas privadas.",
      "popup.httpOnlyNotice": "Solo se pueden guardar páginas con dirección http o https.",
      "welcome.title": "Bienvenido a Universal Like Button",
      "welcome.heading": "Universal Like Button está listo",
      "welcome.intro": "Haz clic derecho en una imagen, video, enlace, publicación, bloque de código, cita, selección o página en cualquier sitio y tus reacciones aparecerán junto al puntero. Haz clic en una para guardar.",
      "welcome.permission": "Para eso, el navegador debe permitir que la extensión funcione en los sitios que visitas (también se usa para anotar el origen del portapapeles si lo activas). Solo inspecciona lo que está bajo el puntero al hacer clic derecho, no envía nada hasta que elijas una reacción y no funciona en ventanas privadas. Sin acceso a todos los sitios, la barra sigue funcionando en X, Bluesky, Reddit, YouTube, GitHub, Pinterest y Discord, y las mismas reacciones siguen en el menú contextual en todas partes.",
      "welcome.allow": "Mostrar reacciones en todos los sitios",
      "welcome.decline": "Ahora no",
      "welcome.footer": "La extensión guarda en la aplicación Universal Like Button instalada en esta computadora. Puedes cambiarlo después en el menú de la extensión o en Navegador en Configuración.",
      "welcome.granted": "Acceso concedido. La aplicación activó la barra de captura en todos los sitios.",
      "welcome.declined": "Las reacciones siguen en el menú contextual bajo Guardar con reacción, y la barra funciona en X, Bluesky, Reddit, YouTube, GitHub, Pinterest y Discord. Para activar todos los sitios más tarde, usa la ventana emergente de la extensión.",
      "welcome.waiting": "Acceso concedido. Esperando a la aplicación.",
      "welcome.failed": "Acceso concedido. La aplicación no activó la barra de captura en todos los sitios. {error}",
      "welcome.error": "No se pudo solicitar el acceso del navegador.",
      "welcome.alreadyGranted": "El acceso ya está concedido. Haz clic en “Mostrar reacciones en todos los sitios” para activar la barra en Universal Like Button.",
    }),
    vi: Object.freeze({
      "menu.root": "Lưu bằng phản ứng",
      "menu.image.title": "Lưu hình ảnh",
      "menu.image.saved": "Đã lưu hình ảnh",
      "menu.video.title": "Lưu video",
      "menu.video.saved": "Đã lưu video",
      "menu.text.title": "Lưu văn bản đã chọn",
      "menu.text.saved": "Đã lưu văn bản đã chọn",
      "menu.page.title": "Lưu trang",
      "menu.page.saved": "Đã lưu trang",
      "menu.link.title": "Lưu liên kết",
      "menu.link.saved": "Đã lưu liên kết",
      "menu.image-behind-link.title": "Lưu hình ảnh phía sau liên kết",
      "menu.image-behind-link.saved": "Đã lưu hình ảnh phía sau liên kết",
      "menu.post.saved": "Đã lưu bài đăng",
      "menu.saved": "Đã lưu",
      "menu.retry": "Universal Like Button chưa kết nối. Nhấp để thử lại.",
      "menu.loadFailed": "Universal Like Button không thể tải phản ứng",
      "menu.none": "Universal Like Button chưa có phản ứng nào",
      "action.title": "Phản ứng với trang này",
      "action.grantAllSites": "Universal Like Button — mở để cấp quyền truy cập mọi trang web",
      "host.timeout": "Ứng dụng Universal Like Button không trả lời kịp thời. Thao tác có thể chưa được thực hiện.",
      "host.notConnected": "Ứng dụng Universal Like Button chưa kết nối. Mở cài đặt ứng dụng và nhấp Đăng ký trong mục Trình duyệt.",
      "host.notConnectedSafari": "Ứng dụng Universal Like Button chưa kết nối. Xác nhận ứng dụng đang mở và tiện ích Safari đã được bật trong Safari → Cài đặt → Tiện ích mở rộng.",
      "host.invalidRequest": "Yêu cầu tới ứng dụng không hợp lệ.",
      "host.noAnswer": "Tiện ích mở rộng không trả lời.",
      "host.unreachable": "Tiện ích mở rộng không thể kết nối tới ứng dụng.",
      "host.anotherVersion": "Trang này được mở bằng phiên bản tiện ích khác. Hãy tải lại trang.",
      "host.nothingToSave": "Trang không cung cấp nội dung đó cho trình duyệt nên chưa lưu gì.",
      "host.noImageBehindLink": "Không tìm thấy hình ảnh phía sau liên kết đó nên chưa lưu gì.",
      "host.pageNotReadable": "Trình duyệt không cho phép tìm kiếm trên trang này nên chưa lưu gì.",
      "host.privateNoSave": "Không lưu gì trong cửa sổ riêng tư.",
      "host.privateNoRecord": "Không ghi nhận gì trong cửa sổ riêng tư.",
      "host.privateNoRecordFrom": "Không ghi nhận gì từ cửa sổ riêng tư.",
      "host.privateNoChange": "Không thay đổi gì trong cửa sổ riêng tư.",
      "host.noReactionChosen": "Chưa chọn phản ứng nào nên chưa lưu gì.",
      "host.invalidHost": "Tên miền không hợp lệ.",
      "host.dmOff": "Đã tắt ghi nhận tin nhắn trực tiếp.",
      "host.recordOff": "Đã tắt ghi nhận phản ứng đó trong ứng dụng nên chưa lưu.",
      "host.nothingToRecord": "Trang không có thông tin để ghi nhận.",
      "host.unsupportedBacklog": "Phản ứng khôi phục không được hỗ trợ.",
      "outcome.notSaved": "Chưa lưu",
      "outcome.notRecorded": "Chưa ghi nhận",
      "outcome.recorded": "Đã ghi nhận",
      "outcome.withdrawn": "Đã gỡ bỏ",
      "outcome.attachment.one": "1 tệp đính kèm",
      "outcome.attachment.many": "{count} tệp đính kèm",
      "outcome.partialBoth": "Đã lưu một phần: {failed} không khả dụng, {queued} đang thử lại",
      "outcome.partialFailed": "Đã lưu một phần: không thể tải {failed}",
      "outcome.queuedLink": "Đã lưu dưới dạng liên kết — đang thử lại {kind} trong nền",
      "outcome.queuedMedia": "Đã lưu — đang thử lại {queued} trong nền",
      "outcome.mediaWord": "tệp phương tiện",
      "outcome.linkFallbackKind": "Đã lưu dưới dạng liên kết: không thể tải {kind}",
      "outcome.linkFallback": "Đã lưu dưới dạng liên kết: không thể tải tệp phương tiện",
      "outcome.externalBoth": "{base} ({failed} không khả dụng, {queued} đang thử lại)",
      "outcome.externalFailed": "{base} (không thể tải {failed})",
      "outcome.externalQueued": "{base} (đang thử lại {queued} trong nền)",
      "external.given": "Đã ghi nhận {one} trên {site}",
      "external.present": "{one} trên {site} đã có trong bản ghi",
      "external.withdrawn": "Đã gỡ bản ghi {one} trên {site}",
      "external.onSite": "Trên {site}",
      "external.label.Likes": "Lượt thích",
      "external.label.Bookmarks": "Dấu trang",
      "external.label.Upvotes": "Lượt ủng hộ",
      "external.label.Saves": "Mục đã lưu",
      "external.label.Stars": "Sao",
      "external.one.Like": "Lượt thích",
      "external.one.Bookmark": "Dấu trang",
      "external.one.Upvote": "Lượt ủng hộ",
      "external.one.Save": "Lượt lưu",
      "external.one.Star": "Sao",
      "site.notFound": "Không tìm thấy {subject} kể từ {date}. Trang có thể đã thay đổi nên phản ứng tại đây có thể không được ghi nhận.",
      "site.buttons": "nút",
      "site.posts": "bài đăng",
      "tier.local-media-and-text": "Phương tiện cục bộ + văn bản",
      "tier.local-images-and-text": "Hình ảnh cục bộ + văn bản",
      "tier.local-image": "Hình ảnh cục bộ",
      "tier.link-only": "Chỉ liên kết",
      "tier.saves": "Lưu: {label}",
      "kind.image": "hình ảnh",
      "kind.video": "video",
      "kind.link": "liên kết",
      "kind.text": "văn bản",
      "kind.page": "trang",
      "kind.post": "bài đăng",
      "bar.label.image": "Lưu hình ảnh bằng phản ứng",
      "bar.label.video": "Lưu video bằng phản ứng",
      "bar.label.link": "Lưu liên kết bằng phản ứng",
      "bar.label.selection": "Lưu văn bản đã chọn bằng phản ứng",
      "bar.label.text": "Lưu {label} bằng phản ứng",
      "bar.label.post": "Lưu bài đăng bằng phản ứng",
      "bar.label.page": "Lưu trang bằng phản ứng",
      "bar.label.default": "Lưu bằng phản ứng",
      "bar.ariaTarget": "Mục tiêu lưu",
      "bar.ariaReactions": "Phản ứng",
      "bar.kbdHintMulti": "[ / ] chuyển · 1–9 lưu",
      "bar.kbdHintSingle": "1–9 lưu",
      "bar.hideOnSite": "Ẩn trên trang này",
      "bar.hideOnHost": "Ẩn trên {host}",
      "bar.close": "Đóng",
      "bar.saving": "Đang lưu…",
      "bar.savedUnder": "Đã lưu vào {reaction}.",
      "bar.nothingSaved": "Chưa lưu gì.",
      "bar.partiallySaved": "Đã lưu một phần.",
      "bar.loading": "Đang tải phản ứng…",
      "bar.loadFailed": "Không thể tải phản ứng.",
      "bar.noAnswer": "Tiện ích mở rộng không trả lời. Hãy tải lại trang này.",
      "bar.reloaded": "Tiện ích mở rộng đã tải lại. Hãy tải lại trang này để lưu.",
      "rescue.dismiss": "Đóng Khôi phục khi cuộn",
      "rescue.title": "Khôi phục · {label}",
      "rescue.idle": "Cuộn thủ công danh sách này để lưu trữ cục bộ các bài đăng chưa được ghi nhận.",
      "rescue.loading": "Đang kiểm tra các mục đã lưu trữ…",
      "rescue.running": "Đã lưu: {saved} · Đã lưu trữ: {archived} · Hàng đợi: {queued}",
      "rescue.runningFailed": "Đã lưu: {saved} · Đã lưu trữ: {archived} · Hàng đợi: {queued} · Lỗi: {failed}",
      "rescue.paused": "Tạm dừng · Đã lưu: {saved} · Đã lưu trữ: {archived} · Hàng đợi: {queued}",
      "rescue.error": "Khôi phục khi cuộn đã dừng do lỗi.",
      "rescue.retry": "Thử lại",
      "rescue.start": "Bắt đầu khôi phục",
      "rescue.cancel": "Hủy",
      "rescue.resume": "Tiếp tục",
      "rescue.pause": "Tạm dừng",
      "rescue.stop": "Dừng",
      "rescue.requiresPro": "Khôi phục khi cuộn cần bản Pro.",
      "rescue.unsupportedPage": "Hãy mở trang Dấu trang hoặc Đã lưu được hỗ trợ trước.",
      "rescue.unreachable": "Không thể kết nối tới Universal Like Button.",
      "rescue.unavailable": "Khôi phục khi cuộn hiện không khả dụng.",
      "rescue.notConnected": "Universal Like Button chưa kết nối.",
      "popup.title": "Universal Like Button",
      "popup.heading": "Phản ứng với trang này",
      "popup.rescueHeading": "Khôi phục khi cuộn",
      "popup.rescueStartDefault": "Bắt đầu khôi phục trên trang này",
      "popup.rescueStart": "Bắt đầu khôi phục ({label})",
      "popup.rescueNote": "Lưu bài đăng hiển thị khi bạn cuộn danh sách và bỏ qua mục đã lưu.",
      "popup.rescueError": "Không thể bắt đầu khôi phục trên trang này.",
      "popup.rescueReload": "Tải lại trang và thử khôi phục lần nữa.",
      "popup.tabsLabel": "Cài đặt tiện ích mở rộng",
      "popup.tabCapture": "Thanh lưu",
      "popup.tabSites": "Trang web",
      "popup.tabMore": "Khác",
      "popup.captureHeading": "Thanh lưu theo con trỏ",
      "popup.showOn": "Hiển thị trên",
      "popup.scopeAll": "Mọi trang web",
      "popup.scopeIntegrated": "Chỉ trang được hỗ trợ",
      "popup.scopeOff": "Tắt",
      "popup.permissionWarning": "Thanh nhấp phải chỉ hoạt động trên trang được hỗ trợ cho đến khi bạn cấp quyền truy cập mọi trang web.",
      "popup.grantAllSites": "Cấp quyền truy cập mọi trang web",
      "popup.openFor": "Mở cho",
      "popup.availEverywhere": "Tất cả",
      "popup.availContent": "Chỉ nội dung",
      "popup.availMedia": "Phương tiện, liên kết & văn bản chọn",
      "popup.availCustom": "Tùy chỉnh",
      "popup.layoutLegend": "Bố cục",
      "popup.layoutRow": "Theo hàng",
      "popup.layoutColumn": "Theo cột",
      "popup.hideHostDefault": "Ẩn trên trang này",
      "popup.hideHost": "Ẩn trên {host}",
      "popup.captureNote": "Nhấp phải vào phương tiện, văn bản, bài đăng, liên kết hoặc trang. Giữ Option (Alt trên Windows/Linux) để bỏ qua. Mọi trang web sẽ yêu cầu quyền trình duyệt; chuyển chế độ khác sẽ thu hồi quyền. Tắt trong cửa sổ riêng tư. Đồng bộ với Trình duyệt trong Cài đặt.",
      "popup.externalHeading": "Phản ứng trên các trang web",
      "popup.recordThem": "Ghi nhận",
      "popup.recordAria": "Ghi nhận phản ứng trên các trang web",
      "popup.externalNote": "Lưu bản sao hoặc liên kết cho phản ứng trên trang; khi hủy sẽ chuyển vào Thùng rác. Không ghi nhận trong cửa sổ riêng tư. Công tắc dùng chung với mục Ghi trang web trong ứng dụng.",
      "popup.switchesUnavailable": "Các công tắc thuộc cài đặt ứng dụng nên chỉ hoạt động khi ứng dụng đã kết nối.",
      "popup.ratesHeading": "Tỷ lệ phản ứng",
      "popup.countPosts": "Đếm bài đăng đã xem",
      "popup.ratesNote": "Đếm số bài đã xem và phản ứng mỗi ngày trên X, Bluesky và Reddit mà không lưu liên kết hay văn bản. Không đếm trong cửa sổ riêng tư. Xem tại mục Tỷ lệ trong Cài đặt.",
      "popup.clipboardHeading": "Bảng tạm",
      "popup.noteClipboard": "Ghi lại nguồn sao chép",
      "popup.clipboardNote": "Lưu kèm ứng dụng nguồn và địa chỉ trang khi lưu từ bảng tạm — không bao giờ lưu nội dung bạn sao chép và không chạy trong cửa sổ riêng tư. Cũng có trong Nút & Bảng tạm.",
      "popup.diagnostics": "Chẩn đoán",
      "popup.copyDiagnostic": "Sao chép chẩn đoán trang",
      "popup.diagnosticCopied": "Đã sao chép chẩn đoán trang vào bảng tạm.",
      "popup.diagnosticFailed": "Không thể sao chép chẩn đoán vào bảng tạm.",
      "popup.pageNotSaved": "Trang chưa được lưu.",
      "popup.savedUnder": "Đã lưu vào {reaction}.",
      "popup.accessGrantedEnabled": "Đã cấp quyền trình duyệt. Ứng dụng đã bật thanh lưu trên mọi trang web.",
      "popup.accessGrantedFailed": "Đã cấp quyền trình duyệt. Ứng dụng chưa thay đổi cài đặt. {error}",
      "popup.accessGranted": "Đã cấp quyền trình duyệt.",
      "popup.accessDeclined": "Chưa cấp quyền đọc các trang bạn truy cập nên các phản ứng vẫn ở trong menu ngữ cảnh.",
      "popup.scopeError": "Chưa thay đổi phạm vi thanh lưu.",
      "popup.targetsError": "Chưa thay đổi mục tiêu thanh lưu.",
      "popup.layoutError": "Chưa thay đổi bố cục thanh lưu.",
      "popup.hostRuleError": "Chưa thay đổi quy tắc trang web.",
      "popup.recordError": "Không thể bật hoặc tắt ghi nhận.",
      "popup.countError": "Không thể bật hoặc tắt đếm bài.",
      "popup.clipboardError": "Không thể bật hoặc tắt ghi nguồn bảng tạm.",
      "popup.loadFailed": "Không thể tải phản ứng.",
      "popup.privateNotice": "Universal Like Button không hoạt động trong cửa sổ riêng tư.",
      "popup.httpOnlyNotice": "Chỉ có thể lưu các trang có địa chỉ http hoặc https.",
      "welcome.title": "Chào mừng đến với Universal Like Button",
      "welcome.heading": "Đã thêm Universal Like Button",
      "welcome.intro": "Nhấp phải vào hình ảnh, video, liên kết, bài đăng, khối mã, trích dẫn, văn bản đã chọn hoặc trang trên bất kỳ trang web nào và các phản ứng của bạn sẽ hiện cạnh con trỏ. Nhấp một mục để lưu.",
      "welcome.permission": "Để làm điều đó, trình duyệt cần cho phép tiện ích chạy trên các trang bạn truy cập (cũng dùng để ghi nguồn bảng tạm nếu bạn bật trong Cài đặt). Tiện ích chỉ kiểm tra mục dưới con trỏ khi bạn nhấp phải, không gửi gì cho đến khi bạn chọn phản ứng và không chạy trong cửa sổ riêng tư. Nếu chưa cấp quyền mọi trang web, thanh lưu vẫn hoạt động trên X, Bluesky, Reddit, YouTube, GitHub, Pinterest và Discord, và menu ngữ cảnh hoạt động ở mọi nơi.",
      "welcome.allow": "Hiển thị phản ứng trên mọi trang web",
      "welcome.decline": "Để sau",
      "welcome.footer": "Tiện ích lưu vào ứng dụng Universal Like Button đã cài trên máy tính này. Bạn có thể thay đổi sau trong cửa sổ bật lên của tiện ích hoặc mục Trình duyệt trong Cài đặt.",
      "welcome.granted": "Đã cấp quyền trình duyệt. Ứng dụng đã bật thanh lưu trên mọi trang web.",
      "welcome.declined": "Các phản ứng vẫn ở menu ngữ cảnh dưới mục Lưu bằng phản ứng, và thanh lưu hoạt động trên X, Bluesky, Reddit, YouTube, GitHub, Pinterest và Discord. Bạn có thể bật mọi trang web sau trong cửa sổ bật lên của tiện ích.",
      "welcome.waiting": "Đã cấp quyền trình duyệt. Đang chờ ứng dụng.",
      "welcome.failed": "Đã cấp quyền trình duyệt. Ứng dụng chưa bật thanh lưu trên mọi trang web. {error}",
      "welcome.error": "Không thể yêu cầu quyền trình duyệt.",
      "welcome.alreadyGranted": "Quyền trình duyệt đã được cấp. Nhấp “Hiển thị phản ứng trên mọi trang web” để bật thanh lưu trong Universal Like Button.",
    }),
  });

  function resolveExtensionLocale(localeOverride, runtimeApi = api) {
    const raw =
      (typeof localeOverride === "string" && localeOverride.trim() ? localeOverride : null)
      ?? runtimeApi?.i18n?.getUILanguage?.()
      ?? globalThis.navigator?.language
      ?? globalThis.document?.documentElement?.lang
      ?? "en";
    const normalized = String(raw).trim().toLowerCase().replaceAll("_", "-");
    if (
      normalized.startsWith("zh-hant")
      || normalized.startsWith("zh-tw")
      || normalized.startsWith("zh-hk")
      || normalized.startsWith("zh-mo")
    ) {
      return "zh-Hant";
    }
    if (normalized.startsWith("zh")) return "zh-Hans";
    if (normalized.startsWith("es")) return "es-419";
    if (normalized.startsWith("vi")) return "vi";
    return "en";
  }

  function t(key, vars = undefined, localeOverride = undefined) {
    const locale = resolveExtensionLocale(localeOverride);
    const template = EXTENSION_MESSAGES[locale]?.[key] ?? EXTENSION_MESSAGES.en[key] ?? key;
    if (!vars || typeof vars !== "object") return template;
    return template.replace(/\{([a-zA-Z0-9_]+)\}/g, (_, name) =>
      Object.hasOwn(vars, name) ? String(vars[name]) : `{${name}}`,
    );
  }

  function applyDocumentTranslations(doc, localeOverride = undefined) {
    if (!doc) return resolveExtensionLocale(localeOverride);
    const locale = resolveExtensionLocale(localeOverride);
    if (doc.documentElement) doc.documentElement.lang = locale;
    for (const el of doc.querySelectorAll?.("[data-i18n]") ?? []) {
      const key = el.dataset?.i18n;
      if (key) el.textContent = t(key, undefined, locale);
    }
    for (const el of doc.querySelectorAll?.("[data-i18n-aria-label]") ?? []) {
      const key = el.dataset?.i18nAriaLabel;
      if (key) el.setAttribute("aria-label", t(key, undefined, locale));
    }
    for (const el of doc.querySelectorAll?.("[data-i18n-title]") ?? []) {
      const key = el.dataset?.i18nTitle;
      if (key) el.setAttribute("title", t(key, undefined, locale));
    }
    return locale;
  }

  globalThis.universalLikeButtonCommon = {
    api,
    EXTENSION_VERSION,
    EXTENSION_MESSAGES,
    resolveExtensionLocale,
    t,
    applyDocumentTranslations,
    CAPTURE_BAR_REACTIONS_MESSAGE_TYPE,
    CAPTURE_BAR_SAVE_MESSAGE_TYPE,
    CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE,
    CAPTURE_BAR_OPEN_KEYBOARD_MESSAGE_TYPE,
    CAPTURE_BAR_SETTING_KEY,
    ALL_SITES_ACCESS_KEY,
    CLIPBOARD_ORIGIN_SETTING_KEY,
    bundledSiteMatches,
    matchesPattern,
    isPassiveSiteAllowed,
    isDiscordDirectMessagePage,
    observeLocalSettings,
    CAPTURE_BAR_MAXIMUM_CANDIDATES,
    CAPTURE_BAR_MAXIMUM_HOST_RULES,
    CAPTURE_BAR_SITE_SCOPES,
    CAPTURE_BAR_AVAILABILITIES,
    CAPTURE_BAR_TARGET_FAMILIES,
    CAPTURE_BAR_MODIFIER_BEHAVIORS,
    CAPTURE_BAR_HOST_POLICIES,
    CAPTURE_BAR_AVAILABILITY_PRESETS,
    CAPTURE_BAR_DEFAULT_EXCLUDED_HOSTS,
    CAPTURE_BAR_DEFAULTS,
    PAGE_COPY_MESSAGE_TYPE,
    EXTERNAL_REACTION_MESSAGE_TYPE,
    EXTERNAL_REACTIONS_SETTING_KEY,
    RECORDED_CHECK_MESSAGE_TYPE,
    POSTS_SEEN_SETTING_KEY,
    POSTS_SEEN_MESSAGE_TYPE,
    REACTION_COUNTED_MESSAGE_TYPE,
    SITE_CHECK_MESSAGE_TYPE,
    SITE_CHECK_FINDINGS,
    DISCORD_SAVE_EMOJI_SETTING_KEY,
    DISCORD_INCLUDE_DMS_SETTING_KEY,
    DEFAULT_DISCORD_SAVE_EMOJI,
    BACKLOG_RESCUE_AVAILABLE_KEY,
    RESCUE_LIST_KEYS_MESSAGE_TYPE,
    RESCUE_START_MESSAGE_TYPE,
    detectBacklogRescueTarget,
    externalSubjectKey,
    subjectIdentity,
    MAXIMUM_SEEN_ADDRESSES,
    MAXIMUM_COPY_COUNT,
    MAXIMUM_TEXT_LENGTH,
    PRODUCT_FIELD_LIMITS,
    parseURL,
    isWebAddress,
    isInlineImageAddress,
    isCheckoutOrPaymentURL,
    withoutQuery,
    safeDecodeURIComponent,
    bestSrcsetAddress,
    registerSiteExtractor,
    matchingElements,
    normalizeHost,
    isDefaultExcludedHost,
    normalizeDiscordSaveEmoji,
    normalizeCaptureBarConfiguration,
    isHostAllowedByCaptureBar,
    isModifierSatisfied,
    reactionFace,
    collapsed,
    shortened,
    truncateUnicode,
  };
})();
