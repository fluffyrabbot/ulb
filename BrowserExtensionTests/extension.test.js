// The whole path in a real browser: the unpacked extension in a throwaway Chromium
// profile, the built application as its native messaging host, and a temporary store.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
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

/** The start of an MPEG-4 file, which is all the application reads to recognise one. */
const videoBytes = Buffer.concat([Buffer.from([0, 0, 0, 0x18]), Buffer.from("ftypisom"), Buffer.alloc(244, 7)]);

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
    "/clip.mp4": { type: "video/mp4", body: videoBytes },
    // What a site sends when it refuses the file: a page under the video's address.
    "/refused.mp4": { type: "video/mp4", body: Buffer.from("<!doctype html><title>Sign in</title>") },
    // A video declared larger than the application keeps, whose body never ends.
    "/oversized.mp4": {
      respond: (response) => {
        response.writeHead(200, { "content-type": "video/mp4", "content-length": String(300 * 1024 * 1024) });
        response.write(videoBytes);
      },
    },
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
    (host) => chrome.runtime.sendNativeMessage(host, { version: 2, action: "list-reactions" }),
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
  // Named by the minute it was saved and the page it was on.
  assert.match(image.payload.image.fileName, /^\d{4}-\d{2}-\d{2} \d{2}\.\d{2} A test page\.png$/);
  assert.equal(image.id, `❤️ Love/${image.payload.image.fileName}`);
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
    (host) => chrome.runtime.sendNativeMessage(host, { version: 2, action: "list-reactions" }),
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

/** Clicks a reaction under Save video in a real tab; returns the items stored by it and the toolbar title. */
async function saveVideo(srcUrl, reactionId) {
  const page = await context.newPage();
  try {
    const pageURL = `${server.origin}/page.html`;
    await page.goto(pageURL);
    await page.bringToFront();
    const tabId = await worker.evaluate(async () => (await chrome.tabs.query({ active: true, lastFocusedWindow: true }))[0].id);
    const before = await storedItems(storeDirectory);
    await clickMenu(
      { menuItemId: `save:video:${reactionId}`, pageUrl: pageURL, mediaType: "video", srcUrl, editable: false },
      { id: tabId, url: pageURL, title: "A test page" },
    );
    const after = await waitForStoredItems(storeDirectory, before.length + 1);
    await waitFor(
      async () => (await worker.evaluate((tabId) => chrome.action.getBadgeText({ tabId }), tabId)) === "✓",
      "the saved mark on the toolbar button",
    );
    const title = await worker.evaluate((tabId) => chrome.action.getTitle({ tabId }), tabId);
    const known = new Set(before.map((item) => item.id));
    return { items: after.filter((item) => !known.has(item.id)), title, pageURL };
  } finally {
    await page.close();
  }
}

test("a video is fetched and stored as a file holding the bytes the site sent", { skip }, async () => {
  const { items, title, pageURL } = await saveVideo(`${server.origin}/clip.mp4`, "laugh");
  assert.equal(items.length, 1);
  const [item] = items;
  assert.match(item.payload.file?.fileName ?? "", /^\d{4}-\d{2}-\d{2} \d{2}\.\d{2} A test page\.mp4$/);
  assert.equal(item.reactionIdentifier, "laugh");
  assert.equal(item.provenance.sourceURL, `${server.origin}/clip.mp4`);
  assert.equal(item.provenance.pageURL, pageURL);
  assert.equal(item.provenance.pageTitle, "A test page");
  const stored = await readFile(path.join(storeDirectory, item.id));
  assert.ok(stored.equals(videoBytes));
  assert.equal(title, "Video saved");
});

test("an address that does not send a video is stored as a link, and the toolbar says so", { skip }, async () => {
  const { items, title } = await saveVideo(`${server.origin}/refused.mp4`, "star");
  assert.deepEqual(items.map((item) => item.payload), [{ link: { _0: `${server.origin}/refused.mp4` } }]);
  assert.equal(title, "Saved as a link: the video itself could not be fetched");
});

test("a video over the size limit is given up at once and stored as a link", { skip }, async () => {
  const started = Date.now();
  const { items, title } = await saveVideo(`${server.origin}/oversized.mp4`, "bookmark");
  assert.deepEqual(items.map((item) => item.payload), [{ link: { _0: `${server.origin}/oversized.mp4` } }]);
  assert.equal(title, "Saved as a link: the video itself could not be fetched");
  // Well inside the 20 seconds a fetch may take: the declared size ends it, not the clock.
  assert.ok(Date.now() - started < 8000, `it took ${Date.now() - started} ms`);
});

test("a streamed video is stored as the page it plays on", { skip }, async () => {
  const { items, title, pageURL } = await saveVideo(`blob:${server.origin}/0a1b2c3d`, "heart");
  assert.deepEqual(items.map((item) => item.payload), [{ link: { _0: pageURL } }]);
  assert.equal(items[0].provenance.title, "A test page");
  assert.equal(items[0].provenance.sourceURL, pageURL);
  assert.equal(title, "Saved as a link: the video itself could not be fetched");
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
    assert.equal(await page.locator("#reactions").getByRole("button").count(), 5);
    // Opened as a tab, the popup's active tab is itself, which has no web address.
    await page.getByRole("status").filter({ hasText: "Only pages with an http or https address" }).waitFor();
    assert.ok((await page.evaluate(() => document.documentElement.scrollWidth)) <= 320);
    // The browser's own style for an extension's pages shrinks text the page does not size on its body.
    assert.equal(await page.locator("#status").evaluate((element) => getComputedStyle(element).fontSize), "13px");
    if (process.env.LIKE_BUTTON_RENDER_DIRECTORY) {
      await page.screenshot({ path: path.join(process.env.LIKE_BUTTON_RENDER_DIRECTORY, "popup-320.png") });
    }
  } finally {
    await page.close();
  }
});

test("reactions changed in the store reach the menu on demand without a background polling alarm", { skip }, async () => {
  const menuHas = (reactionId) =>
    worker.evaluate(
      (id) => new Promise((resolve) => chrome.contextMenus.update(id, {}, () => resolve(!chrome.runtime.lastError))),
      `save:page:${reactionId}`,
    );
  await waitFor(() => menuHas("heart"), "the menu with its reactions");
  assert.equal(await worker.evaluate(() => chrome.alarms.get("reactions-check")), undefined);
  const { mkdir, rename } = await import("node:fs/promises");
  await mkdir(path.join(storeDirectory, "🎵 Music"));
  await rename(path.join(storeDirectory, "❤️ Love"), path.join(storeDirectory, "😍 Adore"));
  await worker.evaluate(
    () =>
      new Promise((resolve) =>
        chrome.runtime.onMessage.dispatch(
          { type: "external-reactions-recorded-check" },
          { id: chrome.runtime.id, tab: { id: 1 } },
          resolve,
        ),
      ),
  );
  await waitFor(() => menuHas("music"), "the added reaction in the menu");
  assert.equal(await menuHas("heart"), true);
  await rename(path.join(storeDirectory, "😍 Adore"), path.join(storeDirectory, "❤️ Love"));
});
