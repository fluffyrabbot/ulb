// The reaction bar on sites other than X, in a real browser, once the person has let
// the extension read every site, and the welcome page that asks for that at install.
// No site is reached: the browser is answered by pages made here, and the service
// worker's way out, the application, is replaced with a stand-in.

import assert from "node:assert/strict";
import test, { after, before } from "node:test";

import { chromiumExecutable, installMockNativeTransport, launchExtension, pngBytes, waitFor } from "./support.js";

const skip = !chromiumExecutable() && "no Chromium build is installed for Playwright";

const ARTICLE_ADDRESS = "https://example.com/article";
const PICTURE_ADDRESS = "https://example.com/picture.png";
const COVERED_ADDRESS = "https://example.com/covered.png";
const PASSED_ADDRESS = "https://example.com/passed.png";
const LINK_ADDRESS = "https://example.com/next";
const X_ADDRESS = "https://x.com/someone/status/1585341984679469056";

/**
 * An article as sites lay one out: a plain picture; one under a layer that takes the
 * click; one under a layer the pointer passes through, the picture itself passing it
 * too; a link; words; and a field to type in.
 */
const ARTICLE_PAGE = `<!doctype html>
<title>An article</title>
<style>
  body { margin: 0; padding: 20px; font: 15px system-ui; }
  img { display: block; width: 240px; height: 120px; }
  .covered, .passed { position: relative; width: 240px; height: 120px; margin-top: 10px; }
  .covered div, .passed div { position: absolute; inset: 0; }
  .passed img { pointer-events: none; }
  p { width: 260px; }
</style>
<img id="picture" src="${PICTURE_ADDRESS}" alt="">
<div class="covered" id="covered"><img src="${COVERED_ADDRESS}" alt=""><div></div></div>
<div class="passed" id="passed"><img src="${PASSED_ADDRESS}" alt=""><div style="pointer-events: none"></div></div>
<p><a id="link" href="/next">The next article</a></p>
<p id="words">Words worth keeping, said plainly.</p>
<p id="plain">Words no one selected.</p>
<input id="field" value="Typed">
<script>
  window.rightClicks = [];
  window.addEventListener("contextmenu", (event) => window.rightClicks.push(event.defaultPrevented));
</script>`;

/** A post on X, which has the bar from its own script: the grant of every site must not add a second. */
const X_PAGE = `<!doctype html>
<title>someone on X</title>
<style>
  body { margin: 0; }
  img { display: block; width: 300px; height: 200px; margin: 40px; }
</style>
<img id="photo" src="https://pbs.twimg.com/media/PHOTO?format=jpg&name=small" alt="">`;

const REACTIONS = [
  { id: "thumbs-up", symbol: "👍", title: "Like" },
  { id: "heart", symbol: "❤️", title: "Love" },
];

let browser;
let worker;

before(async () => {
  if (skip) return;
  browser = await launchExtension({ registerHost: false, hostPermissions: ["http://*/*", "https://*/*"] });
  worker = browser.worker;
  await browser.context.route(/^https:\/\/example\.com\//, (route) => {
    if (route.request().url().endsWith(".png")) return route.fulfill({ status: 200, contentType: "image/png", body: pngBytes });
    return route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: ARTICLE_PAGE });
  });
  await browser.context.route(/^https:\/\/x\.com\//, (route) =>
    route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: X_PAGE }),
  );
  await browser.context.route(/^https:\/\/(pbs|video)\.twimg\.com\//, (route) =>
    route.fulfill({ status: 200, contentType: "image/png", body: pngBytes }),
  );
});

after(async () => {
  await browser?.close();
});

/** Replaces the application with a stand-in that records what it is asked. */
async function standIn() {
  await worker.evaluate((reactions) => {
    globalThis.recorded = [];
    globalThis.universalLikeButtonTestHostHandler = async (request) => {
      globalThis.recorded.push(request);
      if (request.action === "list-reactions") return { ok: true, reactions, revision: "first" };
      return { ok: true, saved: request.kind === "video" ? "file" : request.kind, revision: "first" };
    };
  }, REACTIONS);
  await installMockNativeTransport(worker);
}

const saves = () => worker.evaluate(() => globalThis.recorded.filter((request) => request.action === "save"));

/** Whether the bar's script is registered on every site. */
const isRegistered = () =>
  worker.evaluate(async () => (await chrome.scripting.getRegisteredContentScripts({ ids: ["reaction-bar"] })).length === 1);

async function openArticle(viewport = { width: 1024, height: 768 }, address = ARTICLE_ADDRESS) {
  const page = await browser.context.newPage();
  await page.setViewportSize(viewport);
  await page.goto(address);
  await page.waitForLoadState("load");
  return page;
}

const barCount = (page) => page.evaluate(() => document.querySelectorAll("universal-like-button-bar").length);
const bar = (page) => page.getByRole("dialog");

async function rightClick(page, selector, offset = { x: 0.5, y: 0.5 }) {
  const box = await page.locator(selector).boundingBox();
  const point = { x: box.x + box.width * offset.x, y: box.y + box.height * offset.y };
  await page.mouse.click(point.x, point.y, { button: "right" });
  return point;
}

/** Right-clicks, waits for the bar named `name`, saves with Love, and returns the request sent. */
async function saveWithLove(page, selector, name) {
  await rightClick(page, selector);
  await bar(page).and(page.getByRole("dialog", { name })).waitFor();
  await bar(page).getByRole("button", { name: "Love" }).click();
  await waitFor(async () => (await barCount(page)) === 0, "the bar to close");
  const [request] = await saves();
  return request;
}

const expectedRequest = (kind, fields) => ({
  version: 2,
  action: "save",
  reaction: "heart",
  kind,
  ...fields,
  pageURL: ARTICLE_ADDRESS,
  pageTitle: "An article",
});

test("with every site allowed, the bar's script is registered on every site but X", { skip }, async () => {
  await waitFor(isRegistered, "the bar's script to be registered");
  const [script] = await worker.evaluate(() => chrome.scripting.getRegisteredContentScripts({ ids: ["reaction-bar"] }));
  assert.deepEqual(script.matches, ["http://*/*", "https://*/*"]);
  assert.deepEqual(script.js, ["siteScriptCommon.js", "mediaBar.js"]);
  assert.ok(script.excludeMatches.includes("https://x.com/*"));
});

test("an image on any site is saved by its address, and the right-click is left alone", { skip }, async () => {
  await standIn();
  const article = await openArticle();
  try {
    assert.deepEqual(await saveWithLove(article, "#picture", "Save image with reaction"), expectedRequest("image", { url: PICTURE_ADDRESS }));
    assert.deepEqual(await article.evaluate(() => window.rightClicks), [false]);
  } finally {
    await article.close();
  }
});

test("an image under a layer that takes the click is the one saved", { skip }, async () => {
  await standIn();
  const article = await openArticle();
  try {
    assert.deepEqual(await saveWithLove(article, "#covered", "Save image with reaction"), expectedRequest("image", { url: COVERED_ADDRESS }));
  } finally {
    await article.close();
  }
});

test("an image the pointer passes through is found where it is drawn", { skip }, async () => {
  await standIn();
  const article = await openArticle();
  try {
    assert.deepEqual(await saveWithLove(article, "#passed", "Save image with reaction"), expectedRequest("image", { url: PASSED_ADDRESS }));
  } finally {
    await article.close();
  }
});

test("a link is saved by its whole address", { skip }, async () => {
  await standIn();
  const article = await openArticle();
  try {
    assert.deepEqual(await saveWithLove(article, "#link", "Save link with reaction"), expectedRequest("link", { url: LINK_ADDRESS }));
  } finally {
    await article.close();
  }
});

test("selected text is saved as its words", { skip }, async () => {
  await standIn();
  const article = await openArticle();
  try {
    await article.evaluate(() => {
      const range = document.createRange();
      range.selectNodeContents(document.getElementById("words"));
      getSelection().removeAllRanges();
      getSelection().addRange(range);
    });
    assert.deepEqual(
      await saveWithLove(article, "#words", "Save selected text with reaction"),
      expectedRequest("text", { text: "Words worth keeping, said plainly." }),
    );
  } finally {
    await article.close();
  }
});

test("words no one selected and a field being typed in show nothing", { skip }, async () => {
  await standIn();
  const article = await openArticle();
  try {
    await rightClick(article, "#plain", { x: 0.2, y: 0.5 });
    await rightClick(article, "#field");
    await new Promise((resolve) => setTimeout(resolve, 300));
    assert.equal(await barCount(article), 0);
  } finally {
    await article.close();
  }
});

test("at 320 pixels the bar stays inside the window", { skip }, async () => {
  await standIn();
  const article = await openArticle({ width: 320, height: 640 });
  try {
    await rightClick(article, "#picture", { x: 0.9, y: 0.5 });
    await bar(article).getByRole("button", { name: "Love" }).waitFor();
    const box = await bar(article).boundingBox();
    assert.ok(box.x >= 0 && box.x + box.width <= 320, "the bar is inside the window");
  } finally {
    await article.close();
  }
});

test("on X the page keeps the one bar its own script shows", { skip }, async () => {
  await standIn();
  const post = await openArticle({ width: 1024, height: 768 }, X_ADDRESS);
  try {
    await rightClick(post, "#photo");
    await bar(post).getByRole("button", { name: "Love" }).waitFor();
    assert.equal(await barCount(post), 1);
    await bar(post).getByRole("button", { name: "Love" }).click();
    await waitFor(async () => (await barCount(post)) === 0, "the bar to close");
    const [request] = await saves();
    // Found as X serves it, at the size it was posted.
    assert.equal(request.url, "https://pbs.twimg.com/media/PHOTO?format=jpg&name=orig");
  } finally {
    await post.close();
  }
});

test("turned off, the bar leaves new pages; turned on, it reaches pages already open", { skip }, async () => {
  await standIn();
  await worker.evaluate(() => chrome.storage.local.set({ showsReactionBarEverywhere: false }));
  await waitFor(async () => !(await isRegistered()), "the bar's script to be removed");
  const article = await openArticle();
  try {
    await rightClick(article, "#picture");
    await new Promise((resolve) => setTimeout(resolve, 300));
    assert.equal(await barCount(article), 0);

    await worker.evaluate(() => chrome.storage.local.set({ showsReactionBarEverywhere: true }));
    await waitFor(isRegistered, "the bar's script to be registered again");
    await waitFor(async () => {
      await rightClick(article, "#picture");
      return (await barCount(article)) === 1;
    }, "the open page to show the bar");
  } finally {
    await article.close();
  }
});

test("without leave to read every site, nothing is registered, and the welcome page asks once", { skip }, async () => {
  const fresh = await launchExtension({ registerHost: false, keepsWelcome: true });
  try {
    assert.equal(
      (await fresh.worker.evaluate(() => chrome.scripting.getRegisteredContentScripts({ ids: ["reaction-bar"] }))).length,
      0,
    );
    const welcome = fresh.welcome;
    await welcome.getByRole("button", { name: "Show reactions on every site" }).waitFor();
    // The browser's own style for an extension's pages shrinks text the page does not size on its body.
    assert.equal(await welcome.locator("main > p").first().evaluate((element) => getComputedStyle(element).fontSize), "15px");
    for (const width of [1024, 320]) {
      await welcome.setViewportSize({ width, height: 700 });
      const scrollWidth = await welcome.evaluate(() => document.documentElement.scrollWidth);
      assert.ok(scrollWidth <= width, `the welcome page is ${scrollWidth}px wide in a ${width}px window`);
      for (const button of await welcome.getByRole("button").all()) {
        const box = await button.boundingBox();
        assert.ok(box.x >= 0 && box.x + box.width <= width, "a button is cut off");
      }
    }
    if (process.env.LIKE_BUTTON_RENDER_DIRECTORY) {
      await welcome.screenshot({ path: `${process.env.LIKE_BUTTON_RENDER_DIRECTORY}/welcome-320.png` });
    }
    await welcome.getByRole("button", { name: "Not now" }).click();
    await welcome.getByRole("status").filter({ hasText: "The reactions stay in the right-click menu" }).waitFor();
    assert.equal(await welcome.getByRole("button", { name: "Show reactions on every site" }).isVisible(), false);
  } finally {
    await fresh.close();
  }
});

test("media bar falls back cleanly when Element.prototype.checkVisibility is unavailable", { skip }, async () => {
  await standIn();
  const article = await browser.context.newPage();
  try {
    await article.addInitScript(() => {
      Element.prototype.checkVisibility = undefined;
    });
    await article.setViewportSize({ width: 1024, height: 768 });
    await article.goto(ARTICLE_ADDRESS);
    await article.waitForLoadState("load");
    await rightClick(article, "#passed");
    await bar(article).getByRole("button", { name: "Like" }).click();
    await bar(article).getByRole("status").filter({ hasText: "Saved under Like." }).waitFor();
    const recorded = await saves();
    assert.equal(recorded.at(-1).url, PASSED_ADDRESS);
  } finally {
    await article.close();
  }
});
