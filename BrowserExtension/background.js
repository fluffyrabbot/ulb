// The service worker: builds the context menu, sends each reaction to the application,
// and, while the person has it on, sends the application the count of posts seen.
// It may be stopped at any time, so it keeps nothing that must outlive it and registers
// its listeners at top level.

import { disconnectHost } from "./hostClient.js";
import { imageBehindLink } from "./imageBehindLink.js";
import {
  ALL_SITES,
  CLIPBOARD_ORIGIN_SETTING_KEY,
  COUNT_SEND_ALARM_NAME,
  COUNT_SEND_DELAY_IN_MINUTES,
  CONNECTED_MESSAGE_TYPE,
  EXTERNAL_REACTIONS_SETTING_KEY,
  EXTERNAL_REACTION_MESSAGE_TYPE,
  NOTHING_TO_SAVE_REPLY,
  NO_IMAGE_BEHIND_LINK_REPLY,
  PAGE_COPY_MESSAGE_TYPE,
  PAGE_COPY_SCRIPT_IDENTIFIER,
  POSTS_SEEN_MESSAGE_TYPE,
  POSTS_SEEN_SETTING_KEY,
  REACTION_BAR_MENUS,
  REACTION_BAR_SCRIPT,
  REACTION_BAR_SETTING_KEY,
  REACTION_COUNTED_MESSAGE_TYPE,
  REACTIONS_CHECK_ALARM_NAME,
  RECORDED_CHECK_MESSAGE_TYPE,
  REACTIONS_CHECK_PERIOD_IN_MINUTES,
  RETRY_ALARM_NAME,
  RETRY_MENU_ID,
  RETRY_PERIOD_IN_MINUTES,
  MAXIMUM_COPY_COUNT,
  externalReaction,
  externalReactionOutcomeTitle,
  externalReactionRequest,
  isCounting,
  isNotingClipboardOrigin,
  isReactionBarWanted,
  isRecorded,
  isWebAddress,
  listReactionsRequest,
  menuDefinitions,
  menuItemTarget,
  noteCopyRequest,
  outcomeTitle,
  pageCopyScript,
  pageNotReadableReply,
  retryMenuDefinition,
  saveMenu,
  saveRequestForMedia,
  saveRequestForSubject,
  saveRequestFromMenuClick,
  sendToHost,
} from "./protocol.js";
import {
  SEEN_COUNT_KEY,
  dayOf,
  hasPending,
  noteReaction,
  noteSeen,
  pendingBatchRequest,
  pendingCountEntries,
  withoutSent,
} from "./seenCount.js";
import {
  MEDIA_BAR_REACTIONS_MESSAGE_TYPE,
  MEDIA_BAR_SAVE_MESSAGE_TYPE,
  isXPageAddress,
  resolveMediaAddress,
  syndicationAddress,
} from "./xMedia.js";
import {
  DEVELOPMENT_INSTALL_TYPE,
  UPDATE_CHECK_ALARM_NAME,
  UPDATE_CHECK_PERIOD_IN_MINUTES,
  shouldReload,
} from "./updateCheck.js";

const api = globalThis.browser ?? globalThis.chrome;

/** The menu clicks this worker has not yet answered: a reload now would lose their saves. */
let savesInFlight = 0;

/** Tracks an asynchronous save/record promise in `savesInFlight`. */
async function trackInFlight(promise) {
  savesInFlight += 1;
  try {
    return await promise;
  } finally {
    savesInFlight -= 1;
  }
}

/** Sends `request` to the native host and syncs context menus/settings from its reply. */
async function sendToHostAndSyncMenus(request) {
  const reply = await sendToHost(api, request);
  if (reply.notConnected) {
    await rebuildMenus(reply);
  } else if (typeof reply?.state?.revision === "string" && reply.state.revision !== (await menuRevision())) {
    await rebuildMenus(Array.isArray(reply.reactions) ? reply : null);
  }
  return reply;
}

function createMenuItem(properties) {
  // The callback reads lastError so a duplicate identifier is not reported as unchecked.
  return new Promise((resolve) => {
    api.contextMenus.create(properties, () => {
      void api.runtime.lastError;
      resolve();
    });
  });
}

/** Whether the menu currently holds the item shown while the application is not connected. */
async function isShowingRetryItem() {
  try {
    await api.contextMenus.update(RETRY_MENU_ID, {});
    return true;
  } catch {
    return false;
  }
}

/** Where the revision of the reactions and cached list for `mediaBar.js` live in session storage. */
const MENU_REVISION_KEY = "menuRevision";
const CACHED_REACTIONS_KEY = "cachedReactions";

async function menuRevision() {
  return (await api.storage.session.get(MENU_REVISION_KEY))[MENU_REVISION_KEY] ?? null;
}

async function buildMenus(existingReply = null) {
  const reply =
    existingReply && (!existingReply.ok || Array.isArray(existingReply.reactions))
      ? existingReply
      : await sendToHost(api, listReactionsRequest());
  await api.contextMenus.removeAll();
  if (!reply.ok || !Array.isArray(reply.reactions) || reply.reactions.length === 0) {
    console.warn("Universal Like Button is not connected:", reply.detail ?? reply.error);
    await api.storage.session.remove([MENU_REVISION_KEY, CACHED_REACTIONS_KEY]);
    await createMenuItem(retryMenuDefinition());
    // The application may be registered after the extension is loaded, so keep looking.
    await api.alarms.create(RETRY_ALARM_NAME, { periodInMinutes: RETRY_PERIOD_IN_MINUTES });
    return;
  }
  await api.alarms.clear(RETRY_ALARM_NAME);
  for (const definition of menuDefinitions(reply.reactions)) await createMenuItem(definition);
  const revision = reply.state?.revision ?? null;
  await api.storage.session.set({
    [MENU_REVISION_KEY]: revision,
    [CACHED_REACTIONS_KEY]: { reactions: reply.reactions, revision },
  });
}

// Two rebuilds must not interleave, or the menu could end with both kinds of item.
let rebuilding = Promise.resolve();

/** Replaces the context menu with the save menus, each offering the application's reactions. */
function rebuildMenus(existingReply = null) {
  rebuilding = rebuilding.then(
    () => buildMenus(existingReply),
    () => buildMenus(existingReply),
  );
  return rebuilding;
}

/**
 * Rebuilds the menu when a reply from the application names other reactions than the
 * menu was built from: they were added, renamed, reordered, removed or redrawn.
 */
async function rebuildMenusIfChanged(reply) {
  const revision = reply?.state?.revision;
  if (typeof revision !== "string") return;
  if (revision !== (await menuRevision())) {
    await rebuildMenus(Array.isArray(reply.reactions) ? reply : null);
  }
}

/** Asks the host for its reactions, passing the cached revision to skip artwork work when unchanged. */
async function listReactionsIfChanged() {
  const known = (await isShowingRetryItem()) ? null : await menuRevision();
  return sendToHostAndSyncMenus(listReactionsRequest(known));
}

/** Asks the application for its reactions and rebuilds the menu if they changed. */
async function checkReactions() {
  await listReactionsIfChanged();
}

/** Starts the minute-by-minute check for changed reactions. */
async function scheduleReactionsCheck() {
  if (!(await api.alarms.get(REACTIONS_CHECK_ALARM_NAME))) {
    await api.alarms.create(REACTIONS_CHECK_ALARM_NAME, { periodInMinutes: REACTIONS_CHECK_PERIOD_IN_MINUTES });
  }
}

/** Shows the result of a save from the menu with the given name on the toolbar button for a moment. */
function showOutcome(reply, menuName, tab) {
  return showOutcomeTitle(reply, outcomeTitle(reply, menuName), tab);
}

const outcomeTimers = new Map();

/** Shows a result on the toolbar button for a moment: a mark, and what came of it as the button's title. */
async function showOutcomeTitle(reply, title, tab) {
  const tabId = tab?.id;
  const key = tabId ?? "global";
  const prior = outcomeTimers.get(key);
  if (prior) clearTimeout(prior);
  try {
    await api.action.setBadgeBackgroundColor({ color: reply.ok ? "#1a7f37" : "#b3261e", tabId });
    await api.action.setBadgeText({ text: reply.ok ? "✓" : "!", tabId });
    await api.action.setTitle({ title, tabId });
  } catch {
    return;
  }
  const timer = setTimeout(() => {
    outcomeTimers.delete(key);
    Promise.resolve(api.action.setBadgeText({ text: "", tabId })).catch(() => {});
    Promise.resolve(api.action.setTitle({ title: "React to this page", tabId })).catch(() => {});
  }, 2000);
  outcomeTimers.set(key, timer);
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

/** Starts the half-minute check for a newer copy on disk, for an unpacked extension only. */
async function scheduleUpdateCheck() {
  if (!api.management?.getSelf) return;
  const self = await api.management.getSelf();
  if (self.installType !== DEVELOPMENT_INSTALL_TYPE) {
    await api.alarms.clear(UPDATE_CHECK_ALARM_NAME);
    return;
  }
  if (!(await api.alarms.get(UPDATE_CHECK_ALARM_NAME))) {
    await api.alarms.create(UPDATE_CHECK_ALARM_NAME, { periodInMinutes: UPDATE_CHECK_PERIOD_IN_MINUTES });
  }
}

/** Reloads the extension when the manifest on disk declares another version than the one loaded. */
async function reloadIfNewerOnDisk() {
  if (!api.management?.getSelf) return;
  try {
    const [self, response, popups] = await Promise.all([
      api.management.getSelf(),
      // The loaded manifest is the browser's copy from load time; this reads the file as it is now.
      fetch(api.runtime.getURL("manifest.json"), { cache: "no-store" }),
      typeof api.runtime.getContexts === "function" ? api.runtime.getContexts({ contextTypes: ["POPUP"] }) : [],
    ]);
    const reload = shouldReload({
      installType: self.installType,
      loadedVersion: api.runtime.getManifest().version,
      manifestText: await response.text(),
      savesInFlight,
      popupIsOpen: popups.length > 0,
    });
    if (reload) {
      disconnectHost(api);
      api.runtime.reload();
    }
  } catch (error) {
    console.warn("The check for a newer copy of the extension failed:", error);
  }
}

/**
 * Puts the manifest's site scripts into the tabs already open on their sites. The
 * browser adds them only to pages opened later: those open when the extension is
 * added have none, and those open when it is updated or reloaded keep a copy that can
 * no longer reach it, and so would record nothing until reloaded. Each script runs
 * whole inside a function of its own, so a second copy in a page is harmless, and the
 * reaction bar keeps the first copy that can still reach the extension.
 */
async function addSiteScriptsToOpenTabs() {
  for (const script of api.runtime.getManifest().content_scripts ?? []) {
    const tabs = await api.tabs.query({ url: script.matches });
    await Promise.all(
      tabs
        .filter((tab) => !tab.discarded)
        .map((tab) => api.scripting.executeScript({ target: { tabId: tab.id }, files: script.js }).catch(() => {})),
    );
  }
}

function initializeExtension() {
  scheduleUpdateCheck().catch((error) => console.warn("The check for a newer copy of the extension was not started:", error));
  scheduleReactionsCheck().catch((error) => console.warn("The check for changed reactions was not started:", error));
  syncReactionBar();
  syncPageCopyScript();
  rebuildMenus().catch((error) => console.warn("The context menu could not be built:", error));
}

api.runtime.onInstalled.addListener((details) => {
  initializeExtension();
  if (details.reason === "install" || details.reason === "update") {
    addSiteScriptsToOpenTabs().catch((error) => console.warn("The site scripts could not be added to open tabs:", error));
  }
  if (details.reason === "install") {
    api.permissions.contains({ origins: ALL_SITES }).then((granted) => {
      if (!granted) return api.tabs.create({ url: api.runtime.getURL("welcome.html") });
    }).catch(() => {});
  }
});

api.runtime.onStartup.addListener(() => {
  disconnectHost(api);
  initializeExtension();
});

// MARK: The reaction bar on every site

/** Adds the bar to the tabs already open, which a script registered now does not reach. X has its own. */
async function addReactionBarToOpenTabs() {
  const tabs = await api.tabs.query({ url: ALL_SITES });
  await Promise.all(
    tabs
      .filter((tab) => !isXPageAddress(tab.url))
      .map((tab) => api.scripting.executeScript({ target: { tabId: tab.id }, files: REACTION_BAR_SCRIPT.js }).catch(() => {})),
  );
}

/** Whether a registration names exactly the files a script now has, in their order. */
function hasSameFiles(registered, wanted) {
  return Array.isArray(registered) && registered.length === wanted.length && wanted.every((file, index) => registered[index] === file);
}

/**
 * Registers the bar's script on every site while the person wants it and has let the
 * extension read them, and removes it otherwise. Returns whether it is registered.
 */
async function applyReactionBar() {
  const [granted, stored, registered] = await Promise.all([
    api.permissions.contains({ origins: ALL_SITES }),
    api.storage.local.get(REACTION_BAR_SETTING_KEY),
    api.scripting.getRegisteredContentScripts({ ids: [REACTION_BAR_SCRIPT.id] }),
  ]);
  const wanted = granted && isReactionBarWanted(stored[REACTION_BAR_SETTING_KEY]);
  // A registration made by an earlier version names the files that version had: one
  // that lacks a file the bar now needs would run the bar without it on every page.
  const isAsWanted = registered.length > 0 && hasSameFiles(registered[0].js, REACTION_BAR_SCRIPT.js);
  if (wanted && !isAsWanted) {
    if (registered.length > 0) await api.scripting.unregisterContentScripts({ ids: [REACTION_BAR_SCRIPT.id] });
    await api.scripting.registerContentScripts([REACTION_BAR_SCRIPT]);
    await addReactionBarToOpenTabs();
  } else if (!wanted && registered.length > 0) {
    await api.scripting.unregisterContentScripts({ ids: [REACTION_BAR_SCRIPT.id] });
  }
  return wanted;
}

// Each change reads and writes the registration whole, so no two may interleave.
let reactionBarChange = Promise.resolve();

function syncReactionBar() {
  reactionBarChange = reactionBarChange.then(applyReactionBar, applyReactionBar);
  return reactionBarChange.catch((error) => console.warn("The reaction bar could not be registered:", error));
}

api.permissions.onAdded.addListener(syncReactionBar);
api.permissions.onRemoved.addListener(syncReactionBar);
api.storage.onChanged.addListener((changes, area) => {
  if (area === "local" && REACTION_BAR_SETTING_KEY in changes) syncReactionBar();
});

// MARK: Where copies come from

/** Whether the application was last heard to note where the clipboard's contents came from. */
async function isNotingClipboardOriginNow() {
  return isNotingClipboardOrigin((await api.storage.local.get(CLIPBOARD_ORIGIN_SETTING_KEY))[CLIPBOARD_ORIGIN_SETTING_KEY]);
}

/**
 * Registers the script that tells of copies while the application was last heard to
 * note where the clipboard came from, on the sites the extension may read, and removes
 * it otherwise. A page opened before keeps its script; what such a page tells is not
 * passed on (see `reportPageCopy`). Returns whether it is registered.
 */
async function applyPageCopyScript() {
  const [readsEverySite, noting, registered] = await Promise.all([
    api.permissions.contains({ origins: ALL_SITES }),
    isNotingClipboardOriginNow(),
    api.scripting.getRegisteredContentScripts({ ids: [PAGE_COPY_SCRIPT_IDENTIFIER] }),
  ]);
  const script = pageCopyScript(readsEverySite, api.runtime.getManifest());
  const sites = registered[0]?.matches ?? null;
  const isAsWanted =
    sites !== null &&
    sites.length === script.matches.length &&
    script.matches.every((each) => sites.includes(each)) &&
    hasSameFiles(registered[0].js, script.js);
  if (noting && !isAsWanted) {
    if (sites !== null) await api.scripting.unregisterContentScripts({ ids: [script.id] });
    await api.scripting.registerContentScripts([script]);
    // A script registered now does not reach the tabs already open.
    const tabs = await api.tabs.query({ url: script.matches });
    await Promise.all(
      tabs
        .filter((tab) => !tab.discarded)
        .map((tab) => api.scripting.executeScript({ target: { tabId: tab.id }, files: script.js }).catch(() => {})),
    );
  } else if (!noting && sites !== null) {
    await api.scripting.unregisterContentScripts({ ids: [script.id] });
  }
  return noting;
}

// Each change reads and writes the registration whole, so no two may interleave.
let pageCopyScriptChange = Promise.resolve();

function syncPageCopyScript() {
  pageCopyScriptChange = pageCopyScriptChange.then(applyPageCopyScript, applyPageCopyScript);
  return pageCopyScriptChange.catch((error) => console.warn("The script that tells of copies could not be registered:", error));
}

api.permissions.onAdded.addListener(syncPageCopyScript);
api.permissions.onRemoved.addListener(syncPageCopyScript);
api.storage.onChanged.addListener((changes, area) => {
  if (area === "local" && CLIPBOARD_ORIGIN_SETTING_KEY in changes) syncPageCopyScript();
});

/**
 * Tells the application of a copy made on a page: where and when, and never what. Only
 * while the application was last heard to note where the clipboard came from, and
 * never from a private window. The application has the last word: it refuses while
 * its setting is off, and its reply, as every reply, brings the stored copy up to date.
 */
async function reportPageCopy(message, tab) {
  if (tab.incognito || !(await isNotingClipboardOriginNow())) return;
  const request = noteCopyRequest(tab, message);
  if (request) await sendToHost(api, request);
}

// MARK: The count of posts seen

// Each step on the count reads and writes the whole of it, so no two may interleave.
let counting = Promise.resolve();

function serially(step) {
  counting = counting.then(step, step);
  return counting;
}

/** Whether the application was last heard to count posts seen. */
async function isCountingNow() {
  return isCounting((await api.storage.local.get(POSTS_SEEN_SETTING_KEY))[POSTS_SEEN_SETTING_KEY]);
}

/**
 * Changes the count kept for the session with `update`, a function of the count and
 * today, and has what it counted sent a while later. Nothing is counted from a private
 * window, or while the application was last heard not to count.
 */
function noteCounted(tab, update) {
  return serially(async () => {
    if (tab.incognito || !(await isCountingNow())) return;
    const stored = (await api.storage.session.get(SEEN_COUNT_KEY))[SEEN_COUNT_KEY];
    const next = update(stored, dayOf(new Date())).state;
    await api.storage.session.set({ [SEEN_COUNT_KEY]: next });
    if (hasPending(next) && !(await api.alarms.get(COUNT_SEND_ALARM_NAME))) {
      await api.alarms.create(COUNT_SEND_ALARM_NAME, { delayInMinutes: COUNT_SEND_DELAY_IN_MINUTES });
    }
  });
}

/**
 * Sends the application every count not yet sent in one batched `count-seen` message.
 * A count it could not be reached for waits for the next time; one it refuses, its
 * count being off, is dropped.
 */
function sendCounts() {
  return trackInFlight(
    serially(async () => {
      const stored = (await api.storage.session.get(SEEN_COUNT_KEY))[SEEN_COUNT_KEY];
      if (!stored) return;
      const entries = pendingCountEntries(stored);
      const batch = pendingBatchRequest(stored);
      if (!batch) return;
      const reply = await sendToHost(api, batch);
      if (reply.notConnected) {
        await api.alarms.create(COUNT_SEND_ALARM_NAME, { delayInMinutes: COUNT_SEND_DELAY_IN_MINUTES });
        return;
      }
      const current = (await api.storage.session.get(SEEN_COUNT_KEY))[SEEN_COUNT_KEY];
      if (current) {
        await api.storage.session.set({ [SEEN_COUNT_KEY]: withoutSent(current, entries) });
      }
    }),
  );
}

api.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === COUNT_SEND_ALARM_NAME) return sendCounts();
  if (alarm.name === RETRY_ALARM_NAME) return rebuildMenus();
  if (alarm.name === UPDATE_CHECK_ALARM_NAME) return reloadIfNewerOnDisk();
  if (alarm.name === REACTIONS_CHECK_ALARM_NAME) return checkReactions();
});

api.runtime.onMessage.addListener((message) => {
  if (message?.type !== CONNECTED_MESSAGE_TYPE) return;
  isShowingRetryItem().then((showing) => (showing ? rebuildMenus() : rebuildMenusIfChanged(message)));
});

/** Saves what a reaction's menu item was clicked on, and shows what came of it. */
async function saveFromMenuClick(info, tab, target) {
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
  const reply = await sendToHostAndSyncMenus(request);
  await showOutcome(reply, menu.name, tab);
}

/** A post's record from X's embedding service, or null when it cannot be read. */
async function fetchPost(postIdentifier) {
  try {
    const response = await fetch(syndicationAddress(postIdentifier), { credentials: "omit", cache: "no-store" });
    return response.ok ? await response.json() : null;
  } catch {
    return null;
  }
}

/**
 * Saves what a page's reaction bar describes, and answers the bar with the reply,
 * whether the content itself was stored (`complete`), and what to say. On X an image
 * or video is found as X serves it; elsewhere each is saved by the address the page
 * gave, as from the browser's menu.
 */
async function saveFromMediaBar(message, tab) {
  const subject = message.media;
  const menuName = REACTION_BAR_MENUS[subject?.kind] ?? "image";
  if (typeof message.reaction !== "string" || !message.reaction) {
    return { ok: false, error: "No reaction was chosen, so nothing was saved." };
  }
  let request;
  if (isXPageAddress(tab?.url) && (subject?.kind === "image" || subject?.kind === "video")) {
    const resolved = await resolveMediaAddress(subject, fetchPost);
    if (resolved.failure) {
      await showOutcome(resolved.failure, menuName, tab);
      return resolved.failure;
    }
    request = saveRequestForMedia(tab, message.reaction, subject.kind, resolved.address);
  } else {
    request = saveRequestForSubject(tab, message.reaction, subject);
    if (!request) {
      await showOutcome(NOTHING_TO_SAVE_REPLY, menuName, tab);
      return NOTHING_TO_SAVE_REPLY;
    }
  }
  const reply = await sendToHostAndSyncMenus(request);
  await showOutcome(reply, menuName, tab);
  const storedAs = saveMenu(menuName).storedAs;
  const complete = reply.ok && (storedAs === undefined || reply.saved === storedAs);
  return { ...reply, complete, title: outcomeTitle(reply, menuName) };
}

/**
 * The pictures and videos a page's script described of what a reaction was given to,
 * as addresses the application can fetch, `{ kind, url }`. On X each is found as the
 * reaction bar finds it: a picture at the size it was posted, and a video's file from
 * X's embedding service, asked once for each post; one that cannot be found is left
 * out. Elsewhere a picture is named by its address, and the application judges it.
 */
async function copiesDescribed(message) {
  if (!message.given || !Array.isArray(message.media)) return [];
  const onX = externalReaction(message.externalReaction)?.site === "X";
  const posts = new Map();
  const fetchPostOnce = (identifier) => {
    if (!posts.has(identifier)) posts.set(identifier, fetchPost(identifier));
    return posts.get(identifier);
  };
  const copies = [];
  for (const media of message.media.slice(0, MAXIMUM_COPY_COUNT)) {
    if (onX) {
      const resolved = await resolveMediaAddress(media, fetchPostOnce);
      if (resolved.address) copies.push({ kind: media.kind, url: resolved.address });
    } else if (media?.kind === "image" && isWebAddress(media.address)) {
      copies.push({ kind: "image", url: media.address });
    }
  }
  return copies;
}

/**
 * Reports an external reaction a page's script noticed to the application, and shows
 * what came of it on the toolbar button. The page's script reports only while the
 * application was last heard to record the reaction; this looks again, since a page
 * opened before the record was turned off still holds the script, and never reports
 * from a private window. The application has the last word: it refuses what its
 * setting has turned off, and its reply, as every reply, brings the stored copy up to date.
 */
async function reportExternalReaction(message, tab) {
  if (tab.incognito) return { ok: false, error: "Nothing is recorded in a private window." };
  const stored = await api.storage.local.get(EXTERNAL_REACTIONS_SETTING_KEY);
  if (!isRecorded(stored[EXTERNAL_REACTIONS_SETTING_KEY], message.externalReaction)) {
    return { ok: false, error: "The record of that reaction is turned off in the application, so nothing was recorded." };
  }
  const request = externalReactionRequest(tab, message, await copiesDescribed(message));
  if (!request) return { ok: false, error: "The page named nothing to record." };
  const reply = await sendToHostAndSyncMenus(request);
  await showOutcomeTitle(reply, externalReactionOutcomeTitle(reply, message), tab);
  return reply;
}

/** Fetches reactions and live layout/settings for `mediaBar.js`, reusing session cache when unchanged. */
async function reactionsForMediaBar() {
  const cached = (await api.storage.session.get(CACHED_REACTIONS_KEY))[CACHED_REACTIONS_KEY];
  const known =
    Array.isArray(cached?.reactions) && cached.reactions.length > 0 && typeof cached.revision === "string"
      ? cached.revision
      : null;
  const reply = await sendToHostAndSyncMenus(listReactionsRequest(known));
  if (reply.ok && Array.isArray(reply.reactions) && reply.reactions.length > 0) {
    await api.storage.session.set({
      [CACHED_REACTIONS_KEY]: { reactions: reply.reactions, revision: reply.state?.revision ?? null },
    });
    return reply;
  }
  if (!reply.ok || Array.isArray(reply.reactions)) return reply;
  if (known && reply.state?.revision === known) return { ...reply, reactions: cached.reactions };
  const full = await sendToHostAndSyncMenus(listReactionsRequest());
  if (full.ok && Array.isArray(full.reactions) && full.reactions.length > 0) {
    await api.storage.session.set({
      [CACHED_REACTIONS_KEY]: { reactions: full.reactions, revision: full.state?.revision ?? null },
    });
  }
  return full;
}

api.runtime.onMessage.addListener((message, sender, sendResponse) => {
  // Only this extension's own scripts, running in a tab, send these.
  if (sender.id !== api.runtime.id || !sender.tab) return;
  if (message?.type === EXTERNAL_REACTION_MESSAGE_TYPE) {
    trackInFlight(reportExternalReaction(message, sender.tab).then(sendResponse, () => sendResponse({ ok: false })));
    return true;
  }
  if (message?.type === PAGE_COPY_MESSAGE_TYPE) {
    reportPageCopy(message, sender.tab).then(
      () => sendResponse({ ok: true }),
      () => sendResponse({ ok: false }),
    );
    return true;
  }
  if (message?.type === POSTS_SEEN_MESSAGE_TYPE) {
    noteCounted(sender.tab, (state, day) => noteSeen(state, day, message.site, message.addresses)).then(
      () => sendResponse({ ok: true }),
      () => sendResponse({ ok: false }),
    );
    return true;
  }
  if (message?.type === REACTION_COUNTED_MESSAGE_TYPE) {
    noteCounted(sender.tab, (state, day) => noteReaction(state, day, message.externalReaction, message.address, message.given === true)).then(
      () => sendResponse({ ok: true }),
      () => sendResponse({ ok: false }),
    );
    return true;
  }
  if (message?.type === RECORDED_CHECK_MESSAGE_TYPE) {
    // The reply itself is what brings the stored copy of the setting up to date.
    listReactionsIfChanged().then(
      () => sendResponse({ ok: true }),
      () => sendResponse({ ok: false }),
    );
    return true;
  }
  if (message?.type === MEDIA_BAR_REACTIONS_MESSAGE_TYPE) {
    reactionsForMediaBar().then(sendResponse, () => sendResponse({ ok: false }));
    return true;
  }
  if (message?.type === MEDIA_BAR_SAVE_MESSAGE_TYPE) {
    trackInFlight(saveFromMediaBar(message, sender.tab).then(sendResponse, () => sendResponse({ ok: false })));
    return true;
  }
});

api.contextMenus.onClicked.addListener(async (info, tab) => {
  if (info.menuItemId === RETRY_MENU_ID) {
    await rebuildMenus();
    return;
  }
  const target = menuItemTarget(info.menuItemId);
  if (!target) return;
  await trackInFlight(saveFromMenuClick(info, tab, target));
});
