// SPDX-License-Identifier: MIT

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import vm from "node:vm";
import { setImmediate } from "node:timers/promises";

const GUILD = "11111111111111111";
const CHANNEL = "22222222222222222";
const MESSAGE = "33333333333333333";
const OTHER_GUILD = "44444444444444444";
const OTHER_CHANNEL = "55555555555555555";
const OTHER_MESSAGE = "66666666666666666";
const permalink = (guild, channel, message) => `https://discord.com/channels/${guild}/${channel}/${message}`;
const linkedMessage = permalink(OTHER_GUILD, OTHER_CHANNEL, OTHER_MESSAGE);
const common = await readFile(new URL("../BrowserExtension/siteScriptCommon.js", import.meta.url), "utf8");
const discord = await readFile(new URL("../BrowserExtension/discordReactions.js", import.meta.url), "utf8");

class DiscordElement {
  isConnected = true;
  descendants = [];
  constructor(attributes = {}, selectors = [], text = "") {
    this.attributes = attributes;
    this.selectors = selectors;
    this.textContent = text;
  }
  get id() { return this.attributes.id; }
  getAttribute(name) { return this.attributes[name] ?? null; }
  hasAttribute(name) { return this.getAttribute(name) !== null; }
  matches(selector) {
    return selector.split(", ").some((part) => this.selectors.includes(part));
  }
  closest(selector) {
    if (this.matches(selector)) return this;
    return this.parent?.closest(selector) ?? null;
  }
  querySelectorAll(selector) { return this.descendants.filter((element) => element.matches(selector)); }
  querySelector(selector) { return this.querySelectorAll(selector)[0] ?? null; }
  contains(node) { return node === this || this.descendants.includes(node); }
}

async function discordPage({ guild = GUILD, rowAttributes, link = linkedMessage, includeDMs = false }) {
  const rowSelector = rowAttributes.id ? "[id^='chat-messages-']" :
    rowAttributes["data-list-item-id"] ? "[data-list-item-id^='chat-messages___chat-messages-']" :
    "[role='article'][data-message-id]";
  const row = new DiscordElement(rowAttributes, [rowSelector]);
  const pill = new DiscordElement({ "aria-pressed": "false", "data-emoji": "🔖" }, ["button[aria-pressed]", "button"]);
  const opener = new DiscordElement({ "aria-label": "Add Reaction" }, ["button"]);
  const anchor = new DiscordElement({ href: link }, ["a[href*='/channels/']", "a[href]"]);
  const transcript = new DiscordElement({}, ["[id^='message-content-']"], "The clicked message's words");
  const attachment = new DiscordElement({ href: "https://cdn.discordapp.com/attachments/1/2/photo.png" }, ["a[href]"]);
  row.descendants = [pill, opener, anchor, transcript, attachment];
  for (const element of row.descendants) element.parent = row;

  const picker = new DiscordElement({}, ["[role='dialog']"]);
  const item = new DiscordElement({ "data-surrogates": "🔖" }, ["button"]);
  item.parent = picker;
  picker.descendants = [item];

  let contentReads = 0;
  let anchorReads = 0;
  const attribute = anchor.getAttribute.bind(anchor);
  anchor.getAttribute = (...args) => { anchorReads += 1; return attribute(...args); };
  const locate = row.querySelector.bind(row);
  row.querySelector = (...args) => { contentReads += 1; return locate(...args); };

  const windowListeners = new Map();
  const timers = new Map();
  const messages = [];
  const location = new URL(`https://discord.com/channels/${guild}/${CHANNEL}`);
  let nextTimer = 0;
  const page = vm.createContext({
    URL, location, Element: DiscordElement,
    HTMLImageElement: class extends DiscordElement {},
    HTMLVideoElement: class extends DiscordElement {},
    HTMLAnchorElement: class extends DiscordElement {},
    NodeFilter: { SHOW_ELEMENT: 1 },
    window: {
      addEventListener: (type, listener) => windowListeners.set(type, listener),
      removeEventListener: (type) => windowListeners.delete(type),
    },
    document: {
      title: "A Discord Channel",
      body: { descendants: [row] },
      getElementById: (id) => id === row.id ? row : null,
      createTreeWalker(root) {
        const descendants = root.descendants.values();
        return { nextNode: () => descendants.next().value ?? null };
      },
      addEventListener() {},
      removeEventListener() {},
    },
    chrome: {
      runtime: { id: "extension", sendMessage: (message) => messages.push(structuredClone(message)) },
      storage: { local: { get: async () => ({ externalReactions: { "discord-save": true }, discordIncludeDirectMessages: includeDMs }) } },
    },
    setTimeout(callback, delay) {
      const identifier = ++nextTimer;
      timers.set(identifier, { callback, delay });
      return identifier;
    },
    clearTimeout: (identifier) => timers.delete(identifier),
  });
  vm.runInContext(common, page);
  vm.runInContext(discord, page);
  await setImmediate();
  const click = (target) => windowListeners.get("click")({ isTrusted: true, target });
  function settle() {
    for (const [identifier, timer] of timers) {
      if (timer.delay === 1200) {
        timers.delete(identifier);
        timer.callback();
      }
    }
  }
  return {
    row, pill, opener, item, location, click, settle,
    reactions: () => messages.filter((message) => message.type === "external-reaction"),
    reads: () => ({ contentReads, anchorReads }),
    extract: (element = row) => page.universalLikeButtonSiteExtractors.discord.extractPost(element),
  };
}

test("the passive Discord watcher excludes a DM containing a guild link before touching its contents", async () => {
  const page = await discordPage({ guild: "@me", rowAttributes: { id: `chat-messages-${CHANNEL}-${MESSAGE}` } });
  page.click(page.pill);
  page.click(page.opener);
  page.click(page.item);
  page.pill.attributes["aria-pressed"] = "true";
  page.settle();
  assert.deepEqual(page.reads(), { contentReads: 0, anchorReads: 0 });
  assert.deepEqual(page.reactions(), []);
  const explicit = page.extract();
  assert.equal(explicit.address, permalink("@me", CHANNEL, MESSAGE));
  assert.equal(explicit.words, "The clicked message's words");
  assert.equal(explicit.media.length, 1);
});

for (const [form, attributes] of Object.entries({
  id: { id: `chat-messages-${CHANNEL}-${MESSAGE}` },
  "data-list-item-id": { "data-list-item-id": `chat-messages___chat-messages-${CHANNEL}-${MESSAGE}` },
  "data-message-id": { "data-message-id": MESSAGE },
})) {
  test(`Discord ${form} wins over a link to another guild through picker, settle, and withdrawal`, async () => {
    const page = await discordPage({ rowAttributes: attributes });
    page.click(page.opener);
    page.click(page.item);
    page.pill.attributes["aria-pressed"] = "true";
    page.settle();
    page.click(page.pill);
    page.pill.attributes["aria-pressed"] = "false";
    page.settle();
    assert.deepEqual(page.reactions().map(({ given, address, words }) => [given, address, words]), [
      [true, permalink(GUILD, CHANNEL, MESSAGE), "The clicked message's words"],
      [false, permalink(GUILD, CHANNEL, MESSAGE), undefined],
    ]);
  });
}

test("Discord uses a fallback permalink only for a row with no ID in the current guild and channel", async () => {
  const crossGuild = await discordPage({ rowAttributes: {} });
  assert.equal(crossGuild.extract(), null);
  const sameChannel = await discordPage({ rowAttributes: {}, link: permalink(GUILD, CHANNEL, MESSAGE) });
  assert.equal(sameChannel.extract().address, permalink(GUILD, CHANNEL, MESSAGE));
  const malformed = await discordPage({ rowAttributes: { "data-message-id": "invalid" }, link: permalink(GUILD, CHANNEL, MESSAGE) });
  assert.equal(malformed.extract(), null);
});

test("Discord does not treat a row retained across navigation as an acknowledged withdrawal", async () => {
  const page = await discordPage({ rowAttributes: { id: `chat-messages-${CHANNEL}-${MESSAGE}` } });
  page.pill.attributes["aria-pressed"] = "true";
  page.click(page.pill);
  page.location.pathname = `/channels/${OTHER_GUILD}/${CHANNEL}`;
  page.pill.attributes["aria-pressed"] = "false";
  page.settle();
  assert.deepEqual(page.reactions(), []);
});
