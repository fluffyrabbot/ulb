// The requests this extension sends to the application, and the names it shares with it.
// Everything here is a pure function, so it runs unchanged under Node for tests.

/** The native messaging host the application registers with the browser. */
export const HOST_NAME = "io.github.fluffyrabbot.universal_like_button";
export const PROTOCOL_VERSION = 1;

export const RETRY_MENU_ID = "retry-connection";

/**
 * The kinds of content a right-click can save. Each has its own menu, shown only
 * where the browser reports that kind under the pointer, so the menu itself says
 * what will be saved. `field` is the part of the click that carries the content.
 */
export const SAVE_MENUS = [
  { kind: "image", context: "image", title: "Save image with reaction", field: "srcUrl" },
  { kind: "link", context: "link", title: "Save link with reaction", field: "linkUrl" },
  { kind: "text", context: "selection", title: "Save selected text with reaction", field: "selectionText" },
  { kind: "page", context: "page", title: "Save page with reaction", field: null },
];
/** The alarm that looks for the application again while it is not connected. */
export const RETRY_ALARM_NAME = "retry-connection";
export const RETRY_PERIOD_IN_MINUTES = 0.5;
/** The message the popup sends the service worker when it has reached the application. */
export const CONNECTED_MESSAGE_TYPE = "application-connected";

const SAVE_MENU_PREFIX = "save";

export const NOT_CONNECTED_MESSAGE =
  "The Universal Like Button application is not connected. Open it and choose Install Browser Integration.";

export function parentMenuId(kind) {
  return `${SAVE_MENU_PREFIX}:${kind}`;
}

export function menuItemId(kind, reactionId) {
  return `${SAVE_MENU_PREFIX}:${kind}:${reactionId}`;
}

/** The kind and reaction a context menu item stands for, or null for any other item. */
export function menuItemTarget(id) {
  if (typeof id !== "string") return null;
  const [prefix, kind, ...rest] = id.split(":");
  const reactionId = rest.join(":");
  if (prefix !== SAVE_MENU_PREFIX || !reactionId) return null;
  if (!SAVE_MENUS.some((menu) => menu.kind === kind)) return null;
  return { kind, reactionId };
}

/**
 * Every context menu item to create for the given reactions, parents before their
 * children: one parent per kind of content, each holding one item per reaction.
 */
export function menuDefinitions(reactions) {
  return SAVE_MENUS.flatMap((menu) => [
    { id: parentMenuId(menu.kind), title: menu.title, contexts: [menu.context] },
    ...reactions.map((reaction) => ({
      id: menuItemId(menu.kind, reaction.id),
      parentId: parentMenuId(menu.kind),
      title: `${reaction.symbol} ${reaction.title}`,
      contexts: [menu.context],
    })),
  ]);
}

/** The single item shown, wherever any save menu would be, while the application is not connected. */
export function retryMenuDefinition() {
  return {
    id: RETRY_MENU_ID,
    title: "Universal Like Button is not connected. Click to retry.",
    contexts: SAVE_MENUS.map((menu) => menu.context),
  };
}

export function isWebAddress(string) {
  return typeof string === "string" && /^https?:\/\/[^/]/i.test(string);
}

export function listReactionsRequest() {
  return { version: PROTOCOL_VERSION, action: "list-reactions" };
}

/**
 * The request for a click on a save menu item. The item decides what is saved: a click
 * on "Save link" over a linked image saves the link, never the image. Returns null when
 * the click does not carry the content its menu names.
 */
export function saveRequestFromMenuClick(info, tab, target) {
  const menu = SAVE_MENUS.find((candidate) => candidate.kind === target.kind);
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
  const content = info[menu.field];
  if (!content) return null;
  if (menu.kind === "image" && info.mediaType !== "image") return null;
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

/** Sends one request to the application. Never rejects: a failure is a reply with `ok: false`. */
export async function sendToHost(api, request) {
  try {
    const reply = await api.runtime.sendNativeMessage(HOST_NAME, request);
    if (reply && typeof reply.ok === "boolean") return reply;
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

/** The toolbar button's title after a save: what was saved, in a few words. */
export function outcomeTitle(reply, request) {
  if (!reply.ok) return reply.error ?? "Not saved";
  if (request?.kind === "image" && reply.saved !== "image") {
    return "Saved as a link: the image itself could not be fetched";
  }
  const names = { image: "Image saved", link: "Link saved", text: "Selected text saved", page: "Page saved" };
  return names[request?.kind] ?? "Saved";
}
