// The whole path in a real browser: the unpacked extension in a throwaway Chromium
// profile, the built application as its native messaging host, and a temporary store.

import assert from "node:assert/strict";
import path from "node:path";
import test, { after, before } from "node:test";

import { HOST_NAME, menuDefinitions } from "../BrowserExtension/protocol.js";
import {
  chromiumExecutable,
  hostIsBuilt,
  launchExtension,
  notBuiltReason,
  pngBytes,
  startServer,
  storedItems,
  waitFor,
  waitForStoredItems,
} from "./support.js";

const skip = (!hostIsBuilt && notBuiltReason) || (!chromiumExecutable() && "no Chromium build is installed for Playwright");

let browser;
let context;
let server;
let worker;
let storeDirectory;
let identifier;

before(async () => {
  if (skip) return;
  server = await startServer({
    "/page.html": { type: "text/html; charset=utf-8", body: "<title>A test page</title><p>Some text.</p><img src='/cat.png'>" },
    "/cat.png": { type: "image/png", body: pngBytes },
  });
  browser = await launchExtension();
  ({ context, worker, storeDirectory, identifier } = browser);
});

after(async () => {
  await browser?.close();
  await server?.stop();
});

/** Delivers a context menu click to the extension's own listener. */
async function clickMenu(info, tab) {
  await worker.evaluate(([info, tab]) => chrome.contextMenus.onClicked.dispatch(info, tab), [info, tab]);
}

test("the browser derives the identifier the host manifest allows", { skip }, () => {
  assert.equal(new URL(worker.url()).host, identifier);
});

test("the extension reaches the application through native messaging", { skip }, async () => {
  const reply = await worker.evaluate(
    (host) => chrome.runtime.sendNativeMessage(host, { version: 1, action: "list-reactions" }),
    HOST_NAME,
  );
  assert.equal(reply.ok, true);
  assert.deepEqual(reply.reactions.map((reaction) => reaction.id), ["thumbs-up", "heart", "star", "bookmark", "laugh"]);
});

test("menu clicks on a selection and on an image store both with the page they were on", { skip }, async () => {
  const pageURL = `${server.origin}/page.html`;
  const tab = { id: 1, url: pageURL, title: "A test page" };

  await clickMenu({ menuItemId: "save:text:star", pageUrl: pageURL, selectionText: "Some text.", editable: false }, tab);
  await waitForStoredItems(storeDirectory, 1);
  await clickMenu(
    { menuItemId: "save:image:heart", pageUrl: pageURL, mediaType: "image", srcUrl: `${server.origin}/cat.png`, editable: false },
    tab,
  );
  const items = await waitForStoredItems(storeDirectory, 2);

  const text = items.find((item) => "text" in item.payload);
  assert.deepEqual(text.payload, { text: { _0: "Some text." } });
  assert.equal(text.reactionIdentifier, "star");
  assert.equal(text.provenance.method, "browser-extension");
  assert.equal(text.provenance.pageURL, pageURL);
  assert.equal(text.provenance.pageTitle, "A test page");

  const image = items.find((item) => "image" in item.payload);
  assert.ok(image, `the image was stored as ${JSON.stringify(items.map((item) => item.payload))}`);
  assert.deepEqual(image.payload, { image: { fileName: "image.png" } });
  assert.equal(image.reactionIdentifier, "heart");
  assert.equal(image.provenance.sourceURL, `${server.origin}/cat.png`);
  assert.equal(image.provenance.pageURL, pageURL);
});

test("the stored item names the browser that sent it", { skip }, async () => {
  const [item] = await waitForStoredItems(storeDirectory, 1);
  assert.ok(item.provenance.application?.name, `no browser in ${JSON.stringify(item.provenance)}`);
});

test("the context menu holds every reaction under each kind of content and no retry item", { skip }, async () => {
  await waitFor(async () => (await browser.menuState()).reactions, "the reaction menu items");
  assert.deepEqual(await browser.menuState(), { retry: false, reactions: true, any: true });
});

test("the browser holds every item of the menu, headings and nested menus included", { skip }, async () => {
  await waitFor(async () => (await browser.menuState()).reactions, "the reaction menu items");
  const reply = await worker.evaluate(
    (host) => chrome.runtime.sendNativeMessage(host, { version: 1, action: "list-reactions" }),
    HOST_NAME,
  );
  const expected = menuDefinitions(reply.reactions).map((definition) => definition.id);
  const missing = await worker.evaluate(async (ids) => {
    const exists = (id) =>
      new Promise((resolve) => chrome.contextMenus.update(id, {}, () => resolve(!chrome.runtime.lastError)));
    const found = await Promise.all(ids.map(exists));
    return ids.filter((id, index) => !found[index]);
  }, expected);
  assert.deepEqual(missing, []);
  assert.ok(expected.includes("save-with-reaction") && expected.includes("heading:image") && expected.includes("save:link"));
});

test("on a linked image, the link item saves the link and the image item saves the image", { skip }, async () => {
  const pageURL = `${server.origin}/page.html`;
  const click = {
    pageUrl: pageURL, mediaType: "image", srcUrl: `${server.origin}/cat.png`,
    linkUrl: "https://example.com/destination", editable: false,
  };
  const before = (await storedItems(storeDirectory)).length;

  await clickMenu({ ...click, menuItemId: "save:link:bookmark" }, { id: 1, url: pageURL, title: "A test page" });
  await waitForStoredItems(storeDirectory, before + 1);
  await clickMenu({ ...click, menuItemId: "save:image:bookmark" }, { id: 1, url: pageURL, title: "A test page" });
  const items = (await waitForStoredItems(storeDirectory, before + 2)).filter((item) => item.reactionIdentifier === "bookmark");

  assert.deepEqual(
    items.map((item) => Object.keys(item.payload)[0]).sort(),
    ["image", "link"],
  );
  assert.deepEqual(items.find((item) => "link" in item.payload).payload, { link: { _0: "https://example.com/destination" } });
  assert.equal(items.find((item) => "image" in item.payload).provenance.sourceURL, `${server.origin}/cat.png`);
});

test("an image item clicked where the page gave only a link stores nothing and says so", { skip }, async () => {
  const page = await context.newPage();
  try {
    await page.goto(`${server.origin}/page.html`);
    await page.bringToFront();
    const tabId = await worker.evaluate(async () => (await chrome.tabs.query({ active: true, lastFocusedWindow: true }))[0].id);
    const before = (await storedItems(storeDirectory)).length;
    await clickMenu(
      { menuItemId: "save:image:heart", pageUrl: `${server.origin}/page.html`, linkUrl: "https://example.com/destination", editable: false },
      { id: tabId },
    );
    await waitFor(
      async () => (await worker.evaluate((tabId) => chrome.action.getBadgeText({ tabId }), tabId)) === "!",
      "the failure mark on the toolbar button",
    );
    assert.match(await worker.evaluate((tabId) => chrome.action.getTitle({ tabId }), tabId), /nothing was saved/);
    assert.equal((await storedItems(storeDirectory)).length, before);
  } finally {
    await page.close();
  }
});

test("a page the browser will not let the extension search stores nothing and says so", { skip }, async () => {
  // Only a real menu click lets the extension read a tab. This dispatched click does
  // not, which is the position the extension is in on a page it may never read.
  const page = await context.newPage();
  try {
    await page.goto(`${server.origin}/page.html`);
    await page.bringToFront();
    const tabId = await worker.evaluate(async () => (await chrome.tabs.query({ active: true, lastFocusedWindow: true }))[0].id);
    const before = (await storedItems(storeDirectory)).length;
    await clickMenu(
      {
        menuItemId: "save:image-behind-link:heart", pageUrl: `${server.origin}/page.html`,
        linkUrl: "https://example.com/destination", frameId: 0, editable: false,
      },
      { id: tabId },
    );
    await waitFor(
      async () => (await worker.evaluate((tabId) => chrome.action.getBadgeText({ tabId }), tabId)) === "!",
      "the failure mark on the toolbar button",
    );
    assert.match(await worker.evaluate((tabId) => chrome.action.getTitle({ tabId }), tabId), /did not allow this page to be searched/);
    assert.equal((await storedItems(storeDirectory)).length, before);
  } finally {
    await page.close();
  }
});

test("a save from a real tab marks the toolbar button", { skip }, async () => {
  const page = await context.newPage();
  try {
    await page.goto(`${server.origin}/page.html`);
    await page.bringToFront();
    const tabId = await worker.evaluate(async () => (await chrome.tabs.query({ active: true, lastFocusedWindow: true }))[0].id);
    const before = (await storedItems(storeDirectory)).length;
    await clickMenu({ menuItemId: "save:page:laugh", pageUrl: `${server.origin}/page.html`, editable: false }, { id: tabId });
    await waitForStoredItems(storeDirectory, before + 1);
    await assert.doesNotReject(async () => {
      for (let attempt = 0; attempt < 20; attempt += 1) {
        if ((await worker.evaluate((tabId) => chrome.action.getBadgeText({ tabId }), tabId)) === "✓") return;
        await new Promise((resolve) => setTimeout(resolve, 50));
      }
      throw new Error("the toolbar button never showed the saved mark");
    });
  } finally {
    await page.close();
  }
});

test("a click on an item that is no reaction stores nothing", { skip }, async () => {
  const before = (await storedItems(storeDirectory)).length;
  await clickMenu({ menuItemId: "save-with-reaction", pageUrl: `${server.origin}/page.html` }, { id: 1 });
  await clickMenu({ menuItemId: "save:link", pageUrl: `${server.origin}/page.html` }, { id: 1 });
  await clickMenu({ menuItemId: "heading:image", pageUrl: `${server.origin}/page.html` }, { id: 1 });
  await clickMenu({ menuItemId: "reaction:heart", pageUrl: `${server.origin}/page.html` }, { id: 1 });
  await new Promise((resolve) => setTimeout(resolve, 500));
  assert.equal((await storedItems(storeDirectory)).length, before);
});

test("the real popup lists the application's reactions and fits 320 pixels", { skip }, async () => {
  const page = await context.newPage();
  try {
    await page.setViewportSize({ width: 320, height: 480 });
    await page.goto(`chrome-extension://${identifier}/popup.html`);
    await page.getByRole("button", { name: "Funny" }).waitFor();
    assert.equal(await page.getByRole("button").count(), 5);
    // Opened as a tab, the popup's active tab is itself, which has no web address.
    await page.getByRole("status").filter({ hasText: "Only pages with an http or https address" }).waitFor();
    assert.ok((await page.evaluate(() => document.documentElement.scrollWidth)) <= 320);
    if (process.env.LIKE_BUTTON_RENDER_DIRECTORY) {
      await page.screenshot({ path: path.join(process.env.LIKE_BUTTON_RENDER_DIRECTORY, "popup-320.png") });
    }
  } finally {
    await page.close();
  }
});
