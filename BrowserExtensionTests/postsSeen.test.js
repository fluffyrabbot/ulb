// The count of posts seen, in a real browser: a page laid out as a site lays out its
// posts, scrolled as a person scrolls it. No site is ever reached. The application is
// replaced with a stand-in that keeps what it is asked; the last test has the built
// application keep the counts in a real file.

import assert from "node:assert/strict";
import { readFile, writeFile } from "node:fs/promises";
import test, { after, before } from "node:test";

import { COUNT_SEND_ALARM_NAME, EXTERNAL_REACTIONS_SETTING_KEY, POSTS_SEEN_SETTING_KEY } from "../BrowserExtension/protocol.js";
import { SEEN_COUNT_KEY, addressDigest, dayOf } from "../BrowserExtension/seenCount.js";
import { EVERY_EXTERNAL_REACTION, openWatchedPage, requestsTo, settle } from "./reactionStandIn.js";
import { chromiumExecutable, hostIsBuilt, installMockNativeTransport, launchExtension, notBuiltReason, waitFor } from "./support.js";

const skip = !chromiumExecutable() && "no Chromium build is installed for Playwright";
const skipWithoutHost = skip || (!hostIsBuilt && notBuiltReason);

/** Posts 280 pixels tall, as a list of them on a site is laid out in a window 720 pixels tall. */
const STYLE = `<style>
  body { margin: 0; font: 15px system-ui; }
  [data-testid^="feedItem"], article, shreddit-post, .thing { display: block; box-sizing: border-box; height: 280px; margin: 0 0 12px; border: 1px solid #ccc; }
</style>`;

/** A list of Bluesky posts, `count` of them, each known by `prefix` and its number, with a like control that changes over. */
const blueskyFeed = (prefix, count = 12) => `<!doctype html>
<title>Discover — Bluesky</title>
${STYLE}
${Array.from({ length: count }, (_, index) => `<div id="${prefix}${index}" data-testid="feedItem-by-a.bsky.social">
  <a href="/profile/a.bsky.social/post/${prefix}${index}" aria-label="November 21, 2026">· Nov 21</a>
  <div data-testid="postText">Post ${index}</div>
  <button data-testid="likeBtn" aria-pressed="false" aria-label="Like (3 likes)">like</button>
</div>`).join("\n")}
<script>
  document.addEventListener("click", (event) => {
    const control = event.target.closest("[data-testid='likeBtn']");
    if (control) control.setAttribute("aria-label", control.getAttribute("aria-label").startsWith("Like") ? "Unlike (4 likes)" : "Like (3 likes)");
  });
</script>`;

/** Two posts on X, the first linking to a post it quotes after its own time of posting. */
const X_FEED = `<!doctype html>
<title>Home / X</title>
${STYLE}
<article><a href="/NASA/status/1001"><time datetime="2026-11-21">Nov 21</time></a><a href="/ESA/status/9">quoted</a></article>
<article><a href="/ESA/status/1002"><time datetime="2026-11-21">Nov 21</time></a></article>`;

/** A post in each of Reddit's layouts. */
const REDDIT_FEED = `<!doctype html>
<title>r/swift</title>
${STYLE}
<shreddit-post permalink="/r/swift/comments/1abc2d/a_title/" post-title="A title"><template shadowrootmode="open"><slot></slot></template></shreddit-post>
<div class="thing link" data-permalink="/r/swift/comments/9zz/older/"></div>`;

const page = (html) => (route) => route.fulfill({ status: 200, contentType: "text/html", body: html });

async function serveSites(context) {
  await context.route(/^https:\/\/bsky\.app\//, (route) => {
    const prefix = new URL(route.request().url()).searchParams.get("feed") ?? "p";
    return page(blueskyFeed(prefix))(route);
  });
  await context.route(/^https:\/\/x\.com\//, page(X_FEED));
  await context.route(/^https:\/\/(www|old)\.reddit\.com\//, page(REDDIT_FEED));
}

let browser;
let worker;

before(async () => {
  if (skip) return;
  browser = await launchExtension({ registerHost: false });
  worker = browser.worker;
  await serveSites(browser.context);
});

after(async () => {
  await browser?.close();
});

/**
 * Replaces the application with a stand-in that keeps every request but those for its
 * reactions, counts posts seen when `counting` and records the external reactions
 * listed. Forgets what the browser counted before.
 */
async function standIn({ counting = true, recorded = [] } = {}) {
  await installMockNativeTransport(worker);
  await worker.evaluate(
    async ({ counting, recorded, everything, recordedKey, countingKey, alarm }) => {
      globalThis.requests = [];
      globalThis.listed ??= 0;
      globalThis.universalLikeButtonTestHostHandler = async (request) => {
        const common = {
          state: {
            revision: "first",
            recordedExternalReactions: recorded,
            recordsExternalReactions: true,
            includedExternalReactions: everything,
            countsPostsSeen: counting,
            captureBar: {
              siteScope: "all-sites",
              availability: "everywhere",
              enabledTargets: ["media", "selection", "posts-and-cards", "links", "blocks", "page"],
              orientation: "horizontal",
              modifierBehavior: "suppress-with-option",
              hostRules: {},
            },
          },
        };
        if (request.action === "list-reactions") {
          globalThis.listed += 1;
          return { ok: true, reactions: [], ...common };
        }
        if (request.action === "note-site-check") return { ok: true, ...common };
        globalThis.requests.push(request);
        if (request.action === "count-seen" && !counting) return { ok: false, error: "The count is off.", ...common };
        return { ok: true, saved: "link", ...common };
      };
      await chrome.alarms.clear(alarm);
      await chrome.storage.session.remove("seenCount");
      await chrome.storage.local.set({
        [recordedKey]: Object.fromEntries(everything.map((each) => [each, recorded.includes(each)])),
        [countingKey]: counting,
      });
    },
    {
      counting, recorded, everything: EVERY_EXTERNAL_REACTION,
      recordedKey: EXTERNAL_REACTIONS_SETTING_KEY, countingKey: POSTS_SEEN_SETTING_KEY, alarm: COUNT_SEND_ALARM_NAME,
    },
  );
}

/** What the service worker keeps of the count while the browser runs. */
const kept = () => worker.evaluate(async (key) => (await chrome.storage.session.get(key))[key] ?? null, SEEN_COUNT_KEY);
/** Sorted digests of the posts of a site seen today. */
const seenOn = async (site) => Object.keys((await kept())?.seen?.[site] ?? {}).sort();
const digestsOf = (addresses) => addresses.map(addressDigest).sort();
/** Has the service worker send what it counted now, not half a minute on. */
const sendNow = () => worker.evaluate((alarm) => chrome.alarms.create(alarm, { when: Date.now() }), COUNT_SEND_ALARM_NAME);
const open = (address) => openWatchedPage(browser.context, worker, address);
const today = () => dayOf(new Date());
const post = (name) => `https://bsky.app/profile/a.bsky.social/post/${name}`;

/** The posts of a page that are on the screen enough to be seen: half of each, or half the window's height. */
const onScreen = (tab) =>
  tab.evaluate(() =>
    [...document.querySelectorAll("[data-testid^='feedItem-by-']")]
      .filter((element) => {
        const box = element.getBoundingClientRect();
        const visible = Math.max(0, Math.min(box.bottom, innerHeight) - Math.max(box.top, 0));
        return visible / box.height >= 0.5 || visible >= innerHeight / 2;
      })
      .map((element) => element.id),
  );

test("each post on the screen for a second is counted once a day, and only the counts are sent", { skip }, async () => {
  await standIn();
  const tab = await open("https://bsky.app/?feed=a");
  try {
    const first = digestsOf((await onScreen(tab)).map(post));
    assert.ok(first.length >= 2, "more than one post is on the screen");
    await waitFor(async () => (await seenOn("bluesky")).length === first.length, "the posts on the screen to be counted");
    await settle(1500);
    assert.deepEqual(await seenOn("bluesky"), first, "no post off the screen is counted");
    assert.equal(JSON.stringify(await kept()).includes("https://"), false, "session storage holds digests only");

    // Scrolled by less than a window at a time, each post is on the screen whole for a while.
    for (let position = 400; position < 12 * 292; position += 400) {
      await tab.evaluate((top) => window.scrollTo(0, top), position);
      await settle(1300);
    }
    const every = digestsOf(Array.from({ length: 12 }, (_, index) => post(`a${index}`)));
    await waitFor(async () => (await seenOn("bluesky")).length === 12, "every post to be counted");
    assert.deepEqual(await seenOn("bluesky"), every);

    // Seen again the same day, as on opening the page again, they are not counted again.
    await tab.reload();
    await settle(3500);
    assert.equal((await kept()).pending[today()].bluesky.seen, 12);

    await sendNow();
    await waitFor(async () => (await requestsTo(worker)).length === 1, "the count to be sent");
    assert.deepEqual(await requestsTo(worker), [
      { version: 2, action: "count-seen", counts: [{ day: today(), site: "bluesky", seen: 12, given: {} }] },
    ]);
    await waitFor(
      async () => Object.keys((await kept())?.pending ?? {}).length === 0,
      "what was sent to be cleared from pending counts",
    );
    assert.deepEqual((await kept()).pending, {}, "what was sent is no longer pending");
  } finally {
    await tab.close();
  }
});

test("a post passed over in less than a second is not counted", { skip }, async () => {
  await standIn();
  const tab = await browser.context.newPage();
  try {
    await tab.goto("https://bsky.app/?feed=b");
    await tab.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
    const last = digestsOf((await onScreen(tab)).map(post));
    await waitFor(async () => (await seenOn("bluesky")).length >= last.length, "the posts at the end to be counted");
    await settle(1500);
    assert.deepEqual(await seenOn("bluesky"), last);
  } finally {
    await tab.close();
  }
});

test("a reaction given counts for the rate whether or not it is recorded, and taken back takes its one away", { skip }, async () => {
  await standIn({ recorded: [] });
  const tab = await open("https://bsky.app/?feed=c");
  try {
    const like = tab.locator("#c0 [data-testid='likeBtn']");
    await like.click();
    await waitFor(async () => (await kept())?.pending?.[today()]?.bluesky?.given?.["bluesky-like"] === 1, "the like to be counted");
    await like.click();
    await waitFor(async () => (await kept()).pending[today()].bluesky.given["bluesky-like"] === 0, "the like taken back to be taken away");
    await like.click();
    await waitFor(async () => (await kept()).pending[today()].bluesky.given["bluesky-like"] === 1, "the like given again to be counted");
    await settle(1500);
    await waitFor(
      async () => ((await kept())?.pending?.[today()]?.bluesky?.seen ?? 0) >= 2,
      "the posts on the screen to be counted",
    );

    await sendNow();
    await waitFor(async () => (await requestsTo(worker)).some((request) => request.action === "count-seen"), "the count to be sent");
    const sent = await requestsTo(worker);
    // With the record off, nothing is recorded; the count is apart from it.
    assert.deepEqual(sent.map((request) => request.action), ["count-seen"]);
    assert.equal(sent[0].counts.length, 1);
    assert.equal(sent[0].counts[0].site, "bluesky");
    assert.deepEqual(sent[0].counts[0].given, { "bluesky-like": 1 });
    assert.ok(sent[0].counts[0].seen >= 2);
  } finally {
    await tab.close();
  }
});

test("with the count off nothing is counted or sent", { skip }, async () => {
  await standIn({ counting: false, recorded: ["bluesky-like"] });
  const tab = await open("https://bsky.app/?feed=d");
  try {
    await settle(3500);
    await tab.locator("#d0 [data-testid='likeBtn']").click();
    await waitFor(async () => (await requestsTo(worker)).length === 1, "the like to be recorded");
    assert.deepEqual((await requestsTo(worker)).map((request) => request.action), ["record-external-reaction"]);
    assert.equal(await kept(), null);
    assert.equal(await worker.evaluate((alarm) => chrome.alarms.get(alarm).then(Boolean), COUNT_SEND_ALARM_NAME), false);
  } finally {
    await tab.close();
  }
});

test("a post on X and on Reddit, in either layout, is counted by the address its reactions are given to", { skip }, async () => {
  await standIn();
  const x = await open("https://x.com/home");
  const reddit = await open("https://www.reddit.com/r/swift/");
  try {
    await waitFor(async () => (await seenOn("x")).length === 2 && (await seenOn("reddit")).length === 2, "the posts to be counted");
    assert.deepEqual(await seenOn("x"), digestsOf(["https://x.com/ESA/status/1002", "https://x.com/NASA/status/1001"]));
    assert.deepEqual(
      await seenOn("reddit"),
      digestsOf(["https://www.reddit.com/r/swift/comments/1abc2d/a_title/", "https://www.reddit.com/r/swift/comments/9zz/older/"]),
    );
  } finally {
    await x.close();
    await reddit.close();
  }
});

test("the built application adds what the browser counted to its file", { skip: skipWithoutHost }, async () => {
  const real = await launchExtension();
  try {
    await serveSites(real.context);
    await writeFile(real.settingsFile, JSON.stringify({ version: 3, countsPostsSeen: true }));
    // A page opened has the application asked how its setting stands, and starts counting once it hears.
    const tab = await real.context.newPage();
    await tab.goto("https://x.com/home");
    await waitFor(
      async () => (await real.worker.evaluate(async (key) => (await chrome.storage.local.get(key))[key], POSTS_SEEN_SETTING_KEY)) === true,
      "the browser to hear the count is on",
    );
    await waitFor(
      async () => (await real.worker.evaluate(async (key) => (await chrome.storage.session.get(key))[key]?.pending, SEEN_COUNT_KEY)) !== undefined,
      "the posts to be counted",
    );
    await real.worker.evaluate((alarm) => chrome.alarms.create(alarm, { when: Date.now() }), COUNT_SEND_ALARM_NAME);
    await waitFor(async () => {
      try {
        return JSON.parse(await readFile(real.ratesFile, "utf8")).days?.length === 1;
      } catch {
        return false;
      }
    }, "the application to keep the count");
    assert.deepEqual(JSON.parse(await readFile(real.ratesFile, "utf8")), {
      version: 1,
      days: [{ day: today(), site: "x", seen: 2, given: {} }],
    });
  } finally {
    await real.close();
  }
});
