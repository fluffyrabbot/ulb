// The requests this extension sends to the application, and the names it shares with it.
// Everything here is a pure function, so it runs unchanged under Node for tests.

import { sendViaHostClient } from "./hostClient.js";

/** The native messaging host the application registers with the browser. */
export const HOST_NAME = "io.github.fluffyrabbot.universal_like_button";
export const PROTOCOL_VERSION = 1;

export const RETRY_MENU_ID = "retry-connection";

/**
 * What a right-click can save. Everything sits under one top-level menu, because a
 * browser that is given several top-level items wraps them in a menu of its own.
 *
 * Each save menu is shown only where the browser reports its context under the pointer.
 * A `direct` one puts a heading naming what is saved, then one item per reaction,
 * straight into the top-level menu; a `submenu` one is a nested menu after those. A
 * browser cannot be told "a link that is not an image", so a link is always nested:
 * were it direct, a linked image would list every reaction twice.
 *
 * `kind` is the kind of content the application is asked to store, and `storedAs` what
 * its reply names when it stored that and not a link in its place. `field` is the part
 * of the click the menu needs: the content itself, except for a menu that searches the
 * page, where it is what the search starts from. `mediaType` is the media the browser
 * must report under the pointer. The order here is the order shown.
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

export const ROOT_MENU_ID = "save-with-reaction";
export const ROOT_MENU_TITLE = "Save with reaction";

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
export function saveMenuContexts() {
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

/**
 * What a menu says for a reaction. The application chooses it, by how reactions are
 * drawn; an application from before that sent only the emoji and title.
 */
export function menuTitle(reaction) {
  if (typeof reaction.menuTitle === "string" && reaction.menuTitle) return reaction.menuTitle;
  return `${reaction.symbol} ${reaction.title}`;
}

/**
 * The element drawing a reaction: its picture, an icon or a picture the application
 * sent as a `data:` address, or else its emoji as text.
 */
export function reactionFace(document, reaction) {
  if (typeof reaction.picture === "string" && reaction.picture.startsWith("data:image/")) {
    const image = document.createElement("img");
    image.src = reaction.picture;
    image.alt = "";
    image.className = "picture";
    return image;
  }
  const symbol = document.createElement("span");
  symbol.textContent = reaction.symbol;
  return symbol;
}

/** The alarm that asks the application, now and then, whether its reactions changed. */
export const REACTIONS_CHECK_ALARM_NAME = "reactions-check";
export const REACTIONS_CHECK_PERIOD_IN_MINUTES = 1;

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

export function listReactionsRequest(knownRevision = undefined) {
  if (typeof knownRevision === "string" && knownRevision.length > 0) {
    return { version: PROTOCOL_VERSION, action: "list-reactions", knownRevision };
  }
  return { version: PROTOCOL_VERSION, action: "list-reactions" };
}

/**
 * The sites the reaction bar is shown on beyond X, once the person lets the extension
 * read them: every page with a web address. They are asked for once, at install, and
 * may be given or taken back from the toolbar popup and the browser's own settings.
 */
export const ALL_SITES = ["http://*/*", "https://*/*"];

/** The pages of X, where the bar is always shown, by the manifest's own script for X. */
export const X_PAGES = ["https://x.com/*", "https://twitter.com/*", "https://mobile.x.com/*", "https://mobile.twitter.com/*"];

/**
 * Whether the person wants the bar on every site they have let the extension read,
 * kept in `storage.local`. It is wanted unless turned off: the browser's leave is the
 * choice made at install, and this switch is for taking it back without revoking that.
 */
export const REACTION_BAR_SETTING_KEY = "showsReactionBarEverywhere";

export function isReactionBarWanted(stored) {
  return stored !== false;
}

/** The script the bar runs as on every site but X, registered while it is wanted and allowed. */
export const REACTION_BAR_SCRIPT = {
  id: "reaction-bar",
  matches: ALL_SITES,
  excludeMatches: X_PAGES,
  js: ["mediaBar.js"],
  runAt: "document_idle",
};

/** The save menu that names each kind of thing the reaction bar saves, for what is said of it. */
export const REACTION_BAR_MENUS = { image: "image", video: "video", link: "link", text: "text" };

/**
 * The request for something the reaction bar described on a site other than X: an
 * image, a video or a link by its web address, or selected text. Returns null when
 * the description names nothing the application can be given.
 */
export function saveRequestForSubject(tab, reactionId, subject) {
  if (typeof reactionId !== "string" || !reactionId) return null;
  if (subject?.kind === "text") {
    if (typeof subject.text !== "string" || !subject.text.trim()) return null;
    return { version: PROTOCOL_VERSION, action: "save", reaction: reactionId, kind: "text", text: subject.text, pageURL: tab?.url, pageTitle: tab?.title };
  }
  if (!Object.hasOwn(REACTION_BAR_MENUS, subject?.kind) || !isWebAddress(subject.address)) return null;
  return saveRequestForMedia(tab, reactionId, subject.kind, subject.address);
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

/** The request for an image or video saved from the reaction bar a page shows. */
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
 * site's own control, each one gesture on one site. `identifier` is the application's
 * name for one, the site and the gesture joined; `site` is what the site is called and
 * `label` what the gesture's switch says under it in the toolbar popup;
 * `siteIdentifier` the application's name for the site, as a count names it; `given`,
 * `present` and `withdrawn` are what the toolbar button says of each outcome.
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

/**
 * Where the browser keeps what the application last said is recorded: an object of
 * identifiers, each true when its reactions are recorded. The setting is the
 * application's, which says how it stands in every reply; this is a copy of it for the
 * script in a site's pages, which cannot ask the application itself. The application
 * records everything unless the person has turned it off; the browser records nothing
 * until the application has said so.
 */
export const EXTERNAL_REACTIONS_SETTING_KEY = "externalReactions";

/** Whether the setting as stored says the external reaction is recorded. */
export function isRecorded(setting, identifier) {
  return setting?.[identifier] === true;
}

/**
 * The message a page's script sends the service worker to have it ask the application
 * what is recorded: when the page is opened, and when it is shown again, which is when
 * a person comes back from the application's settings.
 */
export const RECORDED_CHECK_MESSAGE_TYPE = "external-reactions-recorded-check";

/**
 * What a reply from the application says is recorded, in the form it is stored in: an
 * object giving true or false for each external reaction the extension knows. Null for
 * a reply that does not say: none came, or the application is from before the setting
 * was its own.
 */
export function recordedSetting(reply) {
  if (!Array.isArray(reply?.recordedExternalReactions)) return null;
  return Object.fromEntries(
    EXTERNAL_REACTIONS.map((each) => [each.identifier, reply.recordedExternalReactions.includes(each.identifier)]),
  );
}

/**
 * How a reply from the application says its switches stand, for the toolbar popup to
 * show: `recording`, the one switch over every record, and `included`, each external
 * reaction's own switch, whatever the one over all says. Null for a reply that does
 * not say. An application from before there was a switch over all says only what is
 * recorded: `recording` is null then, and what is recorded is each one's own switch.
 */
export function recordingSwitches(reply) {
  if (!Array.isArray(reply?.recordedExternalReactions)) return null;
  const hasSwitchOverAll = typeof reply.recordsExternalReactions === "boolean" && Array.isArray(reply.includedExternalReactions);
  const included = hasSwitchOverAll ? reply.includedExternalReactions : reply.recordedExternalReactions;
  return {
    recording: hasSwitchOverAll ? reply.recordsExternalReactions : null,
    included: Object.fromEntries(EXTERNAL_REACTIONS.map((each) => [each.identifier, included.includes(each.identifier)])),
  };
}

/** The request to turn an external reaction's own switch on or off, in the application. */
export function setRecordedRequest(identifier, recorded) {
  return { version: PROTOCOL_VERSION, action: "set-external-reaction-recorded", externalReaction: identifier, recorded };
}

/** The request to turn the record of every external reaction on or off at once, in the application. */
export function setRecordingRequest(recorded) {
  return { version: PROTOCOL_VERSION, action: "set-recording", recorded };
}

/**
 * Where the browser keeps whether the application last said it counts the posts seen
 * on sites: true or false, and absent until it said. As with the record, the setting
 * is the application's and this is a copy for the scripts in pages. The count is off
 * until the person turns it on.
 */
export const POSTS_SEEN_SETTING_KEY = "countsPostsSeen";

/** Whether the stored copy says posts seen are counted. */
export function isCounting(stored) {
  return stored === true;
}

/** The request to lay the reaction bar out in a row, "horizontal", or a column, "vertical", in the application. */
export function setReactionBarOrientationRequest(orientation) {
  return { version: PROTOCOL_VERSION, action: "set-reaction-bar-orientation", orientation };
}

/** The request to turn the count of posts seen on or off, in the application. */
export function setCountingSeenRequest(counting) {
  return { version: PROTOCOL_VERSION, action: "set-counting-seen", counting };
}

/**
 * The request for what was counted on a site on a day: `seen`, the posts seen there
 * for the first time that day, and `given`, the change in the count of each external
 * reaction given there, by its identifier. Changes of nothing are left out.
 */
export function countSeenRequest(day, site, seen, given = {}) {
  const changes = Object.fromEntries(Object.entries(given).filter(([, change]) => change !== 0));
  return { version: PROTOCOL_VERSION, action: "count-seen", day, site, seen, given: changes };
}

/** A batched `count-seen` request carrying multiple `{ day, site, seen, given }` entries. */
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

/** The message a page's script sends the service worker with the addresses of posts seen there. */
export const POSTS_SEEN_MESSAGE_TYPE = "posts-seen";
/** The message a page's script sends the service worker when an external reaction was given or taken back, for the count. */
export const REACTION_COUNTED_MESSAGE_TYPE = "reaction-counted";
/** The most addresses of posts one message from a page carries. */
export const MAXIMUM_SEEN_ADDRESSES = 200;

/** The alarm that sends the application what was counted, a while after something was. */
export const COUNT_SEND_ALARM_NAME = "count-send";
export const COUNT_SEND_DELAY_IN_MINUTES = 0.5;

/**
 * Where the browser keeps whether the application last said it notes where the
 * clipboard's contents came from: true or false, and absent until it said. As with the
 * record, the setting is the application's and this is a copy for the service worker.
 * Nothing is noted until the person turns it on, and a host with no application
 * beside it, as on Linux and Windows, never says: nothing there notes it.
 */
export const CLIPBOARD_ORIGIN_SETTING_KEY = "notesClipboardOrigin";

/** Whether the stored copy says the origin of the clipboard is noted. */
export function isNotingClipboardOrigin(stored) {
  return stored === true;
}

/**
 * The message a page's script sends the service worker when something was copied or
 * cut on the page. It carries `time`, when that was, in milliseconds since 1970, and
 * nothing of what was copied.
 */
export const PAGE_COPY_MESSAGE_TYPE = "page-copy";

/**
 * The request that tells the application of a copy made on a page: the page's address
 * and title and the time, and never what was copied. Null for a page with no web
 * address, or a message that names no time.
 */
export function noteCopyRequest(tab, message) {
  if (!isWebAddress(tab?.url) || !Number.isFinite(message?.time) || message.time <= 0) return null;
  return { version: PROTOCOL_VERSION, action: "note-copy", pageURL: tab.url, pageTitle: tab.title, time: message.time };
}

/** The request to turn the noting of where the clipboard came from on or off, in the application. */
export function setNotingClipboardOriginRequest(noting) {
  return { version: PROTOCOL_VERSION, action: "set-noting-clipboard-origin", noting };
}

/** The identifier the script that tells of copies is registered under. */
export const PAGE_COPY_SCRIPT_IDENTIFIER = "page-copy";

/**
 * The script that tells of copies, as it is registered while the application notes
 * where the clipboard came from: on every site once the person has let the extension
 * read them, and until then on the sites the manifest's own scripts run on.
 */
export function pageCopyScript(readsEverySite, manifest) {
  const sites = [...new Set((manifest.content_scripts ?? []).flatMap((script) => script.matches))];
  return {
    id: PAGE_COPY_SCRIPT_IDENTIFIER,
    matches: readsEverySite ? ALL_SITES : sites,
    js: ["pageCopy.js"],
    runAt: "document_start",
  };
}

/** Stores what a reply says of a setting kept as true or false, when it says and the stored copy differs. */
async function keepSwitch(api, key, value, description) {
  if (typeof value !== "boolean" || !api.storage?.local) return;
  try {
    const stored = (await api.storage.local.get(key))[key];
    if (stored !== value) await api.storage.local.set({ [key]: value });
  } catch (error) {
    console.warn(`${description} could not be stored:`, error);
  }
}

/** Stores what a reply says is recorded, counted and noted, when it says and the stored copy differs. */
async function keepRecordedSetting(api, reply) {
  await keepSwitch(api, CLIPBOARD_ORIGIN_SETTING_KEY, reply?.notesClipboardOrigin, "Whether the application notes where copies come from");
  await keepSwitch(api, POSTS_SEEN_SETTING_KEY, reply?.countsPostsSeen, "Whether the application counts posts seen");
  const setting = recordedSetting(reply);
  if (!setting || !api.storage?.local) return;
  try {
    const stored = (await api.storage.local.get(EXTERNAL_REACTIONS_SETTING_KEY))[EXTERNAL_REACTIONS_SETTING_KEY];
    if (EXTERNAL_REACTIONS.every((each) => stored?.[each.identifier] === setting[each.identifier])) return;
    await api.storage.local.set({ [EXTERNAL_REACTIONS_SETTING_KEY]: setting });
  } catch (error) {
    console.warn("What the application records could not be stored:", error);
  }
}

/** The longest title sent for what an external reaction was given to, in characters. */
export const MAXIMUM_EXTERNAL_TITLE_LENGTH = 300;

/** The most pictures and videos one record keeps copies of, as the application keeps them. */
export const MAXIMUM_COPY_COUNT = 4;

/** The longest words of a post sent to be kept, in characters, as the application keeps them. */
export const MAXIMUM_WORDS_LENGTH = 100_000;

/**
 * The request for an external reaction a page's script reports: to record it when it
 * was given, to withdraw its record when it was taken back. Returns null for a message
 * that names no known reaction or no web address.
 *
 * With a reaction given go the copies its record is to keep: `media`, the pictures and
 * videos of what it was given to as addresses the application can fetch, each
 * `{ kind, url }`, which the service worker found from what the page's script
 * described; and the words of a post. The application fetches only from the site's own
 * hosts, and keeps words only of a post. The first picture also goes as `imageURL`,
 * which is all an application from before `media` reads, for a pin.
 */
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
  if (copies.length > 0) {
    request.media = copies;
    const picture = copies.find((each) => each.kind === "image");
    if (picture) request.imageURL = picture.url;
  }
  if (typeof message.words === "string" && message.words.trim()) {
    request.text = message.words.slice(0, MAXIMUM_WORDS_LENGTH);
  }
  return request;
}

/** The toolbar button's title after an external reaction was reported: what came of it, in a few words. */
export function externalReactionOutcomeTitle(reply, message) {
  if (!reply.ok) return reply.error ?? "Not recorded";
  const reaction = externalReaction(message?.externalReaction);
  if (!message?.given) return reaction?.withdrawn ?? "Withdrawn";
  return (reply.saved ? reaction?.given : reaction?.present) ?? "Recorded";
}

/**
 * Sends one request to the application. Never rejects: a failure is a reply with
 * `ok: false`. Every reply says what the application records, which is stored for the
 * scripts in pages before the reply is returned.
 */
export async function sendToHost(api, request) {
  try {
    const reply = await sendViaHostClient(api, HOST_NAME, request);
    if (reply && typeof reply.ok === "boolean") {
      await keepRecordedSetting(api, reply);
      return reply;
    }
    return { ok: false, error: "The application sent no usable reply." };
  } catch (error) {
    // `detail` is the browser's own wording, which tells a missing host from a refused one.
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

/** The reply for a page the browser would not let the extension search. */
export function pageNotReadableReply(error) {
  return {
    ok: false,
    error: "The browser did not allow this page to be searched, so nothing was saved.",
    detail: String(error?.message ?? error),
  };
}

/** The toolbar button's title after a save from the menu with the given name: what was saved, in a few words. */
export function outcomeTitle(reply, menuName) {
  if (!reply.ok) return reply.error ?? "Not saved";
  const menu = saveMenu(menuName);
  if (menu?.storedAs && reply.saved !== menu.storedAs) {
    return `Saved as a link: the ${menu.kind} itself could not be fetched`;
  }
  return menu?.savedTitle ?? "Saved";
}
