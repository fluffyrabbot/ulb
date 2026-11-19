// The whole path in a real browser: the unpacked extension in a throwaway Chromium
// profile, the built application as its native messaging host, and a temporary store.

import assert from "node:assert/strict";
import { mkdir, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import test, { after, before } from "node:test";
import { chromium } from "playwright";

import { HOST_NAME } from "../BrowserExtension/protocol.js";
import {
  chromiumExecutable,
  extensionDirectory,
  extensionIdentifier,
  hostExecutable,
  hostIsBuilt,
  notBuiltReason,
  pngBytes,
  readManifest,
  startServer,
  storedItems,
  temporaryDirectory,
  waitForStoredItems,
} from "./support.js";

const executablePath = chromiumExecutable();
const skip = (!hostIsBuilt && notBuiltReason) || (!executablePath && "no Chromium build is installed for Playwright");

let context;
let server;
let worker;
let profileDirectory;
let storeDirectory;
let identifier;

before(async () => {
  if (skip) return;
  identifier = extensionIdentifier((await readManifest()).key);
  profileDirectory = await temporaryDirectory("profile");
  storeDirectory = await temporaryDirectory("store");
  server = await startServer({
    "/page.html": { type: "text/html; charset=utf-8", body: "<title>A test page</title><p>Some text.</p><img src='/cat.png'>" },
    "/cat.png": { type: "image/png", body: pngBytes },
  });

  // A Chromium started with its own profile directory looks for hosts inside it.
  const hostsDirectory = path.join(profileDirectory, "NativeMessagingHosts");
  await mkdir(hostsDirectory, { recursive: true });
  await writeFile(
    path.join(hostsDirectory, `${HOST_NAME}.json`),
    JSON.stringify({
      name: HOST_NAME,
      description: "Universal Like Button",
      path: hostExecutable,
      type: "stdio",
      allowed_origins: [`chrome-extension://${identifier}/`],
    }),
  );

  context = await chromium.launchPersistentContext(profileDirectory, {
    executablePath,
    headless: true,
    args: [`--disable-extensions-except=${extensionDirectory}`, `--load-extension=${extensionDirectory}`],
    env: { ...process.env, LIKE_BUTTON_STORE_DIRECTORY: storeDirectory },
  });
  worker = context.serviceWorkers()[0] ?? (await context.waitForEvent("serviceworker", { timeout: 20000 }));
});

after(async () => {
  await context?.close();
  await server?.stop();
  for (const directory of [profileDirectory, storeDirectory]) {
    if (directory) await rm(directory, { recursive: true, force: true });
  }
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

  await clickMenu({ menuItemId: "reaction:star", pageUrl: pageURL, selectionText: "Some text.", editable: false }, tab);
  await waitForStoredItems(storeDirectory, 1);
  await clickMenu(
    { menuItemId: "reaction:heart", pageUrl: pageURL, mediaType: "image", srcUrl: `${server.origin}/cat.png`, editable: false },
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

test("the context menu holds one item per reaction and no retry item", { skip }, async () => {
  const outcome = await worker.evaluate(async () => {
    const exists = (id) =>
      new Promise((resolve) => chrome.contextMenus.update(id, {}, () => resolve(!chrome.runtime.lastError)));
    return { heart: await exists("reaction:heart"), laugh: await exists("reaction:laugh"), retry: await exists("retry-connection") };
  });
  assert.deepEqual(outcome, { heart: true, laugh: true, retry: false });
});

test("a save from a real tab marks the toolbar button", { skip }, async () => {
  const page = await context.newPage();
  try {
    await page.goto(`${server.origin}/page.html`);
    await page.bringToFront();
    const tabId = await worker.evaluate(async () => (await chrome.tabs.query({ active: true, lastFocusedWindow: true }))[0].id);
    const before = (await storedItems(storeDirectory)).length;
    await clickMenu({ menuItemId: "reaction:laugh", pageUrl: `${server.origin}/page.html`, editable: false }, { id: tabId });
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
