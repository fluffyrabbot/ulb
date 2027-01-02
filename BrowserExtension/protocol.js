// SPDX-License-Identifier: MIT
// The requests this extension sends to the application, and the names it shares with it.
// Everything here is a pure function, so it runs unchanged under Node for tests.

import "./siteScriptCommon.js";
import { HostTimeoutError, UNUSABLE_HOST_REPLY, isHostAction, sendViaHostClient } from "./hostClient.js";
import { REQUEST_DEFINITION } from "./requestDefinition.js";

/** The native messaging host the application registers with the browser. */
export const HOST_NAME = "com.memorysynchub.universal_like_button";
export const PROTOCOL_VERSION = REQUEST_DEFINITION.version;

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

/** Every kind of thing a save may be of, as the application defines them. */
export const SAVE_KINDS = [...REQUEST_DEFINITION.kinds];

/**
 * Whether a request is one the application defines: of its version, for an action it
 * defines, and carrying no field that action does not. A field left undefined is not sent.
 */
export function isDefinedRequest(request) {
  if (request === null || typeof request !== "object" || Array.isArray(request)) return false;
  if (request.version !== PROTOCOL_VERSION || !isHostAction(request.action)) return false;
  const fields = [...REQUEST_DEFINITION.envelope, ...REQUEST_DEFINITION.actions[request.action].fields];
  return Object.entries(request).every(([key, value]) => value === undefined || fields.includes(key));
}

/**
 * The actions a reply says the application performs now, as a set; null when the reply
 * does not say. The extension offers what an action does only while it is named.
 */
export function hostActions(reply) {
  const actions = reply?.state?.actions;
  if (!Array.isArray(actions) || actions.length > 64 || !actions.every((action) => typeof action === "string")) return null;
  return new Set(actions);
}

export const ROOT_MENU_ID = "save-with-reaction";

/** The save menu with the given name, or undefined. */
export function saveMenu(name) {
  return SAVE_MENUS.find((menu) => menu.name === name);
}
/** The alarm that looks for the application again while it is not connected. */
export const RETRY_ALARM_NAME = "retry-connection";
export const RETRY_PERIOD_IN_MINUTES = 0.5;
/** The message the popup sends the service worker when it has reached the application. */

const SAVE_MENU_PREFIX = "save";

export const HOST_TIMEOUT_MESSAGE =
  "The Universal Like Button application did not answer in time. What was asked may not have been done.";

export const NOT_CONNECTED_MESSAGE =
  "The Universal Like Button application is not connected. Open its settings and click Register in the Browser pane.";

export const SAFARI_NOT_CONNECTED_MESSAGE =
  "The Universal Like Button application is not connected. Confirm Universal Like Button is open and the Safari extension is enabled in Safari → Settings → Extensions.";

export function notConnectedMessage(api = globalThis.browser ?? globalThis.chrome, locale = undefined) {
  const isSafari = api?.runtime?.getURL?.("/")?.startsWith("safari-web-extension:");
  return t(isSafari ? "host.notConnectedSafari" : "host.notConnected", undefined, locale);
}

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
export const reactionFace = globalThis.universalLikeButtonCommon.reactionFace;

/** The browser command that opens the pointer capture bar from the keyboard. */
export const OPEN_CAPTURE_BAR_COMMAND = "open-capture-bar";
export const CAPTURE_BAR_SCRIPTS = Object.freeze([
  "siteScriptCommon.js", "captureDOM.js", "captureText.js", "captureProduct.js", "captureReading.js",
  "captureDetectors.js", "captureBar.js",
]);
export const BUNDLED_CAPTURE_BAR_SCRIPTS = Object.freeze(
  CAPTURE_BAR_SCRIPTS.filter((file) => file !== "captureProduct.js" && file !== "captureReading.js"),
);

/**
 * Every context menu item to create for the given reactions, parents before their
 * children and in the order shown: the top-level menu, then each save menu's heading
 * or nested menu followed by one item per reaction.
 */
export function menuDefinitions(reactions, locale = undefined) {
  const reactionItems = (menu, parentId) =>
    reactions.map((reaction) => ({
      id: menuItemId(menu.name, reaction.id),
      parentId,
      title: menuTitle(reaction),
      contexts: [menu.context],
    }));
  return [
    { id: ROOT_MENU_ID, title: t("menu.root", undefined, locale), contexts: saveMenuContexts() },
    ...SAVE_MENUS.flatMap((menu) => {
      const title = t(`menu.${menu.name}.title`, undefined, locale);
      return menu.placement === "direct"
        ? [
            { id: headingMenuId(menu.name), parentId: ROOT_MENU_ID, title, enabled: false, contexts: [menu.context] },
            ...reactionItems(menu, ROOT_MENU_ID),
          ]
        : [
            { id: parentMenuId(menu.name), parentId: ROOT_MENU_ID, title, contexts: [menu.context] },
            ...reactionItems(menu, parentMenuId(menu.name)),
          ];
    }),
  ];
}

/** The single item shown, wherever any save menu would be, while the application is not connected. */
export function retryMenuDefinition(locale = undefined) {
  return {
    id: RETRY_MENU_ID,
    title: t("menu.retry", undefined, locale),
    contexts: saveMenuContexts(),
  };
}

export function unavailableMenuDefinition(title) {
  return { id: ROOT_MENU_ID, title, contexts: saveMenuContexts(), enabled: false };
}

export const {
  ALL_SITES_ACCESS_KEY,
  BACKLOG_RESCUE_AVAILABLE_KEY,
  EXTENSION_MESSAGES,
  applyDocumentTranslations,
  resolveExtensionLocale,
  t,
  truncateUnicode,
  CAPTURE_BAR_AVAILABILITIES,
  CAPTURE_BAR_AVAILABILITY_PRESETS,
  CAPTURE_BAR_DEFAULTS,
  CAPTURE_BAR_DEFAULT_EXCLUDED_HOSTS,
  CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE,
  CAPTURE_BAR_HOST_POLICIES,
  CAPTURE_BAR_MAXIMUM_CANDIDATES,
  CAPTURE_BAR_MAXIMUM_HOST_RULES,
  CAPTURE_BAR_MODIFIER_BEHAVIORS,
  CAPTURE_BAR_OPEN_KEYBOARD_MESSAGE_TYPE,
  CAPTURE_BAR_REACTIONS_MESSAGE_TYPE,
  CAPTURE_BAR_SAVE_MESSAGE_TYPE,
  CAPTURE_BAR_SETTING_KEY,
  CAPTURE_BAR_SITE_SCOPES,
  CAPTURE_BAR_TARGET_FAMILIES,
  CLIPBOARD_ORIGIN_SETTING_KEY,
  DEFAULT_DISCORD_SAVE_EMOJI,
  DISCORD_INCLUDE_DMS_SETTING_KEY,
  DISCORD_SAVE_EMOJI_SETTING_KEY,
  EXTERNAL_REACTIONS_SETTING_KEY,
  EXTERNAL_REACTION_MESSAGE_TYPE,
  MAXIMUM_COPY_COUNT,
  MAXIMUM_SEEN_ADDRESSES,
  PAGE_COPY_MESSAGE_TYPE,
  POSTS_SEEN_MESSAGE_TYPE,
  POSTS_SEEN_SETTING_KEY,
  PRODUCT_FIELD_LIMITS,
  REACTION_COUNTED_MESSAGE_TYPE,
  RECORDED_CHECK_MESSAGE_TYPE,
  RESCUE_LIST_KEYS_MESSAGE_TYPE,
  RESCUE_START_MESSAGE_TYPE,
  SITE_CHECK_FINDINGS,
  SITE_CHECK_MESSAGE_TYPE,
  bundledSiteMatches,
  detectBacklogRescueTarget,
  externalSubjectKey,
  isCheckoutOrPaymentURL,
  isDefaultExcludedHost,
  isDiscordDirectMessagePage,
  isHostAllowedByCaptureBar,
  isInlineImageAddress,
  isPassiveSiteAllowed,
  isWebAddress,
  matchesPattern,
  normalizeCaptureBarConfiguration,
  normalizeDiscordSaveEmoji,
  normalizeHost,
  safeDecodeURIComponent,
  subjectIdentity,
  withoutQuery,
} = globalThis.universalLikeButtonCommon;

export function listReactionsRequest(knownRevision = undefined) {
  if (typeof knownRevision === "string" && knownRevision.length > 0) {
    return { version: PROTOCOL_VERSION, action: "list-reactions", knownRevision };
  }
  return { version: PROTOCOL_VERSION, action: "list-reactions" };
}

export function listExternalKeysRequest(externalReactionId, cursor = undefined) {
  if (!externalReaction(externalReactionId)) return null;
  if (typeof cursor === "string" && cursor.length > 0) {
    return { version: PROTOCOL_VERSION, action: "list-external-keys", externalReaction: externalReactionId, cursor };
  }
  return { version: PROTOCOL_VERSION, action: "list-external-keys", externalReaction: externalReactionId };
}

/**
 * The sites the pointer capture bar is dynamically registered on once optional host
 * access is granted: every http/https page outside the seven statically bundled sites.
 */
export const ALL_SITES = ["http://*/*", "https://*/*"];

export const CAPTURE_BAR_SCRIPT_IDENTIFIER = "capture-bar";

/** Dynamic content-script registration for the pointer capture bar across non-bundled sites. */
export function captureBarScript(manifest) {
  return {
    id: CAPTURE_BAR_SCRIPT_IDENTIFIER,
    matches: ALL_SITES,
    excludeMatches: bundledSiteMatches(manifest),
    js: [...CAPTURE_BAR_SCRIPTS],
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
function validReactionId(value) {
  return typeof value === "string" && value.trim().length > 0 && value.length <= 256;
}

function sanitizeMediaList(rawMedia) {
  return (Array.isArray(rawMedia) ? rawMedia : [])
    .filter((each) => (each?.kind === "image" || each?.kind === "video") && isWebAddress(each.url))
    .slice(0, MAXIMUM_COPY_COUNT)
    .map(({ kind, url }) => ({ kind, url }));
}

function sanitizeProduct(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const sanitized = {};
  for (const [key, limit] of PRODUCT_FIELD_LIMITS) {
    if (typeof raw[key] !== "string") continue;
    const cleaned = raw[key].replace(/[\u0000-\u001f\u007f]/g, " ").trim();
    if (!cleaned) continue;
    sanitized[key] = truncateUnicode(key === "currency" ? cleaned.toUpperCase() : cleaned, limit);
  }
  return Object.keys(sanitized).length > 0 ? sanitized : null;
}

export function saveRequestForCandidate(tab, reactionId, candidate, resolved = null) {
  if (!isWebAddress(tab?.url) || isCheckoutOrPaymentURL(tab?.url) || !validReactionId(reactionId)) return null;
  if (!candidate || typeof candidate.kind !== "string" || !Object.hasOwn(CAPTURE_BAR_MENUS, candidate.kind)) return null;
  if (candidate.address && isCheckoutOrPaymentURL(candidate.address)) return null;
  if (resolved?.address && isCheckoutOrPaymentURL(resolved.address)) return null;

  let effectivePageURL = tab?.url;
  if (candidate.pageURL !== undefined) {
    if (!isWebAddress(candidate.pageURL) || isCheckoutOrPaymentURL(candidate.pageURL)) return null;
    if (new URL(candidate.pageURL).origin !== new URL(tab.url).origin) return null;
    effectivePageURL = candidate.pageURL;
  }

  const base = {
    version: PROTOCOL_VERSION,
    action: "save",
    reaction: reactionId,
    kind: candidate.kind,
    pageURL: effectivePageURL,
    pageTitle: typeof tab?.title === "string" ? truncateUnicode(tab.title, MAXIMUM_EXTERNAL_TITLE_LENGTH) : undefined,
  };
  const trimmedTitle = typeof candidate.title === "string" ? candidate.title.trim() : "";
  if (trimmedTitle && (candidate.kind !== "page" || trimmedTitle !== tab?.title?.trim())) {
    base.title = truncateUnicode(trimmedTitle, MAXIMUM_EXTERNAL_TITLE_LENGTH);
  }
  const product = sanitizeProduct(candidate.product);
  if (product) {
    base.product = product;
  }

  switch (candidate.kind) {
    case "text": {
      if (typeof candidate.text !== "string" || !candidate.text.trim()) return null;
      return { ...base, text: truncateUnicode(candidate.text, MAXIMUM_WORDS_LENGTH) };
    }
    case "page": {
      const address = candidate.address ?? tab?.url;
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
      const copies = sanitizeMediaList(resolved?.media);
      if (copies.length > 0) request.media = copies;
      if (typeof candidate.text === "string" && candidate.text.trim()) {
        request.text = truncateUnicode(candidate.text, MAXIMUM_WORDS_LENGTH);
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
  const menu = saveMenu(target?.menuName);
  if (!menu || !validReactionId(target.reactionId) || !isWebAddress(info?.pageUrl ?? tab?.url)) return null;
  const request = {
    version: PROTOCOL_VERSION,
    action: "save",
    reaction: target.reactionId,
    kind: menu.kind,
    pageURL: info.pageUrl ?? tab?.url,
    pageTitle: typeof tab?.title === "string" ? truncateUnicode(tab.title, MAXIMUM_EXTERNAL_TITLE_LENGTH) : undefined,
  };
  if (menu.field === null) return request;
  if (!info[menu.field]) return null;
  if (menu.mediaType && info.mediaType !== menu.mediaType) return null;
  const content = menu.searchesPage ? foundAddress : info[menu.field];
  if (typeof content !== "string" || !content) return null;
  if (menu.kind === "text") return { ...request, text: truncateUnicode(content, MAXIMUM_WORDS_LENGTH) };
  // A browser-reported same-origin stream can only be bookmarked at its page.
  if (menu.kind === "video" && content.startsWith("blob:") && isWebAddress(content.slice(5)) &&
      new URL(content.slice(5)).origin === new URL(request.pageURL).origin) return { ...request, kind: "page" };
  if (!isWebAddress(content) && !(menu.kind === "image" && isInlineImageAddress(content))) return null;
  return { ...request, url: content };
}

/** The request for reacting to a whole page from the toolbar. */
export function saveRequestForPage(tab, reactionId) {
  if (tab?.incognito || !isWebAddress(tab?.url) || !validReactionId(reactionId)) return null;
  return {
    version: PROTOCOL_VERSION,
    action: "save",
    reaction: reactionId,
    kind: "page",
    pageURL: tab?.url,
    pageTitle: typeof tab?.title === "string" ? truncateUnicode(tab.title, MAXIMUM_EXTERNAL_TITLE_LENGTH) : undefined,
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
  ["discord-save", "Discord", "Saves", "Save"],
].map(([identifier, site, label, one]) => ({
  identifier,
  site,
  siteIdentifier: identifier.split("-")[0],
  label,
  one,
  given: `${one} on ${site} recorded`,
  present: `${one} on ${site} already on record`,
  withdrawn: `${one} on ${site} withdrawn from the record`,
}));

export function externalReactionLabel(reaction, locale = undefined) {
  return reaction ? t(`external.label.${reaction.label}`, undefined, locale) : "";
}

/** The external reaction with the given identifier, or undefined. */
export function externalReaction(identifier) {
  return EXTERNAL_REACTIONS.find((each) => each.identifier === identifier);
}

export function isRecorded(setting, identifier) {
  return setting?.[identifier] === true;
}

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

/**
 * The sites a reply says are not found, as a map from each site's identifier to
 * `{ since, postsFound }`; null when the reply does not say, as a reply to anything but
 * `list-reactions` and `note-site-check` does not.
 */
export function sitesNotFound(reply) {
  const list = reply?.state?.sitesNotFound;
  if (!Array.isArray(list)) return null;
  const sites = new Map();
  for (const entry of list.slice(0, EXTERNAL_REACTIONS.length)) {
    if (!EXTERNAL_REACTIONS.some((each) => each.siteIdentifier === entry?.site) ||
        typeof entry.since !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(entry.since) || typeof entry.postsFound !== "boolean") continue;
    sites.set(entry.site, { since: entry.since, postsFound: entry.postsFound });
  }
  return sites;
}

/** What a site's switches say when its checks have not found a control the record can use. */
export function siteNotFoundText({ since, postsFound }, locale = undefined) {
  const resolvedLocale = resolveExtensionLocale(locale);
  const [year, month, day] = since.split("-").map(Number);
  const date = new Date(year, month - 1, day).toLocaleDateString(locale ?? resolvedLocale, { day: "numeric", month: "short" });
  const subject = t(postsFound ? "site.buttons" : "site.posts", undefined, resolvedLocale);
  return t("site.notFound", { subject, date }, resolvedLocale);
}

export const PRESERVATION_TIER_LABELS = Object.freeze({
  "local-media-and-text": "Local Media + Text",
  "local-images-and-text": "Local Images + Text",
  "local-image": "Local Image",
  "link-only": "Link Only",
});

/**
 * The per-site preservation durability tiers reported by the host, as a map from site
 * identifier to tier raw value; null when the reply does not carry them.
 */
export function sitePreservationTiers(reply) {
  const raw = reply?.state?.sitePreservationTiers;
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const tiers = new Map();
  for (const [site, tier] of Object.entries(raw)) {
    if (
      EXTERNAL_REACTIONS.some((each) => each.siteIdentifier === site) &&
      typeof tier === "string" &&
      Object.hasOwn(PRESERVATION_TIER_LABELS, tier)
    ) {
      tiers.set(site, tier);
    }
  }
  return tiers;
}

export function preservationTierLabel(tier, locale = undefined) {
  return typeof tier === "string" && Object.hasOwn(PRESERVATION_TIER_LABELS, tier)
    ? t(`tier.${tier}`, undefined, locale)
    : "";
}

export function setRecordedRequest(identifier, recorded) {
  return { version: PROTOCOL_VERSION, action: "set-external-reaction-recorded", externalReaction: identifier, recorded };
}

export function setRecordingRequest(recorded) {
  return { version: PROTOCOL_VERSION, action: "set-recording", recorded };
}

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

/**
 * Reports what a check of a site's page found, one of `SITE_CHECK_FINDINGS`. The
 * application keeps it under the day it is on; nothing of the page goes with it.
 */
export function noteSiteCheckRequest(site, found) {
  return { version: PROTOCOL_VERSION, action: "note-site-check", site, found };
}

export const COUNT_SEND_ALARM_NAME = "count-send";
export const COUNT_SEND_DELAY_IN_MINUTES = 0.5;

export function isNotingClipboardOrigin(stored) {
  return stored === true;
}

export function noteCopyRequest(tab, message) {
  if (!isWebAddress(tab?.url) || !Number.isSafeInteger(message?.time) || message.time <= 0) return null;
  return {
    version: PROTOCOL_VERSION,
    action: "note-copy",
    pageURL: tab.url,
    pageTitle: typeof tab?.title === "string" ? truncateUnicode(tab.title, MAXIMUM_EXTERNAL_TITLE_LENGTH) : undefined,
    time: message.time,
  };
}

export function setNotingClipboardOriginRequest(noting) {
  return { version: PROTOCOL_VERSION, action: "set-noting-clipboard-origin", noting };
}

export const PAGE_COPY_SCRIPT_IDENTIFIER = "page-copy";

/**
 * Content-script registration for clipboard-origin attribution: runs on all sites only
 * when optional host access is granted and capture bar scope allows all sites; otherwise
 * runs only on the manifest's seven watched sites.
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

export const HOST_SETTINGS_MESSAGE_TYPE = "host-settings";
/** The actions the popup may ask of the application through the service worker. */
const SETTINGS_ACTIONS = [
  "list-reactions",
  "set-capture-bar-configuration",
  "set-counting-seen",
  "set-external-reaction-recorded",
  "set-noting-clipboard-origin",
  "set-recording",
];

export function isHostSettingsRequest(request) {
  return SETTINGS_ACTIONS.includes(request?.action) && isDefinedRequest(request) && !Object.hasOwn(request, "requestId");
}

export async function requestHostSettings(api, request) {
  try {
    return (await api.runtime.sendMessage({ type: HOST_SETTINGS_MESSAGE_TYPE, request })) ??
      { ok: false, error: t("host.noAnswer") };
  } catch {
    return { ok: false, error: t("host.unreachable") };
  }
}

export const MAXIMUM_EXTERNAL_TITLE_LENGTH = 300;
export const MAXIMUM_WORDS_LENGTH = 100_000;

const messageFields = {
  [HOST_SETTINGS_MESSAGE_TYPE]: ["request"],
  [EXTERNAL_REACTION_MESSAGE_TYPE]: ["externalReaction", "given", "address", "title", "words", "media", "postedAt", "silent"],
  [RESCUE_LIST_KEYS_MESSAGE_TYPE]: ["externalReaction", "cursor"],
  [PAGE_COPY_MESSAGE_TYPE]: ["time"],
  [POSTS_SEEN_MESSAGE_TYPE]: ["site", "addresses"],
  [REACTION_COUNTED_MESSAGE_TYPE]: ["externalReaction", "given", "address"],
  [SITE_CHECK_MESSAGE_TYPE]: ["site", "found", "version"],
  [RECORDED_CHECK_MESSAGE_TYPE]: [],
  [CAPTURE_BAR_REACTIONS_MESSAGE_TYPE]: ["version"],
  [CAPTURE_BAR_SAVE_MESSAGE_TYPE]: ["candidate", "reaction", "version"],
  [CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE]: ["host", "version"],
};

// A check made by a page's script of another version is of that version's reading of
// the site, not this one's, so it is not passed on.
const VERSIONED_MESSAGE_TYPES = [
  CAPTURE_BAR_REACTIONS_MESSAGE_TYPE, CAPTURE_BAR_SAVE_MESSAGE_TYPE, CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE, SITE_CHECK_MESSAGE_TYPE,
];

/** The answer to a page whose scripts were loaded with another version of the extension. */
export const ANOTHER_VERSION_REPLY = {
  ok: false,
  error: "This page was opened with another version of the extension. Reload the page.",
};

/**
 * Whether a message from a page's script comes from another version of the extension:
 * a type this version does not know, or a capture bar message or site check that names
 * another version.
 * Only messages from this extension's own scripts reach this check.
 */
export function isFromAnotherVersion(message, runtime) {
  if (message === null || typeof message !== "object" || typeof message.type !== "string") return false;
  if (!Object.hasOwn(messageFields, message.type)) return true;
  return VERSIONED_MESSAGE_TYPES.includes(message.type) && message.version !== runtime.getManifest().version;
}

const candidateFields = ["id", "kind", "family", "source", "site", "label", "detail", "title", "text", "address", "pageURL", "media", "videoDescriptor", "product"];
const onlyFields = (value, fields) => value !== null && typeof value === "object" && !Array.isArray(value) &&
  Object.keys(value).every(key => fields.includes(key));
const optionalText = (value, limit) => value === undefined || (typeof value === "string" && value.length <= limit);

function validMediaDescriptor(media) {
  if (!onlyFields(media, ["kind", "address", "source", "poster", "post"])) return false;
  if (media.kind === "image" || media.address !== undefined) {
    return ["image", "video"].includes(media.kind) && isWebAddress(media.address);
  }
  return media.kind === "video" && (!media.poster || isWebAddress(media.poster)) &&
    (!media.source || isWebAddress(media.source)) && (media.post == null || (typeof media.post === "string" && /^\d{1,25}$/.test(media.post)));
}

function validMediaList(media) {
  return media === undefined || (Array.isArray(media) && media.length <= MAXIMUM_COPY_COUNT && media.every(validMediaDescriptor));
}

const productFields = PRODUCT_FIELD_LIMITS.map(([key]) => key);

function validProductSnapshot(product) {
  if (product === undefined) return true;
  if (!onlyFields(product, productFields)) return false;
  return PRODUCT_FIELD_LIMITS.every(([key, limit]) => optionalText(product[key], limit));
}

function siteAddressMatcher(runtime, site) {
  const script = runtime.getManifest().content_scripts.find(entry => entry.js?.includes(`${site}Reactions.js`));
  const hosts = script?.matches.map(pattern => pattern.slice("https://".length, -"/*".length)) ?? [];
  return address => {
    if (!isWebAddress(address)) return false;
    const url = new URL(address);
    return url.protocol === "https:" && hosts.some(host =>
      host.startsWith("*.") ? url.hostname.endsWith(host.slice(1)) : url.hostname === host);
  };
}

export function validInternalMessage(message, sender, runtime) {
  if (!runtime?.id || sender?.id !== runtime.id || !Object.hasOwn(message ?? {}, "type") || typeof message?.type !== "string" ||
      !Object.hasOwn(messageFields, message.type) || !onlyFields(message, ["type", ...messageFields[message.type]])) return false;
  if (message.type === HOST_SETTINGS_MESSAGE_TYPE) {
    if (sender.tab && sender.frameId > 0) return false;
    if (sender.url === runtime.getURL("welcome.html")) {
      return message.request?.version === PROTOCOL_VERSION && message.request.action === "set-capture-bar-configuration" &&
        onlyFields(message.request, ["version", "action", "captureBar"]) &&
        onlyFields(message.request.captureBar, ["siteScope"]) && message.request.captureBar.siteScope === "all-sites";
    }
    if (sender.url !== runtime.getURL("popup.html")) return false;
    return isHostSettingsRequest(message.request);
  }
  if (VERSIONED_MESSAGE_TYPES.includes(message.type) && (typeof message.version !== "string" || message.version.length > 32)) return false;
  const tab = sender.tab;
  if (!tab || tab.incognito || sender.frameId > 0) return false;
  if (message.type === RECORDED_CHECK_MESSAGE_TYPE) {
    return tab.url === undefined || isWebAddress(tab.url);
  }
  if (!isWebAddress(tab.url)) return false;
  switch (message.type) {
    case EXTERNAL_REACTION_MESSAGE_TYPE:
    case REACTION_COUNTED_MESSAGE_TYPE: {
      const reaction = externalReaction(message.externalReaction);
      if (!reaction || typeof message.given !== "boolean") return false;
      const validPostedAt = message.postedAt === undefined
        || (typeof message.postedAt === "number" && Number.isFinite(message.postedAt) && message.postedAt > 0);
      const validSilent = message.silent === undefined || typeof message.silent === "boolean";
      const matches = siteAddressMatcher(runtime, reaction.siteIdentifier);
      return matches(tab.url) && matches(message.address) && validPostedAt && validSilent &&
        optionalText(message.title, MAXIMUM_EXTERNAL_TITLE_LENGTH) && optionalText(message.words, MAXIMUM_WORDS_LENGTH) && validMediaList(message.media);
    }
    case RESCUE_LIST_KEYS_MESSAGE_TYPE: {
      const reaction = externalReaction(message.externalReaction);
      if (!reaction || !optionalText(message.cursor, 512)) return false;
      const matches = siteAddressMatcher(runtime, reaction.siteIdentifier);
      return matches(tab.url);
    }
    case PAGE_COPY_MESSAGE_TYPE:
      return Number.isSafeInteger(message.time) && message.time > 0;
    case SITE_CHECK_MESSAGE_TYPE: {
      if (!EXTERNAL_REACTIONS.some((each) => each.siteIdentifier === message.site) || !SITE_CHECK_FINDINGS.includes(message.found)) {
        return false;
      }
      return siteAddressMatcher(runtime, message.site)(tab.url);
    }
    case POSTS_SEEN_MESSAGE_TYPE: {
      if (!EXTERNAL_REACTIONS.some(each => each.siteIdentifier === message.site)) return false;
      const matches = siteAddressMatcher(runtime, message.site);
      return matches(tab.url) && Array.isArray(message.addresses) &&
        message.addresses.length <= MAXIMUM_SEEN_ADDRESSES && message.addresses.every(matches);
    }
    case CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE:
      return Boolean(normalizeHost(message.host)) && normalizeHost(message.host) === normalizeHost(new URL(tab.url).hostname);
    case CAPTURE_BAR_SAVE_MESSAGE_TYPE: {
      if (isCheckoutOrPaymentURL(tab.url)) return false;
      const candidate = message.candidate;
      if (candidate?.address && isCheckoutOrPaymentURL(candidate.address)) return false;
      if (!validReactionId(message.reaction) || !onlyFields(candidate, candidateFields) || !SAVE_KINDS.includes(candidate.kind) ||
          !optionalText(candidate.id, 256) || !optionalText(candidate.family, 32) || !optionalText(candidate.site, 32) ||
          !optionalText(candidate.label, 80) || !optionalText(candidate.detail, 80) || !optionalText(candidate.source, 32) ||
          !optionalText(candidate.title, MAXIMUM_EXTERNAL_TITLE_LENGTH) || !optionalText(candidate.text, MAXIMUM_WORDS_LENGTH) ||
          !optionalText(candidate.pageURL, 8_192) ||
          !validMediaList(candidate.media) || !validProductSnapshot(candidate.product)) return false;
      if (candidate.videoDescriptor !== undefined) {
        const url = new URL(tab.url);
        return candidate.kind === "video" && url.protocol === "https:" && /^(mobile\.)?(x|twitter)\.com$/.test(url.hostname) &&
          validMediaDescriptor(candidate.videoDescriptor) && candidate.videoDescriptor.kind === "video";
      }
      return saveRequestForCandidate(tab, message.reaction, candidate) !== null;
    }
    case CAPTURE_BAR_REACTIONS_MESSAGE_TYPE:
      return !isCheckoutOrPaymentURL(tab.url);
    default:
      return true;
  }
}

/** Canonical subject for ordering transitions, including equivalent site permalink forms. */
export function externalReactionSubjectURL(message) {
  const url = new URL(message.address);
  const parts = url.pathname.split("/").filter(Boolean).map(safeDecodeURIComponent);
  switch (externalReaction(message.externalReaction)?.siteIdentifier) {
    case "x": {
      const statusIndex = parts[0] === "i" && parts[1] === "web" ? 2 : 1;
      const identifier = parts[statusIndex + 1];
      if (/^[a-z0-9_]{1,15}$/i.test(parts[0] ?? "") && parts[statusIndex] === "status" && /^\d{1,20}$/.test(identifier ?? "")) {
        return `https://x.com/i/status/${identifier}`;
      }
      break;
    }
    case "youtube": {
      const identifier = parts[0] === "watch" ? url.searchParams.get("v") :
        ["shorts", "live", "embed"].includes(parts[0]) ? parts[1] : null;
      if (identifier) return `https://www.youtube.com/watch?v=${encodeURIComponent(identifier)}`;
      break;
    }
    case "reddit": {
      const index = ["r", "user", "u"].includes(parts[0]) ? 2 : 0;
      if (parts[index] === "comments" && parts[index + 1]) {
        return `https://www.reddit.com/comments/${encodeURIComponent(parts[index + 1].toLowerCase())}/`;
      }
      break;
    }
    case "github":
      if (parts.length >= 2) {
        return `https://github.com/${encodeURIComponent(parts[0].toLowerCase())}/${encodeURIComponent(parts[1].replace(/\.git$/, "").toLowerCase())}`;
      }
      break;
    case "bluesky":
      if (parts[0] === "profile" && parts[2] === "post" && parts[3]) {
        // Match Swift `Site.subjectIdentity(of:)`: identify Bluesky posts by record key alone
        // so handle and DID variants share one ordering/pending-replay subject.
        return `https://bsky.app/profile/_/post/${encodeURIComponent(parts[3])}`;
      }
      break;
    case "pinterest":
      if (parts[0] === "pin" && parts[1]) {
        return `https://www.pinterest.com/pin/${encodeURIComponent(parts[1].split("--").at(-1))}/`;
      }
      break;
    case "discord":
      if (parts[0] === "channels" && /^(?:@me|\d{17,20})$/.test(parts[1] ?? "") &&
          parts.length === 4 && parts.slice(2).every((part) => /^\d{17,20}$/.test(part))) {
        return `https://discord.com/channels/${parts[1]}/${parts[2]}/${parts[3]}`;
      }
      break;
  }
  url.search = "";
  url.hash = "";
  url.pathname = url.pathname.replace(/\/+$/, "");
  return url.href;
}

export function externalReactionRequest(tab, message, media = []) {
  if (!isWebAddress(tab?.url) || typeof message?.given !== "boolean" || !externalReaction(message.externalReaction) || !isWebAddress(message.address)) return null;
  const request = {
    version: PROTOCOL_VERSION,
    action: message.given ? "record-external-reaction" : "withdraw-external-reaction",
    externalReaction: message.externalReaction,
    url: message.address,
    pageURL: tab?.url,
    pageTitle: typeof tab?.title === "string" ? truncateUnicode(tab.title, MAXIMUM_EXTERNAL_TITLE_LENGTH) : undefined,
  };
  if (typeof message.title === "string" && message.title) {
    request.title = truncateUnicode(message.title, MAXIMUM_EXTERNAL_TITLE_LENGTH);
  }
  if (!message.given) return request;
  const copies = sanitizeMediaList(media);
  if (copies.length > 0) request.media = copies;
  if (typeof message.words === "string" && message.words.trim()) {
    request.text = truncateUnicode(message.words, MAXIMUM_WORDS_LENGTH);
  }
  if (typeof message.postedAt === "number" && Number.isFinite(message.postedAt) && message.postedAt > 0) {
    request.postedAt = message.postedAt;
  }
  if (message.silent === true) {
    request.silent = true;
  }
  return request;
}

function pluralizeAttachment(count, locale = undefined) {
  return count === 1
    ? t("outcome.attachment.one", undefined, locale)
    : t("outcome.attachment.many", { count }, locale);
}

export function externalReactionOutcomeTitle(reply, message, locale = undefined) {
  if (!reply.ok) return reply.error ?? t("outcome.notRecorded", undefined, locale);
  const reaction = externalReaction(message?.externalReaction);
  const one = reaction ? t(`external.one.${reaction.one}`, undefined, locale) : "";
  if (!message?.given) {
    return reaction ? t("external.withdrawn", { one, site: reaction.site }, locale) : t("outcome.withdrawn", undefined, locale);
  }
  const base = reaction
    ? t(reply.saved ? "external.given" : "external.present", { one, site: reaction.site }, locale)
    : t("outcome.recorded", undefined, locale);
  const summary = reply.captureSummary;
  if (!summary || !reply.saved) return base;
  const queued = Number.isInteger(summary.queuedMediaCount) ? summary.queuedMediaCount : 0;
  const failed = Number.isInteger(summary.failedMediaCount) ? summary.failedMediaCount : 0;
  if (failed > 0 && queued > 0) {
    return t("outcome.externalBoth", {
      base,
      failed: pluralizeAttachment(failed, locale),
      queued: pluralizeAttachment(queued, locale),
    }, locale);
  }
  if (failed > 0) {
    return t("outcome.externalFailed", { base, failed: pluralizeAttachment(failed, locale) }, locale);
  }
  if (queued > 0 || summary.outcome === "queuedMedia") {
    return t("outcome.externalQueued", {
      base,
      queued: queued > 0 ? pluralizeAttachment(queued, locale) : t("outcome.mediaWord", undefined, locale),
    }, locale);
  }
  return base;
}

function diagnosticDetail(error) {
  const raw = typeof error?.message === "string" ? error.message : typeof error === "string" ? error : "";
  const cleaned = truncateUnicode(raw.replace(/[\x00-\x1f\x7f]/g, " ").trim(), 200);
  return cleaned || undefined;
}

export async function sendToHost(api, request) {
  if (!isDefinedRequest(request)) return { ok: false, error: t("host.invalidRequest") };
  try {
    const reply = await sendViaHostClient(api, HOST_NAME, request);
    if (reply && !Array.isArray(reply) && typeof reply.ok === "boolean" &&
        (reply.reactions === undefined || (Array.isArray(reply.reactions) && reply.reactions.length <= 256 &&
          reply.reactions.every(reaction => validReactionId(reaction?.id) && typeof reaction.title === "string" &&
            reaction.title.length <= MAXIMUM_EXTERNAL_TITLE_LENGTH && optionalText(reaction.symbol, 128)))) &&
        (reply.keys === undefined || (Array.isArray(reply.keys) && reply.keys.length <= 25_000 &&
          reply.keys.every(key => typeof key === "string" && key.length <= 512))) &&
        (reply.nextCursor === undefined || reply.nextCursor === null || (typeof reply.nextCursor === "string" && reply.nextCursor.length <= 512))) {
      if (request.action === "count-seen" && reply.notConnected) return { ...reply, outcomeUnknown: true };
      // The pooled client uses this error for malformed native reply frames.
      if (reply.error !== UNUSABLE_HOST_REPLY) return reply;
    }
    return { ok: false, outcomeUnknown: true, error: UNUSABLE_HOST_REPLY };
  } catch (error) {
    if (error instanceof HostTimeoutError) return { ok: false, outcomeUnknown: error.outcomeUnknown, error: t("host.timeout") };
    const detail = diagnosticDetail(error);
    return {
      ok: false,
      notConnected: true,
      error: notConnectedMessage(api),
      ...(request.action === "count-seen"
        ? { outcomeUnknown: detail !== "Specified native messaging host not found." }
        : {}),
      ...(detail ? { detail } : {}),
    };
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

export function nothingToSaveReply(locale = undefined) {
  return { ok: false, error: t("host.nothingToSave", undefined, locale) };
}

export function noImageBehindLinkReply(locale = undefined) {
  return { ok: false, error: t("host.noImageBehindLink", undefined, locale) };
}

export function anotherVersionReply(locale = undefined) {
  return { ok: false, error: t("host.anotherVersion", undefined, locale) };
}

export function pageNotReadableReply(_error = undefined, locale = undefined) {
  return {
    ok: false,
    error: t("host.pageNotReadable", undefined, locale),
  };
}

/** Whether a save reply completed cleanly without media fallback, queuing, or partial failure. */
export function isCompleteCaptureReply(reply, menuName) {
  if (!reply?.ok) return false;
  const summary = reply.captureSummary;
  if (summary && typeof summary === "object") {
    if (
      summary.outcome === "partialFailure" ||
      summary.outcome === "queuedMedia" ||
      summary.outcome === "linkFallback" ||
      (Number.isInteger(summary.queuedMediaCount) && summary.queuedMediaCount > 0) ||
      (Number.isInteger(summary.failedMediaCount) && summary.failedMediaCount > 0)
    ) {
      return false;
    }
  }
  const storedAs = saveMenu(menuName)?.storedAs;
  return storedAs === undefined || reply.saved === storedAs;
}

/** The toolbar button's title after a save from a menu or pointer capture bar. */
export function outcomeTitle(reply, menuName, locale = undefined) {
  if (!reply.ok) return reply.error ?? t("outcome.notSaved", undefined, locale);
  const menu = saveMenu(menuName);
  const localizedKind = menu?.kind ? t(`kind.${menu.kind}`, undefined, locale) : "";
  const summary = reply.captureSummary;
  if (summary && typeof summary === "object") {
    const queued = Number.isInteger(summary.queuedMediaCount) ? summary.queuedMediaCount : 0;
    const failed = Number.isInteger(summary.failedMediaCount) ? summary.failedMediaCount : 0;
    if (failed > 0 && queued > 0) {
      return t("outcome.partialBoth", {
        failed: pluralizeAttachment(failed, locale),
        queued: pluralizeAttachment(queued, locale),
      }, locale);
    }
    if (failed > 0 && summary.outcome === "partialFailure") {
      return t("outcome.partialFailed", { failed: pluralizeAttachment(failed, locale) }, locale);
    }
    if (queued > 0 || summary.outcome === "queuedMedia") {
      if (menu?.storedAs && reply.saved !== menu.storedAs) {
        return t("outcome.queuedLink", { kind: localizedKind }, locale);
      }
      return t("outcome.queuedMedia", {
        queued: queued > 0 ? pluralizeAttachment(queued, locale) : t("outcome.mediaWord", undefined, locale),
      }, locale);
    }
    if (summary.outcome === "linkFallback") {
      return menu?.kind
        ? t("outcome.linkFallbackKind", { kind: localizedKind }, locale)
        : t("outcome.linkFallback", undefined, locale);
    }
  }
  if (menuName === "post") return t("menu.post.saved", undefined, locale);
  if (menu?.storedAs && reply.saved !== menu.storedAs) {
    return t("outcome.linkFallbackKind", { kind: localizedKind }, locale);
  }
  return menu ? t(`menu.${menu.name}.saved`, undefined, locale) : t("menu.saved", undefined, locale);
}
