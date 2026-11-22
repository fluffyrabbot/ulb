// The toolbar popup as a page, with the browser's extension interface replaced by a
// stand-in. Each journey runs at the popup's usual width and at 320 pixels.

import assert from "node:assert/strict";
import test, { after, before } from "node:test";
import { chromium } from "playwright";

import { EXTERNAL_REACTIONS } from "../BrowserExtension/protocol.js";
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

/** Every external reaction the stand-in application records, in the order it says them. */
const everyExternalReaction = EXTERNAL_REACTIONS.map((each) => each.identifier).sort();

/** The browser's copy of the setting when every reaction is recorded but those named. */
const storedSetting = (...notRecorded) =>
  Object.fromEntries(EXTERNAL_REACTIONS.map((each) => [each.identifier, !notRecorded.includes(each.identifier)]));

/** The browser's copy of the setting when only those named are recorded. */
const storedOnly = (...recorded) => storedSetting(...everyExternalReaction.filter((identifier) => !recorded.includes(identifier)));

/** The switches that are the application's setting; the bar's on every site is the extension's own. */
const applicationSwitches = (page) => page.locator("#external-reactions, #posts-seen").getByRole("checkbox");

/** A gesture's own switch among those under X. */
const underX = (page, name) => page.getByRole("group", { name: "On X", exact: true }).getByRole("checkbox", { name });

/**
 * Opens the popup with a stand-in extension interface. The stand-in application keeps
 * its setting in `window.setting`: `recording`, the one switch over every record, and
 * `excluded`, the external reactions whose own switch is off. It records everything
 * unless told otherwise, and says how the setting stands in every reply.
 *
 * `application` makes it an earlier one: `"before-switch-over-all"` kept a list of
 * what was turned on, here `recorded`, and said only that; `"before-setting"` said
 * nothing of what it records.
 */
async function openPopup(
  width,
  {
    tab,
    hostMissing = false,
    saveReply = { ok: true, saved: "link" },
    stored = {},
    recording = true,
    excluded = [],
    recorded = [],
    application = "current",
    setReply = null,
    counting = false,
    orientation = "horizontal",
    noting = false,
    readsEverySite = false,
    grantsEverySite = true,
  },
) {
  const page = await browser.newPage({ viewport: { width, height: 480 } });
  await page.addInitScript(
    ({ reactions, tab, hostMissing, saveReply, stored, recording, excluded, recorded, application, setReply, counting, orientation, noting, everyExternalReaction, readsEverySite, grantsEverySite }) => {
      window.sentRequests = [];
      window.readsEverySite = readsEverySite;
      window.permissionRequests = [];
      window.workerMessages = [];
      window.stored = stored;
      window.setting = { recording, excluded, counting, orientation, noting };
      window.recorded = recorded;
      const included = () => everyExternalReaction.filter((identifier) => !window.setting.excluded.includes(identifier));
      const withSetting = (reply) => {
        if (application === "before-setting") return reply;
        if (application === "before-switch-over-all") return { ...reply, recordedExternalReactions: [...window.recorded] };
        return {
          ...reply,
          recordedExternalReactions: window.setting.recording ? included() : [],
          recordsExternalReactions: window.setting.recording,
          includedExternalReactions: included(),
          countsPostsSeen: window.setting.counting,
          reactionBarOrientation: window.setting.orientation,
          // A host with no application beside it says nothing of the note.
          ...(window.setting.noting === null ? {} : { notesClipboardOrigin: window.setting.noting }),
        };
      };
      const everySite = (origins) => origins.length === 2 && origins.includes("http://*/*") && origins.includes("https://*/*");
      window.chrome = {
        tabs: { query: async () => [tab] },
        permissions: {
          contains: async ({ origins }) => everySite(origins) && window.readsEverySite,
          request: async ({ origins }) => {
            window.permissionRequests.push(origins);
            if (everySite(origins) && grantsEverySite) window.readsEverySite = true;
            return window.readsEverySite;
          },
        },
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
                window.setting.excluded = window.setting.excluded.filter((identifier) => identifier !== request.externalReaction);
                if (!request.recorded) window.setting.excluded.push(request.externalReaction);
                window.recorded = window.recorded.filter((identifier) => identifier !== request.externalReaction);
                if (request.recorded) window.recorded.push(request.externalReaction);
              }
            }
            if (request.action === "set-counting-seen") {
              reply = setReply ?? { ok: true };
              if (reply.ok) window.setting.counting = request.counting;
            }
            if (request.action === "set-reaction-bar-orientation") {
              reply = setReply ?? { ok: true };
              if (reply.ok) window.setting.orientation = request.orientation;
            }
            if (request.action === "set-noting-clipboard-origin") {
              reply = setReply ?? { ok: true };
              if (reply.ok) window.setting.noting = request.noting;
            }
            if (request.action === "set-recording") {
              reply = setReply ?? { ok: true };
              if (reply.ok) window.setting.recording = request.recorded;
            }
            return withSetting(reply);
          },
        },
      };
      window.close = () => {
        window.closeWasRequested = true;
      };
    },
    { reactions, tab, hostMissing, saveReply, stored, recording, excluded, recorded, application, setReply, counting, orientation, noting, everyExternalReaction, readsEverySite, grantsEverySite },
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
  test(`the bar on every site is off until the browser gives leave, and asks for it from the switch (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" } });
    try {
      const everySite = page.getByRole("checkbox", { name: "On every site" });
      await page.waitForFunction(() => !document.getElementById("reaction-bar-everywhere").disabled);
      assert.equal(await everySite.isChecked(), false);
      const note = await page.locator("#reaction-bar-note").boundingBox();
      assert.ok(note.x >= 0 && note.x + note.width <= width, "the note is cut off");
      await assertFitsWidth(page, width);

      await everySite.click();
      await page.waitForFunction(() => window.stored.showsReactionBarEverywhere === true);
      assert.deepEqual(await page.evaluate(() => window.permissionRequests), [["http://*/*", "https://*/*"]]);
      assert.equal(await everySite.isChecked(), true);

      // Off keeps the browser's leave and hides the bar.
      await everySite.click();
      await page.waitForFunction(() => window.stored.showsReactionBarEverywhere === false);
      assert.equal(await page.evaluate(() => window.readsEverySite), true);
    } finally {
      await page.close();
    }
  });

  test(`a refused leave leaves the bar's switch off and says where the reactions are (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, grantsEverySite: false });
    try {
      const everySite = page.getByRole("checkbox", { name: "On every site" });
      await page.waitForFunction(() => !document.getElementById("reaction-bar-everywhere").disabled);
      await everySite.click();
      await page.getByRole("status").filter({ hasText: "the reactions stay in the right-click menu" }).waitFor();
      assert.equal(await everySite.isChecked(), false);
      assert.equal(await page.evaluate(() => "showsReactionBarEverywhere" in window.stored), false);
    } finally {
      await page.close();
    }
  });

  test(`the bar's switch shows it on where leave is given and it was not turned off (${width}px)`, { skip }, async () => {
    const on = await openPopup(width, { tab: { url: "https://example.com/" }, readsEverySite: true });
    const off = await openPopup(width, { tab: { url: "https://example.com/" }, readsEverySite: true, stored: { showsReactionBarEverywhere: false } });
    try {
      for (const [page, checked] of [[on, true], [off, false]]) {
        await page.waitForFunction(() => !document.getElementById("reaction-bar-everywhere").disabled);
        assert.equal(await page.getByRole("checkbox", { name: "On every site" }).isChecked(), checked);
      }
    } finally {
      await on.close();
      await off.close();
    }
  });

  test(`the bar is laid out as the application says, and the choice changes it there (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, orientation: "vertical" });
    try {
      const row = page.getByRole("radio", { name: "In a row" });
      const column = page.getByRole("radio", { name: "In a column" });
      await page.waitForFunction(() => !document.getElementById("reaction-bar-orientation").disabled);
      assert.equal(await column.isChecked(), true);
      assert.equal(await row.isChecked(), false);
      await assertFitsWidth(page, width);
      for (const radio of [row, column]) {
        const box = await radio.boundingBox();
        assert.ok(box.x >= 0 && box.x + box.width <= width, "a choice is cut off");
      }

      await row.click();
      await page.waitForFunction(() => window.setting.orientation === "horizontal");
      assert.deepEqual(await page.evaluate(() => window.sentRequests.at(-1).request), {
        version: 1,
        action: "set-reaction-bar-orientation",
        orientation: "horizontal",
      });
      await page.waitForFunction(() => !document.getElementById("reaction-bar-orientation").disabled);
      assert.equal(await row.isChecked(), true);
      // The bar's switch on every site is a choice apart, and stays as it was.
      assert.equal(await page.getByRole("checkbox", { name: "On every site" }).isChecked(), false);
    } finally {
      await page.close();
    }
  });

  test(`a layout the application cannot change, or will not keep, stays as it stands (${width}px)`, { skip }, async () => {
    const earlier = await openPopup(width, { tab: { url: "https://example.com/" }, application: "before-setting" });
    try {
      await earlier.waitForFunction(() => window.sentRequests.length > 0);
      await earlier.getByRole("button", { name: "Like" }).waitFor();
      // An application from before the choice says nothing of it: it cannot be used.
      assert.equal(await earlier.getByRole("radio", { name: "In a column" }).isDisabled(), true);
    } finally {
      await earlier.close();
    }

    const refusing = await openPopup(width, {
      tab: { url: "https://example.com/" },
      setReply: { ok: false, error: "The setting could not be kept." },
    });
    try {
      const column = refusing.getByRole("radio", { name: "In a column" });
      await refusing.waitForFunction(() => !document.getElementById("reaction-bar-orientation").disabled);
      await column.click();
      await refusing.getByRole("status").filter({ hasText: "The setting could not be kept." }).waitFor();
      assert.equal(await refusing.getByRole("radio", { name: "In a row" }).isChecked(), true);
      assert.equal(await column.isChecked(), false);
    } finally {
      await refusing.close();
    }
  });

  test(`where copies come from is not noted until the switch turns it on in the application (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" } });
    try {
      const noting = page.getByRole("checkbox", { name: "Note where copies come from" });
      await page.waitForFunction(() => !document.getElementById("noting-clipboard-origin").disabled);
      assert.equal(await noting.isChecked(), false);
      await assertFitsWidth(page, width);
      const note = await page.locator("#clipboard-origin-note").boundingBox();
      assert.ok(note.x >= 0 && note.x + note.width <= width, "the note is cut off");

      await noting.click();
      await page.waitForFunction(() => window.setting.noting === true);
      assert.deepEqual(await page.evaluate(() => window.sentRequests.at(-1).request), {
        version: 1, action: "set-noting-clipboard-origin", noting: true,
      });
      await page.waitForFunction(() => window.stored.notesClipboardOrigin === true);
      assert.equal(await noting.isChecked(), true);
      // The count and the record are choices apart, and stay as they were.
      assert.equal(await page.getByRole("checkbox", { name: "Count posts seen" }).isChecked(), false);
      assert.equal(await page.getByRole("checkbox", { name: "Record reactions given on sites" }).isChecked(), true);

      await noting.click();
      await page.waitForFunction(() => window.setting.noting === false && window.stored.notesClipboardOrigin === false);
      assert.equal(await noting.isChecked(), false);
    } finally {
      await page.close();
    }
  });

  test(`the switch of where copies come from shows what the application says, and goes back when it refuses (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" }, noting: true, setReply: { ok: false, error: "The setting could not be kept." },
    });
    try {
      const noting = page.getByRole("checkbox", { name: "Note where copies come from" });
      await page.waitForFunction(() => !document.getElementById("noting-clipboard-origin").disabled);
      assert.equal(await noting.isChecked(), true);
      await noting.click();
      await page.getByText("The setting could not be kept.").waitFor();
      assert.equal(await noting.isChecked(), true);
      assert.equal(await page.evaluate(() => window.setting.noting), true);
    } finally {
      await page.close();
    }
  });

  test(`where nothing can note where copies come from, the popup offers no switch for it (${width}px)`, { skip }, async () => {
    // A host with no application beside it, as on Linux and Windows, and an application from before the note.
    for (const options of [{ noting: null }, { application: "before-setting" }]) {
      const page = await openPopup(width, { tab: { url: "https://example.com/" }, ...options });
      try {
        await page.getByRole("button", { name: "Love" }).waitFor();
        assert.equal(await page.locator("#clipboard-origin").isHidden(), true);
        assert.equal(await page.getByRole("checkbox", { name: "Note where copies come from" }).count(), 0);
        await assertFitsWidth(page, width);
      } finally {
        await page.close();
      }
    }
  });

  test(`posts seen are not counted until the switch turns the count on in the application (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" } });
    try {
      const counting = page.getByRole("checkbox", { name: "Count posts seen" });
      await page.waitForFunction(() => !document.getElementById("counting").disabled);
      assert.equal(await counting.isChecked(), false);
      await assertFitsWidth(page, width);
      const note = await page.locator("#posts-seen-note").boundingBox();
      assert.ok(note.x >= 0 && note.x + note.width <= width, "the note is cut off");

      await counting.click();
      await page.waitForFunction(() => window.setting.counting === true);
      assert.deepEqual(await page.evaluate(() => window.sentRequests.at(-1).request), { version: 1, action: "set-counting-seen", counting: true });
      await page.waitForFunction(() => window.stored.countsPostsSeen === true);
      assert.equal(await counting.isChecked(), true);
      // The record is a choice apart, and stays as it was.
      assert.equal(await page.getByRole("checkbox", { name: "Record reactions given on sites" }).isChecked(), true);

      await counting.click();
      await page.waitForFunction(() => window.setting.counting === false && window.stored.countsPostsSeen === false);
    } finally {
      await page.close();
    }
  });

  test(`a switch of the count the application cannot change stays as it was (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, application: "before-switch-over-all", recorded: [] });
    try {
      await page.getByRole("checkbox", { name: "Record reactions given on sites" }).waitFor();
      await page.waitForFunction(() => window.sentRequests.length > 0);
      // An application from before the count says nothing of it: the switch cannot be used.
      assert.equal(await page.getByRole("checkbox", { name: "Count posts seen" }).isDisabled(), true);
    } finally {
      await page.close();
    }
  });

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

  test(`everything is recorded until a switch says not, each gesture under its site (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" } });
    try {
      const overAll = page.getByRole("checkbox", { name: "Record reactions given on sites" });
      const likes = underX(page, "Likes");
      const bookmarks = underX(page, "Bookmarks");
      await likes.waitFor();
      await page.getByRole("button", { name: "Funny" }).waitFor();
      for (const box of [overAll, likes, bookmarks]) {
        assert.equal(await box.isChecked(), true);
        assert.equal(await box.isEnabled(), true);
      }
      await page.getByText("Nothing is recorded in a private window.").waitFor();
      await page.getByText("also under Browser in its settings").waitFor();
      assert.equal(await page.locator("#external-unavailable").isVisible(), false);
      await assertFitsWidth(page, width);
      for (const row of await page.locator("#external-reactions label").all()) {
        assert.ok((await row.boundingBox()).height >= 32, "a switch's row is too low to press");
      }
      // What the application says is kept for the script in X's pages.
      await page.waitForFunction(() => window.stored.externalReactions?.["x-like"] === true);
      assert.deepEqual(await page.evaluate(() => window.stored.externalReactions), storedSetting());

      // A click on the words turns one off, as on the box: in the application.
      await page.getByRole("group", { name: "On X", exact: true }).getByText("Likes", { exact: true }).click();
      await page.waitForFunction(() => window.setting.excluded.includes("x-like"));
      assert.equal(await likes.isChecked(), false);
      assert.equal(await bookmarks.isChecked(), true);
      const sent = await page.evaluate(() => window.sentRequests.at(-1).request);
      assert.deepEqual(sent, { version: 1, action: "set-external-reaction-recorded", externalReaction: "x-like", recorded: false });
      await page.waitForFunction(() => window.stored.externalReactions?.["x-like"] === false);
      assert.deepEqual(await page.evaluate(() => window.stored.externalReactions), storedSetting("x-like"));

      await likes.check();
      await page.waitForFunction(() => window.setting.excluded.length === 0 && window.stored.externalReactions?.["x-like"] === true);
      assert.equal(await likes.isChecked(), true);
      // Saving the page is as it was.
      assert.equal(await page.getByRole("button").count(), reactions.length);
    } finally {
      await page.close();
    }
  });

  test(`every site has its switches under its own name, a gesture each (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, excluded: ["reddit-upvote"] });
    try {
      await page.getByRole("button", { name: "Funny" }).waitFor();
      const groups = {};
      for (const group of await page.locator("#external-switches fieldset").all()) {
        const name = await group.locator("legend").innerText();
        groups[name] = await group.getByRole("checkbox").evaluateAll((boxes) => boxes.map((box) => [box.parentElement.innerText.trim(), box.checked]));
      }
      assert.deepEqual(groups, {
        "On X": [["Likes", true], ["Bookmarks", true]],
        "On YouTube": [["Likes", true]],
        "On Reddit": [["Upvotes", false], ["Saves", true]],
        "On GitHub": [["Stars", true]],
        "On Bluesky": [["Likes", true], ["Saves", true]],
        "On Pinterest": [["Saves", true]],
      });
      // A switch of the same name under another site is another reaction's.
      await page.getByRole("group", { name: "On Bluesky", exact: true }).getByRole("checkbox", { name: "Likes" }).uncheck();
      await page.waitForFunction(() => window.setting.excluded.includes("bluesky-like"));
      assert.deepEqual(await page.evaluate(() => window.setting.excluded), ["reddit-upvote", "bluesky-like"]);
      assert.equal(await underX(page, "Likes").isChecked(), true);
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`the one switch stops every record and leaves each own switch as it was (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, excluded: ["x-bookmark"] });
    try {
      const overAll = page.getByRole("checkbox", { name: "Record reactions given on sites" });
      const likes = underX(page, "Likes");
      const bookmarks = underX(page, "Bookmarks");
      await page.getByRole("button", { name: "Funny" }).waitFor();
      assert.equal(await bookmarks.isChecked(), false);

      await page.getByText("Record them").click();
      await page.waitForFunction(() => window.setting.recording === false);
      assert.deepEqual(await page.evaluate(() => window.sentRequests.at(-1).request), { version: 1, action: "set-recording", recorded: false });
      assert.equal(await overAll.isChecked(), false);
      assert.equal(await overAll.isEnabled(), true);
      // Each one's own switch shows how it stands, and waits for the one over all.
      assert.equal(await likes.isChecked(), true);
      assert.equal(await bookmarks.isChecked(), false);
      assert.equal(await likes.isDisabled(), true);
      assert.equal(await bookmarks.isDisabled(), true);
      // The script in X's pages is told that nothing is recorded.
      await page.waitForFunction(() => window.stored.externalReactions?.["x-like"] === false);
      assert.deepEqual(await page.evaluate(() => window.stored.externalReactions), storedOnly());
      await assertFitsWidth(page, width);

      await overAll.check();
      await page.waitForFunction(() => window.setting.recording === true && window.stored.externalReactions?.["x-like"] === true);
      assert.equal(await likes.isEnabled(), true);
      assert.deepEqual(await page.evaluate(() => window.stored.externalReactions), storedSetting("x-bookmark"));
    } finally {
      await page.close();
    }
  });

  test(`the application's setting is shown, whatever the browser last heard (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" },
      excluded: ["x-bookmark", "one-a-later-version-turned-off"],
      stored: { externalReactions: storedSetting("x-like") },
    });
    try {
      await page.getByRole("button", { name: "Funny" }).waitFor();
      assert.equal(await underX(page, "Likes").isChecked(), true);
      assert.equal(await underX(page, "Bookmarks").isChecked(), false);
      assert.equal(await underX(page, "Likes").isEnabled(), true);
      assert.deepEqual(await page.evaluate(() => window.stored.externalReactions), storedSetting("x-bookmark"));
    } finally {
      await page.close();
    }
  });

  test(`while the application is missing the switches show what was last heard and cannot be used (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" },
      hostMissing: true,
      stored: { externalReactions: storedSetting("x-bookmark") },
    });
    try {
      const likes = underX(page, "Likes");
      await likes.waitFor();
      await page.getByRole("status").filter({ hasText: "Register in the Browser pane" }).waitFor();
      await page.getByRole("status").filter({ hasText: "work once the application is connected" }).waitFor();
      assert.equal(await likes.isChecked(), true);
      assert.equal(await underX(page, "Bookmarks").isChecked(), false);
      for (const box of await applicationSwitches(page).all()) assert.equal(await box.isDisabled(), true);
      assert.deepEqual(await page.evaluate(() => window.stored.externalReactions), storedSetting("x-bookmark"));
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`an application from before the setting was its own leaves the switches unusable (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, application: "before-setting" });
    try {
      await page.getByRole("button", { name: "Funny" }).waitFor();
      await page.getByRole("status").filter({ hasText: "Update it to turn a record on or off." }).waitFor();
      for (const box of await applicationSwitches(page).all()) assert.equal(await box.isDisabled(), true);
      assert.deepEqual(await page.evaluate(() => window.stored), {});
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`an application from before the switch over all records what it had turned on, and its own switches still work (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, application: "before-switch-over-all", recorded: ["x-like"] });
    try {
      const overAll = page.getByRole("checkbox", { name: "Record reactions given on sites" });
      const likes = underX(page, "Likes");
      await page.getByRole("button", { name: "Funny" }).waitFor();
      await page.getByRole("status").filter({ hasText: "Update it to use that switch." }).waitFor();
      assert.equal(await overAll.isDisabled(), true);
      assert.equal(await likes.isChecked(), true);
      assert.equal(await likes.isEnabled(), true);
      assert.equal(await underX(page, "Bookmarks").isChecked(), false);
      await likes.uncheck();
      await page.waitForFunction(() => window.recorded.length === 0 && window.stored.externalReactions?.["x-like"] === false);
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
      const likes = underX(page, "Likes");
      const overAll = page.getByRole("checkbox", { name: "Record reactions given on sites" });
      await page.getByRole("button", { name: "Funny" }).waitFor();
      await likes.uncheck({ noWaitAfter: true, force: true }).catch(() => {});
      await page.getByRole("status").filter({ hasText: "The setting could not be kept." }).waitFor();
      assert.equal(await likes.isChecked(), true);
      assert.equal(await likes.isEnabled(), true);
      await overAll.uncheck({ noWaitAfter: true, force: true }).catch(() => {});
      await page.waitForFunction(() => window.sentRequests.at(-1).request.action === "set-recording");
      await page.waitForFunction(() => document.getElementById("recording").checked && !document.getElementById("recording").disabled);
      assert.equal(await likes.isEnabled(), true);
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
