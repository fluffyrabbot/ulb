// SPDX-License-Identifier: MIT
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import vm from "node:vm";

const scripts = new Map(await Promise.all([
  "siteScriptCommon", "reactionWatcher", "xDom", "xReactions", "blueskyReactions",
].map(async (name) => [name, await readFile(new URL(`../BrowserExtension/${name}.js`, import.meta.url), "utf8")])));

async function reactionFixture({ url = "https://example.org/feed", settings = {} } = {}) {
  const messages = [];
  const mutations = [];
  const intersections = [];
  const listeners = new Map();
  const idles = new Map();
  const timers = new Map();
  const reads = { walked: 0, postMatches: 0 };
  let now = 0;
  let identifier = 0;

  class Element {
    constructor(localName, attributes = {}, selectors = []) {
      this.localName = localName;
      this.attributes = attributes;
      this.selectors = selectors;
      this.children = [];
      this.isConnected = true;
      this.dataset = { testid: attributes["data-testid"] };
    }

    getAttribute(name) {
      return this.attributes[name] ?? null;
    }

    matches(selector) {
      if (selector === "article") reads.postMatches++;
      return this.selectors.includes(selector) || selector.split(", ").some((part) => {
        const exactTestId = /^\[data-testid='([^']+)'\]$/.exec(part);
        return exactTestId ? this.attributes["data-testid"] === exactTestId[1] : this.localName === part;
      });
    }

    closest(selector) {
      return this.matches(selector) ? this : this.parentElement?.closest(selector) ?? null;
    }

    contains(descendant) {
      return descendant === this || this.children.some((child) => child.contains(descendant));
    }

    append(...children) {
      for (const child of children) {
        child.parentElement = this;
        this.children.push(child);
      }
    }

    getRootNode() {
      return document;
    }

    querySelector() {
      return null;
    }
  }

  const document = {
    documentElement: new Element("html"),
    visibilityState: "visible",
    addEventListener() {},
    removeEventListener() {},
    createTreeWalker(root) {
      // The fixture uses a flat iterator over the tree the browser would traverse.
      function* descendants(node) {
        for (const child of node.children) {
          yield child;
          yield* descendants(child);
        }
      }
      let nodes = descendants(root);
      return {
        nextNode() {
          const node = nodes.next().value ?? null;
          if (node) reads.walked++;
          return node;
        },
        set currentNode(node) {
          assert.equal(node, root);
          nodes = descendants(root);
        },
      };
    },
  };
  const context = vm.createContext({
    URL, location: new URL(url), document, Node: Element, Element,
    NodeFilter: { SHOW_ELEMENT: 1 }, CSS: { escape: (word) => word },
    HTMLVideoElement: class {},
    window: {
      addEventListener: (name, listener) => listeners.set(name, listener),
      removeEventListener: (name) => listeners.delete(name),
      innerHeight: 1000,
    },
    chrome: {
      storage: { local: { get: async () => settings }, onChanged: { addListener() {}, removeListener() {} } },
      runtime: { id: "extension", sendMessage: async (message) => messages.push(message) },
    },
    MutationObserver: class {
      constructor(callback) {
        this.callback = callback;
        mutations.push(this);
      }
      observe(_root, options) { this.options = options; }
      disconnect() {}
    },
    IntersectionObserver: class {
      constructor(callback) {
        this.callback = callback;
        this.observed = new Set();
        this.registrations = [];
        intersections.push(this);
      }
      observe(node) {
        this.observed.add(node);
        this.registrations.push(node);
      }
      unobserve(node) { this.observed.delete(node); }
      disconnect() { this.observed.clear(); }
    },
    requestIdleCallback(callback) {
      idles.set(++identifier, callback);
      return identifier;
    },
    cancelIdleCallback: (handle) => idles.delete(handle),
    setTimeout(callback, delay) {
      timers.set(++identifier, { callback, due: now + delay });
      return identifier;
    },
    clearTimeout: (handle) => timers.delete(handle),
  });

  const run = (name) => vm.runInContext(scripts.get(name), context, { filename: `${name}.js` });
  run("siteScriptCommon");
  run("reactionWatcher");
  await Promise.resolve();

  function advance(milliseconds) {
    const end = now + milliseconds;
    while (true) {
      const next = [...timers].sort((left, right) => left[1].due - right[1].due)[0];
      if (!next || next[1].due > end) break;
      const [handle, { due, callback }] = next;
      now = due;
      timers.delete(handle);
      callback();
    }
    now = end;
  }

  function flushIdle(deadline = { didTimeout: false, timeRemaining: () => 10 }) {
    const [handle, callback] = idles.entries().next().value;
    idles.delete(handle);
    callback(deadline);
  }

  return { advance, context, document, Element, flushIdle, idles, intersections, listeners, messages, mutations, reads, run };
}

for (const site of ["x", "bluesky"]) {
  for (const recording of [true, false]) {
    test(`${site} ${recording ? "recording snapshots the payload once" : "counting-only uses identity alone"}`, async () => {
      const isX = site === "x";
      const url = isX ? "https://x.com/reader" : "https://bsky.app/profile/reader.test";
      const reaction = `${site}-like`;
      const { advance, context, document, Element, listeners, messages, run } = await reactionFixture({
        url,
        settings: { externalReactions: { [reaction]: recording }, countsPostsSeen: !recording },
      });
      let snapshots = 0;
      context.externalReactionText.wordsOf = () => {
        snapshots++;
        return "The post text";
      };
      const post = isX ? new Element("article")
        : new Element("div", { "data-testid": "feedItem-by-reader.test" }, [
          "[data-testid^='feedItem-by-'], [data-testid^='postThreadItem-by-']",
        ]);
      const href = isX ? "/reader/status/42" : "/profile/reader.test/post/abc";
      const anchor = new Element("a", { href }, [isX ? "a[href*='/status/']" : "a[href*='/post/']"]);
      const control = new Element("button", isX ? { "data-testid": "like" } : {
        "data-testid": "likeBtn", "aria-label": "Like",
      });
      post.append(anchor, control);
      document.documentElement.append(post);
      if (isX) run("xDom");
      run(`${site}Reactions`);
      await Promise.resolve();

      listeners.get("click")({ isTrusted: true, composedPath: () => [control, post] });
      assert.equal(snapshots, Number(recording));
      if (isX) control.attributes["data-testid"] = "unlike";
      else control.attributes["aria-label"] = "Unlike";
      advance(1000);
      assert.equal(snapshots, Number(recording));
      const type = recording ? "external-reaction" : "reaction-counted";
      const recorded = messages.filter((message) => message.type === type);
      assert.equal(recorded.length, 1);
      assert.equal(recorded[0].address, new URL(href, url).href);
      assert.equal(recorded[0].given, true);
      assert.equal(recorded[0].words, recording ? "The post text" : undefined);

      listeners.get("click")({ isTrusted: true, composedPath: () => [control, post] });
      if (isX) {
        anchor.attributes.href = "/reader/status/43";
        control.attributes["data-testid"] = "like";
      } else {
        anchor.attributes.href = "/profile/reader.test/post/def";
        control.attributes["aria-label"] = "Like";
      }
      advance(1000);
      assert.equal(messages.filter((message) => message.type === type).length, 1,
        "an identity change between click and settlement cancels the gesture");
    });
  }
}

async function seenFixture() {
  const fixture = await reactionFixture({ settings: { countsPostsSeen: true } });
  fixture.context.watchExternalReactions({
    identifier: "example",
    gestures: [],
    posts: {
      selector: "article",
      addressOf: (post) => post.getAttribute("data-permalink"),
      identityAttributes: ["data-permalink"],
    },
  });
  await Promise.resolve();
  return fixture;
}

for (const nestedFirst of [true, false]) {
  test(`seen discovery collapses ${nestedFirst ? "descendant-first" : "ancestor-first"} roots and resumes within the node budget`, async () => {
    const { document, Element, flushIdle, idles, intersections, mutations, reads } = await seenFixture();
    const root = document.documentElement;
    flushIdle();
    const wrapper = new Element("div");
    const nested = new Element("div");
    const rows = Array.from({ length: 600 }, () => new Element("article"));
    root.append(wrapper);
    wrapper.append(nested);
    nested.append(...rows);
    const records = [
      { type: "childList", target: wrapper, addedNodes: [nested], removedNodes: [] },
      { type: "childList", target: root, addedNodes: [wrapper], removedNodes: [] },
    ];
    mutations[0].callback(nestedFirst ? records : records.reverse());
    reads.postMatches = 0;

    flushIdle({ didTimeout: false, timeRemaining: () => 0 });
    assert.equal(reads.postMatches, nestedFirst ? 0 : 1);
    assert.equal(idles.size, 1);
    flushIdle();
    assert.equal(reads.postMatches, nestedFirst ? 256 : 257);
    assert.equal(idles.size, 1);
    while (idles.size) flushIdle();
    assert.equal(reads.postMatches, 602, "each node in the added subtree is examined once");
    assert.deepEqual(intersections[0].registrations, rows);
  });
}

test("a visible virtualized row gets a fresh dwell after an identity attribute change", async () => {
  const { advance, document, Element, flushIdle, intersections, messages, mutations } = await seenFixture();
  const row = new Element("article", { "data-permalink": "https://example.org/post/first" });
  document.documentElement.append(row);
  flushIdle();
  const observation = intersections[0];
  assert.deepEqual([...mutations[0].options.attributeFilter], ["data-permalink"]);
  observation.callback([{ target: row, isIntersecting: true, intersectionRatio: 1 }]);

  advance(600);
  row.attributes["data-permalink"] = "https://example.org/post/second";
  mutations[0].callback([{ type: "attributes", target: row }]);
  flushIdle();
  advance(400);
  // Flush visibility-independent batches at the earlier row's old deadline.
  advance(1999);
  assert.equal(messages.some((message) => message.type === "posts-seen"), false);
  advance(601);

  const addresses = () => messages.filter((message) => message.type === "posts-seen").flatMap((message) => [...message.addresses]);
  assert.deepEqual(addresses(), ["https://example.org/post/second"]);
  assert.equal(observation.observed.has(row), true, "counted rows remain observable while connected");

  row.attributes["data-permalink"] = "https://example.org/post/third";
  mutations[0].callback([{ type: "attributes", target: row }]);
  flushIdle();
  advance(3000);
  assert.deepEqual(addresses(), ["https://example.org/post/second", "https://example.org/post/third"]);
});
