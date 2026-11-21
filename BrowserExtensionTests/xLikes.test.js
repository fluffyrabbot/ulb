// The record of likes given on X, in a real browser. X itself is never reached: the
// browser is answered for x.com by pages made to be laid out as X lays out posts, in
// both of the ways it has, with a script that changes a like control over as X does.
// In most of this file the application is replaced with a stand-in that records what
// it is asked; the last test has the built application record a like in a real store.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import test, { after, before } from "node:test";

import {
  EXTERNAL_REACTIONS_SETTING_KEY,
  EXTERNAL_REACTION_MESSAGE_TYPE,
  externalReaction,
} from "../BrowserExtension/protocol.js";
import {
  chromiumExecutable,
  extensionDirectory,
  hostIsBuilt,
  launchExtension,
  notBuiltReason,
  storedItems,
  waitFor,
  waitForStoredItems,
} from "./support.js";

const skip = !chromiumExecutable() && "no Chromium build is installed for Playwright";
const skipWithoutHost = skip || (!hostIsBuilt && notBuiltReason);

const TIMELINE_ADDRESS = "https://x.com/home";
const POST_ADDRESS = "https://x.com/NASA/status/2123520987698270687";

/** What stands in for X's own script: a click or the L key changes a like control over. */
const SCRIPT = `<script>
  function changeOver(control) {
    if (control.dataset.refuses !== undefined) return;
    if (control.dataset.testid) {
      // The earlier layout puts another element in the control's place.
      const next = document.createElement("button");
      next.dataset.testid = control.dataset.testid === "like" ? "unlike" : "like";
      next.textContent = next.dataset.testid;
      control.replaceWith(next);
    } else {
      const given = control.getAttribute("aria-pressed") !== "true";
      control.setAttribute("aria-pressed", String(given));
      control.setAttribute("aria-label", given ? "1706 Likes. Liked" : "1705 Likes. Like");
    }
  }
  const controls = "[data-testid='like'], [data-testid='unlike'], button.like";
  document.addEventListener("click", (event) => {
    const control = event.target.closest(controls);
    if (control) changeOver(control);
  });
  document.addEventListener("keydown", (event) => {
    const control = document.activeElement?.closest("article")?.querySelector(controls);
    if (event.key === "l" && control) changeOver(control);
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

/**
 * A list of posts. The first is laid out as X lays posts out now: no names on its
 * parts, its time of posting a plain link, and other controls that are pressed or not
 * as the like control is. Its text links to another post. The second is laid out the
 * earlier way. The third is already liked. The fourth refuses, as X does for someone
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
  <button type="button" aria-pressed="false" aria-label="Bookmark"><svg><use href="#icon-bookmark"></use></svg></button>
</article>
<article id="earlier">
  <div data-testid="User-Name"><a href="/someone">Some One</a> <a href="/someone">@someone</a></div>
  <a href="/someone/status/1585341984679469056"><time>1h</time></a>
  <div data-testid="tweetText">The earlier layout</div>
  <button data-testid="like" type="button">like</button>
</article>
<article id="liked">
  <a href="/NASA">NASA</a> <a href="/NASA/status/7">Nov 19</a>
  <div dir="auto" lang="en">Liked before this page showed it</div>
  ${currentControl({ given: true })}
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

/** Answers the browser for x.com with the pages above. */
async function serveX(context) {
  await context.route(/^https:\/\/x\.com\//, (route) => {
    const isPost = new URL(route.request().url()).pathname.includes("/status/");
    return route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: isPost ? POST_PAGE : TIMELINE_PAGE });
  });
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

/** Replaces the application with a stand-in that records every request, and turns the record on or off. */
async function standIn({ recorded = true } = {}, target = worker) {
  await target.evaluate(
    async ({ key, recorded }) => {
      globalThis.requests = [];
      chrome.runtime.sendNativeMessage = async (host, request) => {
        if (request.action === "list-reactions") return { ok: true, reactions: [], revision: "first" };
        globalThis.requests.push(request);
        if (request.action === "record-external-reaction") return { ok: true, saved: "link", revision: "first" };
        return { ok: true, removed: 1, revision: "first" };
      };
      await chrome.storage.local.set({ [key]: { "x-like": recorded } });
    },
    { key: EXTERNAL_REACTIONS_SETTING_KEY, recorded },
  );
}

const requests = () => worker.evaluate(() => globalThis.requests);

async function open(address) {
  const page = await browser.context.newPage();
  await page.goto(address);
  return page;
}

/** Waits past the time the page's script takes to read a control again, and then some. */
const settle = () => new Promise((resolve) => setTimeout(resolve, 1700));

test("the script names the message and the setting as the service worker does", async () => {
  const script = await readFile(path.join(extensionDirectory, "xLikes.js"), "utf8");
  assert.ok(script.includes(`"${EXTERNAL_REACTION_MESSAGE_TYPE}"`));
  assert.ok(script.includes(`"${EXTERNAL_REACTIONS_SETTING_KEY}"`));
  assert.ok(externalReaction("x-like"));
  assert.ok(script.includes(`"x-like"`));
});

test("until the record is turned on, a like is not reported", { skip }, async () => {
  await standIn({ recorded: false });
  const page = await open(TIMELINE_ADDRESS);
  try {
    await page.locator("#current button.like").click();
    assert.equal(await page.locator("#current button.like").getAttribute("aria-pressed"), "true");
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
        version: 1,
        action: "record-external-reaction",
        externalReaction: "x-like",
        url: POST_ADDRESS,
        pageURL: TIMELINE_ADDRESS,
        pageTitle: "Home / X",
        title: 'NASA on X: "Watch the launch, as in x.com/someone/status/5 before it."',
      },
    ]);
    // The toolbar button says what came of it.
    const tabId = await worker.evaluate(async () => (await chrome.tabs.query({ active: true, lastFocusedWindow: true }))[0].id);
    await waitFor(
      async () => (await worker.evaluate((tabId) => chrome.action.getBadgeText({ tabId }), tabId)) === "✓",
      "the toolbar button to show the mark",
    );
    assert.equal(await worker.evaluate((tabId) => chrome.action.getTitle({ tabId }), tabId), "Like on X recorded");

    // The other pressed controls of the post are not likes.
    await page.getByRole("button", { name: "Bookmark" }).first().click();
    await page.getByRole("button", { name: /Repost/ }).click();
    await settle();
    assert.equal((await requests()).length, 1);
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

test("the L key likes the post that has the keyboard, and not while typing", { skip }, async () => {
  await standIn();
  const page = await open(TIMELINE_ADDRESS);
  try {
    await page.locator("#field").focus();
    await page.keyboard.press("l");
    await page.locator("#current").focus();
    await page.keyboard.press("Meta+l");
    await settle();
    assert.deepEqual(await requests(), []);

    await page.keyboard.press("l");
    await waitFor(async () => (await requests()).length === 1, "the like to be reported");
    assert.equal((await requests())[0].url, POST_ADDRESS);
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
    assert.match(answers.off.error, /not turned on/);
    assert.equal(answers.privately.ok, false);
    assert.match(answers.privately.error, /private window/);
    assert.deepEqual(await requests(), []);
  } finally {
    await page.close();
  }
});

test("the built application files a like under a reaction of its own, with the time and the page", { skip: skipWithoutHost }, async () => {
  const real = await launchExtension();
  try {
    await serveX(real.context);
    await real.worker.evaluate((key) => chrome.storage.local.set({ [key]: { "x-like": true } }), EXTERNAL_REACTIONS_SETTING_KEY);
    const page = await real.context.newPage();
    await page.goto(TIMELINE_ADDRESS);
    const before = Date.now();
    await page.locator("#current button.like").click();
    const [item] = await waitForStoredItems(real.storeDirectory, 1);
    assert.equal(item.reactionIdentifier, "x-like");
    assert.match(item.id, /^🤍 Liked on X\/\d{4}-\d{2}-\d{2} \d{2}\.\d{2} NASA on X/);
    assert.deepEqual(item.payload, { link: { _0: POST_ADDRESS } });
    assert.equal(item.provenance.method, "external-reaction");
    assert.equal(item.provenance.pageURL, TIMELINE_ADDRESS);
    assert.equal(item.provenance.pageTitle, "Home / X");
    assert.match(item.provenance.title, /^NASA on X: "Watch the launch/);
    assert.ok(item.captureDate >= before && item.captureDate <= Date.now(), "the item is dated when the like was given");

    // The same like, given again after the page forgot it, is already on record.
    await page.reload();
    await page.locator("#current button.like").click();
    await settle();
    assert.equal((await storedItems(real.storeDirectory)).length, 1);
    // The browser's menus still offer the reactions of the button alone.
    const reply = await real.worker.evaluate(() =>
      chrome.runtime.sendNativeMessage("io.github.fluffyrabbot.universal_like_button", { version: 1, action: "list-reactions" }),
    );
    assert.deepEqual(reply.reactions.map((reaction) => reaction.id), ["thumbs-up", "heart", "star", "bookmark", "laugh"]);
  } finally {
    await real.close();
  }
});
