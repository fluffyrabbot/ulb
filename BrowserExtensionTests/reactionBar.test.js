// The pointer capture bar across the open web and bundled sites, in a real browser,
// plus the welcome page onboarding flow. No external site is reached: routes fulfill
// synthetic HTML/media pages, and the native host is replaced with a stand-in.

import { inspectCaptureBar } from "./closedShadowRoot.test.js";
import assert from "node:assert/strict";
import test, { after, before } from "node:test";

import {
  CAPTURE_BAR_SCRIPTS,
  CAPTURE_BAR_AVAILABILITY_PRESETS,
  CAPTURE_BAR_DEFAULTS,
  CAPTURE_BAR_SCRIPT_IDENTIFIER,
  CAPTURE_BAR_SETTING_KEY,
} from "../BrowserExtension/protocol.js";
import { chromiumExecutable, installMockNativeTransport, launchExtension, pngBytes, waitFor, waitForCaptureBarListener } from "./support.js";

const skip = !chromiumExecutable() && "no Chromium build is installed for Playwright";

const ARTICLE_ADDRESS = "https://example.com/article";
const PICTURE_ADDRESS = "https://example.com/picture.png";
const COVERED_ADDRESS = "https://example.com/covered.png";
const PASSED_ADDRESS = "https://example.com/passed.png";
const BACKGROUND_ADDRESS = "https://example.com/hero.png";
const LINKED_IMAGE_ADDRESS = "https://example.com/album.png";
const LINK_ADDRESS = "https://example.com/next";
const ALBUM_ADDRESS = "https://example.com/album";
const X_ADDRESS = "https://x.com/someone/status/1585341984679469056";
const GITHUB_ADDRESS = "https://github.com/fluffyrabbot/ulb";

const ARTICLE_PAGE = `<!doctype html>
<title>An article</title>
<style>
  body { margin: 0; padding: 20px; font: 15px system-ui; }
  img { display: block; width: 240px; height: 120px; }
  .covered, .passed { position: relative; width: 240px; height: 120px; margin-top: 10px; }
  .covered div, .passed div { position: absolute; inset: 0; }
  .passed img { pointer-events: none; }
  #bg-hero { width: 200px; height: 100px; margin-top: 10px; background-image: url("${BACKGROUND_ADDRESS}"); background-size: cover; }
  #linked-photo { display: inline-block; margin-top: 10px; }
  p { width: 260px; }
  pre, blockquote { width: 280px; padding: 8px; background: #eee; }
</style>
<img id="picture" src="${PICTURE_ADDRESS}" alt="">
<div class="covered" id="covered"><img src="${COVERED_ADDRESS}" alt=""><div></div></div>
<div class="passed" id="passed"><img src="${PASSED_ADDRESS}" alt=""><div style="pointer-events: none"></div></div>
<div id="bg-hero"></div>
<a id="linked-photo" href="/album"><img src="${LINKED_IMAGE_ADDRESS}" alt="Album cover"></a>
<svg id="diagram" width="120" height="80" xmlns="http://www.w3.org/2000/svg"><title>System diagram</title><rect width="120" height="80" fill="#0a84ff"/></svg>
<canvas id="chart" width="120" height="80" aria-label="Trend chart"></canvas>
<p><a id="link" href="/next">The next article</a></p>
<p id="words">Words worth keeping, said plainly.</p>
<pre id="snippet"><code class="language-swift">let answer = 42</code></pre>
<pre id="fenced-snippet"><code class="language-markdown">Use \`\`\`js for blocks</code></pre>
<blockquote id="quote">Simple things should be simple.</blockquote>
<figure id="cited-figure">
  <blockquote id="cited-quote" cite="https://example.com/alan-kay">Simple things should be simple, complex things should be possible.</blockquote>
  <figcaption>— Alan Kay</figcaption>
</figure>
<div id="article-card" itemscope itemtype="https://schema.org/Article">
  <h2 itemprop="headline"><a itemprop="url" href="/deep-dive">Deep Dive into Local Archives</a></h2>
  <p id="card-body">A summary inside an article card.</p>
</div>
<p id="plain">Words no one selected.</p>
<input id="field" value="Typed">
<script>
  const ctx = document.getElementById("chart").getContext("2d");
  ctx.fillStyle = "#34c759";
  ctx.fillRect(0, 0, 120, 80);
  window.rightClicks = [];
  window.addEventListener("contextmenu", (event) => window.rightClicks.push(event.defaultPrevented));
</script>`;

const X_PAGE = `<!doctype html>
<title>someone on X</title>
<style>
  body { margin: 0; }
  img { display: block; width: 300px; height: 200px; margin: 40px; }
</style>
<img id="photo" src="https://pbs.twimg.com/media/PHOTO?format=jpg&name=small" alt="">`;

const GITHUB_PAGE = `<!doctype html>
<title>fluffyrabbot/ulb</title>
<meta property="og:title" content="GitHub - fluffyrabbot/ulb">
<style>body { margin: 0; padding: 40px; font: 15px system-ui; }</style>
<main id="repo-content">
  <h1 id="repo-heading">fluffyrabbot/ulb</h1>
  <div class="starring-container">
    <button data-testid="star-button" aria-label="Star this repository">Star</button>
  </div>
</main>`;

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

async function standIn({ availability, captureBar } = {}) {
  const config = {
    ...CAPTURE_BAR_DEFAULTS,
    ...(availability ? { availability, enabledTargets: [...CAPTURE_BAR_AVAILABILITY_PRESETS[availability]] } : {}),
    ...(captureBar ?? {}),
    hostRules: { ...(captureBar?.hostRules ?? {}) },
  };
  await worker.evaluate(
    ({ key, value }) => chrome.storage.local.set({ [key]: value }),
    { key: CAPTURE_BAR_SETTING_KEY, value: config },
  );
  await worker.evaluate(
    ({ reactions, config }) => {
      globalThis.recorded = [];
      globalThis.universalLikeButtonTestHostHandler = async (request) => {
        globalThis.recorded.push(request);
        const state = { revision: "first", captureBar: config };
        if (request.action === "list-reactions") return { ok: true, reactions, state };
        return { ok: true, saved: request.kind === "video" ? "file" : request.kind, state };
      };
    },
    { reactions: REACTIONS, config },
  );
  await installMockNativeTransport(worker);
}

const saves = () => worker.evaluate(() => globalThis.recorded.filter((request) => request.action === "save"));

const isRegistered = () =>
  worker.evaluate(async (id) => (await chrome.scripting.getRegisteredContentScripts({ ids: [id] })).length === 1, CAPTURE_BAR_SCRIPT_IDENTIFIER);

async function openArticle(viewport = { width: 1024, height: 768 }, address = ARTICLE_ADDRESS) {
  const page = await browser.context.newPage();
  await page.setViewportSize(viewport);
  await page.goto(address);
  await page.waitForLoadState("load");
  return page;
}

const barCount = (page) => page.evaluate(() => document.querySelectorAll("[data-universal-like-button-bar]").length);
const bar = (page) => page.getByRole("dialog");

/**
 * Right-clicks `selector` once the bar listens for it, unless `listening` is false: a
 * right-click made where the bar does not listen, to show that nothing opens.
 */
async function rightClick(page, selector, offset = { x: 0.5, y: 0.5 }, { listening = true } = {}) {
  if (listening) await waitForCaptureBarListener(page);
  const locator = page.locator(selector);
  let box = await locator.boundingBox();
  const viewport = page.viewportSize();
  let point = { x: box.x + box.width * offset.x, y: box.y + box.height * offset.y };
  if (point.x < 0 || point.y < 0 || point.x > viewport.width || point.y > viewport.height) {
    await locator.scrollIntoViewIfNeeded();
    await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    box = await locator.boundingBox();
    point = { x: box.x + box.width * offset.x, y: box.y + box.height * offset.y };
  }
  await page.mouse.click(point.x, point.y, { button: "right" });
  await inspectCaptureBar(page);
  return point;
}

async function saveWithLove(page, selector, name) {
  await rightClick(page, selector);
  await bar(page).and(page.getByRole("dialog", { name })).waitFor();
  await bar(page).locator(".reactions").getByRole("button", { name: "Love" }).click();
  await waitFor(async () => (await barCount(page)) === 0, "the bar to close");
  const list = await saves();
  return list.at(-1);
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

test("with every site allowed, the capture bar script is registered on all sites except the seven bundled sites", { skip }, async () => {
  await waitFor(isRegistered, "the capture bar script to be registered");
  const [script] = await worker.evaluate(
    (id) => chrome.scripting.getRegisteredContentScripts({ ids: [id] }),
    CAPTURE_BAR_SCRIPT_IDENTIFIER,
  );
  assert.deepEqual(script.matches, ["http://*/*", "https://*/*"]);
  assert.deepEqual(script.js, CAPTURE_BAR_SCRIPTS);
  for (const hostPattern of [
    "https://x.com/*",
    "https://bsky.app/*",
    "https://*.reddit.com/*",
    "https://www.youtube.com/*",
    "https://github.com/*",
    "https://*.pinterest.com/*",
    "https://discord.com/*",
  ]) {
    assert.ok(script.excludeMatches.includes(hostPattern), `expected ${hostPattern} in excludeMatches`);
  }
  assert.equal(await worker.evaluate(() => chrome.action.getBadgeText({})), "");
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

test("CSS backgrounds and canvases are saved as images and SVG markup stays on the page", { skip }, async () => {
  await standIn();
  const article = await openArticle();
  try {
    assert.deepEqual(
      await saveWithLove(article, "#bg-hero", "Save image with reaction"),
      expectedRequest("image", { url: BACKGROUND_ADDRESS }),
    );

    await rightClick(article, "#diagram");
    assert.equal(await bar(article).getByRole("button", { name: /^Graphic/ }).count(), 0);
    await article.keyboard.press("Escape");

    const canvasRequest = await saveWithLove(article, "#chart", "Save image with reaction");
    assert.equal(canvasRequest.kind, "image");
    assert.equal(canvasRequest.title, "Trend chart");
    assert.ok(canvasRequest.url.startsWith("data:image/png;base64,"), "canvas exported as PNG data URI");
  } finally {
    await article.close();
  }
});

test("a link preserves its visible label as title, and linked images let you switch between Image and Link", { skip }, async () => {
  await standIn();
  const article = await openArticle();
  try {
    assert.deepEqual(
      await saveWithLove(article, "#link", "Save link with reaction"),
      expectedRequest("link", { url: LINK_ADDRESS, title: "The next article" }),
    );

    await rightClick(article, "#linked-photo");
    await bar(article).and(article.getByRole("dialog", { name: "Save image with reaction" })).waitFor();
    await bar(article).locator(".candidates").getByRole("button", { name: /^Link/ }).click();
    await bar(article).and(article.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
    await bar(article).locator(".reactions").getByRole("button", { name: "Love" }).click();
    await waitFor(async () => (await barCount(article)) === 0, "the bar to close");
    const request = (await saves()).at(-1);
    assert.equal(request.kind, "link");
    assert.equal(request.url, ALBUM_ADDRESS);
  } finally {
    await article.close();
  }
});

test("selected text, fenced code blocks, cited blockquotes, and article cards are saved with rich context", { skip }, async () => {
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

    await article.evaluate(() => getSelection().removeAllRanges());
    const codeRequest = await saveWithLove(article, "#snippet", "Save code with reaction");
    assert.equal(codeRequest.kind, "text");
    assert.equal(codeRequest.text, "```swift\nlet answer = 42\n```");
    assert.equal(codeRequest.title, "swift snippet — An article");

    const nestedFenceRequest = await saveWithLove(article, "#fenced-snippet", "Save code with reaction");
    assert.equal(nestedFenceRequest.kind, "text");
    assert.equal(nestedFenceRequest.text, "````markdown\nUse ```js for blocks\n````");

    const quoteRequest = await saveWithLove(article, "#quote", "Save quote with reaction");
    assert.equal(quoteRequest.kind, "text");
    assert.equal(quoteRequest.text, "Simple things should be simple.");
    assert.equal(quoteRequest.title, "Quote — An article");

    const citedQuoteRequest = await saveWithLove(article, "#cited-quote", "Save quote with reaction");
    assert.equal(citedQuoteRequest.kind, "text");
    assert.equal(
      citedQuoteRequest.text,
      "Simple things should be simple, complex things should be possible.\n— Alan Kay (https://example.com/alan-kay)",
    );
    assert.equal(citedQuoteRequest.title, "Quote by Alan Kay");

    const cardRequest = await saveWithLove(article, "#card-body", "Save link with reaction");
    assert.equal(cardRequest.kind, "link");
    assert.equal(cardRequest.url, "https://example.com/deep-dive");
    assert.equal(cardRequest.title, "Deep Dive into Local Archives");
  } finally {
    await article.close();
  }
});

test("bare text saves the page in everywhere mode while editable fields stay clean, and content-only hides bare page", { skip }, async () => {
  await standIn();
  const article = await openArticle();
  try {
    await rightClick(article, "#field");
    await new Promise((resolve) => setTimeout(resolve, 250));
    assert.equal(await barCount(article), 0);

    assert.deepEqual(
      await saveWithLove(article, "#plain", "Save page with reaction"),
      expectedRequest("page", {}),
    );
  } finally {
    await article.close();
  }

  await standIn({ availability: "content-only" });
  const contentOnly = await openArticle();
  try {
    await rightClick(contentOnly, "#plain", { x: 0.2, y: 0.5 });
    await new Promise((resolve) => setTimeout(resolve, 250));
    assert.equal(await barCount(contentOnly), 0);
  } finally {
    await contentOnly.close();
  }
});

test("at 320 pixels the bar stays inside the window", { skip }, async () => {
  await standIn();
  const article = await openArticle({ width: 320, height: 640 });
  try {
    await rightClick(article, "#picture", { x: 0.9, y: 0.5 });
    await bar(article).locator(".reactions").getByRole("button", { name: "Love" }).waitFor();
    const box = await bar(article).boundingBox();
    assert.ok(box.x >= 0 && box.x + box.width <= 320, "the bar is inside the window");
  } finally {
    await article.close();
  }
});

test("on X the page keeps the one bar its own bundled script shows", { skip }, async () => {
  await standIn();
  const post = await openArticle({ width: 1024, height: 768 }, X_ADDRESS);
  try {
    await rightClick(post, "#photo");
    await bar(post).locator(".reactions").getByRole("button", { name: "Love" }).waitFor();
    assert.equal(await barCount(post), 1);
    await bar(post).locator(".reactions").getByRole("button", { name: "Love" }).click();
    await waitFor(async () => (await barCount(post)) === 0, "the bar to close");
    const [request] = await saves();
    assert.equal(request.url, "https://pbs.twimg.com/media/PHOTO?format=jpg&name=orig");
  } finally {
    await post.close();
  }
});

test("switching siteScope away from all-sites unregisters the dynamic bar and restoring it reaches open tabs", { skip }, async () => {
  await standIn();
  await worker.evaluate(
    ({ key, value }) => chrome.storage.local.set({ [key]: value }),
    { key: CAPTURE_BAR_SETTING_KEY, value: { ...CAPTURE_BAR_DEFAULTS, siteScope: "integrated-sites-only" } },
  );
  await waitFor(async () => !(await isRegistered()), "the bar's script to be removed");
  const article = await openArticle();
  try {
    await rightClick(article, "#picture", { x: 0.5, y: 0.5 }, { listening: false });
    await new Promise((resolve) => setTimeout(resolve, 300));
    assert.equal(await barCount(article), 0);

    await worker.evaluate(
      ({ key, value }) => chrome.storage.local.set({ [key]: value }),
      { key: CAPTURE_BAR_SETTING_KEY, value: { ...CAPTURE_BAR_DEFAULTS, siteScope: "all-sites" } },
    );
    await waitFor(isRegistered, "the bar's script to be registered again");
    await waitFor(async () => {
      await rightClick(article, "#picture");
      return (await barCount(article)) === 1;
    }, "the open page to show the bar");
  } finally {
    await article.close();
  }
});

test("without all-sites permission, dynamic registration stays off, bundled sites still work, and the welcome page asks once", { skip }, async () => {
  const fresh = await launchExtension({ registerHost: false, keepsWelcome: true });
  try {
    assert.equal(
      (await fresh.worker.evaluate((id) => chrome.scripting.getRegisteredContentScripts({ ids: [id] }), CAPTURE_BAR_SCRIPT_IDENTIFIER)).length,
      0,
    );
    await waitFor(
      async () => (await fresh.worker.evaluate(() => chrome.action.getBadgeText({}))) === "?",
      "permission-needed badge on the toolbar button",
    );
    assert.match(await fresh.worker.evaluate(() => chrome.action.getTitle({})), /grant browser access for all sites/i);
    const welcome = fresh.welcome;
    await welcome.getByRole("button", { name: "Show reactions on every site" }).waitFor();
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
    await welcome.getByRole("status").filter({ hasText: "the bar works on X, Bluesky, Reddit, YouTube, GitHub, Pinterest, and Discord" }).waitFor();
    assert.equal(await welcome.getByRole("button", { name: "Show reactions on every site" }).isVisible(), false);

    // Bundled sites (e.g. GitHub) still get the pointer capture bar without ALL_SITES permission.
    await fresh.worker.evaluate((reactions) => {
      globalThis.freshRecorded = [];
      globalThis.universalLikeButtonTestHostHandler = async (request) => {
        globalThis.freshRecorded.push(request);
        const state = { revision: "first" };
        if (request.action === "list-reactions") return { ok: true, reactions, state };
        return { ok: true, saved: "link", state };
      };
    }, REACTIONS);
    await installMockNativeTransport(fresh.worker);
    await fresh.context.route(/^https:\/\/github\.com\//, (route) =>
      route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: GITHUB_PAGE }),
    );
    const repoPage = await fresh.context.newPage();
    try {
      await repoPage.setViewportSize({ width: 1024, height: 768 });
      await repoPage.goto(GITHUB_ADDRESS);
      await rightClick(repoPage, "#repo-heading");
      await repoPage.getByRole("dialog", { name: "Save link with reaction" }).waitFor();
      await repoPage.getByRole("dialog").locator(".reactions").getByRole("button", { name: "Love" }).click();
      await waitFor(
        async () => (await fresh.worker.evaluate(() => globalThis.freshRecorded.some((r) => r.action === "save"))),
        "GitHub bundled save to reach host",
      );
      const saved = await fresh.worker.evaluate(() => globalThis.freshRecorded.find((r) => r.action === "save"));
      assert.equal(saved.kind, "link");
      assert.equal(saved.url, GITHUB_ADDRESS);
    } finally {
      await repoPage.close();
    }
  } finally {
    await fresh.close();
  }
});

test("capture bar falls back cleanly when Element.prototype.checkVisibility is unavailable", { skip }, async () => {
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
    await bar(article).locator(".reactions").getByRole("button", { name: "Like" }).click();
    await bar(article).getByRole("status").filter({ hasText: "Saved under Like." }).waitFor();
    const recorded = await saves();
    assert.equal(recorded.at(-1).url, PASSED_ADDRESS);
  } finally {
    await article.close();
  }
});
