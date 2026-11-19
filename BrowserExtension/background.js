// The service worker: builds the context menu and sends each reaction to the application.
// It may be stopped at any time, so it keeps no state and registers its listeners at top level.

import {
  MENU_CONTEXTS,
  PARENT_MENU_ID,
  RETRY_MENU_ID,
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

/** Replaces the context menu with one item per reaction the application offers. */
async function rebuildMenus() {
  await api.contextMenus.removeAll();
  const reply = await sendToHost(api, listReactionsRequest());
  if (!reply.ok || !Array.isArray(reply.reactions) || reply.reactions.length === 0) {
    createMenuItem({
      id: RETRY_MENU_ID,
      title: "Universal Like Button is not connected. Click to retry.",
      contexts: MENU_CONTEXTS,
    });
    return;
  }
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
