// The toolbar popup as a page, with the browser's extension interface replaced by a
// stand-in. Each journey runs at the popup's usual width and at 320 pixels.

import assert from "node:assert/strict";
import test, { after, before } from "node:test";
import { chromium } from "playwright";

import { chromiumExecutable, startServer } from "./support.js";

const reactions = [
  { id: "thumbs-up", symbol: "👍", title: "Like" },
  { id: "heart", symbol: "❤️", title: "Love" },
  { id: "star", symbol: "⭐️", title: "Favorite" },
  { id: "bookmark", symbol: "🔖", title: "Read Later" },
  { id: "laugh", symbol: "😂", title: "Funny" },
];
const widths = [320, 800];
const executablePath = chromiumExecutable();
const skip = !executablePath && "no Chromium build is installed for Playwright";

let browser;
let server;

before(async () => {
  if (skip) return;
  browser = await chromium.launch({ executablePath });
  server = await startServer();
});

after(async () => {
  await browser?.close();
  await server?.stop();
});

/**
 * Opens the popup with a stand-in extension interface. The stand-in application keeps
 * the setting of what is recorded in `window.recorded` and says it in every reply,
 * unless `saysWhatIsRecorded` is false, as with an application from before the setting
 * was its own.
 */
async function openPopup(
  width,
  { tab, hostMissing = false, saveReply = { ok: true, saved: "link" }, stored = {}, recorded = [], saysWhatIsRecorded = true, setReply = null },
) {
  const page = await browser.newPage({ viewport: { width, height: 480 } });
  await page.addInitScript(
    ({ reactions, tab, hostMissing, saveReply, stored, recorded, saysWhatIsRecorded, setReply }) => {
      window.sentRequests = [];
      window.workerMessages = [];
      window.stored = stored;
      window.recorded = recorded;
      window.chrome = {
        tabs: { query: async () => [tab] },
        storage: {
          local: {
            get: async (key) => (key in window.stored ? { [key]: window.stored[key] } : {}),
            set: async (values) => void Object.assign(window.stored, values),
          },
        },
        runtime: {
          sendMessage: async (message) => void window.workerMessages.push(message),
          sendNativeMessage: async (host, request) => {
            window.sentRequests.push({ host, request });
            if (hostMissing) throw new Error("Specified native messaging host not found.");
            let reply = request.action === "list-reactions" ? { ok: true, reactions } : saveReply;
            if (request.action === "set-external-reaction-recorded") {
              reply = setReply ?? { ok: true };
              if (reply.ok) {
                window.recorded = window.recorded.filter((identifier) => identifier !== request.externalReaction);
                if (request.recorded) window.recorded.push(request.externalReaction);
              }
            }
            return saysWhatIsRecorded ? { ...reply, recordedExternalReactions: [...window.recorded] } : reply;
          },
        },
      };
      window.close = () => {
        window.closeWasRequested = true;
      };
    },
    { reactions, tab, hostMissing, saveReply, stored, recorded, saysWhatIsRecorded, setReply },
  );
  await page.goto(`${server.origin}/popup.html`);
  return page;
}

async function assertFitsWidth(page, width) {
  const scrollWidth = await page.evaluate(() => document.documentElement.scrollWidth);
  assert.ok(scrollWidth <= width, `content is ${scrollWidth}px wide in a ${width}px window`);
  for (const button of await page.getByRole("button").all()) {
    const box = await button.boundingBox();
    assert.ok(box.x >= 0 && box.x + box.width <= width, "a reaction button is cut off");
    assert.ok(box.width >= 40 && box.height >= 40, "a reaction button is smaller than 40px");
  }
}

for (const width of widths) {
  test(`reacting to the page saves it and closes the popup (${width}px)`, { skip }, async () => {
    const tab = { id: 3, url: "https://example.com/article", title: "An article" };
    const page = await openPopup(width, { tab });
    try {
      await page.getByRole("button", { name: "Funny" }).waitFor();
      assert.deepEqual(
        await page.getByRole("button").evaluateAll((buttons) => buttons.map((button) => button.getAttribute("aria-label"))),
        reactions.map((reaction) => reaction.title),
      );
      await assertFitsWidth(page, width);

      await page.getByRole("button", { name: "Love" }).click();
      await page.getByRole("status").filter({ hasText: "Saved under Love." }).waitFor();
      await page.waitForFunction(() => window.closeWasRequested === true);

      const sent = await page.evaluate(() => window.sentRequests);
      assert.deepEqual(sent.map((entry) => entry.host), Array(2).fill("io.github.fluffyrabbot.universal_like_button"));
      assert.deepEqual(sent[1].request, {
        version: 1, action: "save", reaction: "heart", kind: "page",
        pageURL: "https://example.com/article", pageTitle: "An article",
      });
      // Reaching the application tells the worker, so a stale "not connected" menu is rebuilt.
      assert.deepEqual(await page.evaluate(() => window.workerMessages), [{ type: "application-connected" }]);
    } finally {
      await page.close();
    }
  });

  test(`a missing application is explained instead of showing reactions (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, hostMissing: true });
    try {
      await page.getByRole("status").filter({ hasText: "Register in the Browser pane" }).waitFor();
      await page.getByRole("status").filter({ hasText: "Specified native messaging host not found." }).waitFor();
      assert.equal(await page.getByRole("button").count(), 0);
      assert.deepEqual(await page.evaluate(() => window.workerMessages), []);
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`the switch for likes on X shows the application's setting and asks the application to change it (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" } });
    try {
      const box = page.getByRole("checkbox", { name: "Likes on X" });
      await box.waitFor();
      await page.getByRole("button", { name: "Funny" }).waitFor();
      assert.equal(await box.isChecked(), false);
      assert.equal(await box.isEnabled(), true);
      await page.getByText("Nothing is recorded in a private window.").waitFor();
      await page.getByText("also under Browser in its settings").waitFor();
      assert.equal(await page.locator("#external-unavailable").isVisible(), false);
      await assertFitsWidth(page, width);
      const row = await page.locator("#external-switches label").boundingBox();
      assert.ok(row.height >= 32, "the switch's row is too low to press");

      // A click on the words turns it on, as on the box: in the application.
      await page.getByText("Likes on X").click();
      await page.waitForFunction(() => window.recorded.includes("x-like"));
      assert.equal(await box.isChecked(), true);
      const sent = await page.evaluate(() => window.sentRequests.at(-1).request);
      assert.deepEqual(sent, { version: 1, action: "set-external-reaction-recorded", externalReaction: "x-like", recorded: true });
      // What the application then says is kept for the script in X's pages.
      await page.waitForFunction(() => window.stored.externalReactions?.["x-like"] === true);

      await box.uncheck();
      await page.waitForFunction(() => window.recorded.length === 0 && window.stored.externalReactions?.["x-like"] === false);
      assert.equal(await box.isChecked(), false);
      // Saving the page is as it was.
      assert.equal(await page.getByRole("button").count(), reactions.length);
    } finally {
      await page.close();
    }
  });

  test(`a record turned on in the application is shown as on, whatever the browser last heard (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" },
      recorded: ["x-like", "one-a-later-version-records"],
      stored: { externalReactions: { "x-like": false } },
    });
    try {
      const box = page.getByRole("checkbox", { name: "Likes on X" });
      await page.getByRole("button", { name: "Funny" }).waitFor();
      assert.equal(await box.isChecked(), true);
      assert.equal(await box.isEnabled(), true);
      assert.deepEqual(await page.evaluate(() => window.stored.externalReactions), { "x-like": true });
    } finally {
      await page.close();
    }
  });

  test(`while the application is missing the switch shows what was last heard and cannot be used (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" },
      hostMissing: true,
      stored: { externalReactions: { "x-like": true } },
    });
    try {
      const box = page.getByRole("checkbox", { name: "Likes on X" });
      await box.waitFor();
      await page.getByRole("status").filter({ hasText: "Register in the Browser pane" }).waitFor();
      await page.getByRole("status").filter({ hasText: "works once the application is connected" }).waitFor();
      assert.equal(await box.isChecked(), true);
      assert.equal(await box.isDisabled(), true);
      assert.deepEqual(await page.evaluate(() => window.stored.externalReactions), { "x-like": true });
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`an application from before the setting was its own leaves the switch unusable (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, saysWhatIsRecorded: false });
    try {
      const box = page.getByRole("checkbox", { name: "Likes on X" });
      await page.getByRole("button", { name: "Funny" }).waitFor();
      await page.getByRole("status").filter({ hasText: "Update it to turn a record on or off." }).waitFor();
      assert.equal(await box.isDisabled(), true);
      assert.deepEqual(await page.evaluate(() => window.stored), {});
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`a setting the application could not keep is said, and the switch shows how it stands (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" },
      setReply: { ok: false, error: "The setting could not be kept." },
    });
    try {
      const box = page.getByRole("checkbox", { name: "Likes on X" });
      await page.getByRole("button", { name: "Funny" }).waitFor();
      await box.check({ noWaitAfter: true, force: true }).catch(() => {});
      await page.getByRole("status").filter({ hasText: "The setting could not be kept." }).waitFor();
      assert.equal(await box.isChecked(), false);
      assert.equal(await box.isEnabled(), true);
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`a page without a web address cannot be saved (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "chrome://extensions/" } });
    try {
      await page.getByRole("status").filter({ hasText: "Only pages with an http or https address" }).waitFor();
      assert.equal(await page.getByRole("button", { disabled: true }).count(), reactions.length);
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`a refused save shows the reason and lets the person try again (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" },
      saveReply: { ok: false, error: "The item could not be stored." },
    });
    try {
      await page.getByRole("button", { name: "Like" }).click();
      await page.getByRole("status").filter({ hasText: "The item could not be stored." }).waitFor();
      assert.equal(await page.getByRole("button", { disabled: true }).count(), 0);
      assert.equal(await page.evaluate(() => window.closeWasRequested ?? false), false);
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });
}
