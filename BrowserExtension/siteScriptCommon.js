// SPDX-License-Identifier: MIT
// Shared classic-script utilities, protocol constants, and CaptureBarConfiguration normalization
// exposed on `globalThis.universalLikeButtonCommon` so content scripts (`captureDetectors.js`,
// `captureBar.js`, `reactionWatcher.js`, `pageCopy.js`, `xDom.js`, and per-site adapters)
// share one implementation with zero build step.

(() => {
  // A copy left in a page by the extension as it was before an update or a reload can
  // no longer reach it, and what it left here holds that copy's dead connection. Only
  // a copy that still reaches the extension is kept; any other is replaced, so the
  // scripts put into the page after this one are not given a connection that is gone.
  if (globalThis.universalLikeButtonCommon?.api?.runtime?.id) return;

  const api = globalThis.browser ?? globalThis.chrome;

  const CAPTURE_BAR_REACTIONS_MESSAGE_TYPE = "capture-bar-reactions";
  const CAPTURE_BAR_SAVE_MESSAGE_TYPE = "capture-bar-save";
  const CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE = "capture-bar-hide-host";
  const CAPTURE_BAR_OPEN_KEYBOARD_MESSAGE_TYPE = "capture-bar-open-keyboard";
  const CAPTURE_BAR_SETTING_KEY = "captureBarConfiguration";
  const PAGE_COPY_MESSAGE_TYPE = "page-copy";
  const EXTERNAL_REACTION_MESSAGE_TYPE = "external-reaction";
  const EXTERNAL_REACTIONS_SETTING_KEY = "externalReactions";
  const RECORDED_CHECK_MESSAGE_TYPE = "external-reactions-recorded-check";
  const POSTS_SEEN_SETTING_KEY = "countsPostsSeen";
  const POSTS_SEEN_MESSAGE_TYPE = "posts-seen";
  const REACTION_COUNTED_MESSAGE_TYPE = "reaction-counted";

  const MAXIMUM_SEEN_ADDRESSES = 200;
  const MAXIMUM_COPY_COUNT = 4;
  const MAXIMUM_TEXT_LENGTH = 200;
  const CAPTURE_BAR_MAXIMUM_CANDIDATES = 4;
  const CAPTURE_BAR_MAXIMUM_HOST_RULES = 500;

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
    if (typeof href !== "string" || !href) return null;
    try {
      return base === undefined ? new URL(href) : new URL(href, base);
    } catch {
      return null;
    }
  }

  /** Whether an address is one the application can fetch: http or https. */
  function isWebAddress(address) {
    return typeof address === "string" && /^https?:\/\/[^/]/i.test(address);
  }

  /** Whether an address is an inline base64-encoded image data URL. */
  function isInlineImageAddress(address) {
    return typeof address === "string" && /^data:image\/[a-z0-9.+-]+;base64,[A-Za-z0-9+/=\s]+$/i.test(address);
  }

  /** An address without its query or hash, for telling whether two name the same file. */
  function withoutQuery(address) {
    const url = parseURL(address);
    return url ? url.origin + url.pathname : null;
  }

  /** Normalizes a hostname for host-rule comparison, matching Swift `CaptureBarConfiguration.normalizeHost`. */
  function normalizeHost(raw) {
    if (typeof raw !== "string") return null;
    const host = raw.trim().toLowerCase().replace(/\.+$/, "");
    if (!host || host.length > 253 || host.startsWith(".") || host.includes("..")) return null;
    return /^[a-z0-9.-]+$/.test(host) ? host : null;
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
    if (!raw || typeof raw !== "object") {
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

    let enabledTargets;
    let availability;
    if (Array.isArray(raw.enabledTargets)) {
      enabledTargets = canonicalCaptureTargets(raw.enabledTargets);
      availability = raw.availability === "custom" ? "custom" : availabilityForTargets(enabledTargets);
    } else {
      availability = CAPTURE_BAR_AVAILABILITIES.includes(raw.availability) ? raw.availability : CAPTURE_BAR_DEFAULTS.availability;
      enabledTargets = [...(CAPTURE_BAR_AVAILABILITY_PRESETS[availability] ?? CAPTURE_BAR_DEFAULTS.enabledTargets)];
    }

    const hostRules = {};
    if (raw.hostRules && typeof raw.hostRules === "object") {
      let count = 0;
      for (const key of Object.keys(raw.hostRules).sort()) {
        const policy = raw.hostRules[key];
        if (!CAPTURE_BAR_HOST_POLICIES.includes(policy)) continue;
        const normalized = normalizeHost(key);
        if (!normalized) continue;
        if (!(normalized in hostRules)) {
          if (count >= CAPTURE_BAR_MAXIMUM_HOST_RULES) break;
          count += 1;
        }
        hostRules[normalized] = policy;
      }
    }

    return { siteScope, availability, enabledTargets, orientation, modifierBehavior, hostRules };
  }

  /** Whether the pointer capture bar is allowed on `rawHost` under `config`. */
  function isHostAllowedByCaptureBar(config, rawHost) {
    const normalizedConfig = normalizeCaptureBarConfiguration(config);
    if (normalizedConfig.siteScope === "disabled") return false;
    const host = normalizeHost(rawHost);
    if (!host) return false;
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

  /** The element drawing a reaction: the picture the application sent, or the symbol. */
  function reactionFace(reaction, doc = document) {
    if (typeof reaction?.picture === "string" && reaction.picture.startsWith("data:image/")) {
      const image = doc.createElement("img");
      image.src = reaction.picture;
      image.alt = "";
      image.className = "picture";
      return image;
    }
    const symbol = doc.createElement("span");
    symbol.textContent = reaction?.symbol ?? "";
    return symbol;
  }

  /** Text with every run of blank space made one space, and none at its ends. */
  function collapsed(text) {
    return (text ?? "").replace(/\s+/g, " ").trim();
  }

  /** Text cut to a length, with a mark that more followed. */
  function shortened(text, length) {
    return text.length > length ? `${text.slice(0, length - 1).trimEnd()}…` : text;
  }

  globalThis.universalLikeButtonCommon = {
    api,
    CAPTURE_BAR_REACTIONS_MESSAGE_TYPE,
    CAPTURE_BAR_SAVE_MESSAGE_TYPE,
    CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE,
    CAPTURE_BAR_OPEN_KEYBOARD_MESSAGE_TYPE,
    CAPTURE_BAR_SETTING_KEY,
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
    MAXIMUM_SEEN_ADDRESSES,
    MAXIMUM_COPY_COUNT,
    MAXIMUM_TEXT_LENGTH,
    parseURL,
    isWebAddress,
    isInlineImageAddress,
    withoutQuery,
    normalizeHost,
    canonicalCaptureTargets,
    availabilityForTargets,
    normalizeCaptureBarConfiguration,
    isHostAllowedByCaptureBar,
    isModifierSatisfied,
    reactionFace,
    collapsed,
    shortened,
  };
})();
