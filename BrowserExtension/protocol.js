// SPDX-License-Identifier: MIT
// The requests this extension sends to the application, and the names it shares with it.
// Everything here is a pure function, so it runs unchanged under Node for tests.

import { sendViaHostClient } from "./hostClient.js";

/** The native messaging host the application registers with the browser. */
export const HOST_NAME = "com.memorysynchub.universal_like_button";
export const PROTOCOL_VERSION = 2;

export const RETRY_MENU_ID = "retry-connection";

/**
 * What a native browser right-click menu can save. Everything sits under one top-level
 * menu, serving as the zero-permission fallback alongside the pointer capture bar.
 */
export const SAVE_MENUS = [
  {
    name: "image", kind: "image", context: "image", field: "srcUrl", mediaType: "image", storedAs: "image",
    placement: "direct", title: "Save image", savedTitle: "Image saved",
  },
  {
    name: "video", kind: "video", context: "video", field: "srcUrl", mediaType: "video", storedAs: "file",
    placement: "direct", title: "Save video", savedTitle: "Video saved",
  },
  {
    name: "text", kind: "text", context: "selection", field: "selectionText", placement: "direct",
    title: "Save selected text", savedTitle: "Selected text saved",
  },
  { name: "page", kind: "page", context: "page", field: null, placement: "direct", title: "Save page", savedTitle: "Page saved" },
  { name: "link", kind: "link", context: "link", field: "linkUrl", placement: "submenu", title: "Save link", savedTitle: "Link saved" },
  {
    name: "image-behind-link", kind: "image", context: "link", field: "linkUrl", storedAs: "image",
    placement: "submenu", searchesPage: true,
    title: "Save image behind link", savedTitle: "Image behind link saved",
  },
];

/** Every save kind the extension can send to the host, matching Swift `BrowserRequest.Kind`. */
export const SAVE_KINDS = ["image", "link", "page", "post", "text", "video"];

export const ROOT_MENU_ID = "save-with-reaction";
const ROOT_MENU_TITLE = "Save with reaction";

/** The save menu with the given name, or undefined. */
export function saveMenu(name) {
  return SAVE_MENUS.find((menu) => menu.name === name);
}
/** The alarm that looks for the application again while it is not connected. */
export const RETRY_ALARM_NAME = "retry-connection";
export const RETRY_PERIOD_IN_MINUTES = 0.5;
/** The message the popup sends the service worker when it has reached the application. */
export const CONNECTED_MESSAGE_TYPE = "application-connected";

const SAVE_MENU_PREFIX = "save";

export const NOT_CONNECTED_MESSAGE =
  "The Universal Like Button application is not connected. Open its settings and click Register in the Browser pane.";

/** The identifier of a nested save menu. */
export function parentMenuId(menuName) {
  return `${SAVE_MENU_PREFIX}:${menuName}`;
}

/** The identifier of the heading over a direct save menu's reactions. */
export function headingMenuId(menuName) {
  return `heading:${menuName}`;
}

/** The contexts in which any save menu is shown. */
function saveMenuContexts() {
  return [...new Set(SAVE_MENUS.map((menu) => menu.context))];
}

export function menuItemId(menuName, reactionId) {
  return `${SAVE_MENU_PREFIX}:${menuName}:${reactionId}`;
}

/** The save menu and reaction a context menu item stands for, or null for any other item. */
export function menuItemTarget(id) {
  if (typeof id !== "string") return null;
  const [prefix, menuName, ...rest] = id.split(":");
  const reactionId = rest.join(":");
  if (prefix !== SAVE_MENU_PREFIX || !reactionId || !saveMenu(menuName)) return null;
  return { menuName, reactionId };
}

/** Context menu label for a reaction, using `menuTitle` when provided by the host. */
export function menuTitle(reaction) {
  if (typeof reaction.menuTitle === "string" && reaction.menuTitle) return reaction.menuTitle;
  return `${reaction.symbol} ${reaction.title}`;
}

/**
 * Renders a reaction's visual face: an `<img>` for `data:image/` artwork/SVG icons,
 * or a `<span>` carrying its emoji symbol.
 */
export function reactionFace(reaction, doc = globalThis.document) {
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

/** Messages sent between `captureBar.js` and the service worker. */
export const CAPTURE_BAR_REACTIONS_MESSAGE_TYPE = "capture-bar-reactions";
export const CAPTURE_BAR_SAVE_MESSAGE_TYPE = "capture-bar-save";
export const CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE = "capture-bar-hide-host";
export const CAPTURE_BAR_OPEN_KEYBOARD_MESSAGE_TYPE = "capture-bar-open-keyboard";
export const OPEN_CAPTURE_BAR_COMMAND = "open-capture-bar";
export const CAPTURE_BAR_INJECTION_FILES = ["siteScriptCommon.js", "captureDetectors.js", "captureBar.js"];

/**
 * Every context menu item to create for the given reactions, parents before their
 * children and in the order shown: the top-level menu, then each save menu's heading
 * or nested menu followed by one item per reaction.
 */
export function menuDefinitions(reactions) {
  const reactionItems = (menu, parentId) =>
    reactions.map((reaction) => ({
      id: menuItemId(menu.name, reaction.id),
      parentId,
      title: menuTitle(reaction),
      contexts: [menu.context],
    }));
  return [
    { id: ROOT_MENU_ID, title: ROOT_MENU_TITLE, contexts: saveMenuContexts() },
    ...SAVE_MENUS.flatMap((menu) =>
      menu.placement === "direct"
        ? [
            { id: headingMenuId(menu.name), parentId: ROOT_MENU_ID, title: menu.title, enabled: false, contexts: [menu.context] },
            ...reactionItems(menu, ROOT_MENU_ID),
          ]
        : [
            { id: parentMenuId(menu.name), parentId: ROOT_MENU_ID, title: menu.title, contexts: [menu.context] },
            ...reactionItems(menu, parentMenuId(menu.name)),
          ],
    ),
  ];
}

/** The single item shown, wherever any save menu would be, while the application is not connected. */
export function retryMenuDefinition() {
  return {
    id: RETRY_MENU_ID,
    title: "Universal Like Button is not connected. Click to retry.",
    contexts: saveMenuContexts(),
  };
}

export function isWebAddress(string) {
  return typeof string === "string" && /^https?:\/\/[^/]/i.test(string);
}

export function isInlineImageAddress(string) {
  return typeof string === "string" && /^data:image\/[a-z0-9.+-]+;base64,[A-Za-z0-9+/=\s]+$/i.test(string);
}

export function listReactionsRequest(knownRevision = undefined) {
  if (typeof knownRevision === "string" && knownRevision.length > 0) {
    return { version: PROTOCOL_VERSION, action: "list-reactions", knownRevision };
  }
  return { version: PROTOCOL_VERSION, action: "list-reactions" };
}

/**
 * The sites the pointer capture bar is dynamically registered on once optional host
 * access is granted: every http/https page outside the six statically bundled sites.
 */
export const ALL_SITES = ["http://*/*", "https://*/*"];

/** Unified `CaptureBarConfiguration` key mirrored in `storage.local` from host replies. */
export const CAPTURE_BAR_SETTING_KEY = "captureBarConfiguration";
export const CAPTURE_BAR_SCRIPT_IDENTIFIER = "capture-bar";
export const CAPTURE_BAR_MAXIMUM_CANDIDATES = 4;
export const CAPTURE_BAR_MAXIMUM_HOST_RULES = 500;

export const CAPTURE_BAR_SITE_SCOPES = ["all-sites", "integrated-sites-only", "disabled"];
export const CAPTURE_BAR_AVAILABILITIES = ["everywhere", "content-only", "media-and-selections", "custom"];
export const CAPTURE_BAR_TARGET_FAMILIES = ["media", "selection", "posts-and-cards", "links", "blocks", "page"];
export const CAPTURE_BAR_MODIFIER_BEHAVIORS = ["suppress-with-option", "require-option", "always"];
export const CAPTURE_BAR_HOST_POLICIES = ["excluded", "included"];

export const CAPTURE_BAR_AVAILABILITY_PRESETS = {
  everywhere: ["media", "selection", "posts-and-cards", "links", "blocks", "page"],
  "content-only": ["media", "selection", "posts-and-cards", "links", "blocks"],
  "media-and-selections": ["media", "selection", "links"],
};

export const CAPTURE_BAR_DEFAULT_EXCLUDED_HOSTS = [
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

export const CAPTURE_BAR_DEFAULTS = {
  siteScope: "all-sites",
  availability: "everywhere",
  enabledTargets: [...CAPTURE_BAR_AVAILABILITY_PRESETS.everywhere],
  orientation: "horizontal",
  modifierBehavior: "suppress-with-option",
  hostRules: {},
};

/** Normalizes a hostname for rule lookup and storage, matching Swift `CaptureBarConfiguration.normalizeHost`. */
export function normalizeHost(raw) {
  if (typeof raw !== "string") return null;
  const host = raw.trim().toLowerCase().replace(/\.+$/, "");
  if (!host || host.length > 253 || host.startsWith(".") || host.includes("..")) return null;
  return /^[a-z0-9.-]+$/.test(host) ? host : null;
}

export function canonicalCaptureTargets(targets) {
  if (!Array.isArray(targets)) return [...CAPTURE_BAR_DEFAULTS.enabledTargets];
  const set = new Set(targets.filter((target) => CAPTURE_BAR_TARGET_FAMILIES.includes(target)));
  return CAPTURE_BAR_TARGET_FAMILIES.filter((target) => set.has(target));
}

export function availabilityForTargets(targets) {
  const canonical = canonicalCaptureTargets(targets);
  for (const [preset, presetTargets] of Object.entries(CAPTURE_BAR_AVAILABILITY_PRESETS)) {
    if (canonical.length === presetTargets.length && canonical.every((value, index) => value === presetTargets[index])) {
      return preset;
    }
  }
  return "custom";
}

export function normalizeCaptureBarConfiguration(raw) {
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

export function isHostAllowedByCaptureBar(config, rawHost) {
  const normalizedConfig = normalizeCaptureBarConfiguration(config);
  if (normalizedConfig.siteScope === "disabled") return false;
  const host = normalizeHost(rawHost);
  if (!host) return false;
  if (Object.hasOwn(normalizedConfig.hostRules, host)) {
    return normalizedConfig.hostRules[host] === "included";
  }
  return !DEFAULT_EXCLUDED_HOST_SET.has(host);
}

/** Whether `rawHost` is in the built-in default exclusion list. */
export function isDefaultExcludedHost(rawHost) {
  const host = normalizeHost(rawHost);
  return host !== null && DEFAULT_EXCLUDED_HOST_SET.has(host);
}

/** Static match patterns for every site bundled in `manifest.json`. */
export function bundledSiteMatches(manifest) {
  return [...new Set((manifest?.content_scripts ?? []).flatMap((script) => script.matches ?? []))];
}

/** Dynamic content-script registration for the pointer capture bar across non-bundled sites. */
export function captureBarScript(manifest) {
  return {
    id: CAPTURE_BAR_SCRIPT_IDENTIFIER,
    matches: ALL_SITES,
    excludeMatches: bundledSiteMatches(manifest),
    js: [...CAPTURE_BAR_INJECTION_FILES],
    runAt: "document_idle",
  };
}

/** Request to update one or more fields of the unified pointer capture bar configuration. */
export function setCaptureBarConfigurationRequest(captureBar) {
  return { version: PROTOCOL_VERSION, action: "set-capture-bar-configuration", captureBar };
}

/** Maps each capture-bar candidate kind to its outcome-menu key. */
export const CAPTURE_BAR_MENUS = {
  image: "image",
  video: "video",
  link: "link",
  text: "text",
  page: "page",
  post: "post",
};

/**
 * Builds a `save` request for a resolved candidate from the pointer capture bar.
 * Returns null when the candidate carries no savable content.
 */
export function saveRequestForCandidate(tab, reactionId, candidate, resolved = null) {
  if (typeof reactionId !== "string" || !reactionId) return null;
  if (!candidate || !Object.hasOwn(CAPTURE_BAR_MENUS, candidate.kind)) return null;

  const base = {
    version: PROTOCOL_VERSION,
    action: "save",
    reaction: reactionId,
    kind: candidate.kind,
    pageURL: tab?.url,
    pageTitle: tab?.title,
  };
  const trimmedTitle = typeof candidate.title === "string" ? candidate.title.trim() : "";
  if (trimmedTitle && (candidate.kind !== "page" || trimmedTitle !== tab?.title?.trim())) {
    base.title = trimmedTitle.slice(0, MAXIMUM_EXTERNAL_TITLE_LENGTH);
  }

  switch (candidate.kind) {
    case "text": {
      if (typeof candidate.text !== "string" || !candidate.text.trim()) return null;
      return { ...base, text: candidate.text.slice(0, MAXIMUM_WORDS_LENGTH) };
    }
    case "page": {
      const address = isWebAddress(candidate.address) ? candidate.address : tab?.url;
      if (!isWebAddress(address)) return null;
      return candidate.address && candidate.address !== tab?.url ? { ...base, url: candidate.address } : base;
    }
    case "link": {
      const address = resolved?.address ?? candidate.address;
      if (!isWebAddress(address)) return null;
      return { ...base, url: address };
    }
    case "image": {
      const address = resolved?.address ?? candidate.address;
      if (!isWebAddress(address) && !isInlineImageAddress(address)) return null;
      return { ...base, url: address };
    }
    case "video": {
      const address = resolved?.address ?? candidate.address;
      if (!isWebAddress(address)) return null;
      return { ...base, url: address };
    }
    case "post": {
      if (!isWebAddress(candidate.address)) return null;
      const request = { ...base, url: candidate.address };
      const rawMedia = Array.isArray(resolved?.media) ? resolved.media : [];
      const copies = rawMedia
        .filter((each) => (each?.kind === "image" || each?.kind === "video") && isWebAddress(each.url))
        .slice(0, MAXIMUM_COPY_COUNT)
        .map(({ kind, url }) => ({ kind, url }));
      if (copies.length > 0) request.media = copies;
      if (typeof candidate.text === "string" && candidate.text.trim()) {
        request.text = candidate.text.slice(0, MAXIMUM_WORDS_LENGTH);
      }
      return request;
    }
    default:
      return null;
  }
}

/**
 * The request for a click on a save menu item. The item decides what is saved: a click
 * on "Save link" over a linked image saves the link, never the image. For a menu that
 * searches the page, `foundAddress` is what the search found. Returns null when there
 * is no content of the kind the menu names.
 */
export function saveRequestFromMenuClick(info, tab, target, foundAddress = null) {
  const menu = saveMenu(target.menuName);
  if (!menu) return null;
  const request = {
    version: PROTOCOL_VERSION,
    action: "save",
    reaction: target.reactionId,
    kind: menu.kind,
    pageURL: info.pageUrl ?? tab?.url,
    pageTitle: tab?.title,
  };
  if (menu.field === null) return request;
  if (!info[menu.field]) return null;
  if (menu.mediaType && info.mediaType !== menu.mediaType) return null;
  const content = menu.searchesPage ? foundAddress : info[menu.field];
  if (typeof content !== "string" || !content) return null;
  return menu.kind === "text" ? { ...request, text: content } : { ...request, url: content };
}

/** The request for reacting to a whole page from the toolbar. */
export function saveRequestForPage(tab, reactionId) {
  return {
    version: PROTOCOL_VERSION,
    action: "save",
    reaction: reactionId,
    kind: "page",
    pageURL: tab?.url,
    pageTitle: tab?.title,
  };
}

/** The request for an image or video saved from the pointer capture bar. */
export function saveRequestForMedia(tab, reactionId, kind, address) {
  return {
    version: PROTOCOL_VERSION,
    action: "save",
    reaction: reactionId,
    kind,
    url: address,
    pageURL: tab?.url,
    pageTitle: tab?.title,
  };
}

/**
 * The external reactions the application records: reactions a person gives with a
 * site's own control, each one gesture on one site.
 */
export const EXTERNAL_REACTIONS = [
  ["x-like", "X", "Likes", "Like"],
  ["x-bookmark", "X", "Bookmarks", "Bookmark"],
  ["youtube-like", "YouTube", "Likes", "Like"],
  ["reddit-upvote", "Reddit", "Upvotes", "Upvote"],
  ["reddit-save", "Reddit", "Saves", "Save"],
  ["github-star", "GitHub", "Stars", "Star"],
  ["bluesky-like", "Bluesky", "Likes", "Like"],
  ["bluesky-save", "Bluesky", "Saves", "Save"],
  ["pinterest-save", "Pinterest", "Saves", "Save"],
].map(([identifier, site, label, one]) => ({
  identifier,
  site,
  siteIdentifier: identifier.split("-")[0],
  label,
  given: `${one} on ${site} recorded`,
  present: `${one} on ${site} already on record`,
  withdrawn: `${one} on ${site} withdrawn from the record`,
}));

/** The external reaction with the given identifier, or undefined. */
export function externalReaction(identifier) {
  return EXTERNAL_REACTIONS.find((each) => each.identifier === identifier);
}

/** The message a page's script sends the service worker when an external reaction was given or taken back. */
export const EXTERNAL_REACTION_MESSAGE_TYPE = "external-reaction";
export const EXTERNAL_REACTIONS_SETTING_KEY = "externalReactions";

export function isRecorded(setting, identifier) {
  return setting?.[identifier] === true;
}

export const RECORDED_CHECK_MESSAGE_TYPE = "external-reactions-recorded-check";

export function recordedSetting(reply) {
  const recorded = reply?.state?.recordedExternalReactions;
  if (!Array.isArray(recorded)) return null;
  return Object.fromEntries(
    EXTERNAL_REACTIONS.map((each) => [each.identifier, recorded.includes(each.identifier)]),
  );
}

export function recordingSwitches(reply) {
  const state = reply?.state;
  if (
    !Array.isArray(state?.recordedExternalReactions) ||
    typeof state.recordsExternalReactions !== "boolean" ||
    !Array.isArray(state.includedExternalReactions)
  ) {
    return null;
  }
  return {
    recording: state.recordsExternalReactions,
    included: Object.fromEntries(
      EXTERNAL_REACTIONS.map((each) => [each.identifier, state.includedExternalReactions.includes(each.identifier)]),
    ),
  };
}

export function setRecordedRequest(identifier, recorded) {
  return { version: PROTOCOL_VERSION, action: "set-external-reaction-recorded", externalReaction: identifier, recorded };
}

export function setRecordingRequest(recorded) {
  return { version: PROTOCOL_VERSION, action: "set-recording", recorded };
}

export const POSTS_SEEN_SETTING_KEY = "countsPostsSeen";

export function isCounting(stored) {
  return stored === true;
}

export function setCountingSeenRequest(counting) {
  return { version: PROTOCOL_VERSION, action: "set-counting-seen", counting };
}

export function countSeenBatchRequest(entries) {
  return {
    version: PROTOCOL_VERSION,
    action: "count-seen",
    counts: entries.map(({ day, site, seen, given = {} }) => ({
      day,
      site,
      seen,
      given: Object.fromEntries(Object.entries(given).filter(([, change]) => change !== 0)),
    })),
  };
}

export const POSTS_SEEN_MESSAGE_TYPE = "posts-seen";
export const REACTION_COUNTED_MESSAGE_TYPE = "reaction-counted";
export const MAXIMUM_SEEN_ADDRESSES = 200;

export const COUNT_SEND_ALARM_NAME = "count-send";
export const COUNT_SEND_DELAY_IN_MINUTES = 0.5;

export const CLIPBOARD_ORIGIN_SETTING_KEY = "notesClipboardOrigin";

export function isNotingClipboardOrigin(stored) {
  return stored === true;
}

export const PAGE_COPY_MESSAGE_TYPE = "page-copy";

export function noteCopyRequest(tab, message) {
  if (!isWebAddress(tab?.url) || !Number.isFinite(message?.time) || message.time <= 0) return null;
  return { version: PROTOCOL_VERSION, action: "note-copy", pageURL: tab.url, pageTitle: tab.title, time: message.time };
}

export function setNotingClipboardOriginRequest(noting) {
  return { version: PROTOCOL_VERSION, action: "set-noting-clipboard-origin", noting };
}

export const PAGE_COPY_SCRIPT_IDENTIFIER = "page-copy";

/**
 * Content-script registration for clipboard-origin attribution: runs on all sites only
 * when optional host access is granted and capture bar scope allows all sites; otherwise
 * runs only on the manifest's six watched sites.
 */
export function pageCopyScript(readsEverySite, manifest) {
  const sites = bundledSiteMatches(manifest);
  return {
    id: PAGE_COPY_SCRIPT_IDENTIFIER,
    matches: readsEverySite ? ALL_SITES : sites,
    js: ["siteScriptCommon.js", "pageCopy.js"],
    runAt: "document_start",
  };
}

/** Stores host-managed settings carried on `reply.state` when they differ from the cached mirror. */
async function keepRecordedSetting(api, reply) {
  if (!api.storage?.local) return;
  const state = reply?.state;
  const setting = recordedSetting(reply);
  const hasClipboard = typeof state?.notesClipboardOrigin === "boolean";
  const hasCounting = typeof state?.countsPostsSeen === "boolean";
  const hasCaptureBar = state?.captureBar && typeof state.captureBar === "object";
  if (!hasClipboard && !hasCounting && !setting && !hasCaptureBar) return;
  try {
    const keys = [];
    if (hasClipboard) keys.push(CLIPBOARD_ORIGIN_SETTING_KEY);
    if (hasCounting) keys.push(POSTS_SEEN_SETTING_KEY);
    if (setting) keys.push(EXTERNAL_REACTIONS_SETTING_KEY);
    if (hasCaptureBar) keys.push(CAPTURE_BAR_SETTING_KEY);
    const stored = await api.storage.local.get(keys);
    const updates = {};
    if (hasClipboard && stored[CLIPBOARD_ORIGIN_SETTING_KEY] !== state.notesClipboardOrigin) {
      updates[CLIPBOARD_ORIGIN_SETTING_KEY] = state.notesClipboardOrigin;
    }
    if (hasCounting && stored[POSTS_SEEN_SETTING_KEY] !== state.countsPostsSeen) {
      updates[POSTS_SEEN_SETTING_KEY] = state.countsPostsSeen;
    }
    if (setting) {
      const storedSetting = stored[EXTERNAL_REACTIONS_SETTING_KEY];
      if (!EXTERNAL_REACTIONS.every((each) => storedSetting?.[each.identifier] === setting[each.identifier])) {
        updates[EXTERNAL_REACTIONS_SETTING_KEY] = setting;
      }
    }
    if (hasCaptureBar) {
      const normalized = normalizeCaptureBarConfiguration(state.captureBar);
      const previous = stored[CAPTURE_BAR_SETTING_KEY];
      if (!previous || JSON.stringify(normalizeCaptureBarConfiguration(previous)) !== JSON.stringify(normalized)) {
        updates[CAPTURE_BAR_SETTING_KEY] = normalized;
      }
    }
    if (Object.keys(updates).length > 0) {
      await api.storage.local.set(updates);
    }
  } catch (error) {
    console.warn("Host settings could not be stored:", error);
  }
}

export const MAXIMUM_EXTERNAL_TITLE_LENGTH = 300;
export const MAXIMUM_COPY_COUNT = 4;
export const MAXIMUM_WORDS_LENGTH = 100_000;

export function externalReactionRequest(tab, message, media = []) {
  if (!externalReaction(message?.externalReaction) || !isWebAddress(message.address)) return null;
  const request = {
    version: PROTOCOL_VERSION,
    action: message.given ? "record-external-reaction" : "withdraw-external-reaction",
    externalReaction: message.externalReaction,
    url: message.address,
    pageURL: tab?.url,
    pageTitle: tab?.title,
  };
  if (typeof message.title === "string" && message.title) {
    request.title = message.title.slice(0, MAXIMUM_EXTERNAL_TITLE_LENGTH);
  }
  if (!message.given) return request;
  const copies = (Array.isArray(media) ? media : [])
    .filter((each) => (each?.kind === "image" || each?.kind === "video") && isWebAddress(each.url))
    .slice(0, MAXIMUM_COPY_COUNT)
    .map(({ kind, url }) => ({ kind, url }));
  if (copies.length > 0) request.media = copies;
  if (typeof message.words === "string" && message.words.trim()) {
    request.text = message.words.slice(0, MAXIMUM_WORDS_LENGTH);
  }
  return request;
}

export function externalReactionOutcomeTitle(reply, message) {
  if (!reply.ok) return reply.error ?? "Not recorded";
  const reaction = externalReaction(message?.externalReaction);
  if (!message?.given) return reaction?.withdrawn ?? "Withdrawn";
  return (reply.saved ? reaction?.given : reaction?.present) ?? "Recorded";
}

export async function sendToHost(api, request) {
  try {
    const reply = await sendViaHostClient(api, HOST_NAME, request);
    if (reply && typeof reply.ok === "boolean") {
      await keepRecordedSetting(api, reply);
      return reply;
    }
    return { ok: false, error: "The application sent no usable reply." };
  } catch (error) {
    return { ok: false, notConnected: true, error: NOT_CONNECTED_MESSAGE, detail: String(error?.message ?? error) };
  }
}

export const NOTHING_TO_SAVE_REPLY = {
  ok: false,
  error: "The page did not give the browser that content, so nothing was saved.",
};

export const NO_IMAGE_BEHIND_LINK_REPLY = {
  ok: false,
  error: "No image was found behind that link, so nothing was saved.",
};

export function pageNotReadableReply(error) {
  return {
    ok: false,
    error: "The browser did not allow this page to be searched, so nothing was saved.",
    detail: String(error?.message ?? error),
  };
}

/** The toolbar button's title after a save from a menu or pointer capture bar. */
export function outcomeTitle(reply, menuName) {
  if (!reply.ok) return reply.error ?? "Not saved";
  if (menuName === "post") return "Post saved";
  const menu = saveMenu(menuName);
  if (menu?.storedAs && reply.saved !== menu.storedAs) {
    return `Saved as a link: the ${menu.kind} itself could not be fetched`;
  }
  return menu?.savedTitle ?? "Saved";
}
