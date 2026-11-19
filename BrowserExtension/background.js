// The service worker: builds the context menu and sends each reaction to the application.
// It may be stopped at any time, so it keeps no state and registers its listeners at top level.

import {
  CONNECTED_MESSAGE_TYPE,
  MENU_CONTEXTS,
  PARENT_MENU_ID,
  RETRY_ALARM_NAME,
  RETRY_MENU_ID,
  RETRY_PERIOD_IN_MINUTES,
  listReactionsRequest,
  menuItemId,
  outcomeTitle,
  reactionIdFromMenuItemId,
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
    createMenuItem({
      id: RETRY_MENU_ID,
      title: "Universal Like Button is not connected. Click to retry.",
      contexts: MENU_CONTEXTS,
    });
    // The application may be registered after the extension is loaded, so keep looking.
    await api.alarms.create(RETRY_ALARM_NAME, { periodInMinutes: RETRY_PERIOD_IN_MINUTES });
    return;
  }
  await api.alarms.clear(RETRY_ALARM_NAME);
  createMenuItem({ id: PARENT_MENU_ID, title: "Save with reaction", contexts: MENU_CONTEXTS });
  for (const reaction of reply.reactions) {
    createMenuItem({
      id: menuItemId(reaction.id),
      parentId: PARENT_MENU_ID,
      title: `${reaction.symbol} ${reaction.title}`,
      contexts: MENU_CONTEXTS,
    });
  }
}

// Two rebuilds must not interleave, or the menu could end with both kinds of item.
let rebuilding = Promise.resolve();

/** Replaces the context menu with one item per reaction the application offers. */
function rebuildMenus() {
  rebuilding = rebuilding.then(buildMenus, buildMenus);
  return rebuilding;
}

/** Shows the result on the toolbar button for a moment. */
async function showOutcome(reply, request, tab) {
  const tabId = tab?.id;
  await api.action.setBadgeBackgroundColor({ color: reply.ok ? "#1a7f37" : "#b3261e", tabId });
  await api.action.setBadgeText({ text: reply.ok ? "✓" : "!", tabId });
  await api.action.setTitle({ title: outcomeTitle(reply, request), tabId });
  setTimeout(() => {
    api.action.setBadgeText({ text: "", tabId });
    api.action.setTitle({ title: "React to this page", tabId });
  }, 2000);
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
  const reactionId = reactionIdFromMenuItemId(info.menuItemId);
  if (!reactionId) return;
  const request = saveRequestFromMenuClick(info, tab, reactionId);
  const reply = await sendToHost(api, request);
  if (reply.notConnected) await rebuildMenus();
  await showOutcome(reply, request, tab);
});
