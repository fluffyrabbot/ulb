// SPDX-License-Identifier: MIT
// MV3 service worker: manages the context menu, dispatches saves and external-reaction
// events to the native messaging host, synchronizes optional content scripts against the
// unified `CaptureBarConfiguration`, and flushes batched daily post counts when enabled.

import { disconnectHost } from "./hostClient.js";
import { imageBehindLink } from "./imageBehindLink.js";
import {
  ALL_SITES,
  CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE,
  CAPTURE_BAR_INJECTION_FILES,
  CAPTURE_BAR_MENUS,
  CAPTURE_BAR_OPEN_KEYBOARD_MESSAGE_TYPE,
  CAPTURE_BAR_REACTIONS_MESSAGE_TYPE,
  CAPTURE_BAR_SAVE_MESSAGE_TYPE,
  CAPTURE_BAR_SCRIPT_IDENTIFIER,
  CAPTURE_BAR_SETTING_KEY,
  CLIPBOARD_ORIGIN_SETTING_KEY,
  CONNECTED_MESSAGE_TYPE,
  COUNT_SEND_ALARM_NAME,
  COUNT_SEND_DELAY_IN_MINUTES,
  EXTERNAL_REACTIONS_SETTING_KEY,
  EXTERNAL_REACTION_MESSAGE_TYPE,
  MAXIMUM_COPY_COUNT,
  validInternalMessage,
  NOTHING_TO_SAVE_REPLY,
  ANOTHER_VERSION_REPLY,
  isFromAnotherVersion,
  NO_IMAGE_BEHIND_LINK_REPLY,
  OPEN_CAPTURE_BAR_COMMAND,
  PAGE_COPY_MESSAGE_TYPE,
  PAGE_COPY_SCRIPT_IDENTIFIER,
  POSTS_SEEN_MESSAGE_TYPE,
  POSTS_SEEN_SETTING_KEY,
  REACTION_COUNTED_MESSAGE_TYPE,
  RECORDED_CHECK_MESSAGE_TYPE,
  RETRY_ALARM_NAME,
  RETRY_MENU_ID,
  RETRY_PERIOD_IN_MINUTES,
  bundledSiteMatches,
  captureBarScript,
  externalReaction,
  externalReactionOutcomeTitle,
  externalReactionRequest,
  isCounting,
  isNotingClipboardOrigin,
  isRecorded,
  isWebAddress,
  listReactionsRequest,
  menuDefinitions,
  menuItemTarget,
  normalizeCaptureBarConfiguration,
  normalizeHost,
  noteCopyRequest,
  outcomeTitle,
  pageCopyScript,
  pageNotReadableReply,
  retryMenuDefinition,
  saveMenu,
  saveRequestForCandidate,
  saveRequestFromMenuClick,
  sendToHost,
  setCaptureBarConfigurationRequest,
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
  isXMediaAddress,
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

const DEFAULT_ACTION_TITLE = "React to this page";
const ALL_SITES_ACCESS_BADGE_TEXT = "?";
const ALL_SITES_ACCESS_BADGE_COLOR = "#d97706";
const ALL_SITES_ACCESS_ACTION_TITLE = "Universal Like Button — open to grant browser access for all sites";

let allSitesPermissionNeeded = false;

async function syncPermissionBadge(granted, config) {
  allSitesPermissionNeeded = !granted && config.siteScope === "all-sites";
  if (!api.action?.setBadgeText || !api.action?.setTitle) return;
  try {
    if (allSitesPermissionNeeded) {
      await api.action.setBadgeBackgroundColor?.({ color: ALL_SITES_ACCESS_BADGE_COLOR });
      await api.action.setBadgeText({ text: ALL_SITES_ACCESS_BADGE_TEXT });
      await api.action.setTitle({ title: ALL_SITES_ACCESS_ACTION_TITLE });
    } else {
      await api.action.setBadgeText({ text: "" });
      await api.action.setTitle({ title: DEFAULT_ACTION_TITLE });
    }
  } catch {
    // Ignore when action API is unavailable in restricted contexts.
  }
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
    if (tabId === undefined && allSitesPermissionNeeded) {
      Promise.resolve(api.action.setBadgeBackgroundColor?.({ color: ALL_SITES_ACCESS_BADGE_COLOR })).catch(() => {});
      Promise.resolve(api.action.setBadgeText({ text: ALL_SITES_ACCESS_BADGE_TEXT })).catch(() => {});
      Promise.resolve(api.action.setTitle({ title: ALL_SITES_ACCESS_ACTION_TITLE })).catch(() => {});
      return;
    }
    Promise.resolve(api.action.setBadgeText({ text: "", tabId })).catch(() => {});
    Promise.resolve(api.action.setTitle({ title: DEFAULT_ACTION_TITLE, tabId })).catch(() => {});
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

function initializeExtension({ reinjectOpenTabs = false } = {}) {
  scheduleUpdateCheck().catch((error) => console.warn("Update check was not started:", error));
  syncCaptureBar({ reinjectOpenTabs });
  syncPageCopyScript();
  rebuildMenus().catch((error) => console.warn("The context menu could not be built:", error));
}

api.runtime.onInstalled.addListener((details) => {
  const reinjectOpenTabs = details.reason === "install" || details.reason === "update";
  initializeExtension({ reinjectOpenTabs });
  if (reinjectOpenTabs) {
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

// MARK: Pointer capture bar on every site

function matchesPattern(url, pattern) {
  if (!isWebAddress(url)) return false;
  const parsed = new URL(url);
  const match = /^(https?|\*):\/\/(\*\.)?([^/]+)\/\*$/i.exec(pattern);
  if (!match) return false;
  const [, scheme, wildcard, host] = match;
  if (scheme !== "*" && parsed.protocol !== `${scheme.toLowerCase()}:`) return false;
  const targetHost = parsed.hostname.toLowerCase();
  const patternHost = host.toLowerCase();
  if (wildcard) return targetHost === patternHost || targetHost.endsWith(`.${patternHost}`);
  return targetHost === patternHost;
}

async function addCaptureBarToOpenTabs(script) {
  const bundledPatterns = bundledSiteMatches(api.runtime.getManifest());
  const tabs = await api.tabs.query({ url: ALL_SITES });
  await Promise.all(
    tabs
      .filter((tab) => !tab.discarded && !tab.incognito && !bundledPatterns.some((pattern) => matchesPattern(tab.url, pattern)))
      .map((tab) => api.scripting.executeScript({ target: { tabId: tab.id }, files: script.js }).catch(() => {})),
  );
}

function hasSameStrings(actual, expected) {
  return Array.isArray(actual) && actual.length === expected.length && expected.every((item, index) => actual[index] === item);
}

async function storedCaptureBarConfig() {
  const stored = await api.storage.local.get(CAPTURE_BAR_SETTING_KEY);
  return normalizeCaptureBarConfiguration(stored[CAPTURE_BAR_SETTING_KEY]);
}

async function applyCaptureBar({ reinjectOpenTabs = false } = {}) {
  const manifest = api.runtime.getManifest();
  const script = captureBarScript(manifest);
  const [granted, config, registered] = await Promise.all([
    api.permissions.contains({ origins: ALL_SITES }),
    storedCaptureBarConfig(),
    api.scripting.getRegisteredContentScripts({ ids: [CAPTURE_BAR_SCRIPT_IDENTIFIER] }),
  ]);
  const wanted = granted && config.siteScope === "all-sites";
  const isAsWanted =
    registered.length > 0 &&
    hasSameStrings(registered[0].js, script.js) &&
    hasSameStrings(registered[0].excludeMatches ?? [], script.excludeMatches);
  if (wanted && !isAsWanted) {
    if (registered.length > 0) await api.scripting.unregisterContentScripts({ ids: [CAPTURE_BAR_SCRIPT_IDENTIFIER] });
    await api.scripting.registerContentScripts([script]);
    await addCaptureBarToOpenTabs(script);
  } else if (wanted && reinjectOpenTabs) {
    await addCaptureBarToOpenTabs(script);
  } else if (!wanted && registered.length > 0) {
    await api.scripting.unregisterContentScripts({ ids: [CAPTURE_BAR_SCRIPT_IDENTIFIER] });
  }
  await syncPermissionBadge(granted, config);
  return wanted;
}

const runCaptureBarSync = createSerialQueue();

function syncCaptureBar(options = {}) {
  return runCaptureBarSync(() => applyCaptureBar(options)).catch((error) => console.warn("The capture bar could not be registered:", error));
}

api.permissions.onAdded.addListener(() => syncCaptureBar());
api.permissions.onRemoved.addListener(() => syncCaptureBar());

// MARK: Clipboard origin attribution

async function isNotingClipboardOriginNow() {
  return isNotingClipboardOrigin((await api.storage.local.get(CLIPBOARD_ORIGIN_SETTING_KEY))[CLIPBOARD_ORIGIN_SETTING_KEY]);
}

async function applyPageCopyScript() {
  const [granted, config, noting, registered] = await Promise.all([
    api.permissions.contains({ origins: ALL_SITES }),
    storedCaptureBarConfig(),
    isNotingClipboardOriginNow(),
    api.scripting.getRegisteredContentScripts({ ids: [PAGE_COPY_SCRIPT_IDENTIFIER] }),
  ]);
  const everySiteEnabled = granted && config.siteScope === "all-sites";
  const script = pageCopyScript(everySiteEnabled, api.runtime.getManifest());
  const sites = registered[0]?.matches ?? null;
  const isAsWanted =
    sites !== null &&
    sites.length === script.matches.length &&
    script.matches.every((each) => sites.includes(each)) &&
    hasSameStrings(registered[0].js, script.js);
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
  if (Object.hasOwn(changes, CAPTURE_BAR_SETTING_KEY)) {
    syncCaptureBar();
    syncPageCopyScript();
  }
  if (Object.hasOwn(changes, CLIPBOARD_ORIGIN_SETTING_KEY)) {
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
    const response = await fetch(syndicationAddress(postIdentifier), { credentials: "omit", cache: "no-store", redirect: "error" });
    return response.ok ? await response.json() : null;
  } catch {
    return null;
  }
}

/** Resolves site-specific media descriptors (e.g. X original images and syndication MP4s). */
async function resolveMediaList(mediaList, onX) {
  if (!Array.isArray(mediaList) || mediaList.length === 0) return [];
  const posts = new Map();
  const fetchPostOnce = (identifier) => {
    if (!posts.has(identifier)) posts.set(identifier, fetchPost(identifier));
    return posts.get(identifier);
  };
  const copies = [];
  for (const media of mediaList.slice(0, MAXIMUM_COPY_COUNT)) {
    if (onX) {
      const resolved = await resolveMediaAddress(media, fetchPostOnce);
      if (resolved.address) copies.push({ kind: media.kind, url: resolved.address });
    } else if ((media?.kind === "image" || media?.kind === "video") && isWebAddress(media.address)) {
      copies.push({ kind: media.kind, url: media.address });
    }
  }
  return copies;
}

async function saveFromCaptureBar(message, tab) {
  if (tab?.incognito) return { ok: false, error: "Nothing is saved in a private window." };
  const candidate = message.candidate;
  const menuName = CAPTURE_BAR_MENUS[candidate?.kind] ?? "image";
  if (typeof message.reaction !== "string" || !message.reaction) {
    return { ok: false, error: "No reaction was chosen, so nothing was saved." };
  }

  let resolved = null;
  const onX = isXPageAddress(tab?.url);
  if (candidate?.kind === "video" && candidate.videoDescriptor) {
    const mediaResult = await resolveMediaAddress(candidate.videoDescriptor, fetchPost);
    if (mediaResult.failure) {
      await showOutcome(mediaResult.failure, menuName, tab);
      return mediaResult.failure;
    }
    resolved = { address: mediaResult.address };
  } else if (candidate?.kind === "image" && onX && isXMediaAddress(candidate.address)) {
    const mediaResult = await resolveMediaAddress({ kind: "image", address: candidate.address }, fetchPost);
    if (mediaResult.failure) {
      await showOutcome(mediaResult.failure, menuName, tab);
      return mediaResult.failure;
    }
    resolved = { address: mediaResult.address };
  } else if (candidate?.kind === "post") {
    resolved = { media: await resolveMediaList(candidate.media, onX) };
  }

  const request = saveRequestForCandidate(tab, message.reaction, candidate, resolved);
  if (!request) {
    await showOutcome(NOTHING_TO_SAVE_REPLY, menuName, tab);
    return NOTHING_TO_SAVE_REPLY;
  }
  const reply = await sendToHostAndSyncMenus(request);
  await showOutcome(reply, menuName, tab);
  const storedAs = saveMenu(menuName)?.storedAs;
  const complete = reply.ok && (storedAs === undefined || reply.saved === storedAs);
  return { ...reply, complete, title: outcomeTitle(reply, menuName) };
}

async function hideCaptureBarHost(message, tab) {
  if (tab?.incognito) return { ok: false, error: "Nothing is changed in a private window." };
  const host = normalizeHost(message?.host);
  if (!host) return { ok: false, error: "The host name is not valid." };
  const reply = await sendToHostAndSyncMenus(setCaptureBarConfigurationRequest({ hostRule: { host, policy: "excluded" } }));
  if (reply.notConnected) {
    const current = await storedCaptureBarConfig();
    const updated = normalizeCaptureBarConfiguration({
      ...current,
      hostRules: { ...current.hostRules, [host]: "excluded" },
    });
    await api.storage.local.set({ [CAPTURE_BAR_SETTING_KEY]: updated });
  }
  return reply;
}

async function copiesDescribed(message) {
  if (!message.given || !Array.isArray(message.media)) return [];
  const onX = externalReaction(message.externalReaction)?.site === "X";
  return resolveMediaList(message.media, onX);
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

async function reactionsForCaptureBar(tab) {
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

function stripReplyDetail(reply) {
  if (!reply || typeof reply !== "object" || !Object.hasOwn(reply, "detail")) return reply;
  const { detail: _, ...safe } = reply;
  return safe;
}

api.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (!api.runtime.id || sender?.id !== api.runtime.id) return;
  if (sender?.tab?.incognito) {
    if (message?.type === EXTERNAL_REACTION_MESSAGE_TYPE) {
      sendResponse({ ok: false, error: "Nothing is recorded from a private window." });
    } else if (message?.type === CAPTURE_BAR_REACTIONS_MESSAGE_TYPE || message?.type === CAPTURE_BAR_SAVE_MESSAGE_TYPE) {
      sendResponse({ ok: false, error: "Nothing is saved in a private window." });
    } else {
      sendResponse({ ok: false });
    }
    return false;
  }
  if (sender?.tab && isFromAnotherVersion(message, api.runtime)) {
    sendResponse(ANOTHER_VERSION_REPLY);
    return false;
  }
  if (!validInternalMessage(message, sender, api.runtime)) {
    sendResponse({ ok: false });
    return false;
  }
  if (message.type === CONNECTED_MESSAGE_TYPE) {
    menuRevision().then((revision) => (revision === null ? rebuildMenus() : rebuildMenusIfChanged(message)));
    return;
  }
  if (message?.type === EXTERNAL_REACTION_MESSAGE_TYPE) {
    trackInFlight(reportExternalReaction(message, sender.tab).then(stripReplyDetail).then(sendResponse, () => sendResponse({ ok: false })));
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
  if (message?.type === CAPTURE_BAR_REACTIONS_MESSAGE_TYPE) {
    reactionsForCaptureBar(sender.tab).then(stripReplyDetail).then(sendResponse, () => sendResponse({ ok: false }));
    return true;
  }
  if (message?.type === CAPTURE_BAR_SAVE_MESSAGE_TYPE) {
    trackInFlight(saveFromCaptureBar(message, sender.tab).then(stripReplyDetail).then(sendResponse, () => sendResponse({ ok: false })));
    return true;
  }
  if (message?.type === CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE) {
    hideCaptureBarHost(message, sender.tab).then(stripReplyDetail).then(sendResponse, () => sendResponse({ ok: false }));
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

/** Opens the pointer capture bar in `tab` via keyboard shortcut, injecting on demand via `activeTab` when absent. */
async function openCaptureBarInTab(tab) {
  if (!tab?.id || tab.incognito || !isWebAddress(tab.url)) return { ok: false };
  const openMessage = { type: CAPTURE_BAR_OPEN_KEYBOARD_MESSAGE_TYPE };
  try {
    const reply = await api.tabs.sendMessage(tab.id, openMessage);
    if (reply?.ok) return reply;
  } catch {
    // Content script is not yet injected in this tab; inject on demand using temporary `activeTab` permission.
  }
  try {
    await api.scripting.executeScript({
      target: { tabId: tab.id },
      files: CAPTURE_BAR_INJECTION_FILES,
    });
    return (await api.tabs.sendMessage(tab.id, openMessage)) ?? { ok: false };
  } catch (error) {
    console.warn("Could not open keyboard capture bar:", error);
    return { ok: false };
  }
}

api.commands?.onCommand?.addListener(async (command) => {
  if (command !== OPEN_CAPTURE_BAR_COMMAND) return;
  try {
    const [tab] = await api.tabs.query({ active: true, currentWindow: true });
    await openCaptureBarInTab(tab);
  } catch (error) {
    console.warn("Keyboard capture bar command failed:", error);
  }
});
