// The requests this extension sends to the application, and the names it shares with it.
// Everything here is a pure function, so it runs unchanged under Node for tests.

/** The native messaging host the application registers with the browser. */
export const HOST_NAME = "io.github.fluffyrabbot.universal_like_button";
export const PROTOCOL_VERSION = 1;

export const PARENT_MENU_ID = "save-with-reaction";
export const RETRY_MENU_ID = "retry-connection";
export const MENU_CONTEXTS = ["page", "image", "link", "selection"];
/** The alarm that looks for the application again while it is not connected. */
export const RETRY_ALARM_NAME = "retry-connection";
export const RETRY_PERIOD_IN_MINUTES = 0.5;
/** The message the popup sends the service worker when it has reached the application. */
export const CONNECTED_MESSAGE_TYPE = "application-connected";

const REACTION_MENU_PREFIX = "reaction:";

export const NOT_CONNECTED_MESSAGE =
  "The Universal Like Button application is not connected. Open it and choose Install Browser Integration.";

export function menuItemId(reactionId) {
  return REACTION_MENU_PREFIX + reactionId;
}

/** The reaction a context menu item stands for, or null for any other item. */
export function reactionIdFromMenuItemId(id) {
  if (typeof id !== "string" || !id.startsWith(REACTION_MENU_PREFIX)) return null;
  return id.slice(REACTION_MENU_PREFIX.length) || null;
}

export function isWebAddress(string) {
  return typeof string === "string" && /^https?:\/\/[^/]/i.test(string);
}

export function listReactionsRequest() {
  return { version: PROTOCOL_VERSION, action: "list-reactions" };
}

/**
 * The request for a context menu click. The most specific thing under the pointer
 * wins: an image, then selected text, then a link, then the page itself.
 */
export function saveRequestFromMenuClick(info, tab, reactionId) {
  const request = {
    version: PROTOCOL_VERSION,
    action: "save",
    reaction: reactionId,
    pageURL: info.pageUrl ?? tab?.url,
    pageTitle: tab?.title,
  };
  if (info.mediaType === "image" && info.srcUrl) {
    return { ...request, kind: "image", url: info.srcUrl };
  }
  if (info.selectionText) {
    return { ...request, kind: "text", text: info.selectionText };
  }
  if (info.linkUrl) {
    return { ...request, kind: "link", url: info.linkUrl };
  }
  return { ...request, kind: "page" };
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

/** The toolbar button's title after a save: what happened, in a few words. */
export function outcomeTitle(reply, request) {
  if (!reply.ok) return reply.error ?? "Not saved";
  if (request?.kind === "image" && reply.saved !== "image") {
    return "Saved as a link: the image itself could not be fetched";
  }
  return "Saved";
}
