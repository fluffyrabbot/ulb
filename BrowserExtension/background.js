// MV3 service worker: manages the context menu, dispatches saves and external-reaction
// events to the native messaging host, synchronizes optional content scripts, and flushes
// batched daily post counts when enabled.

import { disconnectHost } from "./hostClient.js";
import { imageBehindLink } from "./imageBehindLink.js";
import {
  ALL_SITES,
  CLIPBOARD_ORIGIN_SETTING_KEY,
  CONNECTED_MESSAGE_TYPE,
  COUNT_SEND_ALARM_NAME,
  COUNT_SEND_DELAY_IN_MINUTES,
  EXTERNAL_REACTIONS_SETTING_KEY,
  EXTERNAL_REACTION_MESSAGE_TYPE,
  MAXIMUM_COPY_COUNT,
  MEDIA_BAR_REACTIONS_MESSAGE_TYPE,
  MEDIA_BAR_SAVE_MESSAGE_TYPE,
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
  RECORDED_CHECK_MESSAGE_TYPE,
  RETRY_ALARM_NAME,
  RETRY_MENU_ID,
  RETRY_PERIOD_IN_MINUTES,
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

const MENU_REVISION_KEY = "menuRevision";
const CACHED_REACTIONS_KEY = "cachedReactions";

/** Serializes async operations so concurrent state/registration updates never interleave. */
function createSerialQueue() {
  let tail = Promise.resolve();
  return (step) => {
    tail = tail.then(step, step);
    return tail;
  };
}

let savesInFlight = 0;

async function trackInFlight(promise) {
  savesInFlight += 1;
  try {
    return await promise;
  } finally {
    savesInFlight -= 1;
  }
}

async function menuRevision() {
  return (await api.storage.session.get(MENU_REVISION_KEY))[MENU_REVISION_KEY] ?? null;
}

/** Sends `request` to the native host and updates context menus if the reaction revision changed. */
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
  return new Promise((resolve) => {
    api.contextMenus.create(properties, () => {
      void api.runtime.lastError;
      resolve();
    });
  });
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

const runMenuRebuild = createSerialQueue();

function rebuildMenus(existingReply = null) {
  return runMenuRebuild(() => buildMenus(existingReply));
}

async function rebuildMenusIfChanged(reply) {
  const revision = reply?.state?.revision;
  if (typeof revision !== "string") return;
  if (revision !== (await menuRevision())) {
    await rebuildMenus(Array.isArray(reply.reactions) ? reply : null);
  }
}

async function listReactionsIfChanged() {
  const known = await menuRevision();
  return sendToHostAndSyncMenus(listReactionsRequest(known));
}

function showOutcome(reply, menuName, tab) {
  return showOutcomeTitle(reply, outcomeTitle(reply, menuName), tab);
}

const outcomeTimers = new Map();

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

/** Starts the unpacked-extension manifest watcher only in development (`Load unpacked`). */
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

async function reloadIfNewerOnDisk() {
  if (!api.management?.getSelf) return;
  try {
    const [self, response, popups] = await Promise.all([
      api.management.getSelf(),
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
    console.warn("Unpacked update check failed:", error);
  }
}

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
  scheduleUpdateCheck().catch((error) => console.warn("Update check was not started:", error));
  syncReactionBar();
  syncPageCopyScript();
  rebuildMenus().catch((error) => console.warn("The context menu could not be built:", error));
}

api.runtime.onInstalled.addListener((details) => {
  initializeExtension();
  if (details.reason === "install" || details.reason === "update") {
    addSiteScriptsToOpenTabs().catch((error) => console.warn("Site scripts could not be added to open tabs:", error));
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

// MARK: Reaction bar on every site

async function addReactionBarToOpenTabs() {
  const tabs = await api.tabs.query({ url: ALL_SITES });
  await Promise.all(
    tabs
      .filter((tab) => !tab.incognito && !isXPageAddress(tab.url))
      .map((tab) => api.scripting.executeScript({ target: { tabId: tab.id }, files: REACTION_BAR_SCRIPT.js }).catch(() => {})),
  );
}

function hasSameFiles(registered, wanted) {
  return Array.isArray(registered) && registered.length === wanted.length && wanted.every((file, index) => registered[index] === file);
}

async function applyReactionBar() {
  const [granted, stored, registered] = await Promise.all([
    api.permissions.contains({ origins: ALL_SITES }),
    api.storage.local.get(REACTION_BAR_SETTING_KEY),
    api.scripting.getRegisteredContentScripts({ ids: [REACTION_BAR_SCRIPT.id] }),
  ]);
  const wanted = granted && isReactionBarWanted(stored[REACTION_BAR_SETTING_KEY]);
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

const runReactionBarSync = createSerialQueue();

function syncReactionBar() {
  return runReactionBarSync(applyReactionBar).catch((error) => console.warn("The reaction bar could not be registered:", error));
}

api.permissions.onAdded.addListener(syncReactionBar);
api.permissions.onRemoved.addListener(syncReactionBar);

// MARK: Clipboard origin attribution

async function isNotingClipboardOriginNow() {
  return isNotingClipboardOrigin((await api.storage.local.get(CLIPBOARD_ORIGIN_SETTING_KEY))[CLIPBOARD_ORIGIN_SETTING_KEY]);
}

async function applyPageCopyScript() {
  const [granted, stored, noting, registered] = await Promise.all([
    api.permissions.contains({ origins: ALL_SITES }),
    api.storage.local.get(REACTION_BAR_SETTING_KEY),
    isNotingClipboardOriginNow(),
    api.scripting.getRegisteredContentScripts({ ids: [PAGE_COPY_SCRIPT_IDENTIFIER] }),
  ]);
  const everySiteEnabled = granted && isReactionBarWanted(stored[REACTION_BAR_SETTING_KEY]);
  const script = pageCopyScript(everySiteEnabled, api.runtime.getManifest());
  const sites = registered[0]?.matches ?? null;
  const isAsWanted =
    sites !== null &&
    sites.length === script.matches.length &&
    script.matches.every((each) => sites.includes(each)) &&
    hasSameFiles(registered[0].js, script.js);
  if (noting && !isAsWanted) {
    if (sites !== null) await api.scripting.unregisterContentScripts({ ids: [script.id] });
    await api.scripting.registerContentScripts([script]);
    const tabs = await api.tabs.query({ url: script.matches });
    await Promise.all(
      tabs
        .filter((tab) => !tab.discarded && !tab.incognito)
        .map((tab) => api.scripting.executeScript({ target: { tabId: tab.id }, files: script.js }).catch(() => {})),
    );
  } else if (!noting && sites !== null) {
    await api.scripting.unregisterContentScripts({ ids: [script.id] });
  }
  return noting;
}

const runPageCopySync = createSerialQueue();

function syncPageCopyScript() {
  return runPageCopySync(applyPageCopyScript).catch((error) => console.warn("The page-copy script could not be registered:", error));
}

api.permissions.onAdded.addListener(syncPageCopyScript);
api.permissions.onRemoved.addListener(syncPageCopyScript);
api.storage.onChanged.addListener((changes, area) => {
  if (area !== "local") return;
  if (REACTION_BAR_SETTING_KEY in changes) {
    syncReactionBar();
    syncPageCopyScript();
  }
  if (CLIPBOARD_ORIGIN_SETTING_KEY in changes) {
    syncPageCopyScript();
  }
});

async function reportPageCopy(message, tab) {
  if (tab.incognito || !(await isNotingClipboardOriginNow())) return;
  const request = noteCopyRequest(tab, message);
  if (request) await sendToHost(api, request);
}

// MARK: Daily post counts

const runCountStep = createSerialQueue();

async function isCountingNow() {
  return isCounting((await api.storage.local.get(POSTS_SEEN_SETTING_KEY))[POSTS_SEEN_SETTING_KEY]);
}

function noteCounted(tab, update) {
  return runCountStep(async () => {
    if (tab.incognito || !(await isCountingNow())) return;
    const stored = (await api.storage.session.get(SEEN_COUNT_KEY))[SEEN_COUNT_KEY];
    const next = update(stored, dayOf(new Date())).state;
    await api.storage.session.set({ [SEEN_COUNT_KEY]: next });
    if (hasPending(next) && !(await api.alarms.get(COUNT_SEND_ALARM_NAME))) {
      await api.alarms.create(COUNT_SEND_ALARM_NAME, { delayInMinutes: COUNT_SEND_DELAY_IN_MINUTES });
    }
  });
}

function sendCounts() {
  return trackInFlight(
    runCountStep(async () => {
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
});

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

async function fetchPost(postIdentifier) {
  try {
    const response = await fetch(syndicationAddress(postIdentifier), { credentials: "omit", cache: "no-store" });
    return response.ok ? await response.json() : null;
  } catch {
    return null;
  }
}

async function saveFromMediaBar(message, tab) {
  if (tab?.incognito) return { ok: false, error: "Nothing is saved in a private window." };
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

async function reactionsForMediaBar(tab) {
  if (tab?.incognito) return { ok: false, error: "Nothing is saved in a private window." };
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
  if (sender.id !== api.runtime.id) return;
  if (message?.type === CONNECTED_MESSAGE_TYPE) {
    menuRevision().then((revision) => (revision === null ? rebuildMenus() : rebuildMenusIfChanged(message)));
    return;
  }
  if (!sender.tab) return;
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
    listReactionsIfChanged().then(
      () => sendResponse({ ok: true }),
      () => sendResponse({ ok: false }),
    );
    return true;
  }
  if (message?.type === MEDIA_BAR_REACTIONS_MESSAGE_TYPE) {
    reactionsForMediaBar(sender.tab).then(sendResponse, () => sendResponse({ ok: false }));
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
