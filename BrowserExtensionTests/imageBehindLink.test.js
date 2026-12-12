// "Save image behind link": the search that runs inside a page, on fixture pages, and
// the whole path from a menu click through that search to the store.

import assert from "node:assert/strict";
import test, { after, before } from "node:test";
import { chromium } from "playwright";

import { imageBehindLink } from "../BrowserExtension/imageBehindLink.js";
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

const executablePath = chromiumExecutable();
const skipSearch = !executablePath && "no Chromium build is installed for Playwright";
const skipPath = (!hostIsBuilt && notBuiltReason) || skipSearch;

const html = (body) => ({ type: "text/html; charset=utf-8", body: `<!doctype html><title>A fixture</title>${body}` });
const png = { type: "image/png", body: pngBytes };

/** One link with the given images, each `[file, side]` a square image. */
const card = (images, style = "") =>
  `<a href="/destination" style="display:block;${style}">${images
    .map(([file, side]) => `<img src="/${file}" width="${side}" height="${side}">`)
    .join("")}</a>`;

const routes = {
  "/photo.png": png,
  "/avatar.png": png,
  "/small.png": png,
  "/elsewhere.png": png,
  // The case the menu exists for: a page covers its image, so the browser reports only the link.
  "/covered.html": html(`
    <a href="/destination" style="display:block;position:relative;width:300px;height:200px">
      <img src="/photo.png" width="300" height="200">
      <img src="/avatar.png" width="32" height="32" style="position:absolute;left:4px;top:4px">
      <div style="position:absolute;inset:0"></div>
    </a>`),
  "/laid-over.html": html(`
    <div style="position:relative;width:300px;height:200px">
      <img src="/photo.png" width="300" height="200">
      <a href="/destination" style="position:absolute;inset:0"></a>
    </div>
    <img src="/elsewhere.png" width="400" height="400">`),
  "/background.html": html(`
    <a href="/destination" style="display:block;width:300px">
      <div style="height:200px;background-image:url('/photo.png')"></div>
    </a>`),
  "/background-around-image.html": html(`
    <a href="/destination" style="display:block;width:300px">
      <div style="height:200px;background-image:url('/elsewhere.png')">
        <img src="/photo.png" width="300" height="200">
      </div>
    </a>`),
  "/text-link.html": html(`
    <p><a href="/destination">Read more</a></p>
    <img src="/elsewhere.png" width="300" height="200">`),
  "/shared-address.html": html(card([["small.png", 100]]) + card([["photo.png", 300]])),
  "/shared-address-off-screen.html": html(card([["small.png", 100]]) + card([["photo.png", 300]], "margin-top:5000px")),
  "/shadow-tree.html": html(`
    <div id="host"></div>
    <script>
      document.getElementById("host").attachShadow({ mode: "open" }).innerHTML =
        '<a href="/destination"><img src="/photo.png" width="300" height="200"></a>';
    </script>`),
};

let server;
let plainBrowser;

before(async () => {
  if (skipSearch) return;
  server = await startServer(routes);
  plainBrowser = await chromium.launch({ executablePath });
});

after(async () => {
  await plainBrowser?.close();
  await server?.stop();
});

/** What the search returns on a fixture page for the link the fixtures all use. */
async function searchResult(pathname, linkAddress = `${server.origin}/destination`) {
  const page = await plainBrowser.newPage({ viewport: { width: 800, height: 600 } });
  try {
    await page.goto(`${server.origin}${pathname}`);
    return await page.evaluate(imageBehindLink, linkAddress);
  } finally {
    await page.close();
  }
}

test("the search uses nothing declared outside its own body", () => {
  // The browser runs the function's text in the page, where this module does not exist.
  const source = imageBehindLink.toString();
  assert.doesNotThrow(() => new Function(`return (${source});`));
  assert.ok(!/\bimport\b|\bchrome\b|\bbrowser\b/.test(source));
});

test("an image inside the link is found under the element covering it, the largest first", { skip: skipSearch }, async () => {
  assert.equal(await searchResult("/covered.html"), `${server.origin}/photo.png`);
});

test("a link laid over an image finds that image and no other", { skip: skipSearch }, async () => {
  assert.equal(await searchResult("/laid-over.html"), `${server.origin}/photo.png`);
});

test("a background image inside the link is found", { skip: skipSearch }, async () => {
  assert.equal(await searchResult("/background.html"), `${server.origin}/photo.png`);
});

test("an image element is preferred to a background image around it", { skip: skipSearch }, async () => {
  assert.equal(await searchResult("/background-around-image.html"), `${server.origin}/photo.png`);
});

test("a link in an open shadow tree is searched", { skip: skipSearch }, async () => {
  assert.equal(await searchResult("/shadow-tree.html"), `${server.origin}/photo.png`);
});

test("a text link with no image behind it finds nothing", { skip: skipSearch }, async () => {
  assert.equal(await searchResult("/text-link.html"), null);
});

test("an address no link on the page has finds nothing", { skip: skipSearch }, async () => {
  assert.equal(await searchResult("/covered.html", `${server.origin}/another`), null);
  assert.equal(await searchResult("/covered.html", "http://["), null);
});

test("of two links with one address, the larger image wins", { skip: skipSearch }, async () => {
  assert.equal(await searchResult("/shared-address.html"), `${server.origin}/photo.png`);
});

test("an image on screen is preferred to a larger one scrolled out of view", { skip: skipSearch }, async () => {
  assert.equal(await searchResult("/shared-address-off-screen.html"), `${server.origin}/small.png`);
});

// The whole path. A dispatched click does not let the extension read the tab as a real
// one does, so this browser loads a copy of the extension allowed to read the fixtures.

let browser;

before(async () => {
  if (skipPath) return;
  browser = await launchExtension({ hostPermissions: ["http://127.0.0.1/*"] });
});

after(async () => {
  await browser?.close();
});

/** Opens a fixture, clicks a reaction under "Save image behind link" there, and returns the tab's id. */
async function clickBehindLink(page, pathname, reactionId) {
  const pageURL = `${server.origin}${pathname}`;
  await page.goto(pageURL);
  await page.bringToFront();
  const { worker } = browser;
  const tabId = await worker.evaluate(async () => (await chrome.tabs.query({ active: true, lastFocusedWindow: true }))[0].id);
  const info = {
    menuItemId: `save:image-behind-link:${reactionId}`,
    pageUrl: pageURL, linkUrl: `${server.origin}/destination`, frameId: 0, editable: false,
  };
  await worker.evaluate(
    ([info, tab]) => chrome.contextMenus.onClicked.dispatch(info, tab),
    [info, { id: tabId, url: pageURL, title: "A fixture" }],
  );
  return tabId;
}

const badge = (tabId) => browser.worker.evaluate((tabId) => chrome.action.getBadgeText({ tabId }), tabId);
const title = (tabId) => browser.worker.evaluate((tabId) => chrome.action.getTitle({ tabId }), tabId);

test("a click on a covered image's link stores the image, not the link", { skip: skipPath }, async () => {
  const page = await browser.context.newPage();
  try {
    const before = (await storedItems(browser.storeDirectory)).length;
    const tabId = await clickBehindLink(page, "/covered.html", "star");
    const items = await waitForStoredItems(browser.storeDirectory, before + 1);
    assert.equal(items.length, before + 1);
    const item = items.find((candidate) => candidate.reactionIdentifier === "star");
    assert.match(item.payload.image?.fileName ?? "", /^\d{4}-\d{2}-\d{2} \d{2}\.\d{2} .+\.png$/);
    assert.equal(item.provenance.sourceURL, `${server.origin}/photo.png`);
    assert.equal(item.provenance.pageURL, `${server.origin}/covered.html`);
    await waitFor(async () => (await badge(tabId)) === "✓", "the saved mark on the toolbar button");
    assert.equal(await title(tabId), "Image behind link saved");
  } finally {
    await page.close();
  }
});

test("a click on a link with no image behind it stores nothing and says so", { skip: skipPath }, async () => {
  const page = await browser.context.newPage();
  try {
    const before = (await storedItems(browser.storeDirectory)).length;
    const tabId = await clickBehindLink(page, "/text-link.html", "heart");
    await waitFor(async () => (await badge(tabId)) === "!", "the failure mark on the toolbar button");
    assert.match(await title(tabId), /No image was found behind that link/);
    assert.equal((await storedItems(browser.storeDirectory)).length, before);
    // A failure stays marked, with why, after a success's mark would have gone.
    await new Promise((resolve) => setTimeout(resolve, 3000));
    assert.equal(await badge(tabId), "!");
    assert.match(await title(tabId), /No image was found behind that link/);
  } finally {
    await page.close();
  }
});
