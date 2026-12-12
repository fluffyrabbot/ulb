// SPDX-License-Identifier: MIT

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import vm from "node:vm";
import { setImmediate } from "node:timers/promises";

import {
  CAPTURE_BAR_SCRIPTS,
  ALL_SITES_ACCESS_KEY,
  CAPTURE_BAR_SETTING_KEY,
  CLIPBOARD_ORIGIN_SETTING_KEY,
  COUNT_SEND_ALARM_NAME,
  EXTERNAL_REACTIONS_SETTING_KEY,
  HOST_SETTINGS_MESSAGE_TYPE,
  OPEN_CAPTURE_BAR_COMMAND,
  POSTS_SEEN_SETTING_KEY,
  RETRY_ALARM_NAME,
  menuItemId,
  setCaptureBarConfigurationRequest,
  setNotingClipboardOriginRequest,
} from "../BrowserExtension/protocol.js";
import { SEEN_COUNT_KEY, pendingCountEntries } from "../BrowserExtension/seenCount.js";
import { KEPT_MESSAGE, PENDING_REACTIONS_ALARM_NAME, PENDING_REACTIONS_KEY } from "../BrowserExtension/pendingReactions.js";

const extension = new URL("../BrowserExtension/", import.meta.url);
const manifest = JSON.parse(await readFile(new URL("manifest.json", extension), "utf8"));
const loadScript = (file) => readFile(new URL(file, extension), "utf8");
const page = { id: 1, url: "https://example.com/article", title: "An article" };
const reaction = { id: "like", title: "Like", symbol: "👍" };
const deferred = () => Promise.withResolvers();
let nextWorker = 0;

function event() {
  const listeners = new Set();
  return {
    listeners,
    addListener: (listener) => listeners.add(listener),
    removeListener: (listener) => listeners.delete(listener),
    dispatch: (...args) => Promise.all([...listeners].map((listener) => listener(...args))),
  };
}

async function loadWorker(t, { stored = {}, send, tab = page, broadAccess = true, failedMenuItem, alarms = {} } = {}) {
  const requests = [];
  const menu = new Map();
  const session = {};
  const registered = new Map();
  const onChanged = event();
  let access = broadAccess;
  const area = (values, name) => ({
    async get(keys) {
      return Object.fromEntries([keys].flat().map((key) => [key, structuredClone(values[key])]));
    },
    async set(updates) {
      const changes = Object.fromEntries(Object.entries(updates).map(([key, value]) => [
        key, { oldValue: values[key], newValue: value },
      ]));
      Object.assign(values, structuredClone(updates));
      if (name === "local") void onChanged.dispatch(changes, name);
    },
    async remove(keys) {
      for (const key of [keys].flat()) delete values[key];
    },
  });
  const runtime = {
    id: "test-extension",
    getManifest: () => manifest,
    getURL: (path) => `chrome-extension://test-extension/${path}`,
    onInstalled: event(),
    onStartup: event(),
    onMessage: event(),
    async sendNativeMessage(_host, request) {
      requests.push(request);
      return send ? send(request) : { ok: true };
    },
  };
  const api = {
    runtime,
    action: { setBadgeBackgroundColor: assert.fail },
    storage: { local: area(stored, "local"), session: area(session, "session"), onChanged },
    permissions: {
      contains: async () => access,
      onAdded: event(),
      onRemoved: event(),
    },
    scripting: {
      getRegisteredContentScripts: async ({ ids }) => ids.flatMap((id) => registered.has(id) ? [registered.get(id)] : []),
      registerContentScripts: async (scripts) => scripts.forEach((script) => registered.set(script.id, script)),
      unregisterContentScripts: async ({ ids }) => ids.forEach((id) => registered.delete(id)),
    },
    tabs: { query: async ({ active } = {}) => active ? [tab] : [] },
    alarms: {
      onAlarm: event(),
      get: async (name) => alarms[name],
      clear: async (name) => Object.hasOwn(alarms, name) && delete alarms[name],
      create: async (name, options) => { alarms[name] = options; },
    },
    contextMenus: {
      onClicked: event(),
      removeAll: async () => menu.clear(),
      create(item, done) {
        if (item.id === failedMenuItem) runtime.lastError = { message: "Menu item rejected" };
        else menu.set(item.id, item);
        done();
        delete runtime.lastError;
      },
    },
    commands: { onCommand: event() },
  };
  t.mock.method(console, "warn", () => {});
  globalThis.chrome = api;
  t.after(() => { delete globalThis.chrome; });
  await import(`../BrowserExtension/background.js?worker=${nextWorker++}`);

  function message(value, sender = { tab }) {
    return new Promise((resolve) => {
      for (const listener of runtime.onMessage.listeners) listener(value, { id: runtime.id, ...sender }, resolve);
    });
  }
  function settings(request, path = "popup.html") {
    return message({ type: HOST_SETTINGS_MESSAGE_TYPE, request }, { url: runtime.getURL(path) });
  }
  function fireAlarm(name) {
    if (alarms[name]?.delayInMinutes !== undefined) delete alarms[name];
    return api.alarms.onAlarm.dispatch({ name });
  }
  return { api, alarms, fireAlarm, menu, message, requests, session, settings, stored, setAccess: (value) => { access = value; } };
}

test("a context menu cannot save from a private tab", async (t) => {
  const worker = await loadWorker(t);
  const click = { menuItemId: menuItemId("page", reaction.id), pageUrl: page.url };
  await worker.api.contextMenus.onClicked.dispatch(click, { ...page, incognito: true });
  assert.deepEqual(worker.requests, []);
  await worker.api.contextMenus.onClicked.dispatch(click, page);
  assert.ok(worker.requests.some((request) => request.action === "save"));
});

test("a late capture save cannot overwrite a newer clipboard opt-out", async (t) => {
  const saveStarted = deferred();
  const saveReply = deferred();
  const stored = { [CLIPBOARD_ORIGIN_SETTING_KEY]: true };
  const worker = await loadWorker(t, {
    stored,
    send(request) {
      if (request.action === "save") {
        saveStarted.resolve();
        return saveReply.promise;
      }
      assert.equal(request.action, "set-noting-clipboard-origin");
      return { ok: true, state: { notesClipboardOrigin: false } };
    },
  });
  const save = worker.message({ type: "capture-bar-save", version: manifest.version, reaction: "like", candidate: { kind: "page" } });
  await saveStarted.promise;
  assert.equal((await worker.settings(setNotingClipboardOriginRequest(false))).ok, true);
  saveReply.resolve({ ok: true, saved: "link", state: { notesClipboardOrigin: true } });
  assert.equal((await save).ok, true);
  assert.equal(stored[CLIPBOARD_ORIGIN_SETTING_KEY], false);
});

test("authoritative refresh waits for the settings mutation and only changed values are mirrored", async (t) => {
  const mutationStarted = deferred();
  const mutation = deferred();
  const worker = await loadWorker(t, {
    send(request) {
      if (request.action === "set-noting-clipboard-origin") {
        mutationStarted.resolve();
        return mutation.promise;
      }
      return { ok: true, reactions: [], state: { revision: "empty", notesClipboardOrigin: false } };
    },
  });
  const writes = t.mock.method(worker.api.storage.local, "set");
  const change = worker.settings(setNotingClipboardOriginRequest(false));
  const refresh = worker.settings({ version: 2, action: "list-reactions" });
  await mutationStarted.promise;
  assert.deepEqual(worker.requests.map(({ action }) => action), ["set-noting-clipboard-origin"]);
  mutation.resolve({ ok: true, state: { notesClipboardOrigin: false } });
  await Promise.all([change, refresh]);
  assert.deepEqual(worker.requests.map(({ action }) => action), ["set-noting-clipboard-origin", "list-reactions"]);
  assert.deepEqual(writes.mock.calls.map(({ arguments: values }) => values[0]), [{ [CLIPBOARD_ORIGIN_SETTING_KEY]: false }]);
});

test("the worker refuses stale copy listeners after narrower scope, permission removal, or clipboard opt-out", async (t) => {
  const worker = await loadWorker(t, { stored: { [CLIPBOARD_ORIGIN_SETTING_KEY]: true } });
  const copy = { type: "page-copy", time: 1 };
  const integrated = { tab: { ...page, url: "https://x.com/home" } };
  await worker.message(copy);
  await worker.api.storage.local.set({ [CAPTURE_BAR_SETTING_KEY]: { siteScope: "integrated-sites-only" } });
  await worker.message(copy);
  await worker.message(copy, integrated);
  await worker.api.storage.local.set({ [CAPTURE_BAR_SETTING_KEY]: { siteScope: "disabled" } });
  await worker.message(copy, integrated);
  await worker.api.storage.local.set({ [CAPTURE_BAR_SETTING_KEY]: { siteScope: "all-sites" } });
  worker.setAccess(false);
  await worker.message(copy);
  await worker.api.storage.local.set({ [CLIPBOARD_ORIGIN_SETTING_KEY]: false });
  await worker.message(copy, integrated);
  assert.deepEqual(worker.requests.map(({ action, pageURL, pageTitle }) => [action, pageURL, pageTitle]), [
    ["note-copy", page.url, page.title],
    ["note-copy", integrated.tab.url, page.title],
  ]);
});

test("a Discord DM tab cannot report a guild reaction when DM recording is off", async (t) => {
  const tab = { ...page, url: "https://discord.com/channels/@me/22222222222222222" };
  const worker = await loadWorker(t, { tab, stored: { [EXTERNAL_REACTIONS_SETTING_KEY]: { "discord-save": true } } });
  const reply = await worker.message({
    type: "external-reaction", externalReaction: "discord-save", given: true,
    address: "https://discord.com/channels/11111111111111111/33333333333333333/44444444444444444",
  });
  assert.equal(reply.ok, false);
  assert.deepEqual(worker.requests, []);
});

test("a like given while the application cannot be reached is kept and recorded once it can be", async (t) => {
  let reachable = false;
  const worker = await loadWorker(t, {
    tab: { ...page, url: "https://bsky.app/" },
    stored: { [EXTERNAL_REACTIONS_SETTING_KEY]: { "bluesky-like": true } },
    send(request) {
      if (!reachable) throw new Error("Specified native messaging host not found.");
      return request.action === "record-external-reaction" ? { ok: true, saved: "post" } : { ok: true };
    },
  });
  const like = (number, given = true, extra = {}) => worker.message({
    type: "external-reaction", externalReaction: "bluesky-like", given,
    address: `https://bsky.app/profile/alice.bsky.social/post/3k${number}`, ...extra,
  });

  const kept = await like(1);
  assert.equal(kept.ok, false);
  assert.equal(kept.kept, true);
  assert.equal(kept.error, KEPT_MESSAGE);
  await like(2);
  await like(2, false);
  // An archive run's reaction is not kept: the run stops, and is run again.
  await like(3, true, { silent: true });
  assert.deepEqual(worker.stored[PENDING_REACTIONS_KEY].map(({ request }) => [request.url.slice(-3), request.action]), [
    ["3k1", "record-external-reaction"],
    ["3k2", "withdraw-external-reaction"],
  ]);
  assert.ok(worker.alarms[PENDING_REACTIONS_ALARM_NAME]);

  // Still unreachable when the alarm fires: nothing is lost, and it is tried again.
  await worker.fireAlarm(PENDING_REACTIONS_ALARM_NAME);
  assert.equal(worker.stored[PENDING_REACTIONS_KEY].length, 2);
  assert.ok(worker.alarms[PENDING_REACTIONS_ALARM_NAME]);

  reachable = true;
  worker.requests.length = 0;
  await worker.fireAlarm(PENDING_REACTIONS_ALARM_NAME);
  assert.deepEqual(worker.requests.filter(({ url }) => url).map(({ url, action }) => [url.slice(-3), action]), [
    ["3k1", "record-external-reaction"],
    ["3k2", "withdraw-external-reaction"],
  ]);
  assert.deepEqual(worker.stored[PENDING_REACTIONS_KEY], []);
});

test("the next like the application takes sends what was kept, and replaces what was kept of its own post", async (t) => {
  let reachable = false;
  const worker = await loadWorker(t, {
    tab: { ...page, url: "https://bsky.app/" },
    stored: { [EXTERNAL_REACTIONS_SETTING_KEY]: { "bluesky-like": true } },
    send(request) {
      if (!reachable) throw new Error("Specified native messaging host not found.");
      return { ok: true, saved: "post" };
    },
  });
  const like = (number, given = true) => worker.message({
    type: "external-reaction", externalReaction: "bluesky-like", given,
    address: `https://bsky.app/profile/alice.bsky.social/post/3k${number}`,
  });
  await like(1);
  await like(2);
  reachable = true;
  worker.requests.length = 0;
  assert.equal((await like(2, false)).ok, true);
  for (let turn = 0; turn < 20 && worker.stored[PENDING_REACTIONS_KEY].length > 0; turn += 1) await setImmediate();
  assert.deepEqual(worker.requests.filter(({ url }) => url).map(({ url, action }) => [url.slice(-3), action]), [
    ["3k2", "withdraw-external-reaction"],
    ["3k1", "record-external-reaction"],
  ]);
  assert.deepEqual(worker.stored[PENDING_REACTIONS_KEY], []);
});

test("X withdrawal waits for the same subject's media resolution and native acknowledgement", async (t) => {
  const fetching = deferred();
  const syndication = deferred();
  const recording = deferred();
  const recordReply = deferred();
  t.mock.method(globalThis, "fetch", (address) => {
    assert.equal(new URL(address).searchParams.get("id"), "123");
    fetching.resolve();
    return syndication.promise;
  });
  const worker = await loadWorker(t, {
    tab: { ...page, url: "https://x.com/home" },
    stored: { [EXTERNAL_REACTIONS_SETTING_KEY]: { "x-like": true } },
    send(request) {
      if (request.action === "record-external-reaction") {
        recording.resolve();
        return recordReply.promise;
      }
      return { ok: true };
    },
  });
  const base = { type: "external-reaction", externalReaction: "x-like" };
  const record = worker.message({
    ...base, given: true, address: "https://x.com/author/status/123",
    media: [{ kind: "video", post: "123", poster: "https://pbs.twimg.com/media/photo.jpg" }],
  });
  const withdraw = worker.message({ ...base, given: false, address: "https://mobile.twitter.com/i/web/status/123?s=20#details" });
  await fetching.promise;
  assert.equal((await worker.message({ ...base, given: false, address: "https://x.com/other/status/456" })).ok, true);
  assert.deepEqual(worker.requests.map(({ url }) => url), ["https://x.com/other/status/456"]);
  syndication.resolve({ ok: false });
  await recording.promise;
  assert.deepEqual(worker.requests.map(({ action }) => action), ["withdraw-external-reaction", "record-external-reaction"]);
  recordReply.resolve({ ok: true });
  await Promise.all([record, withdraw]);
  assert.deepEqual(worker.requests.map(({ action }) => action), [
    "withdraw-external-reaction", "record-external-reaction", "withdraw-external-reaction",
  ]);
});

for (const { name, reply, title, retry, revision } of [
  { name: "reachable host with no reactions", reply: { ok: true, reactions: [], state: { revision: "empty" } }, title: /has no reactions/, retry: false, revision: "empty" },
  { name: "reachable host with an application error", reply: { ok: false, error: "Store unavailable" }, title: /could not load reactions/, retry: false },
  { name: "disconnected host", reply: { ok: false, notConnected: true }, title: /not connected/, retry: true },
]) {
  test(`menu handles a ${name}`, async (t) => {
    const worker = await loadWorker(t, { alarms: { [RETRY_ALARM_NAME]: { periodInMinutes: 0.5 } }, send: () => reply });
    await worker.fireAlarm(RETRY_ALARM_NAME);
    assert.match([...worker.menu.values()][0].title, title);
    assert.equal(Boolean(worker.alarms[RETRY_ALARM_NAME]), retry);
    assert.equal(worker.session.menuRevision, revision);
    assert.deepEqual(worker.session.cachedReactions?.reactions, reply.reactions);
  });
}

test("partial context menu installation reports the error and invalidates the previous revision", async (t) => {
  let revision = "previous";
  const worker = await loadWorker(t, {
    send: () => ({ ok: true, reactions: revision === "previous" ? [] : [reaction], state: { revision } }),
    failedMenuItem: "save:image:like",
  });
  await worker.fireAlarm(RETRY_ALARM_NAME);
  assert.equal(worker.session.menuRevision, "previous");
  revision = "new";
  await worker.fireAlarm(RETRY_ALARM_NAME);
  assert.ok(worker.menu.size > 0);
  assert.equal(worker.session.menuRevision, undefined);
  assert.equal(worker.session.cachedReactions, undefined);
  assert.match(console.warn.mock.calls.at(-1).arguments[1].message, /Menu item rejected/);
});

for (const outcome of ["acknowledgement", "application error", "host missing", "timeout", "disconnect"]) {
  test(`seen-count flush handles ${outcome}`, async (t) => {
    const dispatch = deferred();
    const answer = deferred();
    let attempts = 0;
    const worker = await loadWorker(t, {
      tab: { ...page, url: "https://x.com/home" },
      stored: { [POSTS_SEEN_SETTING_KEY]: true },
      send(request) {
        if (request.action !== "count-seen") return { ok: true };
        attempts += 1;
        dispatch.resolve();
        return answer.promise;
      },
    });
    await worker.message({ type: "posts-seen", site: "x", addresses: ["https://x.com/a/status/1"] });
    if (outcome === "timeout") t.mock.timers.enable({ apis: ["setTimeout"] });
    const flushing = worker.fireAlarm(COUNT_SEND_ALARM_NAME);
    await dispatch.promise;
    const sent = worker.requests[0].counts;
    assert.deepEqual(worker.session[SEEN_COUNT_KEY].inFlightUnknown, [sent]);
    if (outcome === "timeout") t.mock.timers.tick(20_000);
    else if (outcome === "disconnect") answer.reject(new Error("Native host has exited."));
    else if (outcome === "host missing") answer.reject(new Error("Specified native messaging host not found."));
    else answer.resolve({ ok: outcome === "acknowledgement" });
    await flushing;

    let state = worker.session[SEEN_COUNT_KEY];
    if (outcome === "application error" || outcome === "host missing") {
      assert.deepEqual(pendingCountEntries(state), sent);
      assert.deepEqual(state.inFlightUnknown, []);
      assert.deepEqual(worker.alarms[COUNT_SEND_ALARM_NAME], { delayInMinutes: 0.5 });
      await worker.fireAlarm(COUNT_SEND_ALARM_NAME);
      assert.equal(attempts, 2);
      state = worker.session[SEEN_COUNT_KEY];
      assert.deepEqual(pendingCountEntries(state), sent);
    } else {
      assert.deepEqual(pendingCountEntries(state), []);
      assert.deepEqual(state.inFlightUnknown, outcome === "acknowledgement" ? [] : [sent]);
      await worker.fireAlarm(COUNT_SEND_ALARM_NAME);
      assert.equal(attempts, 1);
    }
    assert.equal(worker.alarms[COUNT_SEND_ALARM_NAME], undefined);
  });
}

test("welcome reports the browser grant separately and keeps retry available after host refusal", async (t) => {
  let granted = false;
  let refuse = true;
  const stored = { [CAPTURE_BAR_SETTING_KEY]: { siteScope: "integrated-sites-only" } };
  const worker = await loadWorker(t, {
    stored,
    send: () => refuse
      ? { ok: false, error: "The setting could not be saved.", state: { captureBar: { siteScope: "all-sites" } } }
      : { ok: true, state: { captureBar: { siteScope: "all-sites" } } },
  });
  worker.api.runtime.sendMessage = ({ request }) => worker.settings(request, "welcome.html");
  worker.api.permissions.request = async () => { granted = true; return granted; };
  worker.api.permissions.contains = async () => granted;
  const elements = new Map(["choices", "status", "allow", "decline"].map((id) => [id, {
    hidden: false,
    addEventListener(_type, listener) { this.click = listener; },
  }]));
  globalThis.document = { getElementById: (id) => elements.get(id) };
  t.after(() => { delete globalThis.document; });
  await import("../BrowserExtension/welcome.js");
  assert.equal(granted, false);
  await elements.get("allow").click({ isTrusted: true });
  assert.equal(granted, true);
  assert.equal(elements.get("choices").hidden, false);
  assert.equal(elements.get("allow").disabled, false);
  assert.match(elements.get("status").textContent, /Browser access granted.*The setting could not be saved/);
  assert.equal(stored[CAPTURE_BAR_SETTING_KEY].siteScope, "integrated-sites-only");
  assert.deepEqual(worker.requests, [setCaptureBarConfigurationRequest({ siteScope: "all-sites" })]);

  refuse = false;
  await elements.get("allow").click({ isTrusted: true });
  assert.equal(elements.get("choices").hidden, true);
  assert.match(elements.get("status").textContent, /application enabled the capture bar/);
  assert.equal(stored[CAPTURE_BAR_SETTING_KEY].siteScope, "all-sites");
});

class DocumentElement {
  children = [];
  dataset = {};
  style = {};
  classList = { toggle() {} };

  append(...children) {
    for (const child of children) child.parent = this;
    this.children.push(...children);
  }
  replaceChildren() { this.children = []; }
  attachShadow() { return new DocumentElement(); }
  remove() { this.parent.children = this.parent.children.filter((child) => child !== this); }
  setAttribute() {}
  addEventListener() {}
  querySelectorAll() { return []; }
  focus() {}
  getBoundingClientRect() { return { width: 100, height: 100 }; }
}

function eventTarget() {
  const events = new Map();
  const of = (type) => {
    if (!events.has(type)) events.set(type, event());
    return events.get(type);
  };
  return {
    of,
    addEventListener: (type, listener) => of(type).addListener(listener),
    removeEventListener: (type, listener) => of(type).removeListener(listener),
  };
}

async function extensionDocument(worker, address = page.url) {
  const location = new URL(address);
  const window = eventTarget();
  const document = {
    ...eventTarget(),
    contentType: "text/html",
    documentElement: Object.assign(new DocumentElement(), { clientWidth: 320, clientHeight: 600 }),
    createElement: () => new DocumentElement(),
  };
  const onMessage = event();
  const context = vm.createContext({
    URL, location, window, document, HTMLElement: DocumentElement, performance, setTimeout, clearTimeout,
    chrome: {
      storage: worker.api.storage,
      runtime: {
        id: worker.api.runtime.id, getManifest: worker.api.runtime.getManifest, onMessage,
        sendMessage: (message) => worker.message(message, { tab: { ...page, url: address } }),
      },
    },
  });
  const candidate = { id: "page", kind: "page", family: "page", label: "Page" };
  let pointerReads = 0;
  const runFiles = async (files) => {
    for (const file of files) {
      if (file === "captureDetectors.js") {
        context.universalLikeButtonCaptureDetectors = {
          resolveCandidates() { pointerReads += 1; return [candidate]; },
          resolveKeyboardCandidates() { return { candidates: [candidate], x: 100, y: 100 }; },
        };
      } else {
        vm.runInContext(await loadScript(file), context);
      }
    }
  };
  const sendMessage = (_tabId, message) => {
    if (!onMessage.listeners.size) throw new Error("Receiving end does not exist");
    return new Promise((resolve) => {
      for (const listener of onMessage.listeners) listener(message, { id: worker.api.runtime.id }, resolve);
    });
  };
  const barCount = () => document.documentElement.children.length;
  const rightClick = () => window.of("contextmenu").dispatch({ isTrusted: true, composedPath: () => [], clientX: 140, clientY: 140 });
  const copy = (isTrusted) => document.of("copy").dispatch({ isTrusted });
  return { context, document, window, runFiles, sendMessage, barCount, rightClick, copy, pointerReads: () => pointerReads };
}

test("an open document removes its pointer and copy listeners when scope narrows", async (t) => {
  const worker = await loadWorker(t, {
    stored: { [ALL_SITES_ACCESS_KEY]: true, [CLIPBOARD_ORIGIN_SETTING_KEY]: true },
    send: () => ({ ok: true, reactions: [reaction], state: { revision: "ready" } }),
  });
  const page = await extensionDocument(worker);
  await page.runFiles([...CAPTURE_BAR_SCRIPTS, "pageCopy.js"]);
  await setImmediate();
  await page.copy(false);
  assert.equal(worker.requests.length, 0);
  const staleCopy = [...page.document.of("copy").listeners][0];
  const staleRightClick = [...page.window.of("contextmenu").listeners][0];
  assert.equal(typeof staleCopy, "function");
  await page.rightClick();
  assert.equal(page.barCount(), 1);
  await worker.api.storage.local.set({ [CAPTURE_BAR_SETTING_KEY]: { siteScope: "integrated-sites-only" } });
  assert.equal(page.barCount(), 0);
  assert.equal(page.window.of("contextmenu").listeners.size, 0);
  assert.equal(page.document.of("copy").listeners.size, 0);
  assert.equal(page.document.of("cut").listeners.size, 0);
  staleCopy({ isTrusted: true });
  staleRightClick({ isTrusted: true, composedPath: () => [] });
  assert.equal(page.pointerReads(), 1);
  assert.equal(worker.requests.some((request) => request.action === "note-copy"), false);
  await worker.api.storage.local.set({ [CAPTURE_BAR_SETTING_KEY]: { siteScope: "all-sites" } });
  assert.equal(page.window.of("contextmenu").listeners.size, 1);
  assert.equal(page.document.of("copy").listeners.size, 1);
  await worker.api.storage.local.set({ [ALL_SITES_ACCESS_KEY]: false });
  assert.equal(page.window.of("contextmenu").listeners.size, 0);
  assert.equal(page.document.of("copy").listeners.size, 0);
});

for (const scope of ["integrated-sites-only", "disabled"]) {
  test(`the activeTab shortcut opens once without installing pointer capture under ${scope}`, async (t) => {
    const worker = await loadWorker(t, {
      stored: { [ALL_SITES_ACCESS_KEY]: true, [CAPTURE_BAR_SETTING_KEY]: { siteScope: scope } },
      send: () => ({ ok: true, reactions: [reaction], state: { revision: "ready" } }),
    });
    const page = await extensionDocument(worker);
    worker.api.tabs.sendMessage = page.sendMessage;
    worker.api.scripting.executeScript = async ({ func, files }) => {
      if (func) vm.runInContext(`(${func})()`, page.context);
      if (files) {
        assert.deepEqual(files, CAPTURE_BAR_SCRIPTS);
        await page.runFiles(files);
      }
    };
    await worker.api.commands.onCommand.dispatch(OPEN_CAPTURE_BAR_COMMAND);
    assert.equal(page.barCount(), 1);
    assert.equal(page.window.of("contextmenu").listeners.size, 0);
    await page.window.of("keydown").dispatch({ isTrusted: true, key: "Escape" });
    assert.equal(page.barCount(), 0);
    await page.rightClick();
    assert.equal(page.barCount(), 0);
    assert.equal(page.pointerReads(), 0);

    await worker.api.storage.local.set({ [CAPTURE_BAR_SETTING_KEY]: { siteScope: "all-sites" } });
    assert.equal(page.window.of("contextmenu").listeners.size, 0);
    await page.runFiles(["captureBar.js"]);
    assert.equal(page.window.of("contextmenu").listeners.size, 1);
  });
}
