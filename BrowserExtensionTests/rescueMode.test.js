// SPDX-License-Identifier: MIT
// Unit tests for Pro-gated Scroll Rescue (`rescueMode.js`), URL target detection,
// subject-key matching (including Bluesky DID ↔ handle parity), and internal message validation.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";
import vm from "node:vm";

import {
  BACKLOG_RESCUE_AVAILABLE_KEY,
  EXTERNAL_REACTION_MESSAGE_TYPE,
  RESCUE_LIST_KEYS_MESSAGE_TYPE,
  detectBacklogRescueTarget,
  externalReactionRequest,
  externalSubjectKey,
  listExternalKeysRequest,
  subjectIdentity,
  validInternalMessage,
} from "../BrowserExtension/protocol.js";
import { readManifest, repositoryDirectory } from "../TestSupport/index.mjs";

test("detectBacklogRescueTarget recognizes supported backlog pages and ignores feeds", () => {
  assert.deepEqual(detectBacklogRescueTarget("https://x.com/i/bookmarks"), {
    site: "x", externalReaction: "x-bookmark", label: "X Bookmarks",
  });
  assert.deepEqual(detectBacklogRescueTarget("https://x.com/octocat/likes"), {
    site: "x", externalReaction: "x-like", label: "X Likes",
  });
  assert.equal(detectBacklogRescueTarget("https://x.com/home"), null);
  assert.equal(detectBacklogRescueTarget("https://x.com/i/likes"), null);

  assert.deepEqual(detectBacklogRescueTarget("https://bsky.app/saved"), {
    site: "bluesky", externalReaction: "bluesky-save", label: "Bluesky Saved",
  });
  assert.deepEqual(detectBacklogRescueTarget("https://bsky.app/profile/alice.bsky.social/likes"), {
    site: "bluesky", externalReaction: "bluesky-like", label: "Bluesky Likes",
  });
  assert.equal(detectBacklogRescueTarget("https://bsky.app/profile/alice.bsky.social"), null);

  assert.deepEqual(detectBacklogRescueTarget("https://www.reddit.com/user/alice/saved/"), {
    site: "reddit", externalReaction: "reddit-save", label: "Reddit Saved",
  });
  assert.deepEqual(detectBacklogRescueTarget("https://old.reddit.com/u/alice/upvoted"), {
    site: "reddit", externalReaction: "reddit-upvote", label: "Reddit Upvoted",
  });
  assert.equal(detectBacklogRescueTarget("https://www.reddit.com/r/swift/"), null);
});

test("externalSubjectKey matches Swift ExternalSiteDescriptor keys across X, Bluesky, and Reddit", () => {
  assert.equal(externalSubjectKey("x-bookmark", "https://x.com/NASA/status/2123520987698270687"), "2123520987698270687");
  assert.equal(externalSubjectKey("x-like", "https://x.com/i/web/status/999"), "999");
  assert.equal(externalSubjectKey("bluesky-save", "https://bsky.app/profile/Alice.Bsky.Social/post/3k2abc"), "alice.bsky.social/3k2abc");
  assert.equal(externalSubjectKey("bluesky-like", "https://bsky.app/profile/did:plc:AbC123/post/3k2abc"), "did:plc:AbC123/3k2abc");
  assert.equal(externalSubjectKey("reddit-save", "https://old.reddit.com/r/swift/comments/1ABC2D/post_title/"), "1abc2d");
});

test("subjects are told apart as the shared rules say, as Swift tells them", async () => {
  const rules = JSON.parse(await readFile(path.join(repositoryDirectory, "TestSupport", "subjectRules.json"), "utf8"));
  assert.ok(rules.cases.length > 0);
  for (const rule of rules.cases) {
    if (rule.address) assert.equal(externalSubjectKey(rule.externalReaction, rule.address), rule.key, rule.address);
    assert.equal(subjectIdentity(rule.externalReaction, rule.key), rule.identity, rule.key);
  }
});

test("internal message validator enforces site scope for rescue-list-keys and postedAt/silent bounds", async () => {
  const manifest = await readManifest();
  const runtime = {
    id: "ext-id",
    getManifest: () => manifest,
    getURL: (file) => `chrome-extension://ext-id/${file}`,
  };
  const xTab = { url: "https://x.com/i/bookmarks", incognito: false };
  const redditTab = { url: "https://www.reddit.com/user/alice/saved", incognito: false };

  assert.equal(
    validInternalMessage({ type: RESCUE_LIST_KEYS_MESSAGE_TYPE, externalReaction: "x-bookmark" }, { id: "ext-id", tab: xTab, frameId: 0 }, runtime),
    true,
  );
  assert.equal(
    validInternalMessage({ type: RESCUE_LIST_KEYS_MESSAGE_TYPE, externalReaction: "x-bookmark", cursor: "did:plc:abc/3k2" }, { id: "ext-id", tab: xTab, frameId: 0 }, runtime),
    true,
  );
  assert.equal(
    validInternalMessage({ type: RESCUE_LIST_KEYS_MESSAGE_TYPE, externalReaction: "x-bookmark", cursor: "c".repeat(513) }, { id: "ext-id", tab: xTab, frameId: 0 }, runtime),
    false,
  );
  // Cross-site request refused.
  assert.equal(
    validInternalMessage({ type: RESCUE_LIST_KEYS_MESSAGE_TYPE, externalReaction: "x-bookmark" }, { id: "ext-id", tab: redditTab, frameId: 0 }, runtime),
    false,
  );
  // Incognito refused.
  assert.equal(
    validInternalMessage({ type: RESCUE_LIST_KEYS_MESSAGE_TYPE, externalReaction: "x-bookmark" }, { id: "ext-id", tab: { ...xTab, incognito: true }, frameId: 0 }, runtime),
    false,
  );

  // Valid silent + postedAt external reaction accepted and forwarded cleanly to wire request.
  const rescueMessage = {
    type: EXTERNAL_REACTION_MESSAGE_TYPE,
    externalReaction: "x-bookmark",
    given: true,
    address: "https://x.com/NASA/status/42",
    title: "NASA on X",
    postedAt: 1_750_000_000_000,
    silent: true,
  };
  assert.equal(validInternalMessage(rescueMessage, { id: "ext-id", tab: xTab, frameId: 0 }, runtime), true);
  assert.deepEqual(externalReactionRequest({ url: xTab.url, title: "Bookmarks" }, rescueMessage, []), {
    version: 2,
    action: "record-external-reaction",
    externalReaction: "x-bookmark",
    url: "https://x.com/NASA/status/42",
    pageURL: "https://x.com/i/bookmarks",
    pageTitle: "Bookmarks",
    title: "NASA on X",
    postedAt: 1_750_000_000_000,
    silent: true,
  });

  // Invalid postedAt rejected.
  assert.equal(
    validInternalMessage({ ...rescueMessage, postedAt: -5 }, { id: "ext-id", tab: xTab, frameId: 0 }, runtime),
    false,
  );
  assert.equal(listExternalKeysRequest("not-a-reaction"), null);
});

test("rescueMode.js stays inert when unlicensed and deduplicates Bluesky DID/handle keys when Pro is active", async () => {
  const commonSource = await readFile(path.join(repositoryDirectory, "BrowserExtension", "siteScriptCommon.js"), "utf8");
  const rescueSource = await readFile(path.join(repositoryDirectory, "BrowserExtension", "rescueMode.js"), "utf8");

  function createMinimalSandbox({ url, backlogRescueAvailable, sendMessage }) {
    const appended = [];
    const storageListeners = [];
    const runtimeListeners = [];
    const windowListeners = new Map();

    const makeElement = (tag) => {
      const attrs = new Map();
      const children = [];
      const listeners = new Map();
      const element = {
        tagName: tag.toUpperCase(),
        className: "",
        textContent: "",
        style: { cssText: "" },
        children,
        setAttribute(k, v) { attrs.set(k, String(v)); },
        getAttribute(k) { return attrs.get(k) ?? null; },
        append(...nodes) { children.push(...nodes); },
        addEventListener(type, fn) { listeners.set(type, fn); },
        querySelector(sel) {
          if (sel === ".card") return children.find((c) => c.className === "card") ?? null;
          return null;
        },
        attachShadow() {
          const shadow = makeElement("shadow");
          element.shadowRoot = shadow;
          return shadow;
        },
        remove() {
          const idx = appended.indexOf(element);
          if (idx >= 0) appended.splice(idx, 1);
        },
      };
      return element;
    };

    const document = {
      documentElement: {
        append(node) { appended.push(node); },
      },
      body: {},
      createElement: makeElement,
      createTreeWalker() {
        let index = 0;
        const nodes = context.__posts ?? [];
        return {
          nextNode() {
            return index < nodes.length ? nodes[index++] : null;
          },
        };
      },
    };

    const parsed = new URL(url);
    const context = {
      __posts: [],
      URL,
      NodeFilter: { SHOW_ELEMENT: 1 },
      setTimeout,
      clearTimeout,
      setInterval,
      clearInterval,
      location: { href: parsed.href, origin: parsed.origin, pathname: parsed.pathname },
      document,
      window: null,
      globalThis: null,
      chrome: {
        runtime: {
          id: "ext-test",
          getManifest: () => ({ version: "1.0.0" }),
          sendMessage,
          onMessage: {
            addListener: (fn) => runtimeListeners.push(fn),
            removeListener: (fn) => {
              const i = runtimeListeners.indexOf(fn);
              if (i >= 0) runtimeListeners.splice(i, 1);
            },
          },
        },
        storage: {
          local: {
            get: async () => ({ [BACKLOG_RESCUE_AVAILABLE_KEY]: backlogRescueAvailable }),
          },
          onChanged: {
            addListener: (fn) => storageListeners.push(fn),
            removeListener: (fn) => {
              const i = storageListeners.indexOf(fn);
              if (i >= 0) storageListeners.splice(i, 1);
            },
          },
        },
      },
    };
    context.window = {
      top: null,
      addEventListener: (type, fn) => windowListeners.set(type, fn),
      removeEventListener: (type) => windowListeners.delete(type),
    };
    context.window.top = context.window;
    context.globalThis = context;

    vm.runInNewContext(commonSource, context);
    vm.runInNewContext(rescueSource, context);
    return { context, appended };
  }

  // 1. Open-source / unlicensed: mounts zero HUD elements.
  const unlicensed = createMinimalSandbox({
    url: "https://bsky.app/saved",
    backlogRescueAvailable: false,
    sendMessage: async () => { throw new Error("Must never send messages while unlicensed"); },
  });
  try {
    await new Promise((resolve) => setTimeout(resolve, 20));
    assert.equal(unlicensed.appended.length, 0);
    assert.equal(unlicensed.context.universalLikeButtonRescue.status().available, false);
  } finally {
    unlicensed.context.universalLikeButtonRescue.dispose();
  }

  // 2. Licensed Pro: mounts HUD, skips DID-matched duplicate, and saves new post silently with postedAt.
  const sent = [];
  const licensed = createMinimalSandbox({
    url: "https://bsky.app/saved",
    backlogRescueAvailable: true,
    sendMessage: async (msg) => {
      sent.push(msg);
      if (msg.type === RESCUE_LIST_KEYS_MESSAGE_TYPE) {
        return { ok: true, keys: ["did:plc:abc123/3k2old"] };
      }
      return { ok: true, saved: "text" };
    },
  });
  try {
    licensed.context.universalLikeButtonSiteExtractors = {
      bluesky: {
        identifier: "bluesky",
        postSelector: ".post",
        extractPost: (node) => node.post,
      },
    };
    licensed.context.__posts = [
      {
        matches: (sel) => sel === ".post",
        post: { address: "https://bsky.app/profile/alice.bsky.social/post/3k2old", title: "Already saved", words: "Old", postedAt: 1_700_000_000_000 },
      },
      {
        matches: (sel) => sel === ".post",
        post: { address: "https://bsky.app/profile/bob.bsky.social/post/3k2new", title: "Fresh post", words: "Hello world", postedAt: 1_750_000_000_000 },
      },
    ];

    await new Promise((resolve) => setTimeout(resolve, 20));
    assert.equal(licensed.appended.length, 1, "HUD should mount on supported backlog page when licensed");

    const result = await licensed.context.universalLikeButtonRescue.startRescue();
    assert.equal(result.ok, true);
    await new Promise((resolve) => setTimeout(resolve, 60));

    assert.equal(sent.length, 2);
    assert.deepEqual(JSON.parse(JSON.stringify(sent[0])), { type: RESCUE_LIST_KEYS_MESSAGE_TYPE, externalReaction: "bluesky-save" });
    assert.deepEqual(JSON.parse(JSON.stringify(sent[1])), {
      type: EXTERNAL_REACTION_MESSAGE_TYPE,
      externalReaction: "bluesky-save",
      given: true,
      address: "https://bsky.app/profile/bob.bsky.social/post/3k2new",
      title: "Fresh post",
      words: "Hello world",
      postedAt: 1_750_000_000_000,
      silent: true,
    });

    const status = licensed.context.universalLikeButtonRescue.status();
    assert.equal(status.savedCount, 1);
    assert.equal(status.alreadyArchivedCount, 1);
    assert.equal(status.queuedCount, 0);
  } finally {
    licensed.context.universalLikeButtonRescue.dispose();
  }

  // 3. Multi-page pagination deduplicates keys across pages using cursor/nextCursor.
  const pagedSent = [];
  const paged = createMinimalSandbox({
    url: "https://bsky.app/saved",
    backlogRescueAvailable: true,
    sendMessage: async (msg) => {
      pagedSent.push(JSON.parse(JSON.stringify(msg)));
      if (msg.type === RESCUE_LIST_KEYS_MESSAGE_TYPE) {
        if (!msg.cursor) return { ok: true, keys: ["did:plc:page1/3k2a"], nextCursor: "cursor-1" };
        if (msg.cursor === "cursor-1") return { ok: true, keys: ["did:plc:page2/3k2b"], nextCursor: "cursor-2" };
        if (msg.cursor === "cursor-2") return { ok: true, keys: ["did:plc:page3/3k2c"], nextCursor: null };
      }
      return { ok: true, saved: "text" };
    },
  });
  try {
    paged.context.universalLikeButtonSiteExtractors = {
      bluesky: { identifier: "bluesky", postSelector: ".post", extractPost: (node) => node.post },
    };
    paged.context.__posts = [
      { matches: (sel) => sel === ".post", post: { address: "https://bsky.app/profile/a.bsky.social/post/3k2a", title: "A", words: "A", postedAt: 1_700_000_000_000 } },
      { matches: (sel) => sel === ".post", post: { address: "https://bsky.app/profile/c.bsky.social/post/3k2c", title: "C", words: "C", postedAt: 1_700_000_000_001 } },
      { matches: (sel) => sel === ".post", post: { address: "https://bsky.app/profile/d.bsky.social/post/3k2d", title: "D", words: "D", postedAt: 1_700_000_000_002 } },
    ];
    await new Promise((resolve) => setTimeout(resolve, 20));
    const result = await paged.context.universalLikeButtonRescue.startRescue();
    assert.equal(result.ok, true);
    await new Promise((resolve) => setTimeout(resolve, 60));
    assert.deepEqual(pagedSent.slice(0, 3), [
      { type: RESCUE_LIST_KEYS_MESSAGE_TYPE, externalReaction: "bluesky-save" },
      { type: RESCUE_LIST_KEYS_MESSAGE_TYPE, externalReaction: "bluesky-save", cursor: "cursor-1" },
      { type: RESCUE_LIST_KEYS_MESSAGE_TYPE, externalReaction: "bluesky-save", cursor: "cursor-2" },
    ]);
    assert.equal(pagedSent.length, 4);
    assert.equal(pagedSent[3].address, "https://bsky.app/profile/d.bsky.social/post/3k2d");
    assert.equal(paged.context.universalLikeButtonRescue.status().alreadyArchivedCount, 2);
    assert.equal(paged.context.universalLikeButtonRescue.status().savedCount, 1);
  } finally {
    paged.context.universalLikeButtonRescue.dispose();
  }

  // 4. Repeated cursor cycles fail closed without looping forever.
  const cycledCalls = [];
  const cycled = createMinimalSandbox({
    url: "https://bsky.app/saved",
    backlogRescueAvailable: true,
    sendMessage: async (msg) => {
      cycledCalls.push(msg.cursor ?? null);
      return { ok: true, keys: ["did:plc:loop/3k2a"], nextCursor: "same-cursor" };
    },
  });
  try {
    await new Promise((resolve) => setTimeout(resolve, 20));
    const result = await cycled.context.universalLikeButtonRescue.startRescue();
    assert.equal(result.ok, false);
    assert.equal(cycledCalls.length, 2, "must stop as soon as nextCursor repeats");
    assert.equal(cycled.context.universalLikeButtonRescue.status().state, "error");
  } finally {
    cycled.context.universalLikeButtonRescue.dispose();
  }
});
