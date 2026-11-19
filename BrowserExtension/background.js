// The service worker: builds the context menu and sends each reaction to the application.
// It may be stopped at any time, so it keeps no state and registers its listeners at top level.

import { imageBehindLink } from "./imageBehindLink.js";
import {
  CONNECTED_MESSAGE_TYPE,
  NOTHING_TO_SAVE_REPLY,
  NO_IMAGE_BEHIND_LINK_REPLY,
  RETRY_ALARM_NAME,
  RETRY_MENU_ID,
  RETRY_PERIOD_IN_MINUTES,
  listReactionsRequest,
  menuDefinitions,
  menuItemTarget,
  outcomeTitle,
  pageNotReadableReply,
  retryMenuDefinition,
  saveMenu,
  saveRequestFromMenuClick,
  sendToHost,
} from "./protocol.js";

const api = globalThis.browser ?? globalThis.chrome;

function createMenuItem(properties) {
  // The callback reads lastError so a duplicate identifier is not reported as unchecked.
  api.contextMenus.create(properties, () => void api.runtime.lastError);
}

/** Whether the menu currently holds the item shown while the application is not connected. */
function isShowingRetryItem() {
  return new Promise((resolve) => {
    api.contextMenus.update(RETRY_MENU_ID, {}, () => resolve(!api.runtime.lastError));
  });
}

async function buildMenus() {
  await api.contextMenus.removeAll();
  const reply = await sendToHost(api, listReactionsRequest());
  if (!reply.ok || !Array.isArray(reply.reactions) || reply.reactions.length === 0) {
    console.warn("Universal Like Button is not connected:", reply.detail ?? reply.error);
    createMenuItem(retryMenuDefinition());
    // The application may be registered after the extension is loaded, so keep looking.
    await api.alarms.create(RETRY_ALARM_NAME, { periodInMinutes: RETRY_PERIOD_IN_MINUTES });
    return;
  }
  await api.alarms.clear(RETRY_ALARM_NAME);
  for (const definition of menuDefinitions(reply.reactions)) createMenuItem(definition);
}

// Two rebuilds must not interleave, or the menu could end with both kinds of item.
let rebuilding = Promise.resolve();

/** Replaces the context menu with the save menus, each offering the application's reactions. */
function rebuildMenus() {
  rebuilding = rebuilding.then(buildMenus, buildMenus);
  return rebuilding;
}

/** Shows the result on the toolbar button for a moment. */
async function showOutcome(reply, menuName, tab) {
  const tabId = tab?.id;
  await api.action.setBadgeBackgroundColor({ color: reply.ok ? "#1a7f37" : "#b3261e", tabId });
  await api.action.setBadgeText({ text: reply.ok ? "✓" : "!", tabId });
  await api.action.setTitle({ title: outcomeTitle(reply, menuName), tabId });
  setTimeout(() => {
    api.action.setBadgeText({ text: "", tabId });
    api.action.setTitle({ title: "React to this page", tabId });
  }, 2000);
}

/**
 * Searches the clicked frame, once, for the image behind the clicked link. Choosing a
 * menu item is what lets the extension read that tab; it has no access before.
 * Returns `{ address }`, with a null address when no image was found, or `{ failure }`
 * holding the reply to show when the browser refused the search.
 */
async function imageBehindClickedLink(info, tab) {
  try {
    const [injection] = await api.scripting.executeScript({
      target: { tabId: tab?.id, frameIds: [info.frameId ?? 0] },
      func: imageBehindLink,
      args: [info.linkUrl],
    });
    return { address: injection?.result ?? null };
  } catch (error) {
    return { failure: pageNotReadableReply(error) };
  }
}

api.runtime.onInstalled.addListener(rebuildMenus);
api.runtime.onStartup.addListener(rebuildMenus);

api.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === RETRY_ALARM_NAME) return rebuildMenus();
});

api.runtime.onMessage.addListener((message) => {
  if (message?.type !== CONNECTED_MESSAGE_TYPE) return;
  isShowingRetryItem().then((showing) => showing && rebuildMenus());
});

api.contextMenus.onClicked.addListener(async (info, tab) => {
  if (info.menuItemId === RETRY_MENU_ID) {
    await rebuildMenus();
    return;
  }
  const target = menuItemTarget(info.menuItemId);
  if (!target) return;
  const menu = saveMenu(target.menuName);
  let foundAddress = null;
  if (menu.searchesPage && info[menu.field]) {
    const search = await imageBehindClickedLink(info, tab);
    if (search.failure || !search.address) {
      await showOutcome(search.failure ?? NO_IMAGE_BEHIND_LINK_REPLY, menu.name, tab);
      return;
    }
    foundAddress = search.address;
  }
  const request = saveRequestFromMenuClick(info, tab, target, foundAddress);
  if (!request) {
    await showOutcome(NOTHING_TO_SAVE_REPLY, menu.name, tab);
    return;
  }
  const reply = await sendToHost(api, request);
  if (reply.notConnected) await rebuildMenus();
  await showOutcome(reply, menu.name, tab);
});
