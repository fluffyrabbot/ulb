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

  /** Text with every run of blank space made one space, and none at its ends. */
  function collapsed(text) {
    return (typeof text === "string" ? text.slice(0, 100_000) : "").replace(/\s+/g, " ").trim();
  }

  /** Text cut to a length, with a mark that more followed. */
  function shortened(text, length) {
    return text.length > length ? `${text.slice(0, length - 1).trimEnd()}…` : text;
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

  globalThis.universalLikeButtonCommon = {
    api,
    EXTENSION_VERSION,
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
  };
})();
