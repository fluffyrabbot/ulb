// Tier 1 site-capture integration tests across Bluesky, Reddit (modern shreddit-post
// and old.reddit.com), YouTube (watch and Shorts), and Pinterest (grid and closeup)
// without ALL_SITES host permission, plus keyboard-command capture (`open-capture-bar`)
// including on-demand injection and 1-9 direct reaction saves.

import { inspectCaptureBar } from "./closedShadowRoot.test.js";
import assert from "node:assert/strict";
import path from "node:path";
import test, { after, before } from "node:test";
import { chromium } from "playwright";

import {
  CAPTURE_BAR_DEFAULTS,
  CAPTURE_BAR_SETTING_KEY,
  OPEN_CAPTURE_BAR_COMMAND,
} from "../BrowserExtension/protocol.js";
import { chromiumExecutable, extensionDirectory, installMockNativeTransport, launchExtension, pngBytes, waitFor } from "./support.js";

const skip = !chromiumExecutable() && "no Chromium build is installed for Playwright";

const REACTIONS = [
  { id: "thumbs-up", symbol: "👍", title: "Like" },
  { id: "heart", symbol: "❤️", title: "Love" },
  { id: "star", symbol: "⭐️", title: "Favorite" },
];

const BLUESKY_URL = "https://bsky.app/profile/alice.bsky.social/post/3k7abc";
const BLUESKY_THUMB = "https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:alice/bafkrei123@jpeg";
const BLUESKY_FULL = "https://cdn.bsky.app/img/feed_fullsize/plain/did:plc:alice/bafkrei123@jpeg";
const BLUESKY_PAGE = `<!doctype html>
<title>Alice on Bluesky</title>
<style>
  body { margin: 0; padding: 40px; font: 15px system-ui; }
  .post { width: 320px; margin: 0 auto; }
  .photo-wrap { position: relative; width: 300px; height: 180px; }
  .photo-wrap img { width: 100%; height: 100%; display: block; pointer-events: none; }
  .photo-wrap .overlay { position: absolute; inset: 0; }
</style>
<div class="post" data-testid="feedItem-by-alice.bsky.social">
  <a href="/profile/alice.bsky.social">Alice Example @alice.bsky.social</a>
  <a href="/profile/alice.bsky.social/post/3k7abc">2h</a>
  <div data-testid="postText">Morning mist over the ridge.</div>
  <div class="photo-wrap" id="bsky-photo">
    <img src="${BLUESKY_THUMB}" alt="Misty ridge">
    <div class="overlay"></div>
  </div>
</div>`;

const REDDIT_MODERN_URL = "https://www.reddit.com/r/swift/comments/abc123/local_first_archives/";
const REDDIT_PREVIEW_IMG = "https://preview.redd.it/ridge-preview.jpg?width=640";
const REDDIT_FULL_IMG = "https://i.redd.it/ridge-full.jpg";
const REDDIT_MODERN_PAGE = `<!doctype html>
<title>Local-first archives : r/swift</title>
<style>
  body { margin: 0; padding: 40px; font: 15px system-ui; }
  shreddit-post { display: block; width: 320px; margin: 0 auto; }
  shreddit-post img { display: block; width: 300px; height: 180px; }
</style>
<shreddit-post
  permalink="/r/swift/comments/abc123/local_first_archives/"
  post-title="Local-first archives"
  subreddit-prefixed-name="r/swift"
  post-type="image"
  content-href="${REDDIT_FULL_IMG}">
  <div slot="text-body">Plain files outlive every SaaS database.</div>
  <img id="shreddit-img" src="${REDDIT_PREVIEW_IMG}" alt="Archive diagram">
</shreddit-post>`;

const REDDIT_OLD_URL = "https://old.reddit.com/r/programming/";
const REDDIT_OLD_THUMB = "https://b.thumbs.redditmedia.com/tiny.jpg";
const REDDIT_OLD_FULL = "https://i.redd.it/old-full.png";
const REDDIT_OLD_PAGE = `<!doctype html>
<title>programming</title>
<style>
  body { margin: 0; padding: 40px; font: 15px system-ui; }
  .thing.link { width: 360px; margin: 0 auto; }
  .thing.link img { display: block; width: 140px; height: 100px; }
</style>
<div class="thing link"
  data-permalink="/r/programming/comments/xyz789/simple_tools/"
  data-subreddit-prefixed="r/programming"
  data-url="${REDDIT_OLD_FULL}">
  <a class="thumbnail" href="${REDDIT_OLD_FULL}"><img id="old-reddit-img" src="${REDDIT_OLD_THUMB}" alt=""></a>
  <a class="title" href="/r/programming/comments/xyz789/simple_tools/">Simple tools last longer</a>
  <div class="expando"><div class="usertext-body">Write less code, test the edges.</div></div>
</div>`;

const YOUTUBE_WATCH_URL = "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s";
const YOUTUBE_SHORTS_URL = "https://www.youtube.com/shorts/AbCdEf12345";
const YOUTUBE_PAGE = `<!doctype html>
<title>(3) Architecture Walkthrough - YouTube</title>
<style>
  body { margin: 0; padding: 40px; font: 15px system-ui; }
  #movie_player { width: 420px; height: 240px; margin: 0 auto; background: #111; color: #fff; }
  video { width: 100%; height: 100%; display: block; }
  ytd-comments { display: block; width: 420px; margin: 20px auto; }
</style>
<div id="movie_player"><video id="yt-video" src="blob:https://www.youtube.com/1234"></video></div>
<ytd-watch-metadata><h1 id="yt-title">Architecture Walkthrough</h1></ytd-watch-metadata>
<ytd-comments><a id="comment-link" href="https://example.com/reference">Reference notes</a></ytd-comments>`;

const PINTEREST_GRID_URL = "https://www.pinterest.com/ideas/";
const PINTEREST_CLOSEUP_URL = "https://www.pinterest.com/pin/9876543210/";
const PINTEREST_SMALL = "https://i.pinimg.com/236x/aa/bb/pin.jpg";
const PINTEREST_ORIG = "https://i.pinimg.com/originals/aa/bb/pin.jpg";
const PINTEREST_GRID_PAGE = `<!doctype html>
<title>Pinterest</title>
<style>
  body { margin: 0; padding: 40px; font: 15px system-ui; }
  [data-test-id='pin'] { width: 240px; margin: 0 auto; }
  img { width: 240px; height: 300px; display: block; }
</style>
<div data-test-id="pin">
  <a href="/pin/9876543210/" aria-label="Cedar Desk Lamp pin page">
    <img id="grid-pin-img" src="${PINTEREST_SMALL}" srcset="${PINTEREST_SMALL} 236w, ${PINTEREST_ORIG} 1200w" alt="Cedar Desk Lamp">
  </a>
</div>`;

const PINTEREST_CLOSEUP_PAGE = `<!doctype html>
<title>(1) Cedar Desk Lamp</title>
<style>
  body { margin: 0; padding: 40px; font: 15px system-ui; }
  [data-test-id='closeup-body'] { width: 320px; margin: 0 auto; }
  img { width: 300px; height: 360px; display: block; }
</style>
<div data-test-id="closeup-body">
  <h1 data-test-id="pinTitle">Cedar Desk Lamp</h1>
  <div data-test-id="closeup-image-main">
    <img id="closeup-pin-img" src="${PINTEREST_SMALL}" srcset="${PINTEREST_SMALL} 236w, ${PINTEREST_ORIG} 1200w" alt="Cedar Desk Lamp">
  </div>
</div>`;

const NOTES_URL = "https://example.com/notes";
const NOTES_PAGE = `<!doctype html>
<title>Local Notes</title>
<style>
  body { margin: 0; padding: 40px; font: 15px system-ui; }
</style>
<p id="selection-target">Keyboard-first capture keeps hands on home row.</p>
<p><a id="focused-link" href="/spec">Architecture Specification</a></p>`;

let browser;
let worker;

before(async () => {
  if (skip) return;
  // Launch WITHOUT ALL_SITES host permission to prove all bundled site adapters work out of the box.
  browser = await launchExtension({ registerHost: false });
  worker = browser.worker;
  await browser.context.route(/^https:\/\/bsky\.app\//, (route) =>
    route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: BLUESKY_PAGE }),
  );
  await browser.context.route(/^https:\/\/www\.reddit\.com\//, (route) =>
    route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: REDDIT_MODERN_PAGE }),
  );
  await browser.context.route(/^https:\/\/old\.reddit\.com\//, (route) =>
    route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: REDDIT_OLD_PAGE }),
  );
  await browser.context.route(/^https:\/\/www\.youtube\.com\//, (route) =>
    route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: YOUTUBE_PAGE }),
  );
  await browser.context.route(/^https:\/\/www\.pinterest\.com\//, (route) => {
    const body = route.request().url().includes("/pin/") ? PINTEREST_CLOSEUP_PAGE : PINTEREST_GRID_PAGE;
    return route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body });
  });
  await browser.context.route(/^https:\/\/(cdn\.bsky\.app|preview\.redd\.it|i\.redd\.it|b\.thumbs\.redditmedia\.com|i\.pinimg\.com)\//, (route) =>
    route.fulfill({ status: 200, contentType: "image/png", body: pngBytes }),
  );
});

after(async () => {
  await browser?.close();
});

async function standIn(targetWorker = worker, captureBar = {}) {
  const config = {
    ...CAPTURE_BAR_DEFAULTS,
    ...captureBar,
    hostRules: { ...(captureBar.hostRules ?? {}) },
  };
  await targetWorker.evaluate(
    ({ key, value }) => chrome.storage.local.set({ [key]: value }),
    { key: CAPTURE_BAR_SETTING_KEY, value: config },
  );
  await targetWorker.evaluate(
    ({ reactions, config }) => {
      globalThis.siteRecorded = [];
      globalThis.universalLikeButtonTestHostHandler = async (request) => {
        globalThis.siteRecorded.push(request);
        const state = { revision: "first", captureBar: config };
        if (request.action === "list-reactions") return { ok: true, reactions, state };
        return { ok: true, saved: request.kind === "video" ? "file" : request.kind, state };
      };
    },
    { reactions: REACTIONS, config },
  );
  await installMockNativeTransport(targetWorker);
}

const savesFrom = (targetWorker = worker) =>
  targetWorker.evaluate(() => globalThis.siteRecorded.filter((request) => request.action === "save"));

const barCount = (page) => page.evaluate(() => document.querySelectorAll("[data-universal-like-button-bar]").length);
const dialog = (page) => page.getByRole("dialog");

async function rightClick(page, selector) {
  const box = await page.locator(selector).boundingBox();
  await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2, { button: "right" });
  await inspectCaptureBar(page);
}

test("Bluesky upgrades covered feed_thumbnail images to feed_fullsize and switches cleanly to Post", { skip }, async () => {
  await standIn();
  const page = await browser.context.newPage();
  try {
    await page.setViewportSize({ width: 1024, height: 768 });
    await page.goto(BLUESKY_URL);

    // 1. Default Image candidate upgrades feed_thumbnail -> feed_fullsize even under pointer-events: none.
    await rightClick(page, "#bsky-photo");
    await dialog(page).and(page.getByRole("dialog", { name: "Save image with reaction" })).waitFor();
    await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
    await waitFor(async () => (await barCount(page)) === 0, "bar to close after Bluesky image save");

    const imageSave = (await savesFrom()).at(-1);
    assert.equal(imageSave.kind, "image");
    assert.equal(imageSave.url, BLUESKY_FULL);

    // 2. Switching candidate chip to Post saves kind: "post" with full-size media and post words.
    await rightClick(page, "#bsky-photo");
    await dialog(page).locator(".candidates").getByRole("button", { name: /^Post/ }).click();
    await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
    await dialog(page).locator(".reactions").getByRole("button", { name: "Love" }).click();
    await waitFor(async () => (await barCount(page)) === 0, "bar to close after Bluesky post save");

    const postSave = (await savesFrom()).at(-1);
    assert.equal(postSave.kind, "post");
    assert.equal(postSave.url, BLUESKY_URL);
    assert.equal(postSave.text, "Morning mist over the ridge.");
    assert.deepEqual(postSave.media, [{ kind: "image", url: BLUESKY_FULL }]);
  } finally {
    await page.close();
  }
});

test("Reddit shreddit-post and old.reddit.com upgrade previews to i.redd.it and switch to Post", { skip }, async () => {
  await standIn();
  const modern = await browser.context.newPage();
  try {
    await modern.setViewportSize({ width: 1024, height: 768 });
    await modern.goto(REDDIT_MODERN_URL);

    await rightClick(modern, "#shreddit-img");
    await dialog(modern).and(modern.getByRole("dialog", { name: "Save image with reaction" })).waitFor();
    await dialog(modern).locator(".reactions").getByRole("button", { name: "Like" }).click();
    await waitFor(async () => (await barCount(modern)) === 0, "modern Reddit image bar to close");
    assert.equal((await savesFrom()).at(-1).url, REDDIT_FULL_IMG);

    await rightClick(modern, "#shreddit-img");
    await dialog(modern).locator(".candidates").getByRole("button", { name: /^Post/ }).click();
    await dialog(modern).locator(".reactions").getByRole("button", { name: "Love" }).click();
    await waitFor(async () => (await barCount(modern)) === 0, "modern Reddit post bar to close");
    const modernPost = (await savesFrom()).at(-1);
    assert.equal(modernPost.kind, "post");
    assert.equal(modernPost.url, REDDIT_MODERN_URL);
    assert.equal(modernPost.title, "Local-first archives : r/swift");
    assert.equal(modernPost.text, "Plain files outlive every SaaS database.");
    assert.deepEqual(modernPost.media, [{ kind: "image", url: REDDIT_FULL_IMG }]);
  } finally {
    await modern.close();
  }

  const oldPage = await browser.context.newPage();
  try {
    await oldPage.setViewportSize({ width: 1024, height: 768 });
    await oldPage.goto(REDDIT_OLD_URL);

    await rightClick(oldPage, "#old-reddit-img");
    await dialog(oldPage).and(oldPage.getByRole("dialog", { name: "Save image with reaction" })).waitFor();
    await dialog(oldPage).locator(".reactions").getByRole("button", { name: "Like" }).click();
    await waitFor(async () => (await barCount(oldPage)) === 0, "old Reddit image bar to close");
    assert.equal((await savesFrom()).at(-1).url, REDDIT_OLD_FULL);

    await rightClick(oldPage, "#old-reddit-img");
    await dialog(oldPage).locator(".candidates").getByRole("button", { name: /^Post/ }).click();
    await dialog(oldPage).locator(".reactions").getByRole("button", { name: "Love" }).click();
    await waitFor(async () => (await barCount(oldPage)) === 0, "old Reddit post bar to close");
    const oldPost = (await savesFrom()).at(-1);
    assert.equal(oldPost.kind, "post");
    assert.equal(oldPost.url, "https://www.reddit.com/r/programming/comments/xyz789/simple_tools/");
    assert.equal(oldPost.title, "Simple tools last longer : r/programming");
    assert.equal(oldPost.text, "Write less code, test the edges.");
    assert.deepEqual(oldPost.media, [{ kind: "image", url: REDDIT_OLD_FULL }]);
  } finally {
    await oldPage.close();
  }
});

test("YouTube watch and Shorts capture canonical video URLs while comment links stay links", { skip }, async () => {
  await standIn();
  const watch = await browser.context.newPage();
  try {
    await watch.setViewportSize({ width: 1024, height: 768 });
    await watch.goto(YOUTUBE_WATCH_URL);

    // Clicking the blob: video player resolves the canonical YouTube watch URL & cleaned title.
    await rightClick(watch, "#yt-video");
    await dialog(watch).and(watch.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
    await dialog(watch).locator(".reactions").getByRole("button", { name: "Love" }).click();
    await waitFor(async () => (await barCount(watch)) === 0, "YouTube watch bar to close");
    const watchSave = (await savesFrom()).at(-1);
    assert.equal(watchSave.kind, "link");
    assert.equal(watchSave.url, "https://www.youtube.com/watch?v=dQw4w9WgXcQ");
    assert.equal(watchSave.title, "Architecture Walkthrough");

    // Clicking a link inside comments captures that comment's link instead of forcing the video over it.
    await rightClick(watch, "#comment-link");
    await dialog(watch).and(watch.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
    await dialog(watch).locator(".reactions").getByRole("button", { name: "Like" }).click();
    await waitFor(async () => (await barCount(watch)) === 0, "YouTube comment link bar to close");
    const commentSave = (await savesFrom()).at(-1);
    assert.equal(commentSave.url, "https://example.com/reference");
    assert.equal(commentSave.title, "Reference notes");
  } finally {
    await watch.close();
  }

  const shorts = await browser.context.newPage();
  try {
    await shorts.setViewportSize({ width: 1024, height: 768 });
    await shorts.goto(YOUTUBE_SHORTS_URL);

    await rightClick(shorts, "#yt-title");
    await dialog(shorts).locator(".reactions").getByRole("button", { name: "Love" }).click();
    await waitFor(async () => (await barCount(shorts)) === 0, "YouTube shorts bar to close");
    const shortsSave = (await savesFrom()).at(-1);
    assert.equal(shortsSave.kind, "link");
    assert.equal(shortsSave.url, "https://www.youtube.com/watch?v=AbCdEf12345");
  } finally {
    await shorts.close();
  }
});

test("Pinterest grid pins and closeup pages resolve highest-res srcset images and switch to Pin", { skip }, async () => {
  await standIn();
  for (const [url, selector] of [
    [PINTEREST_GRID_URL, "#grid-pin-img"],
    [PINTEREST_CLOSEUP_URL, "#closeup-pin-img"],
  ]) {
    const page = await browser.context.newPage();
    try {
      await page.setViewportSize({ width: 1024, height: 768 });
      await page.goto(url);

      await rightClick(page, selector);
      await dialog(page).and(page.getByRole("dialog", { name: "Save image with reaction" })).waitFor();
      await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
      await waitFor(async () => (await barCount(page)) === 0, "Pinterest image bar to close");
      const imageSave = (await savesFrom()).at(-1);
      assert.equal(imageSave.kind, "image");
      assert.equal(imageSave.url, PINTEREST_ORIG);
      assert.equal(imageSave.title, "Cedar Desk Lamp");

      await rightClick(page, selector);
      await dialog(page).locator(".candidates").getByRole("button", { name: /^Pin/ }).click();
      await dialog(page).and(page.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
      await dialog(page).locator(".reactions").getByRole("button", { name: "Love" }).click();
      await waitFor(async () => (await barCount(page)) === 0, "Pinterest pin bar to close");
      const pinSave = (await savesFrom()).at(-1);
      assert.equal(pinSave.kind, "link");
      assert.equal(pinSave.url, PINTEREST_CLOSEUP_URL);
      assert.equal(pinSave.title, "Cedar Desk Lamp");
    } finally {
      await page.close();
    }
  }
});

test("open-capture-bar keyboard command injects on demand, targets selection or focused element, and saves via 1-9 keys", { skip }, async () => {
  // Launch with host permissions so programmatic executeScript mirrors Chrome's activeTab grant,
  // while siteScope is integrated-sites-only so captureBar.js is NOT pre-injected on example.com.
  const isolated = await launchExtension({ registerHost: false, hostPermissions: ["http://*/*", "https://*/*"] });
  try {
    await standIn(isolated.worker, {
      siteScope: "integrated-sites-only",
      hostRules: { "example.com": "excluded" },
    });
    await isolated.context.route(/^https:\/\/example\.com\//, (route) =>
      route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: NOTES_PAGE }),
    );
    const page = await isolated.context.newPage();
    try {
      await page.setViewportSize({ width: 1024, height: 768 });
      await page.goto(NOTES_URL);
      await page.bringToFront();

      // Confirm captureBar.js is NOT pre-loaded on example.com under integrated-sites-only.
      assert.equal(await page.evaluate(() => Boolean(globalThis.universalLikeButtonBar)), false);

      // Select text and trigger the keyboard command: injects on demand even on a muted host.
      await page.evaluate(() => {
        const range = document.createRange();
        range.selectNodeContents(document.getElementById("selection-target"));
        getSelection().removeAllRanges();
        getSelection().addRange(range);
      });
      await isolated.worker.evaluate((command) => chrome.commands.onCommand.dispatch(command), OPEN_CAPTURE_BAR_COMMAND);
      await inspectCaptureBar(page, { required: true });

      await dialog(page).and(page.getByRole("dialog", { name: "Save selected text with reaction" })).waitFor();
      await dialog(page).locator(".reactions").getByRole("button", { name: "Love" }).waitFor();
      assert.equal(
        await dialog(page).getAttribute("data-placement"),
        "center",
      );

      // Press "2" directly to save under the second reaction ("heart") with zero mouse clicks.
      await page.keyboard.press("2");
      await waitFor(async () => (await barCount(page)) === 0, "bar to close after pressing 2");
      const selectionSave = (await savesFrom(isolated.worker)).at(-1);
      assert.equal(selectionSave.reaction, "heart");
      assert.equal(selectionSave.kind, "text");
      assert.equal(selectionSave.text, "Keyboard-first capture keeps hands on home row.");

      // Clear selection, focus a link, trigger keyboard command, press Escape (restoring focus), then re-open and press "1".
      await page.evaluate(() => {
        getSelection().removeAllRanges();
        document.getElementById("focused-link").focus();
      });
      await isolated.worker.evaluate((command) => chrome.commands.onCommand.dispatch(command), OPEN_CAPTURE_BAR_COMMAND);
      await inspectCaptureBar(page, { required: true });
      await dialog(page).and(page.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
      await page.keyboard.press("Escape");
      await waitFor(async () => (await barCount(page)) === 0, "Escape to dismiss keyboard capture bar");
      assert.equal(await page.evaluate(() => document.activeElement?.id), "focused-link");

      await isolated.worker.evaluate((command) => chrome.commands.onCommand.dispatch(command), OPEN_CAPTURE_BAR_COMMAND);
      await inspectCaptureBar(page, { required: true });
      await dialog(page).and(page.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
      await page.keyboard.press("1");
      await waitFor(async () => (await barCount(page)) === 0, "bar to close after pressing 1");
      const linkSave = (await savesFrom(isolated.worker)).at(-1);
      assert.equal(linkSave.reaction, "thumbs-up");
      assert.equal(linkSave.kind, "link");
      assert.equal(linkSave.url, "https://example.com/spec");
      assert.equal(linkSave.title, "Architecture Specification");
    } finally {
      await page.close();
    }
  } finally {
    await isolated.close();
  }
});

test("reading and research recognizers cover Hacker News, arXiv/scholarly/PDF, Substack, and [ / ] keyboard candidate cycling", { skip }, async () => {
  const HN_FRONT_URL = "https://news.ycombinator.com/news";
  const HN_ITEM_URL = "https://news.ycombinator.com/item?id=42000001";
  const ARXIV_URL = "https://arxiv.org/abs/2401.12345";
  const SCHOLAR_URL = "https://journal.example.org/paper/42";
  const PDF_URL = "https://files.example.org/reports/annual-2026.pdf";
  const SUBSTACK_URL = "https://newsletter.substack.com/p/local-first-software";
  const SUBSTACK_ARCHIVE_URL = "https://newsletter.substack.com/archive";

  const HN_FRONT_PAGE = `<!doctype html>
  <title>Hacker News</title>
  <table>
    <tr class="athing" id="42000001">
      <td class="title"><span class="titleline"><a id="hn-story" href="https://sqlite.org/fileformat2.html">SQLite File Format</a></span></td>
    </tr>
    <tr>
      <td class="subtext"><a href="item?id=42000001">142 comments</a></td>
    </tr>
  </table>`;

  const HN_ITEM_PAGE = `<!doctype html>
  <title>SQLite File Format | Hacker News</title>
  <table class="fatitem">
    <tr class="athing" id="42000001">
      <td class="title"><span class="titleline"><a href="https://sqlite.org/fileformat2.html">SQLite File Format</a></span></td>
    </tr>
  </table>
  <table>
    <tr class="athing comtr" id="42000099">
      <td>
        <a class="hnuser" href="user?id=dang">dang</a>
        <div class="commtext" id="hn-comment">Please keep discussion substantive and grounded in facts.</div>
      </td>
    </tr>
  </table>`;

  const ARXIV_PAGE = `<!doctype html>
  <title>[2401.12345] Local-First Archival Systems</title>
  <meta name="citation_title" content="Local-First Archival Systems">
  <meta name="citation_author" content="Ada Lovelace">
  <meta name="citation_author" content="Alan Kay">
  <meta name="citation_date" content="2024/01/18">
  <meta name="citation_pdf_url" content="https://arxiv.org/pdf/2401.12345.pdf">
  <h1 class="title" id="arxiv-title"><span>Title:</span>Local-First Archival Systems</h1>
  <blockquote class="abstract"><span>Abstract:</span>Plain filesystem directories offer durable personal archives.</blockquote>`;

  const SCHOLAR_PAGE = `<!doctype html>
  <title>Durable Personal Storage</title>
  <meta name="citation_title" content="Durable Personal Storage">
  <meta name="citation_author" content="Grace Hopper">
  <meta name="citation_publication_date" content="2025">
  <meta name="citation_pdf_url" content="https://journal.example.org/paper/42.pdf">
  <main id="scholar-body"><p>Paper overview.</p></main>`;

  const PDF_VIEWER_PAGE = `<!doctype html>
  <title>Annual Report 2026</title>
  <embed type="application/pdf" src="${PDF_URL}" width="600" height="400" id="pdf-embed">`;

  const SUBSTACK_ESSAY_PAGE = `<!doctype html>
  <title>Local-First Software — Field Notes</title>
  <link rel="canonical" href="https://newsletter.substack.com/p/local-first-software">
  <meta property="og:site_name" content="Field Notes">
  <h1 class="post-title" id="substack-title">Local-First Software</h1>
  <div class="available-content"><p id="substack-body">Own your files on disk.</p></div>`;

  const SUBSTACK_FULL_ESSAY_URL = "https://newsletter.substack.com/p/plain-folder-archives";
  const SUBSTACK_FULL_ESSAY_PAGE = `<!doctype html>
  <title>Plain-Folder Archives — Field Notes</title>
  <link rel="canonical" href="${SUBSTACK_FULL_ESSAY_URL}">
  <meta property="og:site_name" content="Field Notes">
  <h1 class="post-title">Plain-Folder Archives</h1>
  <h3 class="subtitle">Why durable files outlive web services</h3>
  <div class="available-content">
    <p id="substack-full-body">Local folders let any operating system, backup drive, or text search tool inspect your archive decades from now without vendor accounts.</p>
    <div class="subscription-widget"><form><p>Subscribe now to get weekly posts in your inbox.</p><button>Subscribe</button></form></div>
    <p>Capturing the rendered text directly from the live page preserves essays even when the publisher later changes domains or locks the archive behind a paywall.</p>
  </div>`;

  const BLOG_ARTICLE_URL = "https://engineering.example.org/posts/trigram-indexes";
  const BLOG_ARTICLE_PAGE = `<!doctype html>
  <title>Trigram Indexes in Pure Swift</title>
  <link rel="canonical" href="${BLOG_ARTICLE_URL}">
  <article id="full-article">
    <nav><p>Home / Engineering / Search</p></nav>
    <h1>Trigram Indexes in Pure Swift</h1>
    <p id="article-lead">A compact inverted index over Unicode scalar trigrams reduces interactive search across tens of thousands of personal archive items from linear scans to sub-millisecond candidate intersections.</p>
    <p>Because the index is strictly derived from plain files on disk, it can be rebuilt cleanly whenever files are added, renamed, or moved outside the application.</p>
    <footer><p>Copyright Example Engineering.</p></footer>
  </article>`;

  const SUBSTACK_ARCHIVE_PAGE = `<!doctype html>
  <title>Archive — Field Notes</title>
  <meta property="og:site_name" content="Field Notes">
  <div class="post-preview" id="substack-card">
    <a class="post-preview-title" href="/p/plain-files">Plain Files Win</a>
    <p id="substack-card-summary">A short preview of the essay.</p>
  </div>
  <div data-testid="note" id="substack-note">
    <span data-testid="author-name">Linus</span>
    <a href="/note/c-999">1h</a>
    <p class="body" id="substack-note-body">Folders beat lock-in every time.</p>
  </div>`;

  const allSites = await launchExtension({ registerHost: false, hostPermissions: ["http://*/*", "https://*/*"] });
  try {
    await standIn(allSites.worker);
    await allSites.context.route(/^https:\/\/news\.ycombinator\.com\//, (route) =>
      route.fulfill({
        status: 200,
        contentType: "text/html; charset=utf-8",
        body: route.request().url().includes("/item") ? HN_ITEM_PAGE : HN_FRONT_PAGE,
      }),
    );
    await allSites.context.route(/^https:\/\/arxiv\.org\//, (route) =>
      route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: ARXIV_PAGE }),
    );
    await allSites.context.route(/^https:\/\/journal\.example\.org\//, (route) =>
      route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: SCHOLAR_PAGE }),
    );
    await allSites.context.route(/^https:\/\/files\.example\.org\//, (route) =>
      route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: PDF_VIEWER_PAGE }),
    );
    await allSites.context.route(/^https:\/\/newsletter\.substack\.com\//, (route) =>
      route.fulfill({
        status: 200,
        contentType: "text/html; charset=utf-8",
        body: route.request().url().includes("/archive")
          ? SUBSTACK_ARCHIVE_PAGE
          : route.request().url().includes("/plain-folder-archives")
            ? SUBSTACK_FULL_ESSAY_PAGE
            : SUBSTACK_ESSAY_PAGE,
      }),
    );
    await allSites.context.route(/^https:\/\/engineering\.example\.org\//, (route) =>
      route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: BLOG_ARTICLE_PAGE }),
    );

    const page = await allSites.context.newPage();
    try {
      await page.setViewportSize({ width: 1024, height: 768 });

      // 1. Hacker News front-page story: Article + Discussion switcher
      await page.goto(HN_FRONT_URL);
      await rightClick(page, "#hn-story");
      await dialog(page).locator(".candidates").getByRole("button", { name: /^Article/ }).waitFor();
      await dialog(page).locator(".candidates").getByRole("button", { name: /^Discussion/ }).click();
      await dialog(page).locator(".reactions").getByRole("button", { name: "Love" }).click();
      await waitFor(async () => (await barCount(page)) === 0, "HN discussion bar to close");
      const hnThread = (await savesFrom(allSites.worker)).at(-1);
      assert.equal(hnThread.kind, "link");
      assert.equal(hnThread.url, HN_ITEM_URL);
      assert.equal(hnThread.title, "SQLite File Format — Hacker News");

      // 2. Hacker News comment row: saves Comment as kind: "post" with text & permalink
      await page.goto(HN_ITEM_URL);
      await rightClick(page, "#hn-comment");
      await dialog(page).locator(".candidates").getByRole("button", { name: /^Comment/ }).waitFor();
      await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
      await waitFor(async () => (await barCount(page)) === 0, "HN comment bar to close");
      const hnComment = (await savesFrom(allSites.worker)).at(-1);
      assert.equal(hnComment.kind, "post");
      assert.equal(hnComment.url, "https://news.ycombinator.com/item?id=42000099");
      assert.equal(hnComment.title, "dang on Hacker News");
      assert.equal(hnComment.text, "Please keep discussion substantive and grounded in facts.");

      // 3. arXiv paper + keyboard command + [ / ] candidate cycling + cycling hint
      await page.goto(ARXIV_URL);
      await page.bringToFront();
      await allSites.worker.evaluate((command) => chrome.commands.onCommand.dispatch(command), OPEN_CAPTURE_BAR_COMMAND);
      await inspectCaptureBar(page, { required: true });
      await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
      const hintText = await dialog(page).locator(".kbd-hint").textContent();
      assert.equal(hintText, "[ / ] switch · 1–9 save");

      // Cycle Paper -> PDF via "]", back via "[", forward via "]", then save PDF via "2".
      await page.keyboard.press("]");
      await dialog(page).and(page.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
      await page.keyboard.press("[");
      await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
      await page.keyboard.press("]");
      await dialog(page).and(page.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
      await page.keyboard.press("2");
      await waitFor(async () => (await barCount(page)) === 0, "arXiv PDF bar to close");
      const arxivPdf = (await savesFrom(allSites.worker)).at(-1);
      assert.equal(arxivPdf.reaction, "heart");
      assert.equal(arxivPdf.kind, "link");
      assert.equal(arxivPdf.url, "https://arxiv.org/pdf/2401.12345.pdf");
      assert.equal(arxivPdf.title, "Local-First Archival Systems (PDF)");

      // Right-click arXiv title to save full Paper (post with title, authors, abstract)
      await rightClick(page, "#arxiv-title");
      await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
      await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
      await waitFor(async () => (await barCount(page)) === 0, "arXiv paper bar to close");
      const arxivPaper = (await savesFrom(allSites.worker)).at(-1);
      assert.equal(arxivPaper.kind, "post");
      assert.equal(arxivPaper.url, ARXIV_URL);
      assert.equal(arxivPaper.title, "Local-First Archival Systems");
      assert.match(arxivPaper.text, /Ada Lovelace, Alan Kay/);
      assert.match(arxivPaper.text, /Plain filesystem directories offer durable personal archives\./);

      // 4. Generic Highwire scholarly page + direct PDF viewer tab
      await page.goto(SCHOLAR_URL);
      await rightClick(page, "#scholar-body");
      await dialog(page).locator(".candidates").getByRole("button", { name: /^PDF/ }).click();
      await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
      await waitFor(async () => (await barCount(page)) === 0, "scholarly PDF bar to close");
      assert.equal((await savesFrom(allSites.worker)).at(-1).url, "https://journal.example.org/paper/42.pdf");

      await page.goto(PDF_URL);
      await page.bringToFront();
      await allSites.worker.evaluate((command) => chrome.commands.onCommand.dispatch(command), OPEN_CAPTURE_BAR_COMMAND);
      await inspectCaptureBar(page, { required: true });
      await dialog(page).locator(".candidates").getByRole("button", { name: /^PDF/ }).waitFor();
      await page.keyboard.press("2");
      await waitFor(async () => (await barCount(page)) === 0, "PDF viewer bar to close");
      const viewerPdf = (await savesFrom(allSites.worker)).at(-1);
      assert.equal(viewerPdf.url, PDF_URL);
      assert.equal(viewerPdf.title, "Annual Report 2026");

      // 5. Substack essay page, archive card, and Note
      await page.goto(SUBSTACK_URL);
      await rightClick(page, "#substack-body");
      await dialog(page).locator(".candidates").getByRole("button", { name: /^Essay/ }).waitFor();
      await dialog(page).locator(".reactions").getByRole("button", { name: "Love" }).click();
      await waitFor(async () => (await barCount(page)) === 0, "Substack essay bar to close");
      const essay = (await savesFrom(allSites.worker)).at(-1);
      assert.equal(essay.kind, "link");
      assert.equal(essay.url, SUBSTACK_URL);
      assert.equal(essay.title, "Local-First Software");

      await page.goto(SUBSTACK_ARCHIVE_URL);
      await rightClick(page, "#substack-card-summary");
      await dialog(page).locator(".candidates").getByRole("button", { name: /^Essay/ }).waitFor();
      await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
      await waitFor(async () => (await barCount(page)) === 0, "Substack card bar to close");
      const card = (await savesFrom(allSites.worker)).at(-1);
      assert.equal(card.url, "https://newsletter.substack.com/p/plain-files");
      assert.equal(card.title, "Plain Files Win");

      await rightClick(page, "#substack-note-body");
      await dialog(page).locator(".candidates").getByRole("button", { name: /^Note/ }).waitFor();
      await dialog(page).locator(".reactions").getByRole("button", { name: "Love" }).click();
      await waitFor(async () => (await barCount(page)) === 0, "Substack note bar to close");
      const note = (await savesFrom(allSites.worker)).at(-1);
      assert.equal(note.kind, "post");
      assert.equal(note.url, "https://newsletter.substack.com/note/c-999");
      assert.equal(note.title, "Linus on Substack");
      assert.equal(note.text, "Folders beat lock-in every time.");

      // 6. Full Substack essay captures live-DOM prose without subscribe-widget boilerplate
      await page.goto(SUBSTACK_FULL_ESSAY_URL);
      await rightClick(page, "#substack-full-body");
      await dialog(page).locator(".candidates").getByRole("button", { name: /^Essay/ }).waitFor();
      await dialog(page).locator(".reactions").getByRole("button", { name: "Love" }).click();
      await waitFor(async () => (await barCount(page)) === 0, "Full Substack essay bar to close");
      const fullEssay = (await savesFrom(allSites.worker)).at(-1);
      assert.equal(fullEssay.kind, "post");
      assert.equal(fullEssay.url, SUBSTACK_FULL_ESSAY_URL);
      assert.equal(fullEssay.title, "Plain-Folder Archives");
      assert.match(fullEssay.text, /Why durable files outlive web services/);
      assert.match(fullEssay.text, /Local folders let any operating system/);
      assert.match(fullEssay.text, /Capturing the rendered text directly from the live page/);
      assert.doesNotMatch(fullEssay.text, /Subscribe now to get weekly posts/);

      // 7. Generic full-page <article> captures live-DOM prose without nav/footer chrome
      await page.goto(BLOG_ARTICLE_URL);
      await rightClick(page, "#article-lead");
      await dialog(page).locator(".candidates").getByRole("button", { name: /^Article/ }).waitFor();
      await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
      await waitFor(async () => (await barCount(page)) === 0, "Generic article bar to close");
      const genericArticle = (await savesFrom(allSites.worker)).at(-1);
      assert.equal(genericArticle.kind, "post");
      assert.equal(genericArticle.url, BLOG_ARTICLE_URL);
      assert.equal(genericArticle.title, "Trigram Indexes in Pure Swift");
      assert.match(genericArticle.text, /compact inverted index over Unicode scalar trigrams/);
      assert.match(genericArticle.text, /rebuilt cleanly whenever files are added/);
      assert.doesNotMatch(genericArticle.text, /Home \/ Engineering \/ Search/);
      assert.doesNotMatch(genericArticle.text, /Copyright Example Engineering/);
    } finally {
      await page.close();
    }
  } finally {
    await allSites.close();
  }
});

test("Batch 1 reading recognizers save site-specific captures", { skip }, async (suite) => {
  const wikiURL = "https://en.wikipedia.org/wiki/Personal_archive";
  const rasterThumb = "https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/Example.jpg/320px-Example.jpg";
  const vectorThumb = "https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/Example.svg/320px-Example.svg.png";
  const badPortThumb = "https://upload.wikimedia.org:8443/wikipedia/commons/thumb/a/ab/Example.jpg/320px-Example.jpg";
  const badHashThumb = "https://upload.wikimedia.org/wikipedia/commons/thumb/a/ff/Example.jpg/320px-Example.jpg";
  const tropeURL = "https://tvtropes.org/pmwiki/pmwiki.php/Main/HiddenBackup";
  const questionURL = "https://stackoverflow.com/questions/42/reading-local-files";
  const topicURL = "https://forums.swift.org/t/local-archive-tools/42";
  const pages = new Map([
    [wikiURL, `<!doctype html>
<meta name="generator" content="MediaWiki 1.43">
<meta property="og:site_name" content="Wikipedia">
<link rel="canonical" href="${wikiURL}#old">
<h1 id="firstHeading">Personal archive</h1>
<div id="mw-content-text"><div class="mw-parser-output">
  <p>Opening prose explains why a personal archive benefits from simple formats and a documented directory layout.</p>
  <img id="wiki-raster" src="${rasterThumb}" alt="An archive box" width="64" height="64">
  <img id="wiki-vector" src="${vectorThumb}" alt="An archive diagram" width="64" height="64">
  <img id="wiki-bad-port" src="${badPortThumb}" alt="An image with a non-default port" width="64" height="64">
  <img id="wiki-bad-hash" src="${badHashThumb}" alt="An image with mismatched path hashes" width="64" height="64">
  <div class="mw-heading mw-heading2"><h2 id="Section_id">Storage</h2><span class="mw-editsection">[edit]</span></div>
  <p id="wiki-section">Store backups on independent disks<sup class="reference">[1]</sup><span style="display: none">HIDDEN SECRET</span> and verify that each copy can be read.</p>
  <div class="infobox"><p>Infobox chrome</p></div>
  <h3><span class="mw-headline" id="Verification">Verification</span><span class="mw-editsection">[edit]</span></h3>
  <p id="wiki-subsection">A test restore checks that files can be recovered from the backup media.</p>
  <div class="navbox"><p>Navbox chrome</p></div>
  <div class="reflist"><ol><li>Reference list chrome</li></ol></div>
  <section data-mw-section-id="4"><h2 id="Wrapped_section">Wrapped Formats</h2>
    <p id="wiki-wrapped">Parsoid section wrappers enclose the heading and its paragraphs together inside one element.</p>
  </section>
  <h2><span class="mw-headline" id="Formats">Formats</span></h2>
  <p>Plain text and widely supported image formats make the archive easier to read.</p>
</div></div>`],
    [tropeURL, `<!doctype html>
<title>Hidden Backup - TV Tropes</title>
<link rel="canonical" href="https://evil.example/spoofed-canonical">
<h1 class="entry-title">Hidden Backup</h1>
<div id="main-article">
  <p id="trope-lead">The hero leaves a copy of the plans in a safe place before anyone realizes the originals are missing.
    <span class="spoiler" style="color: black; background: black">The librarian kept a second copy.</span></p>
  <div class="ad-unit"><p>Advertisement chrome</p></div>
  <div class="sidebar"><p>Sidebar chrome</p></div>
  <div class="folderlabel">Literature</div>
  <div class="folder">
    <p id="trope-folder">The detective restores the missing manuscript using the copy hidden inside the book jacket.
      <span class="spoiler" style="color: black; background: black">The jacket belongs to the suspect.</span></p>
    <div class="ad-unit"><p>Folder advertisement chrome</p></div>
  </div>
</div>`],
    [questionURL, `<!doctype html>
<meta property="og:site_name" content="Stack Overflow">
<link rel="canonical" href="${questionURL}">
<div id="question-header"><h1>How do I read local files in Swift?</h1></div>
<div id="question"><div class="s-prose"><p>I need to read a UTF-8 text file without adding any dependencies.</p></div></div>
<div class="answer" id="answer-73" data-answerid="73">
  <div class="s-prose">
    <p id="answer-body">Foundation can read the contents of a file URL using an explicit text encoding.<a class="js-share-link" href="https://evil.example/hijack" style="display:none">spoof</a></p>
    <pre><code class="language-swift">let text = try String(contentsOf: url, encoding: .utf8)
print(text)</code></pre>
    <div class="js-voting-container"><p>Vote for this answer</p></div>
    <div class="comments"><p>Comment chrome</p></div>
  </div>
  <div class="post-signature"><div class="user-details"><a href="/users/1">Ada</a></div></div>
</div>`],
    [`${topicURL}/4`, `<!doctype html>
<meta name="discourse_theme_id" content="2">
<link rel="canonical" href="${topicURL}/4">
<div id="main-outlet">
  <h1><a class="fancy-title" href="${topicURL}">Local archive tools</a></h1>
  <div class="topic-post"><article data-post-id="81" data-post-number="1">
    <div class="cooked"><p>The opening post asks which file formats are practical for a long-lived local archive.</p></div>
  </article></div>
  <div class="topic-post"><article data-post-id="84" data-post-number="4">
    <div class="names"><span class="username"><a href="/u/grace">grace</a></span></div>
    <div class="cooked">
      <a class="post-date" href="https://evil.example/t/spoof/99/4" style="display:none">spoof</a>
      <p id="discourse-reply">I use a plain directory and print the path before reading any files.</p>
      <pre><code class="lang-swift">let directory = "Archive"
print(directory)</code></pre>
      <div class="post-controls"><p>Reply and share controls</p></div>
    </div>
  </article></div>
</div>`],
    [`${topicURL}/9`, `<!doctype html>
<meta name="discourse_theme_id" content="2">
<link rel="canonical" href="${topicURL}/9">
<div id="main-outlet">
  <h1><a class="fancy-title" href="${topicURL}">Local archive tools</a></h1>
  <div class="topic-post"><article data-post-id="90" data-post-number="9">
    <div class="names"><span class="username"><a href="/u/linus">linus</a></span></div>
    <div class="cooked"><p id="discourse-virtualized">Post 9 stays distinct even when post 1 has been unmounted from the thread viewport.</p></div>
  </article></div>
</div>`],
  ]);

  const allSites = await launchExtension({ registerHost: false, hostPermissions: ["http://*/*", "https://*/*"] });
  try {
    await standIn(allSites.worker);
    await allSites.context.route(/^https:\/\/upload\.wikimedia\.org(?::\d+)?\//, (route) =>
      route.fulfill({ status: 200, contentType: "image/png", body: pngBytes }),
    );
    for (const [url, body] of pages) {
      await allSites.context.route(url, (route) =>
        route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body }),
      );
    }

    const page = await allSites.context.newPage();
    try {
      await page.setViewportSize({ width: 320, height: 768 });
      const chip = (label) => dialog(page).locator(".candidates").getByRole("button", { name: new RegExp(`^${label}\\b`) });
      const save = async (selector, label, kind, detail) => {
        const previousCount = (await savesFrom(allSites.worker)).length;
        await page.locator(selector).scrollIntoViewIfNeeded();
        await rightClick(page, selector);
        if (label) await chip(label).click();
        const target = kind === "text" ? label.toLowerCase() : kind;
        await dialog(page).and(page.getByRole("dialog", { name: `Save ${target} with reaction` })).waitFor();
        if (detail) assert.equal(await chip(label).locator(".candidate-detail").textContent(), `· ${detail}`);
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, `${label ?? kind} bar to close`);
        const saves = await savesFrom(allSites.worker);
        assert.equal(saves.length, previousCount + 1);
        const saved = saves.at(-1);
        assert.equal(saved.kind, kind);
        return saved;
      };

      await suite.test("MediaWiki upgrades raster thumbnails and saves clean sections and articles", async () => {
        await page.goto(wikiURL);
        assert.equal((await save("#wiki-raster", "Image", "image")).url, "https://upload.wikimedia.org/wikipedia/commons/a/ab/Example.jpg");
        assert.equal((await save("#wiki-vector", null, "image")).url, vectorThumb);
        assert.equal((await save("#wiki-bad-port", null, "image")).url, badPortThumb);
        assert.equal((await save("#wiki-bad-hash", null, "image")).url, badHashThumb);

        const wikiMarkup = page.locator(".mw-parser-output");
        const before = await wikiMarkup.innerHTML();
        const section = await save("#wiki-section", "Section", "post");
        assert.equal(section.url, `${wikiURL}#Section_id`);
        assert.equal(section.title, "Personal archive — Storage");
        assert.match(section.text, /^Storage\n\nStore backups on independent disks and verify/);
        assert.match(section.text, /A test restore checks/);
        const wikiNoise = /\[edit\]|\[1\]|HIDDEN SECRET|Infobox chrome|Navbox chrome|Reference list chrome/;
        assert.doesNotMatch(section.text, wikiNoise);
        assert.doesNotMatch(section.text, /Opening prose|Plain text and widely supported image formats/);

        const subsection = await save("#wiki-subsection", "Section", "post");
        assert.equal(subsection.url, `${wikiURL}#Verification`);
        assert.equal(subsection.title, "Personal archive — Verification");
        assert.equal(subsection.text, "Verification\n\nA test restore checks that files can be recovered from the backup media.");

        const wrappedSection = await save("#wiki-wrapped", "Section", "post");
        assert.equal(wrappedSection.url, `${wikiURL}#Wrapped_section`);
        assert.equal(wrappedSection.title, "Personal archive — Wrapped Formats");
        assert.match(wrappedSection.text, /Parsoid section wrappers/);

        const article = await save("#wiki-section", "Article", "post");
        assert.equal(article.url, wikiURL);
        assert.equal(article.title, "Personal archive");
        assert.match(article.text, /Opening prose/);
        assert.match(article.text, /Plain text and widely supported image formats/);
        assert.doesNotMatch(article.text, wikiNoise);
        assert.equal(await wikiMarkup.innerHTML(), before);
      });

      await suite.test("TV Tropes preserves spoilers and saves a folder alongside the trope", async () => {
        await page.goto(tropeURL);
        const trope = await save("#trope-lead", "Trope", "post");
        assert.equal(trope.url, tropeURL);
        assert.equal(trope.title, "Hidden Backup");
        assert.match(trope.text, /The librarian kept a second copy\./);
        assert.doesNotMatch(trope.text, /advertisement chrome|sidebar chrome/i);

        const folder = await save("#trope-folder", "Folder", "text");
        assert.equal(folder.url, undefined);
        assert.equal(folder.title, "Hidden Backup — Literature");
        assert.match(folder.text, /^Literature\n\nThe detective restores/);
        assert.match(folder.text, /The jacket belongs to the suspect\./);
        assert.doesNotMatch(folder.text, /advertisement chrome|The librarian/i);

        const tropeFromFolder = await save("#trope-folder", "Trope", "post");
        assert.equal(tropeFromFolder.url, tropeURL);
        assert.equal(tropeFromFolder.text, trope.text);
      });

      await suite.test("Stack Exchange saves the answer permalink, code, and canonical question", async () => {
        await page.goto(`${questionURL}#73`);
        const answer = await save("#answer-body", "Answer", "post", "Ada · Stack Overflow");
        assert.equal(answer.url, "https://stackoverflow.com/a/73");
        assert.equal(answer.title, "Answer to How do I read local files in Swift?");
        assert.equal(answer.text, [
          "How do I read local files in Swift?",
          "Answer by Ada",
          "",
          "Foundation can read the contents of a file URL using an explicit text encoding.",
          "",
          "```swift",
          "let text = try String(contentsOf: url, encoding: .utf8)",
          "print(text)",
          "```",
        ].join("\n"));

        const question = await save("#answer-body", "Question", "post");
        assert.equal(question.url, questionURL);
        assert.equal(question.title, "How do I read local files in Swift?");
        assert.equal(question.text, "How do I read local files in Swift?\n\nI need to read a UTF-8 text file without adding any dependencies.");
      });

      await suite.test("Discourse saves the reply permalink, code, and opening topic post", async () => {
        await page.goto(`${topicURL}/4`);
        const post = await save("#discourse-reply", "Post", "post", "@grace");
        assert.equal(post.url, `${topicURL}/4`);
        assert.equal(post.title, "grace on Local archive tools");
        assert.equal(post.text, [
          "Local archive tools — @grace",
          "",
          "I use a plain directory and print the path before reading any files.",
          "",
          "```swift",
          'let directory = "Archive"',
          "print(directory)",
          "```",
        ].join("\n"));

        const topic = await save("#discourse-reply", "Topic", "post");
        assert.equal(topic.url, topicURL);
        assert.equal(topic.title, "Local archive tools");
        assert.equal(topic.text, "Local archive tools\n\nThe opening post asks which file formats are practical for a long-lived local archive.");

        await page.goto(`${topicURL}/9`);
        const virtualizedPost = await save("#discourse-virtualized", "Post", "post", "@linus");
        assert.equal(virtualizedPost.url, `${topicURL}/9`);
        const linkOnlyTopic = await save("#discourse-virtualized", "Topic", "link");
        assert.equal(linkOnlyTopic.url, topicURL);
      });
    } finally {
      await page.close();
    }
  } finally {
    await allSites.close();
  }
});

test("Shopping Product recognizer captures store items and suppresses checkout pages", { skip }, async (suite) => {
  const shopifyURL = "https://shop.example/collections/outerwear/products/wool-coat?variant=42&utm_source=ig";
  const etsyURL = "https://www.etsy.com/listing/1234567890/ceramic-mug?click_key=abc&ref=sr_gallery-1-1";
  const amazonURL = "https://www.amazon.com/Some-Headphones/dp/B09XS7JWHH/ref=sr_1_3?crid=123&qid=1700000000";
  const collectionURL = "https://shop.example/collections/knitwear";
  const checkoutURLs = [
    "https://shop.example/checkout",
    "https://shop.example/12345/checkouts/token-abc",
    "https://shop.example/cart",
    "https://www.amazon.com/gp/buy/spc/handlers/display.html",
    "https://checkout.stripe.com/c/pay/cs_test_123",
  ];

  const pages = new Map([
    [shopifyURL, `<!doctype html>
<title>Merino Wool Coat — North Loom</title>
<link rel="canonical" href="https://shop.example/products/wool-coat">
<meta property="og:site_name" content="North Loom">
<script type="application/ld+json">${JSON.stringify({
      "@context": "https://schema.org",
      "@type": "ProductGroup",
      name: "Merino Wool Coat",
      url: "https://shop.example/products/wool-coat",
      brand: { "@type": "Brand", name: "North Loom" },
      description: "<p>Midweight boiled wool overcoat with horn buttons.</p>",
      hasVariant: [
        {
          "@type": "Product",
          sku: "NL-COAT-41",
          url: "https://shop.example/products/wool-coat?variant=41",
          image: ["https://cdn.shop.example/coat-navy.jpg"],
          offers: { "@type": "Offer", price: "229.00", priceCurrency: "USD", availability: "https://schema.org/OutOfStock" },
        },
        {
          "@type": "Product",
          sku: "NL-COAT-42",
          url: "https://shop.example/products/wool-coat?variant=42",
          image: ["https://cdn.shop.example/coat-hero.jpg", "https://cdn.shop.example/coat-back.jpg"],
          offers: { "@type": "Offer", price: "249.00", priceCurrency: "USD", availability: "https://schema.org/InStock" },
        },
      ],
    })}</script>
<h1 id="product-title">Merino Wool Coat</h1>`],
    [etsyURL, `<!doctype html>
<title>Handmade Ceramic Mug - Etsy</title>
<meta property="og:type" content="product">
<meta property="og:title" content="Handmade Ceramic Mug">
<meta property="og:site_name" content="Etsy">
<meta property="og:image" content="https://i.etsystatic.com/mug.jpg">
<meta property="product:price:amount" content="38.00">
<meta property="product:price:currency" content="USD">
<h1 id="etsy-title">Handmade Ceramic Mug</h1>`],
    [amazonURL, `<!doctype html>
<title>Amazon.com: Studio Wireless Headphones</title>
<span id="productTitle">Studio Wireless Headphones</span>
<a id="bylineInfo" href="/stores/Sony">Visit the Sony Store</a>
<div id="corePrice_feature_div"><span class="a-price"><span class="a-offscreen">$348.00</span></span></div>
<div id="availability"><span>In Stock</span></div>
<img id="landingImage" src="https://m.media-amazon.com/images/I/small.jpg" data-old-hires="https://m.media-amazon.com/images/I/hero.jpg" alt="Studio Wireless Headphones" width="240" height="240">`],
    [collectionURL, `<!doctype html>
<title>Knitwear — North Loom</title>
<script type="application/ld+json">${JSON.stringify({
      "@context": "https://schema.org",
      "@type": "ItemList",
      itemListElement: [
        { "@type": "ListItem", position: 1, item: { "@type": "Product", name: "Listed Sweater", url: "https://shop.example/products/sweater" } },
      ],
    })}</script>
<h1 id="collection-heading">Knitwear Collection</h1>
<article id="ebay-card" itemscope itemtype="https://schema.org/Product" style="width:240px;padding:12px;">
  <div itemprop="brand" itemscope itemtype="https://schema.org/Brand"><span itemprop="name">Pendleton</span></div>
  <a href="https://www.ebay.com/itm/vintage-knit/334455667788?mkcid=1&mkrid=711">
    <h2 itemprop="name">Wool Cardigan</h2>
  </a>
  <img itemprop="image" src="https://i.ebayimg.com/cardigan.jpg" alt="Wool Cardigan" width="120" height="120">
  <div itemprop="offers" itemscope itemtype="https://schema.org/Offer">
    <meta itemprop="priceCurrency" content="GBP">
    <span itemprop="price">85.00</span>
  </div>
</article>`],
    ...checkoutURLs.map((url) => [url, `<!doctype html><title>Checkout</title><p id="checkout-copy">Payment details</p><img id="checkout-img" src="https://cdn.shop.example/coat-hero.jpg" width="80" height="80" alt="item">`]),
  ]);

  const allSites = await launchExtension({ registerHost: false, hostPermissions: ["http://*/*", "https://*/*"] });
  try {
    await standIn(allSites.worker);
    await allSites.context.route(/^https:\/\/(cdn\.shop\.example|i\.etsystatic\.com|m\.media-amazon\.com|i\.ebayimg\.com)\//, (route) =>
      route.fulfill({ status: 200, contentType: "image/png", body: pngBytes }),
    );
    for (const [url, body] of pages) {
      await allSites.context.route(url, (route) =>
        route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body }),
      );
    }

    const page = await allSites.context.newPage();
    try {
      await page.setViewportSize({ width: 320, height: 768 });
      const chip = (label) => dialog(page).locator(".candidates").getByRole("button", { name: new RegExp(`^${label}\\b`) });
      const saveProduct = async (selector, expectedDetail, expectedDialogName = "Save post with reaction") => {
        const previousCount = (await savesFrom(allSites.worker)).length;
        await page.locator(selector).scrollIntoViewIfNeeded();
        await rightClick(page, selector);
        await chip("Product").click();
        await dialog(page).and(page.getByRole("dialog", { name: expectedDialogName })).waitFor();
        if (expectedDetail) {
          assert.equal(await chip("Product").locator(".candidate-detail").textContent(), `· ${expectedDetail}`);
        }
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Product bar to close");
        const saves = await savesFrom(allSites.worker);
        assert.equal(saves.length, previousCount + 1);
        return saves.at(-1);
      };

      await suite.test("Shopify JSON-LD ProductGroup canonicalizes URL, preserves variant, and picks one hero image", async () => {
        await page.goto(shopifyURL);
        const saved = await saveProduct("#product-title", "$249.00 · North Loom");
        assert.equal(saved.kind, "post");
        assert.equal(saved.url, "https://shop.example/products/wool-coat?variant=42");
        assert.equal(saved.title, "Merino Wool Coat — $249.00");
        assert.deepEqual(saved.media, [{ kind: "image", url: "https://cdn.shop.example/coat-hero.jpg" }]);
        assert.deepEqual(saved.product, {
          price: "$249.00",
          currency: "USD",
          brand: "North Loom",
          merchant: "North Loom",
          sku: "NL-COAT-42",
          availability: "In stock",
        });
        assert.match(saved.text, /Brand: North Loom/);
        assert.match(saved.text, /Price: \$249\.00/);
        assert.match(saved.text, /Availability: In stock/);
        assert.match(saved.text, /SKU: NL-COAT-42/);
        assert.match(saved.text, /Midweight boiled wool overcoat/);

        await allSites.worker.evaluate((command) => chrome.commands.onCommand.dispatch(command), OPEN_CAPTURE_BAR_COMMAND);
        await inspectCaptureBar(page, { required: true });
        await chip("Product").waitFor();
        await page.keyboard.press("Escape");
        await waitFor(async () => (await barCount(page)) === 0, "Keyboard Product bar to close");
      });

      await suite.test("Etsy OpenGraph product strips tracking params and saves canonical listing", async () => {
        await page.goto(etsyURL);
        const saved = await saveProduct("#etsy-title", "$38.00 · Etsy");
        assert.equal(saved.kind, "post");
        assert.equal(saved.url, "https://www.etsy.com/listing/1234567890");
        assert.equal(saved.title, "Handmade Ceramic Mug — $38.00");
        assert.deepEqual(saved.media, [{ kind: "image", url: "https://i.etsystatic.com/mug.jpg" }]);
        assert.deepEqual(saved.product, {
          price: "$38.00",
          currency: "USD",
          merchant: "Etsy",
        });
      });

      await suite.test("Amazon DOM fallback extracts ASIN canonical URL, cleaned brand, price, and high-res image", async () => {
        await page.goto(amazonURL);
        const saved = await saveProduct("#productTitle", "$348.00 · Sony");
        assert.equal(saved.kind, "post");
        assert.equal(saved.url, "https://www.amazon.com/dp/B09XS7JWHH");
        assert.equal(saved.title, "Studio Wireless Headphones — $348.00");
        assert.deepEqual(saved.media, [{ kind: "image", url: "https://m.media-amazon.com/images/I/hero.jpg" }]);
        assert.deepEqual(saved.product, {
          price: "$348.00",
          brand: "Sony",
          merchant: "amazon.com",
          availability: "In Stock",
        });
      });

      await suite.test("ItemList collection ignores page-level Product while Microdata cards capture hovered eBay items", async () => {
        await page.goto(collectionURL);
        await rightClick(page, "#collection-heading");
        await dialog(page).and(page.getByRole("dialog", { name: "Save page with reaction" })).waitFor();
        assert.equal(await chip("Product").count(), 0);
        await page.keyboard.press("Escape");
        await waitFor(async () => (await barCount(page)) === 0, "Collection page bar to close");

        const cardSaved = await saveProduct("#ebay-card h2", "£85.00 · Pendleton");
        assert.equal(cardSaved.kind, "post");
        assert.equal(cardSaved.url, "https://www.ebay.com/itm/334455667788");
        assert.equal(cardSaved.title, "Wool Cardigan — £85.00");
        assert.deepEqual(cardSaved.media, [{ kind: "image", url: "https://i.ebayimg.com/cardigan.jpg" }]);
        assert.deepEqual(cardSaved.product, {
          price: "£85.00",
          currency: "GBP",
          brand: "Pendleton",
          merchant: "ebay.com",
        });
      });

      await suite.test("Checkout, cart, and payment URLs suppress both pointer and keyboard capture bars", async () => {
        for (const checkoutURL of checkoutURLs) {
          await page.goto(checkoutURL);
          const box = await page.locator("#checkout-copy").boundingBox();
          await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2, { button: "right" });
          await page.waitForTimeout(80);
          assert.equal(await barCount(page), 0, `pointer capture bar must stay hidden on ${checkoutURL}`);

          await allSites.worker.evaluate((command) => chrome.commands.onCommand.dispatch(command), OPEN_CAPTURE_BAR_COMMAND);
          await page.waitForTimeout(80);
          assert.equal(await barCount(page), 0, `keyboard capture bar must stay hidden on ${checkoutURL}`);
        }
      });

      await suite.test("SPA checkout navigation closes open capture bar and preserves eBay ?var=, keywords, source, and origin checks", async () => {
        const ebayVariantURL = "https://www.ebay.com/itm/vintage-knit/334455667788?var=551234567890&mkcid=1";
        await allSites.context.route(ebayVariantURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Wool Cardigan — eBay</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Wool Cardigan",
              url: "https://www.ebay.com/itm/334455667788?var=19",
              offers: { "@type": "Offer", price: "85.00", priceCurrency: "GBP" },
            })}</script>
<link rel="canonical" href="https://m.ebay.com/itm/999999999999">
<h1 id="ebay-variant-title">Wool Cardigan</h1>`,
          }),
        );
        await page.goto(ebayVariantURL);
        const ebaySaved = await saveProduct("#ebay-variant-title", undefined, "Save link with reaction");
        assert.equal(ebaySaved.kind, "link");
        assert.equal(ebaySaved.url, "https://www.ebay.com/itm/334455667788?var=551234567890");
        assert.equal(ebaySaved.product?.price, undefined);

        // Non-conflicting listing-level JSON-LD preserves both ?var= and listing price.
        const ebayListingVariantURL = "https://www.ebay.com/itm/vintage-knit/334455667789?var=551234567891&mkcid=1";
        await allSites.context.route(ebayListingVariantURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Wool Cardigan — eBay</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Wool Cardigan",
              url: "https://www.ebay.com/itm/334455667789",
              offers: { "@type": "Offer", price: "85.00", priceCurrency: "GBP" },
            })}</script>
<h1 id="ebay-listing-variant-title">Wool Cardigan</h1>`,
          }),
        );
        await page.goto(ebayListingVariantURL);
        const ebayListingSaved = await saveProduct("#ebay-listing-variant-title", "£85.00 · ebay.com");
        assert.equal(ebayListingSaved.url, "https://www.ebay.com/itm/334455667789?var=551234567891");
        assert.equal(ebayListingSaved.product?.price, "£85.00");

        // Conflicting generic storefront variant strips unrelated query params/fragments and drops mismatched variant SKU/price.
        const genericVariantRequestURL = "https://shop.example/products/shirt?variant=blue&noise=1";
        const genericVariantURL = `${genericVariantRequestURL}#reviews`;
        await allSites.context.route(genericVariantRequestURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Linen Shirt</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Linen Shirt",
              brand: "North Loom",
              sku: "SHIRT-RED",
              url: "https://shop.example/products/shirt?variant=red&preview_id=example",
              offers: { "@type": "Offer", price: "39.00", priceCurrency: "USD" },
            })}</script>
<h1 id="generic-variant-title">Linen Shirt</h1>`,
          }),
        );
        await page.goto(genericVariantURL);
        const genericVariantSaved = await saveProduct("#generic-variant-title", "North Loom");
        assert.equal(genericVariantSaved.url, "https://shop.example/products/shirt?variant=blue");
        assert.equal(genericVariantSaved.product?.sku, undefined);
        assert.equal(genericVariantSaved.product?.price, undefined);
        assert.equal(genericVariantSaved.product?.brand, "North Loom");

        // hasVariant prefers an exact URL match over an earlier different listing sharing ?variant=, and conflicting node.url drops listing-level offer price.
        const multiVariantShirtURL = "https://shop.example/products/shirt?variant=42";
        await allSites.context.route(multiVariantShirtURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Tailored Shirt</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Product Group",
              hasVariant: [
                {
                  "@type": "Product",
                  name: "Silk Scarf",
                  sku: "SCARF-42",
                  url: "https://shop.example/products/scarf?variant=42",
                  offers: { "@type": "Offer", price: "120.00", priceCurrency: "USD" },
                },
                {
                  "@type": "Product",
                  name: "Tailored Shirt",
                  sku: "SHIRT-42",
                  url: "https://shop.example/products/shirt?variant=42",
                  offers: { "@type": "Offer", price: "75.00", priceCurrency: "USD" },
                },
              ],
            })}</script>
<h1 id="shirt-variant-title">Tailored Shirt</h1>`,
          }),
        );
        await page.goto(multiVariantShirtURL);
        const exactVariantSaved = await saveProduct("#shirt-variant-title", "$75.00 · shop.example");
        assert.equal(exactVariantSaved.url, multiVariantShirtURL);
        assert.equal(exactVariantSaved.product?.sku, "SHIRT-42");
        assert.equal(exactVariantSaved.product?.price, "$75.00");

        const maskedConflictURL = "https://shop.example/products/shirt?variant=blue";
        await allSites.context.route(maskedConflictURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Oxford Shirt</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Oxford Shirt",
              brand: "North Loom",
              sku: "SHIRT-RED",
              url: "https://shop.example/products/shirt?variant=red",
              offers: {
                "@type": "Offer",
                url: "https://shop.example/products/shirt",
                price: "39.00",
                priceCurrency: "USD",
              },
            })}</script>
<h1 id="masked-conflict-title">Oxford Shirt</h1>`,
          }),
        );
        await page.goto(maskedConflictURL);
        const maskedConflictSaved = await saveProduct("#masked-conflict-title", "North Loom");
        assert.equal(maskedConflictSaved.url, maskedConflictURL);
        assert.equal(maskedConflictSaved.product?.sku, undefined);
        assert.equal(maskedConflictSaved.product?.price, undefined);

        // Matching variant still strips candidate-only preview tokens and preserves #/ SPA product routes.
        const spaVariantRequestURL = "https://shop.example/products/oxford-shirt?variant=blue";
        const spaVariantURL = `${spaVariantRequestURL}#/details`;
        await allSites.context.route(spaVariantRequestURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Oxford Shirt</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Oxford Shirt",
              brand: "North Loom",
              url: "https://shop.example/products/oxford-shirt?variant=blue&preview_id=example",
              offers: { "@type": "Offer", url: "https://shop.example/products/scarf?variant=blue", price: "99.00", priceCurrency: "USD" },
            })}</script>
<h1 id="spa-variant-title">Oxford Shirt</h1>`,
          }),
        );
        await page.goto(spaVariantURL);
        const spaSaved = await saveProduct("#spa-variant-title", "North Loom");
        assert.equal(spaSaved.url, "https://shop.example/products/oxford-shirt?variant=blue#/details");
        assert.equal(spaSaved.product?.price, undefined);

        // Repeated query parameter values are preserved when canonicalizing matching listing URLs.
        const multiOptionURL = "https://shop.example/products/multi-option-shirt?option=red&option=large";
        await allSites.context.route(multiOptionURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Multi Option Shirt</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Multi Option Shirt",
              brand: "North Loom",
              url: "https://shop.example/products/multi-option-shirt?option=red&option=large&preview_id=example",
              offers: { "@type": "Offer", url: "https://shop.example/products/multi-option-shirt", price: "68.00", priceCurrency: "USD" },
            })}</script>
<h1 id="multi-option-title">Multi Option Shirt</h1>`,
          }),
        );
        await page.goto(multiOptionURL);
        const multiOptionSaved = await saveProduct("#multi-option-title", "$68.00 · North Loom");
        assert.equal(multiOptionSaved.url, multiOptionURL);
        assert.equal(multiOptionSaved.product?.price, "$68.00");

        // Canonical product alias URL retains its matching offer price even when browser path is a shortlink alias.
        const aliasPageURL = "https://shop.example/p/coat-123";
        await allSites.context.route(aliasPageURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Tailored Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Tailored Coat",
              brand: "North Loom",
              url: "https://shop.example/products/tailored-coat",
              offers: { "@type": "Offer", url: "https://shop.example/products/tailored-coat", price: "35.00", priceCurrency: "USD" },
            })}</script>
<h1 id="canonical-alias-title">Tailored Coat</h1>`,
          }),
        );
        await page.goto(aliasPageURL);
        const aliasSaved = await saveProduct("#canonical-alias-title", "$35.00 · North Loom");
        assert.equal(aliasSaved.url, "https://shop.example/products/tailored-coat");
        assert.equal(aliasSaved.product?.price, "$35.00");

        // Cross-listing offers differing by ?id= or #/ hash route are rejected.
        const queryIDCatalogURL = "https://shop.example/catalog-item?id=coat";
        await allSites.context.route(queryIDCatalogURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Catalog Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Catalog Coat",
              brand: "North Loom",
              offers: { "@type": "Offer", url: "https://shop.example/catalog-item?id=hat", price: "25.00", priceCurrency: "USD" },
            })}</script>
<h1 id="query-id-title">Catalog Coat</h1>`,
          }),
        );
        await page.goto(queryIDCatalogURL);
        const queryIDSaved = await saveProduct("#query-id-title", "North Loom");
        assert.equal(queryIDSaved.product?.price, undefined);

        const hashRouteRequestURL = "https://shop.example/spa-catalog";
        const hashRoutePageURL = `${hashRouteRequestURL}#/coat`;
        await allSites.context.route(hashRouteRequestURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>SPA Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "SPA Coat",
              brand: "North Loom",
              offers: { "@type": "Offer", url: "https://shop.example/spa-catalog#/hat", price: "25.00", priceCurrency: "USD" },
            })}</script>
<h1 id="hash-route-title">SPA Coat</h1>`,
          }),
        );
        await page.goto(hashRoutePageURL);
        const hashRouteSaved = await saveProduct("#hash-route-title", "North Loom");
        assert.equal(hashRouteSaved.url, hashRoutePageURL);
        assert.equal(hashRouteSaved.product?.price, undefined);

        // Reverse canonical alias where Offer names browser path and Product names canonical product URL retains both destination and price.
        const reverseAliasURL = "https://shop.example/p/coat-reverse-123";
        await allSites.context.route(reverseAliasURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Tailored Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Tailored Coat",
              brand: "North Loom",
              url: "https://shop.example/products/tailored-coat-reverse",
              offers: { "@type": "Offer", url: reverseAliasURL, price: "35.00", priceCurrency: "USD" },
            })}</script>
<h1 id="reverse-alias-title">Tailored Coat</h1>`,
          }),
        );
        await page.goto(reverseAliasURL);
        const reverseAliasSaved = await saveProduct("#reverse-alias-title", "$35.00 · North Loom");
        assert.equal(reverseAliasSaved.url, "https://shop.example/products/tailored-coat-reverse");
        assert.equal(reverseAliasSaved.product?.price, "$35.00");

        // Conflicting listing id AND variant preserves browser listing destination and suppresses mismatched title, brand, description, and offer price.
        const conflictingEntityURL = "https://shop.example/catalog-conflict?id=coat&variant=blue";
        await allSites.context.route(conflictingEntityURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Red Hat",
              brand: "Hat Co",
              description: "Wool fedora",
              url: "https://shop.example/catalog-conflict?id=hat&variant=red",
              offers: { "@type": "Offer", url: "https://shop.example/catalog-conflict?id=hat&variant=red", price: "35.00", priceCurrency: "USD" },
            })}</script>
<h1 id="conflicting-entity-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(conflictingEntityURL);
        const conflictingEntitySaved = await saveProduct("#conflicting-entity-title", undefined, "Save link with reaction");
        assert.equal(conflictingEntitySaved.url, conflictingEntityURL);
        assert.equal(conflictingEntitySaved.title, "Blue Coat");
        assert.deepEqual(conflictingEntitySaved.product, { merchant: "shop.example" });
        assert.doesNotMatch(conflictingEntitySaved.text ?? "", /Red Hat|Hat Co|Wool fedora/);

        // Variant alias priority selects the exact variant offer matching Product.url over a generic browser-path offer.
        const aliasVariantURL = "https://shop.example/p/alias-variant-123";
        await allSites.context.route(aliasVariantURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Alias Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Alias Coat",
              brand: "North Loom",
              url: "https://shop.example/products/alias-coat?variant=blue",
              offers: [
                { "@type": "Offer", url: aliasVariantURL, price: "15.00", priceCurrency: "USD" },
                { "@type": "Offer", url: "https://shop.example/products/alias-coat?variant=blue", price: "35.00", priceCurrency: "USD" },
              ],
            })}</script>
<h1 id="alias-variant-title">Alias Coat</h1>`,
          }),
        );
        await page.goto(aliasVariantURL);
        const aliasVariantSaved = await saveProduct("#alias-variant-title", "$35.00 · North Loom");
        assert.equal(aliasVariantSaved.url, "https://shop.example/products/alias-coat?variant=blue");
        assert.equal(aliasVariantSaved.product?.price, "$35.00");

        // Bare-root offer is rejected when Product.url carries a #/ hash route.
        const bareOfferRequestURL = "https://spa-bare-offer.example/";
        const bareOfferPageURL = `${bareOfferRequestURL}#/coat`;
        await allSites.context.route(bareOfferRequestURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Hash Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Hash Coat",
              brand: "North Loom",
              url: bareOfferPageURL,
              offers: { "@type": "Offer", url: bareOfferRequestURL, price: "35.00", priceCurrency: "USD" },
            })}</script>
<h1 id="bare-offer-title">Hash Coat</h1>`,
          }),
        );
        await page.goto(bareOfferPageURL);
        const bareOfferSaved = await saveProduct("#bare-offer-title", "North Loom");
        assert.equal(bareOfferSaved.url, bareOfferPageURL);
        assert.equal(bareOfferSaved.product?.price, undefined);

        // Cross-path conflicting listing IDs reject both mismatched offer price and conflicting entity destination/title.
        const crossPathViewURL = "https://shop.example/view?id=coat";
        await allSites.context.route(crossPathViewURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>View Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Red Hat",
              url: "https://shop.example/item?id=hat",
              offers: { "@type": "Offer", url: "https://shop.example/item?id=hat", price: "35.00", priceCurrency: "USD" },
            })}</script>
<h1 id="cross-path-view-title">View Coat</h1>`,
          }),
        );
        await page.goto(crossPathViewURL);
        const crossPathViewSaved = await saveProduct("#cross-path-view-title", undefined, "Save link with reaction");
        assert.equal(crossPathViewSaved.url, crossPathViewURL);
        assert.equal(crossPathViewSaved.title, "View Coat");
        assert.deepEqual(crossPathViewSaved.product, { merchant: "shop.example" });
        assert.doesNotMatch(crossPathViewSaved.text ?? "", /Red Hat/);

        // Browser-only custom query identifier confirmed by Offer URL is preserved during destination rebuilding.
        const catalogKeepURL = "https://shop.example/catalog-keep?product_code=coat";
        await allSites.context.route(catalogKeepURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Catalog Keep Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Catalog Keep Coat",
              brand: "North Loom",
              url: "https://shop.example/catalog-keep",
              offers: { "@type": "Offer", url: catalogKeepURL, price: "55.00", priceCurrency: "USD" },
            })}</script>
<h1 id="catalog-keep-title">Catalog Keep Coat</h1>`,
          }),
        );
        await page.goto(catalogKeepURL);
        const catalogKeepSaved = await saveProduct("#catalog-keep-title", "$55.00 · North Loom");
        assert.equal(catalogKeepSaved.url, catalogKeepURL);
        assert.equal(catalogKeepSaved.product?.price, "$55.00");

        // Repeated variant query parameter mismatch rejects mismatched offer price while preserving both browser values.
        const multiVarURL = "https://shop.example/products/multi-var?variant=red&variant=small";
        await allSites.context.route(multiVarURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Multi Variant Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Multi Variant Coat",
              brand: "North Loom",
              offers: { "@type": "Offer", url: "https://shop.example/products/multi-var?variant=red&variant=large", price: "49.00", priceCurrency: "USD" },
            })}</script>
<h1 id="multi-var-title">Multi Variant Coat</h1>`,
          }),
        );
        await page.goto(multiVarURL);
        const multiVarSaved = await saveProduct("#multi-var-title", "North Loom");
        assert.equal(multiVarSaved.url, multiVarURL);
        assert.equal(multiVarSaved.product?.price, undefined);

        // Root SPA hash route with bare entity URL preserves #/coat destination and offer price.
        const rootSpaRequestURL = "https://spa-shop.example/";
        const rootSpaPageURL = `${rootSpaRequestURL}#/coat`;
        await allSites.context.route(rootSpaRequestURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Root SPA Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Root SPA Coat",
              brand: "North Loom",
              url: rootSpaRequestURL,
              offers: { "@type": "Offer", url: rootSpaPageURL, price: "35.00", priceCurrency: "USD" },
            })}</script>
<h1 id="root-spa-title">Root SPA Coat</h1>`,
          }),
        );
        await page.goto(rootSpaPageURL);
        const rootSpaSaved = await saveProduct("#root-spa-title", "$35.00 · North Loom");
        assert.equal(rootSpaSaved.url, rootSpaPageURL);
        assert.equal(rootSpaSaved.product?.price, "$35.00");

        // Arbitrary non-allowlisted same-key differing query params reject cross-listing offers and keep browser URL.
        const productCodeURL = "https://shop.example/catalog-code?product_code=coat";
        await allSites.context.route(productCodeURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Code Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Code Coat",
              brand: "North Loom",
              offers: { "@type": "Offer", url: "https://shop.example/catalog-code?product_code=hat", price: "25.00", priceCurrency: "USD" },
            })}</script>
<h1 id="product-code-title">Code Coat</h1>`,
          }),
        );
        await page.goto(productCodeURL);
        const productCodeSaved = await saveProduct("#product-code-title", "North Loom");
        assert.equal(productCodeSaved.url, productCodeURL);
        assert.equal(productCodeSaved.product?.price, undefined);

        // Card link selection skips excluded paywall bookmarks and enclosing .paywall containers suppress Article capture.
        const paywallCardsURL = "https://shop.example/journal/paywall-cards";
        await allSites.context.route(paywallCardsURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Journal Index</title>
<article id="card-with-paywall-link">
  <div class="paywall"><a rel="bookmark" href="/subscribe" aria-label="Subscribe now">Subscribe</a></div>
  <h2><a rel="bookmark" href="/journal/real-story">Real Story</a></h2>
  <p id="card-story-snippet">Preview text</p>
</article>
<div class="paywall">
  <article id="paywalled-article">
    <h2><a rel="bookmark" href="/journal/locked">Locked Story</a></h2>
    <p id="paywalled-paragraph">Paywall enclosed story paragraph.</p>
  </article>
</div>`,
          }),
        );
        await page.goto(paywallCardsURL);
        await page.locator("#card-story-snippet").scrollIntoViewIfNeeded();
        await rightClick(page, "#card-story-snippet");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Real story card bar to close");
        const realStorySaved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(realStorySaved.url, "https://shop.example/journal/real-story");
        assert.equal(realStorySaved.title, "Real Story");

        await page.locator("#paywalled-paragraph").scrollIntoViewIfNeeded();
        await rightClick(page, "#paywalled-paragraph");
        await dialog(page).waitFor();
        assert.equal(await chip("Article").count(), 0);
        await page.keyboard.press("Escape");
        await waitFor(async () => (await barCount(page)) === 0, "Paywalled paragraph bar to close");

        // display:contents article remains capturable while an article inside an open shadow-root .paywall host is suppressed.
        const contentsShadowURL = "https://shop.example/journal/contents-and-shadow";
        await allSites.context.route(contentsShadowURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Contents and Shadow</title>
<article id="contents-article" style="display: contents">
  <h2><a rel="bookmark" href="/journal/contents-story">Contents Story</a></h2>
  <p id="contents-snippet">Visible text inside contents article</p>
</article>
<div id="shadow-paywall-host" class="paywall"></div>
<script>
  const host = document.getElementById("shadow-paywall-host");
  const shadow = host.attachShadow({ mode: "open" });
  shadow.innerHTML = '<article><h2><a rel="bookmark" href="/journal/shadow-locked">Shadow Locked</a></h2><p id="shadow-paywall-p">Hidden inside shadow paywall</p></article>';
</script>`,
          }),
        );
        await page.goto(contentsShadowURL);
        await page.locator("#contents-snippet").scrollIntoViewIfNeeded();
        await rightClick(page, "#contents-snippet");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Contents story card bar to close");
        const contentsSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(contentsSaved.url, "https://shop.example/journal/contents-story");
        assert.equal(contentsSaved.title, "Contents Story");

        await rightClick(page, "#shadow-paywall-host #shadow-paywall-p");
        await dialog(page).waitFor();
        assert.equal(await chip("Article").count(), 0);
        await page.keyboard.press("Escape");
        await waitFor(async () => (await barCount(page)) === 0, "Paywalled paragraph bar to close");

        // Hidden display:contents inside display:none and boxless hidden-only bookmarks are excluded.
        const hiddenContentsURL = "https://shop.example/journal/hidden-contents";
        await allSites.context.route(hiddenContentsURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Hidden Contents Check</title>
<article id="hidden-contents-card">
  <a rel="bookmark" href="/hidden-bookmark" style="display: contents"><span style="display: none">Hidden Bookmark</span></a>
  <h2><a rel="bookmark" href="/journal/visible-story">Visible Story</a></h2>
  <p id="visible-story-snippet">Card snippet text</p>
</article>
<article id="hidden-contents-article">
  <h1>Real Visible Headline</h1>
  <div style="display: none"><p style="display: contents">SECRET_DISPLAY_NONE should never appear in saved article body even with extra padding words to meet length thresholds.</p></div>
  <p id="visible-prose-p">${Array.from({ length: 45 }, (_, i) => `prose${i}`).join(" ")}</p>
</article>`,
          }),
        );
        await page.goto(hiddenContentsURL);
        await page.locator("#visible-story-snippet").scrollIntoViewIfNeeded();
        await rightClick(page, "#visible-story-snippet");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Visible story card bar to close");
        const visibleStorySaved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(visibleStorySaved.url, "https://shop.example/journal/visible-story");
        assert.equal(visibleStorySaved.title, "Visible Story");

        await page.locator("#visible-prose-p").scrollIntoViewIfNeeded();
        await rightClick(page, "#visible-prose-p");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Visible prose article bar to close");
        const visibleProseSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.doesNotMatch(visibleProseSaved.text, /SECRET_DISPLAY_NONE/);

        // Reordered repeated variant values are rejected as a variant mismatch.
        const reorderedVarURL = "https://shop.example/products/reordered-var?variant=blue&variant=small";
        await allSites.context.route(reorderedVarURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Reordered Variant Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Reordered Variant Coat",
              brand: "North Loom",
              offers: { "@type": "Offer", url: "https://shop.example/products/reordered-var?variant=small&variant=blue", price: "49.00", priceCurrency: "USD" },
            })}</script>
<h1 id="reordered-var-title">Reordered Variant Coat</h1>`,
          }),
        );
        await page.goto(reorderedVarURL);
        const reorderedVarSaved = await saveProduct("#reordered-var-title", "North Loom");
        assert.equal(reorderedVarSaved.url, reorderedVarURL);
        assert.equal(reorderedVarSaved.product?.price, undefined);

        // Currency-only priceSpecification offer never displaces an earlier priced exact match.
        const specRankURL = "https://shop.example/products/spec-rank";
        await allSites.context.route(specRankURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Spec Rank Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Spec Rank Coat",
              brand: "North Loom",
              offers: [
                { "@type": "Offer", url: specRankURL, price: "35.00", priceCurrency: "USD" },
                { "@type": "Offer", url: specRankURL, availability: "InStock", priceSpecification: { "@type": "PriceSpecification", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="spec-rank-title">Spec Rank Coat</h1>`,
          }),
        );
        await page.goto(specRankURL);
        const specRankSaved = await saveProduct("#spec-rank-title", "$35.00 · North Loom");
        assert.equal(specRankSaved.product?.price, "$35.00");

        // Deeply nested (>128 wrappers) enclosing .paywall and light-DOM slotted shadow paywall both suppress Article capture.
        const deepAndSlottedPaywallURL = "https://shop.example/journal/deep-slotted-paywall";
        await allSites.context.route(deepAndSlottedPaywallURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Deep and Slotted Paywalls</title>
<div class="paywall" id="deep-paywall-root"></div>
<div id="slotted-paywall-host">
  <article id="slotted-article">
    <h2><a rel="bookmark" href="/journal/slotted-locked">Slotted Story</a></h2>
    <p id="slotted-paragraph">Light-DOM paragraph projected into shadow paywall.</p>
  </article>
</div>
<script>
  let container = document.getElementById("deep-paywall-root");
  for (let i = 0; i < 135; i += 1) {
    const inner = document.createElement("div");
    container.appendChild(inner);
    container = inner;
  }
  container.innerHTML = '<article><h2><a rel="bookmark" href="/journal/deep-locked">Deep Story</a></h2><p id="deep-paywall-p">Deeply nested paywall paragraph.</p></article>';
  const slottedHost = document.getElementById("slotted-paywall-host");
  const slottedShadow = slottedHost.attachShadow({ mode: "open" });
  slottedShadow.innerHTML = '<div class="paywall"><slot></slot></div>';
</script>`,
          }),
        );
        await page.goto(deepAndSlottedPaywallURL);
        await page.locator("#deep-paywall-p").scrollIntoViewIfNeeded();
        await rightClick(page, "#deep-paywall-p");
        await dialog(page).waitFor();
        assert.equal(await chip("Article").count(), 0);
        await page.keyboard.press("Escape");
        await waitFor(async () => (await barCount(page)) === 0, "Deep paywall bar to close");

        await page.locator("#slotted-paragraph").scrollIntoViewIfNeeded();
        await rightClick(page, "#slotted-paragraph");
        await dialog(page).waitFor();
        assert.equal(await chip("Article").count(), 0);
        await page.keyboard.press("Escape");
        await waitFor(async () => (await barCount(page)) === 0, "Slotted paywall bar to close");

        // Alias variant offer with extra query param beats generic browser-path offer.
        const aliasExtraURL = "https://shop.example/p/alias-extra-123";
        await allSites.context.route(aliasExtraURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Alias Extra Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Alias Extra Coat",
              brand: "North Loom",
              url: "https://shop.example/products/alias-extra-coat?variant=blue",
              offers: [
                { "@type": "Offer", url: aliasExtraURL, price: "15.00", priceCurrency: "USD" },
                { "@type": "Offer", url: "https://shop.example/products/alias-extra-coat?variant=blue&warehouse=west", price: "35.00", priceCurrency: "USD" },
              ],
            })}</script>
<h1 id="alias-extra-title">Alias Extra Coat</h1>`,
          }),
        );
        await page.goto(aliasExtraURL);
        const aliasExtraSaved = await saveProduct("#alias-extra-title", "$35.00 · North Loom");
        assert.equal(aliasExtraSaved.url, "https://shop.example/products/alias-extra-coat?variant=blue");
        assert.equal(aliasExtraSaved.product?.price, "$35.00");

        // Cross-path variant conflict keeps browser destination, while bare alias inherits browser ?variant=.
        const crossConflictVarURL = "https://shop.example/p/conflict-var?variant=blue";
        await allSites.context.route(crossConflictVarURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Conflict Variant Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Conflict Variant Coat",
              brand: "North Loom",
              url: "https://shop.example/products/conflict-coat?variant=red",
              offers: { "@type": "Offer", price: "99.00", priceCurrency: "USD" },
            })}</script>
<h1 id="cross-conflict-var-title">Conflict Variant Coat</h1>`,
          }),
        );
        await page.goto(crossConflictVarURL);
        const crossConflictVarSaved = await saveProduct("#cross-conflict-var-title", "North Loom");
        assert.equal(crossConflictVarSaved.url, crossConflictVarURL);
        assert.equal(crossConflictVarSaved.product?.price, undefined);

        const inheritVarAliasURL = "https://shop.example/p/inherit-var?variant=blue";
        await allSites.context.route(inheritVarAliasURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Inherit Variant Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Inherit Variant Coat",
              brand: "North Loom",
              url: "https://shop.example/products/inherit-coat",
              offers: { "@type": "Offer", url: "https://shop.example/products/inherit-coat?variant=blue", price: "45.00", priceCurrency: "USD" },
            })}</script>
<h1 id="inherit-var-title">Inherit Variant Coat</h1>`,
          }),
        );
        await page.goto(inheritVarAliasURL);
        const inheritVarSaved = await saveProduct("#inherit-var-title", "$45.00 · North Loom");
        assert.equal(inheritVarSaved.url, "https://shop.example/products/inherit-coat?variant=blue");
        assert.equal(inheritVarSaved.product?.price, "$45.00");

        // eBay repeated ?var= values preserve order and reject mismatched second ?var= offer price.
        const ebayMultiVarURL = "https://www.ebay.com/itm/445566778899?var=red&var=small";
        await allSites.context.route(ebayMultiVarURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Multi Var Knit — eBay</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Multi Var Knit",
              brand: "Loom",
              offers: { "@type": "Offer", url: "https://www.ebay.com/itm/445566778899?var=red&var=large", price: "49.00", priceCurrency: "USD" },
            })}</script>
<h1 id="ebay-multi-var-title">Multi Var Knit</h1>`,
          }),
        );
        await page.goto(ebayMultiVarURL);
        const ebayMultiVarSaved = await saveProduct("#ebay-multi-var-title", "Loom");
        assert.equal(ebayMultiVarSaved.url, ebayMultiVarURL);
        assert.equal(ebayMultiVarSaved.product?.price, undefined);

        // Inline-rich generic <article> (>256 inline spans) and leaf <li> with nested excluded paywall/form/comments/contenteditable preserve only visible prose and non-excluded headings.
        const richArticleURL = "https://shop.example/journal/inline-rich";
        const spanWords = Array.from({ length: 280 }, (_, index) => `<span>word${index}</span>`).join(" ");
        await allSites.context.route(richArticleURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Fallback Journal Title</title>
<article id="rich-article">
  <div class="paywall"><h1>PAYWALL_HEADING</h1></div>
  <div contenteditable="true"><h1>DRAFT_HEADING</h1></div>
  <h1>Inline <span aria-hidden="true">HEADING_HIDDEN </span>Rich Article</h1>
  <div contenteditable="true"><p>DRAFT_SECRET</p></div>
  <p id="rich-paragraph">${spanWords}<span aria-hidden="true"> HIDDEN</span></p>
  <ul>
    <li>Leaf prose preserved cleanly across excluded children.<div class="paywall"><p>PAYWALL_SECRET</p></div><form><p>FORM_SECRET</p></form><div class="comments-section"><p>COMMENT_SECRET</p></div></li>
  </ul>
</article>`,
          }),
        );
        await page.goto(richArticleURL);
        await page.locator("#rich-paragraph").scrollIntoViewIfNeeded();
        await rightClick(page, "#rich-paragraph");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Rich article bar to close");
        const richSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(richSaved.title, "Inline Rich Article");
        assert.match(richSaved.text, /word279/);
        assert.match(richSaved.text, /Leaf prose preserved cleanly/);
        assert.doesNotMatch(richSaved.text, /PAYWALL_HEADING|DRAFT_HEADING|HEADING_HIDDEN|DRAFT_SECRET|HIDDEN|PAYWALL_SECRET|FORM_SECRET|COMMENT_SECRET/);

        const searchStoreURL = "https://shop.example/products/wool-coat?keywords=coat&source=collection&utm_source=ig";
        await allSites.context.route(searchStoreURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Merino Wool Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="Merino Wool Coat">
<meta property="og:url" content="https://m.shop.example/products/other-coat">
<meta property="product:price:amount" content="249.00">
<meta property="product:price:currency" content="USD">
<h1 id="search-title">Merino Wool Coat</h1>`,
          }),
        );
        await page.goto(searchStoreURL);
        const searchSaved = await saveProduct("#search-title", undefined, "Save link with reaction");
        assert.equal(searchSaved.url, "https://shop.example/products/wool-coat?keywords=coat&source=collection");
        assert.equal(searchSaved.product?.price, undefined);

        // Hash-route SPA checkout closes open capture bar cleanly.
        await rightClick(page, "#search-title");
        await chip("Product").waitFor();
        await page.evaluate(() => {
          location.hash = "#/checkout";
        });
        await waitFor(async () => (await barCount(page)) === 0, "Capture bar to close on hashchange to #/checkout");

        // pushState into /checkout prevents open capture bar from saving on click.
        await page.goto(shopifyURL);
        await rightClick(page, "#product-title");
        await chip("Product").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
        const beforeCheckoutClick = (await savesFrom(allSites.worker)).length;
        await page.evaluate(() => {
          history.pushState({}, "", "/checkout");
        });
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Capture bar to dismiss without saving after pushState to /checkout");
        assert.equal((await savesFrom(allSites.worker)).length, beforeCheckoutClick);

        // Browser exact currency/multi-variant offers beat partial or conflicting alias offers.
        const currencyConflictURL = "https://shop.example/p/currency-123?variant=blue&currency=EUR";
        await allSites.context.route(currencyConflictURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Currency Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Currency Coat",
              brand: "North Loom",
              url: "https://shop.example/products/currency-coat?variant=blue",
              offers: [
                { "@type": "Offer", url: "https://shop.example/products/currency-coat?variant=blue&currency=USD", price: "85.00", priceCurrency: "USD" },
                { "@type": "Offer", url: currencyConflictURL, price: "45.00", priceCurrency: "EUR" },
              ],
            })}</script>
<h1 id="currency-coat-title">Currency Coat</h1>`,
          }),
        );
        await page.goto(currencyConflictURL);
        const currencyConflictSaved = await saveProduct("#currency-coat-title", "€45.00 · North Loom");
        assert.equal(currencyConflictSaved.product?.price, "€45.00");

        const currencyNonConflictAliasURL = "https://shop.example/p/currency-omitted-123?variant=blue&currency=EUR";
        await allSites.context.route(currencyNonConflictAliasURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Currency Omitted Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Currency Omitted Coat",
              brand: "North Loom",
              url: "https://shop.example/products/currency-omitted-coat?variant=blue",
              offers: [
                { "@type": "Offer", url: "https://shop.example/products/currency-omitted-coat?variant=blue", price: "85.00", priceCurrency: "USD" },
                { "@type": "Offer", url: currencyNonConflictAliasURL, price: "45.00", priceCurrency: "EUR" },
              ],
            })}</script>
<h1 id="currency-omitted-title">Currency Omitted Coat</h1>`,
          }),
        );
        await page.goto(currencyNonConflictAliasURL);
        const currencyOmittedSaved = await saveProduct("#currency-omitted-title", "€45.00 · North Loom");
        assert.equal(currencyOmittedSaved.product?.price, "€45.00");

        const multiVariantExactURL = "https://shop.example/p/multi-var-123?variant=blue&var=small";
        await allSites.context.route(multiVariantExactURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Multi Var Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Multi Var Coat",
              brand: "North Loom",
              url: "https://shop.example/products/multi-var-coat?variant=blue",
              offers: [
                { "@type": "Offer", url: "https://shop.example/products/multi-var-coat?variant=blue", price: "85.00", priceCurrency: "USD" },
                { "@type": "Offer", url: multiVariantExactURL, price: "45.00", priceCurrency: "USD" },
              ],
            })}</script>
<h1 id="multi-var-coat-title">Multi Var Coat</h1>`,
          }),
        );
        await page.goto(multiVariantExactURL);
        const multiVarExactSaved = await saveProduct("#multi-var-coat-title", "$45.00 · North Loom");
        assert.equal(multiVarExactSaved.product?.price, "$45.00");

        // Coupled priceSpecification extraction avoids borrowing currency from differently priced specs and skips maxPrice-only specs.
        const uncoupledSpecURL = "https://shop.example/products/uncoupled-spec";
        await allSites.context.route(uncoupledSpecURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Uncoupled Spec Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Uncoupled Spec Coat",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "100",
                priceSpecification: [{ "@type": "UnitPriceSpecification", price: "80", priceCurrency: "EUR" }],
              },
            })}</script>
<h1 id="uncoupled-spec-title">Uncoupled Spec Coat</h1>`,
          }),
        );
        await page.goto(uncoupledSpecURL);
        const uncoupledSpecSaved = await saveProduct("#uncoupled-spec-title", "100 · North Loom");
        assert.equal(uncoupledSpecSaved.product?.price, "100");
        assert.equal(uncoupledSpecSaved.product?.currency, undefined);

        const currencyOnlySpecURL = "https://shop.example/products/currency-only-spec";
        await allSites.context.route(currencyOnlySpecURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Currency Spec Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Currency Spec Coat",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "100",
                priceSpecification: [
                  { "@type": "PriceSpecification", priceCurrency: "USD" },
                  { "@type": "UnitPriceSpecification", price: "80", priceCurrency: "EUR" },
                ],
              },
            })}</script>
<h1 id="currency-only-spec-title">Currency Spec Coat</h1>`,
          }),
        );
        await page.goto(currencyOnlySpecURL);
        const currencyOnlySpecSaved = await saveProduct("#currency-only-spec-title", "$100 · North Loom");
        assert.equal(currencyOnlySpecSaved.product?.price, "$100");
        assert.equal(currencyOnlySpecSaved.product?.currency, "USD");

        const maxFirstSpecURL = "https://shop.example/products/max-first-spec";
        await allSites.context.route(maxFirstSpecURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Range Spec Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Range Spec Coat",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                priceSpecification: [
                  { "@type": "PriceSpecification", maxPrice: "120", priceCurrency: "USD" },
                  { "@type": "UnitPriceSpecification", price: "80", priceCurrency: "USD" },
                ],
              },
            })}</script>
<h1 id="max-first-spec-title">Range Spec Coat</h1>`,
          }),
        );
        await page.goto(maxFirstSpecURL);
        const maxFirstSpecSaved = await saveProduct("#max-first-spec-title", "$80–$120 · North Loom");
        assert.equal(maxFirstSpecSaved.product?.price, "$80–$120");

        // Empty first ?variant= and mixed-case ?Variant= work consistently for hasVariant and canonical aliases.
        const emptyFirstVariantURL = "https://shop.example/products/empty-first?variant=&variant=blue";
        await allSites.context.route(emptyFirstVariantURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Empty First Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Empty First Coat",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", url: "https://shop.example/products/empty-first?variant=red", offers: { "@type": "Offer", price: "10.00", priceCurrency: "USD" } },
                { "@type": "Product", url: "https://shop.example/products/empty-first?variant=blue", offers: { "@type": "Offer", price: "30.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="empty-first-title">Empty First Coat</h1>`,
          }),
        );
        await page.goto(emptyFirstVariantURL);
        const emptyFirstSaved = await saveProduct("#empty-first-title", "$30.00 · North Loom");
        assert.equal(emptyFirstSaved.product?.price, "$30.00");

        const emptyFirstNoMatchURL = "https://shop.example/products/empty-first-nomatch?variant=&variant=blue";
        await allSites.context.route(emptyFirstNoMatchURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Empty First No Match Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Empty First No Match Coat",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Wrong Red Variant Coat", sku: "RED-ONLY", url: "https://shop.example/products/empty-first-nomatch?variant=red", offers: { "@type": "Offer", price: "10.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="empty-first-nomatch-title">Empty First No Match Coat</h1>`,
          }),
        );
        await page.goto(emptyFirstNoMatchURL);
        const emptyFirstNoMatchSaved = await saveProduct("#empty-first-nomatch-title", "North Loom");
        assert.equal(emptyFirstNoMatchSaved.title, "Empty First No Match Coat");
        assert.equal(emptyFirstNoMatchSaved.product?.sku, undefined);
        assert.equal(emptyFirstNoMatchSaved.product?.price, undefined);

        const upperVariantAliasURL = "https://shop.example/p/upper-var?Variant=Blue";
        await allSites.context.route(upperVariantAliasURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Upper Case Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Upper Case Coat",
              brand: "North Loom",
              url: "https://shop.example/products/upper-coat",
              offers: { "@type": "Offer", url: "https://shop.example/products/upper-coat?Variant=Blue", price: "55.00", priceCurrency: "USD" },
            })}</script>
<h1 id="upper-var-title">Upper Case Coat</h1>`,
          }),
        );
        await page.goto(upperVariantAliasURL);
        const upperVarSaved = await saveProduct("#upper-var-title", "$55.00 · North Loom");
        assert.equal(upperVarSaved.url, "https://shop.example/products/upper-coat?Variant=Blue");
        assert.equal(upperVarSaved.product?.price, "$55.00");

        // Canonical-link-only alias without Product.url still matches canonical alias offers.
        const linkAliasURL = "https://shop.example/p/link-alias-123?variant=blue";
        await allSites.context.route(linkAliasURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Link Alias Coat</title>
<link rel="canonical" href="https://shop.example/products/link-alias-coat?variant=blue">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Link Alias Coat",
              brand: "North Loom",
              offers: { "@type": "Offer", url: "https://shop.example/products/link-alias-coat?variant=blue", price: "65.00", priceCurrency: "USD" },
            })}</script>
<h1 id="link-alias-title">Link Alias Coat</h1>`,
          }),
        );
        await page.goto(linkAliasURL);
        const linkAliasSaved = await saveProduct("#link-alias-title", "$65.00 · North Loom");
        assert.equal(linkAliasSaved.url, "https://shop.example/products/link-alias-coat?variant=blue");
        assert.equal(linkAliasSaved.product?.price, "$65.00");

        // visibility: visible children inside visibility: hidden wrappers are preserved while hidden siblings and nested hidden blocks stay excluded.
        const visibilityRestoreURL = "https://shop.example/journal/visibility-restore";
        const visibleRestoreBody = Array.from({ length: 42 }, (_, index) => `restored${index}`).join(" ");
        await allSites.context.route(visibilityRestoreURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Visibility Restore Article</title>
<article id="visibility-restore-article">
  <h1>Restored Visibility Story</h1>
  <div style="visibility: hidden">
    <p id="vis-child" style="visibility: visible">${visibleRestoreBody}</p>
    <p>HIDDEN_SIBLING_SECRET</p>
  </div>
  <ul>
    <li>Visible list text preserved cleanly.<div style="visibility: hidden"><p>HIDDEN_NESTED_LI_SECRET</p></div></li>
  </ul>
</article>`,
          }),
        );
        await page.goto(visibilityRestoreURL);
        await page.locator("#vis-child").scrollIntoViewIfNeeded();
        await rightClick(page, "#vis-child");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Visibility restore article bar to close");
        const visibilityRestoreSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.match(visibilityRestoreSaved.text, /restored41/);
        assert.match(visibilityRestoreSaved.text, /Visible list text preserved cleanly/);
        assert.doesNotMatch(visibilityRestoreSaved.text, /HIDDEN_SIBLING_SECRET|HIDDEN_NESTED_LI_SECRET/);

        // display: contents bookmarks after >512 hidden children and via <slot> projection remain selectable.
        const largeContentsBookmarkURL = "https://shop.example/journal/large-contents-bookmark";
        const sixHundredHiddenSpans = "<span hidden></span>".repeat(600);
        await allSites.context.route(largeContentsBookmarkURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Contents Bookmark Cases</title>
<article id="card-600">
  <a rel="bookmark" href="https://shop.example/articles/after-600" style="display: contents">${sixHundredHiddenSpans}<span>After 600 Bookmark</span></a>
  <p id="card-600-summary">Summary after 600 hidden children</p>
</article>
<div id="shadow-card-host"><span>Slotted Bookmark Title</span></div>
<script>
  const shadowCardRoot = document.getElementById("shadow-card-host").attachShadow({ mode: "open" });
  shadowCardRoot.innerHTML = '<article><a rel="bookmark" href="https://shop.example/articles/slotted-bookmark" style="display: contents"><slot></slot></a><p id="slot-card-body">Shadow card summary</p></article>';
</script>`,
          }),
        );
        await page.goto(largeContentsBookmarkURL);
        await page.locator("#card-600-summary").scrollIntoViewIfNeeded();
        await rightClick(page, "#card-600-summary");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "After-600 bookmark bar to close");
        const card600Saved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(card600Saved.url, "https://shop.example/articles/after-600");
        assert.equal(card600Saved.title, "After 600 Bookmark");

        await page.locator("#slot-card-body").scrollIntoViewIfNeeded();
        await rightClick(page, "#slot-card-body");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Slotted bookmark bar to close");
        const slottedBookmarkSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(slottedBookmarkSaved.url, "https://shop.example/articles/slotted-bookmark");
        assert.equal(slottedBookmarkSaved.title, "Slotted Bookmark Title");

        // Light-DOM bookmark and paragraph inside an <article> projected into a shadow .paywall <slot> are excluded.
        const mixedSlottedArticleURL = "https://shop.example/journal/mixed-slotted-article";
        const mixedVisibleBody = Array.from({ length: 42 }, (_, index) => `slotted${index}`).join(" ");
        await allSites.context.route(mixedSlottedArticleURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Mixed Slotted Article</title>
<article id="slotted-paywall-article">
  <h1>Open Slot Story</h1>
  <a rel="bookmark" slot="gated" href="https://shop.example/gated-secret">Gated Link</a>
  <p slot="gated">SLOTTED_PAYWALL_SECRET</p>
  <p id="slotted-visible-body">Visible default slot prose ${mixedVisibleBody}</p>
</article>
<script>
  const articleHost = document.getElementById("slotted-paywall-article");
  const mixedShadow = articleHost.attachShadow({ mode: "open" });
  mixedShadow.innerHTML = '<div class="paywall"><slot name="gated"></slot></div><slot></slot>';
</script>`,
          }),
        );
        await page.goto(mixedSlottedArticleURL);
        await page.locator("#slotted-visible-body").scrollIntoViewIfNeeded();
        await rightClick(page, "#slotted-visible-body");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Mixed slotted article bar to close");
        const mixedSlottedSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(mixedSlottedSaved.url, mixedSlottedArticleURL);
        assert.match(mixedSlottedSaved.text, /Visible default slot prose/);
        assert.doesNotMatch(mixedSlottedSaved.text, /SLOTTED_PAYWALL_SECRET|Gated Link/);

        // Multi-product JSON-LD on canonical alias page selects the coat matched to link[rel="canonical"] whether sibling is URL-less or named.
        const multiAliasNullHatURL = "https://shop.example/p/multi-alias-1?variant=blue";
        await allSites.context.route(multiAliasNullHatURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Alias Coat 1</title>
<link rel="canonical" href="https://shop.example/products/coat-multi-1?variant=blue">
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "Product", name: "Coat Multi 1", brand: "North Loom", offers: { "@type": "Offer", url: "https://shop.example/products/coat-multi-1?variant=blue", price: "65.00", priceCurrency: "USD" } },
              { "@context": "https://schema.org", "@type": "Product", name: "Hat Related 1", brand: "North Loom", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
            ])}</script>
<h1 id="multi-alias-1-title">Coat Multi 1</h1>`,
          }),
        );
        await page.goto(multiAliasNullHatURL);
        const multiAlias1Saved = await saveProduct("#multi-alias-1-title", "$65.00 · North Loom");
        assert.equal(multiAlias1Saved.url, "https://shop.example/products/coat-multi-1?variant=blue");
        assert.equal(multiAlias1Saved.product?.price, "$65.00");

        const multiAliasNamedHatURL = "https://shop.example/p/multi-alias-2?variant=blue";
        await allSites.context.route(multiAliasNamedHatURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Alias Coat 2</title>
<link rel="canonical" href="https://shop.example/products/coat-multi-2?variant=blue">
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "Product", name: "Coat Multi 2", brand: "North Loom", offers: { "@type": "Offer", url: "https://shop.example/products/coat-multi-2?variant=blue", price: "65.00", priceCurrency: "USD" } },
              { "@context": "https://schema.org", "@type": "Product", name: "Hat Related 2", brand: "North Loom", url: "https://shop.example/products/hat-multi-2", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
            ])}</script>
<h1 id="multi-alias-2-title">Coat Multi 2</h1>`,
          }),
        );
        await page.goto(multiAliasNamedHatURL);
        const multiAlias2Saved = await saveProduct("#multi-alias-2-title", "$65.00 · North Loom");
        assert.equal(multiAlias2Saved.url, "https://shop.example/products/coat-multi-2?variant=blue");
        assert.equal(multiAlias2Saved.product?.price, "$65.00");

        // Hashless alias does not veto an exact browser #/ route offer.
        const hashAliasRequestURL = "https://shop.example/p/hash-alias-123";
        const hashAliasPageURL = `${hashAliasRequestURL}#/blue`;
        await allSites.context.route(hashAliasRequestURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Hash Route Alias Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Hash Route Alias Coat",
              brand: "North Loom",
              url: "https://shop.example/products/hash-coat",
              offers: { "@type": "Offer", url: hashAliasPageURL, availability: "https://schema.org/InStock", price: "45.00", priceCurrency: "USD" },
            })}</script>
<h1 id="hash-alias-title">Hash Route Alias Coat</h1>`,
          }),
        );
        await page.goto(hashAliasPageURL);
        const hashAliasSaved = await saveProduct("#hash-alias-title", "$45.00 · North Loom");
        assert.equal(hashAliasSaved.url, "https://shop.example/products/hash-coat");
        assert.equal(hashAliasSaved.product?.price, "$45.00");
        assert.equal(hashAliasSaved.product?.availability, "In stock");

        // InStock browser-path offer with extra query param beats URL-less OutOfStock offer.
        const stockRankURL = "https://shop.example/p/stock-rank-123";
        await allSites.context.route(stockRankURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Stock Rank Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Stock Rank Coat",
              brand: "North Loom",
              url: "https://shop.example/products/stock-coat",
              offers: [
                { "@type": "Offer", availability: "https://schema.org/OutOfStock", price: "85.00", priceCurrency: "USD" },
                { "@type": "Offer", url: `${stockRankURL}?warehouse=west`, availability: "https://schema.org/InStock", price: "45.00", priceCurrency: "USD" },
              ],
            })}</script>
<h1 id="stock-rank-title">Stock Rank Coat</h1>`,
          }),
        );
        await page.goto(stockRankURL);
        const stockRankSaved = await saveProduct("#stock-rank-title", "$45.00 · North Loom");
        assert.equal(stockRankSaved.product?.price, "$45.00");
        assert.equal(stockRankSaved.product?.availability, "In stock");

        // Exact-price priceSpecification beats earlier currency-only spec, and OG currency does not relabel differently priced JSON-LD.
        const specPriorityURL = "https://shop.example/products/spec-priority";
        await allSites.context.route(specPriorityURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Spec Priority Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Spec Priority Coat",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "100",
                priceSpecification: [
                  { "@type": "PriceSpecification", priceCurrency: "EUR" },
                  { "@type": "UnitPriceSpecification", price: "100", priceCurrency: "USD" },
                ],
              },
            })}</script>
<h1 id="spec-priority-title">Spec Priority Coat</h1>`,
          }),
        );
        await page.goto(specPriorityURL);
        const specPrioritySaved = await saveProduct("#spec-priority-title", "$100 · North Loom");
        assert.equal(specPrioritySaved.product?.price, "$100");
        assert.equal(specPrioritySaved.product?.currency, "USD");

        const ogCurrencyIsolationURL = "https://shop.example/products/og-currency-isolation";
        await allSites.context.route(ogCurrencyIsolationURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Currency Coat</title>
<meta property="og:type" content="product">
<meta property="product:price:amount" content="80">
<meta property="product:price:currency" content="EUR">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "OG Currency Coat",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "100",
                priceSpecification: [{ "@type": "UnitPriceSpecification", price: "80", priceCurrency: "EUR" }],
              },
            })}</script>
<h1 id="og-currency-isolation-title">OG Currency Coat</h1>`,
          }),
        );
        await page.goto(ogCurrencyIsolationURL);
        const ogCurrencyIsolationSaved = await saveProduct("#og-currency-isolation-title", "100 · North Loom");
        assert.equal(ogCurrencyIsolationSaved.product?.price, "100");
        assert.equal(ogCurrencyIsolationSaved.product?.currency, undefined);

        // Nested <slot> with .paywall inner fallback is excluded step-by-step.
        const nestedSlotURL = "https://shop.example/journal/nested-slot-paywall";
        const nestedSlotPadding = Array.from({ length: 40 }, (_, index) => `nested${index}`).join(" ");
        await allSites.context.route(nestedSlotURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Nested Slot Story</title>
<article id="nested-slot-article">
  <h1>Nested Slot Story</h1>
  <p id="nested-slot-p">Public nested slot lead ${nestedSlotPadding} <span id="nested-outer-host"><slot class="paywall" id="nested-inner-slot">EXCLUDED_INNER_FALLBACK</slot></span></p>
</article>
<script>
  const nestedHost = document.getElementById("nested-outer-host");
  const nestedShadow = nestedHost.attachShadow({ mode: "open" });
  nestedShadow.innerHTML = '<slot id="nested-outer-slot"></slot>';
</script>`,
          }),
        );
        await page.goto(nestedSlotURL);
        await page.locator("#nested-slot-p").scrollIntoViewIfNeeded();
        await rightClick(page, "#nested-slot-p");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Nested slot article bar to close");
        const nestedSlotSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.match(nestedSlotSaved.text, /Public nested slot lead/);
        assert.doesNotMatch(nestedSlotSaved.text, /EXCLUDED_INNER_FALLBACK/);

        // Wide 12,000-child paragraphs and bookmarks stay lazy and fast.
        const wideDomURL = "https://shop.example/journal/wide-dom";
        const wideLead = Array.from({ length: 42 }, (_, index) => `wide${index}`).join(" ");
        await allSites.context.route(wideDomURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Wide DOM Story</title>
<article id="wide-card">
  <a id="wide-bookmark" rel="bookmark" href="https://shop.example/articles/wide-bookmark" style="display: contents"><span>Wide Bookmark</span></a>
  <p id="wide-card-summary">Wide card summary</p>
</article>
<article id="wide-article">
  <h1>Wide DOM Story</h1>
  <p id="wide-para">Leading visible prose ${wideLead} </p>
</article>
<script>
  const bookmark = document.getElementById("wide-bookmark");
  const hiddenFrag = document.createDocumentFragment();
  for (let i = 0; i < 12000; i += 1) {
    const s = document.createElement("span");
    s.hidden = true;
    hiddenFrag.appendChild(s);
  }
  bookmark.appendChild(hiddenFrag);
  const widePara = document.getElementById("wide-para");
  const visibleFrag = document.createDocumentFragment();
  for (let i = 0; i < 12000; i += 1) {
    const s = document.createElement("span");
    s.textContent = "w";
    visibleFrag.appendChild(s);
  }
  widePara.appendChild(visibleFrag);
</script>`,
          }),
        );
        await page.goto(wideDomURL);
        await page.locator("#wide-card-summary").scrollIntoViewIfNeeded();
        await rightClick(page, "#wide-card-summary");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Wide bookmark bar to close");
        const wideCardSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(wideCardSaved.url, "https://shop.example/articles/wide-bookmark");
        assert.equal(wideCardSaved.title, "Wide Bookmark");

        await page.locator("#wide-para").scrollIntoViewIfNeeded();
        await rightClick(page, "#wide-para");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Wide article bar to close");
        const wideParaSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.match(wideParaSaved.text, /Leading visible prose/);

        // Reordered query params remain exact Tier 5, ProductGroup picks fullest multi-variant match, and leading empty ?variant= is stripped from aliases.
        const reorderedBrowserOfferURL = "https://shop.example/p/reordered-q-123?variant=blue&currency=EUR";
        await allSites.context.route(reorderedBrowserOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Reordered Query Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Reordered Query Coat",
              brand: "North Loom",
              url: "https://shop.example/products/reordered-q-coat?variant=blue",
              offers: [
                { "@type": "Offer", url: "https://shop.example/products/reordered-q-coat?variant=blue", price: "85.00", priceCurrency: "USD" },
                { "@type": "Offer", url: "https://shop.example/p/reordered-q-123?currency=EUR&variant=blue", price: "45.00", priceCurrency: "EUR" },
              ],
            })}</script>
<h1 id="reordered-q-title">Reordered Query Coat</h1>`,
          }),
        );
        await page.goto(reorderedBrowserOfferURL);
        const reorderedBrowserSaved = await saveProduct("#reordered-q-title", "€45.00 · North Loom");
        assert.equal(reorderedBrowserSaved.product?.price, "€45.00");
        assert.equal(reorderedBrowserSaved.product?.currency, "EUR");

        const groupMultiVarURL = "https://shop.example/products/group-multi-var?variant=blue&var=small";
        await allSites.context.route(groupMultiVarURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Group Multi Var Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Group Multi Var Coat",
              brand: "North Loom",
              url: "https://shop.example/products/group-multi-var",
              hasVariant: [
                { "@type": "Product", sku: "BLUE-ONLY", url: "https://shop.example/products/group-multi-var?variant=blue", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", sku: "BLUE-SMALL", url: "https://shop.example/products/group-multi-var?var=small&variant=blue", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="group-multi-var-title">Group Multi Var Coat</h1>`,
          }),
        );
        await page.goto(groupMultiVarURL);
        const groupMultiVarSaved = await saveProduct("#group-multi-var-title", "$45.00 · North Loom");
        assert.equal(groupMultiVarSaved.product?.sku, "BLUE-SMALL");
        assert.equal(groupMultiVarSaved.product?.price, "$45.00");

        const emptyLeadAliasURL = "https://shop.example/p/empty-lead-alias";
        await allSites.context.route(emptyLeadAliasURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Empty Lead Alias Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Empty Lead Alias Coat",
              brand: "North Loom",
              url: "https://shop.example/products/empty-lead-coat?variant=&variant=blue",
              offers: { "@type": "Offer", url: "https://shop.example/products/empty-lead-coat?variant=blue", price: "55.00", priceCurrency: "USD" },
            })}</script>
<h1 id="empty-lead-alias-title">Empty Lead Alias Coat</h1>`,
          }),
        );
        await page.goto(emptyLeadAliasURL);
        const emptyLeadAliasSaved = await saveProduct("#empty-lead-alias-title", "$55.00 · North Loom");
        assert.equal(emptyLeadAliasSaved.url, "https://shop.example/products/empty-lead-coat?variant=blue");
        assert.equal(emptyLeadAliasSaved.product?.price, "$55.00");

        // Exact listing ID value order and parameter key case are preserved.
        const repeatedIDOrderURL = "https://shop.example/item-order?id=A&id=B";
        await allSites.context.route(repeatedIDOrderURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Ordered IDs Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Ordered IDs Coat",
              brand: "North Loom",
              offers: [
                { "@type": "Offer", url: "https://shop.example/item-order?id=B&id=A", price: "85.00", priceCurrency: "USD" },
                { "@type": "Offer", url: "https://shop.example/item-order?id=A&id=B", price: "45.00", priceCurrency: "USD" },
              ],
            })}</script>
<h1 id="ordered-ids-title">Ordered IDs Coat</h1>`,
          }),
        );
        await page.goto(repeatedIDOrderURL);
        const repeatedIDOrderSaved = await saveProduct("#ordered-ids-title", "$45.00 · North Loom");
        assert.equal(repeatedIDOrderSaved.url, "https://shop.example/item-order?id=A&id=B");
        assert.equal(repeatedIDOrderSaved.product?.price, "$45.00");

        const caseKeyOrderURL = "https://shop.example/item-case?Store=us";
        await allSites.context.route(caseKeyOrderURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Case Key Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Case Key Coat",
              brand: "North Loom",
              offers: [
                { "@type": "Offer", url: "https://shop.example/item-case?store=us", price: "85.00", priceCurrency: "USD" },
                { "@type": "Offer", url: "https://shop.example/item-case?Store=us", price: "45.00", priceCurrency: "USD" },
              ],
            })}</script>
<h1 id="case-key-title">Case Key Coat</h1>`,
          }),
        );
        await page.goto(caseKeyOrderURL);
        const caseKeyOrderSaved = await saveProduct("#case-key-title", "$45.00 · North Loom");
        assert.equal(caseKeyOrderSaved.url, "https://shop.example/item-case?Store=us");
        assert.equal(caseKeyOrderSaved.product?.price, "$45.00");

        // Exact canonical alias Product beats partial browser-path sibling; mainEntityOfPage identifies Coat in mixed graph; same-path og:url does not mask canonical link.
        const partialBrowserVsExactAliasURL = "https://shop.example/p/partial-vs-alias?variant=blue";
        await allSites.context.route(partialBrowserVsExactAliasURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Exact Alias Coat</title>
<link rel="canonical" href="https://shop.example/products/exact-alias-coat?variant=blue">
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "Product", name: "Hat Sibling", brand: "North Loom", url: "https://shop.example/p/partial-vs-alias", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              { "@context": "https://schema.org", "@type": "Product", name: "Exact Alias Coat", brand: "North Loom", url: "https://shop.example/products/exact-alias-coat?variant=blue", offers: { "@type": "Offer", price: "65.00", priceCurrency: "USD" } },
            ])}</script>
<h1 id="partial-vs-alias-title">Exact Alias Coat</h1>`,
          }),
        );
        await page.goto(partialBrowserVsExactAliasURL);
        const partialVsExactSaved = await saveProduct("#partial-vs-alias-title", "$65.00 · North Loom");
        assert.equal(partialVsExactSaved.url, "https://shop.example/products/exact-alias-coat?variant=blue");
        assert.equal(partialVsExactSaved.title, "Exact Alias Coat — $65.00");
        assert.equal(partialVsExactSaved.product?.price, "$65.00");

        const mainEntityMixedGraphURL = "https://shop.example/products/main-entity-coat?variant=blue";
        await allSites.context.route(mainEntityMixedGraphURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Main Entity Coat</title>
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "Product", name: "Main Entity Blue Coat", brand: "North Loom", mainEntityOfPage: { "@type": "WebPage", "@id": mainEntityMixedGraphURL }, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              { "@context": "https://schema.org", "@type": "Product", name: "Related Red Coat", brand: "North Loom", url: "https://shop.example/products/main-entity-coat?variant=red", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
            ])}</script>
<h1 id="main-entity-title">Main Entity Blue Coat</h1>`,
          }),
        );
        await page.goto(mainEntityMixedGraphURL);
        const mainEntitySaved = await saveProduct("#main-entity-title", "$45.00 · North Loom");
        assert.equal(mainEntitySaved.url, mainEntityMixedGraphURL);
        assert.equal(mainEntitySaved.title, "Main Entity Blue Coat — $45.00");
        assert.equal(mainEntitySaved.product?.price, "$45.00");

        const samePathOgWithCanonicalAliasURL = "https://shop.example/p/same-og-alias?variant=blue";
        await allSites.context.route(samePathOgWithCanonicalAliasURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Same OG Coat</title>
<meta property="og:url" content="${samePathOgWithCanonicalAliasURL}">
<link rel="canonical" href="https://shop.example/products/same-og-coat?variant=blue">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Same OG Coat",
              brand: "North Loom",
              offers: { "@type": "Offer", url: "https://shop.example/products/same-og-coat?variant=blue", price: "65.00", priceCurrency: "USD" },
            })}</script>
<h1 id="same-og-title">Same OG Coat</h1>`,
          }),
        );
        await page.goto(samePathOgWithCanonicalAliasURL);
        const sameOgSaved = await saveProduct("#same-og-title", "$65.00 · North Loom");
        assert.equal(sameOgSaved.url, "https://shop.example/products/same-og-coat?variant=blue");
        assert.equal(sameOgSaved.product?.price, "$65.00");

        // Price ranges reject mismatched-currency maxPrice, preserve currency from compatible maxPrice spec, and recognize US$.
        const euroRangeForeignMaxURL = "https://shop.example/products/euro-foreign-max";
        await allSites.context.route(euroRangeForeignMaxURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Euro Foreign Max Coat</title>
<meta property="og:type" content="product">
<meta property="product:price:currency" content="EUR">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Euro Foreign Max Coat",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "€100",
                priceSpecification: [
                  { "@type": "UnitPriceSpecification", price: "30", priceCurrency: "EUR" },
                  { "@type": "PriceSpecification", maxPrice: "120", priceCurrency: "USD" },
                ],
              },
            })}</script>
<h1 id="euro-foreign-max-title">Euro Foreign Max Coat</h1>`,
          }),
        );
        await page.goto(euroRangeForeignMaxURL);
        const euroForeignMaxSaved = await saveProduct("#euro-foreign-max-title", "€100 · North Loom");
        assert.equal(euroForeignMaxSaved.product?.price, "€100");

        const maxSpecOnlyCurrencyURL = "https://shop.example/products/max-spec-only-currency";
        await allSites.context.route(maxSpecOnlyCurrencyURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Max Spec Currency Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Max Spec Currency Coat",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "100",
                priceSpecification: [{ "@type": "PriceSpecification", maxPrice: "120", priceCurrency: "USD" }],
              },
            })}</script>
<h1 id="max-spec-currency-title">Max Spec Currency Coat</h1>`,
          }),
        );
        await page.goto(maxSpecOnlyCurrencyURL);
        const maxSpecCurrencySaved = await saveProduct("#max-spec-currency-title", "$100–$120 · North Loom");
        assert.equal(maxSpecCurrencySaved.product?.price, "$100–$120");
        assert.equal(maxSpecCurrencySaved.product?.currency, "USD");

        const usDollarSymbolURL = "https://shop.example/products/us-dollar-symbol";
        await allSites.context.route(usDollarSymbolURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>US Dollar Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "US Dollar Coat",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "US$100",
                priceSpecification: [{ "@type": "UnitPriceSpecification", price: "100", priceCurrency: "USD" }],
              },
            })}</script>
<h1 id="us-dollar-title">US Dollar Coat</h1>`,
          }),
        );
        await page.goto(usDollarSymbolURL);
        const usDollarSaved = await saveProduct("#us-dollar-title", "$100 · North Loom");
        assert.equal(usDollarSaved.product?.price, "$100");
        assert.equal(usDollarSaved.product?.currency, "USD");

        // ProductGroup variant identified only by offer URL retains the group's canonical alias destination and offer price.
        const groupOfferOnlyAliasURL = "https://shop.example/p/group-offer-alias?variant=blue";
        await allSites.context.route(groupOfferOnlyAliasURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Group Offer Alias Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Group Offer Alias Coat",
              brand: "North Loom",
              url: "https://shop.example/products/group-alias-coat",
              hasVariant: [
                {
                  "@type": "Product",
                  sku: "COAT-BLUE",
                  offers: { "@type": "Offer", url: "https://shop.example/products/group-alias-coat?variant=blue", price: "45.00", priceCurrency: "USD" },
                },
              ],
            })}</script>
<h1 id="group-offer-alias-title">Group Offer Alias Coat</h1>`,
          }),
        );
        await page.goto(groupOfferOnlyAliasURL);
        const groupOfferAliasSaved = await saveProduct("#group-offer-alias-title", "$45.00 · North Loom");
        assert.equal(groupOfferAliasSaved.url, "https://shop.example/products/group-alias-coat?variant=blue");
        assert.equal(groupOfferAliasSaved.product?.sku, "COAT-BLUE");
        assert.equal(groupOfferAliasSaved.product?.price, "$45.00");

        // Deep (>520 nested wrappers) articles/bookmarks succeed, and wide 12,000-child slots stay lazy without assignedNodes().
        const deepAndLazySlotURL = "https://shop.example/journal/deep-and-lazy-slot";
        const deepLead = Array.from({ length: 42 }, (_, index) => `deepword${index}`).join(" ");
        const wideSlotLead = Array.from({ length: 42 }, (_, index) => `wideslot${index}`).join(" ");
        await allSites.context.route(deepAndLazySlotURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Deep and Lazy Slot</title>
<article id="deep-bookmark-card">
  <a id="deep-bookmark-link" rel="bookmark" href="https://shop.example/articles/deep-bookmark" style="display: contents"></a>
  <p id="deep-bookmark-summary">Deep card summary</p>
</article>
<article id="deep-prose-article">
  <h1>Deep Wrapper Story</h1>
  <p id="deep-prose-trigger">Short trigger.</p>
  <p id="deep-prose-p"></p>
</article>
<div id="wide-slot-card-host"><span slot="title">Wide Slot Bookmark</span></div>
<div id="wide-slot-article-host"><span id="wide-slot-first-prose">Leading slotted prose ${wideSlotLead}</span></div>
<script>
  const wrapDeep = (leaf) => {
    let outer = leaf;
    for (let i = 0; i < 520; i += 1) {
      const span = document.createElement("span");
      span.appendChild(outer);
      outer = span;
    }
    return outer;
  };
  document.getElementById("deep-bookmark-link").appendChild(wrapDeep(document.createTextNode("Deep Bookmark")));
  document.getElementById("deep-prose-p").appendChild(wrapDeep(document.createTextNode("${deepLead}")));

  const cardHost = document.getElementById("wide-slot-card-host");
  const cardFrag = document.createDocumentFragment();
  for (let i = 0; i < 12000; i += 1) {
    const s = document.createElement("span");
    s.slot = "title";
    s.hidden = true;
    cardFrag.appendChild(s);
  }
  cardHost.appendChild(cardFrag);
  const cardShadow = cardHost.attachShadow({ mode: "open" });
  cardShadow.innerHTML = '<article><a rel="bookmark" href="https://shop.example/articles/wide-slot-bookmark" style="display: contents"><slot name="title"></slot></a><p id="wide-slot-card-summary">Wide slot card summary</p></article>';

  const artHost = document.getElementById("wide-slot-article-host");
  const artFrag = document.createDocumentFragment();
  for (let i = 0; i < 12000; i += 1) {
    const s = document.createElement("span");
    s.textContent = "x";
    artFrag.appendChild(s);
  }
  artHost.appendChild(artFrag);
  const artShadow = artHost.attachShadow({ mode: "open" });
  artShadow.innerHTML = '<article><h1>Wide Slot Story</h1><p id="wide-slot-p"><slot></slot></p></article>';
</script>`,
          }),
        );
        await page.goto(deepAndLazySlotURL);
        await page.locator("#deep-bookmark-summary").scrollIntoViewIfNeeded();
        await rightClick(page, "#deep-bookmark-summary");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Deep bookmark bar to close");
        const deepBookmarkSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(deepBookmarkSaved.url, "https://shop.example/articles/deep-bookmark");
        assert.equal(deepBookmarkSaved.title, "Deep Bookmark");

        await page.locator("#deep-prose-trigger").scrollIntoViewIfNeeded();
        await rightClick(page, "#deep-prose-trigger");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Deep prose bar to close");
        const deepProseSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.match(deepProseSaved.text, /deepword41/);

        await page.locator("#wide-slot-card-summary").scrollIntoViewIfNeeded();
        await rightClick(page, "#wide-slot-card-summary");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save link with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Wide slot bookmark bar to close");
        const wideSlotBookmarkSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(wideSlotBookmarkSaved.url, "https://shop.example/articles/wide-slot-bookmark");
        assert.equal(wideSlotBookmarkSaved.title, "Wide Slot Bookmark");

        await page.locator("#wide-slot-p").scrollIntoViewIfNeeded();
        await rightClick(page, "#wide-slot-p");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Wide slot article bar to close");
        const wideSlotProseSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.match(wideSlotProseSaved.text, /Leading slotted prose/);

        // Shared mainEntityOfPage across hasVariant siblings does not mask per-variant offer URLs; exact browser hash SKU beats hashless alias SKU.
        const sharedMainEntityHasVariantURL = "https://shop.example/products/shared-mep?variant=blue";
        await allSites.context.route(sharedMainEntityHasVariantURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Shared MEP Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Shared MEP Coat",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Red Variant Coat", sku: "RED", mainEntityOfPage: sharedMainEntityHasVariantURL, offers: { "@type": "Offer", url: "https://shop.example/products/shared-mep?variant=red", price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", name: "Blue Variant Coat", sku: "BLUE", mainEntityOfPage: sharedMainEntityHasVariantURL, offers: { "@type": "Offer", url: sharedMainEntityHasVariantURL, price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="shared-mep-title">Shared MEP Coat</h1>`,
          }),
        );
        await page.goto(sharedMainEntityHasVariantURL);
        const sharedMepSaved = await saveProduct("#shared-mep-title", "$45.00 · North Loom");
        assert.equal(sharedMepSaved.product?.sku, "BLUE");
        assert.equal(sharedMepSaved.product?.price, "$45.00");

        const hashBrowserVsAliasRequestURL = "https://shop.example/p/group-hash-123?variant=blue";
        const hashBrowserVsAliasURL = `${hashBrowserVsAliasRequestURL}#/blue`;
        await allSites.context.route(hashBrowserVsAliasRequestURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Hash Browser Group Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Hash Browser Group Coat",
              brand: "North Loom",
              url: "https://shop.example/products/group-hash-coat",
              hasVariant: [
                { "@type": "Product", sku: "ALIAS", url: "https://shop.example/products/group-hash-coat?variant=blue", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", sku: "BROWSER", url: hashBrowserVsAliasURL, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="hash-browser-group-title">Hash Browser Group Coat</h1>`,
          }),
        );
        await page.goto(hashBrowserVsAliasURL);
        const hashBrowserGroupSaved = await saveProduct("#hash-browser-group-title", "$45.00 · North Loom");
        assert.equal(hashBrowserGroupSaved.url, hashBrowserVsAliasURL);
        assert.equal(hashBrowserGroupSaved.product?.sku, "BROWSER");
        assert.equal(hashBrowserGroupSaved.product?.price, "$45.00");

        // Reordered distinct-case listing keys retain offer; same-path mainEntityOfPage does not mask canonical link; WebPage.mainEntity and specificity ranking work in multi-product JSON-LD.
        const distinctCaseIdOrderURL = "https://shop.example/item-distinct-case?id=A&ID=B";
        await allSites.context.route(distinctCaseIdOrderURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Distinct Case IDs</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Distinct Case Coat",
              brand: "North Loom",
              offers: { "@type": "Offer", url: "https://shop.example/item-distinct-case?ID=B&id=A", price: "45.00", priceCurrency: "USD" },
            })}</script>
<h1 id="distinct-case-title">Distinct Case Coat</h1>`,
          }),
        );
        await page.goto(distinctCaseIdOrderURL);
        const distinctCaseSaved = await saveProduct("#distinct-case-title", "$45.00 · North Loom");
        assert.equal(distinctCaseSaved.url, distinctCaseIdOrderURL);
        assert.equal(distinctCaseSaved.product?.price, "$45.00");

        const samePathMepCanonicalOfferURL = "https://shop.example/p/mep-canon-123";
        await allSites.context.route(samePathMepCanonicalOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>MEP Canonical Coat</title>
<link rel="canonical" href="https://shop.example/products/mep-canon-coat">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "MEP Canonical Coat",
              brand: "North Loom",
              mainEntityOfPage: samePathMepCanonicalOfferURL,
              offers: { "@type": "Offer", url: "https://shop.example/products/mep-canon-coat", price: "45.00", priceCurrency: "USD" },
            })}</script>
<h1 id="mep-canon-title">MEP Canonical Coat</h1>`,
          }),
        );
        await page.goto(samePathMepCanonicalOfferURL);
        const mepCanonSaved = await saveProduct("#mep-canon-title", "$45.00 · North Loom");
        assert.equal(mepCanonSaved.url, "https://shop.example/products/mep-canon-coat");
        assert.equal(mepCanonSaved.product?.price, "$45.00");

        const webPageMainEntityNoURL = "https://shop.example/products/wp-main-entity";
        await allSites.context.route(webPageMainEntityNoURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>WebPage MainEntity Coat</title>
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "WebPage", mainEntity: { "@type": "Product", name: "Primary Coat", brand: "North Loom", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } } },
              { "@context": "https://schema.org", "@type": "Product", name: "Related Hat", brand: "North Loom", url: "https://shop.example/products/related-hat", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
            ])}</script>
<h1 id="wp-main-entity-title">Primary Coat</h1>`,
          }),
        );
        await page.goto(webPageMainEntityNoURL);
        const wpMainEntitySaved = await saveProduct("#wp-main-entity-title", "$45.00 · North Loom");
        assert.equal(wpMainEntitySaved.title, "Primary Coat — $45.00");
        assert.equal(wpMainEntitySaved.product?.price, "$45.00");

        const samePathGenericVsVariantProductURL = "https://shop.example/products/spec-product?variant=blue";
        await allSites.context.route(samePathGenericVsVariantProductURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Specificity Product Coat</title>
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "Product", name: "Generic Coat", brand: "North Loom", url: "https://shop.example/products/spec-product", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              { "@context": "https://schema.org", "@type": "Product", name: "Blue West Coat", brand: "North Loom", url: "https://shop.example/products/spec-product?variant=blue&store=west", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
            ])}</script>
<h1 id="spec-product-title">Blue West Coat</h1>`,
          }),
        );
        await page.goto(samePathGenericVsVariantProductURL);
        const specProductSaved = await saveProduct("#spec-product-title", "$45.00 · North Loom");
        assert.equal(specProductSaved.title, "Blue West Coat — $45.00");
        assert.equal(specProductSaved.product?.price, "$45.00");

        // Corroborated price range preserves currency, bare $ supports NZD, and NUL bytes in query keys/values never collide.
        const corroboratedRangeCurrencyURL = "https://shop.example/products/corroborated-range";
        await allSites.context.route(corroboratedRangeCurrencyURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Corroborated Range Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Corroborated Range Coat",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "100",
                highPrice: "120",
                priceSpecification: [{ "@type": "PriceSpecification", maxPrice: "120", priceCurrency: "USD" }],
              },
            })}</script>
<h1 id="corroborated-range-title">Corroborated Range Coat</h1>`,
          }),
        );
        await page.goto(corroboratedRangeCurrencyURL);
        const corroboratedRangeSaved = await saveProduct("#corroborated-range-title", "$100–$120 · North Loom");
        assert.equal(corroboratedRangeSaved.product?.price, "$100–$120");
        assert.equal(corroboratedRangeSaved.product?.currency, "USD");

        const nzdBareDollarURL = "https://shop.example/products/nzd-dollar";
        await allSites.context.route(nzdBareDollarURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>NZD Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "NZD Coat",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "$100",
                priceSpecification: [{ "@type": "UnitPriceSpecification", price: "100", priceCurrency: "NZD" }],
              },
            })}</script>
<h1 id="nzd-title">NZD Coat</h1>`,
          }),
        );
        await page.goto(nzdBareDollarURL);
        const nzdSaved = await saveProduct("#nzd-title", "100 NZD · North Loom");
        assert.equal(nzdSaved.product?.price, "100 NZD");
        assert.equal(nzdSaved.product?.currency, "NZD");

        const nulQueryPairCollisionURL = "https://shop.example/item-nul?tag=a%00b";
        await allSites.context.route(nulQueryPairCollisionURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>NUL Pair Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "NUL Pair Coat",
              brand: "North Loom",
              url: "https://shop.example/item-nul?tag%00a=b",
            })}</script>
<h1 id="nul-pair-title">NUL Pair Coat</h1>`,
          }),
        );
        await page.goto(nulQueryPairCollisionURL);
        const nulPairSaved = await saveProduct("#nul-pair-title", "North Loom");
        assert.equal(nulPairSaved.url, "https://shop.example/item-nul");

        // Regression guards: WebPage.mainEntity vs Tier 1 sibling, ordered case-folded listing IDs, canonical-alias conflict, generic offer + distinct MEP, throwing availability isolation, @id joining, URL-less offer canonical link, NZ$, and strict dollar currencies.
        const mainEntityTier2URL = "https://shop.example/products/main-entity-vs-sibling?variant=blue";
        await allSites.context.route(mainEntityTier2URL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Main Entity vs Sibling</title>
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "WebPage", mainEntity: { "@type": "Product", name: "Coat", brand: "North Loom", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } } },
              { "@context": "https://schema.org", "@type": "Product", name: "Hat", brand: "North Loom", url: "https://shop.example/products/main-entity-vs-sibling", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
            ])}</script>
<h1 id="main-entity-tier2-title">Coat</h1>`,
          }),
        );
        await page.goto(mainEntityTier2URL);
        const mainEntityTier2Saved = await saveProduct("#main-entity-tier2-title", "$45.00 · North Loom");
        assert.equal(mainEntityTier2Saved.url, mainEntityTier2URL);
        assert.equal(mainEntityTier2Saved.title, "Coat — $45.00");
        assert.equal(mainEntityTier2Saved.product?.price, "$45.00");
        assert.equal(mainEntityTier2Saved.product?.currency, "USD");

        const reorderedUpperLowerIDURL = "https://shop.example/item-ordered-case-id?id=A&id=B";
        await allSites.context.route(reorderedUpperLowerIDURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Ordered Case ID Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Ordered Case ID Coat",
              brand: "North Loom",
              offers: { "@type": "Offer", url: "https://shop.example/item-ordered-case-id?ID=B&ID=A", price: "85.00", priceCurrency: "USD" },
            })}</script>
<h1 id="ordered-case-id-title">Ordered Case ID Coat</h1>`,
          }),
        );
        await page.goto(reorderedUpperLowerIDURL);
        const reorderedUpperLowerSaved = await saveProduct("#ordered-case-id-title", "North Loom");
        assert.equal(reorderedUpperLowerSaved.url, reorderedUpperLowerIDURL);
        assert.equal(reorderedUpperLowerSaved.product?.price, undefined);

        const sameOrderUpperCaseIDURL = "https://shop.example/item-case-insensitive-match?id=A&id=B";
        await allSites.context.route(sameOrderUpperCaseIDURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Case Variant Match Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Case Variant Match Coat",
              brand: "North Loom",
              offers: { "@type": "Offer", url: "https://shop.example/item-case-insensitive-match?ID=A&ID=B", price: "45.00", priceCurrency: "USD" },
            })}</script>
<h1 id="case-variant-match-title">Case Variant Match Coat</h1>`,
          }),
        );
        await page.goto(sameOrderUpperCaseIDURL);
        const sameOrderUpperCaseSaved = await saveProduct("#case-variant-match-title", "$45.00 · North Loom");
        assert.equal(sameOrderUpperCaseSaved.url, sameOrderUpperCaseIDURL);
        assert.equal(sameOrderUpperCaseSaved.product?.price, "$45.00");
        assert.equal(sameOrderUpperCaseSaved.product?.currency, "USD");

        const canonicalAliasConflictURL = "https://shop.example/p/alias-currency-conflict?currency=EUR";
        await allSites.context.route(canonicalAliasConflictURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Conflict Document Title</title>
<link rel="canonical" href="https://shop.example/products/alias-currency-coat">
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "Product", name: "Alias USD Coat", brand: "North Loom", url: "https://shop.example/products/alias-currency-coat?currency=USD", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              { "@context": "https://schema.org", "@type": "Product", name: "Blue Coat", brand: "North Loom", url: canonicalAliasConflictURL, offers: { "@type": "Offer", price: "45.00", priceCurrency: "EUR" } },
            ])}</script>
<h1 id="alias-currency-conflict-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(canonicalAliasConflictURL);
        const canonicalAliasConflictSaved = await saveProduct("#alias-currency-conflict-title", "€45.00 · North Loom");
        assert.equal(canonicalAliasConflictSaved.url, canonicalAliasConflictURL);
        assert.equal(canonicalAliasConflictSaved.title, "Blue Coat — €45.00");
        assert.equal(canonicalAliasConflictSaved.product?.price, "€45.00");
        assert.equal(canonicalAliasConflictSaved.product?.currency, "EUR");

        const sharedOfferGenericVariantURL = "https://shop.example/products/generic-offer-variants?variant=blue";
        await allSites.context.route(sharedOfferGenericVariantURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Generic Offer Variant Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", mainEntityOfPage: "https://shop.example/products/generic-offer-variants?variant=red", offers: { "@type": "Offer", url: "https://shop.example/products/generic-offer-variants", price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", mainEntityOfPage: sharedOfferGenericVariantURL, offers: { "@type": "Offer", url: "https://shop.example/products/generic-offer-variants", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="generic-offer-variant-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(sharedOfferGenericVariantURL);
        const sharedOfferVariantSaved = await saveProduct("#generic-offer-variant-title", "$45.00 · North Loom");
        assert.equal(sharedOfferVariantSaved.url, sharedOfferGenericVariantURL);
        assert.equal(sharedOfferVariantSaved.title, "Blue Coat — $45.00");
        assert.equal(sharedOfferVariantSaved.product?.sku, "BLUE");
        assert.equal(sharedOfferVariantSaved.product?.price, "$45.00");
        assert.equal(sharedOfferVariantSaved.product?.currency, "USD");

        const unusableOfferIsolationURL = "https://shop.example/products/unusable-offer-isolation";
        await allSites.context.route(unusableOfferIsolationURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Unusable Offer Isolation</title>
<script type="application/ld+json">{"@context":"https://schema.org","@type":"Product","offers":{"@type":"Offer","availability":{"toString":null,"valueOf":null},"price":{"toString":null,"valueOf":null}}}</script>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Recovered Coat",
              brand: "North Loom",
              offers: [
                { "@type": "Offer", availability: { toString: null, valueOf: null }, price: { toString: null, valueOf: null } },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              ],
            })}</script>
<h1 id="unusable-offer-title">Recovered Coat</h1>`,
          }),
        );
        await page.goto(unusableOfferIsolationURL);
        const unusableOfferSaved = await saveProduct("#unusable-offer-title", "$45.00 · North Loom");
        assert.equal(unusableOfferSaved.url, unusableOfferIsolationURL);
        assert.equal(unusableOfferSaved.title, "Recovered Coat — $45.00");
        assert.equal(unusableOfferSaved.product?.price, "$45.00");
        assert.equal(unusableOfferSaved.product?.currency, "USD");

        const equivSchemaIdJoinURL = "https://shop.example/p/id-join-123";
        await allSites.context.route(equivSchemaIdJoinURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Equivalent @id Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "WebPage", mainEntity: { "@id": "#coat" } },
                { "@type": "Product", "@id": `${equivSchemaIdJoinURL}#coat`, name: "Joined Coat", brand: "North Loom", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
                { "@type": "Product", name: "Related Hat", brand: "North Loom", url: "https://shop.example/products/id-join-hat", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="equiv-id-join-title">Joined Coat</h1>`,
          }),
        );
        await page.goto(equivSchemaIdJoinURL);
        const equivSchemaIdSaved = await saveProduct("#equiv-id-join-title", "$45.00 · North Loom");
        assert.equal(equivSchemaIdSaved.url, equivSchemaIdJoinURL);
        assert.equal(equivSchemaIdSaved.title, "Joined Coat — $45.00");
        assert.equal(equivSchemaIdSaved.product?.price, "$45.00");
        assert.equal(equivSchemaIdSaved.product?.currency, "USD");

        const samePathMepNoOfferURL = "https://shop.example/p/page-id-canonical";
        await allSites.context.route(samePathMepNoOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Page ID Canonical Coat</title>
<link rel="canonical" href="https://shop.example/products/page-id-canonical-coat">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Canonical Destination Coat",
              brand: "North Loom",
              mainEntityOfPage: samePathMepNoOfferURL,
              offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
            })}</script>
<h1 id="page-id-canon-title">Canonical Destination Coat</h1>`,
          }),
        );
        await page.goto(samePathMepNoOfferURL);
        const samePathMepNoOfferSaved = await saveProduct("#page-id-canon-title", "$45.00 · North Loom");
        assert.equal(samePathMepNoOfferSaved.url, "https://shop.example/products/page-id-canonical-coat");
        assert.equal(samePathMepNoOfferSaved.title, "Canonical Destination Coat — $45.00");
        assert.equal(samePathMepNoOfferSaved.product?.price, "$45.00");
        assert.equal(samePathMepNoOfferSaved.product?.currency, "USD");

        const nzdSymbolPrefixURL = "https://shop.example/products/nzd-prefix-price";
        await allSites.context.route(nzdSymbolPrefixURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>NZ Dollar Symbol Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "NZ Dollar Symbol Coat",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "NZ$100",
                priceSpecification: [{ "@type": "UnitPriceSpecification", price: "100", priceCurrency: "NZD" }],
              },
            })}</script>
<h1 id="nzd-prefix-title">NZ Dollar Symbol Coat</h1>`,
          }),
        );
        await page.goto(nzdSymbolPrefixURL);
        const nzdPrefixSaved = await saveProduct("#nzd-prefix-title", "100 NZD · North Loom");
        assert.equal(nzdPrefixSaved.product?.price, "100 NZD");
        assert.equal(nzdPrefixSaved.product?.currency, "NZD");

        const bhdDollarRejectURL = "https://shop.example/products/bhd-dollar-reject";
        await allSites.context.route(bhdDollarRejectURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>BHD Rejection Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "BHD Rejection Coat",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "$100",
                priceSpecification: [{ "@type": "UnitPriceSpecification", price: "100", priceCurrency: "BHD" }],
              },
            })}</script>
<h1 id="bhd-reject-title">BHD Rejection Coat</h1>`,
          }),
        );
        await page.goto(bhdDollarRejectURL);
        const bhdDollarRejectSaved = await saveProduct("#bhd-reject-title", "$100 · North Loom");
        assert.equal(bhdDollarRejectSaved.product?.price, "$100");
        assert.equal(bhdDollarRejectSaved.product?.currency, undefined);

        // Additional regression guards: active-page WebPage ownership, bare-URL mainEntity precedence, fragment @id preservation, top-level multi-identity ranking, hasVariant stale offer/canonical fallback, and object-valued offer.url.
        const otherWebPageMainEntityURL = "https://shop.example/products/coat-vs-other-wp?variant=blue";
        await allSites.context.route(otherWebPageMainEntityURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Other WebPage Coat</title>
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "Product", name: "Blue Coat", brand: "North Loom", url: "https://shop.example/products/coat-vs-other-wp", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              { "@context": "https://schema.org", "@type": "WebPage", url: "https://shop.example/products/other-wp-hat", mainEntity: { "@type": "Product", name: "Related Hat", brand: "North Loom", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } } },
            ])}</script>
<h1 id="other-wp-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(otherWebPageMainEntityURL);
        const otherWebPageSaved = await saveProduct("#other-wp-title", "$45.00 · North Loom");
        assert.equal(otherWebPageSaved.url, otherWebPageMainEntityURL);
        assert.equal(otherWebPageSaved.title, "Blue Coat — $45.00");
        assert.equal(otherWebPageSaved.product?.price, "$45.00");
        assert.equal(otherWebPageSaved.product?.currency, "USD");

        const bareMainEntityURL = "https://shop.example/products/bare-main-entity-coat";
        await allSites.context.route(bareMainEntityURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Bare MainEntity Coat</title>
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "WebPage", mainEntity: { "@type": "Product", name: "Bare Main Coat", brand: "North Loom", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } } },
              { "@context": "https://schema.org", "@type": "Product", name: "Bare Sibling Hat", brand: "North Loom", url: bareMainEntityURL, offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
            ])}</script>
<h1 id="bare-me-title">Bare Main Coat</h1>`,
          }),
        );
        await page.goto(bareMainEntityURL);
        const bareMainEntitySaved = await saveProduct("#bare-me-title", "$45.00 · North Loom");
        assert.equal(bareMainEntitySaved.url, bareMainEntityURL);
        assert.equal(bareMainEntitySaved.title, "Bare Main Coat — $45.00");
        assert.equal(bareMainEntitySaved.product?.price, "$45.00");
        assert.equal(bareMainEntitySaved.product?.currency, "USD");

        const shopifyFragmentIdURL = "https://shop.example/collections/winter/products/frag-id-coat";
        await allSites.context.route(shopifyFragmentIdURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Shopify Fragment Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "WebPage", mainEntity: { "@id": "#coat" } },
                { "@type": "Product", "@id": "#hat", name: "Collection Hat", brand: "North Loom", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", "@id": "#coat", name: "Collection Coat", brand: "North Loom", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="shopify-frag-title">Collection Coat</h1>`,
          }),
        );
        await page.goto(shopifyFragmentIdURL);
        const shopifyFragmentSaved = await saveProduct("#shopify-frag-title", "$45.00 · North Loom");
        assert.equal(shopifyFragmentSaved.url, "https://shop.example/products/frag-id-coat");
        assert.equal(shopifyFragmentSaved.title, "Collection Coat — $45.00");
        assert.equal(shopifyFragmentSaved.product?.price, "$45.00");
        assert.equal(shopifyFragmentSaved.product?.currency, "USD");

        const topLevelGenericOfferMepURL = "https://shop.example/products/top-mep-coat?variant=blue";
        await allSites.context.route(topLevelGenericOfferMepURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Top Level MEP Coat</title>
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "Product", name: "Top Hat", brand: "North Loom", offers: { "@type": "Offer", url: "https://shop.example/products/top-mep-coat", price: "85.00", priceCurrency: "USD" } },
              { "@context": "https://schema.org", "@type": "Product", name: "Top Blue Coat", brand: "North Loom", sku: "BLUE", mainEntityOfPage: topLevelGenericOfferMepURL, offers: { "@type": "Offer", url: "https://shop.example/products/top-mep-coat", price: "45.00", priceCurrency: "USD" } },
            ])}</script>
<h1 id="top-mep-title">Top Blue Coat</h1>`,
          }),
        );
        await page.goto(topLevelGenericOfferMepURL);
        const topLevelMepSaved = await saveProduct("#top-mep-title", "$45.00 · North Loom");
        assert.equal(topLevelMepSaved.url, topLevelGenericOfferMepURL);
        assert.equal(topLevelMepSaved.title, "Top Blue Coat — $45.00");
        assert.equal(topLevelMepSaved.product?.sku, "BLUE");
        assert.equal(topLevelMepSaved.product?.price, "$45.00");
        assert.equal(topLevelMepSaved.product?.currency, "USD");

        const variantStaleOfferURL = "https://shop.example/products/variant-stale-offer?variant=blue";
        await allSites.context.route(variantStaleOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Variant Stale Offer Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Group Coat",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: variantStaleOfferURL, offers: { "@type": "Offer", url: "https://shop.example/products/variant-stale-offer?variant=red", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="variant-stale-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(variantStaleOfferURL);
        const variantStaleSaved = await saveProduct("#variant-stale-title", "North Loom");
        assert.equal(variantStaleSaved.url, variantStaleOfferURL);
        assert.equal(variantStaleSaved.title, "Blue Coat");
        assert.equal(variantStaleSaved.product?.sku, "BLUE");
        assert.equal(variantStaleSaved.product?.price, undefined);

        const canonicalVariantOnlyGroupURL = "https://shop.example/p/canon-var-only";
        await allSites.context.route(canonicalVariantOnlyGroupURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Canonical Group Coat</title>
<link rel="canonical" href="https://shop.example/products/canon-var-only?variant=blue">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Canonical Group Coat",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/canon-var-only?variant=red", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="canon-var-group-title">Canonical Group Coat</h1>`,
          }),
        );
        await page.goto(canonicalVariantOnlyGroupURL);
        const canonicalVariantOnlySaved = await saveProduct("#canon-var-group-title", "North Loom");
        assert.equal(canonicalVariantOnlySaved.url, "https://shop.example/products/canon-var-only?variant=blue");
        assert.equal(canonicalVariantOnlySaved.title, "Canonical Group Coat");
        assert.equal(canonicalVariantOnlySaved.product?.sku, undefined);
        assert.equal(canonicalVariantOnlySaved.product?.price, undefined);

        const objectOfferUrlURL = "https://shop.example/products/obj-offer-url?variant=blue";
        await allSites.context.route(objectOfferUrlURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Object Offer Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Object Offer Coat",
              brand: "North Loom",
              offers: [
                { "@type": "Offer", url: { "@id": "https://shop.example/products/obj-offer-url?variant=red" }, price: "85.00", priceCurrency: "USD" },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              ],
            })}</script>
<h1 id="obj-offer-title">Object Offer Coat</h1>`,
          }),
        );
        await page.goto(objectOfferUrlURL);
        const objectOfferUrlSaved = await saveProduct("#obj-offer-title", "$45.00 · North Loom");
        assert.equal(objectOfferUrlSaved.url, objectOfferUrlURL);
        assert.equal(objectOfferUrlSaved.title, "Object Offer Coat — $45.00");
        assert.equal(objectOfferUrlSaved.product?.price, "$45.00");
        assert.equal(objectOfferUrlSaved.product?.currency, "USD");

        // Final regression guards: direct URL vs sibling pageIdentity, sole foreign WebPage vs OG, generic ProductGroup URL vs canonical variant, relative @id vs canonical base, non-HTTP offer URL rejection, and MEP-identified variant with stale offer.
        const directVsSiblingMepURL = "https://shop.example/products/direct-vs-mep?variant=blue";
        await allSites.context.route(directVsSiblingMepURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Direct URL Coat</title>
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "Product", name: "Related Hat", brand: "North Loom", url: "https://shop.example/products/hat-only", mainEntityOfPage: directVsSiblingMepURL, offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              { "@context": "https://schema.org", "@type": "Product", name: "Direct Coat", brand: "North Loom", url: directVsSiblingMepURL, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
            ])}</script>
<h1 id="direct-vs-mep-title">Direct Coat</h1>`,
          }),
        );
        await page.goto(directVsSiblingMepURL);
        const directVsSiblingMepSaved = await saveProduct("#direct-vs-mep-title", "$45.00 · North Loom");
        assert.equal(directVsSiblingMepSaved.url, directVsSiblingMepURL);
        assert.equal(directVsSiblingMepSaved.title, "Direct Coat — $45.00");
        assert.equal(directVsSiblingMepSaved.product?.price, "$45.00");
        assert.equal(directVsSiblingMepSaved.product?.currency, "USD");

        const foreignSoleWpURL = "https://shop.example/products/foreign-sole-wp?variant=blue";
        await allSites.context.route(foreignSoleWpURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "WebPage",
              url: "https://shop.example/products/foreign-sole-hat",
              mainEntity: { "@type": "Product", name: "Foreign Hat", brand: "North Loom", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
            })}</script>
<h1 id="foreign-sole-wp-title">OG Coat</h1>`,
          }),
        );
        await page.goto(foreignSoleWpURL);
        const foreignSoleWpSaved = await saveProduct("#foreign-sole-wp-title", "$45.00 · North Loom");
        assert.equal(foreignSoleWpSaved.url, foreignSoleWpURL);
        assert.equal(foreignSoleWpSaved.title, "OG Coat — $45.00");
        assert.equal(foreignSoleWpSaved.product?.price, "$45.00");
        assert.equal(foreignSoleWpSaved.product?.currency, "USD");

        const genericGroupCanonVarURL = "https://shop.example/p/group-generic-canon";
        await allSites.context.route(genericGroupCanonVarURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Group Generic Canon Coat</title>
<link rel="canonical" href="https://shop.example/products/group-generic-canon?variant=blue">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Group Generic Canon Coat",
              brand: "North Loom",
              url: "https://shop.example/products/group-generic-canon",
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/group-generic-canon?variant=red", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: "https://shop.example/products/group-generic-canon?variant=blue", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="group-generic-canon-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(genericGroupCanonVarURL);
        const genericGroupCanonSaved = await saveProduct("#group-generic-canon-title", "$45.00 · North Loom");
        assert.equal(genericGroupCanonSaved.url, "https://shop.example/products/group-generic-canon?variant=blue");
        assert.equal(genericGroupCanonSaved.title, "Blue Coat — $45.00");
        assert.equal(genericGroupCanonSaved.product?.sku, "BLUE");
        assert.equal(genericGroupCanonSaved.product?.price, "$45.00");
        assert.equal(genericGroupCanonSaved.product?.currency, "USD");

        const relIdCanonAliasURL = "https://shop.example/p/rel-id-coat";
        await allSites.context.route(relIdCanonAliasURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Relative ID Coat</title>
<link rel="canonical" href="https://shop.example/products/rel-id-coat">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "WebPage", mainEntity: { "@id": "#coat" } },
                { "@type": "Product", "@id": "https://shop.example/products/rel-id-coat#coat", name: "Canonical Hash Hat", brand: "North Loom", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", "@id": "#coat", name: "Relative ID Coat", brand: "North Loom", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="rel-id-coat-title">Relative ID Coat</h1>`,
          }),
        );
        await page.goto(relIdCanonAliasURL);
        const relIdCanonSaved = await saveProduct("#rel-id-coat-title", "$45.00 · North Loom");
        assert.equal(relIdCanonSaved.url, "https://shop.example/products/rel-id-coat");
        assert.equal(relIdCanonSaved.title, "Relative ID Coat — $45.00");
        assert.equal(relIdCanonSaved.product?.price, "$45.00");
        assert.equal(relIdCanonSaved.product?.currency, "USD");

        const ftpOfferUrlURL = "https://shop.example/products/ftp-offer-url?variant=blue";
        await allSites.context.route(ftpOfferUrlURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>FTP Offer Rejection Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "FTP Offer Coat",
              brand: "North Loom",
              offers: [
                { "@type": "Offer", url: "ftp://shop.example/red", price: "85.00", priceCurrency: "USD" },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              ],
            })}</script>
<h1 id="ftp-offer-title">FTP Offer Coat</h1>`,
          }),
        );
        await page.goto(ftpOfferUrlURL);
        const ftpOfferSaved = await saveProduct("#ftp-offer-title", "$45.00 · North Loom");
        assert.equal(ftpOfferSaved.url, ftpOfferUrlURL);
        assert.equal(ftpOfferSaved.title, "FTP Offer Coat — $45.00");
        assert.equal(ftpOfferSaved.product?.price, "$45.00");
        assert.equal(ftpOfferSaved.product?.currency, "USD");

        const mepVariantStaleOfferURL = "https://shop.example/products/mep-variant-stale?variant=blue";
        await allSites.context.route(mepVariantStaleOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>MEP Variant Stale Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", mainEntityOfPage: mepVariantStaleOfferURL, offers: { "@type": "Offer", url: "https://shop.example/products/mep-variant-stale?variant=red", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="mep-variant-stale-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(mepVariantStaleOfferURL);
        const mepVariantStaleSaved = await saveProduct("#mep-variant-stale-title", "North Loom");
        assert.equal(mepVariantStaleSaved.url, mepVariantStaleOfferURL);
        assert.equal(mepVariantStaleSaved.title, "Blue Coat");
        assert.equal(mepVariantStaleSaved.product?.sku, "BLUE");
        assert.equal(mepVariantStaleSaved.product?.price, undefined);

        // Regression guards for M1-M7: sourceRank before offer validity, own-URL override of foreign @id, ItemList WebPage isolation, baseURI-only @id resolution, ProductGroup.url retention, same-path canonical variant preservation, and sole foreign/CollectionPage isolation.
        const varRankVsOfferURL = "https://shop.example/products/var-rank-vs-offer?variant=blue";
        await allSites.context.route(varRankVsOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Variant SourceRank Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: varRankVsOfferURL, offers: { "@type": "Offer", url: "https://shop.example/products/var-rank-vs-offer?variant=red", price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", name: "Hat", sku: "HAT", mainEntityOfPage: varRankVsOfferURL, offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="var-rank-vs-offer-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(varRankVsOfferURL);
        const varRankVsOfferSaved = await saveProduct("#var-rank-vs-offer-title", "North Loom");
        assert.equal(varRankVsOfferSaved.url, varRankVsOfferURL);
        assert.equal(varRankVsOfferSaved.title, "Blue Coat");
        assert.equal(varRankVsOfferSaved.product?.sku, "BLUE");
        assert.equal(varRankVsOfferSaved.product?.price, undefined);

        const foreignIdOwnUrlURL = "https://shop.example/products/foreign-id-own-url?variant=blue";
        await allSites.context.route(foreignIdOwnUrlURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Foreign ID Own URL Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "WebPage", url: "https://shop.example/products/hat", mainEntity: { "@id": "#blue" } },
                { "@type": "Product", "@id": "#blue", url: foreignIdOwnUrlURL, name: "Blue Coat", brand: "North Loom", sku: "BLUE", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="foreign-id-own-url-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(foreignIdOwnUrlURL);
        const foreignIdOwnUrlSaved = await saveProduct("#foreign-id-own-url-title", "$45.00 · North Loom");
        assert.equal(foreignIdOwnUrlSaved.url, foreignIdOwnUrlURL);
        assert.equal(foreignIdOwnUrlSaved.title, "Blue Coat — $45.00");
        assert.equal(foreignIdOwnUrlSaved.product?.sku, "BLUE");
        assert.equal(foreignIdOwnUrlSaved.product?.price, "$45.00");
        assert.equal(foreignIdOwnUrlSaved.product?.currency, "USD");

        const itemListWpHatURL = "https://shop.example/products/itemlist-wp-hat";
        await allSites.context.route(itemListWpHatURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>ItemList WebPage Hat Coat</title>
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "Product", name: "Exact Coat", brand: "North Loom", sku: "COAT", url: itemListWpHatURL, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              { "@context": "https://schema.org", "@type": "Product", "@id": "#hat", name: "Hat", brand: "North Loom", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              { "@context": "https://schema.org", "@type": "ItemList", itemListElement: [{ "@type": "WebPage", mainEntity: { "@id": "#hat" } }] },
            ])}</script>
<h1 id="itemlist-wp-hat-title">Exact Coat</h1>`,
          }),
        );
        await page.goto(itemListWpHatURL);
        const itemListWpHatSaved = await saveProduct("#itemlist-wp-hat-title", "$45.00 · North Loom");
        assert.equal(itemListWpHatSaved.url, itemListWpHatURL);
        assert.equal(itemListWpHatSaved.title, "Exact Coat — $45.00");
        assert.equal(itemListWpHatSaved.product?.sku, "COAT");
        assert.equal(itemListWpHatSaved.product?.price, "$45.00");
        assert.equal(itemListWpHatSaved.product?.currency, "USD");

        const wpUrlRelIdURL = "https://shop.example/p/wp-url-rel-id";
        await allSites.context.route(wpUrlRelIdURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>WebPage URL Relative ID Coat</title>
<link rel="canonical" href="https://shop.example/products/wp-url-rel-id">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "WebPage", url: "/products/wp-url-rel-id", mainEntity: { "@id": "#coat" } },
                { "@type": "Product", "@id": "https://shop.example/products/wp-url-rel-id#coat", name: "Canonical Hash Hat", brand: "North Loom", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", "@id": "#coat", name: "Relative Coat", brand: "North Loom", sku: "COAT", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="wp-url-rel-id-title">Relative Coat</h1>`,
          }),
        );
        await page.goto(wpUrlRelIdURL);
        const wpUrlRelIdSaved = await saveProduct("#wp-url-rel-id-title", "$45.00 · North Loom");
        assert.equal(wpUrlRelIdSaved.url, "https://shop.example/products/wp-url-rel-id");
        assert.equal(wpUrlRelIdSaved.title, "Relative Coat — $45.00");
        assert.equal(wpUrlRelIdSaved.product?.sku, "COAT");
        assert.equal(wpUrlRelIdSaved.product?.price, "$45.00");
        assert.equal(wpUrlRelIdSaved.product?.currency, "USD");

        const groupUrlRankingURL = "https://shop.example/products/group-url-ranking";
        await allSites.context.route(groupUrlRankingURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Group URL Ranking Coat</title>
<script type="application/ld+json">${JSON.stringify([
              { "@context": "https://schema.org", "@type": "Product", name: "Hat", brand: "North Loom", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              { "@context": "https://schema.org", "@type": "ProductGroup", name: "Coat Group", brand: "North Loom", url: "/products/group-url-ranking", hasVariant: [{ "@type": "Product", name: "Blue Coat", sku: "BLUE", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } }] },
            ])}</script>
<h1 id="group-url-ranking-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(groupUrlRankingURL);
        const groupUrlRankingSaved = await saveProduct("#group-url-ranking-title", "$45.00 · North Loom");
        assert.equal(groupUrlRankingSaved.url, groupUrlRankingURL);
        assert.equal(groupUrlRankingSaved.title, "Blue Coat — $45.00");
        assert.equal(groupUrlRankingSaved.product?.sku, "BLUE");
        assert.equal(groupUrlRankingSaved.product?.price, "$45.00");
        assert.equal(groupUrlRankingSaved.product?.currency, "USD");

        const samePathCanonVarURL = "https://shop.example/products/same-path-canon-var";
        await allSites.context.route(samePathCanonVarURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Same Path Canon Variant Coat</title>
<link rel="canonical" href="https://shop.example/products/same-path-canon-var?variant=blue">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/same-path-canon-var?variant=red", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: "https://shop.example/products/same-path-canon-var?variant=blue", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="same-path-canon-var-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(samePathCanonVarURL);
        const samePathCanonVarSaved = await saveProduct("#same-path-canon-var-title", "$45.00 · North Loom");
        assert.equal(samePathCanonVarSaved.url, "https://shop.example/products/same-path-canon-var?variant=blue");
        assert.equal(samePathCanonVarSaved.title, "Blue Coat — $45.00");
        assert.equal(samePathCanonVarSaved.product?.sku, "BLUE");
        assert.equal(samePathCanonVarSaved.product?.price, "$45.00");
        assert.equal(samePathCanonVarSaved.product?.currency, "USD");

        const samePathCanonSingleVarURL = "https://shop.example/products/same-path-canon-single";
        await allSites.context.route(samePathCanonSingleVarURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Same Path Canon Single Coat</title>
<link rel="canonical" href="https://shop.example/products/same-path-canon-single?variant=blue">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: samePathCanonSingleVarURL,
              hasVariant: [
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: "https://shop.example/products/same-path-canon-single?variant=blue", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="same-path-canon-single-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(samePathCanonSingleVarURL);
        const samePathCanonSingleSaved = await saveProduct("#same-path-canon-single-title", "$45.00 · North Loom");
        assert.equal(samePathCanonSingleSaved.url, "https://shop.example/products/same-path-canon-single?variant=blue");
        assert.equal(samePathCanonSingleSaved.title, "Blue Coat — $45.00");
        assert.equal(samePathCanonSingleSaved.product?.sku, "BLUE");
        assert.equal(samePathCanonSingleSaved.product?.price, "$45.00");
        assert.equal(samePathCanonSingleSaved.product?.currency, "USD");

        const soleCrossOriginMepURL = "https://shop.example/products/sole-cross-mep?variant=blue";
        await allSites.context.route(soleCrossOriginMepURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${soleCrossOriginMepURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Hat",
              brand: "North Loom",
              sku: "HAT",
              mainEntityOfPage: "https://other.example/products/hat",
              offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
            })}</script>
<h1 id="sole-cross-mep-title">OG Coat</h1>`,
          }),
        );
        await page.goto(soleCrossOriginMepURL);
        const soleCrossOriginMepSaved = await saveProduct("#sole-cross-mep-title", "$45.00 · North Loom");
        assert.equal(soleCrossOriginMepSaved.url, soleCrossOriginMepURL);
        assert.equal(soleCrossOriginMepSaved.title, "OG Coat — $45.00");
        assert.equal(soleCrossOriginMepSaved.product?.sku, undefined);
        assert.equal(soleCrossOriginMepSaved.product?.price, "$45.00");
        assert.equal(soleCrossOriginMepSaved.product?.currency, "USD");

        const soleSameOriginDiffMepURL = "https://shop.example/products/sole-diff-mep?variant=blue";
        await allSites.context.route(soleSameOriginDiffMepURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${soleSameOriginDiffMepURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Hat",
              brand: "North Loom",
              sku: "HAT",
              mainEntityOfPage: "https://shop.example/products/hat",
              offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
            })}</script>
<h1 id="sole-diff-mep-title">OG Coat</h1>`,
          }),
        );
        await page.goto(soleSameOriginDiffMepURL);
        const soleSameOriginDiffMepSaved = await saveProduct("#sole-diff-mep-title", "$45.00 · North Loom");
        assert.equal(soleSameOriginDiffMepSaved.url, soleSameOriginDiffMepURL);
        assert.equal(soleSameOriginDiffMepSaved.title, "OG Coat — $45.00");
        assert.equal(soleSameOriginDiffMepSaved.product?.sku, undefined);
        assert.equal(soleSameOriginDiffMepSaved.product?.price, "$45.00");
        assert.equal(soleSameOriginDiffMepSaved.product?.currency, "USD");

        const soleCollectionPageURL = "https://shop.example/products/sole-collection-page?variant=blue";
        await allSites.context.route(soleCollectionPageURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${soleCollectionPageURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "CollectionPage",
              url: "https://shop.example/collections/hats",
              mainEntity: {
                "@type": "Product",
                name: "Hat",
                brand: "North Loom",
                sku: "HAT",
                offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
              },
            })}</script>
<h1 id="sole-collection-page-title">OG Coat</h1>`,
          }),
        );
        await page.goto(soleCollectionPageURL);
        const soleCollectionPageSaved = await saveProduct("#sole-collection-page-title", "$45.00 · North Loom");
        assert.equal(soleCollectionPageSaved.url, soleCollectionPageURL);
        assert.equal(soleCollectionPageSaved.title, "OG Coat — $45.00");
        assert.equal(soleCollectionPageSaved.product?.sku, undefined);
        assert.equal(soleCollectionPageSaved.product?.price, "$45.00");
        assert.equal(soleCollectionPageSaved.product?.currency, "USD");

        // Final regression guards for canonical variant conflict, nested hasPart foreign WebPage, inherited ProductGroup.url rank, cross-origin/foreign hasVariant filtering, repeated canonical variant values, object hasVariant, and end-to-end L2/F7 article saves.
        const staleSoleCanonVarURL = "https://shop.example/products/stale-sole-canon";
        await allSites.context.route(staleSoleCanonVarURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<link rel="canonical" href="https://shop.example/products/stale-sole-canon?variant=blue">
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="https://shop.example/products/stale-sole-canon?variant=blue">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Red Coat",
              brand: "North Loom",
              sku: "RED",
              url: "https://shop.example/products/stale-sole-canon?variant=red",
              offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
            })}</script>
<h1 id="stale-sole-canon-title">OG Coat</h1>`,
          }),
        );
        await page.goto(staleSoleCanonVarURL);
        const staleSoleCanonSaved = await saveProduct("#stale-sole-canon-title", "$45.00 · North Loom");
        assert.equal(staleSoleCanonSaved.url, "https://shop.example/products/stale-sole-canon?variant=blue");
        assert.equal(staleSoleCanonSaved.title, "OG Coat — $45.00");
        assert.equal(staleSoleCanonSaved.product?.sku, undefined);
        assert.equal(staleSoleCanonSaved.product?.price, "$45.00");
        assert.equal(staleSoleCanonSaved.product?.currency, "USD");

        const nestedHasPartForeignURL = "https://shop.example/products/nested-haspart-coat";
        await allSites.context.route(nestedHasPartForeignURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${nestedHasPartForeignURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "WebPage",
                  url: nestedHasPartForeignURL,
                  hasPart: {
                    "@type": "WebPage",
                    url: "https://shop.example/products/hat",
                    mainEntity: { "@id": "#hat" },
                  },
                },
                {
                  "@type": "Product",
                  "@id": "#hat",
                  name: "Hat",
                  brand: "North Loom",
                  sku: "HAT",
                  offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
                },
              ],
            })}</script>
<h1 id="nested-haspart-title">OG Coat</h1>`,
          }),
        );
        await page.goto(nestedHasPartForeignURL);
        const nestedHasPartSaved = await saveProduct("#nested-haspart-title", "$45.00 · North Loom");
        assert.equal(nestedHasPartSaved.url, nestedHasPartForeignURL);
        assert.equal(nestedHasPartSaved.title, "OG Coat — $45.00");
        assert.equal(nestedHasPartSaved.product?.sku, undefined);
        assert.equal(nestedHasPartSaved.product?.price, "$45.00");
        assert.equal(nestedHasPartSaved.product?.currency, "USD");

        const groupUrlVsExactOwnURL = "https://shop.example/products/group-vs-own-exact";
        await allSites.context.route(groupUrlVsExactOwnURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Exact Coat</title>
<script type="application/ld+json">${JSON.stringify([
              {
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: groupUrlVsExactOwnURL,
                hasVariant: [
                  { "@type": "Product", name: "Default Coat", sku: "DEFAULT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
                ],
              },
              {
                "@context": "https://schema.org",
                "@type": "Product",
                name: "Exact Coat",
                brand: "North Loom",
                sku: "EXACT",
                url: groupUrlVsExactOwnURL,
                offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              },
            ])}</script>
<h1 id="group-vs-own-exact-title">Exact Coat</h1>`,
          }),
        );
        await page.goto(groupUrlVsExactOwnURL);
        const groupVsOwnExactSaved = await saveProduct("#group-vs-own-exact-title", "$45.00 · North Loom");
        assert.equal(groupVsOwnExactSaved.url, groupUrlVsExactOwnURL);
        assert.equal(groupVsOwnExactSaved.title, "Exact Coat — $45.00");
        assert.equal(groupVsOwnExactSaved.product?.sku, "EXACT");
        assert.equal(groupVsOwnExactSaved.product?.price, "$45.00");
        assert.equal(groupVsOwnExactSaved.product?.currency, "USD");

        const crossOriginOfferSiblingURL = "https://shop.example/products/cross-offer-sibling?variant=blue";
        await allSites.context.route(crossOriginOfferSiblingURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Hat", sku: "HAT", url: "https://other.example/products/hat", offers: { "@type": "Offer", url: crossOriginOfferSiblingURL, price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", mainEntityOfPage: crossOriginOfferSiblingURL, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="cross-offer-sibling-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(crossOriginOfferSiblingURL);
        const crossOfferSiblingSaved = await saveProduct("#cross-offer-sibling-title", "$45.00 · North Loom");
        assert.equal(crossOfferSiblingSaved.url, crossOriginOfferSiblingURL);
        assert.equal(crossOfferSiblingSaved.title, "Blue Coat — $45.00");
        assert.equal(crossOfferSiblingSaved.product?.sku, "BLUE");
        assert.equal(crossOfferSiblingSaved.product?.price, "$45.00");
        assert.equal(crossOfferSiblingSaved.product?.currency, "USD");

        const bareGroupForeignFallbackURL = "https://shop.example/products/bare-group-fallback";
        await allSites.context.route(bareGroupForeignFallbackURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: bareGroupForeignFallbackURL,
              hasVariant: [
                { "@type": "Product", name: "Hat", sku: "HAT", mainEntityOfPage: "https://shop.example/products/hat", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", name: "Coat", sku: "COAT", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="bare-group-fallback-title">Coat</h1>`,
          }),
        );
        await page.goto(bareGroupForeignFallbackURL);
        const bareGroupFallbackSaved = await saveProduct("#bare-group-fallback-title", "$45.00 · North Loom");
        assert.equal(bareGroupFallbackSaved.url, bareGroupForeignFallbackURL);
        assert.equal(bareGroupFallbackSaved.title, "Coat — $45.00");
        assert.equal(bareGroupFallbackSaved.product?.sku, "COAT");
        assert.equal(bareGroupFallbackSaved.product?.price, "$45.00");
        assert.equal(bareGroupFallbackSaved.product?.currency, "USD");

        const repeatedCanonVarURL = "https://shop.example/products/repeated-canon-var";
        const repeatedCanonTargetURL = `${repeatedCanonVarURL}?variant=blue&variant=tall`;
        await allSites.context.route(repeatedCanonVarURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Tall Coat</title>
<link rel="canonical" href="${repeatedCanonTargetURL}">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: "https://shop.example/products/repeated-canon-var?variant=blue", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", name: "Blue Tall Coat", sku: "BLUE-TALL", url: repeatedCanonTargetURL, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="repeated-canon-var-title">Blue Tall Coat</h1>`,
          }),
        );
        await page.goto(repeatedCanonVarURL);
        const repeatedCanonVarSaved = await saveProduct("#repeated-canon-var-title", "$45.00 · North Loom");
        assert.equal(repeatedCanonVarSaved.url, repeatedCanonTargetURL);
        assert.equal(repeatedCanonVarSaved.title, "Blue Tall Coat — $45.00");
        assert.equal(repeatedCanonVarSaved.product?.sku, "BLUE-TALL");
        assert.equal(repeatedCanonVarSaved.product?.price, "$45.00");
        assert.equal(repeatedCanonVarSaved.product?.currency, "USD");

        const objectHasVariantURL = "https://shop.example/products/object-has-variant?variant=blue";
        await allSites.context.route(objectHasVariantURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Coat Group</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: {
                "@type": "Product",
                name: "Blue Coat",
                sku: "BLUE",
                url: objectHasVariantURL,
                offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              },
            })}</script>
<h1 id="object-has-variant-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(objectHasVariantURL);
        const objectHasVariantSaved = await saveProduct("#object-has-variant-title", "$45.00 · North Loom");
        assert.equal(objectHasVariantSaved.url, objectHasVariantURL);
        assert.equal(objectHasVariantSaved.title, "Blue Coat — $45.00");
        assert.equal(objectHasVariantSaved.product?.sku, "BLUE");
        assert.equal(objectHasVariantSaved.product?.price, "$45.00");
        assert.equal(objectHasVariantSaved.product?.currency, "USD");

        const articleLeadWords = Array.from({ length: 40 }, (_, index) => `articleword${index}`).join(" ");
        const inlineShadowArticleURL = "https://shop.example/journal/inline-shadow-p";
        await allSites.context.route(inlineShadowArticleURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Fallback Inline Shadow Title</title>
<article id="inline-shadow-article">
  <h1>Shadow Paragraph Journal</h1>
  <p id="inline-shadow-trigger"><span id="isp-host"></span> ${articleLeadWords}</p>
</article>
<script>
  document.getElementById("isp-host").attachShadow({ mode: "open" }).innerHTML = "<p>First</p><p>Second</p>";
</script>`,
          }),
        );
        await page.goto(inlineShadowArticleURL);
        await page.locator("#inline-shadow-trigger").scrollIntoViewIfNeeded();
        await rightClick(page, "#inline-shadow-trigger");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Inline shadow article bar to close");
        const inlineShadowArticleSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(inlineShadowArticleSaved.url, inlineShadowArticleURL);
        assert.equal(inlineShadowArticleSaved.title, "Shadow Paragraph Journal");
        assert.match(inlineShadowArticleSaved.text, /First Second articleword0/);
        assert.doesNotMatch(inlineShadowArticleSaved.text, /FirstSecond/);

        const nestedBqBudgetArticleURL = "https://shop.example/journal/nested-bq-budget";
        await allSites.context.route(nestedBqBudgetArticleURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Fallback Nested Blockquote Title</title>
<article id="nested-bq-article">
  <h1 id="nested-bq-heading">Nested Blockquote Journal</h1>
  <div id="nested-bq-mount"></div>
</article>
<script>
  let cur = document.getElementById("nested-bq-mount");
  for (let i = 0; i < 65; i += 1) {
    const bq = document.createElement("blockquote");
    bq.style.display = "contents";
    cur.appendChild(bq);
    cur = bq;
  }
  const frag = document.createDocumentFragment();
  for (let i = 0; i < 8000; i += 1) {
    frag.appendChild(document.createComment("c"));
  }
  const visibleP = document.createElement("p");
  visibleP.id = "nested-bq-visible";
  visibleP.textContent = "NestedInnerProse ${articleLeadWords}";
  frag.appendChild(visibleP);
  cur.appendChild(frag);
</script>`,
          }),
        );
        await page.goto(nestedBqBudgetArticleURL);
        await page.locator("#nested-bq-heading").scrollIntoViewIfNeeded();
        await rightClick(page, "#nested-bq-heading");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Nested blockquote article bar to close");
        const nestedBqBudgetSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(nestedBqBudgetSaved.url, nestedBqBudgetArticleURL);
        assert.equal(nestedBqBudgetSaved.title, "Nested Blockquote Journal");
        assert.match(nestedBqBudgetSaved.text, /NestedInnerProse articleword0/);

        // Additional regression guards for bare-url conflicting mainEntityOfPage, >8 nested foreign mainEntity refs, off-path mainEntityOfPage / foreign offer siblings, canonical variant across path alias, object hasVariant @id ref, and empty display:contents leaf single-pass save.
        const bareUrlRedMepURL = "https://shop.example/products/bare-url-red-mep";
        await allSites.context.route(bareUrlRedMepURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<link rel="canonical" href="https://shop.example/products/bare-url-red-mep?variant=blue">
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="https://shop.example/products/bare-url-red-mep?variant=blue">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Red Coat",
              brand: "North Loom",
              sku: "RED",
              url: bareUrlRedMepURL,
              mainEntityOfPage: "https://shop.example/products/bare-url-red-mep?variant=red",
              offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
            })}</script>
<h1 id="bare-url-red-mep-title">OG Coat</h1>`,
          }),
        );
        await page.goto(bareUrlRedMepURL);
        const bareUrlRedMepSaved = await saveProduct("#bare-url-red-mep-title", "$45.00 · North Loom");
        assert.equal(bareUrlRedMepSaved.url, "https://shop.example/products/bare-url-red-mep?variant=blue");
        assert.equal(bareUrlRedMepSaved.title, "OG Coat — $45.00");
        assert.equal(bareUrlRedMepSaved.product?.sku, undefined);
        assert.equal(bareUrlRedMepSaved.product?.price, "$45.00");
        assert.equal(bareUrlRedMepSaved.product?.currency, "USD");

        const nineForeignRefsURL = "https://shop.example/products/nine-foreign-refs";
        const nineHatRefs = Array.from({ length: 9 }, (_, index) => ({ "@id": `#hat${index + 1}` }));
        await allSites.context.route(nineForeignRefsURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${nineForeignRefsURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "WebPage",
                  url: nineForeignRefsURL,
                  hasPart: {
                    "@type": "CollectionPage",
                    url: "https://shop.example/collections/hats",
                    mainEntity: nineHatRefs,
                  },
                },
                {
                  "@type": "Product",
                  "@id": "#hat9",
                  name: "Hat 9",
                  brand: "North Loom",
                  sku: "HAT9",
                  offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
                },
              ],
            })}</script>
<h1 id="nine-foreign-refs-title">OG Coat</h1>`,
          }),
        );
        await page.goto(nineForeignRefsURL);
        const nineForeignRefsSaved = await saveProduct("#nine-foreign-refs-title", "$45.00 · North Loom");
        assert.equal(nineForeignRefsSaved.url, nineForeignRefsURL);
        assert.equal(nineForeignRefsSaved.title, "OG Coat — $45.00");
        assert.equal(nineForeignRefsSaved.product?.sku, undefined);
        assert.equal(nineForeignRefsSaved.product?.price, "$45.00");
        assert.equal(nineForeignRefsSaved.product?.currency, "USD");

        const foreignMepOfferSiblingURL = "https://shop.example/products/foreign-mep-offer?variant=blue";
        await allSites.context.route(foreignMepOfferSiblingURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Hat", sku: "HAT", mainEntityOfPage: "https://shop.example/products/hat", offers: { "@type": "Offer", url: foreignMepOfferSiblingURL, price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", mainEntityOfPage: foreignMepOfferSiblingURL, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="foreign-mep-offer-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(foreignMepOfferSiblingURL);
        const foreignMepOfferSaved = await saveProduct("#foreign-mep-offer-title", "$45.00 · North Loom");
        assert.equal(foreignMepOfferSaved.url, foreignMepOfferSiblingURL);
        assert.equal(foreignMepOfferSaved.title, "Blue Coat — $45.00");
        assert.equal(foreignMepOfferSaved.product?.sku, "BLUE");
        assert.equal(foreignMepOfferSaved.product?.price, "$45.00");
        assert.equal(foreignMepOfferSaved.product?.currency, "USD");

        const bareGroupForeignOfferURL = "https://shop.example/products/bare-group-foreign-offer";
        await allSites.context.route(bareGroupForeignOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: bareGroupForeignOfferURL,
              hasVariant: [
                { "@type": "Product", name: "Hat", sku: "HAT", offers: { "@type": "Offer", url: "https://shop.example/products/hat", price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", name: "Coat", sku: "COAT", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="bare-group-foreign-offer-title">Coat</h1>`,
          }),
        );
        await page.goto(bareGroupForeignOfferURL);
        const bareGroupForeignOfferSaved = await saveProduct("#bare-group-foreign-offer-title", "$45.00 · North Loom");
        assert.equal(bareGroupForeignOfferSaved.url, bareGroupForeignOfferURL);
        assert.equal(bareGroupForeignOfferSaved.title, "Coat — $45.00");
        assert.equal(bareGroupForeignOfferSaved.product?.sku, "COAT");
        assert.equal(bareGroupForeignOfferSaved.product?.price, "$45.00");
        assert.equal(bareGroupForeignOfferSaved.product?.currency, "USD");

        const aliasRepeatedCanonURL = "https://shop.example/p/alias-repeated-123";
        const aliasRepeatedTargetURL = "https://shop.example/products/alias-repeated-coat?variant=blue&variant=tall";
        await allSites.context.route(aliasRepeatedCanonURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Tall Coat</title>
<link rel="canonical" href="${aliasRepeatedTargetURL}">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Blue Tall Coat", sku: "BLUE-TALL", url: aliasRepeatedCanonURL, mainEntityOfPage: aliasRepeatedTargetURL, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="alias-repeated-canon-title">Blue Tall Coat</h1>`,
          }),
        );
        await page.goto(aliasRepeatedCanonURL);
        const aliasRepeatedCanonSaved = await saveProduct("#alias-repeated-canon-title", "$45.00 · North Loom");
        assert.equal(aliasRepeatedCanonSaved.url, aliasRepeatedTargetURL);
        assert.equal(aliasRepeatedCanonSaved.title, "Blue Tall Coat — $45.00");
        assert.equal(aliasRepeatedCanonSaved.product?.sku, "BLUE-TALL");
        assert.equal(aliasRepeatedCanonSaved.product?.price, "$45.00");
        assert.equal(aliasRepeatedCanonSaved.product?.currency, "USD");

        const objectHasVariantIdRefURL = "https://shop.example/products/object-variant-idref?variant=blue";
        await allSites.context.route(objectHasVariantIdRefURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "WebPage", mainEntity: { "@id": "#group" } },
                { "@type": "ProductGroup", "@id": "#group", name: "Coat Group", brand: "North Loom", hasVariant: { "@id": "#blue" } },
                { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "BLUE", url: objectHasVariantIdRefURL, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="object-variant-idref-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(objectHasVariantIdRefURL);
        const objectHasVariantIdRefSaved = await saveProduct("#object-variant-idref-title", "$45.00 · North Loom");
        assert.equal(objectHasVariantIdRefSaved.url, objectHasVariantIdRefURL);
        assert.equal(objectHasVariantIdRefSaved.title, "Blue Coat — $45.00");
        assert.equal(objectHasVariantIdRefSaved.product?.sku, "BLUE");
        assert.equal(objectHasVariantIdRefSaved.product?.price, "$45.00");
        assert.equal(objectHasVariantIdRefSaved.product?.currency, "USD");

        const emptyContentsPArticleURL = "https://shop.example/journal/empty-contents-p";
        await allSites.context.route(emptyContentsPArticleURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Fallback Empty Leaf Title</title>
<article id="empty-contents-p-article">
  <h1 id="empty-contents-p-heading">Empty Leaf Prose</h1>
  <p id="empty-contents-p" style="display:contents"></p>
  <p id="visible-after-empty-p">VisibleAfterEmpty ${articleLeadWords}</p>
</article>
<script>
  const emptyLeafP = document.getElementById("empty-contents-p");
  const frag = document.createDocumentFragment();
  for (let i = 0; i < 4200; i += 1) {
    frag.appendChild(document.createComment("c"));
  }
  emptyLeafP.appendChild(frag);
</script>`,
          }),
        );
        await page.goto(emptyContentsPArticleURL);
        await page.locator("#visible-after-empty-p").scrollIntoViewIfNeeded();
        await rightClick(page, "#visible-after-empty-p");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Empty display:contents leaf article bar to close");
        const emptyContentsPSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(emptyContentsPSaved.url, emptyContentsPArticleURL);
        assert.equal(emptyContentsPSaved.title, "Empty Leaf Prose");
        assert.match(emptyContentsPSaved.text, /VisibleAfterEmpty articleword0/);

        // Final regression guards for variant param merging across product/canonical URLs, metadata-only inline hasVariant, earlier typed Product @id stubs, 4,097+ and ItemList-nested foreign WebPages, inline foreign @id rejection, foreign-identity offer tier priority, cross-origin pageIdentity/og:url isolation.
        const productAndCanonVariantsURL = "https://shop.example/products/prod-and-canon-var";
        await allSites.context.route(productAndCanonVariantsURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Long Coat</title>
<link rel="canonical" href="https://shop.example/products/prod-and-canon-var?var=tall">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Blue Long Coat",
              brand: "North Loom",
              sku: "BLUE-LONG",
              url: "https://shop.example/products/prod-and-canon-var?variant=blue&variant=long",
              offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
            })}</script>
<h1 id="prod-and-canon-var-title">Blue Long Coat</h1>`,
          }),
        );
        await page.goto(productAndCanonVariantsURL);
        const prodAndCanonSaved = await saveProduct("#prod-and-canon-var-title", "$45.00 · North Loom");
        assert.equal(prodAndCanonSaved.url, "https://shop.example/products/prod-and-canon-var?variant=blue&variant=long&var=tall");
        assert.equal(prodAndCanonSaved.title, "Blue Long Coat — $45.00");
        assert.equal(prodAndCanonSaved.product?.sku, "BLUE-LONG");
        assert.equal(prodAndCanonSaved.product?.price, "$45.00");
        assert.equal(prodAndCanonSaved.product?.currency, "USD");

        const crossAliasVarMergeURL = "https://shop.example/p/cross-var-merge";
        await allSites.context.route(crossAliasVarMergeURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Cross Alias Merge Coat</title>
<link rel="canonical" href="https://shop.example/products/cross-var-merge?var=tall">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Cross Alias Merge Coat",
              brand: "North Loom",
              sku: "CROSS-MERGE",
              url: "https://shop.example/p/cross-var-merge?variant=blue&variant=long",
              offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
            })}</script>
<h1 id="cross-var-merge-title">Cross Alias Merge Coat</h1>`,
          }),
        );
        await page.goto(crossAliasVarMergeURL);
        const crossAliasVarMergeSaved = await saveProduct("#cross-var-merge-title", "$45.00 · North Loom");
        assert.equal(crossAliasVarMergeSaved.url, "https://shop.example/products/cross-var-merge?var=tall&variant=blue&variant=long");
        assert.equal(crossAliasVarMergeSaved.title, "Cross Alias Merge Coat — $45.00");
        assert.equal(crossAliasVarMergeSaved.product?.sku, "CROSS-MERGE");
        assert.equal(crossAliasVarMergeSaved.product?.price, "$45.00");
        assert.equal(crossAliasVarMergeSaved.product?.currency, "USD");

        const inlineMetaVariantURL = "https://shop.example/products/inline-meta-variant";
        await allSites.context.route(inlineMetaVariantURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Merino Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Merino Coat",
              hasVariant: [
                {
                  "@type": "Product",
                  brand: "North Loom",
                  image: "https://cdn.shop.example/coat-hero.jpg",
                  description: "Merino wool coat.",
                },
              ],
            })}</script>
<h1 id="inline-meta-variant-title">Merino Coat</h1>`,
          }),
        );
        await page.goto(inlineMetaVariantURL);
        const inlineMetaVariantSaved = await saveProduct("#inline-meta-variant-title", "North Loom");
        assert.equal(inlineMetaVariantSaved.kind, "post");
        assert.equal(inlineMetaVariantSaved.url, inlineMetaVariantURL);
        assert.equal(inlineMetaVariantSaved.title, "Merino Coat");
        assert.equal(inlineMetaVariantSaved.product?.brand, "North Loom");
        assert.deepEqual(inlineMetaVariantSaved.media, [{ kind: "image", url: "https://cdn.shop.example/coat-hero.jpg" }]);
        assert.match(inlineMetaVariantSaved.text ?? "", /Merino wool coat\./);

        const typedStubBeforeProductURL = "https://shop.example/products/typed-stub-before?variant=blue";
        await allSites.context.route(typedStubBeforeProductURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "Review", itemReviewed: { "@type": "Product", "@id": "#b" } },
                { "@type": "WebPage", mainEntity: { "@id": "#group" } },
                { "@type": "ProductGroup", "@id": "#group", name: "Coat group", brand: "North Loom", hasVariant: { "@id": "#b" } },
                { "@type": "Product", "@id": "#b", name: "Blue Coat", sku: "BLUE", url: typedStubBeforeProductURL, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="typed-stub-before-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(typedStubBeforeProductURL);
        const typedStubBeforeSaved = await saveProduct("#typed-stub-before-title", "$45.00 · North Loom");
        assert.equal(typedStubBeforeSaved.url, typedStubBeforeProductURL);
        assert.equal(typedStubBeforeSaved.title, "Blue Coat — $45.00");
        assert.equal(typedStubBeforeSaved.product?.sku, "BLUE");
        assert.equal(typedStubBeforeSaved.product?.price, "$45.00");
        assert.equal(typedStubBeforeSaved.product?.currency, "USD");

        const manyForeignRefsURL = "https://shop.example/products/many-foreign-refs";
        const manyHatRefs = Array.from({ length: 4100 }, (_, index) => ({ "@id": `#h${index + 1}` }));
        await allSites.context.route(manyForeignRefsURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${manyForeignRefsURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "CollectionPage", url: "https://shop.example/collections/hats", mainEntity: manyHatRefs },
                { "@type": "Product", "@id": "#h4100", name: "Hat 4100", brand: "North Loom", sku: "HAT4100", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="many-foreign-refs-title">OG Coat</h1>`,
          }),
        );
        await page.goto(manyForeignRefsURL);
        const manyForeignRefsSaved = await saveProduct("#many-foreign-refs-title", "$45.00 · North Loom");
        assert.equal(manyForeignRefsSaved.url, manyForeignRefsURL);
        assert.equal(manyForeignRefsSaved.title, "OG Coat — $45.00");
        assert.equal(manyForeignRefsSaved.product?.sku, undefined);
        assert.equal(manyForeignRefsSaved.product?.price, "$45.00");
        assert.equal(manyForeignRefsSaved.product?.currency, "USD");

        const itemListForeignWpURL = "https://shop.example/products/itemlist-foreign-wp";
        await allSites.context.route(itemListForeignWpURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${itemListForeignWpURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "ItemList",
                  itemListElement: [
                    { "@type": "WebPage", url: "https://shop.example/products/hat", mainEntity: { "@id": "#hat" } },
                  ],
                },
                { "@type": "Product", "@id": "#hat", name: "Hat", brand: "North Loom", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="itemlist-foreign-wp-title">OG Coat</h1>`,
          }),
        );
        await page.goto(itemListForeignWpURL);
        const itemListForeignWpSaved = await saveProduct("#itemlist-foreign-wp-title", "$45.00 · North Loom");
        assert.equal(itemListForeignWpSaved.url, itemListForeignWpURL);
        assert.equal(itemListForeignWpSaved.title, "OG Coat — $45.00");
        assert.equal(itemListForeignWpSaved.product?.sku, undefined);
        assert.equal(itemListForeignWpSaved.product?.price, "$45.00");
        assert.equal(itemListForeignWpSaved.product?.currency, "USD");

        const inlineForeignIdVariantURL = "https://shop.example/products/inline-foreign-id";
        await allSites.context.route(inlineForeignIdVariantURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "WebPage", url: "https://shop.example/products/hat", mainEntity: { "@id": "#h" } },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: inlineForeignIdVariantURL,
                  hasVariant: [
                    { "@type": "Product", "@id": "#h", name: "Hat", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
                    { "@type": "Product", name: "Coat", sku: "COAT", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
                  ],
                },
              ],
            })}</script>
<h1 id="inline-foreign-id-title">Coat</h1>`,
          }),
        );
        await page.goto(inlineForeignIdVariantURL);
        const inlineForeignIdSaved = await saveProduct("#inline-foreign-id-title", "$45.00 · North Loom");
        assert.equal(inlineForeignIdSaved.url, inlineForeignIdVariantURL);
        assert.equal(inlineForeignIdSaved.title, "Coat — $45.00");
        assert.equal(inlineForeignIdSaved.product?.sku, "COAT");
        assert.equal(inlineForeignIdSaved.product?.price, "$45.00");
        assert.equal(inlineForeignIdSaved.product?.currency, "USD");

        const foreignOfferVsExtraParamURL = "https://shop.example/products/foreign-offer-vs-param?variant=blue";
        await allSites.context.route(foreignOfferVsExtraParamURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Hat", sku: "HAT", mainEntityOfPage: "https://shop.example/products/hat", offers: { "@type": "Offer", url: foreignOfferVsExtraParamURL, price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", mainEntityOfPage: "https://shop.example/products/foreign-offer-vs-param?variant=blue&view=details", offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="foreign-offer-vs-param-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(foreignOfferVsExtraParamURL);
        const foreignOfferVsExtraSaved = await saveProduct("#foreign-offer-vs-param-title", "$45.00 · North Loom");
        assert.equal(foreignOfferVsExtraSaved.url, foreignOfferVsExtraParamURL);
        assert.equal(foreignOfferVsExtraSaved.title, "Blue Coat — $45.00");
        assert.equal(foreignOfferVsExtraSaved.product?.sku, "BLUE");
        assert.equal(foreignOfferVsExtraSaved.product?.price, "$45.00");
        assert.equal(foreignOfferVsExtraSaved.product?.currency, "USD");

        const bareUrlCrossOriginMepURL = "https://shop.example/products/bare-url-cross-mep";
        await allSites.context.route(bareUrlCrossOriginMepURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<link rel="canonical" href="https://shop.example/products/bare-url-cross-mep?variant=blue">
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="https://shop.example/products/bare-url-cross-mep?variant=blue">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Hat",
              brand: "North Loom",
              sku: "HAT",
              url: bareUrlCrossOriginMepURL,
              mainEntityOfPage: "https://other.example/products/hat?variant=red",
              offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
            })}</script>
<h1 id="bare-url-cross-mep-title">OG Coat</h1>`,
          }),
        );
        await page.goto(bareUrlCrossOriginMepURL);
        const bareUrlCrossOriginSaved = await saveProduct("#bare-url-cross-mep-title", "$45.00 · North Loom");
        assert.equal(bareUrlCrossOriginSaved.url, "https://shop.example/products/bare-url-cross-mep?variant=blue");
        assert.equal(bareUrlCrossOriginSaved.title, "OG Coat — $45.00");
        assert.equal(bareUrlCrossOriginSaved.product?.sku, undefined);
        assert.equal(bareUrlCrossOriginSaved.product?.price, "$45.00");
        assert.equal(bareUrlCrossOriginSaved.product?.currency, "USD");

        const crossOriginOgPriceURL = "https://shop.example/products/cross-og-price?variant=blue";
        await allSites.context.route(crossOriginOgPriceURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="Red Hat">
<meta property="og:url" content="https://other.example/products/hat?variant=red">
<meta property="product:price:amount" content="85.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "BLUE",
              url: crossOriginOgPriceURL,
            })}</script>
<h1 id="cross-og-price-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(crossOriginOgPriceURL);
        const crossOriginOgPriceSaved = await saveProduct("#cross-og-price-title", "North Loom");
        assert.equal(crossOriginOgPriceSaved.url, crossOriginOgPriceURL);
        assert.equal(crossOriginOgPriceSaved.title, "Blue Coat");
        assert.equal(crossOriginOgPriceSaved.product?.sku, "BLUE");
        assert.equal(crossOriginOgPriceSaved.product?.price, undefined);

        // Regression guards for ItemList ownership budgets, canonical non-variant param confirmation, bare ProductGroup extra-param ranking, isVariantOf stubs, null/referenced inline merges, @id offers, sole foreign mainEntityOfPage, OpenGraph isolation, and deep blockquote Article save.
        const itemListBudgetForeignWpURL = "https://shop.example/products/itemlist-budget-foreign";
        const largeItemListEntries = Array.from({ length: 2050 }, (_, index) => ({
          "@type": "ListItem",
          position: index + 1,
          url: `https://shop.example/collections/item-${index + 1}`,
        }));
        await allSites.context.route(itemListBudgetForeignWpURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${itemListBudgetForeignWpURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "ItemList", itemListElement: largeItemListEntries },
                { "@type": "WebPage", url: "https://shop.example/products/hat", mainEntity: { "@id": "#hat" } },
                { "@type": "Product", "@id": "#hat", name: "Hat", brand: "North Loom", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="itemlist-budget-title">OG Coat</h1>`,
          }),
        );
        await page.goto(itemListBudgetForeignWpURL);
        const itemListBudgetSaved = await saveProduct("#itemlist-budget-title", "$45.00 · North Loom");
        assert.equal(itemListBudgetSaved.url, itemListBudgetForeignWpURL);
        assert.equal(itemListBudgetSaved.title, "OG Coat — $45.00");
        assert.equal(itemListBudgetSaved.product?.sku, undefined);
        assert.equal(itemListBudgetSaved.product?.price, "$45.00");
        assert.equal(itemListBudgetSaved.product?.currency, "USD");

        const canonNonVariantParamURL = "https://shop.example/products/canon-non-variant?color=blue";
        await allSites.context.route(canonNonVariantParamURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Long Coat</title>
<link rel="canonical" href="https://shop.example/products/canon-non-variant?color=blue&variant=long">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Blue Long Coat",
              brand: "North Loom",
              sku: "LONG",
              url: "https://shop.example/products/canon-non-variant",
              offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
            })}</script>
<h1 id="canon-non-var-title">Blue Long Coat</h1>`,
          }),
        );
        await page.goto(canonNonVariantParamURL);
        const canonNonVarSaved = await saveProduct("#canon-non-var-title", "$45.00 · North Loom");
        assert.equal(canonNonVarSaved.url, "https://shop.example/products/canon-non-variant?color=blue&variant=long");
        assert.equal(canonNonVarSaved.title, "Blue Long Coat — $45.00");
        assert.equal(canonNonVarSaved.product?.sku, "LONG");
        assert.equal(canonNonVarSaved.product?.price, "$45.00");
        assert.equal(canonNonVarSaved.product?.currency, "USD");

        const bareForeignOfferVsParamURL = "https://shop.example/products/bare-offer-vs-param";
        await allSites.context.route(bareForeignOfferVsParamURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Hat", sku: "HAT", mainEntityOfPage: "https://shop.example/products/hat", offers: { "@type": "Offer", url: bareForeignOfferVsParamURL, price: "85.00", priceCurrency: "USD" } },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", mainEntityOfPage: `${bareForeignOfferVsParamURL}?view=details`, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="bare-offer-vs-param-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(bareForeignOfferVsParamURL);
        const bareOfferVsParamSaved = await saveProduct("#bare-offer-vs-param-title", "$45.00 · North Loom");
        assert.equal(bareOfferVsParamSaved.url, bareForeignOfferVsParamURL);
        assert.equal(bareOfferVsParamSaved.title, "Blue Coat — $45.00");
        assert.equal(bareOfferVsParamSaved.product?.sku, "BLUE");
        assert.equal(bareOfferVsParamSaved.product?.price, "$45.00");
        assert.equal(bareOfferVsParamSaved.product?.currency, "USD");

        const bareStubIsVariantOfURL = "https://shop.example/products/bare-stub-isvariantof";
        await allSites.context.route(bareStubIsVariantOfURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              "@id": "#group",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", "@id": "#missing", isVariantOf: { "@id": "#group" } },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: bareStubIsVariantOfURL, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="bare-stub-isvariantof-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(bareStubIsVariantOfURL);
        const bareStubIsVariantOfSaved = await saveProduct("#bare-stub-isvariantof-title", "$45.00 · North Loom");
        assert.equal(bareStubIsVariantOfSaved.url, bareStubIsVariantOfURL);
        assert.equal(bareStubIsVariantOfSaved.title, "Blue Coat — $45.00");
        assert.equal(bareStubIsVariantOfSaved.product?.sku, "BLUE");
        assert.equal(bareStubIsVariantOfSaved.product?.price, "$45.00");
        assert.equal(bareStubIsVariantOfSaved.product?.currency, "USD");

        const inlineNullSkuRefURL = "https://shop.example/products/inline-null-sku-ref?variant=blue";
        await allSites.context.route(inlineNullSkuRefURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "WebPage", mainEntity: { "@id": "#group" } },
                {
                  "@type": "ProductGroup",
                  "@id": "#group",
                  name: "Coat Group",
                  brand: "North Loom",
                  hasVariant: [{ "@id": "#b", image: "https://cdn.shop.example/coat-hero.jpg", sku: null }],
                },
                {
                  "@type": "Product",
                  "@id": "#b",
                  name: "Blue Coat",
                  sku: "BLUE",
                  url: inlineNullSkuRefURL,
                  offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                },
              ],
            })}</script>
<h1 id="inline-null-sku-ref-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(inlineNullSkuRefURL);
        const inlineNullSkuRefSaved = await saveProduct("#inline-null-sku-ref-title", "$45.00 · North Loom");
        assert.equal(inlineNullSkuRefSaved.url, inlineNullSkuRefURL);
        assert.equal(inlineNullSkuRefSaved.title, "Blue Coat — $45.00");
        assert.equal(inlineNullSkuRefSaved.product?.sku, "BLUE");
        assert.equal(inlineNullSkuRefSaved.product?.price, "$45.00");
        assert.equal(inlineNullSkuRefSaved.product?.currency, "USD");
        assert.deepEqual(inlineNullSkuRefSaved.media, [{ kind: "image", url: "https://cdn.shop.example/coat-hero.jpg" }]);

        const typedOfferIdStubBeforeURL = "https://shop.example/products/typed-offer-id-stub?variant=blue";
        await allSites.context.route(typedOfferIdStubBeforeURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "Review", itemReviewed: { "@type": "Product", "@id": "#b", offers: { "@id": "#coat-offer" } } },
                { "@type": "WebPage", mainEntity: { "@id": "#group" } },
                { "@type": "ProductGroup", "@id": "#group", name: "Coat Group", brand: "North Loom", hasVariant: { "@id": "#b" } },
                {
                  "@type": "Product",
                  "@id": "#b",
                  name: "Blue Coat",
                  sku: "BLUE",
                  url: typedOfferIdStubBeforeURL,
                  offers: { "@type": "Offer", "@id": "#coat-offer", price: "45.00", priceCurrency: "USD" },
                },
              ],
            })}</script>
<h1 id="typed-offer-id-stub-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(typedOfferIdStubBeforeURL);
        const typedOfferIdStubSaved = await saveProduct("#typed-offer-id-stub-title", "$45.00 · North Loom");
        assert.equal(typedOfferIdStubSaved.url, typedOfferIdStubBeforeURL);
        assert.equal(typedOfferIdStubSaved.title, "Blue Coat — $45.00");
        assert.equal(typedOfferIdStubSaved.product?.sku, "BLUE");
        assert.equal(typedOfferIdStubSaved.product?.price, "$45.00");
        assert.equal(typedOfferIdStubSaved.product?.currency, "USD");

        const separateOfferIdGraphURL = "https://shop.example/products/separate-offer-id?variant=blue";
        await allSites.context.route(separateOfferIdGraphURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "Review", itemReviewed: { "@type": "Product", "@id": "#b", offers: { "@id": "#coat-offer" } } },
                { "@type": "ProductGroup", "@id": "#group", name: "Coat Group", brand: "North Loom", hasVariant: { "@id": "#b" } },
                { "@type": "Product", "@id": "#b", name: "Blue Coat", sku: "BLUE", url: separateOfferIdGraphURL, offers: { "@id": "#coat-offer" } },
                { "@type": "Offer", "@id": "#coat-offer", price: "45.00", priceCurrency: "USD" },
              ],
            })}</script>
<h1 id="separate-offer-id-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(separateOfferIdGraphURL);
        const separateOfferIdSaved = await saveProduct("#separate-offer-id-title", "$45.00 · North Loom");
        assert.equal(separateOfferIdSaved.url, separateOfferIdGraphURL);
        assert.equal(separateOfferIdSaved.title, "Blue Coat — $45.00");
        assert.equal(separateOfferIdSaved.product?.sku, "BLUE");
        assert.equal(separateOfferIdSaved.product?.price, "$45.00");
        assert.equal(separateOfferIdSaved.product?.currency, "USD");

        const soleForeignMepSameOriginURL = "https://shop.example/products/sole-foreign-mep-same";
        await allSites.context.route(soleForeignMepSameOriginURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<link rel="canonical" href="${soleForeignMepSameOriginURL}">
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${soleForeignMepSameOriginURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Hat",
              brand: "North Loom",
              sku: "HAT",
              url: soleForeignMepSameOriginURL,
              mainEntityOfPage: "https://shop.example/products/hat",
              offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
            })}</script>
<h1 id="sole-foreign-mep-same-title">OG Coat</h1>`,
          }),
        );
        await page.goto(soleForeignMepSameOriginURL);
        const soleForeignMepSameSaved = await saveProduct("#sole-foreign-mep-same-title", "$45.00 · North Loom");
        assert.equal(soleForeignMepSameSaved.url, soleForeignMepSameOriginURL);
        assert.equal(soleForeignMepSameSaved.title, "OG Coat — $45.00");
        assert.equal(soleForeignMepSameSaved.product?.sku, undefined);
        assert.equal(soleForeignMepSameSaved.product?.price, "$45.00");
        assert.equal(soleForeignMepSameSaved.product?.currency, "USD");

        const mepOnlyVsSameOriginOgHatURL = "https://shop.example/products/mep-only-vs-og-hat";
        await allSites.context.route(mepOnlyVsSameOriginOgHatURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="Red Hat">
<meta property="og:url" content="https://shop.example/products/hat?variant=blue">
<meta property="product:price:amount" content="85.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "BLUE",
              mainEntityOfPage: `${mepOnlyVsSameOriginOgHatURL}?variant=blue`,
            })}</script>
<h1 id="mep-only-vs-og-hat-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(mepOnlyVsSameOriginOgHatURL);
        const mepOnlyVsOgHatSaved = await saveProduct("#mep-only-vs-og-hat-title", "North Loom");
        assert.equal(mepOnlyVsOgHatSaved.url, `${mepOnlyVsSameOriginOgHatURL}?variant=blue`);
        assert.equal(mepOnlyVsOgHatSaved.title, "Blue Coat");
        assert.equal(mepOnlyVsOgHatSaved.product?.sku, "BLUE");
        assert.equal(mepOnlyVsOgHatSaved.product?.price, undefined);

        const sharedPathRedOgVsBlueProdURL = "https://shop.example/products/shared-red-og-vs-blue";
        await allSites.context.route(sharedPathRedOgVsBlueProdURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<link rel="canonical" href="${sharedPathRedOgVsBlueProdURL}?var=tall">
<meta property="og:type" content="product">
<meta property="og:title" content="Red Coat">
<meta property="og:url" content="${sharedPathRedOgVsBlueProdURL}?variant=red">
<meta property="product:price:amount" content="85.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "BLUE",
              url: `${sharedPathRedOgVsBlueProdURL}?variant=blue`,
            })}</script>
<h1 id="shared-red-og-vs-blue-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(sharedPathRedOgVsBlueProdURL);
        const sharedPathRedOgSaved = await saveProduct("#shared-red-og-vs-blue-title", "North Loom");
        assert.equal(sharedPathRedOgSaved.url, `${sharedPathRedOgVsBlueProdURL}?variant=blue&var=tall`);
        assert.equal(sharedPathRedOgSaved.title, "Blue Coat");
        assert.equal(sharedPathRedOgSaved.product?.sku, "BLUE");
        assert.equal(sharedPathRedOgSaved.product?.price, undefined);

        const bareCanonRejectedOffPathOgURL = "https://shop.example/products/bare-canon-rejected-og";
        await allSites.context.route(bareCanonRejectedOffPathOgURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<link rel="canonical" href="${bareCanonRejectedOffPathOgURL}">
<meta property="og:type" content="product">
<meta property="og:title" content="Red Hat">
<meta property="og:url" content="https://shop.example/products/hat?variant=red">
<meta property="product:price:amount" content="85.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "BLUE",
              url: `${bareCanonRejectedOffPathOgURL}?variant=blue`,
              offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
            })}</script>
<h1 id="bare-canon-rejected-og-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(bareCanonRejectedOffPathOgURL);
        const bareCanonRejectedOgSaved = await saveProduct("#bare-canon-rejected-og-title", "$45.00 · North Loom");
        assert.equal(bareCanonRejectedOgSaved.url, `${bareCanonRejectedOffPathOgURL}?variant=blue`);
        assert.equal(bareCanonRejectedOgSaved.title, "Blue Coat — $45.00");
        assert.equal(bareCanonRejectedOgSaved.product?.sku, "BLUE");
        assert.equal(bareCanonRejectedOgSaved.product?.price, "$45.00");
        assert.equal(bareCanonRejectedOgSaved.product?.currency, "USD");

        const deepBqSavedArticleURL = "https://shop.example/journal/deep-bq-saved";
        await allSites.context.route(deepBqSavedArticleURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Fallback Deep Blockquote Title</title>
<article id="deep-bq-saved-article">
  <h1 id="deep-bq-saved-heading">Deep Blockquote Journal</h1>
  <div id="deep-bq-saved-mount"></div>
</article>
<script>
  let cur = document.getElementById("deep-bq-saved-mount");
  for (let i = 0; i < 512; i += 1) {
    const bq = document.createElement("blockquote");
    bq.style.display = "contents";
    cur.appendChild(bq);
    cur = bq;
  }
  const frag = document.createDocumentFragment();
  for (let i = 0; i < 4096; i += 1) {
    const p = document.createElement("p");
    p.textContent = "x";
    frag.appendChild(p);
  }
  cur.appendChild(frag);
</script>`,
          }),
        );
        await page.goto(deepBqSavedArticleURL);
        await rightClick(page, "#deep-bq-saved-heading");
        await chip("Article").click();
        await dialog(page).and(page.getByRole("dialog", { name: "Save post with reaction" })).waitFor();
        await dialog(page).locator(".reactions").getByRole("button", { name: "Like" }).click();
        await waitFor(async () => (await barCount(page)) === 0, "Deep blockquote article bar to close");
        const deepBqSaved = (await savesFrom(allSites.worker)).at(-1);
        assert.equal(deepBqSaved.kind, "post");
        assert.equal(deepBqSaved.url, deepBqSavedArticleURL);
        assert.equal(deepBqSaved.title, "Deep Blockquote Journal");
        assert.equal(deepBqSaved.text, ["Deep Blockquote Journal", ...Array(1023).fill("x")].join("\n\n"));

        const manyOffersForeignWpURL = "https://shop.example/products/many-offers-foreign-wp";
        const bundleOffers = Array.from({ length: 2050 }, (_, index) => ({
          "@type": "Offer",
          "@id": `#bundle-offer-${index + 1}`,
          price: "99.00",
          priceCurrency: "USD",
        }));
        await allSites.context.route(manyOffersForeignWpURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${manyOffersForeignWpURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "Product", name: "Other Bundle", url: "https://shop.example/products/bundle", offers: bundleOffers },
                { "@type": "WebPage", url: "https://shop.example/products/hat", mainEntity: { "@id": "#hat" } },
                { "@type": "Product", "@id": "#hat", name: "Hat", brand: "North Loom", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="many-offers-foreign-title">OG Coat</h1>`,
          }),
        );
        await page.goto(manyOffersForeignWpURL);
        const manyOffersForeignSaved = await saveProduct("#many-offers-foreign-title", "$45.00 · North Loom");
        assert.equal(manyOffersForeignSaved.url, manyOffersForeignWpURL);
        assert.equal(manyOffersForeignSaved.title, "OG Coat — $45.00");
        assert.equal(manyOffersForeignSaved.product?.sku, undefined);
        assert.equal(manyOffersForeignSaved.product?.price, "$45.00");
        assert.equal(manyOffersForeignSaved.product?.currency, "USD");

        const lateItemListForeignWpURL = "https://shop.example/products/late-itemlist-foreign-wp";
        await allSites.context.route(lateItemListForeignWpURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${lateItemListForeignWpURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "ItemList",
                  itemListElement: [
                    ...largeItemListEntries,
                    { "@type": "WebPage", url: "https://shop.example/products/hat", mainEntity: { "@id": "#hat" } },
                  ],
                },
                { "@type": "Product", "@id": "#hat", name: "Hat", brand: "North Loom", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="late-itemlist-foreign-title">OG Coat</h1>`,
          }),
        );
        await page.goto(lateItemListForeignWpURL);
        const lateItemListForeignSaved = await saveProduct("#late-itemlist-foreign-title", "$45.00 · North Loom");
        assert.equal(lateItemListForeignSaved.url, lateItemListForeignWpURL);
        assert.equal(lateItemListForeignSaved.title, "OG Coat — $45.00");
        assert.equal(lateItemListForeignSaved.product?.sku, undefined);
        assert.equal(lateItemListForeignSaved.product?.price, "$45.00");
        assert.equal(lateItemListForeignSaved.product?.currency, "USD");

        const sellerOnlyOfferNoGroupLeakURL = "https://shop.example/products/seller-only-offer?variant=blue";
        await allSites.context.route(sellerOnlyOfferNoGroupLeakURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "#red" } },
                  hasVariant: [
                    { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "RED", url: "https://shop.example/products/seller-only-offer?variant=red" },
                    { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "BLUE", url: sellerOnlyOfferNoGroupLeakURL, offers: { "@id": "#blue-offer" } },
                  ],
                },
                { "@type": "Offer", "@id": "#blue-offer", seller: { "@type": "Organization", name: "North Loom" } },
              ],
            })}</script>
<h1 id="seller-only-offer-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(sellerOnlyOfferNoGroupLeakURL);
        const sellerOnlyOfferSaved = await saveProduct("#seller-only-offer-title", "North Loom");
        assert.equal(sellerOnlyOfferSaved.url, sellerOnlyOfferNoGroupLeakURL);
        assert.equal(sellerOnlyOfferSaved.title, "Blue Coat");
        assert.equal(sellerOnlyOfferSaved.product?.sku, "BLUE");
        assert.equal(sellerOnlyOfferSaved.product?.price, undefined);

        const groupItemOfferedRedOnlyURL = "https://shop.example/products/group-item-offered-red?variant=blue";
        await allSites.context.route(groupItemOfferedRedOnlyURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "#red" } },
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "RED", url: "https://shop.example/products/group-item-offered-red?variant=red" },
                { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "BLUE", url: groupItemOfferedRedOnlyURL },
              ],
            })}</script>
<h1 id="group-item-offered-red-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(groupItemOfferedRedOnlyURL);
        const groupItemOfferedRedSaved = await saveProduct("#group-item-offered-red-title", "North Loom");
        assert.equal(groupItemOfferedRedSaved.url, groupItemOfferedRedOnlyURL);
        assert.equal(groupItemOfferedRedSaved.title, "Blue Coat");
        assert.equal(groupItemOfferedRedSaved.product?.sku, "BLUE");
        assert.equal(groupItemOfferedRedSaved.product?.price, undefined);

        const offPathOgPreservesMatchingOfferURL = "https://shop.example/products/offpath-og-offer";
        await allSites.context.route(offPathOgPreservesMatchingOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<meta property="og:url" content="https://shop.example/products/hat?variant=red">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "BLUE",
              mainEntityOfPage: `${offPathOgPreservesMatchingOfferURL}?variant=blue`,
              offers: [
                { "@type": "Offer", url: `${offPathOgPreservesMatchingOfferURL}?variant=blue`, price: "45.00", priceCurrency: "USD" },
                { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
              ],
            })}</script>
<h1 id="offpath-og-offer-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(offPathOgPreservesMatchingOfferURL);
        const offPathOgOfferSaved = await saveProduct("#offpath-og-offer-title", "$45.00 · North Loom");
        assert.equal(offPathOgOfferSaved.url, `${offPathOgPreservesMatchingOfferURL}?variant=blue`);
        assert.equal(offPathOgOfferSaved.title, "Blue Coat — $45.00");
        assert.equal(offPathOgOfferSaved.product?.sku, "BLUE");
        assert.equal(offPathOgOfferSaved.product?.price, "$45.00");
        assert.equal(offPathOgOfferSaved.product?.currency, "USD");

        const bareCanonMainEntityVsRedOgURL = "https://shop.example/products/bare-canon-me-vs-red-og";
        await allSites.context.route(bareCanonMainEntityVsRedOgURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<link rel="canonical" href="${bareCanonMainEntityVsRedOgURL}">
<meta property="og:type" content="product">
<meta property="og:url" content="${bareCanonMainEntityVsRedOgURL}?variant=red">
<meta property="product:price:amount" content="85.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "WebPage",
              mainEntity: {
                "@type": "Product",
                name: "Blue Coat",
                brand: "North Loom",
                sku: "BLUE",
                url: `${bareCanonMainEntityVsRedOgURL}?variant=blue`,
                offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              },
            })}</script>
<h1 id="bare-canon-me-vs-red-og-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(bareCanonMainEntityVsRedOgURL);
        const bareCanonMeVsRedOgSaved = await saveProduct("#bare-canon-me-vs-red-og-title", "$45.00 · North Loom");
        assert.equal(bareCanonMeVsRedOgSaved.url, `${bareCanonMainEntityVsRedOgURL}?variant=blue`);
        assert.equal(bareCanonMeVsRedOgSaved.title, "Blue Coat — $45.00");
        assert.equal(bareCanonMeVsRedOgSaved.product?.sku, "BLUE");
        assert.equal(bareCanonMeVsRedOgSaved.product?.price, "$45.00");
        assert.equal(bareCanonMeVsRedOgSaved.product?.currency, "USD");

        const soleForeignMepNoDeclaredPageURL = "https://shop.example/products/sole-foreign-mep-no-canon";
        await allSites.context.route(soleForeignMepNoDeclaredPageURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Hat",
              brand: "North Loom",
              sku: "HAT",
              url: soleForeignMepNoDeclaredPageURL,
              mainEntityOfPage: "https://shop.example/products/hat",
              offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
            })}</script>
<h1 id="sole-foreign-mep-no-canon-title">OG Coat</h1>`,
          }),
        );
        await page.goto(soleForeignMepNoDeclaredPageURL);
        const soleForeignMepNoCanonSaved = await saveProduct("#sole-foreign-mep-no-canon-title", "$45.00 · North Loom");
        assert.equal(soleForeignMepNoCanonSaved.url, soleForeignMepNoDeclaredPageURL);
        assert.equal(soleForeignMepNoCanonSaved.title, "OG Coat — $45.00");
        assert.equal(soleForeignMepNoCanonSaved.product?.sku, undefined);
        assert.equal(soleForeignMepNoCanonSaved.product?.price, "$45.00");
        assert.equal(soleForeignMepNoCanonSaved.product?.currency, "USD");

        const bareUrlMepVariantURL = "https://shop.example/products/bare-url-mep-var";
        await allSites.context.route(bareUrlMepVariantURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "BLUE",
              url: bareUrlMepVariantURL,
              mainEntityOfPage: `${bareUrlMepVariantURL}?variant=blue`,
              offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
            })}</script>
<h1 id="bare-url-mep-var-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(bareUrlMepVariantURL);
        const bareUrlMepVarSaved = await saveProduct("#bare-url-mep-var-title", "$45.00 · North Loom");
        assert.equal(bareUrlMepVarSaved.url, `${bareUrlMepVariantURL}?variant=blue`);
        assert.equal(bareUrlMepVarSaved.title, "Blue Coat — $45.00");
        assert.equal(bareUrlMepVarSaved.product?.sku, "BLUE");
        assert.equal(bareUrlMepVarSaved.product?.price, "$45.00");
        assert.equal(bareUrlMepVarSaved.product?.currency, "USD");

        const bareUrlMepVariantWithCanonURL = "https://shop.example/products/bare-url-mep-var-canon";
        await allSites.context.route(bareUrlMepVariantWithCanonURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<link rel="canonical" href="${bareUrlMepVariantWithCanonURL}?var=tall">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "BLUE",
              url: bareUrlMepVariantWithCanonURL,
              mainEntityOfPage: `${bareUrlMepVariantWithCanonURL}?variant=blue`,
              offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
            })}</script>
<h1 id="bare-url-mep-var-canon-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(bareUrlMepVariantWithCanonURL);
        const bareUrlMepVarCanonSaved = await saveProduct("#bare-url-mep-var-canon-title", "$45.00 · North Loom");
        assert.equal(bareUrlMepVarCanonSaved.url, `${bareUrlMepVariantWithCanonURL}?variant=blue&var=tall`);
        assert.equal(bareUrlMepVarCanonSaved.title, "Blue Coat — $45.00");
        assert.equal(bareUrlMepVarCanonSaved.product?.sku, "BLUE");
        assert.equal(bareUrlMepVarCanonSaved.product?.price, "$45.00");
        assert.equal(bareUrlMepVarCanonSaved.product?.currency, "USD");

        const deepNestedItemListForeignWpURL = "https://shop.example/products/deep-nested-itemlist-foreign";
        await allSites.context.route(deepNestedItemListForeignWpURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${deepNestedItemListForeignWpURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "ItemList",
                  itemListElement: [{
                    "@type": "ListItem",
                    item: {
                      "@type": "ItemList",
                      itemListElement: [{
                        "@type": "ListItem",
                        item: {
                          "@type": "ItemList",
                          itemListElement: [{
                            "@type": "ListItem",
                            item: { "@type": "WebPage", url: "https://shop.example/products/hat", mainEntity: { "@id": "#hat" } },
                          }],
                        },
                      }],
                    },
                  }],
                },
                { "@type": "Product", "@id": "#hat", name: "Hat", brand: "North Loom", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="deep-nested-itemlist-title">OG Coat</h1>`,
          }),
        );
        await page.goto(deepNestedItemListForeignWpURL);
        const deepNestedItemListSaved = await saveProduct("#deep-nested-itemlist-title", "$45.00 · North Loom");
        assert.equal(deepNestedItemListSaved.url, deepNestedItemListForeignWpURL);
        assert.equal(deepNestedItemListSaved.title, "OG Coat — $45.00");
        assert.equal(deepNestedItemListSaved.product?.sku, undefined);
        assert.equal(deepNestedItemListSaved.product?.price, "$45.00");
        assert.equal(deepNestedItemListSaved.product?.currency, "USD");

        const script17ForeignWpURL = "https://shop.example/products/script17-foreign-wp";
        const fillerScripts = Array.from({ length: 15 }, (_, index) =>
          `<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@type": "Organization", name: `Org ${index + 1}` })}</script>`,
        ).join("\n");
        await allSites.context.route(script17ForeignWpURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${script17ForeignWpURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              "@id": "#hat",
              name: "Hat",
              brand: "North Loom",
              sku: "HAT",
              offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
            })}</script>
${fillerScripts}
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "WebPage",
              url: "https://shop.example/products/hat",
              mainEntity: { "@id": "#hat" },
            })}</script>
<h1 id="script17-foreign-title">OG Coat</h1>`,
          }),
        );
        await page.goto(script17ForeignWpURL);
        const script17ForeignSaved = await saveProduct("#script17-foreign-title", "$45.00 · North Loom");
        assert.equal(script17ForeignSaved.url, script17ForeignWpURL);
        assert.equal(script17ForeignSaved.title, "OG Coat — $45.00");
        assert.equal(script17ForeignSaved.product?.sku, undefined);
        assert.equal(script17ForeignSaved.product?.price, "$45.00");
        assert.equal(script17ForeignSaved.product?.currency, "USD");

        const truncatedGroupHasVariantHatURL = "https://shop.example/products/truncated-group-hasvariant-hat";
        const massiveEmptyList = Array.from({ length: 65538 }, () => ({}));
        await allSites.context.route(truncatedGroupHasVariantHatURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Coat Group</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "ItemList",
                  itemListElement: [
                    ...massiveEmptyList,
                    { "@type": "WebPage", url: "https://shop.example/products/hat", mainEntity: { "@id": "#hat" } },
                  ],
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: truncatedGroupHasVariantHatURL,
                  offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                  hasVariant: [{ "@id": "#hat" }],
                },
                { "@type": "Product", "@id": "#hat", name: "Hat", brand: "North Loom", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="truncated-group-hat-title">Coat Group</h1>`,
          }),
        );
        await page.goto(truncatedGroupHasVariantHatURL);
        const truncatedGroupHatSaved = await saveProduct("#truncated-group-hat-title", "$45.00 · North Loom");
        assert.equal(truncatedGroupHatSaved.url, truncatedGroupHasVariantHatURL);
        assert.equal(truncatedGroupHatSaved.title, "Coat Group — $45.00");
        assert.equal(truncatedGroupHatSaved.product?.sku, undefined);
        assert.equal(truncatedGroupHatSaved.product?.price, "$45.00");
        assert.equal(truncatedGroupHatSaved.product?.currency, "USD");

        const aggregateOfferItemOfferedRedURL = "https://shop.example/products/aggregate-item-offered?variant=blue";
        await allSites.context.route(aggregateOfferItemOfferedRedURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              offers: {
                "@type": "AggregateOffer",
                itemOffered: { "@id": "#red" },
                offers: [{ "@type": "Offer", price: "85.00", priceCurrency: "USD" }],
              },
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "RED", url: "https://shop.example/products/aggregate-item-offered?variant=red" },
                { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "BLUE", url: aggregateOfferItemOfferedRedURL },
              ],
            })}</script>
<h1 id="aggregate-item-offered-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(aggregateOfferItemOfferedRedURL);
        const aggregateOfferRedSaved = await saveProduct("#aggregate-item-offered-title", "North Loom");
        assert.equal(aggregateOfferRedSaved.url, aggregateOfferItemOfferedRedURL);
        assert.equal(aggregateOfferRedSaved.title, "Blue Coat");
        assert.equal(aggregateOfferRedSaved.product?.sku, "BLUE");
        assert.equal(aggregateOfferRedSaved.product?.price, undefined);

        const hasVariantInlineSellerOfferOnlyURL = "https://shop.example/products/hasvariant-inline-seller?variant=blue";
        await allSites.context.route(hasVariantInlineSellerOfferOnlyURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
                  hasVariant: [{ "@id": "#blue", offers: { "@id": "#blue-offer" } }],
                },
                { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "BLUE", url: hasVariantInlineSellerOfferOnlyURL },
                { "@type": "Offer", "@id": "#blue-offer", seller: { "@type": "Organization", name: "North Loom" } },
              ],
            })}</script>
<h1 id="hasvariant-inline-seller-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(hasVariantInlineSellerOfferOnlyURL);
        const hasVariantInlineSellerSaved = await saveProduct("#hasvariant-inline-seller-title", "North Loom");
        assert.equal(hasVariantInlineSellerSaved.url, hasVariantInlineSellerOfferOnlyURL);
        assert.equal(hasVariantInlineSellerSaved.title, "Blue Coat");
        assert.equal(hasVariantInlineSellerSaved.product?.sku, "BLUE");
        assert.equal(hasVariantInlineSellerSaved.product?.price, undefined);

        const itemOfferedMatchingMpnURL = "https://shop.example/products/item-offered-mpn?variant=blue";
        await allSites.context.route(itemOfferedMatchingMpnURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", mpn: "M_RED", url: "https://shop.example/products/item-offered-mpn?variant=red" },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", mpn: "M_BLUE", url: itemOfferedMatchingMpnURL },
              ],
              offers: [
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@type": "Product", mpn: "M_BLUE" } },
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@type": "Product", mpn: "M_RED" } },
              ],
            })}</script>
<h1 id="item-offered-mpn-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(itemOfferedMatchingMpnURL);
        const itemOfferedMpnSaved = await saveProduct("#item-offered-mpn-title", "$45.00 · North Loom");
        assert.equal(itemOfferedMpnSaved.url, itemOfferedMatchingMpnURL);
        assert.equal(itemOfferedMpnSaved.title, "Blue Coat — $45.00");
        assert.equal(itemOfferedMpnSaved.product?.sku, "BLUE");
        assert.equal(itemOfferedMpnSaved.product?.price, "$45.00");
        assert.equal(itemOfferedMpnSaved.product?.currency, "USD");

        const itemOfferedMatchingGtin13URL = "https://shop.example/products/item-offered-gtin13?variant=blue";
        await allSites.context.route(itemOfferedMatchingGtin13URL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", gtin13: "0123456789099", url: "https://shop.example/products/item-offered-gtin13?variant=red" },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", gtin13: "0123456789012", url: itemOfferedMatchingGtin13URL },
              ],
              offers: [
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@type": "Product", gtin13: "0123456789012" } },
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@type": "Product", gtin13: "0123456789099" } },
              ],
            })}</script>
<h1 id="item-offered-gtin13-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(itemOfferedMatchingGtin13URL);
        const itemOfferedGtin13Saved = await saveProduct("#item-offered-gtin13-title", "$45.00 · North Loom");
        assert.equal(itemOfferedGtin13Saved.url, itemOfferedMatchingGtin13URL);
        assert.equal(itemOfferedGtin13Saved.title, "Blue Coat — $45.00");
        assert.equal(itemOfferedGtin13Saved.product?.sku, "BLUE");
        assert.equal(itemOfferedGtin13Saved.product?.price, "$45.00");
        assert.equal(itemOfferedGtin13Saved.product?.currency, "USD");

        const samePathOgAliasProductURL = "https://shop.example/p/og-alias-coat";
        await allSites.context.route(samePathOgAliasProductURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="Coat">
<meta property="og:url" content="${samePathOgAliasProductURL}">
<meta property="product:price:amount" content="85.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "WebPage",
              url: samePathOgAliasProductURL,
              mainEntity: {
                "@type": "Product",
                name: "Blue Coat",
                brand: "North Loom",
                sku: "BLUE",
                mainEntityOfPage: samePathOgAliasProductURL,
                url: "https://shop.example/products/og-alias-coat?variant=blue",
                offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              },
            })}</script>
<h1 id="same-path-og-alias-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(samePathOgAliasProductURL);
        const samePathOgAliasSaved = await saveProduct("#same-path-og-alias-title", "$45.00 · North Loom");
        assert.equal(samePathOgAliasSaved.url, "https://shop.example/products/og-alias-coat?variant=blue");
        assert.equal(samePathOgAliasSaved.title, "Blue Coat — $45.00");
        assert.equal(samePathOgAliasSaved.product?.sku, "BLUE");
        assert.equal(samePathOgAliasSaved.product?.price, "$45.00");
        assert.equal(samePathOgAliasSaved.product?.currency, "USD");

        const buildMultibyteBoundaryScript = (targetBytes) => {
          const baseObj = { "@context": "https://schema.org", "@type": "Organization", name: "North Loom", description: "__PAD__" };
          const overhead = Buffer.byteLength(JSON.stringify(baseObj), "utf8") - Buffer.byteLength("__PAD__", "utf8");
          const needed = targetBytes - overhead;
          const threeByteCount = Math.floor(needed / 3);
          const remainder = needed - threeByteCount * 3;
          const pad = "あ".repeat(threeByteCount) + "a".repeat(remainder);
          const serialized = JSON.stringify({ ...baseObj, description: pad });
          assert.equal(Buffer.byteLength(serialized, "utf8"), targetBytes);
          assert.ok(serialized.length < 100000);
          return serialized;
        };

        const multibyteAtLimitScriptURL = "https://shop.example/products/multibyte-at-limit-script";
        await allSites.context.route(multibyteAtLimitScriptURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${multibyteAtLimitScriptURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${buildMultibyteBoundaryScript(262_144)}</script>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              "@id": "#hat",
              name: "Hat",
              brand: "North Loom",
              sku: "HAT",
              offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
            })}</script>
<h1 id="multibyte-at-limit-script-title">Hat</h1>`,
          }),
        );
        await page.goto(multibyteAtLimitScriptURL);
        const multibyteAtLimitSaved = await saveProduct("#multibyte-at-limit-script-title", "$85.00 · North Loom");
        assert.equal(multibyteAtLimitSaved.url, multibyteAtLimitScriptURL);
        assert.equal(multibyteAtLimitSaved.title, "Hat — $85.00");
        assert.equal(multibyteAtLimitSaved.product?.sku, "HAT");
        assert.equal(multibyteAtLimitSaved.product?.price, "$85.00");
        assert.equal(multibyteAtLimitSaved.product?.currency, "USD");

        const multibyteOverLimitScriptURL = "https://shop.example/products/multibyte-over-limit-script";
        await allSites.context.route(multibyteOverLimitScriptURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${multibyteOverLimitScriptURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${buildMultibyteBoundaryScript(262_145)}</script>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              "@id": "#hat",
              name: "Hat",
              brand: "North Loom",
              sku: "HAT",
              offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
            })}</script>
<h1 id="multibyte-over-limit-script-title">OG Coat</h1>`,
          }),
        );
        await page.goto(multibyteOverLimitScriptURL);
        const multibyteOverLimitSaved = await saveProduct("#multibyte-over-limit-script-title", "$45.00 · North Loom");
        assert.equal(multibyteOverLimitSaved.url, multibyteOverLimitScriptURL);
        assert.equal(multibyteOverLimitSaved.title, "OG Coat — $45.00");
        assert.equal(multibyteOverLimitSaved.product?.sku, undefined);
        assert.equal(multibyteOverLimitSaved.product?.price, "$45.00");
        assert.equal(multibyteOverLimitSaved.product?.currency, "USD");

        const itemOfferedRedUrlStringURL = "https://shop.example/products/item-offered-url-string?variant=blue";
        await allSites.context.route(itemOfferedRedUrlStringURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "85.00",
                priceCurrency: "USD",
                itemOffered: "https://shop.example/products/item-offered-url-string?variant=red",
              },
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/item-offered-url-string?variant=red" },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: itemOfferedRedUrlStringURL },
              ],
            })}</script>
<h1 id="item-offered-url-string-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(itemOfferedRedUrlStringURL);
        const itemOfferedUrlStringSaved = await saveProduct("#item-offered-url-string-title", "North Loom");
        assert.equal(itemOfferedUrlStringSaved.url, itemOfferedRedUrlStringURL);
        assert.equal(itemOfferedUrlStringSaved.title, "Blue Coat");
        assert.equal(itemOfferedUrlStringSaved.product?.sku, "BLUE");
        assert.equal(itemOfferedUrlStringSaved.product?.price, undefined);

        const itemOfferedRedUrlIdObjURL = "https://shop.example/products/item-offered-url-id?variant=blue";
        await allSites.context.route(itemOfferedRedUrlIdObjURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "85.00",
                priceCurrency: "USD",
                itemOffered: { "@id": "https://shop.example/products/item-offered-url-id?variant=red" },
              },
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/item-offered-url-id?variant=red" },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: itemOfferedRedUrlIdObjURL },
              ],
            })}</script>
<h1 id="item-offered-url-id-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(itemOfferedRedUrlIdObjURL);
        const itemOfferedUrlIdSaved = await saveProduct("#item-offered-url-id-title", "North Loom");
        assert.equal(itemOfferedUrlIdSaved.url, itemOfferedRedUrlIdObjURL);
        assert.equal(itemOfferedUrlIdSaved.title, "Blue Coat");
        assert.equal(itemOfferedUrlIdSaved.product?.sku, "BLUE");
        assert.equal(itemOfferedUrlIdSaved.product?.price, undefined);

        const caseSensitiveSkuOfferURL = "https://shop.example/products/case-sensitive-sku?variant=upper";
        await allSites.context.route(caseSensitiveSkuOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Upper Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": "Product", name: "Lower Coat", sku: "abc", url: "https://shop.example/products/case-sensitive-sku?variant=lower" },
                { "@type": "Product", name: "Upper Coat", sku: "ABC", url: caseSensitiveSkuOfferURL },
              ],
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@type": "Product", sku: "abc" } },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@type": "Product", sku: "ABC" } },
              ],
            })}</script>
<h1 id="case-sensitive-sku-title">Upper Coat</h1>`,
          }),
        );
        await page.goto(caseSensitiveSkuOfferURL);
        const caseSensitiveSkuSaved = await saveProduct("#case-sensitive-sku-title", "$45.00 · North Loom");
        assert.equal(caseSensitiveSkuSaved.url, caseSensitiveSkuOfferURL);
        assert.equal(caseSensitiveSkuSaved.title, "Upper Coat — $45.00");
        assert.equal(caseSensitiveSkuSaved.product?.sku, "ABC");
        assert.equal(caseSensitiveSkuSaved.product?.price, "$45.00");
        assert.equal(caseSensitiveSkuSaved.product?.currency, "USD");

        const groupSkuOfferTargetURL = "https://shop.example/products/group-sku-target?variant=blue";
        await allSites.context.route(groupSkuOfferTargetURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              "@id": "#group",
              sku: "GROUP",
              name: "Coat Group",
              brand: "North Loom",
              offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#group" } },
              hasVariant: [
                { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "BLUE", url: groupSkuOfferTargetURL },
              ],
            })}</script>
<h1 id="group-sku-target-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(groupSkuOfferTargetURL);
        const groupSkuTargetSaved = await saveProduct("#group-sku-target-title", "$45.00 · North Loom");
        assert.equal(groupSkuTargetSaved.url, groupSkuOfferTargetURL);
        assert.equal(groupSkuTargetSaved.title, "Blue Coat — $45.00");
        assert.equal(groupSkuTargetSaved.product?.sku, "BLUE");
        assert.equal(groupSkuTargetSaved.product?.price, "$45.00");
        assert.equal(groupSkuTargetSaved.product?.currency, "USD");

        const rejectedVariantOfferFallsBackToGroupURL = "https://shop.example/products/rejected-variant-offer-fallback?variant=blue";
        await allSites.context.route(rejectedVariantOfferFallsBackToGroupURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } },
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "RED", url: "https://shop.example/products/rejected-variant-offer-fallback?variant=red" },
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "BLUE",
                  url: rejectedVariantOfferFallsBackToGroupURL,
                  offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "#red" } },
                },
              ],
            })}</script>
<h1 id="rejected-variant-offer-fallback-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(rejectedVariantOfferFallsBackToGroupURL);
        const rejectedVariantOfferFallbackSaved = await saveProduct("#rejected-variant-offer-fallback-title", "$45.00 · North Loom");
        assert.equal(rejectedVariantOfferFallbackSaved.url, rejectedVariantOfferFallsBackToGroupURL);
        assert.equal(rejectedVariantOfferFallbackSaved.title, "Blue Coat — $45.00");
        assert.equal(rejectedVariantOfferFallbackSaved.product?.sku, "BLUE");
        assert.equal(rejectedVariantOfferFallbackSaved.product?.price, "$45.00");
        assert.equal(rejectedVariantOfferFallbackSaved.product?.currency, "USD");

        const reverseAliasWithOgUrlURL = "https://shop.example/p/coat-reverse-og-123";
        await allSites.context.route(reverseAliasWithOgUrlURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Tailored Coat</title>
<meta property="og:url" content="${reverseAliasWithOgUrlURL}">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "Product",
              name: "Tailored Coat",
              brand: "North Loom",
              url: "https://shop.example/products/tailored-coat-reverse-og",
              offers: { "@type": "Offer", url: reverseAliasWithOgUrlURL, price: "35.00", priceCurrency: "USD" },
            })}</script>
<h1 id="reverse-alias-og-title">Tailored Coat</h1>`,
          }),
        );
        await page.goto(reverseAliasWithOgUrlURL);
        const reverseAliasOgSaved = await saveProduct("#reverse-alias-og-title", "$35.00 · North Loom");
        assert.equal(reverseAliasOgSaved.url, "https://shop.example/products/tailored-coat-reverse-og");
        assert.equal(reverseAliasOgSaved.title, "Tailored Coat — $35.00");
        assert.equal(reverseAliasOgSaved.product?.price, "$35.00");
        assert.equal(reverseAliasOgSaved.product?.currency, "USD");

        const itemOfferedHashRouteStringURL = "https://shop.example/products/hash-item-offered#/blue";
        await allSites.context.route("https://shop.example/products/hash-item-offered", (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "85.00",
                priceCurrency: "USD",
                itemOffered: "#/red",
              },
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/hash-item-offered#/red" },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: itemOfferedHashRouteStringURL },
              ],
            })}</script>
<h1 id="item-offered-hash-string-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(itemOfferedHashRouteStringURL);
        const itemOfferedHashStringSaved = await saveProduct("#item-offered-hash-string-title", "North Loom");
        assert.equal(itemOfferedHashStringSaved.url, itemOfferedHashRouteStringURL);
        assert.equal(itemOfferedHashStringSaved.title, "Blue Coat");
        assert.equal(itemOfferedHashStringSaved.product?.sku, "BLUE");
        assert.equal(itemOfferedHashStringSaved.product?.price, undefined);

        const itemOfferedHashRouteIdObjURL = "https://shop.example/products/hash-item-offered-id#/blue";
        await allSites.context.route("https://shop.example/products/hash-item-offered-id", (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              offers: {
                "@type": "Offer",
                price: "85.00",
                priceCurrency: "USD",
                itemOffered: { "@id": "#/red" },
              },
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/hash-item-offered-id#/red" },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: itemOfferedHashRouteIdObjURL },
              ],
            })}</script>
<h1 id="item-offered-hash-id-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(itemOfferedHashRouteIdObjURL);
        const itemOfferedHashIdSaved = await saveProduct("#item-offered-hash-id-title", "North Loom");
        assert.equal(itemOfferedHashIdSaved.url, itemOfferedHashRouteIdObjURL);
        assert.equal(itemOfferedHashIdSaved.title, "Blue Coat");
        assert.equal(itemOfferedHashIdSaved.product?.sku, "BLUE");
        assert.equal(itemOfferedHashIdSaved.product?.price, undefined);

        const itemOfferedBareVsVariantURL = "https://shop.example/products/bare-vs-variant-item-offered";
        await allSites.context.route(itemOfferedBareVsVariantURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: `${itemOfferedBareVsVariantURL}?variant=red` },
                { "@type": "Offer", price: "86.00", priceCurrency: "USD", itemOffered: { "@id": `${itemOfferedBareVsVariantURL}?variant=red` } },
              ],
              hasVariant: [
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: itemOfferedBareVsVariantURL },
                { "@type": "Product", name: "Red Coat", sku: "RED", url: `${itemOfferedBareVsVariantURL}?variant=red` },
              ],
            })}</script>
<h1 id="item-offered-bare-vs-variant-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(itemOfferedBareVsVariantURL);
        const itemOfferedBareVsVariantSaved = await saveProduct("#item-offered-bare-vs-variant-title", "North Loom");
        assert.equal(itemOfferedBareVsVariantSaved.url, itemOfferedBareVsVariantURL);
        assert.equal(itemOfferedBareVsVariantSaved.title, "Blue Coat");
        assert.equal(itemOfferedBareVsVariantSaved.product?.sku, "BLUE");
        assert.equal(itemOfferedBareVsVariantSaved.product?.price, undefined);

        const rejectedVariantOfferUrlFallsBackToGroupURL = "https://shop.example/products/rejected-variant-offer-url-fallback?variant=blue";
        await allSites.context.route(rejectedVariantOfferUrlFallsBackToGroupURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } },
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "RED", url: "https://shop.example/products/rejected-variant-offer-url-fallback?variant=red" },
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "BLUE",
                  url: rejectedVariantOfferUrlFallsBackToGroupURL,
                  offers: { "@type": "Offer", url: "?variant=red", price: "85.00", priceCurrency: "USD" },
                },
              ],
            })}</script>
<h1 id="rejected-variant-offer-url-fallback-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(rejectedVariantOfferUrlFallsBackToGroupURL);
        const rejectedVariantOfferUrlFallbackSaved = await saveProduct("#rejected-variant-offer-url-fallback-title", "$45.00 · North Loom");
        assert.equal(rejectedVariantOfferUrlFallbackSaved.url, rejectedVariantOfferUrlFallsBackToGroupURL);
        assert.equal(rejectedVariantOfferUrlFallbackSaved.title, "Blue Coat — $45.00");
        assert.equal(rejectedVariantOfferUrlFallbackSaved.product?.sku, "BLUE");
        assert.equal(rejectedVariantOfferUrlFallbackSaved.product?.price, "$45.00");
        assert.equal(rejectedVariantOfferUrlFallbackSaved.product?.currency, "USD");

        const foreignBundleVariantOfferOgURL = "https://shop.example/products/foreign-bundle-variant-offer";
        const variantBundleOffers = Array.from({ length: 2050 }, (_, index) => ({
          "@type": "Offer",
          "@id": `#var-bundle-offer-${index + 1}`,
          ...(index === 0 ? { url: "?variant=bundle" } : {}),
          price: "99.00",
          priceCurrency: "USD",
        }));
        await allSites.context.route(foreignBundleVariantOfferOgURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${foreignBundleVariantOfferOgURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "Product", name: "Other Bundle", url: "https://shop.example/products/bundle", offers: variantBundleOffers },
                { "@type": "WebPage", url: "https://shop.example/products/hat", mainEntity: { "@id": "#hat" } },
                { "@type": "Product", "@id": "#hat", name: "Hat", brand: "North Loom", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="foreign-bundle-variant-offer-title">OG Coat</h1>`,
          }),
        );
        await page.goto(foreignBundleVariantOfferOgURL);
        const foreignBundleVariantOfferSaved = await saveProduct("#foreign-bundle-variant-offer-title", "$45.00 · North Loom");
        assert.equal(foreignBundleVariantOfferSaved.url, foreignBundleVariantOfferOgURL);
        assert.equal(foreignBundleVariantOfferSaved.title, "OG Coat — $45.00");
        assert.equal(foreignBundleVariantOfferSaved.product?.sku, undefined);
        assert.equal(foreignBundleVariantOfferSaved.product?.price, "$45.00");
        assert.equal(foreignBundleVariantOfferSaved.product?.currency, "USD");

        const collectionHashRouteItemOfferedURL = "https://shop.example/collections/winter/products/hash-coat#/blue";
        await allSites.context.route("https://shop.example/collections/winter/products/hash-coat", (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: "#/red" },
                { "@type": "Offer", price: "86.00", priceCurrency: "USD", itemOffered: { "@id": "#/red" } },
              ],
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/collections/winter/products/hash-coat#/red" },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: collectionHashRouteItemOfferedURL },
              ],
            })}</script>
<h1 id="collection-hash-item-offered-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(collectionHashRouteItemOfferedURL);
        const collectionHashItemOfferedSaved = await saveProduct("#collection-hash-item-offered-title", "North Loom");
        assert.equal(collectionHashItemOfferedSaved.url, "https://shop.example/products/hash-coat#/blue");
        assert.equal(collectionHashItemOfferedSaved.title, "Blue Coat");
        assert.equal(collectionHashItemOfferedSaved.product?.sku, "BLUE");
        assert.equal(collectionHashItemOfferedSaved.product?.price, undefined);

        const opaqueVariantIdGroupUrlStringURL = "https://shop.example/products/opaque-id-group-url-str?variant=blue";
        await allSites.context.route(opaqueVariantIdGroupUrlStringURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: "https://shop.example/products/opaque-id-group-url-str",
              offers: {
                "@type": "Offer",
                price: "45.00",
                priceCurrency: "USD",
                itemOffered: "https://shop.example/products/opaque-id-group-url-str",
              },
              hasVariant: [
                { "@type": "Product", "@id": "urn:sku:RED", name: "Red Coat", sku: "RED", url: "https://shop.example/products/opaque-id-group-url-str?variant=red" },
                { "@type": "Product", "@id": "urn:sku:BLUE", name: "Blue Coat", sku: "BLUE", url: opaqueVariantIdGroupUrlStringURL },
              ],
            })}</script>
<h1 id="opaque-id-group-url-str-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(opaqueVariantIdGroupUrlStringURL);
        const opaqueIdGroupUrlStrSaved = await saveProduct("#opaque-id-group-url-str-title", "$45.00 · North Loom");
        assert.equal(opaqueIdGroupUrlStrSaved.url, opaqueVariantIdGroupUrlStringURL);
        assert.equal(opaqueIdGroupUrlStrSaved.title, "Blue Coat — $45.00");
        assert.equal(opaqueIdGroupUrlStrSaved.product?.sku, "BLUE");
        assert.equal(opaqueIdGroupUrlStrSaved.product?.price, "$45.00");
        assert.equal(opaqueIdGroupUrlStrSaved.product?.currency, "USD");

        const opaqueVariantIdGroupUrlIdObjURL = "https://shop.example/products/opaque-id-group-url-obj?variant=blue";
        await allSites.context.route(opaqueVariantIdGroupUrlIdObjURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: "https://shop.example/products/opaque-id-group-url-obj",
              offers: {
                "@type": "Offer",
                price: "45.00",
                priceCurrency: "USD",
                itemOffered: { "@id": "https://shop.example/products/opaque-id-group-url-obj" },
              },
              hasVariant: [
                { "@type": "Product", "@id": "urn:sku:RED", name: "Red Coat", sku: "RED", url: "https://shop.example/products/opaque-id-group-url-obj?variant=red" },
                { "@type": "Product", "@id": "urn:sku:BLUE", name: "Blue Coat", sku: "BLUE", url: opaqueVariantIdGroupUrlIdObjURL },
              ],
            })}</script>
<h1 id="opaque-id-group-url-obj-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(opaqueVariantIdGroupUrlIdObjURL);
        const opaqueIdGroupUrlObjSaved = await saveProduct("#opaque-id-group-url-obj-title", "$45.00 · North Loom");
        assert.equal(opaqueIdGroupUrlObjSaved.url, opaqueVariantIdGroupUrlIdObjURL);
        assert.equal(opaqueIdGroupUrlObjSaved.title, "Blue Coat — $45.00");
        assert.equal(opaqueIdGroupUrlObjSaved.product?.sku, "BLUE");
        assert.equal(opaqueIdGroupUrlObjSaved.product?.price, "$45.00");
        assert.equal(opaqueIdGroupUrlObjSaved.product?.currency, "USD");

        const bareBlueSiblingOfferUrlFallsBackURL = "https://shop.example/products/bare-blue-sibling-offer-fallback";
        await allSites.context.route(bareBlueSiblingOfferUrlFallsBackURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } },
              hasVariant: [
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "BLUE",
                  url: bareBlueSiblingOfferUrlFallsBackURL,
                  offers: { "@type": "Offer", url: "?variant=red", price: "85.00", priceCurrency: "USD" },
                },
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "RED", url: `${bareBlueSiblingOfferUrlFallsBackURL}?variant=red` },
              ],
            })}</script>
<h1 id="bare-blue-sibling-offer-fallback-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(bareBlueSiblingOfferUrlFallsBackURL);
        const bareBlueSiblingOfferFallbackSaved = await saveProduct("#bare-blue-sibling-offer-fallback-title", "$45.00 · North Loom");
        assert.equal(bareBlueSiblingOfferFallbackSaved.url, bareBlueSiblingOfferUrlFallsBackURL);
        assert.equal(bareBlueSiblingOfferFallbackSaved.title, "Blue Coat — $45.00");
        assert.equal(bareBlueSiblingOfferFallbackSaved.product?.sku, "BLUE");
        assert.equal(bareBlueSiblingOfferFallbackSaved.product?.price, "$45.00");
        assert.equal(bareBlueSiblingOfferFallbackSaved.product?.currency, "USD");

        const collectionServiceFragmentOfferURL = "https://shop.example/collections/winter/products/service-coat?variant=blue";
        await allSites.context.route(collectionServiceFragmentOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "Service",
                  "@id": "https://shop.example/collections/winter/products/service-coat#gift-wrap",
                  name: "Gift Wrap",
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/collections/winter/products/service-coat",
                  offers: [
                    {
                      "@type": "Offer",
                      price: "85.00",
                      priceCurrency: "USD",
                      itemOffered: "https://shop.example/collections/winter/products/service-coat#gift-wrap",
                    },
                    {
                      "@type": "Offer",
                      price: "86.00",
                      priceCurrency: "USD",
                      itemOffered: { "@id": "https://shop.example/collections/winter/products/service-coat#gift-wrap" },
                    },
                    {
                      "@type": "Offer",
                      price: "45.00",
                      priceCurrency: "USD",
                      itemOffered: "https://shop.example/collections/winter/products/service-coat",
                    },
                  ],
                  hasVariant: [
                    { "@type": "Product", "@id": "urn:sku:RED", name: "Red Coat", sku: "RED", url: "https://shop.example/collections/winter/products/service-coat?variant=red" },
                    { "@type": "Product", "@id": "urn:sku:BLUE", name: "Blue Coat", sku: "BLUE", url: collectionServiceFragmentOfferURL },
                  ],
                },
              ],
            })}</script>
<h1 id="collection-service-fragment-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(collectionServiceFragmentOfferURL);
        const collectionServiceFragmentSaved = await saveProduct("#collection-service-fragment-title", "$45.00 · North Loom");
        assert.equal(collectionServiceFragmentSaved.url, "https://shop.example/products/service-coat?variant=blue");
        assert.equal(collectionServiceFragmentSaved.title, "Blue Coat — $45.00");
        assert.equal(collectionServiceFragmentSaved.product?.sku, "BLUE");
        assert.equal(collectionServiceFragmentSaved.product?.price, "$45.00");
        assert.equal(collectionServiceFragmentSaved.product?.currency, "USD");

        const bareBlueEncodedAndFragmentSiblingOfferURL = "https://shop.example/products/bare-blue-encoded-sibling";
        await allSites.context.route(bareBlueEncodedAndFragmentSiblingOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } },
              hasVariant: [
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "BLUE",
                  url: bareBlueEncodedAndFragmentSiblingOfferURL,
                  offers: [
                    { "@type": "Offer", url: "?variant=red#reviews", price: "85.00", priceCurrency: "USD" },
                    { "@type": "Offer", url: "?variant=%72ed", price: "86.00", priceCurrency: "USD" },
                  ],
                },
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "RED", url: `${bareBlueEncodedAndFragmentSiblingOfferURL}?variant=red` },
              ],
            })}</script>
<h1 id="bare-blue-encoded-sibling-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(bareBlueEncodedAndFragmentSiblingOfferURL);
        const bareBlueEncodedSiblingSaved = await saveProduct("#bare-blue-encoded-sibling-title", "$45.00 · North Loom");
        assert.equal(bareBlueEncodedSiblingSaved.url, bareBlueEncodedAndFragmentSiblingOfferURL);
        assert.equal(bareBlueEncodedSiblingSaved.title, "Blue Coat — $45.00");
        assert.equal(bareBlueEncodedSiblingSaved.product?.sku, "BLUE");
        assert.equal(bareBlueEncodedSiblingSaved.product?.price, "$45.00");
        assert.equal(bareBlueEncodedSiblingSaved.product?.currency, "USD");

        const shopHashForeignBundleOfferURL = "https://shop.example/shop#/coat";
        const shopHashBundleOffers = Array.from({ length: 2050 }, (_, index) => ({
          "@type": "Offer",
          "@id": `#shop-hash-bundle-${index + 1}`,
          ...(index === 0 ? { url: "/shop" } : {}),
          price: "99.00",
          priceCurrency: "USD",
        }));
        await allSites.context.route("https://shop.example/shop", (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${shopHashForeignBundleOfferURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "Product", name: "Other Bundle", url: "https://shop.example/products/bundle", offers: shopHashBundleOffers },
                { "@type": "WebPage", url: "https://shop.example/products/hat", mainEntity: { "@id": "#hat" } },
                { "@type": "Product", "@id": "#hat", name: "Hat", brand: "North Loom", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="shop-hash-foreign-bundle-title">OG Coat</h1>`,
          }),
        );
        await page.goto(shopHashForeignBundleOfferURL);
        const shopHashForeignBundleSaved = await saveProduct("#shop-hash-foreign-bundle-title", "$45.00 · North Loom");
        assert.equal(shopHashForeignBundleSaved.url, shopHashForeignBundleOfferURL);
        assert.equal(shopHashForeignBundleSaved.title, "OG Coat — $45.00");
        assert.equal(shopHashForeignBundleSaved.product?.sku, undefined);
        assert.equal(shopHashForeignBundleSaved.product?.price, "$45.00");
        assert.equal(shopHashForeignBundleSaved.product?.currency, "USD");

        const reorderedQueryGroupUrlStringURL = "https://shop.example/products/reordered-group-str?region=us&lang=en&variant=blue";
        await allSites.context.route(reorderedQueryGroupUrlStringURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: "https://shop.example/products/reordered-group-str?region=us&lang=en",
              offers: {
                "@type": "Offer",
                price: "45.00",
                priceCurrency: "USD",
                itemOffered: "https://shop.example/products/reordered-group-str?lang=en&region=us",
              },
              hasVariant: [
                { "@type": "Product", "@id": "urn:sku:RED", name: "Red Coat", sku: "RED", url: "https://shop.example/products/reordered-group-str?region=us&lang=en&variant=red" },
                { "@type": "Product", "@id": "urn:sku:BLUE", name: "Blue Coat", sku: "BLUE", url: reorderedQueryGroupUrlStringURL },
              ],
            })}</script>
<h1 id="reordered-query-group-str-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(reorderedQueryGroupUrlStringURL);
        const reorderedQueryGroupStrSaved = await saveProduct("#reordered-query-group-str-title", "$45.00 · North Loom");
        assert.equal(reorderedQueryGroupStrSaved.url, reorderedQueryGroupUrlStringURL);
        assert.equal(reorderedQueryGroupStrSaved.title, "Blue Coat — $45.00");
        assert.equal(reorderedQueryGroupStrSaved.product?.sku, "BLUE");
        assert.equal(reorderedQueryGroupStrSaved.product?.price, "$45.00");
        assert.equal(reorderedQueryGroupStrSaved.product?.currency, "USD");

        const reorderedQueryGroupUrlIdObjURL = "https://shop.example/products/reordered-group-obj?region=us&lang=en&variant=blue";
        await allSites.context.route(reorderedQueryGroupUrlIdObjURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: "https://shop.example/products/reordered-group-obj?region=us&lang=en",
              offers: {
                "@type": "Offer",
                price: "45.00",
                priceCurrency: "USD",
                itemOffered: { "@id": "https://shop.example/products/reordered-group-obj?lang=en&region=us" },
              },
              hasVariant: [
                { "@type": "Product", "@id": "urn:sku:RED", name: "Red Coat", sku: "RED", url: "https://shop.example/products/reordered-group-obj?region=us&lang=en&variant=red" },
                { "@type": "Product", "@id": "urn:sku:BLUE", name: "Blue Coat", sku: "BLUE", url: reorderedQueryGroupUrlIdObjURL },
              ],
            })}</script>
<h1 id="reordered-query-group-obj-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(reorderedQueryGroupUrlIdObjURL);
        const reorderedQueryGroupObjSaved = await saveProduct("#reordered-query-group-obj-title", "$45.00 · North Loom");
        assert.equal(reorderedQueryGroupObjSaved.url, reorderedQueryGroupUrlIdObjURL);
        assert.equal(reorderedQueryGroupObjSaved.title, "Blue Coat — $45.00");
        assert.equal(reorderedQueryGroupObjSaved.product?.sku, "BLUE");
        assert.equal(reorderedQueryGroupObjSaved.product?.price, "$45.00");
        assert.equal(reorderedQueryGroupObjSaved.product?.currency, "USD");

        const shopHashRoutelessOgForeignBundleURL = "https://shop.example/shop-routeless#/coat";
        await allSites.context.route("https://shop.example/shop-routeless", (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="https://shop.example/shop-routeless">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "Product", name: "Other Bundle", url: "https://shop.example/products/bundle", offers: { "@type": "Offer", price: "99.00", priceCurrency: "USD" } },
                { "@type": "WebPage", url: "https://shop.example/products/hat", mainEntity: { "@id": "#hat" } },
                { "@type": "Product", "@id": "#hat", name: "Hat", brand: "North Loom", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="shop-hash-routeless-og-title">OG Coat</h1>`,
          }),
        );
        await page.goto(shopHashRoutelessOgForeignBundleURL);
        const shopHashRoutelessOgSaved = await saveProduct("#shop-hash-routeless-og-title", "$45.00 · North Loom");
        assert.equal(shopHashRoutelessOgSaved.url, shopHashRoutelessOgForeignBundleURL);
        assert.equal(shopHashRoutelessOgSaved.title, "OG Coat — $45.00");
        assert.equal(shopHashRoutelessOgSaved.product?.sku, undefined);
        assert.equal(shopHashRoutelessOgSaved.product?.price, "$45.00");
        assert.equal(shopHashRoutelessOgSaved.product?.currency, "USD");

        const shopHashMepForeignBundleURL = "https://shop.example/shop-mep#/coat";
        await allSites.context.route("https://shop.example/shop-mep", (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>OG Coat</title>
<meta property="og:type" content="product">
<meta property="og:title" content="OG Coat">
<meta property="og:url" content="${shopHashMepForeignBundleURL}">
<meta property="product:brand" content="North Loom">
<meta property="product:price:amount" content="45.00">
<meta property="product:price:currency" content="USD">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "Product", name: "Other Bundle", url: "https://shop.example/products/bundle", mainEntityOfPage: "https://shop.example/shop-mep", offers: { "@type": "Offer", price: "99.00", priceCurrency: "USD" } },
                { "@type": "WebPage", url: "https://shop.example/products/hat", mainEntity: { "@id": "#hat" } },
                { "@type": "Product", "@id": "#hat", name: "Hat", brand: "North Loom", sku: "HAT", offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } },
              ],
            })}</script>
<h1 id="shop-hash-mep-og-title">OG Coat</h1>`,
          }),
        );
        await page.goto(shopHashMepForeignBundleURL);
        const shopHashMepSaved = await saveProduct("#shop-hash-mep-og-title", "$45.00 · North Loom");
        assert.equal(shopHashMepSaved.url, shopHashMepForeignBundleURL);
        assert.equal(shopHashMepSaved.title, "OG Coat — $45.00");
        assert.equal(shopHashMepSaved.product?.sku, undefined);
        assert.equal(shopHashMepSaved.product?.price, "$45.00");
        assert.equal(shopHashMepSaved.product?.currency, "USD");

        const inlineServiceNoBlueIdOfferURL = "https://shop.example/collections/winter/products/inline-service-coat?variant=blue";
        await allSites.context.route(inlineServiceNoBlueIdOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: "https://shop.example/collections/winter/products/inline-service-coat",
              offers: [
                {
                  "@type": "Offer",
                  price: "85.00",
                  priceCurrency: "USD",
                  itemOffered: "https://shop.example/collections/winter/products/inline-service-coat#gift-wrap",
                },
                {
                  "@type": "Offer",
                  price: "86.00",
                  priceCurrency: "USD",
                  itemOffered: { "@id": "https://shop.example/collections/winter/products/inline-service-coat#gift-wrap" },
                },
                {
                  "@type": "Offer",
                  price: "87.00",
                  priceCurrency: "USD",
                  itemOffered: { "@type": "Service", "@id": "https://shop.example/collections/winter/products/inline-service-coat#gift-wrap", name: "Gift Wrap" },
                },
                {
                  "@type": "Offer",
                  price: "45.00",
                  priceCurrency: "USD",
                  itemOffered: "https://shop.example/collections/winter/products/inline-service-coat",
                },
              ],
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/collections/winter/products/inline-service-coat?variant=red" },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: inlineServiceNoBlueIdOfferURL },
              ],
            })}</script>
<h1 id="inline-service-no-id-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(inlineServiceNoBlueIdOfferURL);
        const inlineServiceNoIdSaved = await saveProduct("#inline-service-no-id-title", "$45.00 · North Loom");
        assert.equal(inlineServiceNoIdSaved.url, "https://shop.example/products/inline-service-coat?variant=blue");
        assert.equal(inlineServiceNoIdSaved.title, "Blue Coat — $45.00");
        assert.equal(inlineServiceNoIdSaved.product?.sku, "BLUE");
        assert.equal(inlineServiceNoIdSaved.product?.price, "$45.00");
        assert.equal(inlineServiceNoIdSaved.product?.currency, "USD");

        const serviceUrlPropOfferURL = "https://shop.example/collections/winter/products/service-url-coat?variant=blue";
        await allSites.context.route(serviceUrlPropOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "Service",
                  "@id": "https://shop.example/collections/winter/products/service-url-coat#gift-wrap",
                  name: "Gift Wrap",
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/collections/winter/products/service-url-coat",
                  offers: [
                    {
                      "@type": "Offer",
                      price: "85.00",
                      priceCurrency: "USD",
                      itemOffered: { url: "https://shop.example/collections/winter/products/service-url-coat#gift-wrap" },
                    },
                    {
                      "@type": "Offer",
                      price: "45.00",
                      priceCurrency: "USD",
                      itemOffered: "https://shop.example/collections/winter/products/service-url-coat",
                    },
                  ],
                  hasVariant: [
                    { "@type": "Product", "@id": "urn:sku:RED", name: "Red Coat", sku: "RED", url: "https://shop.example/collections/winter/products/service-url-coat?variant=red" },
                    { "@type": "Product", "@id": "urn:sku:BLUE", name: "Blue Coat", sku: "BLUE", url: serviceUrlPropOfferURL },
                  ],
                },
              ],
            })}</script>
<h1 id="service-url-prop-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(serviceUrlPropOfferURL);
        const serviceUrlPropSaved = await saveProduct("#service-url-prop-title", "$45.00 · North Loom");
        assert.equal(serviceUrlPropSaved.url, "https://shop.example/products/service-url-coat?variant=blue");
        assert.equal(serviceUrlPropSaved.title, "Blue Coat — $45.00");
        assert.equal(serviceUrlPropSaved.product?.sku, "BLUE");
        assert.equal(serviceUrlPropSaved.product?.price, "$45.00");
        assert.equal(serviceUrlPropSaved.product?.currency, "USD");

        const multiTypedCarVariantURL = "https://shop.example/products/multi-typed-car?variant=blue";
        await allSites.context.route(multiTypedCarVariantURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Car</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Car Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": ["Product", "Car"], "@id": "urn:sku:RED", name: "Red Car", sku: "RED", url: "https://shop.example/products/multi-typed-car?variant=red" },
                { "@type": ["Product", "Car"], "@id": "urn:sku:BLUE", name: "Blue Car", sku: "BLUE", url: multiTypedCarVariantURL },
              ],
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@type": "Car", "@id": "urn:sku:RED", sku: "RED" } },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@type": "Car", "@id": "urn:sku:BLUE", sku: "BLUE" } },
              ],
            })}</script>
<h1 id="multi-typed-car-title">Blue Car</h1>`,
          }),
        );
        await page.goto(multiTypedCarVariantURL);
        const multiTypedCarSaved = await saveProduct("#multi-typed-car-title", "$45.00 · North Loom");
        assert.equal(multiTypedCarSaved.url, multiTypedCarVariantURL);
        assert.equal(multiTypedCarSaved.title, "Blue Car — $45.00");
        assert.equal(multiTypedCarSaved.product?.sku, "BLUE");
        assert.equal(multiTypedCarSaved.product?.price, "$45.00");
        assert.equal(multiTypedCarSaved.product?.currency, "USD");

        const canonicalShopHashMainEntityURL = "https://shop.example/shop-canon-me#/coat";
        await allSites.context.route("https://shop.example/shop-canon-me", (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Correct Coat</title>
<link rel="canonical" href="${canonicalShopHashMainEntityURL}">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "WebPage",
              url: canonicalShopHashMainEntityURL,
              mainEntity: {
                "@type": "Product",
                name: "Correct Coat",
                brand: "North Loom",
                mainEntityOfPage: canonicalShopHashMainEntityURL,
                url: "https://shop.example/shop-canon-me",
                offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              },
            })}</script>
<h1 id="canonical-shop-hash-me-title">Correct Coat</h1>`,
          }),
        );
        await page.goto(canonicalShopHashMainEntityURL);
        const canonicalShopHashMeSaved = await saveProduct("#canonical-shop-hash-me-title", "$45.00 · North Loom");
        assert.equal(canonicalShopHashMeSaved.url, canonicalShopHashMainEntityURL);
        assert.equal(canonicalShopHashMeSaved.title, "Correct Coat — $45.00");
        assert.equal(canonicalShopHashMeSaved.product?.price, "$45.00");
        assert.equal(canonicalShopHashMeSaved.product?.currency, "USD");

        const absFragIdCarStrURL = "https://shop.example/products/abs-frag-car-str?variant=blue";
        await allSites.context.route(absFragIdCarStrURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Car</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Car Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": ["Product", "Car"], "@id": "https://shop.example/products/abs-frag-car-str#red", name: "Red Car", sku: "RED", url: "https://shop.example/products/abs-frag-car-str?variant=red" },
                { "@type": ["Product", "Car"], "@id": "https://shop.example/products/abs-frag-car-str#blue", name: "Blue Car", sku: "BLUE", url: absFragIdCarStrURL },
              ],
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: "https://shop.example/products/abs-frag-car-str#red" },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: "https://shop.example/products/abs-frag-car-str#blue" },
              ],
            })}</script>
<h1 id="abs-frag-car-str-title">Blue Car</h1>`,
          }),
        );
        await page.goto(absFragIdCarStrURL);
        const absFragCarStrSaved = await saveProduct("#abs-frag-car-str-title", "$45.00 · North Loom");
        assert.equal(absFragCarStrSaved.url, absFragIdCarStrURL);
        assert.equal(absFragCarStrSaved.title, "Blue Car — $45.00");
        assert.equal(absFragCarStrSaved.product?.sku, "BLUE");
        assert.equal(absFragCarStrSaved.product?.price, "$45.00");
        assert.equal(absFragCarStrSaved.product?.currency, "USD");

        const absFragIdCarObjURL = "https://shop.example/products/abs-frag-car-obj?variant=blue";
        await allSites.context.route(absFragIdCarObjURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Car</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Car Group",
              brand: "North Loom",
              hasVariant: [
                { "@type": ["Product", "Car"], "@id": "https://shop.example/products/abs-frag-car-obj#red", name: "Red Car", sku: "RED", url: "https://shop.example/products/abs-frag-car-obj?variant=red" },
                { "@type": ["Product", "Car"], "@id": "https://shop.example/products/abs-frag-car-obj#blue", name: "Blue Car", sku: "BLUE", url: absFragIdCarObjURL },
              ],
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "https://shop.example/products/abs-frag-car-obj#red" } },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "https://shop.example/products/abs-frag-car-obj#blue" } },
              ],
            })}</script>
<h1 id="abs-frag-car-obj-title">Blue Car</h1>`,
          }),
        );
        await page.goto(absFragIdCarObjURL);
        const absFragCarObjSaved = await saveProduct("#abs-frag-car-obj-title", "$45.00 · North Loom");
        assert.equal(absFragCarObjSaved.url, absFragIdCarObjURL);
        assert.equal(absFragCarObjSaved.title, "Blue Car — $45.00");
        assert.equal(absFragCarObjSaved.product?.sku, "BLUE");
        assert.equal(absFragCarObjSaved.product?.price, "$45.00");
        assert.equal(absFragCarObjSaved.product?.currency, "USD");

        const itemListInlineServiceURL = "https://shop.example/collections/winter/products/itemlist-service-coat?variant=blue";
        await allSites.context.route(itemListInlineServiceURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "ItemList",
                  itemListElement: [
                    {
                      "@type": "ListItem",
                      position: 1,
                      item: {
                        "@type": "Product",
                        name: "Related Gift",
                        url: "https://shop.example/products/related-gift",
                        offers: {
                          "@type": "Offer",
                          price: "15.00",
                          priceCurrency: "USD",
                          itemOffered: { "@type": "Service", "@id": "https://shop.example/collections/winter/products/itemlist-service-coat#gift-wrap", name: "Gift Wrap" },
                        },
                      },
                    },
                  ],
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/collections/winter/products/itemlist-service-coat",
                  offers: [
                    {
                      "@type": "Offer",
                      price: "85.00",
                      priceCurrency: "USD",
                      itemOffered: { url: "https://shop.example/collections/winter/products/itemlist-service-coat#gift-wrap" },
                    },
                    {
                      "@type": "Offer",
                      price: "45.00",
                      priceCurrency: "USD",
                      itemOffered: "https://shop.example/collections/winter/products/itemlist-service-coat",
                    },
                  ],
                  hasVariant: [
                    { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/collections/winter/products/itemlist-service-coat?variant=red" },
                    { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: itemListInlineServiceURL },
                  ],
                },
              ],
            })}</script>
<h1 id="itemlist-service-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(itemListInlineServiceURL);
        const itemListInlineServiceSaved = await saveProduct("#itemlist-service-title", "$45.00 · North Loom");
        assert.equal(itemListInlineServiceSaved.url, "https://shop.example/products/itemlist-service-coat?variant=blue");
        assert.equal(itemListInlineServiceSaved.title, "Blue Coat — $45.00");
        assert.equal(itemListInlineServiceSaved.product?.sku, "BLUE");
        assert.equal(itemListInlineServiceSaved.product?.price, "$45.00");
        assert.equal(itemListInlineServiceSaved.product?.currency, "USD");

        const foreignWpInlineServiceURL = "https://shop.example/collections/winter/products/foreign-wp-service-coat?variant=blue";
        await allSites.context.route(foreignWpInlineServiceURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "WebPage",
                  url: "https://shop.example/products/other",
                  mainEntity: {
                    "@type": "Product",
                    name: "Other Gift",
                    url: "https://shop.example/products/other",
                    offers: {
                      "@type": "Offer",
                      price: "15.00",
                      priceCurrency: "USD",
                      itemOffered: { "@type": "Service", "@id": "https://shop.example/collections/winter/products/foreign-wp-service-coat#gift-wrap", name: "Gift Wrap" },
                    },
                  },
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/collections/winter/products/foreign-wp-service-coat",
                  offers: [
                    {
                      "@type": "Offer",
                      price: "85.00",
                      priceCurrency: "USD",
                      itemOffered: { url: "https://shop.example/collections/winter/products/foreign-wp-service-coat#gift-wrap" },
                    },
                    {
                      "@type": "Offer",
                      price: "45.00",
                      priceCurrency: "USD",
                      itemOffered: "https://shop.example/collections/winter/products/foreign-wp-service-coat",
                    },
                  ],
                  hasVariant: [
                    { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/collections/winter/products/foreign-wp-service-coat?variant=red" },
                    { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: foreignWpInlineServiceURL },
                  ],
                },
              ],
            })}</script>
<h1 id="foreign-wp-service-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(foreignWpInlineServiceURL);
        const foreignWpInlineServiceSaved = await saveProduct("#foreign-wp-service-title", "$45.00 · North Loom");
        assert.equal(foreignWpInlineServiceSaved.url, "https://shop.example/products/foreign-wp-service-coat?variant=blue");
        assert.equal(foreignWpInlineServiceSaved.title, "Blue Coat — $45.00");
        assert.equal(foreignWpInlineServiceSaved.product?.sku, "BLUE");
        assert.equal(foreignWpInlineServiceSaved.product?.price, "$45.00");
        assert.equal(foreignWpInlineServiceSaved.product?.currency, "USD");

        const topLevelServiceUrlOnlyURL = "https://shop.example/collections/winter/products/service-url-only?variant=blue";
        await allSites.context.route(topLevelServiceUrlOnlyURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "Service",
                  url: "https://shop.example/collections/winter/products/service-url-only#gift-wrap",
                  name: "Gift Wrap",
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/collections/winter/products/service-url-only",
                  offers: [
                    {
                      "@type": "Offer",
                      price: "85.00",
                      priceCurrency: "USD",
                      itemOffered: { url: "https://shop.example/collections/winter/products/service-url-only#gift-wrap" },
                    },
                    {
                      "@type": "Offer",
                      price: "45.00",
                      priceCurrency: "USD",
                      itemOffered: "https://shop.example/collections/winter/products/service-url-only",
                    },
                  ],
                  hasVariant: [
                    { "@type": "Product", "@id": "urn:sku:RED", name: "Red Coat", sku: "RED", url: "https://shop.example/collections/winter/products/service-url-only?variant=red" },
                    { "@type": "Product", "@id": "urn:sku:BLUE", name: "Blue Coat", sku: "BLUE", url: topLevelServiceUrlOnlyURL },
                  ],
                },
              ],
            })}</script>
<h1 id="top-level-service-url-only-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(topLevelServiceUrlOnlyURL);
        const topLevelServiceUrlOnlySaved = await saveProduct("#top-level-service-url-only-title", "$45.00 · North Loom");
        assert.equal(topLevelServiceUrlOnlySaved.url, "https://shop.example/products/service-url-only?variant=blue");
        assert.equal(topLevelServiceUrlOnlySaved.title, "Blue Coat — $45.00");
        assert.equal(topLevelServiceUrlOnlySaved.product?.sku, "BLUE");
        assert.equal(topLevelServiceUrlOnlySaved.product?.price, "$45.00");
        assert.equal(topLevelServiceUrlOnlySaved.product?.currency, "USD");

        const serviceEquivUrlSpellingsURL = "https://shop.example/collections/winter/products/service-equiv?variant=blue";
        await allSites.context.route(serviceEquivUrlSpellingsURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "Service",
                  "@id": "https://shop.example/collections/winter/products/service-equiv?region=us&lang=en#gift-wrap",
                  name: "Gift Wrap 1",
                },
                {
                  "@type": "Service",
                  "@id": "https://shop.example/collections/winter/products/service-equiv#gift-wrap-2",
                  name: "Gift Wrap 2",
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/collections/winter/products/service-equiv",
                  offers: [
                    {
                      "@type": "Offer",
                      price: "85.00",
                      priceCurrency: "USD",
                      itemOffered: { url: "https://shop.example/products/service-equiv?lang=en&region=us#gift-wrap" },
                    },
                    {
                      "@type": "Offer",
                      price: "86.00",
                      priceCurrency: "USD",
                      itemOffered: { url: "https://shop.example/products/service-equiv?ref=store#gift-wrap-2" },
                    },
                    {
                      "@type": "Offer",
                      price: "45.00",
                      priceCurrency: "USD",
                      itemOffered: "https://shop.example/collections/winter/products/service-equiv",
                    },
                  ],
                  hasVariant: [
                    { "@type": "Product", "@id": "urn:sku:RED", name: "Red Coat", sku: "RED", url: "https://shop.example/collections/winter/products/service-equiv?variant=red" },
                    { "@type": "Product", "@id": "urn:sku:BLUE", name: "Blue Coat", sku: "BLUE", url: serviceEquivUrlSpellingsURL },
                  ],
                },
              ],
            })}</script>
<h1 id="service-equiv-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(serviceEquivUrlSpellingsURL);
        const serviceEquivSaved = await saveProduct("#service-equiv-title", "$45.00 · North Loom");
        assert.equal(serviceEquivSaved.url, "https://shop.example/products/service-equiv?variant=blue");
        assert.equal(serviceEquivSaved.title, "Blue Coat — $45.00");
        assert.equal(serviceEquivSaved.product?.sku, "BLUE");
        assert.equal(serviceEquivSaved.product?.price, "$45.00");
        assert.equal(serviceEquivSaved.product?.currency, "USD");

        const urllessWebPageShellOrder1URL = "https://shop.example/shop-urlless-wp-1#/coat";
        const urllessWebPageShellOrder2URL = "https://shop.example/shop-urlless-wp-2#/coat";
        for (const [pageURL, reverseOrder] of [
          [urllessWebPageShellOrder1URL, false],
          [urllessWebPageShellOrder2URL, true],
        ]) {
          const baseURL = pageURL.split("#")[0];
          const webPageNode = {
            "@type": "WebPage",
            mainEntity: {
              "@type": "Product",
              name: "Shell bundle",
              brand: "North Loom",
              url: baseURL,
              offers: { "@type": "Offer", price: "99.00", priceCurrency: "USD" },
            },
          };
          const routedProductNode = {
            "@type": "Product",
            name: "Correct Coat",
            brand: "North Loom",
            url: pageURL,
            offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
          };
          const graph = reverseOrder ? [routedProductNode, webPageNode] : [webPageNode, routedProductNode];
          await allSites.context.route(baseURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Correct Coat</title>
<link rel="canonical" href="${pageURL}">
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@graph": graph,
              })}</script>
<h1 id="urlless-wp-shell-title">Correct Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const urllessWpSaved = await saveProduct("#urlless-wp-shell-title", "$45.00 · North Loom");
          assert.equal(urllessWpSaved.url, pageURL);
          assert.equal(urllessWpSaved.title, "Correct Coat — $45.00");
          assert.equal(urllessWpSaved.product?.price, "$45.00");
          assert.equal(urllessWpSaved.product?.currency, "USD");
        }

        const urllessWebPageNoCanonURL = "https://shop.example/shop-urlless-wp-nocanon#/coat";
        await allSites.context.route("https://shop.example/shop-urlless-wp-nocanon", (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Correct Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "WebPage",
                  mainEntity: {
                    "@type": "Product",
                    name: "Shell bundle",
                    brand: "North Loom",
                    url: "https://shop.example/p/shell-bundle",
                    offers: { "@type": "Offer", price: "99.00", priceCurrency: "USD" },
                  },
                },
                {
                  "@type": "Product",
                  name: "Correct Coat",
                  brand: "North Loom",
                  url: urllessWebPageNoCanonURL,
                  offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                },
              ],
            })}</script>
<h1 id="urlless-wp-nocanon-title">Correct Coat</h1>`,
          }),
        );
        await page.goto(urllessWebPageNoCanonURL);
        const urllessWpNoCanonSaved = await saveProduct("#urlless-wp-nocanon-title", "$45.00 · North Loom");
        assert.equal(urllessWpNoCanonSaved.url, urllessWebPageNoCanonURL);
        assert.equal(urllessWpNoCanonSaved.title, "Correct Coat — $45.00");
        assert.equal(urllessWpNoCanonSaved.product?.price, "$45.00");
        assert.equal(urllessWpNoCanonSaved.product?.currency, "USD");

        const serviceMepBlueUrlURL = "https://shop.example/products/service-mep?variant=blue";
        await allSites.context.route(serviceMepBlueUrlURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "Service",
                  "@id": "#gift-wrap",
                  mainEntityOfPage: serviceMepBlueUrlURL,
                  name: "Gift Wrap",
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/products/service-mep",
                  offers: [
                    {
                      "@type": "Offer",
                      price: "85.00",
                      priceCurrency: "USD",
                      itemOffered: "#gift-wrap",
                    },
                    {
                      "@type": "Offer",
                      price: "45.00",
                      priceCurrency: "USD",
                      itemOffered: { url: serviceMepBlueUrlURL },
                    },
                  ],
                  hasVariant: [
                    { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/service-mep?variant=red" },
                    { "@type": "Product", name: "Blue Coat", sku: "BLUE", mainEntityOfPage: serviceMepBlueUrlURL },
                  ],
                },
              ],
            })}</script>
<h1 id="service-mep-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(serviceMepBlueUrlURL);
        const serviceMepSaved = await saveProduct("#service-mep-title", "$45.00 · North Loom");
        assert.equal(serviceMepSaved.url, serviceMepBlueUrlURL);
        assert.equal(serviceMepSaved.title, "Blue Coat — $45.00");
        assert.equal(serviceMepSaved.product?.sku, "BLUE");
        assert.equal(serviceMepSaved.product?.price, "$45.00");
        assert.equal(serviceMepSaved.product?.currency, "USD");

        const itemListOwnIdOfferURL = "https://shop.example/products/itemlist-id-offer?variant=blue";
        await allSites.context.route(itemListOwnIdOfferURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "ItemList",
                  "@id": "https://shop.example/products/itemlist-id-offer#list",
                  itemListElement: [],
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/products/itemlist-id-offer",
                  offers: [
                    {
                      "@type": "Offer",
                      price: "85.00",
                      priceCurrency: "USD",
                      itemOffered: { url: "https://shop.example/products/itemlist-id-offer#list" },
                    },
                    {
                      "@type": "Offer",
                      price: "45.00",
                      priceCurrency: "USD",
                      itemOffered: "https://shop.example/products/itemlist-id-offer",
                    },
                  ],
                  hasVariant: [
                    { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/itemlist-id-offer?variant=red" },
                    { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: itemListOwnIdOfferURL },
                  ],
                },
              ],
            })}</script>
<h1 id="itemlist-own-id-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(itemListOwnIdOfferURL);
        const itemListOwnIdSaved = await saveProduct("#itemlist-own-id-title", "$45.00 · North Loom");
        assert.equal(itemListOwnIdSaved.url, itemListOwnIdOfferURL);
        assert.equal(itemListOwnIdSaved.title, "Blue Coat — $45.00");
        assert.equal(itemListOwnIdSaved.product?.sku, "BLUE");
        assert.equal(itemListOwnIdSaved.product?.price, "$45.00");
        assert.equal(itemListOwnIdSaved.product?.currency, "USD");

        const isRelatedToItemListServiceURL = "https://shop.example/products/related-itemlist-service?variant=blue";
        await allSites.context.route(isRelatedToItemListServiceURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "ItemList",
                  itemListElement: [
                    {
                      "@type": "ListItem",
                      position: 1,
                      item: {
                        "@type": "Product",
                        name: "Related Coat",
                        isRelatedTo: { "@type": "Service", "@id": "#gift-wrap", name: "Gift Wrap" },
                      },
                    },
                  ],
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/products/related-itemlist-service",
                  offers: [
                    { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: "#gift-wrap" },
                    {
                      "@type": "Offer",
                      price: "45.00",
                      priceCurrency: "USD",
                      itemOffered: "https://shop.example/products/related-itemlist-service",
                    },
                  ],
                  hasVariant: [
                    { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/related-itemlist-service?variant=red" },
                    { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: isRelatedToItemListServiceURL },
                  ],
                },
              ],
            })}</script>
<h1 id="related-itemlist-service-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(isRelatedToItemListServiceURL);
        const relatedItemListSaved = await saveProduct("#related-itemlist-service-title", "$45.00 · North Loom");
        assert.equal(relatedItemListSaved.url, isRelatedToItemListServiceURL);
        assert.equal(relatedItemListSaved.title, "Blue Coat — $45.00");
        assert.equal(relatedItemListSaved.product?.sku, "BLUE");
        assert.equal(relatedItemListSaved.product?.price, "$45.00");
        assert.equal(relatedItemListSaved.product?.currency, "USD");

        const isRelatedToForeignWpServiceURL = "https://shop.example/products/related-foreign-wp-service?variant=blue";
        await allSites.context.route(isRelatedToForeignWpServiceURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "WebPage",
                  url: "https://shop.example/products/other",
                  mainEntity: {
                    "@type": "Product",
                    name: "Other Coat",
                    isRelatedTo: { "@type": "Service", "@id": "#gift-wrap", name: "Gift Wrap" },
                  },
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/products/related-foreign-wp-service",
                  offers: [
                    { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: "#gift-wrap" },
                    {
                      "@type": "Offer",
                      price: "45.00",
                      priceCurrency: "USD",
                      itemOffered: "https://shop.example/products/related-foreign-wp-service",
                    },
                  ],
                  hasVariant: [
                    { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/related-foreign-wp-service?variant=red" },
                    { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: isRelatedToForeignWpServiceURL },
                  ],
                },
              ],
            })}</script>
<h1 id="related-foreign-wp-service-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(isRelatedToForeignWpServiceURL);
        const relatedForeignWpSaved = await saveProduct("#related-foreign-wp-service-title", "$45.00 · North Loom");
        assert.equal(relatedForeignWpSaved.url, isRelatedToForeignWpServiceURL);
        assert.equal(relatedForeignWpSaved.title, "Blue Coat — $45.00");
        assert.equal(relatedForeignWpSaved.product?.sku, "BLUE");
        assert.equal(relatedForeignWpSaved.product?.price, "$45.00");
        assert.equal(relatedForeignWpSaved.product?.currency, "USD");

        const serviceUrlArrayURL = "https://shop.example/products/service-url-array?variant=blue";
        await allSites.context.route(serviceUrlArrayURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "Service",
                  name: "Gift Wrap",
                  url: [
                    "https://shop.example/services/wrap-overview",
                    "https://shop.example/products/service-url-array#gift-wrap",
                  ],
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/products/service-url-array",
                  offers: [
                    {
                      "@type": "Offer",
                      price: "85.00",
                      priceCurrency: "USD",
                      itemOffered: { url: "https://shop.example/products/service-url-array#gift-wrap" },
                    },
                    {
                      "@type": "Offer",
                      price: "45.00",
                      priceCurrency: "USD",
                      itemOffered: "https://shop.example/products/service-url-array",
                    },
                  ],
                  hasVariant: [
                    { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/service-url-array?variant=red" },
                    { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: serviceUrlArrayURL },
                  ],
                },
              ],
            })}</script>
<h1 id="service-url-array-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(serviceUrlArrayURL);
        const serviceUrlArraySaved = await saveProduct("#service-url-array-title", "$45.00 · North Loom");
        assert.equal(serviceUrlArraySaved.url, serviceUrlArrayURL);
        assert.equal(serviceUrlArraySaved.title, "Blue Coat — $45.00");
        assert.equal(serviceUrlArraySaved.product?.sku, "BLUE");
        assert.equal(serviceUrlArraySaved.product?.price, "$45.00");
        assert.equal(serviceUrlArraySaved.product?.currency, "USD");

        const nonProductBudgetExhaustedURL = "https://shop.example/products/non-product-budget?variant=blue";
        const budgetExhaustedPayload = JSON.stringify({
          "@context": "https://schema.org",
          "@graph": [
            {
              "@type": "WebPage",
              url: "https://shop.example/products/other",
              mainEntity: {
                "@type": "Product",
                name: "Other Coat",
                offers: {
                  "@type": "Offer",
                  price: "10.00",
                  priceCurrency: "USD",
                  itemOffered: [
                    ...Array.from({ length: 16384 }, () => ({})),
                    { "@type": "Service", "@id": "#gift-wrap", name: "Gift Wrap" },
                  ],
                },
              },
            },
            {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: "https://shop.example/products/non-product-budget",
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "#gift-wrap" } },
                {
                  "@type": "Offer",
                  price: "45.00",
                  priceCurrency: "USD",
                  itemOffered: "https://shop.example/products/non-product-budget",
                },
              ],
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/non-product-budget?variant=red" },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: nonProductBudgetExhaustedURL },
              ],
            },
          ],
        });
        assert.ok(Buffer.byteLength(budgetExhaustedPayload, "utf8") < 262_144);
        await allSites.context.route(nonProductBudgetExhaustedURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${budgetExhaustedPayload}</script>
<h1 id="non-product-budget-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(nonProductBudgetExhaustedURL);
        const nonProductBudgetSaved = await saveProduct("#non-product-budget-title", "$45.00 · North Loom");
        assert.equal(nonProductBudgetSaved.url, nonProductBudgetExhaustedURL);
        assert.equal(nonProductBudgetSaved.title, "Blue Coat — $45.00");
        assert.equal(nonProductBudgetSaved.product?.sku, "BLUE");
        assert.equal(nonProductBudgetSaved.product?.price, "$45.00");
        assert.equal(nonProductBudgetSaved.product?.currency, "USD");

        const urllessWebPageOfferRoutedCanonURL = "https://shop.example/shop-urlless-wp-offer-canon#/coat";
        await allSites.context.route("https://shop.example/shop-urlless-wp-offer-canon", (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Correct Coat</title>
<link rel="canonical" href="${urllessWebPageOfferRoutedCanonURL}">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "WebPage",
              mainEntity: {
                "@type": "Product",
                name: "Correct Coat",
                brand: "North Loom",
                url: "https://shop.example/shop-urlless-wp-offer-canon",
                offers: {
                  "@type": "Offer",
                  url: urllessWebPageOfferRoutedCanonURL,
                  price: "45.00",
                  priceCurrency: "USD",
                },
              },
            })}</script>
<h1 id="urlless-wp-offer-canon-title">Correct Coat</h1>`,
          }),
        );
        await page.goto(urllessWebPageOfferRoutedCanonURL);
        const urllessWpOfferCanonSaved = await saveProduct("#urlless-wp-offer-canon-title", "$45.00 · North Loom");
        assert.equal(urllessWpOfferCanonSaved.url, urllessWebPageOfferRoutedCanonURL);
        assert.equal(urllessWpOfferCanonSaved.title, "Correct Coat — $45.00");
        assert.equal(urllessWpOfferCanonSaved.product?.price, "$45.00");
        assert.equal(urllessWpOfferCanonSaved.product?.currency, "USD");

        for (const [slug, extraPlacement] of [
          ["itemlist", (pageURL) => [{ "@type": "ItemList", "@id": "#list", url: pageURL, itemListElement: [] }]],
          ["brand", () => []],
          ["service", () => []],
        ]) {
          const pageURL = `https://shop.example/products/shared-url-${slug}?variant=blue`;
          const baseURL = `https://shop.example/products/shared-url-${slug}`;
          const nonProductId = slug === "itemlist" ? "#list" : (slug === "brand" ? "#brand" : "#svc");
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@graph": [
                  ...extraPlacement(pageURL),
                  {
                    "@type": "ProductGroup",
                    name: "Coat Group",
                    brand: slug === "brand"
                      ? { "@type": "Brand", "@id": "#brand", name: "North Loom", url: pageURL }
                      : "North Loom",
                    url: baseURL,
                    ...(slug === "service"
                      ? { isRelatedTo: { "@type": "Service", "@id": "#svc", name: "Gift Wrap", url: pageURL } }
                      : {}),
                    offers: [
                      { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": nonProductId } },
                      {
                        "@type": "Offer",
                        price: "45.00",
                        priceCurrency: "USD",
                        itemOffered: { "@type": "Product", "@id": "#blue", sku: "BLUE", url: pageURL },
                      },
                    ],
                    hasVariant: [
                      { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "RED", url: `${baseURL}?variant=red` },
                      { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "BLUE", url: pageURL },
                    ],
                  },
                ],
              })}</script>
<h1 id="shared-url-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const sharedSaved = await saveProduct(`#shared-url-${slug}-title`, "$45.00 · North Loom");
          assert.equal(sharedSaved.url, pageURL);
          assert.equal(sharedSaved.title, "Blue Coat — $45.00");
          assert.equal(sharedSaved.product?.sku, "BLUE");
          assert.equal(sharedSaved.product?.price, "$45.00");
          assert.equal(sharedSaved.product?.currency, "USD");
        }

        for (const [slug, reverseOrder, shellHasLangParam] of [
          ["1", false, false],
          ["2", true, false],
          ["3", false, true],
        ]) {
          const pageURL = `https://shop.example/shop-lang-hash-${slug}?lang=en#/coat`;
          const routeURL = `https://shop.example/shop-lang-hash-${slug}?lang=en`;
          const shellURL = shellHasLangParam
            ? `https://shop.example/shop-lang-hash-${slug}?lang=en`
            : `https://shop.example/shop-lang-hash-${slug}`;
          const webPageNode = {
            "@type": "WebPage",
            mainEntity: {
              "@type": "Product",
              name: "Shell bundle",
              brand: "North Loom",
              url: shellURL,
              offers: { "@type": "Offer", price: "99.00", priceCurrency: "USD" },
            },
          };
          const routedProductNode = {
            "@type": "Product",
            name: "Correct Coat",
            brand: "North Loom",
            url: `https://shop.example/shop-lang-hash-${slug}#/coat`,
            offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
          };
          const graph = reverseOrder ? [routedProductNode, webPageNode] : [webPageNode, routedProductNode];
          await allSites.context.route(routeURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Correct Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@graph": graph,
              })}</script>
<h1 id="lang-hash-${slug}-title">Correct Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const langHashSaved = await saveProduct(`#lang-hash-${slug}-title`, "$45.00 · North Loom");
          assert.equal(langHashSaved.title, "Correct Coat — $45.00");
          assert.equal(langHashSaved.product?.price, "$45.00");
          assert.equal(langHashSaved.product?.currency, "USD");
        }

        const serviceUrlArray17URL = "https://shop.example/products/service-url-array-17?variant=blue";
        const service17Payload = JSON.stringify({
          "@context": "https://schema.org",
          "@graph": [
            {
              "@type": "Service",
              name: "Gift Wrap",
              url: [
                ...Array.from({ length: 16 }, (_, idx) => `https://shop.example/services/wrap-${idx}`),
                "https://shop.example/products/service-url-array-17#gift-wrap",
              ],
            },
            {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: "https://shop.example/products/service-url-array-17",
              offers: [
                {
                  "@type": "Offer",
                  price: "85.00",
                  priceCurrency: "USD",
                  itemOffered: { url: "https://shop.example/products/service-url-array-17#gift-wrap" },
                },
                {
                  "@type": "Offer",
                  price: "45.00",
                  priceCurrency: "USD",
                  itemOffered: "https://shop.example/products/service-url-array-17",
                },
              ],
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/service-url-array-17?variant=red" },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: serviceUrlArray17URL },
              ],
            },
          ],
        });
        assert.ok(Buffer.byteLength(service17Payload, "utf8") < 262_144);
        await allSites.context.route(serviceUrlArray17URL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${service17Payload}</script>
<h1 id="service-url-17-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(serviceUrlArray17URL);
        const service17Saved = await saveProduct("#service-url-17-title", "$45.00 · North Loom");
        assert.equal(service17Saved.url, serviceUrlArray17URL);
        assert.equal(service17Saved.title, "Blue Coat — $45.00");
        assert.equal(service17Saved.product?.sku, "BLUE");
        assert.equal(service17Saved.product?.price, "$45.00");
        assert.equal(service17Saved.product?.currency, "USD");

        for (const [slug, isTopLevelOffer] of [
          ["owned", false],
          ["top", true],
        ]) {
          const pageURL = `https://shop.example/products/includes-obj-${slug}?variant=blue`;
          const baseURL = `https://shop.example/products/includes-obj-${slug}`;
          const includesOffer = {
            "@type": "Offer",
            price: "99.00",
            priceCurrency: "USD",
            url: `${baseURL}?variant=red`,
            includesObject: {
              "@type": "TypeAndQuantityNode",
              amountOfThisGood: 1,
              typeOfGood: { "@type": "Service", "@id": "#gift-wrap", name: "Gift Wrap" },
            },
          };
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@graph": [
                  ...(isTopLevelOffer ? [includesOffer] : []),
                  {
                    "@type": "ProductGroup",
                    name: "Coat Group",
                    brand: "North Loom",
                    url: baseURL,
                    offers: [
                      ...(isTopLevelOffer ? [] : [includesOffer]),
                      { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: "#gift-wrap" },
                      { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: baseURL },
                    ],
                    hasVariant: [
                      {
                        "@type": "Product",
                        name: "Red Coat",
                        sku: "RED",
                        url: `${baseURL}?variant=red`,
                      },
                      { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: pageURL },
                    ],
                  },
                ],
              })}</script>
<h1 id="includes-obj-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const includesObjSaved = await saveProduct(`#includes-obj-${slug}-title`, "$45.00 · North Loom");
          assert.equal(includesObjSaved.url, pageURL);
          assert.equal(includesObjSaved.title, "Blue Coat — $45.00");
          assert.equal(includesObjSaved.product?.sku, "BLUE");
          assert.equal(includesObjSaved.product?.price, "$45.00");
          assert.equal(includesObjSaved.product?.currency, "USD");
        }

        const nonProductBudgetMepBypassURL = "https://shop.example/products/non-product-budget-mep?variant=blue";
        const budgetMepPayload = JSON.stringify({
          "@context": "https://schema.org",
          "@graph": [
            {
              "@type": "WebPage",
              url: "https://shop.example/products/other",
              mainEntity: {
                "@type": "Product",
                name: "Other Coat",
                offers: {
                  "@type": "Offer",
                  price: "10.00",
                  priceCurrency: "USD",
                  itemOffered: [
                    ...Array.from({ length: 16384 }, () => ({})),
                    { "@type": "Service", "@id": "#gift-wrap", name: "Gift Wrap" },
                  ],
                },
              },
            },
            {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: "https://shop.example/products/non-product-budget-mep",
              offers: [
                {
                  "@type": "Offer",
                  price: "85.00",
                  priceCurrency: "USD",
                  itemOffered: { "@id": "#gift-wrap", mainEntityOfPage: nonProductBudgetMepBypassURL },
                },
                {
                  "@type": "Offer",
                  price: "45.00",
                  priceCurrency: "USD",
                  itemOffered: "https://shop.example/products/non-product-budget-mep",
                },
              ],
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/non-product-budget-mep?variant=red" },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: nonProductBudgetMepBypassURL },
              ],
            },
          ],
        });
        assert.ok(Buffer.byteLength(budgetMepPayload, "utf8") < 262_144);
        await allSites.context.route(nonProductBudgetMepBypassURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${budgetMepPayload}</script>
<h1 id="non-product-budget-mep-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(nonProductBudgetMepBypassURL);
        const nonProductBudgetMepSaved = await saveProduct("#non-product-budget-mep-title", "$45.00 · North Loom");
        assert.equal(nonProductBudgetMepSaved.url, nonProductBudgetMepBypassURL);
        assert.equal(nonProductBudgetMepSaved.title, "Blue Coat — $45.00");
        assert.equal(nonProductBudgetMepSaved.product?.sku, "BLUE");
        assert.equal(nonProductBudgetMepSaved.product?.price, "$45.00");
        assert.equal(nonProductBudgetMepSaved.product?.currency, "USD");

        for (const [slug, reverseOrder] of [
          ["1", false],
          ["2", true],
        ]) {
          const pageURL = `https://shop.example/shop-offer-hash-${slug}?lang=en#/coat`;
          const routeURL = `https://shop.example/shop-offer-hash-${slug}?lang=en`;
          const queryOffer = {
            "@type": "Offer",
            price: "85.00",
            priceCurrency: "USD",
            url: `https://shop.example/shop-offer-hash-${slug}?lang=en`,
          };
          const hashOffer = {
            "@type": "Offer",
            price: "45.00",
            priceCurrency: "USD",
            url: `https://shop.example/shop-offer-hash-${slug}#/coat`,
          };
          await allSites.context.route(routeURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Correct Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "WebPage",
                mainEntity: {
                  "@type": "Product",
                  name: "Correct Coat",
                  brand: "North Loom",
                  url: `https://shop.example/shop-offer-hash-${slug}`,
                  offers: reverseOrder ? [hashOffer, queryOffer] : [queryOffer, hashOffer],
                },
              })}</script>
<h1 id="offer-hash-${slug}-title">Correct Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const offerHashSaved = await saveProduct(`#offer-hash-${slug}-title`, "$45.00 · North Loom");
          assert.equal(offerHashSaved.title, "Correct Coat — $45.00");
          assert.equal(offerHashSaved.product?.price, "$45.00");
          assert.equal(offerHashSaved.product?.currency, "USD");
        }

        const serviceIdEqualsBlueUrlURL = "https://shop.example/products/service-id-blue-url?variant=blue";
        await allSites.context.route(serviceIdEqualsBlueUrlURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "Service",
                  "@id": serviceIdEqualsBlueUrlURL,
                  url: "https://shop.example/services/gift-wrap",
                  name: "Gift Wrap",
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/products/service-id-blue-url",
                  offers: [
                    { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": serviceIdEqualsBlueUrlURL } },
                    { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { sku: "BLUE" } },
                  ],
                  hasVariant: [
                    { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "RED", url: "https://shop.example/products/service-id-blue-url?variant=red" },
                    { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "BLUE", url: serviceIdEqualsBlueUrlURL },
                  ],
                },
              ],
            })}</script>
<h1 id="service-id-blue-url-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(serviceIdEqualsBlueUrlURL);
        const serviceIdBlueUrlSaved = await saveProduct("#service-id-blue-url-title", "$45.00 · North Loom");
        assert.equal(serviceIdBlueUrlSaved.url, serviceIdEqualsBlueUrlURL);
        assert.equal(serviceIdBlueUrlSaved.title, "Blue Coat — $45.00");
        assert.equal(serviceIdBlueUrlSaved.product?.sku, "BLUE");
        assert.equal(serviceIdBlueUrlSaved.product?.price, "$45.00");
        assert.equal(serviceIdBlueUrlSaved.product?.currency, "USD");

        const skuWithServiceUrlURL = "https://shop.example/products/sku-service-url?variant=blue";
        await allSites.context.route(skuWithServiceUrlURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "Service",
                  name: "Gift Wrap",
                  url: "https://shop.example/products/sku-service-url?gift=wrap",
                },
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/products/sku-service-url",
                  offers: [
                    {
                      "@type": "Offer",
                      price: "85.00",
                      priceCurrency: "USD",
                      itemOffered: { sku: "BLUE", url: "https://shop.example/products/sku-service-url?gift=wrap" },
                    },
                    { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { sku: "BLUE" } },
                  ],
                  hasVariant: [
                    { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/sku-service-url?variant=red" },
                    { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: skuWithServiceUrlURL },
                  ],
                },
              ],
            })}</script>
<h1 id="sku-service-url-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(skuWithServiceUrlURL);
        const skuServiceUrlSaved = await saveProduct("#sku-service-url-title", "$45.00 · North Loom");
        assert.equal(skuServiceUrlSaved.url, skuWithServiceUrlURL);
        assert.equal(skuServiceUrlSaved.title, "Blue Coat — $45.00");
        assert.equal(skuServiceUrlSaved.product?.sku, "BLUE");
        assert.equal(skuServiceUrlSaved.product?.price, "$45.00");
        assert.equal(skuServiceUrlSaved.product?.currency, "USD");

        for (const [slug, reverseArray] of [
          ["1", false],
          ["2", true],
        ]) {
          const baseURL = `https://shop.example/products/offered-url-array-${slug}`;
          const redURL = `${baseURL}?variant=red`;
          const pageURL = `${baseURL}?variant=blue`;
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: baseURL,
                offers: [
                  {
                    "@type": "Offer",
                    price: "85.00",
                    priceCurrency: "USD",
                    itemOffered: { url: reverseArray ? [redURL, baseURL] : [baseURL, redURL] },
                  },
                  { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: baseURL },
                ],
                hasVariant: [
                  { "@type": "Product", name: "Red Coat", sku: "RED", url: redURL },
                  { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: pageURL },
                ],
              })}</script>
<h1 id="offered-url-array-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const offeredUrlArraySaved = await saveProduct(`#offered-url-array-${slug}-title`, "$45.00 · North Loom");
          assert.equal(offeredUrlArraySaved.url, pageURL);
          assert.equal(offeredUrlArraySaved.title, "Blue Coat — $45.00");
          assert.equal(offeredUrlArraySaved.product?.sku, "BLUE");
          assert.equal(offeredUrlArraySaved.product?.price, "$45.00");
          assert.equal(offeredUrlArraySaved.product?.currency, "USD");
        }

        const nonProductBudgetUrlOnlyServiceURL = "https://shop.example/products/non-product-budget-url?variant=blue";
        const budgetUrlOnlyPayload = JSON.stringify({
          "@context": "https://schema.org",
          "@graph": [
            {
              "@type": "WebPage",
              url: "https://shop.example/products/other",
              mainEntity: {
                "@type": "Product",
                name: "Other Coat",
                offers: {
                  "@type": "Offer",
                  price: "10.00",
                  priceCurrency: "USD",
                  itemOffered: [
                    ...Array.from({ length: 16384 }, () => ({})),
                    {
                      "@type": "Service",
                      url: "https://shop.example/products/non-product-budget-url?gift=wrap",
                      name: "Gift Wrap",
                    },
                  ],
                },
              },
            },
            {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: "https://shop.example/products/non-product-budget-url",
              offers: [
                {
                  "@type": "Offer",
                  price: "85.00",
                  priceCurrency: "USD",
                  itemOffered: { url: "https://shop.example/products/non-product-budget-url?gift=wrap" },
                },
                {
                  "@type": "Offer",
                  price: "45.00",
                  priceCurrency: "USD",
                  itemOffered: "https://shop.example/products/non-product-budget-url",
                },
              ],
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/non-product-budget-url?variant=red" },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: nonProductBudgetUrlOnlyServiceURL },
              ],
            },
          ],
        });
        assert.ok(Buffer.byteLength(budgetUrlOnlyPayload, "utf8") < 262_144);
        await allSites.context.route(nonProductBudgetUrlOnlyServiceURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${budgetUrlOnlyPayload}</script>
<h1 id="non-product-budget-url-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(nonProductBudgetUrlOnlyServiceURL);
        const nonProductBudgetUrlSaved = await saveProduct("#non-product-budget-url-title", "$45.00 · North Loom");
        assert.equal(nonProductBudgetUrlSaved.url, nonProductBudgetUrlOnlyServiceURL);
        assert.equal(nonProductBudgetUrlSaved.title, "Blue Coat — $45.00");
        assert.equal(nonProductBudgetUrlSaved.product?.sku, "BLUE");
        assert.equal(nonProductBudgetUrlSaved.product?.price, "$45.00");
        assert.equal(nonProductBudgetUrlSaved.product?.currency, "USD");

        const redAliasPosition257URL = "https://shop.example/products/red-alias-257?variant=blue";
        const redAliasBase = "https://shop.example/products/red-alias-257";
        const redAlias257 = `${redAliasBase}?edition=red-special-257`;
        const redAliasPayload = JSON.stringify({
          "@context": "https://schema.org",
          "@type": "ProductGroup",
          name: "Coat Group",
          brand: "North Loom",
          url: redAliasBase,
          offers: [
            { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { url: redAlias257 } },
            { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: redAliasBase },
          ],
          hasVariant: [
            {
              "@type": "Product",
              name: "Red Coat",
              sku: "RED",
              url: [
                `${redAliasBase}?variant=red`,
                ...Array.from({ length: 255 }, (_, index) => `${redAliasBase}?variant=red&step=${index}`),
                redAlias257,
              ],
            },
            { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: redAliasPosition257URL },
          ],
        });
        assert.ok(Buffer.byteLength(redAliasPayload, "utf8") < 262_144);
        await allSites.context.route(redAliasPosition257URL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${redAliasPayload}</script>
<h1 id="red-alias-257-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(redAliasPosition257URL);
        const redAlias257Saved = await saveProduct("#red-alias-257-title", "$45.00 · North Loom");
        assert.equal(redAlias257Saved.url, redAliasPosition257URL);
        assert.equal(redAlias257Saved.title, "Blue Coat — $45.00");
        assert.equal(redAlias257Saved.product?.sku, "BLUE");
        assert.equal(redAlias257Saved.product?.price, "$45.00");
        assert.equal(redAlias257Saved.product?.currency, "USD");

        const blueAliasPosition513URL = "https://shop.example/products/blue-alias-513?variant=blue";
        const blueAliasBase = "https://shop.example/products/blue-alias-513";
        const sharedBlueServiceAlias513 = `${blueAliasBase}?gift=wrap`;
        const blueAliasPayload = JSON.stringify({
          "@context": "https://schema.org",
          "@graph": [
            {
              "@type": "Service",
              "@id": "#gift-wrap",
              name: "Gift Wrap",
              url: sharedBlueServiceAlias513,
            },
            {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: blueAliasBase,
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: blueAliasBase },
                {
                  "@type": "Offer",
                  price: "45.00",
                  priceCurrency: "USD",
                  url: blueAliasPosition513URL,
                  itemOffered: { url: sharedBlueServiceAlias513 },
                },
              ],
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: `${blueAliasBase}?variant=red` },
                {
                  "@type": "Product",
                  name: "Blue Coat",
                  sku: "BLUE",
                  url: [
                    blueAliasPosition513URL,
                    ...Array.from({ length: 511 }, (_, index) => `${blueAliasBase}?variant=blue&step=${index}`),
                    sharedBlueServiceAlias513,
                  ],
                },
              ],
            },
          ],
        });
        assert.ok(Buffer.byteLength(blueAliasPayload, "utf8") < 262_144);
        await allSites.context.route(blueAliasPosition513URL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${blueAliasPayload}</script>
<h1 id="blue-alias-513-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(blueAliasPosition513URL);
        const blueAlias513Saved = await saveProduct("#blue-alias-513-title", "$45.00 · North Loom");
        assert.equal(blueAlias513Saved.url, blueAliasPosition513URL);
        assert.equal(blueAlias513Saved.title, "Blue Coat — $45.00");
        assert.equal(blueAlias513Saved.product?.sku, "BLUE");
        assert.equal(blueAlias513Saved.product?.price, "$45.00");
        assert.equal(blueAlias513Saved.product?.currency, "USD");

        for (const [slug, reverseArray] of [
          ["1", false],
          ["2", true],
        ]) {
          const baseURL = `https://shop.example/shop-frag-sibling-${slug}`;
          const redFragURL = `${baseURL}#red`;
          const pageURL = `${baseURL}?variant=blue`;
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: baseURL,
                offers: [
                  {
                    "@type": "Offer",
                    price: "85.00",
                    priceCurrency: "USD",
                    itemOffered: { url: reverseArray ? [redFragURL, baseURL] : [baseURL, redFragURL] },
                  },
                  { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { sku: "BLUE" } },
                ],
                hasVariant: [
                  { "@type": "Product", name: "Red Coat", sku: "RED", url: [`${baseURL}?variant=red`, redFragURL] },
                  { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: pageURL },
                ],
              })}</script>
<h1 id="frag-sibling-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const fragSiblingSaved = await saveProduct(`#frag-sibling-${slug}-title`, "$45.00 · North Loom");
          assert.equal(fragSiblingSaved.url, pageURL);
          assert.equal(fragSiblingSaved.title, "Blue Coat — $45.00");
          assert.equal(fragSiblingSaved.product?.sku, "BLUE");
          assert.equal(fragSiblingSaved.product?.price, "$45.00");
          assert.equal(fragSiblingSaved.product?.currency, "USD");
        }

        const truncatedServiceIdBlueUrlURL = "https://shop.example/products/truncated-service-id-blue-url?variant=blue";
        const truncatedServiceIdPayload = JSON.stringify({
          "@context": "https://schema.org",
          "@graph": [
            {
              "@type": "WebPage",
              url: "https://shop.example/products/other",
              mainEntity: {
                "@type": "Product",
                name: "Other Coat",
                offers: {
                  "@type": "Offer",
                  price: "10.00",
                  priceCurrency: "USD",
                  itemOffered: [
                    ...Array.from({ length: 16384 }, () => ({})),
                    {
                      "@type": "Service",
                      "@id": truncatedServiceIdBlueUrlURL,
                      url: "https://shop.example/services/wrap",
                      name: "Gift Wrap",
                    },
                  ],
                },
              },
            },
            {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: "https://shop.example/products/truncated-service-id-blue-url",
              offers: [
                {
                  "@type": "Offer",
                  price: "85.00",
                  priceCurrency: "USD",
                  itemOffered: { "@id": truncatedServiceIdBlueUrlURL },
                },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { sku: "BLUE" } },
              ],
              hasVariant: [
                {
                  "@type": "Product",
                  "@id": "#red",
                  name: "Red Coat",
                  sku: "RED",
                  url: "https://shop.example/products/truncated-service-id-blue-url?variant=red",
                },
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "BLUE",
                  url: truncatedServiceIdBlueUrlURL,
                },
              ],
            },
          ],
        });
        assert.ok(Buffer.byteLength(truncatedServiceIdPayload, "utf8") < 262_144);
        await allSites.context.route(truncatedServiceIdBlueUrlURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${truncatedServiceIdPayload}</script>
<h1 id="truncated-service-id-blue-url-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(truncatedServiceIdBlueUrlURL);
        const truncatedServiceIdSaved = await saveProduct("#truncated-service-id-blue-url-title", "$45.00 · North Loom");
        assert.equal(truncatedServiceIdSaved.url, truncatedServiceIdBlueUrlURL);
        assert.equal(truncatedServiceIdSaved.title, "Blue Coat — $45.00");
        assert.equal(truncatedServiceIdSaved.product?.sku, "BLUE");
        assert.equal(truncatedServiceIdSaved.product?.price, "$45.00");
        assert.equal(truncatedServiceIdSaved.product?.currency, "USD");

        const groupIdStubServiceTypeURL = "https://shop.example/products/group-stub-service-type?variant=blue";
        await allSites.context.route(groupIdStubServiceTypeURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              "@id": "#group",
              name: "Coat Group",
              brand: "North Loom",
              url: "https://shop.example/products/group-stub-service-type",
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "#group", "@type": "Service" } },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#group" } },
              ],
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: "https://shop.example/products/group-stub-service-type?variant=red" },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: groupIdStubServiceTypeURL },
              ],
            })}</script>
<h1 id="group-stub-service-type-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(groupIdStubServiceTypeURL);
        const groupStubServiceSaved = await saveProduct("#group-stub-service-type-title", "$45.00 · North Loom");
        assert.equal(groupStubServiceSaved.url, groupIdStubServiceTypeURL);
        assert.equal(groupStubServiceSaved.title, "Blue Coat — $45.00");
        assert.equal(groupStubServiceSaved.product?.sku, "BLUE");
        assert.equal(groupStubServiceSaved.product?.price, "$45.00");
        assert.equal(groupStubServiceSaved.product?.currency, "USD");

        const itemOfferedUnsupportedSchemeURL = "https://shop.example/products/unsupported-scheme-array?variant=blue";
        const unsupportedSchemeBase = "https://shop.example/products/unsupported-scheme-array";
        await allSites.context.route(itemOfferedUnsupportedSchemeURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: unsupportedSchemeBase,
              offers: [
                {
                  "@type": "Offer",
                  price: "85.00",
                  priceCurrency: "USD",
                  itemOffered: { url: [unsupportedSchemeBase, "ftp://external.example/coat"] },
                },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: unsupportedSchemeBase },
              ],
              hasVariant: [
                { "@type": "Product", name: "Red Coat", sku: "RED", url: `${unsupportedSchemeBase}?variant=red` },
                { "@type": "Product", name: "Blue Coat", sku: "BLUE", url: itemOfferedUnsupportedSchemeURL },
              ],
            })}</script>
<h1 id="unsupported-scheme-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(itemOfferedUnsupportedSchemeURL);
        const unsupportedSchemeSaved = await saveProduct("#unsupported-scheme-title", "$45.00 · North Loom");
        assert.equal(unsupportedSchemeSaved.url, itemOfferedUnsupportedSchemeURL);
        assert.equal(unsupportedSchemeSaved.title, "Blue Coat — $45.00");
        assert.equal(unsupportedSchemeSaved.product?.sku, "BLUE");
        assert.equal(unsupportedSchemeSaved.product?.price, "$45.00");
        assert.equal(unsupportedSchemeSaved.product?.currency, "USD");
      });

      await suite.test("JSON-LD truncated shared group alias still rejects Service @id on page URL under both string and object itemOffered", async () => {
        const sharedGroupAliasBase = "https://shop.example/products/truncated-shared-group-alias";
        const truncatedSharedGroupAliasURL = `${sharedGroupAliasBase}?variant=blue`;
        const sharedGroupAliasPayload = JSON.stringify({
          "@context": "https://schema.org",
          "@graph": [
            {
              "@type": "WebPage",
              url: `${sharedGroupAliasBase}/other`,
              mainEntity: {
                "@type": "Product",
                name: "Other Coat",
                offers: {
                  "@type": "Offer",
                  price: "10.00",
                  priceCurrency: "USD",
                  itemOffered: [
                    ...Array.from({ length: 16384 }, () => ({})),
                    {
                      "@type": "Service",
                      "@id": truncatedSharedGroupAliasURL,
                      url: "https://shop.example/services/protection",
                      name: "Protection Plan",
                    },
                  ],
                },
              },
            },
            {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: [sharedGroupAliasBase, truncatedSharedGroupAliasURL],
              offers: [
                {
                  "@type": "Offer",
                  price: "85.00",
                  priceCurrency: "USD",
                  itemOffered: truncatedSharedGroupAliasURL,
                },
                {
                  "@type": "Offer",
                  price: "95.00",
                  priceCurrency: "USD",
                  itemOffered: { "@id": truncatedSharedGroupAliasURL },
                },
                {
                  "@type": "Offer",
                  price: "45.00",
                  priceCurrency: "USD",
                  itemOffered: { "@id": "#blue" },
                },
              ],
              hasVariant: [
                {
                  "@type": "Product",
                  "@id": "#red",
                  name: "Red Coat",
                  sku: "SKU-RED",
                  url: `${sharedGroupAliasBase}?variant=red`,
                },
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "SKU-BLUE",
                  url: truncatedSharedGroupAliasURL,
                },
              ],
            },
          ],
        });
        assert.ok(Buffer.byteLength(sharedGroupAliasPayload, "utf8") < 262_144);
        await allSites.context.route(truncatedSharedGroupAliasURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${sharedGroupAliasPayload}</script>
<h1 id="truncated-shared-group-alias-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(truncatedSharedGroupAliasURL);
        const sharedGroupSaved = await saveProduct("#truncated-shared-group-alias-title", "$45.00 · North Loom");
        assert.equal(sharedGroupSaved.url, truncatedSharedGroupAliasURL);
        assert.equal(sharedGroupSaved.title, "Blue Coat — $45.00");
        assert.equal(sharedGroupSaved.product?.sku, "SKU-BLUE");
        assert.equal(sharedGroupSaved.product?.price, "$45.00");
        assert.equal(sharedGroupSaved.product?.currency, "USD");
      });

      await suite.test("JSON-LD 16,385+ variant aliases fail closed in Offer.url and itemOffered.mainEntityOfPage", async () => {
        const offerBase16385 = "https://shop.example/products/truncated-alias-16385-offer";
        const truncated16385OfferUrl = `${offerBase16385}?variant=blue`;
        const redAlias16385Offer = `${offerBase16385}?edition=red-16385`;
        const offer16385Payload = JSON.stringify({
          "@context": "https://schema.org",
          "@type": "ProductGroup",
          name: "Coat Group",
          brand: "North Loom",
          url: offerBase16385,
          offers: [
            { "@type": "Offer", price: "85.00", priceCurrency: "USD", url: redAlias16385Offer },
            { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } },
          ],
          hasVariant: [
            {
              "@type": "Product",
              "@id": "#red",
              name: "Red Coat",
              sku: "SKU-RED",
              url: [
                ...Array.from({ length: 16384 }, (_, index) => `?a=${index}`),
                redAlias16385Offer,
              ],
            },
            {
              "@type": "Product",
              "@id": "#blue",
              name: "Blue Coat",
              sku: "SKU-BLUE",
              url: truncated16385OfferUrl,
            },
          ],
        });
        assert.ok(Buffer.byteLength(offer16385Payload, "utf8") < 262_144);
        await allSites.context.route(truncated16385OfferUrl, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${offer16385Payload}</script>
<h1 id="truncated-16385-offer-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(truncated16385OfferUrl);
        const offer16385Saved = await saveProduct("#truncated-16385-offer-title", "$45.00 · North Loom");
        assert.equal(offer16385Saved.url, truncated16385OfferUrl);
        assert.equal(offer16385Saved.title, "Blue Coat — $45.00");
        assert.equal(offer16385Saved.product?.sku, "SKU-BLUE");
        assert.equal(offer16385Saved.product?.price, "$45.00");
        assert.equal(offer16385Saved.product?.currency, "USD");

        const mepBase16385 = "https://shop.example/products/truncated-alias-16385-mep";
        const truncated16385ItemMep = `${mepBase16385}?variant=blue`;
        const redAlias16385Mep = `${mepBase16385}?edition=red-16385`;
        const mep16385Payload = JSON.stringify({
          "@context": "https://schema.org",
          "@type": "ProductGroup",
          name: "Coat Group",
          brand: "North Loom",
          url: mepBase16385,
          offers: [
            {
              "@type": "Offer",
              price: "85.00",
              priceCurrency: "USD",
              itemOffered: { sku: "SKU-BLUE", mainEntityOfPage: redAlias16385Mep },
            },
            {
              "@type": "Offer",
              price: "45.00",
              priceCurrency: "USD",
              itemOffered: { "@id": "#blue" },
            },
          ],
          hasVariant: [
            {
              "@type": "Product",
              "@id": "#red",
              name: "Red Coat",
              sku: "SKU-RED",
              url: [
                ...Array.from({ length: 16384 }, (_, index) => `?a=${index}`),
                redAlias16385Mep,
              ],
            },
            {
              "@type": "Product",
              "@id": "#blue",
              name: "Blue Coat",
              sku: "SKU-BLUE",
              url: truncated16385ItemMep,
            },
          ],
        });
        assert.ok(Buffer.byteLength(mep16385Payload, "utf8") < 262_144);
        await allSites.context.route(truncated16385ItemMep, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${mep16385Payload}</script>
<h1 id="truncated-16385-mep-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(truncated16385ItemMep);
        const mep16385Saved = await saveProduct("#truncated-16385-mep-title", "$45.00 · North Loom");
        assert.equal(mep16385Saved.url, truncated16385ItemMep);
        assert.equal(mep16385Saved.title, "Blue Coat — $45.00");
        assert.equal(mep16385Saved.product?.sku, "SKU-BLUE");
        assert.equal(mep16385Saved.product?.price, "$45.00");
        assert.equal(mep16385Saved.product?.currency, "USD");
      });

      await suite.test("JSON-LD variant ranking rejects Offer.url arrays with invalid or unsupported members", async () => {
        const invalidRedOfferBase = "https://shop.example/products/invalid-red-offer-array";
        const invalidRedOfferArrayRankingURL = `${invalidRedOfferBase}?variant=blue`;
        await allSites.context.route(invalidRedOfferArrayRankingURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: invalidRedOfferBase,
              hasVariant: [
                {
                  "@type": "Product",
                  name: "Red Coat",
                  sku: "SKU-RED",
                  offers: {
                    "@type": "Offer",
                    price: "85.00",
                    priceCurrency: "USD",
                    url: [invalidRedOfferArrayRankingURL, "ftp://external.example/coat"],
                  },
                },
                {
                  "@type": "Product",
                  name: "Blue Coat",
                  sku: "SKU-BLUE",
                  offers: {
                    "@type": "Offer",
                    price: "45.00",
                    priceCurrency: "USD",
                    url: invalidRedOfferArrayRankingURL,
                  },
                },
              ],
            })}</script>
<h1 id="invalid-red-offer-ranking-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(invalidRedOfferArrayRankingURL);
        const invalidRedOfferSaved = await saveProduct("#invalid-red-offer-ranking-title", "$45.00 · North Loom");
        assert.equal(invalidRedOfferSaved.url, invalidRedOfferArrayRankingURL);
        assert.equal(invalidRedOfferSaved.title, "Blue Coat — $45.00");
        assert.equal(invalidRedOfferSaved.product?.sku, "SKU-BLUE");
        assert.equal(invalidRedOfferSaved.product?.price, "$45.00");
        assert.equal(invalidRedOfferSaved.product?.currency, "USD");
      });

      await suite.test("JSON-LD rejects malformed URL-array members with whitespace, control chars, or non-string entries", async () => {
        const malformedCases = [
          {
            slug: "malformed-item-tab",
            headingId: "malformed-item-tab-title",
            badOffer: (base) => ({
              "@type": "Offer",
              price: "85.00",
              priceCurrency: "USD",
              itemOffered: { url: [base, "#broken\tfragment"] },
            }),
            goodOffer: (base) => ({
              "@type": "Offer",
              price: "45.00",
              priceCurrency: "USD",
              itemOffered: base,
            }),
          },
          {
            slug: "malformed-item-primitive",
            headingId: "malformed-item-primitive-title",
            badOffer: (base) => ([
              { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { url: [base, 42] } },
              { "@type": "Offer", price: "86.00", priceCurrency: "USD", itemOffered: { url: [base, null] } },
              { "@type": "Offer", price: "87.00", priceCurrency: "USD", itemOffered: { url: [base, {}] } },
              { "@type": "Offer", price: "88.00", priceCurrency: "USD", itemOffered: { url: [base, []] } },
              { "@type": "Offer", price: "89.00", priceCurrency: "USD", itemOffered: { url: { "@type": "Thing" } } },
            ]),
            goodOffer: (base) => ({
              "@type": "Offer",
              price: "45.00",
              priceCurrency: "USD",
              itemOffered: base,
            }),
          },
          {
            slug: "malformed-offer-tab",
            headingId: "malformed-offer-tab-title",
            badOffer: (_, pageURL) => ({
              "@type": "Offer",
              price: "85.00",
              priceCurrency: "USD",
              url: [pageURL, "#broken\tfragment"],
            }),
            goodOffer: (_, pageURL) => ({
              "@type": "Offer",
              price: "45.00",
              priceCurrency: "USD",
              url: pageURL,
            }),
          },
          {
            slug: "malformed-offer-primitive",
            headingId: "malformed-offer-primitive-title",
            badOffer: (_, pageURL) => ([
              { "@type": "Offer", price: "85.00", priceCurrency: "USD", url: [pageURL, 42] },
              { "@type": "Offer", price: "86.00", priceCurrency: "USD", url: [pageURL, null] },
              { "@type": "Offer", price: "87.00", priceCurrency: "USD", url: [pageURL, {}] },
              { "@type": "Offer", price: "88.00", priceCurrency: "USD", url: [pageURL, []] },
              { "@type": "Offer", price: "89.00", priceCurrency: "USD", url: { "@type": "Thing" } },
            ]),
            goodOffer: (_, pageURL) => ({
              "@type": "Offer",
              price: "45.00",
              priceCurrency: "USD",
              url: pageURL,
            }),
          },
        ];

        for (const scenario of malformedCases) {
          const baseURL = `https://shop.example/products/${scenario.slug}`;
          const pageURL = `${baseURL}?variant=blue`;
          const bad = scenario.badOffer(baseURL, pageURL);
          const offers = [...(Array.isArray(bad) ? bad : [bad]), scenario.goodOffer(baseURL, pageURL)];
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: baseURL,
                offers,
                hasVariant: [
                  { "@type": "Product", name: "Red Coat", sku: "SKU-RED", url: `${baseURL}?variant=red` },
                  { "@type": "Product", name: "Blue Coat", sku: "SKU-BLUE", url: pageURL },
                ],
              })}</script>
<h1 id="${scenario.headingId}">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#${scenario.headingId}`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD incomplete target profile and ID-less self target reject Service @id under scan truncation", async () => {
        for (const [slug, blueURLField] of [
          ["url", "url"],
          ["mep", "mainEntityOfPage"],
        ]) {
          const base = `https://shop.example/products/incomplete-profile-${slug}`;
          const pageURL = `${base}?variant=blue`;
          const payload = JSON.stringify({
            "@context": "https://schema.org",
            "@graph": [
              {
                "@type": "WebPage",
                url: `${base}/other`,
                mainEntity: {
                  "@type": "Product",
                  name: "Other Coat",
                  offers: {
                    "@type": "Offer",
                    price: "10.00",
                    priceCurrency: "USD",
                    itemOffered: [
                      ...Array.from({ length: 16384 }, () => ({})),
                      { "@type": "Service", "@id": pageURL, url: "https://shop.example/services/plan", name: "Warranty" },
                    ],
                  },
                },
              },
              {
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: [...Array.from({ length: 16384 }, (_, index) => `?${index}`), pageURL],
                offers: [
                  { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: pageURL },
                  { "@type": "Offer", price: "95.00", priceCurrency: "USD", itemOffered: { "@id": pageURL } },
                  { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } },
                ],
                hasVariant: [
                  { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
                  { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "SKU-BLUE", [blueURLField]: pageURL },
                ],
              },
            ],
          });
          assert.ok(Buffer.byteLength(payload, "utf8") < 262_144);
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${payload}</script>
<h1 id="incomplete-profile-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#incomplete-profile-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }

        const target16385Base = "https://shop.example/products/target-16385-shared-alias";
        const target16385URL = `${target16385Base}?variant=blue`;
        const target16385Payload = JSON.stringify({
          "@context": "https://schema.org",
          "@graph": [
            {
              "@type": "WebPage",
              url: `${target16385Base}/other`,
              mainEntity: {
                "@type": "Product",
                name: "Other Coat",
                offers: {
                  "@type": "Offer",
                  price: "10.00",
                  priceCurrency: "USD",
                  itemOffered: [
                    ...Array.from({ length: 16384 }, () => ({})),
                    { "@type": "Service", "@id": target16385URL, url: "https://shop.example/services/plan", name: "Warranty" },
                  ],
                },
              },
            },
            {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: [target16385Base, target16385URL],
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: target16385URL },
                { "@type": "Offer", price: "95.00", priceCurrency: "USD", itemOffered: { "@id": target16385URL } },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } },
              ],
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${target16385Base}?variant=red` },
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "SKU-BLUE",
                  url: [...Array.from({ length: 16384 }, (_, index) => `#${index}`), target16385URL],
                },
              ],
            },
          ],
        });
        assert.ok(Buffer.byteLength(target16385Payload, "utf8") < 262_144);
        await allSites.context.route(target16385URL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${target16385Payload}</script>
<h1 id="target-16385-alias-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(target16385URL);
        const target16385Saved = await saveProduct("#target-16385-alias-title", "$45.00 · North Loom");
        assert.equal(target16385Saved.url, target16385URL);
        assert.equal(target16385Saved.title, "Blue Coat — $45.00");
        assert.equal(target16385Saved.product?.sku, "SKU-BLUE");
        assert.equal(target16385Saved.product?.price, "$45.00");
        assert.equal(target16385Saved.product?.currency, "USD");

        const selfTargetURL = "https://shop.example/products/idless-self-target-service-id";
        const selfTargetPayload = JSON.stringify({
          "@context": "https://schema.org",
          "@graph": [
            {
              "@type": "WebPage",
              url: `${selfTargetURL}/other`,
              mainEntity: {
                "@type": "Product",
                name: "Other Coat",
                offers: {
                  "@type": "Offer",
                  price: "10.00",
                  priceCurrency: "USD",
                  itemOffered: [
                    ...Array.from({ length: 16384 }, () => ({})),
                    { "@type": "Service", "@id": selfTargetURL, url: "https://shop.example/services/plan", name: "Warranty" },
                  ],
                },
              },
            },
            {
              "@type": "Product",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "SKU-BLUE",
              url: selfTargetURL,
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: selfTargetURL },
                { "@type": "Offer", price: "95.00", priceCurrency: "USD", itemOffered: { "@id": selfTargetURL } },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { sku: "SKU-BLUE" } },
              ],
            },
          ],
        });
        assert.ok(Buffer.byteLength(selfTargetPayload, "utf8") < 262_144);
        await allSites.context.route(selfTargetURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${selfTargetPayload}</script>
<h1 id="self-target-service-id-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(selfTargetURL);
        const selfTargetSaved = await saveProduct("#self-target-service-id-title", "$45.00 · North Loom");
        assert.equal(selfTargetSaved.url, selfTargetURL);
        assert.equal(selfTargetSaved.title, "Blue Coat — $45.00");
        assert.equal(selfTargetSaved.product?.sku, "SKU-BLUE");
        assert.equal(selfTargetSaved.product?.price, "$45.00");
        assert.equal(selfTargetSaved.product?.currency, "USD");
      });

      await suite.test("JSON-LD variant ranking rejects sibling mainEntityOfPage offers in either URL order", async () => {
        for (const [slug, reverse] of [
          ["one-two", false],
          ["two-one", true],
        ]) {
          const base = `https://shop.example/products/sibling-mep-rank-${slug}`;
          const pageURL = `${base}?variant=blue`;
          const mep1 = `${base}?variant=blue&a=1`;
          const mep2 = `${base}?variant=blue&b=2`;
          const redOfferURLs = reverse ? [mep2, mep1] : [mep1, mep2];
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: base,
                hasVariant: [
                  {
                    "@type": "Product",
                    name: "Red Coat",
                    sku: "SKU-RED",
                    offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD", url: redOfferURLs },
                  },
                  {
                    "@type": "Product",
                    name: "Blue Coat",
                    sku: "SKU-BLUE",
                    mainEntityOfPage: [mep1, mep2],
                    offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                  },
                ],
              })}</script>
<h1 id="sibling-mep-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#sibling-mep-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD reordered Offer.url arrays preserve hasCurrentPageOfferURL on og:url pages", async () => {
        for (const [slug, pageFirst] of [
          ["listing-first", false],
          ["page-first", true],
        ]) {
          const pageURL = `https://shop.example/products/og-offer-array-${slug}`;
          const listingURL = `https://shop.example/catalog/og-offer-array-${slug}`;
          const secondOfferURLs = pageFirst ? [pageURL, listingURL] : [listingURL, pageURL];
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<meta property="og:url" content="${pageURL}">
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "Product",
                name: "Blue Coat",
                brand: "North Loom",
                sku: "SKU-BLUE",
                url: listingURL,
                offers: [
                  { "@type": "Offer", price: "45.00", priceCurrency: "USD", url: listingURL },
                  { "@type": "Offer", price: "45.00", priceCurrency: "USD", url: secondOfferURLs },
                ],
              })}</script>
<h1 id="og-offer-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#og-offer-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, listingURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD rejects non-product Service entries inside hasVariant", async () => {
        const serviceVariantBase = "https://shop.example/products/service-in-hasvariant";
        const serviceVariantURL = `${serviceVariantBase}?variant=blue`;
        await allSites.context.route(serviceVariantURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: serviceVariantBase,
              hasVariant: [
                {
                  "@type": "Service",
                  name: "Warranty",
                  sku: "PLAN",
                  url: serviceVariantURL,
                  offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD", url: serviceVariantURL },
                },
                {
                  "@type": "Product",
                  name: "Blue Coat",
                  sku: "SKU-BLUE",
                  url: serviceVariantURL,
                  offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD", url: serviceVariantURL },
                },
              ],
            })}</script>
<h1 id="service-variant-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(serviceVariantURL);
        const serviceVariantSaved = await saveProduct("#service-variant-title", "$45.00 · North Loom");
        assert.equal(serviceVariantSaved.url, serviceVariantURL);
        assert.equal(serviceVariantSaved.title, "Blue Coat — $45.00");
        assert.equal(serviceVariantSaved.product?.sku, "SKU-BLUE");
        assert.equal(serviceVariantSaved.product?.price, "$45.00");
        assert.equal(serviceVariantSaved.product?.currency, "USD");
      });

      await suite.test("JSON-LD rejects primitive, blank, or empty itemOffered array members", async () => {
        const primitiveItemBase = "https://shop.example/products/primitive-item-offered";
        const primitiveItemURL = `${primitiveItemBase}?variant=blue`;
        await allSites.context.route(primitiveItemURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: primitiveItemBase,
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: ["#red", 42] },
                { "@type": "Offer", price: "86.00", priceCurrency: "USD", itemOffered: ["#red", "   "] },
                { "@type": "Offer", price: "87.00", priceCurrency: "USD", itemOffered: ["#red", {}] },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } },
              ],
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${primitiveItemBase}?variant=red` },
                { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "SKU-BLUE", url: primitiveItemURL },
              ],
            })}</script>
<h1 id="primitive-item-offered-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(primitiveItemURL);
        const primitiveItemSaved = await saveProduct("#primitive-item-offered-title", "$45.00 · North Loom");
        assert.equal(primitiveItemSaved.url, primitiveItemURL);
        assert.equal(primitiveItemSaved.title, "Blue Coat — $45.00");
        assert.equal(primitiveItemSaved.product?.sku, "SKU-BLUE");
        assert.equal(primitiveItemSaved.product?.price, "$45.00");
        assert.equal(primitiveItemSaved.product?.currency, "USD");
      });

      await suite.test("JSON-LD unaddressed mainEntityOfPage only accepts Page schema types", async () => {
        const unaddressedPageBase = "https://shop.example/products/unaddressed-nonpage-mep";
        const unaddressedPageURL = `${unaddressedPageBase}?variant=blue`;
        await allSites.context.route(unaddressedPageURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: unaddressedPageBase,
              offers: [
                {
                  "@type": "Offer",
                  price: "85.00",
                  priceCurrency: "USD",
                  itemOffered: { mainEntityOfPage: { "@type": "Service", name: "Warranty" } },
                },
                {
                  "@type": "Offer",
                  price: "86.00",
                  priceCurrency: "USD",
                  itemOffered: { mainEntityOfPage: { "@type": "Thing", name: "Addon" } },
                },
                {
                  "@type": "Offer",
                  price: "87.00",
                  priceCurrency: "USD",
                  itemOffered: { mainEntityOfPage: { "@type": ["Service", "WebPage"], name: "Mixed" } },
                },
                {
                  "@type": "Offer",
                  price: "45.00",
                  priceCurrency: "USD",
                  itemOffered: { "@type": "Product", mainEntityOfPage: { "@type": "WebPage", name: "Blue Coat Page" } },
                },
              ],
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${unaddressedPageBase}?variant=red` },
                { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "SKU-BLUE", url: unaddressedPageURL },
              ],
            })}</script>
<h1 id="unaddressed-nonpage-mep-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(unaddressedPageURL);
        const unaddressedPageSaved = await saveProduct("#unaddressed-nonpage-mep-title", "$45.00 · North Loom");
        assert.equal(unaddressedPageSaved.url, unaddressedPageURL);
        assert.equal(unaddressedPageSaved.title, "Blue Coat — $45.00");
        assert.equal(unaddressedPageSaved.product?.sku, "SKU-BLUE");
        assert.equal(unaddressedPageSaved.product?.price, "$45.00");
        assert.equal(unaddressedPageSaved.product?.currency, "USD");
      });

      await suite.test("JSON-LD fallback skips Red after itemOffered rejects Red's only offer", async () => {
        const rejectedOnlyBase = "https://shop.example/products/fallback-rejected-only-offer";
        await allSites.context.route(rejectedOnlyBase, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: rejectedOnlyBase,
              hasVariant: [
                {
                  "@type": "Product",
                  "@id": "#red",
                  name: "Red Coat",
                  sku: "SKU-RED",
                  offers: {
                    "@type": "Offer",
                    price: "85.00",
                    priceCurrency: "USD",
                    url: `${rejectedOnlyBase}-other`,
                    itemOffered: { "@id": "#blue" },
                  },
                },
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "SKU-BLUE",
                  offers: {
                    "@type": "Offer",
                    price: "45.00",
                    priceCurrency: "USD",
                    itemOffered: { "@id": "#blue" },
                  },
                },
              ],
            })}</script>
<h1 id="fallback-rejected-only-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(rejectedOnlyBase);
        const rejectedOnlySaved = await saveProduct("#fallback-rejected-only-title", "$45.00 · North Loom");
        assert.equal(rejectedOnlySaved.url, rejectedOnlyBase);
        assert.equal(rejectedOnlySaved.title, "Blue Coat — $45.00");
        assert.equal(rejectedOnlySaved.product?.sku, "SKU-BLUE");
        assert.equal(rejectedOnlySaved.product?.price, "$45.00");
        assert.equal(rejectedOnlySaved.product?.currency, "USD");
      });

      await suite.test("JSON-LD Offer.url matching a recorded Service fragment URL is rejected in both variant orders", async () => {
        for (const [slug, blueFirst] of [
          ["blue-first", true],
          ["red-first", false],
        ]) {
          const base = `https://shop.example/products/service-frag-offer-${slug}`;
          const pageURL = `${base}?variant=blue`;
          const serviceFragURL = `${pageURL}#warranty`;
          const variants = [
            { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "SKU-BLUE", url: pageURL },
            { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
          ];
          if (!blueFirst) variants.reverse();
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@graph": [
                  { "@type": "Service", "@id": "#warranty", name: "Warranty", url: serviceFragURL },
                  {
                    "@type": "ProductGroup",
                    name: "Coat Group",
                    brand: "North Loom",
                    url: base,
                    offers: [
                      { "@type": "Offer", price: "85.00", priceCurrency: "USD", url: serviceFragURL },
                      { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } },
                    ],
                    hasVariant: variants,
                  },
                ],
              })}</script>
<h1 id="service-frag-offer-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#service-frag-offer-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD variant identity alias order works in url and mainEntityOfPage", async () => {
        for (const [field, fieldSlug] of [
          ["url", "url"],
          ["mainEntityOfPage", "mep"],
        ]) {
          for (const [orderSlug, catalogFirst] of [
            ["catalog-first", true],
            ["page-first", false],
          ]) {
            const pageURL = `https://shop.example/products/variant-alias-${fieldSlug}-${orderSlug}`;
            const catalogURL = `https://shop.example/catalog/variant-alias-${fieldSlug}-${orderSlug}`;
            const aliases = catalogFirst ? [catalogURL, pageURL] : [pageURL, catalogURL];
            await allSites.context.route(pageURL, (route) =>
              route.fulfill({
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                  "@context": "https://schema.org",
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: pageURL,
                  hasVariant: [
                    {
                      "@type": "Product",
                      name: "Blue Coat",
                      sku: "SKU-BLUE",
                      [field]: aliases,
                      offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                    },
                  ],
                })}</script>
<h1 id="variant-alias-${fieldSlug}-${orderSlug}-title">Blue Coat</h1>`,
              }),
            );
            await page.goto(pageURL);
            const saved = await saveProduct(`#variant-alias-${fieldSlug}-${orderSlug}-title`, "$45.00 · North Loom");
            assert.equal(saved.url, pageURL);
            assert.equal(saved.title, "Blue Coat — $45.00");
            assert.equal(saved.product?.sku, "SKU-BLUE");
            assert.equal(saved.product?.price, "$45.00");
            assert.equal(saved.product?.currency, "USD");
          }
        }
      });

      await suite.test("JSON-LD rejects hasVariant entries with empty or malformed @type referencing a Service", async () => {
        for (const [slug, badType] of [
          ["empty-array", []],
          ["empty-object", {}],
          ["numeric-array", [42]],
        ]) {
          const base = `https://shop.example/products/malformed-type-service-${slug}`;
          const pageURL = `${base}?variant=blue`;
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@graph": [
                  { "@type": "Service", "@id": "#plan", name: "Warranty" },
                  {
                    "@type": "ProductGroup",
                    name: "Coat Group",
                    brand: "North Loom",
                    url: base,
                    hasVariant: [
                      {
                        "@id": "#plan",
                        "@type": badType,
                        name: "Warranty",
                        sku: "PLAN",
                        url: pageURL,
                        offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD", url: pageURL },
                      },
                      {
                        "@type": "Product",
                        name: "Blue Coat",
                        sku: "SKU-BLUE",
                        url: pageURL,
                        offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD", url: pageURL },
                      },
                    ],
                  },
                ],
              })}</script>
<h1 id="malformed-type-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#malformed-type-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD rejects unrecognized itemOffered containers, nested arrays, and scalar empty string", async () => {
        const base = "https://shop.example/products/unrecognized-item-offered";
        const pageURL = `${base}?variant=blue`;
        await allSites.context.route(pageURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: base,
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@set": ["#red"] } },
                { "@type": "Offer", price: "86.00", priceCurrency: "USD", itemOffered: { "@list": ["#red"] } },
                { "@type": "Offer", price: "87.00", priceCurrency: "USD", itemOffered: ["#red", ["#red"]] },
                { "@type": "Offer", price: "88.00", priceCurrency: "USD", itemOffered: "" },
                { "@type": "Offer", price: "89.00", priceCurrency: "USD", itemOffered: { "@type": "Product", "@set": ["#red"] } },
                { "@type": "Offer", price: "90.00", priceCurrency: "USD", itemOffered: { "@type": "Product", "@id": "" } },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } },
              ],
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
                { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "SKU-BLUE", url: pageURL },
              ],
            })}</script>
<h1 id="unrecognized-item-offered-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(pageURL);
        const saved = await saveProduct("#unrecognized-item-offered-title", "$45.00 · North Loom");
        assert.equal(saved.url, pageURL);
        assert.equal(saved.title, "Blue Coat — $45.00");
        assert.equal(saved.product?.sku, "SKU-BLUE");
        assert.equal(saved.product?.price, "$45.00");
        assert.equal(saved.product?.currency, "USD");
      });

      await suite.test("JSON-LD unaddressed mainEntityOfPage rejects impure or non-standard Page @type values", async () => {
        const base = "https://shop.example/products/impure-invented-page-type";
        const pageURL = `${base}?variant=blue`;
        await allSites.context.route(pageURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: base,
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@type": "Product", mainEntityOfPage: { "@type": ["WebPage", 42], name: "Impure" } } },
                { "@type": "Offer", price: "86.00", priceCurrency: "USD", itemOffered: { "@type": "Product", mainEntityOfPage: { "@type": "WarrantyPage", name: "Invented" } } },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@type": "Product", mainEntityOfPage: { "@type": "WebPage", name: "Blue Coat Page" } } },
              ],
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
                { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "SKU-BLUE", url: pageURL },
              ],
            })}</script>
<h1 id="impure-invented-page-type-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(pageURL);
        const saved = await saveProduct("#impure-invented-page-type-title", "$45.00 · North Loom");
        assert.equal(saved.url, pageURL);
        assert.equal(saved.title, "Blue Coat — $45.00");
        assert.equal(saved.product?.sku, "SKU-BLUE");
        assert.equal(saved.product?.price, "$45.00");
        assert.equal(saved.product?.currency, "USD");
      });

      await suite.test("JSON-LD ID-referenced ProductModel in hasVariant preserves variant SKU and price", async () => {
        const base = "https://shop.example/products/referenced-product-model";
        const pageURL = `${base}?variant=blue`;
        await allSites.context.route(pageURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: base,
                  hasVariant: [{ "@id": "#blue" }],
                },
                {
                  "@type": "ProductModel",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "SKU-BLUE",
                  url: pageURL,
                  offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                },
              ],
            })}</script>
<h1 id="referenced-product-model-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(pageURL);
        const saved = await saveProduct("#referenced-product-model-title", "$45.00 · North Loom");
        assert.equal(saved.url, pageURL);
        assert.equal(saved.title, "Blue Coat — $45.00");
        assert.equal(saved.product?.sku, "SKU-BLUE");
        assert.equal(saved.product?.price, "$45.00");
        assert.equal(saved.product?.currency, "USD");
      });

      await suite.test("JSON-LD rejects foreign standalone product with malformed or disallowed identity URL arrays", async () => {
        for (const [slug, urlField, urlValue] of [
          ["url-malformed", "url", ["https://elsewhere.example/coat", 42]],
          ["mep-malformed", "mainEntityOfPage", ["https://elsewhere.example/coat", 42]],
          ["url-disallowed-tail", "url", ["https://shop.example/products/foreign-array-url-disallowed-tail", "https://elsewhere.example/coat"]],
        ]) {
          const pageURL = `https://shop.example/products/foreign-array-${slug}`;
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Foreign Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "Product",
                name: "Foreign Coat",
                brand: "North Loom",
                sku: "FOREIGN",
                [urlField]: urlValue,
                offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
              })}</script>
<h1 id="foreign-array-${slug}-title">Foreign Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          await rightClick(page, `#foreign-array-${slug}-title`);
          await dialog(page).and(page.getByRole("dialog", { name: "Save page with reaction" })).waitFor();
          assert.equal(await chip("Product").count(), 0);
          await page.keyboard.press("Escape");
          await waitFor(async () => (await barCount(page)) === 0, `Foreign array bar to close (${slug})`);
        }
      });

      await suite.test("JSON-LD rejected Service offers never leak by offer ID across graph orders", async () => {
        for (const [slug, serviceFirst, topLevelService] of [
          ["service-first", true, false],
          ["group-first", false, false],
          ["top-level-service", true, true],
        ]) {
          const base = `https://shop.example/products/rejected-service-offer-id-${slug}`;
          const pageURL = `${base}?variant=blue`;
          const serviceNode = topLevelService
            ? {
                "@type": "Service",
                "@id": "#plan",
                name: "Warranty",
                offers: { "@type": "Offer", "@id": "#plan-offer", price: "85.00", priceCurrency: "USD", url: pageURL },
              }
            : { "@type": "Service", "@id": "#plan", name: "Warranty" };
          const hasVariant = topLevelService
            ? [
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "SKU-BLUE",
                  url: pageURL,
                  offers: [{ "@id": "#plan-offer" }, { "@type": "Offer", price: "45.00", priceCurrency: "USD", url: pageURL }],
                },
              ]
            : [
                {
                  "@id": "#plan",
                  name: "Warranty",
                  sku: "PLAN",
                  url: pageURL,
                  offers: { "@type": "Offer", "@id": "#plan-offer", price: "85.00", priceCurrency: "USD", url: pageURL },
                },
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "SKU-BLUE",
                  url: pageURL,
                  offers: [{ "@id": "#plan-offer" }, { "@type": "Offer", price: "45.00", priceCurrency: "USD", url: pageURL }],
                },
              ];
          const groupNode = {
            "@type": "ProductGroup",
            name: "Coat Group",
            brand: "North Loom",
            url: base,
            hasVariant,
          };
          const graph = serviceFirst ? [serviceNode, groupNode] : [groupNode, serviceNode];
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="rejected-service-offer-id-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#rejected-service-offer-id-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD fallback skips Red when Red's only offer reference cannot resolve", async () => {
        for (const [slug, unresolvedOffer] of [
          ["string-ref", "#plan-offer"],
          ["stub-ref", { "@id": "#plan-offer" }],
        ]) {
          const base = `https://shop.example/products/unresolved-red-offer-${slug}`;
          await allSites.context.route(base, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@graph": [
                  {
                    "@type": "ProductGroup",
                    name: "Coat Group",
                    brand: "North Loom",
                    url: base,
                    hasVariant: [
                      {
                        "@type": "Service",
                        "@id": "#plan",
                        name: "Warranty",
                        offers: { "@type": "Offer", "@id": "#plan-offer", price: "85.00", priceCurrency: "USD" },
                      },
                      { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", offers: unresolvedOffer },
                      {
                        "@type": "Product",
                        "@id": "#blue",
                        name: "Blue Coat",
                        sku: "SKU-BLUE",
                        offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                      },
                    ],
                  },
                ],
              })}</script>
<h1 id="unresolved-red-offer-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(base);
          const saved = await saveProduct(`#unresolved-red-offer-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, base);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD variant identity alias order works past 64 entries in url and mainEntityOfPage", async () => {
        for (const [field, fieldSlug] of [
          ["url", "url"],
          ["mainEntityOfPage", "mep"],
        ]) {
          const singlePageURL = `https://shop.example/products/alias65-single-${fieldSlug}`;
          const singleCatalogAliases = Array.from(
            { length: 64 },
            (_, index) => `https://shop.example/catalog/alias65-single-${fieldSlug}-${index}`,
          );
          await allSites.context.route(singlePageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: singlePageURL,
                hasVariant: [
                  {
                    "@type": "Product",
                    name: "Blue Coat",
                    sku: "SKU-BLUE",
                    [field]: [...singleCatalogAliases, singlePageURL],
                    offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                  },
                ],
              })}</script>
<h1 id="alias65-single-${fieldSlug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(singlePageURL);
          const singleSaved = await saveProduct(`#alias65-single-${fieldSlug}-title`, "$45.00 · North Loom");
          assert.equal(singleSaved.url, singlePageURL);
          assert.equal(singleSaved.title, "Blue Coat — $45.00");
          assert.equal(singleSaved.product?.sku, "SKU-BLUE");
          assert.equal(singleSaved.product?.price, "$45.00");
          assert.equal(singleSaved.product?.currency, "USD");

          const twoVarPageURL = `https://shop.example/products/alias65-foreign-${fieldSlug}`;
          const twoVarCatalogAliases = Array.from(
            { length: 63 },
            (_, index) => `https://shop.example/catalog/alias65-foreign-${fieldSlug}-${index}`,
          );
          await allSites.context.route(twoVarPageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: twoVarPageURL,
                hasVariant: [
                  {
                    "@type": "Product",
                    name: "Red Coat",
                    sku: "SKU-RED",
                    [field]: [twoVarPageURL, ...twoVarCatalogAliases, "https://elsewhere.example/coat"],
                    offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
                  },
                  {
                    "@type": "Product",
                    name: "Blue Coat",
                    sku: "SKU-BLUE",
                    [field]: twoVarPageURL,
                    offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                  },
                ],
              })}</script>
<h1 id="alias65-foreign-${fieldSlug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(twoVarPageURL);
          const twoVarSaved = await saveProduct(`#alias65-foreign-${fieldSlug}-title`, "$45.00 · North Loom");
          assert.equal(twoVarSaved.url, twoVarPageURL);
          assert.equal(twoVarSaved.title, "Blue Coat — $45.00");
          assert.equal(twoVarSaved.product?.sku, "SKU-BLUE");
          assert.equal(twoVarSaved.product?.price, "$45.00");
          assert.equal(twoVarSaved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD rejects malformed itemOffered.@id values including unparseable IRIs and explicit null", async () => {
        for (const [slug, hasBlueId] of [
          ["idless-blue", false],
          ["id-blue", true],
        ]) {
          const base = `https://shop.example/products/malformed-item-offered-id-${slug}`;
          const pageURL = `${base}?variant=blue`;
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: base,
                offers: [
                  { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "http://[" } },
                  { "@type": "Offer", price: "86.00", priceCurrency: "USD", itemOffered: "http://[" },
                  { "@type": "Offer", price: "87.00", priceCurrency: "USD", itemOffered: { "@type": "Product", "@id": null } },
                  {
                    "@type": "Offer",
                    price: "45.00",
                    priceCurrency: "USD",
                    itemOffered: hasBlueId ? { "@id": "#blue" } : { sku: "SKU-BLUE" },
                  },
                ],
                hasVariant: [
                  { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
                  {
                    "@type": "Product",
                    ...(hasBlueId ? { "@id": "#blue" } : {}),
                    name: "Blue Coat",
                    sku: "SKU-BLUE",
                    url: pageURL,
                  },
                ],
              })}</script>
<h1 id="malformed-item-offered-id-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#malformed-item-offered-id-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD unaddressed WebPage descendants and untyped ItemPage preserve Blue offer price", async () => {
        for (const [slug, itemOffered] of [
          ["real-estate-listing", { "@type": "Product", mainEntityOfPage: { "@type": "RealEstateListing", name: "Property" } }],
          ["image-gallery", { "@type": "Product", mainEntityOfPage: { "@type": "ImageGallery", name: "Gallery" } }],
          ["untyped-item-page", { mainEntityOfPage: { "@type": "ItemPage", name: "Item Page" } }],
        ]) {
          const base = `https://shop.example/products/valid-page-subtype-${slug}`;
          const pageURL = `${base}?variant=blue`;
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: base,
                offers: [{ "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered }],
                hasVariant: [
                  { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
                  { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "SKU-BLUE", url: pageURL },
                ],
              })}</script>
<h1 id="valid-page-subtype-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#valid-page-subtype-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD deferred untyped Service offer stays excluded regardless of graph order", async () => {
        for (const [slug, identifierFirst] of [
          ["identifier-first", true],
          ["identifier-last", false],
        ]) {
          const base = `https://shop.example/products/deferred-service-order-${slug}`;
          const pageURL = `${base}?variant=blue`;
          const serviceIdentifierNode = {
            "@id": "#addon-seller",
            offers: {
              "@type": "Offer",
              price: "85.00",
              priceCurrency: "USD",
              itemOffered: { "@type": "Service", "@id": "#plan" },
            },
          };
          const planNode = {
            "@id": "#plan",
            name: "Warranty",
            offers: { "@type": "Offer", "@id": "#plan-offer", price: "85.00", priceCurrency: "USD", url: pageURL },
          };
          const groupNode = {
            "@type": "ProductGroup",
            name: "Coat Group",
            brand: "North Loom",
            url: base,
            hasVariant: [
              { "@id": "#plan" },
              {
                "@type": "Product",
                "@id": "#blue",
                name: "Blue Coat",
                sku: "SKU-BLUE",
                url: pageURL,
                offers: [{ "@id": "#plan-offer" }, { "@type": "Offer", price: "45.00", priceCurrency: "USD", url: pageURL }],
              },
            ],
          };
          const graph = identifierFirst ? [serviceIdentifierNode, groupNode, planNode] : [groupNode, planNode, serviceIdentifierNode];
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="deferred-service-order-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#deferred-service-order-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD rejected Product and ProductGroup never leak offers by ID", async () => {
        for (const foreignType of ["Product", "ProductGroup"]) {
          for (const badField of ["url", "mainEntityOfPage"]) {
            for (const [kindSlug, badTail] of [
              ["malformed", 42],
              ["cross-origin", "https://elsewhere.example/coat"],
            ]) {
              for (const [orderSlug, foreignFirst] of [
                ["foreign-first", true],
                ["foreign-last", false],
              ]) {
                const slug = `${foreignType.toLowerCase()}-${badField}-${kindSlug}-${orderSlug}`;
                const pageURL = `https://shop.example/products/rejected-entity-offer-${slug}`;
                const foreignNode = {
                  "@type": foreignType,
                  name: "Foreign Coat",
                  sku: "FOREIGN",
                  [badField]: [pageURL, badTail],
                  offers: { "@type": "Offer", "@id": "#bad-offer", price: "85.00", priceCurrency: "USD" },
                };
                const blueGroupNode = {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: pageURL,
                  hasVariant: [
                    {
                      "@type": "Product",
                      "@id": "#blue",
                      name: "Blue Coat",
                      sku: "SKU-BLUE",
                      url: pageURL,
                      offers: [{ "@id": "#bad-offer" }, { "@type": "Offer", price: "45.00", priceCurrency: "USD" }],
                    },
                  ],
                };
                const graph = foreignFirst ? [foreignNode, blueGroupNode] : [blueGroupNode, foreignNode];
                await allSites.context.route(pageURL, (route) =>
                  route.fulfill({
                    status: 200,
                    contentType: "text/html; charset=utf-8",
                    body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="rejected-entity-offer-${slug}-title">Blue Coat</h1>`,
                  }),
                );
                await page.goto(pageURL);
                const saved = await saveProduct(`#rejected-entity-offer-${slug}-title`, "$45.00 · North Loom");
                assert.equal(saved.url, pageURL);
                assert.equal(saved.title, "Blue Coat — $45.00");
                assert.equal(saved.product?.sku, "SKU-BLUE");
                assert.equal(saved.product?.price, "$45.00");
                assert.equal(saved.product?.currency, "USD");
              }
            }
          }
        }
      });

      await suite.test("JSON-LD seller makesOffer on Organization and Person preserves referenced price in either graph order", async () => {
        for (const sellerType of ["Organization", "Person"]) {
          for (const [orderSlug, sellerFirst] of [
            ["seller-first", true],
            ["group-first", false],
          ]) {
            const slug = `${sellerType.toLowerCase()}-${orderSlug}`;
            const base = `https://shop.example/products/seller-makes-offer-${slug}`;
            const pageURL = `${base}?variant=blue`;
            const sellerNode = {
              "@type": sellerType,
              name: "North Loom",
              makesOffer: {
                "@type": "Offer",
                "@id": "#sale",
                price: "45.00",
                priceCurrency: "USD",
                itemOffered: { "@id": "#blue" },
              },
            };
            const groupNode = {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: base,
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
                { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "SKU-BLUE", url: pageURL, offers: "#sale" },
              ],
            };
            const graph = sellerFirst ? [sellerNode, groupNode] : [groupNode, sellerNode];
            await allSites.context.route(pageURL, (route) =>
              route.fulfill({
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="seller-makes-offer-${slug}-title">Blue Coat</h1>`,
              }),
            );
            await page.goto(pageURL);
            const saved = await saveProduct(`#seller-makes-offer-${slug}-title`, "$45.00 · North Loom");
            assert.equal(saved.url, pageURL);
            assert.equal(saved.title, "Blue Coat — $45.00");
            assert.equal(saved.product?.sku, "SKU-BLUE");
            assert.equal(saved.product?.price, "$45.00");
            assert.equal(saved.product?.currency, "USD");
          }
        }
      });

      await suite.test("JSON-LD fallback skips Red when Red wraps an unresolved offer reference in three AggregateOffer layers", async () => {
        for (const [slug, leaf] of [
          ["string-leaf", "#plan-offer"],
          ["stub-leaf", { "@id": "#plan-offer" }],
        ]) {
          const base = `https://shop.example/products/unresolved-triple-agg-${slug}`;
          await allSites.context.route(base, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: base,
                hasVariant: [
                  {
                    "@type": "Service",
                    "@id": "#plan",
                    name: "Warranty",
                    offers: { "@type": "Offer", "@id": "#plan-offer", price: "85.00", priceCurrency: "USD" },
                  },
                  {
                    "@type": "Product",
                    "@id": "#red",
                    name: "Red Coat",
                    sku: "SKU-RED",
                    offers: {
                      "@type": "AggregateOffer",
                      offers: {
                        "@type": "AggregateOffer",
                        offers: { "@type": "AggregateOffer", offers: leaf },
                      },
                    },
                  },
                  {
                    "@type": "Product",
                    "@id": "#blue",
                    name: "Blue Coat",
                    sku: "SKU-BLUE",
                    offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                  },
                ],
              })}</script>
<h1 id="unresolved-triple-agg-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(base);
          const saved = await saveProduct(`#unresolved-triple-agg-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, base);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD rejects malformed opaque IRIs in itemOffered on an ID-less variant", async () => {
        const base = "https://shop.example/products/malformed-opaque-iri";
        const pageURL = `${base}?variant=blue`;
        await allSites.context.route(pageURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: base,
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "urn:sku:%ZZ" } },
                { "@type": "Offer", price: "86.00", priceCurrency: "USD", itemOffered: "urn:sku:%ZZ" },
                { "@type": "Offer", price: "87.00", priceCurrency: "USD", itemOffered: { "@id": "urn:sku:<BLUE>" } },
                { "@type": "Offer", price: "88.00", priceCurrency: "USD", itemOffered: "urn:sku:<BLUE>" },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { sku: "SKU-BLUE" } },
              ],
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
                { "@type": "Product", name: "Blue Coat", sku: "SKU-BLUE", url: pageURL },
              ],
            })}</script>
<h1 id="malformed-opaque-iri-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(pageURL);
        const saved = await saveProduct("#malformed-opaque-iri-title", "$45.00 · North Loom");
        assert.equal(saved.url, pageURL);
        assert.equal(saved.title, "Blue Coat — $45.00");
        assert.equal(saved.product?.sku, "SKU-BLUE");
        assert.equal(saved.product?.price, "$45.00");
        assert.equal(saved.product?.currency, "USD");
      });

      await suite.test("JSON-LD rejected product ID cannot be resurrected inline or matched on an ID-less variant", async () => {
        for (const mode of ["inline-hasvariant", "idless-offer"]) {
          for (const badField of ["url", "mainEntityOfPage"]) {
            for (const [kindSlug, badTail] of [
              ["malformed", 42],
              ["cross-origin", "https://elsewhere.example/coat"],
            ]) {
              for (const [orderSlug, foreignFirst] of [
                ["foreign-first", true],
                ["foreign-last", false],
              ]) {
                const slug = `${mode}-${badField}-${kindSlug}-${orderSlug}`;
                const pageURL = `https://shop.example/products/rejected-id-resurrection-${slug}`;
                const rejectedNode = {
                  "@type": kindSlug === "malformed" ? "Product" : "ProductGroup",
                  "@id": "#bad",
                  name: "Rejected Coat",
                  [badField]: [pageURL, badTail],
                };
                const blueGroupNode = mode === "inline-hasvariant"
                  ? {
                    "@type": "ProductGroup",
                    name: "Coat Group",
                    brand: "North Loom",
                    url: pageURL,
                    hasVariant: [
                      {
                        "@type": "Product",
                        "@id": "#bad",
                        name: "Red Coat",
                        sku: "SKU-RED",
                        offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
                      },
                      {
                        "@type": "Product",
                        "@id": "#blue",
                        name: "Blue Coat",
                        sku: "SKU-BLUE",
                        offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                      },
                    ],
                  }
                  : {
                    "@type": "ProductGroup",
                    name: "Coat Group",
                    brand: "North Loom",
                    url: pageURL,
                    hasVariant: [
                      {
                        "@type": "Product",
                        name: "Blue Coat",
                        sku: "SKU-BLUE",
                        url: pageURL,
                        offers: [
                          { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "#bad" } },
                          { "@type": "Offer", price: "86.00", priceCurrency: "USD", itemOffered: "#bad" },
                          { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                        ],
                      },
                    ],
                  };
                const graph = foreignFirst ? [rejectedNode, blueGroupNode] : [blueGroupNode, rejectedNode];
                await allSites.context.route(pageURL, (route) =>
                  route.fulfill({
                    status: 200,
                    contentType: "text/html; charset=utf-8",
                    body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="rejected-id-resurrection-${slug}-title">Blue Coat</h1>`,
                  }),
                );
                await page.goto(pageURL);
                const saved = await saveProduct(`#rejected-id-resurrection-${slug}-title`, "$45.00 · North Loom");
                assert.equal(saved.url, pageURL);
                assert.equal(saved.title, "Blue Coat — $45.00");
                assert.equal(saved.product?.sku, "SKU-BLUE");
                assert.equal(saved.product?.price, "$45.00");
                assert.equal(saved.product?.currency, "USD");
              }
            }
          }
        }
      });

      await suite.test("JSON-LD Service makesOffer stays excluded in either graph order while OnlineStore makesOffer works", async () => {
        for (const [slug, buildExtraNodes] of [
          [
            "service-first",
            () => [
              {
                "@type": "Service",
                name: "Extended Warranty",
                makesOffer: { "@type": "Offer", "@id": "#sale", price: "85.00", priceCurrency: "USD" },
              },
            ],
          ],
          [
            "service-last",
            () => [
              {
                "@type": "Service",
                name: "Extended Warranty",
                makesOffer: { "@type": "Offer", "@id": "#sale", price: "85.00", priceCurrency: "USD" },
              },
            ],
          ],
          [
            "untyped-service-makes-offer",
            () => [
              {
                "@id": "#plan",
                makesOffer: { "@type": "Offer", "@id": "#sale", price: "85.00", priceCurrency: "USD" },
              },
              { "@type": "Service", "@id": "#plan", name: "Extended Warranty" },
            ],
          ],
          [
            "untyped-product-service-itemoffered",
            (pageURL) => [
              {
                "@id": "#plan",
                makesOffer: { "@type": "Offer", "@id": "#sale", price: "85.00", priceCurrency: "USD" },
              },
              {
                "@type": "Product",
                name: "Red Carrier",
                url: pageURL.replace("variant=blue", "variant=red"),
                offers: {
                  "@type": "Offer",
                  price: "99.00",
                  priceCurrency: "USD",
                  itemOffered: { "@type": "Service", "@id": "#plan" },
                },
              },
            ],
          ],
          [
            "onlinestore-makes-offer",
            (pageURL) => [
              {
                "@type": "OnlineStore",
                name: "North Loom Direct",
                makesOffer: {
                  "@type": "Offer",
                  "@id": "#store-sale",
                  price: "45.00",
                  priceCurrency: "USD",
                  itemOffered: { "@id": "#blue" },
                  url: pageURL,
                },
              },
            ],
          ],
        ]) {
          const base = `https://shop.example/products/service-makes-offer-${slug}`;
          const pageURL = `${base}?variant=blue`;
          const extraNodes = buildExtraNodes(pageURL);
          const groupNode = slug === "onlinestore-makes-offer"
            ? {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: base,
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
                { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "SKU-BLUE", url: pageURL, offers: "#store-sale" },
              ],
            }
            : {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: base,
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "SKU-BLUE",
                  url: pageURL,
                  offers: [{ "@id": "#sale" }, { "@type": "Offer", price: "45.00", priceCurrency: "USD" }],
                },
              ],
            };
          const graph = slug === "service-last" ? [groupNode, ...extraNodes] : [...extraNodes, groupNode];
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="service-makes-offer-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#service-makes-offer-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD rejected same-origin listing never leaks its offer ID to the active product", async () => {
        for (const foreignType of ["Product", "ProductGroup"]) {
          for (const field of ["url", "mainEntityOfPage"]) {
            for (const [orderSlug, redFirst] of [
              ["red-first", true],
              ["blue-first", false],
            ]) {
              const slug = `${foreignType.toLowerCase()}-${field}-${orderSlug}`;
              const pageURL = `https://shop.example/products/same-origin-offer-leak-${slug}`;
              const redNode = {
                "@type": foreignType,
                name: "Red Coat",
                brand: "North Loom",
                sku: "SKU-RED",
                [field]: "https://shop.example/products/red-coat",
                offers: { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
              };
              const blueNode = {
                "@type": "Product",
                name: "Blue Coat",
                brand: "North Loom",
                sku: "SKU-BLUE",
                url: pageURL,
                offers: [
                  { "@id": "#red-offer" },
                  { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                ],
              };
              const graph = redFirst ? [redNode, blueNode] : [blueNode, redNode];
              await allSites.context.route(pageURL, (route) =>
                route.fulfill({
                  status: 200,
                  contentType: "text/html; charset=utf-8",
                  body: `<!doctype html>
<title>Blue Coat</title>
<link rel="canonical" href="${pageURL}">
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="same-origin-offer-leak-${slug}-title">Blue Coat</h1>`,
                }),
              );
              await page.goto(pageURL);
              const saved = await saveProduct(`#same-origin-offer-leak-${slug}-title`, "$45.00 · North Loom");
              assert.equal(saved.url, pageURL);
              assert.equal(saved.title, "Blue Coat — $45.00");
              assert.equal(saved.product?.sku, "SKU-BLUE");
              assert.equal(saved.product?.price, "$45.00");
              assert.equal(saved.product?.currency, "USD");
            }
          }
        }
        const mepVarBase = "https://shop.example/products/same-origin-mep-variant-leak";
        const mepVarPageURL = `${mepVarBase}?variant=blue`;
        await allSites.context.route(mepVarPageURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<link rel="canonical" href="${mepVarPageURL}">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "Product",
                  name: "Red Coat",
                  brand: "North Loom",
                  sku: "SKU-RED",
                  mainEntityOfPage: `${mepVarBase}?variant=red`,
                  offers: { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
                },
                {
                  "@type": "Product",
                  name: "Blue Coat",
                  brand: "North Loom",
                  sku: "SKU-BLUE",
                  url: mepVarPageURL,
                  offers: [
                    { "@id": "#red-offer" },
                    { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                  ],
                },
              ],
            })}</script>
<h1 id="same-origin-mep-variant-leak-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(mepVarPageURL);
        const mepVarSaved = await saveProduct("#same-origin-mep-variant-leak-title", "$45.00 · North Loom");
        assert.equal(mepVarSaved.url, mepVarPageURL);
        assert.equal(mepVarSaved.title, "Blue Coat — $45.00");
        assert.equal(mepVarSaved.product?.sku, "SKU-BLUE");
        assert.equal(mepVarSaved.product?.price, "$45.00");
        assert.equal(mepVarSaved.product?.currency, "USD");
      });

      await suite.test("JSON-LD IRI validation rejects double-hash and lone-surrogate URNs while preserving IPv6 authority IDs", async () => {
        const badBase = "https://shop.example/products/malformed-iri-components";
        const badPageURL = `${badBase}?variant=blue`;
        await allSites.context.route(badPageURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: badBase,
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "urn:sku:BLUE#part#two" } },
                { "@type": "Offer", price: "86.00", priceCurrency: "USD", itemOffered: "urn:sku:BLUE#part#two" },
                { "@type": "Offer", price: "87.00", priceCurrency: "USD", itemOffered: { "@id": "urn:sku:\uD800" } },
                { "@type": "Offer", price: "88.00", priceCurrency: "USD", itemOffered: "urn:sku:\uD800" },
                { "@type": "Offer", price: "89.00", priceCurrency: "USD", itemOffered: { "@id": "urn:sku:\uDC00" } },
                { "@type": "Offer", price: "90.00", priceCurrency: "USD", itemOffered: "urn:sku:[BLUE]" },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { sku: "SKU-BLUE" } },
              ],
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${badBase}?variant=red` },
                { "@type": "Product", name: "Blue Coat", sku: "SKU-BLUE", url: badPageURL },
              ],
            })}</script>
<h1 id="malformed-iri-components-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(badPageURL);
        const badSaved = await saveProduct("#malformed-iri-components-title", "$45.00 · North Loom");
        assert.equal(badSaved.url, badPageURL);
        assert.equal(badSaved.title, "Blue Coat — $45.00");
        assert.equal(badSaved.product?.sku, "SKU-BLUE");
        assert.equal(badSaved.product?.price, "$45.00");
        assert.equal(badSaved.product?.currency, "USD");

        for (const [slug, itemOffered] of [
          ["str", "ftp://[2001:db8::1]/coat"],
          ["obj", { "@id": "ftp://[2001:db8::1]/coat" }],
        ]) {
          const ipv6Base = `https://shop.example/products/ipv6-iri-${slug}`;
          const ipv6PageURL = `${ipv6Base}?variant=blue`;
          await allSites.context.route(ipv6PageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: ipv6Base,
                offers: [
                  { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { sku: "SKU-RED" } },
                  { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered },
                ],
                hasVariant: [
                  { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${ipv6Base}?variant=red` },
                  { "@type": "Product", "@id": "ftp://[2001:db8::1]/coat", name: "Blue Coat", sku: "SKU-BLUE", url: ipv6PageURL },
                ],
              })}</script>
<h1 id="ipv6-iri-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(ipv6PageURL);
          const ipv6Saved = await saveProduct(`#ipv6-iri-${slug}-title`, "$45.00 · North Loom");
          assert.equal(ipv6Saved.url, ipv6PageURL);
          assert.equal(ipv6Saved.title, "Blue Coat — $45.00");
          assert.equal(ipv6Saved.product?.sku, "SKU-BLUE");
          assert.equal(ipv6Saved.product?.price, "$45.00");
          assert.equal(ipv6Saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD rejected grandchild variant ID and ItemList invalid product ID cannot be resurrected", async () => {
        for (const mode of ["grandchild-inline", "grandchild-idless-offer"]) {
          for (const badField of ["url", "mainEntityOfPage"]) {
            for (const [kindSlug, badTail] of [
              ["malformed", 42],
              ["cross-origin", "https://elsewhere.example/coat"],
            ]) {
              for (const [orderSlug, foreignFirst] of [
                ["foreign-first", true],
                ["foreign-last", false],
              ]) {
                const slug = `${mode}-${badField}-${kindSlug}-${orderSlug}`;
                const pageURL = `https://shop.example/products/grandchild-rejected-${slug}`;
                const outerGroup = {
                  "@type": "ProductGroup",
                  "@id": "#outer",
                  name: "Outer Group",
                  hasVariant: [
                    {
                      "@type": "ProductGroup",
                      "@id": "#inner",
                      name: "Inner Group",
                      hasVariant: [
                        {
                          "@type": "Product",
                          "@id": "#bad",
                          name: "Rejected Grandchild",
                          [badField]: [pageURL, badTail],
                        },
                      ],
                    },
                  ],
                };
                const blueGroup = mode === "grandchild-inline"
                  ? {
                    "@type": "ProductGroup",
                    name: "Coat Group",
                    brand: "North Loom",
                    url: pageURL,
                    hasVariant: [
                      {
                        "@type": "Product",
                        "@id": "#bad",
                        name: "Red Coat",
                        sku: "SKU-RED",
                        offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
                      },
                      {
                        "@type": "Product",
                        "@id": "#blue",
                        name: "Blue Coat",
                        sku: "SKU-BLUE",
                        offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                      },
                    ],
                  }
                  : {
                    "@type": "ProductGroup",
                    name: "Coat Group",
                    brand: "North Loom",
                    url: pageURL,
                    hasVariant: [
                      {
                        "@type": "Product",
                        name: "Blue Coat",
                        sku: "SKU-BLUE",
                        url: pageURL,
                        offers: [
                          { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "#bad" } },
                          { "@type": "Offer", price: "86.00", priceCurrency: "USD", itemOffered: "#bad" },
                          { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                        ],
                      },
                    ],
                  };
                const graph = foreignFirst ? [outerGroup, blueGroup] : [blueGroup, outerGroup];
                await allSites.context.route(pageURL, (route) =>
                  route.fulfill({
                    status: 200,
                    contentType: "text/html; charset=utf-8",
                    body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="grandchild-rejected-${slug}-title">Blue Coat</h1>`,
                  }),
                );
                await page.goto(pageURL);
                const saved = await saveProduct(`#grandchild-rejected-${slug}-title`, "$45.00 · North Loom");
                assert.equal(saved.url, pageURL);
                assert.equal(saved.title, "Blue Coat — $45.00");
                assert.equal(saved.product?.sku, "SKU-BLUE");
                assert.equal(saved.product?.price, "$45.00");
                assert.equal(saved.product?.currency, "USD");
              }
            }
          }
        }

        for (const [orderSlug, listFirst] of [
          ["list-first", true],
          ["list-last", false],
        ]) {
          const itemListPageURL = `https://shop.example/products/itemlist-invalid-inline-${orderSlug}`;
          const itemListNode = {
            "@type": "ItemList",
            itemListElement: [
              {
                "@type": "Product",
                "@id": "#bad",
                name: "Bad ItemList Coat",
                url: [itemListPageURL, 42],
              },
            ],
          };
          const blueGroupNode = {
            "@type": "ProductGroup",
            name: "Coat Group",
            brand: "North Loom",
            url: itemListPageURL,
            hasVariant: [
              {
                "@type": "Product",
                "@id": "#bad",
                name: "Red Coat",
                sku: "SKU-RED",
                offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
              },
              {
                "@type": "Product",
                "@id": "#blue",
                name: "Blue Coat",
                sku: "SKU-BLUE",
                offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              },
            ],
          };
          const graph = listFirst ? [itemListNode, blueGroupNode] : [blueGroupNode, itemListNode];
          await allSites.context.route(itemListPageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="itemlist-invalid-inline-${orderSlug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(itemListPageURL);
          const saved = await saveProduct(`#itemlist-invalid-inline-${orderSlug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, itemListPageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD off-path group referenced child and active WebPage mainEntity without URL do not leak offers", async () => {
        for (const field of ["url", "mainEntityOfPage"]) {
          for (const hasCanonical of [true, false]) {
            for (const [orderSlug, redFirst] of [
              ["red-first", true],
              ["blue-first", false],
            ]) {
              const slug = `${field}-${hasCanonical ? "canon" : "nocanon"}-${orderSlug}`;
              const pageURL = `https://shop.example/products/offpath-ref-child-${slug}`;
              const redGroup = {
                "@type": "ProductGroup",
                "@id": "#red-group",
                name: "Red Coat Group",
                [field]: "https://shop.example/products/red-coat",
                hasVariant: [{ "@id": "#red-child" }],
              };
              const redChild = {
                "@type": "Product",
                "@id": "#red-child",
                name: "Red Child Coat",
                sku: "SKU-RED",
                offers: { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
              };
              const blueNode = {
                "@type": "Product",
                name: "Blue Coat",
                brand: "North Loom",
                sku: "SKU-BLUE",
                url: pageURL,
                offers: [
                  { "@id": "#red-offer" },
                  { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                ],
              };
              const graph = redFirst ? [redGroup, redChild, blueNode] : [blueNode, redChild, redGroup];
              await allSites.context.route(pageURL, (route) =>
                route.fulfill({
                  status: 200,
                  contentType: "text/html; charset=utf-8",
                  body: `<!doctype html>
<title>Blue Coat</title>
${hasCanonical ? `<link rel="canonical" href="${pageURL}">` : ""}
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="offpath-ref-child-${slug}-title">Blue Coat</h1>`,
                }),
              );
              await page.goto(pageURL);
              const saved = await saveProduct(`#offpath-ref-child-${slug}-title`, "$45.00 · North Loom");
              assert.equal(saved.url, pageURL);
              assert.equal(saved.title, "Blue Coat — $45.00");
              assert.equal(saved.product?.sku, "SKU-BLUE");
              assert.equal(saved.product?.price, "$45.00");
              assert.equal(saved.product?.currency, "USD");
            }
          }
        }

        for (const [orderSlug, redFirst] of [
          ["red-first", true],
          ["blue-first", false],
        ]) {
          const pageURL = `https://shop.example/products/urlless-main-entity-${orderSlug}`;
          const webPageNode = {
            "@type": "WebPage",
            url: pageURL,
            mainEntity: { "@id": "#blue" },
          };
          const blueNode = {
            "@type": "Product",
            "@id": "#blue",
            name: "Blue Coat",
            brand: "North Loom",
            sku: "SKU-BLUE",
            offers: [
              { "@id": "#red-offer" },
              { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
            ],
          };
          const redNode = {
            "@type": "Product",
            name: "Red Coat",
            sku: "SKU-RED",
            url: "https://shop.example/products/red-coat",
            offers: { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
          };
          const graph = redFirst ? [webPageNode, redNode, blueNode] : [webPageNode, blueNode, redNode];
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="urlless-main-entity-${orderSlug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#urlless-main-entity-${orderSlug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD malformed offer array entry cannot unlock sibling offer indexing on canonical hash route", async () => {
        for (const [orderSlug, redFirst] of [
          ["red-first", true],
          ["blue-first", false],
        ]) {
          const base = `https://shop.example/products/hash-malformed-${orderSlug}`;
          const pageURL = `${base}#/blue`;
          const redNode = {
            "@type": "Product",
            name: "Red Coat",
            brand: "North Loom",
            sku: "SKU-RED",
            url: base,
            offers: [
              { "@type": "Offer", url: [pageURL, 42], price: "99.00", priceCurrency: "USD" },
              { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
            ],
          };
          const blueNode = {
            "@type": "Product",
            name: "Blue Coat",
            brand: "North Loom",
            sku: "SKU-BLUE",
            url: pageURL,
            offers: [
              { "@id": "#red-offer" },
              { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
            ],
          };
          const graph = redFirst ? [redNode, blueNode] : [blueNode, redNode];
          await allSites.context.route(base, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<link rel="canonical" href="${pageURL}">
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="hash-malformed-${orderSlug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#hash-malformed-${orderSlug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD split multi-typed Service excludes Organization makesOffer in either graph order", async () => {
        for (const [slug, buildSplitExtra] of [
          ["top-product-service-first", () => [{ "@type": ["Product", "Service"], "@id": "#org", name: "Warranty" }]],
          ["top-product-service-last", () => [{ "@type": ["Product", "Service"], "@id": "#org", name: "Warranty" }]],
          ["top-offer-broadcast-first", () => [{ "@type": ["Offer", "BroadcastService"], "@id": "#org", price: "99.00" }]],
          ["top-offer-broadcast-last", () => [{ "@type": ["Offer", "BroadcastService"], "@id": "#org", price: "99.00" }]],
          [
            "itemoffered-product-service",
            (pageURL) => [
              {
                "@type": "Product",
                name: "Carrier",
                url: pageURL.replace("variant=blue", "variant=red"),
                offers: {
                  "@type": "Offer",
                  price: "99.00",
                  priceCurrency: "USD",
                  itemOffered: { "@type": ["Product", "Service"], "@id": "#org" },
                },
              },
            ],
          ],
          [
            "webpage-makesoffer-broadcast",
            (pageURL) => [
              {
                "@type": "WebPage",
                url: pageURL,
                makesOffer: { "@type": ["Offer", "BroadcastService"], "@id": "#org", price: "99.00" },
              },
            ],
          ],
        ]) {
          const base = `https://shop.example/products/split-service-${slug}`;
          const pageURL = `${base}?variant=blue`;
          const orgNode = {
            "@type": "Organization",
            "@id": "#org",
            name: "North Loom",
            makesOffer: { "@type": "Offer", "@id": "#sale", price: "85.00", priceCurrency: "USD" },
          };
          const groupNode = {
            "@type": "ProductGroup",
            name: "Coat Group",
            brand: "North Loom",
            url: base,
            hasVariant: [
              { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
              {
                "@type": "Product",
                "@id": "#blue",
                name: "Blue Coat",
                sku: "SKU-BLUE",
                url: pageURL,
                offers: [{ "@id": "#sale" }, { "@type": "Offer", price: "45.00", priceCurrency: "USD" }],
              },
            ],
          };
          const splitExtra = buildSplitExtra(pageURL);
          const graph = slug.endsWith("-first") ? [...splitExtra, orgNode, groupNode] : [orgNode, groupNode, ...splitExtra];
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="split-service-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#split-service-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD split valid ProductGroup and Schema.org LocalBusiness sellers preserve referenced prices", async () => {
        for (const [orderSlug, urlFirst] of [
          ["url-first", true],
          ["mep-first", false],
        ]) {
          const pageURL = `https://shop.example/products/split-group-${orderSlug}`;
          const partWithUrl = {
            "@type": "ProductGroup",
            "@id": "#group",
            name: "Coat Group",
            brand: "North Loom",
            url: "https://shop.example/catalog/coat",
            offers: {
              "@type": "Offer",
              "@id": "#blue-offer",
              price: "45.00",
              priceCurrency: "USD",
              itemOffered: { "@id": "#blue" },
            },
            hasVariant: [
              {
                "@type": "Product",
                "@id": "#blue",
                name: "Blue Coat",
                sku: "SKU-BLUE",
                offers: "#blue-offer",
              },
            ],
          };
          const partWithMep = {
            "@type": "ProductGroup",
            "@id": "#group",
            mainEntityOfPage: pageURL,
          };
          const graph = urlFirst ? [partWithUrl, partWithMep] : [partWithMep, partWithUrl];
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="split-group-${orderSlug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#split-group-${orderSlug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, "https://shop.example/catalog/coat");
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }

        for (const sellerType of ["Restaurant", "Hotel", "ConvenienceStore"]) {
          for (const [orderSlug, sellerFirst] of [
            ["seller-first", true],
            ["group-first", false],
          ]) {
            const slug = `${sellerType.toLowerCase()}-${orderSlug}`;
            const base = `https://shop.example/products/localbusiness-seller-${slug}`;
            const pageURL = `${base}?variant=blue`;
            const sellerNode = {
              "@type": sellerType,
              name: "North Loom Hospitality",
              makesOffer: {
                "@type": "Offer",
                "@id": "#seller-sale",
                price: "45.00",
                priceCurrency: "USD",
                itemOffered: { "@id": "#blue" },
                url: pageURL,
              },
            };
            const groupNode = {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: base,
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
                { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "SKU-BLUE", url: pageURL, offers: "#seller-sale" },
              ],
            };
            const graph = sellerFirst ? [sellerNode, groupNode] : [groupNode, sellerNode];
            await allSites.context.route(pageURL, (route) =>
              route.fulfill({
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="localbusiness-seller-${slug}-title">Blue Coat</h1>`,
              }),
            );
            await page.goto(pageURL);
            const saved = await saveProduct(`#localbusiness-seller-${slug}-title`, "$45.00 · North Loom");
            assert.equal(saved.url, pageURL);
            assert.equal(saved.title, "Blue Coat — $45.00");
            assert.equal(saved.product?.sku, "SKU-BLUE");
            assert.equal(saved.product?.price, "$45.00");
            assert.equal(saved.product?.currency, "USD");
          }
        }
      });

      await suite.test("JSON-LD IRI validation rejects supplementary noncharacters, path private-use chars, and double-at authorities", async () => {
        const badBase = "https://shop.example/products/iri-codepoints-and-auth";
        const badPageURL = `${badBase}?variant=blue`;
        await allSites.context.route(badPageURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: badBase,
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "urn:sku:a\u{1FFFE}" } },
                { "@type": "Offer", price: "86.00", priceCurrency: "USD", itemOffered: "urn:sku:a\u{1FFFE}" },
                { "@type": "Offer", price: "87.00", priceCurrency: "USD", itemOffered: { "@id": "urn:sku:a\u{10FFFF}" } },
                { "@type": "Offer", price: "88.00", priceCurrency: "USD", itemOffered: "urn:sku:a\u{10FFFF}" },
                { "@type": "Offer", price: "89.00", priceCurrency: "USD", itemOffered: { "@id": "https://shop.example/\uE000" } },
                { "@type": "Offer", price: "90.00", priceCurrency: "USD", itemOffered: "https://shop.example/\uE000" },
                { "@type": "Offer", price: "91.00", priceCurrency: "USD", itemOffered: { "@id": "ftp://user@@[::1]/coat" } },
                { "@type": "Offer", price: "92.00", priceCurrency: "USD", itemOffered: "ftp://user@@[::1]/coat" },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { sku: "SKU-BLUE" } },
              ],
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${badBase}?variant=red` },
                { "@type": "Product", name: "Blue Coat", sku: "SKU-BLUE", url: badPageURL },
              ],
            })}</script>
<h1 id="iri-codepoints-and-auth-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(badPageURL);
        const badSaved = await saveProduct("#iri-codepoints-and-auth-title", "$45.00 · North Loom");
        assert.equal(badSaved.url, badPageURL);
        assert.equal(badSaved.title, "Blue Coat — $45.00");
        assert.equal(badSaved.product?.sku, "SKU-BLUE");
        assert.equal(badSaved.product?.price, "$45.00");
        assert.equal(badSaved.product?.currency, "USD");

        for (const [slug, validId] of [
          ["surrogate-pair", "urn:sku:\u{1F600}"],
          ["ftp-userinfo-ipv6", "ftp://user@[2001:db8::1]/coat"],
        ]) {
          const validBase = `https://shop.example/products/valid-iri-${slug}`;
          const validPageURL = `${validBase}?variant=blue`;
          await allSites.context.route(validPageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: validBase,
                offers: [
                  { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { sku: "SKU-RED" } },
                  { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": validId } },
                ],
                hasVariant: [
                  { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${validBase}?variant=red` },
                  { "@type": "Product", "@id": validId, name: "Blue Coat", sku: "SKU-BLUE", url: validPageURL },
                ],
              })}</script>
<h1 id="valid-iri-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(validPageURL);
          const validSaved = await saveProduct(`#valid-iri-${slug}-title`, "$45.00 · North Loom");
          assert.equal(validSaved.url, validPageURL);
          assert.equal(validSaved.title, "Blue Coat — $45.00");
          assert.equal(validSaved.product?.sku, "SKU-BLUE");
          assert.equal(validSaved.product?.price, "$45.00");
          assert.equal(validSaved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD inline intermediate ProductGroup isolates off-path child offers while preserving valid active-child groups", async () => {
        for (const field of ["url", "mainEntityOfPage"]) {
          for (const hasCanonical of [true, false]) {
            for (const linkMode of ["hasVariant-anon", "hasVariant-id", "isVariantOf-id", "three-level-chain"]) {
              for (const [orderSlug, redFirst] of [
                ["red-first", true],
                ["blue-first", false],
              ]) {
                const slug = `${field}-${hasCanonical ? "canon" : "nocanon"}-${linkMode}-${orderSlug}`;
                const pageURL = `https://shop.example/products/inline-mid-group-${slug}`;
                let intermediateGroup;
                let redChild;
                if (linkMode === "hasVariant-anon") {
                  intermediateGroup = {
                    "@type": "ProductGroup",
                    hasVariant: [{ "@id": "#red-child" }],
                  };
                  redChild = {
                    "@type": "Product",
                    "@id": "#red-child",
                    name: "Red Child Coat",
                    sku: "SKU-RED",
                    offers: { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
                  };
                } else if (linkMode === "hasVariant-id") {
                  intermediateGroup = {
                    "@type": "ProductGroup",
                    "@id": "#mid-group",
                    hasVariant: [{ "@id": "#red-child" }],
                  };
                  redChild = {
                    "@type": "Product",
                    "@id": "#red-child",
                    name: "Red Child Coat",
                    sku: "SKU-RED",
                    offers: { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
                  };
                } else if (linkMode === "isVariantOf-id") {
                  intermediateGroup = {
                    "@type": "ProductGroup",
                    "@id": "#mid-group",
                  };
                  redChild = {
                    "@type": "Product",
                    "@id": "#red-child",
                    name: "Red Child Coat",
                    sku: "SKU-RED",
                    isVariantOf: { "@id": "#mid-group" },
                    offers: { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
                  };
                } else {
                  intermediateGroup = {
                    "@type": "ProductGroup",
                    hasVariant: [
                      {
                        "@type": "ProductGroup",
                        hasVariant: [{ "@id": "#red-child" }],
                      },
                    ],
                  };
                  redChild = {
                    "@type": "Product",
                    "@id": "#red-child",
                    name: "Red Child Coat",
                    sku: "SKU-RED",
                    offers: { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
                  };
                }
                const redGroup = {
                  "@type": "ProductGroup",
                  "@id": "#red-group",
                  name: "Red Coat Group",
                  [field]: "https://shop.example/products/red-coat",
                  hasVariant: [intermediateGroup],
                };
                const blueNode = {
                  "@type": "Product",
                  name: "Blue Coat",
                  brand: "North Loom",
                  sku: "SKU-BLUE",
                  url: pageURL,
                  offers: [
                    { "@id": "#red-offer" },
                    { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                  ],
                };
                const graph = redFirst ? [redGroup, redChild, blueNode] : [blueNode, redChild, redGroup];
                await allSites.context.route(pageURL, (route) =>
                  route.fulfill({
                    status: 200,
                    contentType: "text/html; charset=utf-8",
                    body: `<!doctype html>
<title>Blue Coat</title>
${hasCanonical ? `<link rel="canonical" href="${pageURL}">` : ""}
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="inline-mid-group-${slug}-title">Blue Coat</h1>`,
                  }),
                );
                await page.goto(pageURL);
                const saved = await saveProduct(`#inline-mid-group-${slug}-title`, "$45.00 · North Loom");
                assert.equal(saved.url, pageURL);
                assert.equal(saved.title, "Blue Coat — $45.00");
                assert.equal(saved.product?.sku, "SKU-BLUE");
                assert.equal(saved.product?.price, "$45.00");
                assert.equal(saved.product?.currency, "USD");
              }
            }
          }
        }

        const nestedActiveBase = "https://shop.example/products/inline-mid-valid-group";
        const nestedActiveURL = `${nestedActiveBase}?variant=blue`;
        await allSites.context.route(nestedActiveURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<link rel="canonical" href="${nestedActiveURL}">
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "ProductGroup",
                  name: "Coat Group",
                  brand: "North Loom",
                  url: "https://shop.example/catalog/coat-group",
                  offers: {
                    "@type": "Offer",
                    "@id": "#group-blue-offer",
                    price: "45.00",
                    priceCurrency: "USD",
                    itemOffered: { "@id": "#blue" },
                  },
                  hasVariant: [
                    {
                      "@type": "ProductGroup",
                      hasVariant: [{ "@id": "#blue" }],
                    },
                  ],
                },
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  brand: "North Loom",
                  sku: "SKU-BLUE",
                  url: nestedActiveURL,
                  offers: "#group-blue-offer",
                },
              ],
            })}</script>
<h1 id="inline-mid-valid-group-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(nestedActiveURL);
        const nestedActiveSaved = await saveProduct("#inline-mid-valid-group-title", "$45.00 · North Loom");
        assert.equal(nestedActiveSaved.url, nestedActiveURL);
        assert.equal(nestedActiveSaved.title, "Blue Coat — $45.00");
        assert.equal(nestedActiveSaved.product?.sku, "SKU-BLUE");
        assert.equal(nestedActiveSaved.product?.price, "$45.00");
        assert.equal(nestedActiveSaved.product?.currency, "USD");
      });

      await suite.test("JSON-LD split Service declaration inside inline hasVariant excludes seller makesOffer in either graph order", async () => {
        for (const serviceType of ["Service", "FinancialProduct"]) {
          for (const [orderSlug, orgFirst] of [
            ["org-first", true],
            ["group-first", false],
          ]) {
            const slug = `${serviceType.toLowerCase()}-${orderSlug}`;
            const base = `https://shop.example/products/hasvariant-split-service-${slug}`;
            const pageURL = `${base}?variant=blue`;
            const orgNode = {
              "@type": "Organization",
              "@id": "#seller",
              name: "North Loom Financial",
              makesOffer: { "@type": "Offer", "@id": "#seller-offer", price: "85.00", priceCurrency: "USD" },
            };
            const groupNode = {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: base,
              hasVariant: [
                {
                  "@type": ["Product", serviceType],
                  "@id": "#seller",
                  name: "Protection Add-On",
                  url: `${base}?variant=protection`,
                },
                {
                  "@type": "Product",
                  "@id": "#red",
                  name: "Red Coat",
                  sku: "SKU-RED",
                  url: `${base}?variant=red`,
                },
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "SKU-BLUE",
                  url: pageURL,
                  offers: [
                    { "@id": "#seller-offer" },
                    { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                  ],
                },
              ],
            };
            const graph = orgFirst ? [orgNode, groupNode] : [groupNode, orgNode];
            await allSites.context.route(pageURL, (route) =>
              route.fulfill({
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="hasvariant-split-service-${slug}-title">Blue Coat</h1>`,
              }),
            );
            await page.goto(pageURL);
            const saved = await saveProduct(`#hasvariant-split-service-${slug}-title`, "$45.00 · North Loom");
            assert.equal(saved.url, pageURL);
            assert.equal(saved.title, "Blue Coat — $45.00");
            assert.equal(saved.product?.sku, "SKU-BLUE");
            assert.equal(saved.product?.price, "$45.00");
            assert.equal(saved.product?.currency, "USD");
          }
        }
      });

      await suite.test("JSON-LD deep hasVariant truncation fails closed against unverified rejected IDs", async () => {
        const makeDeepRejectedGroup = (leaf, levels) => {
          let current = leaf;
          for (let i = 0; i < levels; i += 1) {
            current = { "@type": "ProductGroup", hasVariant: [current] };
          }
          return current;
        };
        for (const [modeSlug, variantQuery, topLevelBad] of [
          ["plain", "", false],
          ["variant-param", "?variant=blue", false],
          ["top-level-offer", "?variant=blue", true],
        ]) {
          const base = `https://shop.example/products/deep-hasvariant-trunc-${modeSlug}`;
          const pageURL = `${base}${variantQuery}`;
          const deepOther = makeDeepRejectedGroup(
            { "@type": "Product", "@id": "#bad", name: "Evil Bad Coat", url: "https://evil.example/bad" },
            17,
          );
          const graph = [
            {
              "@type": "WebPage",
              url: `${base}/other`,
              mainEntity: {
                "@type": "Product",
                name: "Other Coat",
                hasVariant: [deepOther],
              },
            },
            {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: pageURL,
              hasVariant: topLevelBad
                ? [
                  {
                    "@type": "Product",
                    "@id": "#blue",
                    name: "Blue Coat",
                    sku: "SKU-BLUE",
                    url: pageURL,
                    offers: [
                      { "@id": "#bad-offer" },
                      { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                    ],
                  },
                ]
                : (variantQuery
                  ? [
                    {
                      "@type": "Product",
                      "@id": "#bad",
                      name: "Red Coat",
                      sku: "SKU-RED",
                      offers: { "@type": "Offer", url: pageURL, price: "85.00", priceCurrency: "USD" },
                    },
                    {
                      "@type": "Product",
                      "@id": "#blue",
                      name: "Blue Coat",
                      sku: "SKU-BLUE",
                      mainEntityOfPage: pageURL,
                      offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                    },
                  ]
                  : [
                    {
                      "@type": "Product",
                      "@id": "#bad",
                      name: "Red Coat",
                      sku: "SKU-RED",
                      offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" },
                    },
                    {
                      "@type": "Product",
                      name: "Blue Coat",
                      sku: "SKU-BLUE",
                      offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                    },
                  ]),
            },
          ];
          if (topLevelBad) {
            graph.push({
              "@type": "Product",
              "@id": "#bad",
              name: "Red Coat",
              sku: "SKU-RED",
              offers: { "@type": "Offer", "@id": "#bad-offer", price: "85.00", priceCurrency: "USD" },
            });
          }
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="deep-hasvariant-trunc-${modeSlug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#deep-hasvariant-trunc-${modeSlug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD malformed % escape and @type: null offer entries cannot unlock sibling offers on canonical hash route", async () => {
        for (const [kindSlug, buildBadOffer] of [
          ["bad-pct", (base) => ({ "@type": "Offer", url: `${base}?noise=%ZZ#/blue`, price: "99.00", priceCurrency: "USD" })],
          ["null-type", (_base, pageURL) => ({ "@type": null, url: pageURL, price: "99.00", priceCurrency: "USD" })],
        ]) {
          for (const [orderSlug, redFirst] of [
            ["red-first", true],
            ["blue-first", false],
          ]) {
            const base = `https://shop.example/products/hash-malformed-${kindSlug}-${orderSlug}`;
            const pageURL = `${base}#/blue`;
            const redNode = {
              "@type": "Product",
              name: "Red Coat",
              brand: "North Loom",
              sku: "SKU-RED",
              url: base,
              offers: [
                buildBadOffer(base, pageURL),
                { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
              ],
            };
            const blueNode = {
              "@type": "Product",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "SKU-BLUE",
              url: pageURL,
              offers: [
                { "@id": "#red-offer" },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              ],
            };
            const graph = redFirst ? [redNode, blueNode] : [blueNode, redNode];
            await allSites.context.route(base, (route) =>
              route.fulfill({
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: `<!doctype html>
<title>Blue Coat</title>
<link rel="canonical" href="${pageURL}">
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="hash-malformed-${kindSlug}-${orderSlug}-title">Blue Coat</h1>`,
              }),
            );
            await page.goto(pageURL);
            const saved = await saveProduct(`#hash-malformed-${kindSlug}-${orderSlug}-title`, "$45.00 · North Loom");
            assert.equal(saved.url, pageURL);
            assert.equal(saved.title, "Blue Coat — $45.00");
            assert.equal(saved.product?.sku, "SKU-BLUE");
            assert.equal(saved.product?.price, "$45.00");
            assert.equal(saved.product?.currency, "USD");
          }
        }
      });

      await suite.test("JSON-LD four-way split primary ProductGroup with active WebPage.mainEntity keeps group offers", async () => {
        for (const [orderSlug, hasVariantFirst] of [
          ["hasvariant-first", true],
          ["forward", false],
        ]) {
          const base = `https://shop.example/products/four-way-split-${orderSlug}`;
          const pageURL = `${base}?variant=blue`;
          const declNameUrl = {
            "@type": "ProductGroup",
            "@id": "#group",
            name: "Coat Group",
            brand: "North Loom",
            url: "https://shop.example/catalog/coat",
          };
          const declMep = {
            "@type": "ProductGroup",
            "@id": "#group",
            mainEntityOfPage: pageURL,
          };
          const declVariants = {
            "@type": "ProductGroup",
            "@id": "#group",
            hasVariant: [
              { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
              { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "SKU-BLUE", url: pageURL },
            ],
          };
          const declOffers = {
            "@type": "ProductGroup",
            "@id": "#group",
            offers: [
              { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "#red" } },
              { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } },
            ],
          };
          const webPage = {
            "@type": "WebPage",
            url: pageURL,
            mainEntity: { "@id": "#group" },
          };
          const graph = hasVariantFirst
            ? [declVariants, declNameUrl, declOffers, declMep, webPage]
            : [declNameUrl, declMep, declVariants, declOffers, webPage];
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="four-way-split-${orderSlug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#four-way-split-${orderSlug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD IRI validation rejects whitespace-padded controls and preserves valid IPvFuture literals", async () => {
        const ctrlBase = "https://shop.example/products/iri-control-padding";
        const ctrlPageURL = `${ctrlBase}?variant=blue`;
        await allSites.context.route(ctrlPageURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: ctrlBase,
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "urn:sku:a\t" } },
                { "@type": "Offer", price: "86.00", priceCurrency: "USD", itemOffered: "urn:sku:a\t" },
                { "@type": "Offer", price: "87.00", priceCurrency: "USD", itemOffered: { "@id": "\turn:sku:a" } },
                { "@type": "Offer", price: "88.00", priceCurrency: "USD", itemOffered: { "@id": "urn:sku:a\n" } },
                { "@type": "Offer", price: "89.00", priceCurrency: "USD", itemOffered: { "@id": "urn:sku:a " } },
                { "@type": "Offer", price: "90.00", priceCurrency: "USD", itemOffered: { "@id": "example://[v1.]/coat" } },
                { "@type": "Offer", price: "91.00", priceCurrency: "USD", itemOffered: { "@id": "example://[vZZ.a]/coat" } },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { sku: "SKU-BLUE" } },
              ],
              hasVariant: [
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${ctrlBase}?variant=red` },
                { "@type": "Product", name: "Blue Coat", sku: "SKU-BLUE", url: ctrlPageURL },
              ],
            })}</script>
<h1 id="iri-control-padding-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(ctrlPageURL);
        const ctrlSaved = await saveProduct("#iri-control-padding-title", "$45.00 · North Loom");
        assert.equal(ctrlSaved.url, ctrlPageURL);
        assert.equal(ctrlSaved.title, "Blue Coat — $45.00");
        assert.equal(ctrlSaved.product?.sku, "SKU-BLUE");
        assert.equal(ctrlSaved.product?.price, "$45.00");
        assert.equal(ctrlSaved.product?.currency, "USD");

        for (const [slug, itemOffered] of [
          ["str", "example://[v1.a]/coat"],
          ["obj", { "@id": "example://[v1.a]/coat" }],
        ]) {
          const ipvFutureBase = `https://shop.example/products/ipvfuture-iri-${slug}`;
          const ipvFuturePageURL = `${ipvFutureBase}?variant=blue`;
          await allSites.context.route(ipvFuturePageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: ipvFutureBase,
                offers: [
                  { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { sku: "SKU-RED" } },
                  { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered },
                ],
                hasVariant: [
                  { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${ipvFutureBase}?variant=red` },
                  { "@type": "Product", "@id": "example://[v1.a]/coat", name: "Blue Coat", sku: "SKU-BLUE", url: ipvFuturePageURL },
                ],
              })}</script>
<h1 id="ipvfuture-iri-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(ipvFuturePageURL);
          const ipvFutureSaved = await saveProduct(`#ipvfuture-iri-${slug}-title`, "$45.00 · North Loom");
          assert.equal(ipvFutureSaved.url, ipvFuturePageURL);
          assert.equal(ipvFutureSaved.title, "Blue Coat — $45.00");
          assert.equal(ipvFutureSaved.product?.sku, "SKU-BLUE");
          assert.equal(ipvFutureSaved.product?.price, "$45.00");
          assert.equal(ipvFutureSaved.product?.currency, "USD");
        }
      });

      await suite.test("JSON-LD foreign intermediate group cannot promote offers via active grandchild and inline isVariantOf parents stay isolated", async () => {
        for (const [orderSlug, outerFirst] of [
          ["outer-first", true],
          ["blue-first", false],
        ]) {
          const pageURL = `https://shop.example/products/foreign-mid-promo-${orderSlug}`;
          const outerGroup = {
            "@type": "ProductGroup",
            "@id": "#outer",
            name: "Outer Group",
            url: "https://shop.example/products/red-outer",
            offers: { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
            hasVariant: [{ "@id": "#mid" }],
          };
          const midGroup = {
            "@type": "ProductGroup",
            "@id": "#mid",
            name: "Mid Group",
            mainEntityOfPage: "https://shop.example/products/mid-other",
            hasVariant: [{ "@id": "#blue" }],
          };
          const blueNode = {
            "@type": "Product",
            "@id": "#blue",
            name: "Blue Coat",
            brand: "North Loom",
            sku: "SKU-BLUE",
            url: pageURL,
            offers: [
              { "@id": "#red-offer" },
              { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
            ],
          };
          const graph = outerFirst ? [outerGroup, midGroup, blueNode] : [blueNode, midGroup, outerGroup];
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<link rel="canonical" href="${pageURL}">
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="foreign-mid-promo-${orderSlug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#foreign-mid-promo-${orderSlug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }

        for (const parentKind of ["inline-id", "inline-anon"]) {
          for (const [orderSlug, redFirst] of [
            ["red-first", true],
            ["blue-first", false],
          ]) {
            const slug = `${parentKind}-${orderSlug}`;
            const pageURL = `https://shop.example/products/inline-isvariantof-${slug}`;
            const parentObj = {
              "@type": "ProductGroup",
              ...(parentKind === "inline-id" ? { "@id": "#inline-parent" } : {}),
              name: "Off-Page Parent",
              mainEntityOfPage: "https://shop.example/products/red-parent",
            };
            const redNode = {
              "@type": "Product",
              "@id": "#red",
              name: "Red Coat",
              sku: "SKU-RED",
              isVariantOf: parentObj,
              offers: { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
            };
            const blueNode = {
              "@type": "Product",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "SKU-BLUE",
              url: pageURL,
              offers: [
                { "@id": "#red-offer" },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              ],
            };
            const graph = redFirst ? [redNode, blueNode] : [blueNode, redNode];
            await allSites.context.route(pageURL, (route) =>
              route.fulfill({
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="inline-isvariantof-${slug}-title">Blue Coat</h1>`,
              }),
            );
            await page.goto(pageURL);
            const saved = await saveProduct(`#inline-isvariantof-${slug}-title`, "$45.00 · North Loom");
            assert.equal(saved.url, pageURL);
            assert.equal(saved.title, "Blue Coat — $45.00");
            assert.equal(saved.product?.sku, "SKU-BLUE");
            assert.equal(saved.product?.price, "$45.00");
            assert.equal(saved.product?.currency, "USD");
          }
        }
      });

      await suite.test("JSON-LD unresolved second parent, orphan cycle, and truncated seller scan isolate unverified offers", async () => {
        for (const mode of ["missing-second-parent", "orphan-cycle"]) {
          for (const [orderSlug, redFirst] of [
            ["red-first", true],
            ["blue-first", false],
          ]) {
            const slug = `${mode}-${orderSlug}`;
            const pageURL = `https://shop.example/products/unanchored-parent-${slug}`;
            const blueNode = {
              "@type": "Product",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "SKU-BLUE",
              url: pageURL,
              offers: [
                { "@id": "#red-offer" },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              ],
            };
            const redNodes = mode === "missing-second-parent"
              ? [
                {
                  "@type": "ProductGroup",
                  "@id": "#off-group",
                  url: "https://shop.example/products/red-group",
                  hasVariant: [{ "@id": "#red" }],
                },
                {
                  "@type": "Product",
                  "@id": "#red",
                  name: "Red Coat",
                  sku: "SKU-RED",
                  isVariantOf: { "@id": "#missing" },
                  offers: { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
                },
              ]
              : [
                {
                  "@type": "ProductGroup",
                  "@id": "#cycle-a",
                  isVariantOf: { "@id": "#cycle-b" },
                  hasVariant: [{ "@id": "#red" }],
                },
                {
                  "@type": "ProductGroup",
                  "@id": "#cycle-b",
                  isVariantOf: { "@id": "#cycle-a" },
                },
                {
                  "@type": "Product",
                  "@id": "#red",
                  name: "Red Coat",
                  sku: "SKU-RED",
                  offers: { "@type": "Offer", "@id": "#red-offer", price: "85.00", priceCurrency: "USD" },
                },
              ];
            const graph = redFirst ? [...redNodes, blueNode] : [blueNode, ...redNodes];
            await allSites.context.route(pageURL, (route) =>
              route.fulfill({
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="unanchored-parent-${slug}-title">Blue Coat</h1>`,
              }),
            );
            await page.goto(pageURL);
            const saved = await saveProduct(`#unanchored-parent-${slug}-title`, "$45.00 · North Loom");
            assert.equal(saved.url, pageURL);
            assert.equal(saved.title, "Blue Coat — $45.00");
            assert.equal(saved.product?.sku, "SKU-BLUE");
            assert.equal(saved.product?.price, "$45.00");
            assert.equal(saved.product?.currency, "USD");
          }
        }

        const makeDeepServiceGroup = (leaf, levels) => {
          let current = leaf;
          for (let i = 0; i < levels; i += 1) {
            current = { "@type": "ProductGroup", hasVariant: [current] };
          }
          return current;
        };
        for (const truncMode of ["deep-30", "script-17"]) {
          for (const [orderSlug, orgFirst] of [
            ["org-first", true],
            ["group-first", false],
          ]) {
            const slug = `${truncMode}-${orderSlug}`;
            const base = `https://shop.example/products/trunc-seller-${slug}`;
            const pageURL = `${base}?variant=blue`;
            const orgNode = {
              "@type": "Organization",
              "@id": "#seller",
              name: "North Loom Financial",
              makesOffer: { "@type": "Offer", "@id": "#seller-offer", price: "85.00", priceCurrency: "USD" },
            };
            const splitServiceLeaf = {
              "@type": ["Product", "Service"],
              "@id": "#seller",
              name: "Protection Add-On",
              url: `${base}?variant=protection`,
            };
            const groupNode = {
              "@type": "ProductGroup",
              name: "Coat Group",
              brand: "North Loom",
              url: base,
              hasVariant: [
                ...(truncMode === "deep-30" ? [makeDeepServiceGroup(splitServiceLeaf, 30)] : []),
                { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` },
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  sku: "SKU-BLUE",
                  url: pageURL,
                  offers: [
                    { "@id": "#seller-offer" },
                    { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                  ],
                },
              ],
            };
            const graph = orgFirst ? [orgNode, groupNode] : [groupNode, orgNode];
            const extraScripts = truncMode === "script-17"
              ? [
                ...Array.from({ length: 15 }, () => `<script type="application/ld+json">{}</script>`),
                `<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", ...splitServiceLeaf })}</script>`,
              ].join("\n")
              : "";
            await allSites.context.route(pageURL, (route) =>
              route.fulfill({
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
${extraScripts}
<h1 id="trunc-seller-${slug}-title">Blue Coat</h1>`,
              }),
            );
            await page.goto(pageURL);
            const saved = await saveProduct(`#trunc-seller-${slug}-title`, "$45.00 · North Loom");
            assert.equal(saved.url, pageURL);
            assert.equal(saved.title, "Blue Coat — $45.00");
            assert.equal(saved.product?.sku, "SKU-BLUE");
            assert.equal(saved.product?.price, "$45.00");
            assert.equal(saved.product?.currency, "USD");
          }
        }
      });

      await suite.test("JSON-LD rejects null and Service offer/itemOffered types directly and merges repeated group collections", async () => {
        for (const [kindSlug, buildProduct] of [
          [
            "null-offer-first",
            (pageURL) => ({
              "@type": "Product",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "SKU-BLUE",
              url: pageURL,
              offers: [
                { "@type": null, price: "85.00", priceCurrency: "USD" },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              ],
            }),
          ],
          [
            "service-offer-first",
            (pageURL) => ({
              "@type": "Product",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "SKU-BLUE",
              url: pageURL,
              offers: [
                { "@type": "Service", price: "85.00", priceCurrency: "USD" },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
              ],
            }),
          ],
          [
            "null-itemoffered-first",
            (pageURL) => ({
              "@type": "Product",
              "@id": "#blue",
              name: "Blue Coat",
              brand: "North Loom",
              sku: "SKU-BLUE",
              url: pageURL,
              offers: [
                { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@type": null, "@id": "#blue" } },
                { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } },
              ],
            }),
          ],
        ]) {
          const pageURL = `https://shop.example/products/direct-malformed-type-${kindSlug}`;
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", ...buildProduct(pageURL) })}</script>
<h1 id="direct-malformed-type-${kindSlug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#direct-malformed-type-${kindSlug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }

        for (const mode of ["split-hasvariant", "split-offers"]) {
          for (const [orderSlug, redFirst] of [
            ["red-first", true],
            ["blue-first", false],
          ]) {
            const slug = `${mode}-${orderSlug}`;
            const base = `https://shop.example/products/combine-collections-${slug}`;
            const pageURL = `${base}?variant=blue`;
            const redVar = { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${base}?variant=red` };
            const blueVar = { "@type": "Product", "@id": "#blue", name: "Blue Coat", sku: "SKU-BLUE", url: pageURL };
            const graph = mode === "split-hasvariant"
              ? (redFirst
                ? [
                  { "@type": "ProductGroup", "@id": "#g", name: "Coat Group", brand: "North Loom", url: base, hasVariant: [{ ...redVar, offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } }] },
                  { "@type": "ProductGroup", "@id": "#g", hasVariant: [{ ...blueVar, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } }] },
                ]
                : [
                  { "@type": "ProductGroup", "@id": "#g", hasVariant: [{ ...blueVar, offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" } }] },
                  { "@type": "ProductGroup", "@id": "#g", name: "Coat Group", brand: "North Loom", url: base, hasVariant: [{ ...redVar, offers: { "@type": "Offer", price: "85.00", priceCurrency: "USD" } }] },
                ])
              : (redFirst
                ? [
                  { "@type": "ProductGroup", "@id": "#g", name: "Coat Group", brand: "North Loom", url: base, hasVariant: [redVar, blueVar], offers: [{ "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "#red" } }] },
                  { "@type": "ProductGroup", "@id": "#g", offers: [{ "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } }] },
                ]
                : [
                  { "@type": "ProductGroup", "@id": "#g", offers: [{ "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: { "@id": "#blue" } }] },
                  { "@type": "ProductGroup", "@id": "#g", name: "Coat Group", brand: "North Loom", url: base, hasVariant: [redVar, blueVar], offers: [{ "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { "@id": "#red" } }] },
                ]);
            await allSites.context.route(pageURL, (route) =>
              route.fulfill({
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>
<h1 id="combine-collections-${slug}-title">Blue Coat</h1>`,
              }),
            );
            await page.goto(pageURL);
            const saved = await saveProduct(`#combine-collections-${slug}-title`, "$45.00 · North Loom");
            assert.equal(saved.url, pageURL);
            assert.equal(saved.title, "Blue Coat — $45.00");
            assert.equal(saved.product?.sku, "SKU-BLUE");
            assert.equal(saved.product?.price, "$45.00");
            assert.equal(saved.product?.currency, "USD");
          }
        }
      });

      await suite.test("JSON-LD wholly inline nested group, WebPage mainEntity past 512 nodes, IPvFuture resolution, and raw NBSP IRIs", async () => {
        for (const withId of [false, true]) {
          const slug = withId ? "named-mid" : "anon-mid";
          const base = `https://shop.example/products/wholly-inline-nested-${slug}`;
          const pageURL = `${base}?variant=blue`;
          await allSites.context.route(pageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: base,
                hasVariant: [
                  {
                    "@type": "ProductGroup",
                    ...(withId ? { "@id": "#mid" } : {}),
                    hasVariant: [
                      {
                        "@type": "Product",
                        name: "Blue Coat",
                        sku: "SKU-BLUE",
                        url: pageURL,
                        offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                      },
                    ],
                  },
                ],
              })}</script>
<h1 id="wholly-inline-nested-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(pageURL);
          const saved = await saveProduct(`#wholly-inline-nested-${slug}-title`, "$45.00 · North Loom");
          assert.equal(saved.url, pageURL);
          assert.equal(saved.title, "Blue Coat — $45.00");
          assert.equal(saved.product?.sku, "SKU-BLUE");
          assert.equal(saved.product?.price, "$45.00");
          assert.equal(saved.product?.currency, "USD");
        }

        const visitLimitURL = "https://shop.example/products/primary-past-512-nodes";
        await allSites.context.route(visitLimitURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
              "@context": "https://schema.org",
              "@graph": [
                { "@type": "WebPage", url: visitLimitURL, mainEntity: { "@id": "#blue" } },
                ...Array.from({ length: 508 }, (_, index) => ({ "@type": "Thing", name: `Filler ${index}` })),
                {
                  "@type": "Product",
                  "@id": "#blue",
                  name: "Blue Coat",
                  brand: "North Loom",
                  sku: "SKU-BLUE",
                  url: visitLimitURL,
                  offers: { "@type": "Offer", price: "45.00", priceCurrency: "USD" },
                },
              ],
            })}</script>
<h1 id="primary-past-512-nodes-title">Blue Coat</h1>`,
          }),
        );
        await page.goto(visitLimitURL);
        const visitLimitSaved = await saveProduct("#primary-past-512-nodes-title", "$45.00 · North Loom");
        assert.equal(visitLimitSaved.url, visitLimitURL);
        assert.equal(visitLimitSaved.title, "Blue Coat — $45.00");
        assert.equal(visitLimitSaved.product?.sku, "SKU-BLUE");
        assert.equal(visitLimitSaved.product?.price, "$45.00");
        assert.equal(visitLimitSaved.product?.currency, "USD");

        for (const [slug, itemOffered] of [
          ["str", "//[v1.a]/coat"],
          ["obj", { "@id": "//[v1.a]/coat" }],
        ]) {
          const relBase = `https://shop.example/products/rel-ipvfuture-${slug}`;
          const relPageURL = `${relBase}?variant=blue`;
          await allSites.context.route(relPageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: relBase,
                offers: [
                  { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: { sku: "SKU-RED" } },
                  { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered },
                ],
                hasVariant: [
                  { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${relBase}?variant=red` },
                  { "@type": "Product", "@id": "https://[v1.a]/coat", name: "Blue Coat", sku: "SKU-BLUE", url: relPageURL },
                ],
              })}</script>
<h1 id="rel-ipvfuture-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(relPageURL);
          const relSaved = await saveProduct(`#rel-ipvfuture-${slug}-title`, "$45.00 · North Loom");
          assert.equal(relSaved.url, relPageURL);
          assert.equal(relSaved.title, "Blue Coat — $45.00");
          assert.equal(relSaved.product?.sku, "SKU-BLUE");
          assert.equal(relSaved.product?.price, "$45.00");
          assert.equal(relSaved.product?.currency, "USD");
        }

        for (const [slug, blueId, badOffered, goodOffered] of [
          ["trailing-nbsp-mismatch", "urn:sku:a", "urn:sku:a\u00A0", "urn:sku:a"],
          ["internal-nbsp-match", "urn:sku:a\u00A0b", { sku: "SKU-RED" }, "urn:sku:a\u00A0b"],
        ]) {
          const nbspBase = `https://shop.example/products/unicode-nbsp-${slug}`;
          const nbspPageURL = `${nbspBase}?variant=blue`;
          await allSites.context.route(nbspPageURL, (route) =>
            route.fulfill({
              status: 200,
              contentType: "text/html; charset=utf-8",
              body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${JSON.stringify({
                "@context": "https://schema.org",
                "@type": "ProductGroup",
                name: "Coat Group",
                brand: "North Loom",
                url: nbspBase,
                offers: [
                  { "@type": "Offer", price: "85.00", priceCurrency: "USD", itemOffered: badOffered },
                  { "@type": "Offer", price: "45.00", priceCurrency: "USD", itemOffered: goodOffered },
                ],
                hasVariant: [
                  { "@type": "Product", "@id": "#red", name: "Red Coat", sku: "SKU-RED", url: `${nbspBase}?variant=red` },
                  { "@type": "Product", "@id": blueId, name: "Blue Coat", sku: "SKU-BLUE", url: nbspPageURL },
                ],
              })}</script>
<h1 id="unicode-nbsp-${slug}-title">Blue Coat</h1>`,
            }),
          );
          await page.goto(nbspPageURL);
          const nbspSaved = await saveProduct(`#unicode-nbsp-${slug}-title`, "$45.00 · North Loom");
          assert.equal(nbspSaved.url, nbspPageURL);
          assert.equal(nbspSaved.title, "Blue Coat — $45.00");
          assert.equal(nbspSaved.product?.sku, "SKU-BLUE");
          assert.equal(nbspSaved.product?.price, "$45.00");
          assert.equal(nbspSaved.product?.currency, "USD");
        }
      });
    } finally {
      await page.close();
    }
  } finally {
    await allSites.close();
  }
});

test("Same-world lazy slot scanning handles wide declarative/manual slots and 12,000 unrelated host children", { skip }, async () => {
  const url = "https://shop.example/journal/same-world-slots";
  const leadText = Array.from({ length: 42 }, (_, index) => `lazyword${index}`).join(" ");
  const standalone = await chromium.launch({
    executablePath: chromiumExecutable(),
    headless: true,
  });
  try {
    const context = await standalone.newContext();
    try {
      await context.route(url, (route) =>
        route.fulfill({
          status: 200,
          contentType: "text/html; charset=utf-8",
          body: `<!doctype html>
<title>Same World Slot Tests</title>
<div id="dec-host"><span slot="title">Declarative Slot Bookmark</span><span id="dec-first" slot="body">Declarative prose ${leadText}</span></div>
<div id="dec-sparse-host"><span slot="body">DecFirst ${leadText}</span></div>
<div id="dec-short-gap-host"></div>
<div id="dec-alt-host"></div>
<div id="man-host"><span>Manual Slot Bookmark</span><span id="man-first">Manual prose ${leadText}</span></div>
<div id="man-order-host"><span id="man-ord-a">AlphaOrderWord ${leadText}</span><span id="man-ord-b">BetaOrderWord ${leadText}</span></div>
<article id="man-block-art"><div id="man-block-host"><p id="mb-a">ParagraphA</p><p id="mb-b">ParagraphB</p></div></article>
<div id="man-sparse-host"><span id="man-sp-a">ManFirst ${leadText}</span></div>
<div id="man-late-host"></div>
<div id="man-middle-host"></div>
<div id="fallback-host"></div>
<article id="inline-shadow-p-art"><p><span id="inline-shadow-p-host"></span></p></article>
<article id="inline-shadow-mid-art"><p>Before<span id="inline-shadow-mid-host"></span>After</p></article>
<article id="comment-budget-art"></article>
<article id="nested-bq-art"></article>
<article id="hidden-nested-bq-art"><blockquote>DirectOuterQuote<blockquote style="display:contents"><span style="display:none">Hidden</span></blockquote></blockquote></article>
<article id="empty-contents-p-art"><p id="empty-contents-p-node" style="display:contents"></p><p>AfterEmptyContentsP</p></article>
<article id="deep-bq-many-p-art"></article>
<script>
  const decHost = document.getElementById("dec-host");
  const decFrag = document.createDocumentFragment();
  for (let i = 0; i < 12000; i += 1) {
    const t = document.createElement("span");
    t.slot = "title";
    t.hidden = true;
    const b = document.createElement("span");
    b.slot = "body";
    b.textContent = "z";
    decFrag.appendChild(t);
    decFrag.appendChild(b);
  }
  decHost.appendChild(decFrag);
  const decShadow = decHost.attachShadow({ mode: "open" });
  decShadow.innerHTML = '<article id="dec-card"><a rel="bookmark" href="https://shop.example/dec-bookmark" style="display: contents"><slot name="title"></slot></a><p id="dec-summary">Summary</p></article><article id="dec-art"><h1>Declarative Story</h1><p id="dec-p"><slot name="body"></slot></p></article>';

  const decSparseHost = document.getElementById("dec-sparse-host");
  const decSparseFrag = document.createDocumentFragment();
  for (let i = 0; i < 5000; i += 1) {
    const u = document.createElement("span");
    u.slot = "other";
    u.textContent = "unrelated";
    decSparseFrag.appendChild(u);
  }
  const decSparseTail = document.createElement("span");
  decSparseTail.slot = "body";
  decSparseTail.textContent = " DecSecondtailword";
  decSparseFrag.appendChild(decSparseTail);
  decSparseHost.appendChild(decSparseFrag);
  const decSparseShadow = decSparseHost.attachShadow({ mode: "open" });
  decSparseShadow.innerHTML = '<article id="dec-sparse-art"><h1>Declarative Sparse</h1><p><slot name="body"></slot></p></article><div style="display:none"><slot name="other"></slot></div>';

  const decShortGapHost = document.getElementById("dec-short-gap-host");
  const decShortGapFrag = document.createDocumentFragment();
  for (let g = 0; g < 160; g += 1) {
    decShortGapFrag.appendChild(document.createTextNode("X"));
    for (let uIdx = 0; uIdx < 31; uIdx += 1) {
      const u = document.createElement("span");
      u.slot = "other";
      u.textContent = "unrelated";
      decShortGapFrag.appendChild(u);
    }
  }
  decShortGapFrag.appendChild(document.createTextNode("Z"));
  decShortGapHost.appendChild(decShortGapFrag);
  const decShortGapShadow = decShortGapHost.attachShadow({ mode: "open" });
  decShortGapShadow.innerHTML = '<article id="dec-short-gap-art"><h1>Short Gap</h1><p id="dec-short-gap-p"><slot></slot></p></article><div style="display:none"><slot name="other"></slot></div>';

  const decAltHost = document.getElementById("dec-alt-host");
  const decAltFrag = document.createDocumentFragment();
  for (let i = 0; i < 2100; i += 1) {
    decAltFrag.appendChild(document.createTextNode("X"));
    const other = document.createElement("span");
    other.slot = "other";
    other.textContent = "unrelated";
    decAltFrag.appendChild(other);
  }
  decAltFrag.appendChild(document.createTextNode("Z"));
  decAltHost.appendChild(decAltFrag);
  const decAltShadow = decAltHost.attachShadow({ mode: "open" });
  decAltShadow.innerHTML = '<article id="dec-alt-art"><p id="dec-alt-p"><slot></slot></p></article><div style="display:none"><slot name="other"></slot></div>';

  const manHost = document.getElementById("man-host");
  const manBookmarkNode = manHost.children[0];
  const manProseNode = manHost.children[1];
  const manFrag = document.createDocumentFragment();
  for (let i = 0; i < 12000; i += 1) {
    const m = document.createElement("span");
    m.hidden = true;
    manFrag.appendChild(m);
  }
  manHost.appendChild(manFrag);
  const manShadow = manHost.attachShadow({ mode: "open", slotAssignment: "manual" });
  manShadow.innerHTML = '<article id="man-card"><a rel="bookmark" href="https://shop.example/man-bookmark" style="display: contents"><slot id="man-title-slot"></slot></a><p id="man-summary">Summary</p></article><article id="man-art"><h1>Manual Story</h1><p id="man-p"><slot id="man-body-slot"></slot></p></article>';
  manShadow.getElementById("man-title-slot").assign(manBookmarkNode);
  manShadow.getElementById("man-body-slot").assign(manProseNode);

  const manOrderHost = document.getElementById("man-order-host");
  const manOrderShadow = manOrderHost.attachShadow({ mode: "open", slotAssignment: "manual" });
  manOrderShadow.innerHTML = '<article id="man-order-art"><h1>Manual Order</h1><p><slot id="man-order-slot"></slot></p></article>';
  manOrderShadow.getElementById("man-order-slot").assign(document.getElementById("man-ord-b"), document.getElementById("man-ord-a"));

  const manBlockHost = document.getElementById("man-block-host");
  const manBlockShadow = manBlockHost.attachShadow({ mode: "open", slotAssignment: "manual" });
  manBlockShadow.innerHTML = '<slot id="man-block-slot"></slot>';
  manBlockShadow.getElementById("man-block-slot").assign(document.getElementById("mb-b"), document.getElementById("mb-a"));

  const manSparseHost = document.getElementById("man-sparse-host");
  const manSparseA = document.getElementById("man-sp-a");
  const manSparseFrag = document.createDocumentFragment();
  for (let i = 0; i < 5000; i += 1) {
    const u = document.createElement("span");
    u.textContent = "unrelated";
    manSparseFrag.appendChild(u);
  }
  const manSparseB = document.createElement("span");
  manSparseB.id = "man-sp-b";
  manSparseB.textContent = " ManSecondtailword";
  manSparseFrag.appendChild(manSparseB);
  manSparseHost.appendChild(manSparseFrag);
  const manSparseShadow = manSparseHost.attachShadow({ mode: "open", slotAssignment: "manual" });
  manSparseShadow.innerHTML = '<article id="man-sparse-art"><h1>Manual Sparse</h1><p><slot id="man-sparse-slot"></slot></p></article>';
  manSparseShadow.getElementById("man-sparse-slot").assign(manSparseA, manSparseB);

  const manLateHost = document.getElementById("man-late-host");
  const manLateFrag = document.createDocumentFragment();
  for (let i = 0; i < 500; i += 1) {
    const u = document.createElement("span");
    u.textContent = "unrelated";
    manLateFrag.appendChild(u);
  }
  const manLateAssigned = [];
  for (let i = 0; i < 12000; i += 1) {
    const node = document.createElement("span");
    node.textContent = "z";
    manLateAssigned.push(node);
    manLateFrag.appendChild(node);
  }
  manLateHost.appendChild(manLateFrag);
  const manLateShadow = manLateHost.attachShadow({ mode: "open", slotAssignment: "manual" });
  manLateShadow.innerHTML = '<article id="man-late-card"><span itemprop="headline">Late Manual Bookmark</span><a rel="bookmark" href="https://shop.example/late-man-bookmark" style="display: contents"><slot id="man-late-slot"></slot></a><p id="man-late-summary">Summary</p></article>';
  manLateShadow.getElementById("man-late-slot").assign(...manLateAssigned);

  const manMiddleHost = document.getElementById("man-middle-host");
  const manMiddleFrag = document.createDocumentFragment();
  for (let i = 0; i < 1024; i += 1) {
    const u = document.createElement("span");
    u.textContent = "unrelated";
    manMiddleFrag.appendChild(u);
  }
  const manMiddleAssigned = [];
  for (let i = 0; i < 12000; i += 1) {
    const node = document.createElement("span");
    node.textContent = "z";
    manMiddleAssigned.push(node);
    manMiddleFrag.appendChild(node);
  }
  for (let i = 0; i < 1024; i += 1) {
    const u = document.createElement("span");
    u.textContent = "unrelated";
    manMiddleFrag.appendChild(u);
  }
  manMiddleHost.appendChild(manMiddleFrag);
  const manMiddleShadow = manMiddleHost.attachShadow({ mode: "open", slotAssignment: "manual" });
  manMiddleShadow.innerHTML = '<article id="man-middle-card"><span itemprop="headline">Middle Manual Bookmark</span><a rel="bookmark" href="https://shop.example/middle-man-bookmark" style="display: contents"><slot id="man-middle-slot"></slot></a><p id="man-middle-summary">Summary</p></article>';
  manMiddleShadow.getElementById("man-middle-slot").assign(...manMiddleAssigned);

  const fallbackHost = document.getElementById("fallback-host");
  const fbFrag = document.createDocumentFragment();
  for (let i = 0; i < 12000; i += 1) {
    const other = document.createElement("span");
    other.slot = "other";
    other.textContent = "unrelated";
    fbFrag.appendChild(other);
  }
  fallbackHost.appendChild(fbFrag);
  const fbShadow = fallbackHost.attachShadow({ mode: "open" });
  fbShadow.innerHTML = '<article id="fb-named-card"><a rel="bookmark" href="https://shop.example/fb-named-bookmark" style="display: contents"><slot name="empty"><span>Named Fallback Bookmark</span></slot></a><p id="fb-named-summary">Summary</p></article><article id="fb-named-art"><h1>Named Fallback Story</h1><p><slot name="empty-body">Named fallback prose ${leadText}</slot></p></article><article id="fb-default-art"><h1>Default Fallback Story</h1><p><slot>Default fallback prose ${leadText}</slot></p></article><div style="display:none"><slot name="other"></slot></div>';

  const inlineShadowPHost = document.getElementById("inline-shadow-p-host");
  inlineShadowPHost.attachShadow({ mode: "open" }).innerHTML = "<p>First</p><p>Second</p>";

  const inlineShadowMidHost = document.getElementById("inline-shadow-mid-host");
  inlineShadowMidHost.attachShadow({ mode: "open" }).innerHTML = "<p>Middle</p>";

  const commentBudgetArt = document.getElementById("comment-budget-art");
  const commentFrag = document.createDocumentFragment();
  for (let i = 0; i < 30000; i += 1) {
    commentFrag.appendChild(document.createComment("c"));
  }
  const tailP = document.createElement("p");
  tailP.textContent = "TailAfterComments";
  commentFrag.appendChild(tailP);
  commentBudgetArt.appendChild(commentFrag);

  let nestedBqCur = document.getElementById("nested-bq-art");
  for (let i = 0; i < 65; i += 1) {
    const bq = document.createElement("blockquote");
    bq.style.display = "contents";
    nestedBqCur.appendChild(bq);
    nestedBqCur = bq;
  }
  const nestedBqFrag = document.createDocumentFragment();
  for (let i = 0; i < 8000; i += 1) {
    nestedBqFrag.appendChild(document.createComment("c"));
  }
  const nestedVisibleP = document.createElement("p");
  nestedVisibleP.textContent = "NestedVisibleText";
  nestedBqFrag.appendChild(nestedVisibleP);
  nestedBqCur.appendChild(nestedBqFrag);

  const emptyContentsPNode = document.getElementById("empty-contents-p-node");
  const emptyLeafFrag = document.createDocumentFragment();
  for (let i = 0; i < 4200; i += 1) {
    emptyLeafFrag.appendChild(document.createComment("c"));
  }
  emptyContentsPNode.appendChild(emptyLeafFrag);

  let deepBqCur = document.getElementById("deep-bq-many-p-art");
  for (let i = 0; i < 512; i += 1) {
    const bq = document.createElement("blockquote");
    bq.style.display = "contents";
    deepBqCur.appendChild(bq);
    deepBqCur = bq;
  }
  const deepManyPFrag = document.createDocumentFragment();
  for (let i = 0; i < 4096; i += 1) {
    const p = document.createElement("p");
    p.textContent = "x";
    deepManyPFrag.appendChild(p);
  }
  deepBqCur.appendChild(deepManyPFrag);
</script>`,
        }),
      );
      const page = await context.newPage();
      await page.addInitScript(() => {
        globalThis.chrome = {};
      });
      await page.goto(url);
      await page.addScriptTag({ path: path.join(extensionDirectory, "siteScriptCommon.js") });
      await page.addScriptTag({ path: path.join(extensionDirectory, "captureDetectors.js") });

      const result = await page.evaluate(() => {
        const origAssignedNodes = HTMLSlotElement.prototype.assignedNodes;
        let assignedNodesCalls = 0;
        HTMLSlotElement.prototype.assignedNodes = function (...args) {
          assignedNodesCalls += 1;
          return origAssignedNodes.apply(this, args);
        };

        const detectors = globalThis.universalLikeButtonCaptureDetectors;
        const detectFor = (el) => detectors.blockCandidatesAt([el, el.parentElement], false);

        const decHost = document.getElementById("dec-host").shadowRoot;
        const decCard = detectFor(decHost.getElementById("dec-summary")).find((c) => c.label === "Article");
        const decText = detectors.extractLiveArticleText(decHost.getElementById("dec-art"), { minimumLength: 200 });
        const callsAfterDec = assignedNodesCalls;

        const fbShadow = document.getElementById("fallback-host").shadowRoot;
        const fbNamedCard = detectFor(fbShadow.getElementById("fb-named-summary")).find((c) => c.label === "Article");
        const fbNamedText = detectors.extractLiveArticleText(fbShadow.getElementById("fb-named-art"), { minimumLength: 200 });
        const callsAfterNamedFallback = assignedNodesCalls;

        const manLateShadow = document.getElementById("man-late-host").shadowRoot;
        const manLateCard = detectFor(manLateShadow.getElementById("man-late-summary")).find((c) => c.label === "Article");
        const callsAfterLateManVisibility = assignedNodesCalls;

        const manMiddleShadow = document.getElementById("man-middle-host").shadowRoot;
        const manMiddleCard = detectFor(manMiddleShadow.getElementById("man-middle-summary")).find((c) => c.label === "Article");
        const callsAfterMiddleManVisibility = assignedNodesCalls;

        const fbDefaultText = detectors.extractLiveArticleText(fbShadow.getElementById("fb-default-art"), { minimumLength: 200 });
        const callsDuringDefaultFallback = assignedNodesCalls - callsAfterMiddleManVisibility;

        const decSparseShadow = document.getElementById("dec-sparse-host").shadowRoot;
        const decSparseText = detectors.extractLiveArticleText(decSparseShadow.getElementById("dec-sparse-art"), { minimumLength: 200 });

        const decShortGapShadow = document.getElementById("dec-short-gap-host").shadowRoot;
        const decShortGapText = detectors.extractLiveArticleText(decShortGapShadow.getElementById("dec-short-gap-p"), {
          minimumLength: 100,
          maximumLength: 1000,
        });

        const callsBeforeDecAlt = assignedNodesCalls;
        const decAltShadow = document.getElementById("dec-alt-host").shadowRoot;
        const decAltText = detectors.extractLiveArticleText(decAltShadow.getElementById("dec-alt-p"), {
          minimumLength: 100,
          maximumLength: 5000,
        });
        const callsDuringDecAlt = assignedNodesCalls - callsBeforeDecAlt;

        const manHost = document.getElementById("man-host").shadowRoot;
        const manCard = detectFor(manHost.getElementById("man-summary")).find((c) => c.label === "Article");
        const manText = detectors.extractLiveArticleText(manHost.getElementById("man-art"), { minimumLength: 200 });

        const manOrderShadow = document.getElementById("man-order-host").shadowRoot;
        const manOrderText = detectors.extractLiveArticleText(manOrderShadow.getElementById("man-order-art"), { minimumLength: 200 });

        const manBlockText = detectors.extractLiveArticleText(document.getElementById("man-block-art"), { minimumLength: 1 });

        const manSparseShadow = document.getElementById("man-sparse-host").shadowRoot;
        const manSparseText = detectors.extractLiveArticleText(manSparseShadow.getElementById("man-sparse-art"), { minimumLength: 200 });

        const inlineShadowPText = detectors.extractLiveArticleText(document.getElementById("inline-shadow-p-art"), { minimumLength: 1 });
        const inlineShadowMidText = detectors.extractLiveArticleText(document.getElementById("inline-shadow-mid-art"), { minimumLength: 1 });

        const origNextSiblingDesc = Object.getOwnPropertyDescriptor(Node.prototype, "nextSibling");
        let nextSiblingReads = 0;
        if (origNextSiblingDesc?.get) {
          Object.defineProperty(Node.prototype, "nextSibling", {
            configurable: true,
            enumerable: origNextSiblingDesc.enumerable,
            get() {
              nextSiblingReads += 1;
              return origNextSiblingDesc.get.call(this);
            },
          });
        }
        let commentBudgetText = null;
        let commentNextSiblingReads = 0;
        let nestedBqText = null;
        let nestedBqNextSiblingReads = 0;
        let emptyContentsPText = null;
        let emptyContentsPNextSiblingReads = 0;
        let deepBqManyPCount = 0;
        let deepBqManyPReads = 0;
        let deepBqAncestorSteps = 0;
        let deepBqManyPDurationMs = 0;
        try {
          nextSiblingReads = 0;
          commentBudgetText = detectors.extractLiveArticleText(document.getElementById("comment-budget-art"), { minimumLength: 1 });
          commentNextSiblingReads = nextSiblingReads;

          nextSiblingReads = 0;
          nestedBqText = detectors.extractLiveArticleText(document.getElementById("nested-bq-art"), { minimumLength: 1 });
          nestedBqNextSiblingReads = nextSiblingReads;

          nextSiblingReads = 0;
          emptyContentsPText = detectors.extractLiveArticleText(document.getElementById("empty-contents-p-art"), { minimumLength: 1 });
          emptyContentsPNextSiblingReads = nextSiblingReads;

          nextSiblingReads = 0;
          const deepMetrics = { ancestorSteps: 0 };
          const t0 = performance.now();
          const deepManyPText = detectors.extractLiveArticleText(document.getElementById("deep-bq-many-p-art"), {
            minimumLength: 1,
            metrics: deepMetrics,
          });
          deepBqManyPDurationMs = performance.now() - t0;
          deepBqManyPReads = nextSiblingReads;
          deepBqAncestorSteps = deepMetrics.ancestorSteps;
          deepBqManyPCount = deepManyPText ? deepManyPText.split("\n\n").length : 0;
        } finally {
          if (origNextSiblingDesc) {
            Object.defineProperty(Node.prototype, "nextSibling", origNextSiblingDesc);
          }
        }
        const hiddenNestedBqText = detectors.extractLiveArticleText(document.getElementById("hidden-nested-bq-art"), { minimumLength: 1 });

        return {
          callsAfterDec,
          callsAfterNamedFallback,
          callsAfterLateManVisibility,
          callsAfterMiddleManVisibility,
          callsDuringDefaultFallback,
          callsDuringDecAlt,
          decCardURL: decCard?.address,
          decCardTitle: decCard?.title,
          decText,
          decSparseText,
          decShortGapText,
          decAltText,
          manLateCardURL: manLateCard?.address,
          manLateCardTitle: manLateCard?.title,
          manMiddleCardURL: manMiddleCard?.address,
          manMiddleCardTitle: manMiddleCard?.title,
          manCardURL: manCard?.address,
          manCardTitle: manCard?.title,
          manText,
          manOrderText,
          manBlockText,
          manSparseText,
          fbNamedCardURL: fbNamedCard?.address,
          fbNamedCardTitle: fbNamedCard?.title,
          fbNamedText,
          fbDefaultText,
          inlineShadowPText,
          inlineShadowMidText,
          commentBudgetText,
          commentNextSiblingReads,
          nestedBqText,
          nestedBqNextSiblingReads,
          emptyContentsPText,
          emptyContentsPNextSiblingReads,
          deepBqManyPCount,
          deepBqManyPReads,
          deepBqAncestorSteps,
          deepBqManyPDurationMs,
          hiddenNestedBqText,
        };
      });

      assert.equal(result.callsAfterDec, 0);
      assert.equal(result.callsAfterNamedFallback, 0);
      assert.equal(result.callsAfterLateManVisibility, 0);
      assert.equal(result.callsAfterMiddleManVisibility, 0);
      assert.equal(result.callsDuringDefaultFallback, 1);
      assert.equal(result.callsDuringDecAlt, 0);
      assert.equal(result.decCardURL, "https://shop.example/dec-bookmark");
      assert.equal(result.decCardTitle, "Declarative Slot Bookmark");
      assert.match(result.decText ?? "", /Declarative prose lazyword0/);
      assert.match(result.decSparseText ?? "", /DecFirst .* DecSecondtailword/s);
      assert.equal(result.decShortGapText, `${"X".repeat(160)}Z`);
      assert.equal(result.decAltText, `${"X".repeat(2100)}Z`);
      assert.equal(result.manLateCardURL, "https://shop.example/late-man-bookmark");
      assert.equal(result.manLateCardTitle, "Late Manual Bookmark");
      assert.equal(result.manMiddleCardURL, "https://shop.example/middle-man-bookmark");
      assert.equal(result.manMiddleCardTitle, "Middle Manual Bookmark");
      assert.equal(result.manCardURL, "https://shop.example/man-bookmark");
      assert.equal(result.manCardTitle, "Manual Slot Bookmark");
      assert.match(result.manText ?? "", /Manual prose lazyword0/);
      assert.ok((result.manOrderText ?? "").indexOf("BetaOrderWord") >= 0);
      assert.ok((result.manOrderText ?? "").indexOf("AlphaOrderWord") > (result.manOrderText ?? "").indexOf("BetaOrderWord"));
      assert.equal(result.manBlockText, "ParagraphB\n\nParagraphA");
      assert.match(result.manSparseText ?? "", /ManFirst .* ManSecondtailword/s);
      assert.equal(result.fbNamedCardURL, "https://shop.example/fb-named-bookmark");
      assert.equal(result.fbNamedCardTitle, "Named Fallback Bookmark");
      assert.match(result.fbNamedText ?? "", /Named fallback prose lazyword0/);
      assert.match(result.fbDefaultText ?? "", /Default fallback prose lazyword0/);
      assert.equal(result.inlineShadowPText, "First Second");
      assert.equal(result.inlineShadowMidText, "Before Middle After");
      assert.equal(result.commentBudgetText, null);
      assert.ok(result.commentNextSiblingReads <= 8200, `expected <= 8200 nextSibling reads, got ${result.commentNextSiblingReads}`);
      assert.equal(result.nestedBqText, "NestedVisibleText");
      assert.ok(result.nestedBqNextSiblingReads <= 8200, `expected <= 8200 nextSibling reads, got ${result.nestedBqNextSiblingReads}`);
      assert.equal(result.emptyContentsPText, "AfterEmptyContentsP");
      assert.ok(result.emptyContentsPNextSiblingReads <= 4300, `expected <= 4300 nextSibling reads, got ${result.emptyContentsPNextSiblingReads}`);
      assert.equal(result.deepBqManyPCount, 1024);
      assert.ok(result.deepBqManyPReads <= 8200, `expected <= 8200 nextSibling reads, got ${result.deepBqManyPReads}`);
      assert.equal(result.deepBqAncestorSteps, 512);
      assert.ok(result.deepBqManyPDurationMs < 1500, `expected < 1500ms, got ${result.deepBqManyPDurationMs}ms`);
      assert.equal(result.hiddenNestedBqText, "> DirectOuterQuote");

      const largeGroupURL = "https://shop.example/p/g?variant=v1199";
      const buildLargeGroupBody = ({ withItemOffered }) => {
        const variants = Array.from({ length: 1200 }, (_, index) => ({
          "@type": "Product",
          "@id": `#v${index}`,
          name: `Variant ${index}`,
          sku: `SKU-${index}`,
          offers: {
            url: `https://shop.example/p/g?variant=v${index}`,
            price: "45.00",
            priceCurrency: "USD",
            ...(withItemOffered ? { itemOffered: { "@id": `#v${index}` } } : {}),
          },
        }));
        return `<!doctype html>
<title>Large Product Group</title>
<script type="application/ld+json">${JSON.stringify({
          "@context": "https://schema.org",
          "@type": "ProductGroup",
          name: "Large Group",
          brand: "North Loom",
          hasVariant: variants,
        })}</script>
<h1 id="large-group-title">Large Group</h1>`;
      };
      for (const [withItemOffered, limitMs] of [[false, 250], [true, 350]]) {
        await context.unrouteAll?.({ behavior: "ignoreErrors" });
        await context.route(largeGroupURL, (route) =>
          route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: buildLargeGroupBody({ withItemOffered }),
          }),
        );
        const scalePage = await context.newPage();
        await scalePage.addInitScript(() => {
          globalThis.chrome = {};
        });
        await scalePage.goto(largeGroupURL);
        await scalePage.addScriptTag({ path: path.join(extensionDirectory, "siteScriptCommon.js") });
        await scalePage.addScriptTag({ path: path.join(extensionDirectory, "captureDetectors.js") });
        const scaleResult = await scalePage.evaluate(() => {
          const titleEl = document.getElementById("large-group-title");
          const t0 = performance.now();
          const candidates = globalThis.universalLikeButtonCaptureDetectors.productCandidatesAt([titleEl]);
          return {
            durationMs: performance.now() - t0,
            candidate: candidates[0] ?? null,
          };
        });
        await scalePage.close();
        assert.equal(scaleResult.candidate?.title, "Variant 1199 — $45.00");
        assert.equal(scaleResult.candidate?.product?.sku, "SKU-1199");
        assert.equal(scaleResult.candidate?.product?.price, "$45.00");
        assert.ok(scaleResult.durationMs < limitMs, `expected 1,200-variant scan (itemOffered=${withItemOffered}) < ${limitMs}ms, got ${scaleResult.durationMs}ms`);
      }

      const aliasScaleURL = "https://shop.example/products/alias-scale";
      const aliasScalePayload = JSON.stringify({
        "@context": "https://schema.org",
        "@type": "Product",
        name: "Blue Coat",
        brand: "North Loom",
        sku: "SKU-BLUE",
        url: [
          aliasScaleURL,
          ...Array.from({ length: 255 }, (_, index) => `${aliasScaleURL}?alias=${index}`),
        ],
        offers: [
          ...Array.from({ length: 255 }, (_, index) => ({
            "@type": "Offer",
            price: "85.00",
            priceCurrency: "USD",
            itemOffered: { sku: `OTHER-${index}` },
          })),
          {
            "@type": "Offer",
            price: "45.00",
            priceCurrency: "USD",
            itemOffered: { sku: "SKU-BLUE" },
          },
        ],
      });
      assert.ok(Buffer.byteLength(aliasScalePayload, "utf8") < 262_144);
      await context.unrouteAll?.({ behavior: "ignoreErrors" });
      await context.route(aliasScaleURL, (route) =>
        route.fulfill({
          status: 200,
          contentType: "text/html; charset=utf-8",
          body: `<!doctype html>
<title>Blue Coat</title>
<script type="application/ld+json">${aliasScalePayload}</script>
<h1 id="alias-scale-title">Blue Coat</h1>`,
        }),
      );
      const aliasScalePage = await context.newPage();
      await aliasScalePage.addInitScript(() => {
        globalThis.chrome = {};
      });
      await aliasScalePage.goto(aliasScaleURL);
      await aliasScalePage.addScriptTag({ path: path.join(extensionDirectory, "siteScriptCommon.js") });
      await aliasScalePage.addScriptTag({ path: path.join(extensionDirectory, "captureDetectors.js") });
      const aliasScaleResult = await aliasScalePage.evaluate(() => {
        const titleEl = document.getElementById("alias-scale-title");
        const OriginalURL = globalThis.URL;
        let urlConstructions = 0;
        class CountingURL extends OriginalURL {
          constructor(input, base) {
            urlConstructions += 1;
            super(input, base);
          }
        }
        globalThis.URL = CountingURL;
        try {
          const t0 = performance.now();
          const candidates = globalThis.universalLikeButtonCaptureDetectors.productCandidatesAt([titleEl]);
          return {
            durationMs: performance.now() - t0,
            urlConstructions,
            candidate: candidates[0] ?? null,
          };
        } finally {
          globalThis.URL = OriginalURL;
        }
      });
      await aliasScalePage.close();
      assert.equal(aliasScaleResult.candidate?.title, "Blue Coat — $45.00");
      assert.equal(aliasScaleResult.candidate?.product?.sku, "SKU-BLUE");
      assert.equal(aliasScaleResult.candidate?.product?.price, "$45.00");
      assert.ok(aliasScaleResult.urlConstructions < 10_000, `expected < 10,000 URL constructions, got ${aliasScaleResult.urlConstructions}`);
      assert.ok(aliasScaleResult.durationMs < 250, `expected 256-alias x 256-offer scan < 250ms, got ${aliasScaleResult.durationMs}ms`);

      const groupAliasBase = "https://shop.example/products/group-alias-scale";
      const groupAliasScaleURL = `${groupAliasBase}?variant=v255`;
      const groupAliasScalePayload = JSON.stringify({
        "@context": "https://schema.org",
        "@type": "ProductGroup",
        name: "Coat Group",
        brand: "North Loom",
        url: [
          groupAliasBase,
          ...Array.from({ length: 255 }, (_, index) => `${groupAliasBase}?alias=${index}`),
        ],
        hasVariant: Array.from({ length: 256 }, (_, index) => ({
          "@type": "Product",
          "@id": `#v${index}`,
          name: `Variant ${index}`,
          sku: `SKU-${index}`,
          offers: {
            "@type": "Offer",
            url: `${groupAliasBase}?variant=v${index}`,
            price: "45.00",
            priceCurrency: "USD",
            itemOffered: { "@id": `#v${index}` },
          },
        })),
      });
      assert.ok(Buffer.byteLength(groupAliasScalePayload, "utf8") < 262_144);
      await context.unrouteAll?.({ behavior: "ignoreErrors" });
      await context.route(groupAliasScaleURL, (route) =>
        route.fulfill({
          status: 200,
          contentType: "text/html; charset=utf-8",
          body: `<!doctype html>
<title>Group Alias Scale</title>
<script type="application/ld+json">${groupAliasScalePayload}</script>
<h1 id="group-alias-scale-title">Coat Group</h1>`,
        }),
      );
      const groupAliasPage = await context.newPage();
      await groupAliasPage.addInitScript(() => {
        globalThis.chrome = {};
      });
      await groupAliasPage.goto(groupAliasScaleURL);
      await groupAliasPage.addScriptTag({ path: path.join(extensionDirectory, "siteScriptCommon.js") });
      await groupAliasPage.addScriptTag({ path: path.join(extensionDirectory, "captureDetectors.js") });
      const groupAliasResult = await groupAliasPage.evaluate(() => {
        const titleEl = document.getElementById("group-alias-scale-title");
        const OriginalURL = globalThis.URL;
        let urlConstructions = 0;
        class CountingURL extends OriginalURL {
          constructor(input, base) {
            urlConstructions += 1;
            super(input, base);
          }
        }
        globalThis.URL = CountingURL;
        try {
          const t0 = performance.now();
          const candidates = globalThis.universalLikeButtonCaptureDetectors.productCandidatesAt([titleEl]);
          return {
            durationMs: performance.now() - t0,
            urlConstructions,
            candidate: candidates[0] ?? null,
          };
        } finally {
          globalThis.URL = OriginalURL;
        }
      });
      await groupAliasPage.close();
      assert.equal(groupAliasResult.candidate?.title, "Variant 255 — $45.00");
      assert.equal(groupAliasResult.candidate?.product?.sku, "SKU-255");
      assert.equal(groupAliasResult.candidate?.product?.price, "$45.00");
      assert.ok(groupAliasResult.urlConstructions < 30_000, `expected < 30,000 URL constructions for shared group aliases, got ${groupAliasResult.urlConstructions}`);
      assert.ok(groupAliasResult.durationMs < 250, `expected 256-group-alias x 256-variant scan < 250ms, got ${groupAliasResult.durationMs}ms`);
    } finally {
      await context.close();
    }
  } finally {
    await standalone.close();
  }
});
