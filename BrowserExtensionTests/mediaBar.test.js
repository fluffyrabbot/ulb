// The reaction bar on X's pages, in a real browser. X itself is never reached: the
// browser is answered for x.com and X's media hosts by a page made to be laid out as
// X lays out a post, and the service worker's two ways out, the application and the
// embedding service, are replaced with stand-ins that record what they are asked.

import assert from "node:assert/strict";
import path from "node:path";
import test, { after, before } from "node:test";

import { chromiumExecutable, installMockNativeTransport, launchExtension, pngBytes, waitFor } from "./support.js";

const skip = !chromiumExecutable() && "no Chromium build is installed for Playwright";

const POST_ADDRESS = "https://x.com/someone/status/1585341984679469056";
const IMAGE_ADDRESS = "https://pbs.twimg.com/media/PHOTO?format=webp&name=small";
const STILL_ADDRESS = "https://pbs.twimg.com/ext_tw_video_thumb/1585341912877146112/pu/img/still.jpg";

/**
 * A post as X lays it out: the image drawn under a link that covers it, so the click
 * lands on the link; the video playing from a `blob:` address. The page also cancels
 * every right-click, as X does over its player, to show the bar does not depend on it.
 */
const POST_PAGE = `<!doctype html>
<title>someone on X</title>
<style>
  body { margin: 0; font: 15px system-ui; }
  article { width: 300px; margin: 40px 0 0 auto; }
  .photo { position: relative; width: 300px; height: 200px; }
  .photo img { width: 100%; height: 100%; display: block; pointer-events: none; }
  .photo a { position: absolute; inset: 0; }
  video { display: block; width: 300px; height: 170px; margin-top: 10px; background: #000; }
  p { height: 1600px; }
</style>
<article>
  <a href="/someone/status/1585341984679469056"><time>1h</time></a>
  <div class="photo" id="photo"><img src="${IMAGE_ADDRESS}" alt=""><a href="/someone/status/1585341984679469056/photo/1" aria-label="View media"></a></div>
  <video id="video" poster="${STILL_ADDRESS}" src="blob:https://x.com/0000"></video>
</article>
<p id="text">Text with no image or video.</p>
<script>
  window.rightClicks = [];
  document.getElementById("video").addEventListener("contextmenu", (event) => event.preventDefault());
  window.addEventListener("contextmenu", (event) => window.rightClicks.push(event.defaultPrevented));
</script>`;

/**
 * A list of posts as X lays one out since November 2026: the time of posting is a plain
 * link with no `time` element, and the post's text, which links to another post, and
 * its picture's own link follow it.
 */
const LIST_ADDRESS = "https://x.com/home";
const LIST_PAGE = `<!doctype html>
<title>Home / X</title>
<style>
  body { margin: 0; font: 15px system-ui; }
  article { width: 300px; margin: 40px 0 0 auto; }
  video { display: block; width: 300px; height: 170px; background: #000; }
</style>
<article>
  <a href="/NASA">NASA</a> <a href="/NASA/status/2123820070803542306">9h</a>
  <div dir="auto" lang="en">As in <a href="/someone/status/5">x.com/someone/status/5</a></div>
  <a href="/NASA/status/2123820070803542306/photo/1" aria-label="Image"></a>
  <video id="video" poster="${STILL_ADDRESS}" src="blob:https://x.com/0001"></video>
</article>`;

const REACTIONS = [
  { id: "thumbs-up", symbol: "👍", title: "Like" },
  { id: "heart", symbol: "❤️", title: "Love" },
  { id: "star", symbol: "⭐️", title: "Favorite" },
  { id: "bookmark", symbol: "🔖", title: "Read Later" },
  { id: "laugh", symbol: "😂", title: "Funny" },
];

const POST_RECORD = {
  mediaDetails: [
    {
      type: "video",
      media_url_https: STILL_ADDRESS,
      video_info: {
        variants: [
          { content_type: "video/mp4", bitrate: 832000, url: "https://video.twimg.com/ext_tw_video/1/pu/vid/640x360/low.mp4" },
          { content_type: "video/mp4", bitrate: 2176000, url: "https://video.twimg.com/ext_tw_video/1/pu/vid/1280x720/high.mp4" },
        ],
      },
    },
  ],
};

let browser;
let worker;

before(async () => {
  if (skip) return;
  browser = await launchExtension({ registerHost: false });
  worker = browser.worker;
  await browser.context.route(/^https:\/\/x\.com\//, (route) => {
    const body = route.request().url() === LIST_ADDRESS ? LIST_PAGE : POST_PAGE;
    return route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body });
  });
  await browser.context.route(/^https:\/\/(pbs|video)\.twimg\.com\//, (route) =>
    route.fulfill({ status: 200, contentType: "image/png", body: pngBytes }),
  );
});

after(async () => {
  await browser?.close();
});

/**
 * Replaces the application and the embedding service with stand-ins. `connected` false
 * makes the application unreachable. `orientation` is how the application says the bar
 * is laid out; left out, it says nothing, as one from before the choice. Every request
 * either is asked is recorded.
 */
async function standIns({ connected = true, saved = "image", reactions = REACTIONS, revision = "first", orientation } = {}) {
  await worker.evaluate(
    ({ connected, saved, reactions, revision, orientation, record }) => {
      globalThis.recorded = { application: [], service: [] };
      const state = { revision, ...(orientation ? { reactionBarOrientation: orientation } : {}) };
      globalThis.universalLikeButtonTestHostHandler = async (request) => {
        globalThis.recorded.application.push(request);
        if (!connected) throw new Error("Specified native messaging host not found.");
        if (request.action === "list-reactions") return { ok: true, reactions, state };
        return { ok: true, saved: request.kind === "video" ? "file" : saved, state };
      };
      globalThis.fetch = async (address) => {
        globalThis.recorded.service.push(String(address));
        return new Response(JSON.stringify(record), { headers: { "content-type": "application/json" } });
      };
    },
    { connected, saved, reactions, revision, orientation, record: POST_RECORD },
  );
  await installMockNativeTransport(worker);
}

const recorded = () => worker.evaluate(() => globalThis.recorded);

async function openPost(viewport = { width: 1024, height: 768 }) {
  const page = await browser.context.newPage();
  await page.setViewportSize(viewport);
  await page.goto(POST_ADDRESS);
  return page;
}

/** The bar's box, or null while no bar is shown. */
function barBox(page) {
  return page.evaluate(() => {
    const bar = document.querySelector("universal-like-button-bar")?.shadowRoot?.querySelector(".bar");
    if (!bar) return null;
    const { left, top, width, height } = bar.getBoundingClientRect();
    return { left, top, width, height };
  });
}

const reactionButton = (page, name) => page.getByRole("dialog").getByRole("button", { name });

async function rightClick(page, selector, offset = { x: 0.5, y: 0.5 }) {
  const box = await page.locator(selector).boundingBox();
  const point = { x: box.x + box.width * offset.x, y: box.y + box.height * offset.y };
  await page.mouse.click(point.x, point.y, { button: "right" });
  return point;
}

test("a right-click on a covered image shows the reactions left of the pointer and leaves the click alone", { skip }, async () => {
  await standIns();
  const page = await openPost();
  try {
    const point = await rightClick(page, "#photo");
    await reactionButton(page, "Funny").waitFor();
    assert.equal(await page.getByRole("dialog").getByRole("button").count(), REACTIONS.length);
    const dialog = await page.getByRole("dialog").boundingBox();
    assert.ok(dialog.x + dialog.width <= point.x, "the bar ends left of the pointer");
    assert.ok(dialog.y <= point.y && point.y <= dialog.y + dialog.height, "the bar is level with the pointer");
    // Neither cancelled nor stopped: the page's own listener saw the click, uncancelled.
    assert.deepEqual(await page.evaluate(() => window.rightClicks), [false]);
  } finally {
    await page.close();
  }
});

test("one click on a reaction saves the image at its posted size, and the bar closes", { skip }, async () => {
  await standIns();
  const page = await openPost();
  try {
    await rightClick(page, "#photo");
    await reactionButton(page, "Love").click();
    await waitFor(async () => (await barBox(page)) === null, "the bar to close");
    const saves = (await recorded()).application.filter((request) => request.action === "save");
    assert.deepEqual(saves, [
      {
        version: 2,
        action: "save",
        reaction: "heart",
        kind: "image",
        url: "https://pbs.twimg.com/media/PHOTO?format=jpg&name=orig",
        pageURL: POST_ADDRESS,
        pageTitle: "someone on X",
      },
    ]);
  } finally {
    await page.close();
  }
});

test("a streamed video is saved as its post's best file, on a page that cancels the right-click", { skip }, async () => {
  await standIns();
  const page = await openPost();
  try {
    await rightClick(page, "#video");
    await reactionButton(page, "Like").click();
    await waitFor(async () => (await barBox(page)) === null, "the bar to close");
    const { application, service } = await recorded();
    assert.equal(service.length, 1);
    assert.equal(new URL(service[0]).searchParams.get("id"), "1585341984679469056");
    const [save] = application.filter((request) => request.action === "save");
    assert.equal(save.kind, "video");
    assert.equal(save.url, "https://video.twimg.com/ext_tw_video/1/pu/vid/1280x720/high.mp4");
    assert.deepEqual(await page.evaluate(() => window.rightClicks), [true]);
  } finally {
    await page.close();
  }
});

test("in a list laid out without a time element, a video's post is the one its heading links to", { skip }, async () => {
  await standIns();
  const page = await browser.context.newPage();
  try {
    await page.setViewportSize({ width: 1024, height: 768 });
    await page.goto(LIST_ADDRESS);
    await rightClick(page, "#video");
    await reactionButton(page, "Like").click();
    await waitFor(async () => (await barBox(page)) === null, "the bar to close");
    const { application, service } = await recorded();
    assert.equal(service.length, 1);
    assert.equal(new URL(service[0]).searchParams.get("id"), "2123820070803542306");
    const [save] = application.filter((request) => request.action === "save");
    assert.equal(save.kind, "video");
    assert.equal(save.url, "https://video.twimg.com/ext_tw_video/1/pu/vid/1280x720/high.mp4");
  } finally {
    await page.close();
  }
});

test("a click the page's own script makes on a reaction saves nothing", { skip }, async () => {
  await standIns();
  const page = await openPost();
  try {
    await rightClick(page, "#photo");
    await reactionButton(page, "Love").waitFor();
    await page.evaluate(() =>
      document.querySelector("universal-like-button-bar").shadowRoot.querySelector("button").click(),
    );
    await new Promise((resolve) => setTimeout(resolve, 300));
    assert.equal((await recorded()).application.filter((request) => request.action === "save").length, 0);
    assert.notEqual(await barBox(page), null);
  } finally {
    await page.close();
  }
});

test("an image the application could only keep as a link says so and stays open a moment", { skip }, async () => {
  await standIns({ saved: "link" });
  const page = await openPost();
  try {
    await rightClick(page, "#photo");
    await reactionButton(page, "Favorite").click();
    await page.getByRole("dialog").getByRole("status").filter({ hasText: "Saved as a link" }).waitFor();
  } finally {
    await page.close();
  }
});

test("a right-click on text shows nothing, and Escape or a click elsewhere closes the bar", { skip }, async () => {
  await standIns();
  const page = await openPost();
  try {
    await rightClick(page, "#text", { x: 0.5, y: 0.02 });
    await new Promise((resolve) => setTimeout(resolve, 300));
    assert.equal(await barBox(page), null);

    await rightClick(page, "#photo");
    await reactionButton(page, "Like").waitFor();
    await page.keyboard.press("Escape");
    await waitFor(async () => (await barBox(page)) === null, "Escape to close the bar");

    await rightClick(page, "#photo");
    await reactionButton(page, "Like").waitFor();
    await page.mouse.click(800, 700);
    await waitFor(async () => (await barBox(page)) === null, "a click elsewhere to close the bar");
    assert.equal((await recorded()).application.filter((request) => request.action === "save").length, 0);
  } finally {
    await page.close();
  }
});

test("near the left edge the bar opens right of the pointer, and at 320 pixels it stays inside the window", { skip }, async () => {
  await standIns();
  const page = await openPost({ width: 320, height: 640 });
  try {
    const point = await rightClick(page, "#photo", { x: 0.1, y: 0.5 });
    await reactionButton(page, "Funny").waitFor();
    const dialog = await page.getByRole("dialog").boundingBox();
    assert.ok(dialog.x >= point.x, "the bar starts right of the pointer");
    assert.ok(dialog.x >= 0 && dialog.x + dialog.width <= 320, "the bar is inside the window");
    assert.ok((await page.evaluate(() => document.documentElement.scrollWidth)) <= 320);
    if (process.env.LIKE_BUTTON_RENDER_DIRECTORY) {
      await page.screenshot({ path: path.join(process.env.LIKE_BUTTON_RENDER_DIRECTORY, "media-bar-320.png") });
    }
  } finally {
    await page.close();
  }
});

test("while the application is not connected, the bar says so", { skip }, async () => {
  await standIns({ connected: false });
  // A new page, as the reactions a page has read are kept for its life.
  const page = await openPost();
  try {
    await rightClick(page, "#photo");
    await page.getByRole("dialog").getByRole("status").filter({ hasText: "not connected" }).waitFor();
  } finally {
    await page.close();
  }
});

/** A red square as an SVG `data:` address, standing in for an icon the application drew. */
const RED_SQUARE =
  "data:image/svg+xml;base64," +
  Buffer.from('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path fill="#FF3B30" d="M2 2H22V22H2Z"/></svg>').toString("base64");

test("reactions changed in the application reach a page's next bar, drawn as the pictures it sends", { skip }, async () => {
  await standIns();
  const page = await openPost();
  try {
    await rightClick(page, "#photo");
    await reactionButton(page, "Love").waitFor();
    await page.keyboard.press("Escape");

    const changed = REACTIONS.map((reaction) =>
      reaction.id === "heart" ? { ...reaction, title: "Adore", menuTitle: "Adore", picture: RED_SQUARE } : reaction,
    );
    await standIns({ reactions: changed, revision: "second" });
    await rightClick(page, "#photo");
    // The page's earlier copy is shown at once, then replaced by the changed reactions.
    await reactionButton(page, "Adore").waitFor();
    const picture = await reactionButton(page, "Adore").evaluate((button) => {
      const image = button.querySelector("img");
      return image && { source: image.src, width: image.getBoundingClientRect().width, loaded: image.complete && image.naturalWidth > 0 };
    });
    assert.equal(picture.source, RED_SQUARE);
    assert.equal(picture.width, 28);
    assert.ok(picture.loaded, "a data: picture is allowed and drawn");
    assert.equal(await reactionButton(page, "Love").count(), 0);
  } finally {
    await page.close();
  }
});

/** The boxes of the bar's reaction buttons, in order, in the page's coordinates. */
function buttonBoxes(page) {
  return page.evaluate(() =>
    [...document.querySelector("universal-like-button-bar").shadowRoot.querySelectorAll(".reactions button")].map((button) => {
      const { left, top, width, height } = button.getBoundingClientRect();
      return { left, top, width, height };
    }),
  );
}

/** Whether the bar shown is laid out as a column, by what it is drawn as. */
const isColumn = (page) =>
  page.evaluate(() => document.querySelector("universal-like-button-bar")?.shadowRoot?.querySelector(".bar")?.dataset.orientation === "vertical");

test("chosen as a column, the bar runs down from the pointer's level, left of it, and saves as a row does", { skip }, async () => {
  await standIns({ orientation: "vertical" });
  const page = await openPost();
  try {
    const point = await rightClick(page, "#photo", { x: 0.5, y: 0.2 });
    await reactionButton(page, "Funny").waitFor();
    assert.ok(await isColumn(page));
    const boxes = await buttonBoxes(page);
    assert.equal(boxes.length, REACTIONS.length);
    for (const [index, box] of boxes.entries()) {
      assert.equal(box.left, boxes[0].left, "one column");
      if (index > 0) assert.equal(box.top, boxes[index - 1].top + box.height, "each below the one before");
    }
    assert.ok(boxes[0].top <= point.y && point.y <= boxes[0].top + boxes[0].height, "the first is level with the pointer");
    const dialog = await page.getByRole("dialog").boundingBox();
    assert.ok(dialog.x + dialog.width <= point.x, "the bar ends left of the pointer");
    if (process.env.LIKE_BUTTON_RENDER_DIRECTORY) {
      await page.screenshot({ path: path.join(process.env.LIKE_BUTTON_RENDER_DIRECTORY, "media-bar-column.png") });
    }

    await reactionButton(page, "Love").click();
    await page.getByRole("dialog").getByRole("status").filter({ hasText: "Saved under Love." }).waitFor();
    const saved = (await recorded()).application.filter((request) => request.action === "save");
    assert.equal(saved.length, 1);
    assert.equal(saved[0].reaction, "heart");
  } finally {
    await page.close();
  }
});

test("in a short window a column runs on into another, and at 320 pixels it stays inside the window", { skip }, async () => {
  await standIns({ orientation: "vertical" });
  const page = await openPost({ width: 320, height: 240 });
  try {
    await rightClick(page, "#photo", { x: 0.5, y: 0.3 });
    await reactionButton(page, "Funny").waitFor();
    const boxes = await buttonBoxes(page);
    const columns = new Set(boxes.map((box) => box.left));
    assert.ok(columns.size > 1, "more than one column");
    for (const box of boxes) assert.ok(box.top >= 0 && box.top + box.height <= 240, "a reaction is outside the window");
    const dialog = await page.getByRole("dialog").boundingBox();
    assert.ok(dialog.x >= 0 && dialog.x + dialog.width <= 320, "the bar is inside the window");
    assert.ok(dialog.y >= 0 && dialog.y + dialog.height <= 240, "the bar is inside the window");
    assert.ok((await page.evaluate(() => document.documentElement.scrollWidth)) <= 320);
    if (process.env.LIKE_BUTTON_RENDER_DIRECTORY) {
      await page.screenshot({ path: path.join(process.env.LIKE_BUTTON_RENDER_DIRECTORY, "media-bar-column-320.png") });
    }
  } finally {
    await page.close();
  }
});

test("a layout chosen since the page last asked reaches its next bar, though the reactions are the same", { skip }, async () => {
  await standIns({ orientation: "horizontal" });
  const page = await openPost();
  try {
    await rightClick(page, "#photo");
    await reactionButton(page, "Funny").waitFor();
    assert.equal(await isColumn(page), false);
    const row = await buttonBoxes(page);
    assert.equal(new Set(row.map((box) => box.top)).size, 1, "one row");
    await page.keyboard.press("Escape");

    await standIns({ orientation: "vertical" });
    await rightClick(page, "#photo");
    // The page's copy is shown at once, then laid out again as the reply says.
    await page.waitForFunction(() =>
      document.querySelector("universal-like-button-bar")?.shadowRoot?.querySelector(".bar")?.dataset.orientation === "vertical",
    );
    const column = await buttonBoxes(page);
    assert.equal(new Set(column.map((box) => box.left)).size, 1, "one column");
    await page.keyboard.press("Escape");

    // An application that says nothing of it leaves the bar as the page last heard.
    await standIns();
    await rightClick(page, "#photo");
    await reactionButton(page, "Funny").waitFor();
    await waitFor(async () => (await recorded()).application.some((request) => request.action === "list-reactions"), "the reactions to be asked for");
    // The reply is handled in the page a moment after the worker is asked.
    await page.waitForTimeout(200);
    assert.equal(await isColumn(page), true);
  } finally {
    await page.close();
  }
});
