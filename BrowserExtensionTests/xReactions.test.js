// The record of reactions given on X, a like and a bookmark, in a real browser. X
// itself is never reached: the browser is answered for x.com by pages made to be laid
// out as X lays out posts, in both of the ways it has, with a script that changes a
// control over as X does. In most of this file the application is replaced with a
// stand-in that records what it is asked; the last test has the built application
// record a like and a bookmark in a real store.

import assert from "node:assert/strict";
import { readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import test, { after, before } from "node:test";

import {
  EXTERNAL_REACTIONS,
  EXTERNAL_REACTIONS_SETTING_KEY,
  EXTERNAL_REACTION_MESSAGE_TYPE,
  RECORDED_CHECK_MESSAGE_TYPE,
} from "../BrowserExtension/protocol.js";
import { EVERY_EXTERNAL_REACTION, heardOf, openWatchedPage, requestsTo, settle, standIn as standInFor, timesListed } from "./reactionStandIn.js";
import {
  chromiumExecutable,
  extensionDirectory,
  hostIsBuilt,
  launchExtension,
  notBuiltReason,
  pngBytes,
  storedItems,
  waitFor,
  waitForStoredItems,
} from "./support.js";

const skip = !chromiumExecutable() && "no Chromium build is installed for Playwright";
const skipWithoutHost = skip || (!hostIsBuilt && notBuiltReason);

const TIMELINE_ADDRESS = "https://x.com/home";
const POST_ADDRESS = "https://x.com/NASA/status/2123520987698270687";

/**
 * What stands in for X's own script: a click changes a like control or a bookmark
 * control over, and so does the L key or the B key for the post that has the keyboard.
 */
const SCRIPT = `<script>
  const earlierNames = { like: "unlike", unlike: "like", bookmark: "removeBookmark", removeBookmark: "bookmark" };
  function changeOver(control) {
    if (control.dataset.refuses !== undefined) return;
    if (control.dataset.testid) {
      // The earlier layout puts another element in the control's place.
      const next = document.createElement("button");
      next.dataset.testid = earlierNames[control.dataset.testid];
      next.textContent = next.dataset.testid;
      control.replaceWith(next);
    } else {
      const given = control.getAttribute("aria-pressed") !== "true";
      control.setAttribute("aria-pressed", String(given));
      if (control.matches(".like")) control.setAttribute("aria-label", given ? "1706 Likes. Liked" : "1705 Likes. Like");
      else control.setAttribute("aria-label", given ? "Bookmarked" : "Bookmark");
    }
  }
  const likeControls = "[data-testid='like'], [data-testid='unlike'], button.like";
  const bookmarkControls = "[data-testid='bookmark'], [data-testid='removeBookmark'], button.bookmark";
  document.addEventListener("click", (event) => {
    const control = event.target.closest(likeControls + ", " + bookmarkControls);
    if (control) changeOver(control);
  });
  document.addEventListener("keydown", (event) => {
    const controls = { l: likeControls, b: bookmarkControls }[event.key];
    const control = controls && document.activeElement?.closest("article")?.querySelector(controls);
    if (control) changeOver(control);
  });
</script>`;

const STYLE = `<style>
  body { margin: 0; font: 15px system-ui; }
  article { width: 400px; margin: 12px; padding: 8px; border: 1px solid #ccc; }
  button { min-width: 44px; min-height: 32px; }
</style>`;

/** A like control as X draws it now: a plain button, its state in `aria-pressed`, its icon named. */
function currentControl({ given = false, refuses = false } = {}) {
  return `<button class="like" type="button" aria-pressed="${given}" aria-label="1705 Likes. ${given ? "Liked" : "Like"}"${refuses ? " data-refuses" : ""}>
    <span><svg viewBox="0 0 24 24" width="1em" height="1em" aria-hidden="true"><use href="#icon-heart"></use></svg><span>1.7K</span></span>
  </button>`;
}

/** A bookmark control as X draws it now: pressed or not as the like control is, and saying only what it does. */
function currentBookmarkControl({ given = false } = {}) {
  return `<button class="bookmark" type="button" aria-pressed="${given}" aria-label="${given ? "Bookmarked" : "Bookmark"}"><svg><use href="#icon-bookmark"></use></svg></button>`;
}

/**
 * A list of posts. The first is laid out as X lays posts out now: no names on its
 * parts, its time of posting a plain link, and other controls that are pressed or not
 * as the like control is. Its text links to another post. The second is laid out the
 * earlier way. The third is already liked and bookmarked. The fourth refuses, as X does for someone
 * not signed in. The last has a control in a language this cannot read by name.
 */
const TIMELINE_PAGE = `<!doctype html>
<title>Home / X</title>
${STYLE}
<article id="current" tabindex="0">
  <a href="/NASA"><img alt="@NASA" width="20" height="20"></a>
  <a href="/NASA">NASA</a> <a href="/NASA">@NASA</a>
  <a href="/NASA/status/2123520987698270687">9h</a>
  <div dir="auto" lang="en">Watch   the launch, as in <a href="/someone/status/5">x.com/someone/status/5</a> before it.</div>
  <a href="/NASA/status/2123520987698270687/photo/1" aria-label="Image"></a>
  <button type="button" aria-pressed="false" aria-label="283 reposts. Repost"><svg><use href="#icon-repost"></use></svg></button>
  ${currentControl()}
  ${currentBookmarkControl()}
</article>
<article id="earlier">
  <div data-testid="User-Name"><a href="/someone">Some One</a> <a href="/someone">@someone</a></div>
  <a href="/someone/status/1585341984679469056"><time>1h</time></a>
  <div data-testid="tweetText">The earlier layout</div>
  <button data-testid="like" type="button">like</button>
  <button data-testid="bookmark" type="button">bookmark</button>
</article>
<article id="liked">
  <a href="/NASA">NASA</a> <a href="/NASA/status/7">Nov 19</a>
  <div dir="auto" lang="en">Liked before this page showed it</div>
  ${currentControl({ given: true })}
  ${currentBookmarkControl({ given: true })}
</article>
<article id="refusing">
  <a href="/NASA">NASA</a> <a href="/NASA/status/8">Nov 18</a>
  ${currentControl({ refuses: true })}
</article>
<article id="unnamed">
  <a href="/NASA/status/9">Nov 17</a>
  <button class="like" type="button" aria-pressed="false" aria-label="1705 Gefällt mir"><svg><use href="#icon-heart"></use></svg></button>
</article>
<input id="field" aria-label="Search">
${SCRIPT}`;

/**
 * The page of one post. Its text, which links to another post, comes before its time
 * of posting, so the first link to a post in it is not its own.
 */
const POST_PAGE = `<!doctype html>
<title>NASA on X: "Watch the launch" / X</title>
${STYLE}
<article id="focal">
  <a href="/NASA">NASA</a> <a href="/NASA">@NASA</a>
  <div dir="auto" lang="en">Watch the launch, as in <a href="/someone/status/5">x.com/someone/status/5</a></div>
  <a href="/NASA/status/2123520987698270687">12:57 PM · Nov 19, 2026</a>
  ${currentControl()}
</article>
<article id="reply">
  <a href="/other">Other</a> <a href="/other/status/11">Nov 19</a>
  <div dir="auto" lang="en">A reply</div>
  ${currentControl()}
</article>
${SCRIPT}`;

const PICTURES_ADDRESS = "https://x.com/pictures";
const PICTURES_POST = "https://x.com/someone/status/1585341984679469057";
const STILL = "https://pbs.twimg.com/media/still?format=webp&name=medium";

/**
 * A post with pictures and a video, laid out the earlier way. Its text has an emoji
 * drawn as a picture, a line break, and a mention drawn as X draws one signed in, in
 * an element of its own drawn inline, and something it does not draw. Among its pictures are the video's still image,
 * drawn as X draws one, as a picture of its own; a link's card; and the picture of a
 * post it quotes, drawn inside it as an element that acts as a link.
 */
const PICTURES_PAGE = `<!doctype html>
<title>Home / X</title>
${STYLE}
<article id="pictures">
  <div data-testid="User-Name"><a href="/someone">Some One</a> <a href="/someone">@someone</a></div>
  <a href="/someone/status/1585341984679469057"><time>1h</time></a>
  <div data-testid="tweetText" lang="en"><span>Two pictures </span><img alt="🚀" width="16" height="16"><span> and a video
On two lines, for </span><div style="display: inline-flex"><span><a href="/grok">@grok</a></span></div><span> ?</span><span style="display: none">Show more</span></div>
  <a href="/someone/status/1585341984679469057/photo/1"><img alt="Image" width="40" height="40" src="https://pbs.twimg.com/media/first?format=webp&name=small"></a>
  <div data-testid="videoPlayer"><img alt="" width="40" height="40" src="${STILL}"><video poster="${STILL}" src="blob:https://x.com/0002"></video></div>
  <a href="https://example.com/article"><img alt="" width="40" height="40" src="https://pbs.twimg.com/card_img/1/a?format=webp&name=medium"></a>
  <a href="/someone/status/1585341984679469057/photo/2"><img alt="Image" width="40" height="40" src="https://pbs.twimg.com/media/second?format=webp&name=small"></a>
  <div role="link" tabindex="0">
    <div data-testid="User-Name"><a href="/quoted">Quoted</a></div>
    <img alt="Image" width="40" height="40" src="https://pbs.twimg.com/media/quoted?format=webp&name=small">
  </div>
  <button data-testid="like" type="button">like</button>
</article>
${SCRIPT}`;

/** What X's embedding service says of the post with pictures: its video, whose still image is the one above. */
const PICTURES_RECORD = {
  mediaDetails: [
    {
      type: "video",
      media_url_https: "https://pbs.twimg.com/media/still",
      video_info: {
        variants: [
          { content_type: "video/mp4", bitrate: 832000, url: "https://video.twimg.com/ext_tw_video/2/pu/vid/640x360/low.mp4" },
          { content_type: "video/mp4", bitrate: 2176000, url: "https://video.twimg.com/ext_tw_video/2/pu/vid/1280x720/high.mp4" },
        ],
      },
    },
  ],
};

/** Answers the browser for x.com with the pages above, and for X's hosts of pictures with a picture. */
async function serveX(context) {
  await context.route(/^https:\/\/x\.com\//, (route) => {
    const { pathname } = new URL(route.request().url());
    const body = pathname === "/pictures" ? PICTURES_PAGE : pathname.includes("/status/") ? POST_PAGE : TIMELINE_PAGE;
    return route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body });
  });
  await context.route(/^https:\/\/(pbs|video)\.twimg\.com\//, (route) =>
    route.fulfill({ status: 200, contentType: "image/png", body: pngBytes }),
  );
}

let browser;
let worker;

before(async () => {
  if (skip) return;
  browser = await launchExtension({ registerHost: false });
  worker = browser.worker;
  await serveX(browser.context);
});

after(async () => {
  await browser?.close();
});

/** Every external reaction given on X, which is what the stand-in application records in this file. */
const EVERYTHING = ["x-bookmark", "x-like"];

/** The stand-in application of reactionStandIn.js, in this file's service worker unless another is given. */
const standIn = (setting = {}, target = worker) => standInFor(target, { ...setting, everything: EVERYTHING });

/** What the browser last heard the application records of an external reaction, likes on X unless another is named. */
const heard = (target = worker, identifier = "x-like") => heardOf(target, identifier);

const requests = () => requestsTo(worker);

const open = (address) => openWatchedPage(browser.context, worker, address);

test("the script names the message and the setting as the service worker does", async () => {
  const shared = await readFile(path.join(extensionDirectory, "siteScriptCommon.js"), "utf8");
  const watcher = await readFile(path.join(extensionDirectory, "reactionWatcher.js"), "utf8");
  assert.ok(shared.includes(`"${EXTERNAL_REACTION_MESSAGE_TYPE}"`));
  assert.ok(shared.includes(`"${EXTERNAL_REACTIONS_SETTING_KEY}"`));
  assert.ok(shared.includes(`"${RECORDED_CHECK_MESSAGE_TYPE}"`));
  assert.ok(watcher.includes("EXTERNAL_REACTION_MESSAGE_TYPE"));
  assert.ok(watcher.includes("EXTERNAL_REACTIONS_SETTING_KEY"));
  assert.ok(watcher.includes("RECORDED_CHECK_MESSAGE_TYPE"));
  const script = await readFile(path.join(extensionDirectory, "xReactions.js"), "utf8");
  // Every external reaction given on X is one the script watches for.
  for (const identifier of EVERYTHING) {
    assert.ok(EXTERNAL_REACTIONS.some((each) => each.identifier === identifier && each.site === "X"), identifier);
    assert.ok(script.includes(`"${identifier}"`), identifier);
  }
  assert.deepEqual(EXTERNAL_REACTIONS.filter((each) => each.site === "X").map((each) => each.identifier).sort(), EVERYTHING);
});

test("while the record is turned off, neither a like nor a bookmark is reported", { skip }, async () => {
  await standIn({ recorded: false });
  const page = await open(TIMELINE_ADDRESS);
  try {
    await page.locator("#current button.like").click();
    await page.locator("#current button.bookmark").click();
    assert.equal(await page.locator("#current button.like").getAttribute("aria-pressed"), "true");
    assert.equal(await page.locator("#current button.bookmark").getAttribute("aria-pressed"), "true");
    await page.locator("#current").focus();
    await page.keyboard.press("b");
    await settle();
    assert.deepEqual(await requests(), []);
  } finally {
    await page.close();
  }
});

test("a like is reported with the post's own address, what it is called and the page it was given on", { skip }, async () => {
  await standIn();
  const page = await open(TIMELINE_ADDRESS);
  try {
    await page.bringToFront();
    await page.locator("#current button.like").click();
    await waitFor(async () => (await requests()).length === 1, "the like to be reported");
    assert.deepEqual(await requests(), [
      {
        version: 2,
        action: "record-external-reaction",
        externalReaction: "x-like",
        url: POST_ADDRESS,
        pageURL: TIMELINE_ADDRESS,
        pageTitle: "Home / X",
        title: 'NASA on X: "Watch the launch, as in x.com/someone/status/5 before it."',
        // The post has no picture, so its words are what the record keeps.
        text: "Watch   the launch, as in x.com/someone/status/5 before it.",
      },
    ]);
    // The toolbar button says what came of it.
    const tabId = await worker.evaluate(async () => (await chrome.tabs.query({ active: true, lastFocusedWindow: true }))[0].id);
    await waitFor(
      async () => (await worker.evaluate((tabId) => chrome.action.getBadgeText({ tabId }), tabId)) === "✓",
      "the toolbar button to show the mark",
    );
    assert.equal(await worker.evaluate((tabId) => chrome.action.getTitle({ tabId }), tabId), "Like on X recorded");

    // Another pressed control of the post is no reaction that is recorded.
    await page.getByRole("button", { name: /Repost/ }).click();
    await settle();
    assert.equal((await requests()).length, 1);
  } finally {
    await page.close();
  }
});

test("a like of a post sends its pictures and video to be kept, and not its video's still image, a card's or a quoted post's", { skip }, async () => {
  await standIn();
  await worker.evaluate((record) => {
    globalThis.service = [];
    globalThis.fetchBeforeTest ??= globalThis.fetch;
    globalThis.fetch = async (address) => {
      globalThis.service.push(String(address));
      return new Response(JSON.stringify(record), { headers: { "content-type": "application/json" } });
    };
  }, PICTURES_RECORD);
  const page = await open(PICTURES_ADDRESS);
  try {
    await page.locator("#pictures [data-testid='like']").click();
    await waitFor(async () => (await requests()).length === 1, "the like to be reported");
    const [given] = await requests();
    assert.equal(given.url, PICTURES_POST);
    // Each picture at the size it was posted, and the video's best file, in the order the post shows them.
    assert.deepEqual(given.media, [
      { kind: "image", url: "https://pbs.twimg.com/media/first?format=jpg&name=orig" },
      { kind: "video", url: "https://video.twimg.com/ext_tw_video/2/pu/vid/1280x720/high.mp4" },
      { kind: "image", url: "https://pbs.twimg.com/media/second?format=jpg&name=orig" },
    ]);
    assert.equal(given.text, "Two pictures 🚀 and a video\nOn two lines, for @grok ?");
    // The embedding service was asked once, for this post.
    const service = await worker.evaluate(() => globalThis.service);
    assert.equal(service.length, 1);
    assert.equal(new URL(service[0]).searchParams.get("id"), "1585341984679469057");

    // Taken back, nothing is sent to be kept.
    await page.locator("#pictures [data-testid='unlike']").click();
    await waitFor(async () => (await requests()).length === 2, "the like taken back to be reported");
    const withdrawn = (await requests())[1];
    assert.equal(withdrawn.action, "withdraw-external-reaction");
    assert.deepEqual(["media", "text"].filter((key) => key in withdrawn), []);
  } finally {
    await worker.evaluate(() => {
      globalThis.fetch = globalThis.fetchBeforeTest;
    });
    await page.close();
  }
});

test("a bookmark is reported apart from a like of the same post, and taken back for withdrawal", { skip }, async () => {
  await standIn();
  const page = await open(TIMELINE_ADDRESS);
  try {
    await page.bringToFront();
    await page.locator("#current button.like").click();
    await waitFor(async () => (await requests()).length === 1, "the like to be reported");
    await page.locator("#current button.bookmark").click();
    await waitFor(async () => (await requests()).length === 2, "the bookmark to be reported");
    const made = await requests();
    assert.deepEqual(made[1], {
      version: 2,
      action: "record-external-reaction",
      externalReaction: "x-bookmark",
      url: POST_ADDRESS,
      pageURL: TIMELINE_ADDRESS,
      pageTitle: "Home / X",
      title: 'NASA on X: "Watch the launch, as in x.com/someone/status/5 before it."',
      text: "Watch   the launch, as in x.com/someone/status/5 before it.",
    });
    assert.deepEqual({ ...made[0], externalReaction: "x-bookmark" }, made[1]);
    const tabId = await worker.evaluate(async () => (await chrome.tabs.query({ active: true, lastFocusedWindow: true }))[0].id);
    await waitFor(
      async () => (await worker.evaluate((tabId) => chrome.action.getTitle({ tabId }), tabId)) === "Bookmark on X recorded",
      "the toolbar button to say the bookmark was recorded",
    );

    // Taken back, where the post was bookmarked before this page showed it.
    await page.locator("#liked button.bookmark").click();
    await waitFor(async () => (await requests()).length === 3, "the withdrawal to be reported");
    const withdrawal = (await requests())[2];
    assert.deepEqual(
      [withdrawal.action, withdrawal.externalReaction, withdrawal.url],
      ["withdraw-external-reaction", "x-bookmark", "https://x.com/NASA/status/7"],
    );
  } finally {
    await page.close();
  }
});

test("with the record of one gesture turned off, the other is still reported", { skip }, async () => {
  await standIn({ recorded: ["x-like"] });
  const page = await open(TIMELINE_ADDRESS);
  try {
    await page.locator("#current button.bookmark").click();
    await page.locator("#current").focus();
    await page.keyboard.press("b");
    await settle();
    assert.deepEqual(await requests(), []);
    await page.locator("#current button.like").click();
    await waitFor(async () => (await requests()).length === 1, "the like to be reported");
    assert.equal((await requests())[0].externalReaction, "x-like");
  } finally {
    await page.close();
  }
});

test("a like taken back is reported for withdrawal", { skip }, async () => {
  await standIn();
  const page = await open(TIMELINE_ADDRESS);
  try {
    await page.locator("#liked button.like").click();
    await waitFor(async () => (await requests()).length === 1, "the withdrawal to be reported");
    const [request] = await requests();
    assert.equal(request.action, "withdraw-external-reaction");
    assert.equal(request.url, "https://x.com/NASA/status/7");
    assert.equal(request.title, 'NASA on X: "Liked before this page showed it"');
  } finally {
    await page.close();
  }
});

test("the earlier layout is read too, where the control is replaced when it changes over", { skip }, async () => {
  await standIn();
  const page = await open(TIMELINE_ADDRESS);
  try {
    await page.locator("#earlier [data-testid='like']").click();
    await waitFor(async () => (await requests()).length === 1, "the like to be reported");
    const [request] = await requests();
    assert.equal(request.action, "record-external-reaction");
    assert.equal(request.url, "https://x.com/someone/status/1585341984679469056");
    assert.equal(request.title, 'Some One on X: "The earlier layout"');

    await page.locator("#earlier [data-testid='unlike']").click();
    await waitFor(async () => (await requests()).length === 2, "the withdrawal to be reported");
    assert.equal((await requests())[1].action, "withdraw-external-reaction");

    await page.locator("#earlier [data-testid='bookmark']").click();
    await waitFor(async () => (await requests()).length === 3, "the bookmark to be reported");
    await page.locator("#earlier [data-testid='removeBookmark']").click();
    await waitFor(async () => (await requests()).length === 4, "the bookmark's withdrawal to be reported");
    assert.deepEqual(
      (await requests()).slice(2).map((request) => [request.action, request.externalReaction, request.url]),
      [
        ["record-external-reaction", "x-bookmark", "https://x.com/someone/status/1585341984679469056"],
        ["withdraw-external-reaction", "x-bookmark", "https://x.com/someone/status/1585341984679469056"],
      ],
    );
  } finally {
    await page.close();
  }
});

test("a control known only by its icon is a like control, and its post is named by its handle", { skip }, async () => {
  await standIn();
  const page = await open(TIMELINE_ADDRESS);
  try {
    await page.locator("#unnamed button.like").click();
    await waitFor(async () => (await requests()).length === 1, "the like to be reported");
    const [request] = await requests();
    assert.equal(request.url, "https://x.com/NASA/status/9");
    assert.equal(request.title, "@NASA on X");
  } finally {
    await page.close();
  }
});

test("a control that does not change over, and a click the page made itself, report nothing", { skip }, async () => {
  await standIn();
  const page = await open(TIMELINE_ADDRESS);
  try {
    // X asks someone not signed in to sign in, and leaves the control as it was.
    await page.locator("#refusing button.like").click();
    // A script's own click changes the control over, but no person made it.
    await page.evaluate(() => document.querySelector("#current button.like").click());
    assert.equal(await page.locator("#current button.like").getAttribute("aria-pressed"), "true");
    // Liked and taken back at once: the control is as it was when it is read again.
    await page.locator("#liked button.like").click();
    await page.locator("#liked button.like").click();
    await settle();
    const made = await requests();
    // The second of the two clicks finds the control changed back, which is a like given.
    assert.deepEqual(made.map((request) => [request.action, request.url]), [
      ["record-external-reaction", "https://x.com/NASA/status/7"],
    ]);
  } finally {
    await page.close();
  }
});

test("the L key likes and the B key bookmarks the post that has the keyboard, and not while typing", { skip }, async () => {
  await standIn();
  const page = await open(TIMELINE_ADDRESS);
  try {
    await page.locator("#field").focus();
    await page.keyboard.press("l");
    await page.keyboard.press("b");
    // With a modifier the key is another command. The stand-in changes the control
    // over all the same, and back on the second press; neither is the person's like.
    await page.locator("#current").focus();
    for (const key of ["Meta+l", "Meta+b", "Meta+l", "Meta+b"]) await page.keyboard.press(key);
    assert.equal(await page.locator("#current button.like").getAttribute("aria-pressed"), "false");
    await settle();
    assert.deepEqual(await requests(), []);

    await page.keyboard.press("l");
    await waitFor(async () => (await requests()).length === 1, "the like to be reported");
    assert.equal((await requests())[0].url, POST_ADDRESS);
    await page.keyboard.press("b");
    await waitFor(async () => (await requests()).length === 2, "the bookmark to be reported");
    assert.deepEqual(
      (await requests()).map((request) => [request.action, request.externalReaction, request.url]),
      [
        ["record-external-reaction", "x-like", POST_ADDRESS],
        ["record-external-reaction", "x-bookmark", POST_ADDRESS],
      ],
    );
  } finally {
    await page.close();
  }
});

test("on the page of one post, that post is known by the page and a reply by its own link", { skip }, async () => {
  await standIn();
  const page = await open(POST_ADDRESS);
  try {
    await page.locator("#focal button.like").click();
    await waitFor(async () => (await requests()).length === 1, "the like to be reported");
    await page.locator("#reply button.like").click();
    await waitFor(async () => (await requests()).length === 2, "the second like to be reported");
    const made = await requests();
    assert.deepEqual(made.map((request) => request.url), [POST_ADDRESS, "https://x.com/other/status/11"]);
    assert.equal(made[0].title, 'NASA on X: "Watch the launch, as in x.com/someone/status/5"');
    assert.equal(made[1].pageURL, POST_ADDRESS);
  } finally {
    await page.close();
  }
});

test("turning the record off stops a page already open, and the service worker refuses what still comes", { skip }, async () => {
  await standIn();
  const page = await open(TIMELINE_ADDRESS);
  try {
    await standIn({ recorded: false });
    await page.locator("#current button.like").click();
    await settle();
    assert.deepEqual(await requests(), []);

    // What a script from before the change, or a private window, would still send.
    const answers = await worker.evaluate(async (type) => {
      const message = { type, externalReaction: "x-like", given: true, address: "https://x.com/NASA/status/1" };
      const send = (tab) =>
        new Promise((resolve) => chrome.runtime.onMessage.dispatch(message, { id: chrome.runtime.id, tab }, resolve));
      const off = await send({ id: 1, url: "https://x.com/home", incognito: false });
      await chrome.storage.local.set({ externalReactions: { "x-like": true } });
      const privately = await send({ id: 1, url: "https://x.com/home", incognito: true });
      return { off, privately };
    }, EXTERNAL_REACTION_MESSAGE_TYPE);
    assert.equal(answers.off.ok, false);
    assert.match(answers.off.error, /turned off in the application/);
    assert.equal(answers.privately.ok, false);
    assert.match(answers.privately.error, /private window/);
    assert.deepEqual(await requests(), []);
  } finally {
    await page.close();
  }
});

test("a page asks what the application records when it is opened, and reports once the record is heard to be on", { skip }, async () => {
  // Turned on in the application's settings since the browser last heard.
  await standIn({ recorded: true, heard: false });
  const page = await open(TIMELINE_ADDRESS);
  try {
    await waitFor(async () => (await heard()) === true, "the browser hears that the record is on");
    await page.locator("#current button.like").click();
    await waitFor(async () => (await requests()).length === 1, "the like is reported");
    assert.equal((await requests())[0].action, "record-external-reaction");
  } finally {
    await page.close();
  }
});

test("a page shown again asks anew, so a record turned off in the application stops there", { skip }, async () => {
  await standIn();
  const page = await open(TIMELINE_ADDRESS);
  try {
    // Turned off in the application's settings, of which the browser has not heard.
    await standIn({ recorded: false, heard: true });
    await page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")));
    await waitFor(async () => (await heard()) === false, "the browser hears that the record is off");
    await page.locator("#current button.like").click();
    await settle();
    assert.deepEqual(await requests(), []);
  } finally {
    await page.close();
  }
});

test("a like the application refuses, its record being off, tells the browser so", { skip }, async () => {
  await standIn();
  const page = await open(TIMELINE_ADDRESS);
  try {
    // Off in the application, while the page and the worker still hold it to be on.
    await standIn({ recorded: false, heard: true });
    await page.locator("#current button.like").click();
    await waitFor(async () => (await requests()).length === 1, "the like is reported");
    await waitFor(async () => (await heard()) === false, "the browser hears that the record is off");
    // From then on nothing is reported.
    await page.locator("#unnamed button.like").click();
    await settle();
    assert.equal((await requests()).length, 1);
  } finally {
    await page.close();
  }
});

test("the built application records a like and a bookmark from the start, until a switch says not", { skip: skipWithoutHost }, async () => {
  const real = await launchExtension();
  try {
    await serveX(real.context);
    const page = await real.context.newPage();
    await page.goto(TIMELINE_ADDRESS);

    // Nothing was ever set: the application says it records everything.
    await waitFor(async () => (await heard(real.worker)) === true, "the browser hears that likes are recorded");
    assert.equal(await heard(real.worker, "x-bookmark"), true);

    const before = Date.now();
    await page.locator("#current button.like").click();
    const [item] = await waitForStoredItems(real.storeDirectory, 1);
    assert.equal(item.reactionIdentifier, "x-like");
    assert.match(item.id, /^🤍 Liked on X\/\d{4}-\d{2}-\d{2} \d{2}\.\d{2} NASA on X.*\.txt$/);
    // A post of words alone is kept as its words, and leads back to the post.
    assert.deepEqual(item.payload, { text: { _0: "Watch   the launch, as in x.com/someone/status/5 before it." } });
    assert.equal(item.provenance.method, "external-reaction");
    assert.equal(item.provenance.externalReaction, "x-like");
    assert.equal(item.provenance.pageURL, POST_ADDRESS);
    assert.match(item.provenance.title, /^NASA on X: "Watch the launch/);
    assert.ok(item.captureDate >= before && item.captureDate <= Date.now(), "the item is dated when the like was given");

    // A bookmark of the same post is a record of its own, in a section of its own.
    await page.locator("#current button.bookmark").click();
    const both = await waitForStoredItems(real.storeDirectory, 2);
    const bookmark = both.find((each) => each.reactionIdentifier === "x-bookmark");
    assert.match(bookmark.id, /^📑 Bookmarked on X\/\d{4}-\d{2}-\d{2} \d{2}\.\d{2} NASA on X/);
    assert.equal(bookmark.provenance.pageURL, POST_ADDRESS);
    assert.equal(bookmark.provenance.externalReaction, "x-bookmark");

    // The same like, given again after the page forgot it, is already on record.
    await page.reload();
    await page.locator("#current button.like").click();
    await settle();
    assert.equal((await storedItems(real.storeDirectory)).length, 2);
    // The browser's menus still offer the reactions of the button alone.
    const reply = await real.worker.evaluate(() =>
      chrome.runtime.sendNativeMessage("com.memorysynchub.universal_like_button", { version: 2, action: "list-reactions" }),
    );
    assert.deepEqual(reply.reactions.map((reaction) => reaction.id), ["thumbs-up", "heart", "star", "bookmark", "laugh"]);
    assert.deepEqual(reply.state.recordedExternalReactions, EVERY_EXTERNAL_REACTION);
    assert.equal(reply.state.recordsExternalReactions, true);

    // Turned off with the one switch in the toolbar popup: the application keeps the
    // setting, and the page already open stops reporting.
    const popup = await real.context.newPage();
    await popup.goto(`chrome-extension://${real.identifier}/popup.html`);
    await popup.getByRole("tab", { name: "Sites" }).click();
    const overAll = popup.getByRole("checkbox", { name: "Record reactions given on sites" });
    await waitFor(() => overAll.isEnabled(), "the switch can be used");
    assert.equal(await overAll.isChecked(), true);
    assert.equal(await popup.getByRole("checkbox", { name: "Bookmarks" }).isChecked(), true);
    await overAll.uncheck();
    await waitFor(async () => (await heard(real.worker)) === false, "the browser hears that nothing is recorded");
    assert.equal(await heard(real.worker, "x-bookmark"), false);
    const kept = JSON.parse(await readFile(real.settingsFile, "utf8"));
    assert.equal(kept.recordsExternalReactions, false);
    assert.deepEqual(kept.excludedExternalReactions, []);
    await page.locator("#earlier [data-testid='like']").click();
    await page.locator("#earlier [data-testid='bookmark']").click();
    await settle();
    assert.equal((await storedItems(real.storeDirectory)).length, 2);

    await overAll.check();
    await waitFor(async () => (await heard(real.worker)) === true, "the browser hears that the record is on again");
    await popup.close();

    // The record of likes turned off where the application keeps it, as its settings
    // do, with the browser not told: the next like is refused, the browser hears of it
    // from the refusal, and a bookmark is recorded still.
    await writeFile(
      real.settingsFile,
      JSON.stringify({ version: 2, recordsExternalReactions: true, excludedExternalReactions: ["x-like"] }),
    );
    await page.locator("#unnamed button.like").click();
    await waitFor(async () => (await heard(real.worker)) === false, "the browser hears that likes are not recorded");
    assert.equal(await heard(real.worker, "x-bookmark"), true);
    assert.equal((await storedItems(real.storeDirectory)).length, 2);
    await page.locator("#earlier [data-testid='removeBookmark']").click();
    await page.locator("#earlier [data-testid='bookmark']").click();
    const all = await waitForStoredItems(real.storeDirectory, 3);
    assert.deepEqual(all.map((each) => each.reactionIdentifier).sort(), ["x-bookmark", "x-bookmark", "x-like"]);
  } finally {
    await real.close();
  }
});

test("rapid visibility changes within the cooldown window do not re-ask the host", { skip }, async () => {
  await standIn();
  const page = await open(TIMELINE_ADDRESS);
  try {
    await standIn({ recorded: false, heard: true });
    const before = await timesListed(worker);
    await page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")));
    await waitFor(async () => (await heard()) === false, "the first visibility change checks what is recorded");
    assert.equal(await timesListed(worker), before + 1);

    await page.evaluate(() => {
      document.dispatchEvent(new Event("visibilitychange"));
      document.dispatchEvent(new Event("visibilitychange"));
    });
    await settle();
    assert.equal(await timesListed(worker), before + 1);
  } finally {
    await page.close();
  }
});
