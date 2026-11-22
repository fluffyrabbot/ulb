// The tabs already open when the extension is reloaded or updated, in a real browser.
// The browser cuts the scripts of those pages off from the extension and adds the new
// ones only to pages opened later, so the extension puts its site scripts back into
// the open tabs itself; without that, a page would record nothing until reloaded.

import assert from "node:assert/strict";
import test, { after, before } from "node:test";

import { openWatchedPage, requestsTo, standIn } from "./reactionStandIn.js";
import { chromiumExecutable, enableDeveloperMode, launchExtension, waitFor } from "./support.js";

const skip = !chromiumExecutable() && "no Chromium build is installed for Playwright";

/** A post in the layout of old Reddit, which a person may also be given at www.reddit.com. */
const OLD_REDDIT_PAGE = `<!doctype html>
<title>reddit: the front page of the internet</title>
<div id="post" class="thing link" data-permalink="/r/swift/comments/1abc2d/a_title_of_words/" data-subreddit-prefixed="r/swift">
  <div class="midcol unvoted"><div class="arrow up" role="button" aria-label="upvote">▲</div></div>
  <div class="entry"><p class="title"><a class="title" href="https://example.com/">A title of words</a></p></div>
</div>
<script>
  document.addEventListener("click", (event) => {
    if (!event.target.matches(".arrow")) return;
    const given = event.target.classList.toggle("upmod");
    event.target.classList.toggle("up", !given);
    const vote = event.target.closest(".midcol");
    vote.classList.toggle("likes", given);
    vote.classList.toggle("unvoted", !given);
  });
</script>`;

let browser;
let worker;

before(async () => {
  if (skip) return;
  browser = await launchExtension({ registerHost: false });
  worker = browser.worker;
  // Without Developer mode the browser turns off an unpacked extension that reloads.
  await enableDeveloperMode(browser.context);
  await browser.context.route(/^https:\/\/www\.reddit\.com\//, (route) =>
    route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: OLD_REDDIT_PAGE }),
  );
});

after(async () => {
  await browser?.close();
});

/** Reloads the extension, as an update or the reload of an unpacked copy does, and returns its new worker. */
async function reloadExtension() {
  const replaced = browser.context.waitForEvent("serviceworker", { timeout: 20000 });
  await worker.evaluate(() => chrome.runtime.reload()).catch(() => {});
  worker = await replaced;
  return worker;
}

test("a page open while the extension is reloaded goes on recording its reactions", { skip }, async () => {
  await standIn(worker);
  const page = await openWatchedPage(browser.context, worker, "https://www.reddit.com/");
  try {
    await page.locator("#post .arrow").click();
    await waitFor(async () => (await requestsTo(worker)).length === 1, "the upvote to be reported");

    await reloadExtension();
    await standIn(worker);
    // Taken back on the page that was open all along.
    await waitFor(async () => {
      await page.locator("#post .arrow").click();
      await new Promise((resolve) => setTimeout(resolve, 1500));
      return (await requestsTo(worker)).length > 0;
    }, "the page to report again after the reload", 20000);
    const [first] = await requestsTo(worker);
    assert.equal(first.externalReaction, "reddit-upvote");
    assert.equal(first.url, "https://www.reddit.com/r/swift/comments/1abc2d/a_title_of_words/");
  } finally {
    await page.close();
  }
});
