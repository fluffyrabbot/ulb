// The toolbar popup as a page, with the browser's extension interface replaced by a
// stand-in. Each journey runs at the popup's usual width and at 320 pixels.

import assert from "node:assert/strict";
import test, { after, before } from "node:test";
import { chromium } from "playwright";

import {
  CAPTURE_BAR_AVAILABILITY_PRESETS,
  CAPTURE_BAR_DEFAULTS,
  EXTERNAL_REACTIONS,
} from "../BrowserExtension/protocol.js";
import { REQUEST_DEFINITION } from "../BrowserExtension/requestDefinition.js";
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

const everyExternalReaction = EXTERNAL_REACTIONS.map((each) => each.identifier).sort();

const storedSetting = (...notRecorded) =>
  Object.fromEntries(EXTERNAL_REACTIONS.map((each) => [each.identifier, !notRecorded.includes(each.identifier)]));

const storedOnly = (...recorded) => storedSetting(...everyExternalReaction.filter((identifier) => !recorded.includes(identifier)));

const applicationSwitches = (page) => page.locator("#external-reactions, #posts-seen").getByRole("checkbox");
const reactionButtons = (page) => page.locator("#reactions").getByRole("button");
const underX = (page, name) => page.getByRole("group", { name: "On X", exact: true }).getByRole("checkbox", { name });
const openTab = async (page, name) => {
  await page.getByRole("tab", { name }).click();
};

async function openPopup(
  width,
  {
    tab,
    hostMissing = false,
    saveReply = { ok: true, saved: "link" },
    stored = {},
    recording = true,
    excluded = [],
    setReply = null,
    counting = false,
    captureBar = {},
    noting = false,
    readsEverySite = false,
    grantsEverySite = true,
    sitesNotFound = null,
    sitePreservationTiers = null,
  },
) {
  const initialCaptureBar = {
    ...CAPTURE_BAR_DEFAULTS,
    ...captureBar,
    enabledTargets: captureBar.enabledTargets ?? CAPTURE_BAR_AVAILABILITY_PRESETS[captureBar.availability ?? CAPTURE_BAR_DEFAULTS.availability] ?? [...CAPTURE_BAR_DEFAULTS.enabledTargets],
    hostRules: { ...(captureBar.hostRules ?? {}) },
  };
  const page = await browser.newPage({ viewport: { width, height: 640 } });
  await page.addInitScript(
    ({
      reactions,
      tab,
      hostMissing,
      saveReply,
      stored,
      recording,
      excluded,
      setReply,
      counting,
      initialCaptureBar,
      presets,
      noting,
      everyAction,
      everyExternalReaction,
      readsEverySite,
      grantsEverySite,
      sitesNotFound,
      sitePreservationTiers,
    }) => {
      window.sentRequests = [];
      window.readsEverySite = readsEverySite;
      window.permissionRequests = [];
      window.permissionRemovals = [];
      window.workerMessages = [];
      window.stored = stored;
      window.setting = { recording, excluded, counting, captureBar: initialCaptureBar, noting };
      const included = () => everyExternalReaction.filter((identifier) => !window.setting.excluded.includes(identifier));
      const withSetting = (reply) => ({
        ...reply,
        state: {
          revision: "first",
          recordedExternalReactions: window.setting.recording ? included() : [],
          recordsExternalReactions: window.setting.recording,
          includedExternalReactions: included(),
          countsPostsSeen: window.setting.counting,
          captureBar: window.setting.captureBar,
          // A host that cannot note where copies come from names neither action.
          notesClipboardOrigin: window.setting.noting === true,
          actions: window.setting.noting === null
            ? everyAction.filter((action) => action !== "note-copy" && action !== "set-noting-clipboard-origin")
            : everyAction,
        },
      });
      const everySite = (origins) => origins.length === 2 && origins.includes("http://*/*") && origins.includes("https://*/*");
      const mirrorState = (reply) => {
        if (!reply?.state) return;
        if (Array.isArray(reply.state.recordedExternalReactions)) {
          window.stored.externalReactions = Object.fromEntries(
            everyExternalReaction.map((identifier) => [identifier, reply.state.recordedExternalReactions.includes(identifier)]),
          );
        }
        if (typeof reply.state.countsPostsSeen === "boolean") window.stored.countsPostsSeen = reply.state.countsPostsSeen;
        if (reply.state.captureBar) window.stored.captureBar = reply.state.captureBar;
        if (typeof reply.state.notesClipboardOrigin === "boolean") window.stored.notesClipboardOrigin = reply.state.notesClipboardOrigin;
      };
      const handleNativeRequest = async (host, request) => {
        window.sentRequests.push({ host, request });
        if (hostMissing) throw new Error("Specified native messaging host not found.");
        let reply = request.action === "list-reactions" ? { ok: true, reactions } : saveReply;
        if (request.action === "set-external-reaction-recorded") {
          reply = setReply ?? { ok: true };
          if (reply.ok) {
            window.setting.excluded = window.setting.excluded.filter((identifier) => identifier !== request.externalReaction);
            if (!request.recorded) window.setting.excluded.push(request.externalReaction);
          }
        }
        if (request.action === "set-counting-seen") {
          reply = setReply ?? { ok: true };
          if (reply.ok) window.setting.counting = request.counting;
        }
        if (request.action === "set-capture-bar-configuration") {
          reply = setReply ?? { ok: true };
          if (reply.ok && request.captureBar) {
            const patch = request.captureBar;
            const next = { ...window.setting.captureBar, hostRules: { ...window.setting.captureBar.hostRules } };
            if (patch.siteScope) next.siteScope = patch.siteScope;
            if (patch.availability) {
              next.availability = patch.availability;
              if (presets[patch.availability]) next.enabledTargets = [...presets[patch.availability]];
            }
            if (Array.isArray(patch.enabledTargets)) next.enabledTargets = patch.enabledTargets;
            if (patch.orientation) next.orientation = patch.orientation;
            if (patch.modifierBehavior) next.modifierBehavior = patch.modifierBehavior;
            if (patch.hostRule) {
              if (patch.hostRule.policy === null) delete next.hostRules[patch.hostRule.host];
              else next.hostRules[patch.hostRule.host] = patch.hostRule.policy;
            }
            window.setting.captureBar = next;
          }
        }
        if (request.action === "set-noting-clipboard-origin") {
          reply = setReply ?? { ok: true };
          if (reply.ok) window.setting.noting = request.noting;
        }
        if (request.action === "set-recording") {
          reply = setReply ?? { ok: true };
          if (reply.ok) window.setting.recording = request.recorded;
        }
        const answered = withSetting(reply);
        // As the application's, only a reply with the reactions says which sites are not found.
        if (request.action === "list-reactions" && sitesNotFound) answered.state.sitesNotFound = sitesNotFound;
        if (request.action === "list-reactions" && sitePreservationTiers) answered.state.sitePreservationTiers = sitePreservationTiers;
        return answered;
      };
      window.chrome = {
        tabs: { query: async () => [tab] },
        permissions: {
          contains: async ({ origins }) => everySite(origins) && window.readsEverySite,
          request: async ({ origins }) => {
            window.permissionRequests.push(origins);
            if (everySite(origins) && grantsEverySite) window.readsEverySite = true;
            return window.readsEverySite;
          },
          remove: async ({ origins }) => {
            window.permissionRemovals.push(origins);
            if (everySite(origins)) window.readsEverySite = false;
            return true;
          },
        },
        storage: {
          local: {
            get: async (keys) => {
              if (Array.isArray(keys)) {
                const out = {};
                for (const key of keys) {
                  if (key in window.stored) out[key] = window.stored[key];
                }
                return out;
              }
              return keys in window.stored ? { [keys]: window.stored[keys] } : {};
            },
            set: async (values) => void Object.assign(window.stored, values),
          },
        },
        runtime: {
          sendMessage: async (message) => {
            window.workerMessages.push(message);
            if (message?.type === "host-settings") {
              try {
                const reply = await handleNativeRequest("com.memorysynchub.universal_like_button", message.request);
                mirrorState(reply);
                return reply;
              } catch (error) {
                return {
                  ok: false,
                  notConnected: true,
                  error: "Could not reach Universal Like Button. Register in the Browser pane of its settings.",
                  detail: error.message,
                };
              }
            }
            return undefined;
          },
          sendNativeMessage: handleNativeRequest,
        },
      };
      window.close = () => {
        window.closeWasRequested = true;
      };
    },
    {
      reactions,
      tab,
      hostMissing,
      saveReply,
      stored,
      recording,
      excluded,
      setReply,
      counting,
      initialCaptureBar,
      presets: CAPTURE_BAR_AVAILABILITY_PRESETS,
      noting,
      everyAction: Object.keys(REQUEST_DEFINITION.actions),
      everyExternalReaction,
      readsEverySite,
      grantsEverySite,
      sitesNotFound,
      sitePreservationTiers,
    },
  );
  await page.goto(`${server.origin}/popup.html`);
  return page;
}

async function assertFitsWidth(page, width) {
  const scrollWidth = await page.evaluate(() => document.documentElement.scrollWidth);
  assert.ok(scrollWidth <= width, `content is ${scrollWidth}px wide in a ${width}px window`);
  for (const button of await reactionButtons(page).all()) {
    const box = await button.boundingBox();
    assert.ok(box.x >= 0 && box.x + box.width <= width, "a reaction button is cut off");
    assert.ok(box.width >= 40 && box.height >= 40, "a reaction button is smaller than 40px");
  }
  const grantButton = page.locator("#grant-all-sites");
  if (await grantButton.isVisible()) {
    const box = await grantButton.boundingBox();
    assert.ok(box.x >= 0 && box.x + box.width <= width, "grant button is cut off");
    assert.ok(box.height >= 40, "grant button is smaller than 40px");
  }
}

for (const width of widths) {
  test(`switching capture bar scope to All sites asks permission and switching away revokes it (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" },
      captureBar: { siteScope: "integrated-sites-only" },
      readsEverySite: false,
    });
    try {
      const scope = page.locator("#capture-bar-scope");
      await page.waitForFunction(() => !document.getElementById("capture-bar-scope").disabled);
      assert.equal(await scope.inputValue(), "integrated-sites-only");
      assert.equal(await page.locator("#capture-bar-permission-warning").isVisible(), false);
      assert.equal(await page.locator("#grant-all-sites").isVisible(), false);
      const note = await page.locator("#capture-bar-note").boundingBox();
      assert.ok(note.x >= 0 && note.x + note.width <= width, "the note is cut off");
      await assertFitsWidth(page, width);

      await scope.selectOption("all-sites");
      await page.waitForFunction(() => window.setting.captureBar.siteScope === "all-sites");
      assert.deepEqual(await page.evaluate(() => window.permissionRequests), [["http://*/*", "https://*/*"]]);
      assert.equal(await page.evaluate(() => window.readsEverySite), true);
      assert.equal(await scope.inputValue(), "all-sites");

      await scope.selectOption("integrated-sites-only");
      await page.waitForFunction(() => window.setting.captureBar.siteScope === "integrated-sites-only" && window.readsEverySite === false);
      assert.deepEqual(await page.evaluate(() => window.permissionRemovals), [["http://*/*", "https://*/*"]]);
    } finally {
      await page.close();
    }
  });

  test(`a refused all-sites permission leaves scope unchanged and explains the fallback (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" },
      captureBar: { siteScope: "integrated-sites-only" },
      grantsEverySite: false,
    });
    try {
      const scope = page.locator("#capture-bar-scope");
      await page.waitForFunction(() => !document.getElementById("capture-bar-scope").disabled);
      await scope.selectOption("all-sites");
      await page.getByRole("status").filter({ hasText: "the reactions stay in the right-click menu" }).waitFor();
      assert.equal(await scope.inputValue(), "integrated-sites-only");
      assert.equal(await page.evaluate(() => window.setting.captureBar.siteScope), "integrated-sites-only");
    } finally {
      await page.close();
    }
  });

  test(`all-sites scope without browser permission offers an inline grant button (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" },
      captureBar: { siteScope: "all-sites" },
      readsEverySite: false,
    });
    try {
      const warning = page.locator("#capture-bar-permission-warning");
      const grant = page.locator("#grant-all-sites");
      await warning.waitFor({ state: "visible" });
      await grant.waitFor({ state: "visible" });
      const warningBox = await warning.boundingBox();
      assert.ok(warningBox.x >= 0 && warningBox.x + warningBox.width <= width, "permission warning is cut off");
      await assertFitsWidth(page, width);
      await grant.click();
      await grant.waitFor({ state: "hidden" });
      await warning.waitFor({ state: "hidden" });
      assert.deepEqual(await page.evaluate(() => window.permissionRequests), [["http://*/*", "https://*/*"]]);
    } finally {
      await page.close();
    }
  });

  test(`availability, orientation, and per-site mute sync through set-capture-bar-configuration (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/article" },
      captureBar: { orientation: "vertical", availability: "everywhere" },
      readsEverySite: true,
    });
    try {
      const row = page.getByRole("radio", { name: "In a row" });
      const column = page.getByRole("radio", { name: "In a column" });
      const availability = page.locator("#capture-bar-availability");
      const hideHost = page.locator("#capture-bar-hide-host");

      await page.waitForFunction(() => !document.getElementById("capture-bar-orientation").disabled);
      assert.equal(await column.isChecked(), true);
      assert.equal(await row.isChecked(), false);
      assert.equal(await availability.inputValue(), "everywhere");
      assert.equal(await page.locator("#capture-bar-host-label").innerText(), "Hide on example.com");
      assert.equal(await hideHost.isChecked(), false);
      await assertFitsWidth(page, width);

      await row.click();
      await page.waitForFunction(() => window.setting.captureBar.orientation === "horizontal");
      assert.deepEqual(await page.evaluate(() => window.sentRequests.at(-1).request), {
        version: 2,
        action: "set-capture-bar-configuration",
        captureBar: { orientation: "horizontal" },
      });

      await availability.selectOption("content-only");
      await page.waitForFunction(() => window.setting.captureBar.availability === "content-only");
      assert.deepEqual(await page.evaluate(() => window.sentRequests.at(-1).request), {
        version: 2,
        action: "set-capture-bar-configuration",
        captureBar: { availability: "content-only" },
      });

      await hideHost.check();
      await page.waitForFunction(() => window.setting.captureBar.hostRules["example.com"] === "excluded");
      assert.deepEqual(await page.evaluate(() => window.sentRequests.at(-1).request), {
        version: 2,
        action: "set-capture-bar-configuration",
        captureBar: { hostRule: { host: "example.com", policy: "excluded" } },
      });

      await hideHost.uncheck();
      await page.waitForFunction(() => !("example.com" in window.setting.captureBar.hostRules));
      assert.deepEqual(await page.evaluate(() => window.sentRequests.at(-1).request), {
        version: 2,
        action: "set-capture-bar-configuration",
        captureBar: { hostRule: { host: "example.com", policy: null } },
      });
    } finally {
      await page.close();
    }
  });

  test(`unchecking Hide on a default-excluded host explicitly allows it (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://figma.com/file/123" },
      readsEverySite: true,
    });
    try {
      const hideHost = page.locator("#capture-bar-hide-host");
      await page.waitForFunction(() => !document.getElementById("capture-bar-hide-host").disabled);
      assert.equal(await page.locator("#capture-bar-host-label").innerText(), "Hide on figma.com");
      assert.equal(await hideHost.isChecked(), true);

      await hideHost.uncheck();
      await page.waitForFunction(() => window.setting.captureBar.hostRules["figma.com"] === "included");
      assert.deepEqual(await page.evaluate(() => window.sentRequests.at(-1).request), {
        version: 2,
        action: "set-capture-bar-configuration",
        captureBar: { hostRule: { host: "figma.com", policy: "included" } },
      });
    } finally {
      await page.close();
    }
  });

  test(`a capture bar setting the application cannot change or refuses stays as it stands (${width}px)`, { skip }, async () => {
    const missing = await openPopup(width, { tab: { url: "https://example.com/" }, hostMissing: true });
    try {
      await missing.waitForFunction(() => window.sentRequests.length > 0);
      await missing.getByRole("status").filter({ hasText: "Register in the Browser pane" }).waitFor();
      assert.equal(await missing.locator("#capture-bar-scope").isDisabled(), true);
      assert.equal(await missing.getByRole("radio", { name: "In a column" }).isDisabled(), true);
      assert.equal(await missing.locator("#capture-bar-permission-warning").isVisible(), false);
      assert.equal(await missing.locator("#grant-all-sites").isVisible(), false);
    } finally {
      await missing.close();
    }

    const refusing = await openPopup(width, {
      tab: { url: "https://example.com/" },
      readsEverySite: true,
      setReply: { ok: false, error: "The setting could not be kept." },
    });
    try {
      const column = refusing.getByRole("radio", { name: "In a column" });
      await refusing.waitForFunction(() => !document.getElementById("capture-bar-orientation").disabled);
      await column.click();
      await refusing.getByRole("status").filter({ hasText: "The setting could not be kept." }).waitFor();
      assert.equal(await refusing.getByRole("radio", { name: "In a row" }).isChecked(), true);
      assert.equal(await column.isChecked(), false);
    } finally {
      await refusing.close();
    }
  });

  test(`where copies come from is not noted until the switch turns it on in the application (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, readsEverySite: true });
    try {
      await openTab(page, "More");
      const noting = page.getByRole("checkbox", { name: "Note where copies come from" });
      await page.waitForFunction(() => !document.getElementById("noting-clipboard-origin").disabled);
      assert.equal(await noting.isChecked(), false);
      await assertFitsWidth(page, width);
      const note = await page.locator("#clipboard-origin-note").boundingBox();
      assert.ok(note.x >= 0 && note.x + note.width <= width, "the note is cut off");

      await noting.click();
      await page.waitForFunction(() => window.setting.noting === true);
      assert.deepEqual(await page.evaluate(() => window.sentRequests.at(-1).request), {
        version: 2, action: "set-noting-clipboard-origin", noting: true,
      });
      await page.waitForFunction(() => window.stored.notesClipboardOrigin === true);
      assert.equal(await noting.isChecked(), true);
      assert.equal(await page.getByRole("checkbox", { name: "Count posts seen" }).isChecked(), false);
      await openTab(page, "Sites");
      assert.equal(await page.getByRole("checkbox", { name: "Record reactions given on sites" }).isChecked(), true);

      await openTab(page, "More");
      await noting.click();
      await page.waitForFunction(() => window.setting.noting === false && window.stored.notesClipboardOrigin === false);
      assert.equal(await noting.isChecked(), false);
    } finally {
      await page.close();
    }
  });

  test(`the switch of where copies come from shows what the application says, and goes back when it refuses (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" }, readsEverySite: true, noting: true, setReply: { ok: false, error: "The setting could not be kept." },
    });
    try {
      await openTab(page, "More");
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
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, readsEverySite: true, noting: null });
    try {
      await reactionButtons(page).filter({ hasText: "❤️" }).waitFor();
      await openTab(page, "More");
      assert.equal(await page.locator("#clipboard-origin").isHidden(), true);
      assert.equal(await page.getByRole("checkbox", { name: "Note where copies come from" }).count(), 0);
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`posts seen are not counted until the switch turns the count on in the application (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, readsEverySite: true });
    try {
      await openTab(page, "More");
      const counting = page.getByRole("checkbox", { name: "Count posts seen" });
      await page.waitForFunction(() => !document.getElementById("counting").disabled);
      assert.equal(await counting.isChecked(), false);
      await assertFitsWidth(page, width);
      const note = await page.locator("#posts-seen-note").boundingBox();
      assert.ok(note.x >= 0 && note.x + note.width <= width, "the note is cut off");

      await counting.click();
      await page.waitForFunction(() => window.setting.counting === true);
      assert.deepEqual(await page.evaluate(() => window.sentRequests.at(-1).request), { version: 2, action: "set-counting-seen", counting: true });
      await page.waitForFunction(() => window.stored.countsPostsSeen === true);
      assert.equal(await counting.isChecked(), true);
      await openTab(page, "Sites");
      assert.equal(await page.getByRole("checkbox", { name: "Record reactions given on sites" }).isChecked(), true);

      await openTab(page, "More");
      await counting.click();
      await page.waitForFunction(() => window.setting.counting === false && window.stored.countsPostsSeen === false);
    } finally {
      await page.close();
    }
  });

  test(`reacting to the page saves it and closes the popup (${width}px)`, { skip }, async () => {
    const tab = { id: 3, url: "https://example.com/article", title: "An article" };
    const page = await openPopup(width, { tab, readsEverySite: true });
    try {
      await page.getByRole("button", { name: "Funny" }).waitFor();
      assert.deepEqual(
        await reactionButtons(page).evaluateAll((buttons) => buttons.map((button) => button.getAttribute("aria-label"))),
        reactions.map((reaction) => reaction.title),
      );
      await assertFitsWidth(page, width);

      await page.getByRole("button", { name: "Love" }).click();
      await page.getByRole("status").filter({ hasText: "Saved under Love." }).waitFor();
      await page.waitForFunction(() => window.closeWasRequested === true);

      const sent = await page.evaluate(() => window.sentRequests);
      assert.deepEqual(sent.map((entry) => entry.host), Array(2).fill("com.memorysynchub.universal_like_button"));
      assert.deepEqual(sent[1].request, {
        version: 2, action: "save", reaction: "heart", kind: "page",
        pageURL: "https://example.com/article", pageTitle: "An article",
      });
      assert.deepEqual(await page.evaluate(() => window.workerMessages), [{ type: "host-settings", request: { version: 2, action: "list-reactions" } }]);
    } finally {
      await page.close();
    }
  });

  test(`a missing application is explained instead of showing reactions (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, hostMissing: true });
    try {
      await page.getByRole("status").filter({ hasText: "Register in the Browser pane" }).waitFor();
      await page.getByRole("status").filter({ hasText: "Specified native messaging host not found." }).waitFor();
      assert.equal(await reactionButtons(page).count(), 0);
      assert.deepEqual(await page.evaluate(() => window.workerMessages), [{ type: "host-settings", request: { version: 2, action: "list-reactions" } }]);
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`everything is recorded until a switch says not, each gesture under its site (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, readsEverySite: true });
    try {
      await openTab(page, "Sites");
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
      await page.getByText("also under Site Recording in its settings").waitFor();
      assert.equal(await page.locator("#external-unavailable").isVisible(), false);
      await assertFitsWidth(page, width);
      for (const row of await page.locator("#external-reactions label").all()) {
        assert.ok((await row.boundingBox()).height >= 32, "a switch's row is too low to press");
      }
      await page.waitForFunction(() => window.stored.externalReactions?.["x-like"] === true);
      assert.deepEqual(await page.evaluate(() => window.stored.externalReactions), storedSetting());

      await page.getByRole("group", { name: "On X", exact: true }).getByText("Likes", { exact: true }).click();
      await page.waitForFunction(() => window.setting.excluded.includes("x-like"));
      assert.equal(await likes.isChecked(), false);
      assert.equal(await bookmarks.isChecked(), true);
      const sent = await page.evaluate(() => window.sentRequests.at(-1).request);
      assert.deepEqual(sent, { version: 2, action: "set-external-reaction-recorded", externalReaction: "x-like", recorded: false });
      await page.waitForFunction(() => window.stored.externalReactions?.["x-like"] === false);
      assert.deepEqual(await page.evaluate(() => window.stored.externalReactions), storedSetting("x-like"));

      await likes.check();
      await page.waitForFunction(() => window.setting.excluded.length === 0 && window.stored.externalReactions?.["x-like"] === true);
      assert.equal(await likes.isChecked(), true);
      assert.equal(await reactionButtons(page).count(), reactions.length);
    } finally {
      await page.close();
    }
  });

  test(`every site has its switches under its own name, a gesture each (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, readsEverySite: true, excluded: ["reddit-upvote"] });
    try {
      await page.getByRole("button", { name: "Funny" }).waitFor();
      await openTab(page, "Sites");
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
        "On Discord": [["Saves", true]],
      });
      await page.getByRole("group", { name: "On Bluesky", exact: true }).getByRole("checkbox", { name: "Likes" }).uncheck();
      await page.waitForFunction(() => window.setting.excluded.includes("bluesky-like"));
      assert.deepEqual(await page.evaluate(() => window.setting.excluded), ["reddit-upvote", "bluesky-like"]);
      assert.equal(await underX(page, "Likes").isChecked(), true);
      await assertFitsWidth(page, width);
      const layout = await page.locator("#external-switches fieldset").evaluateAll((fieldsets) =>
        fieldsets.map((fieldset) => {
          const legend = fieldset.querySelector("legend").getBoundingClientRect();
          const labels = [...fieldset.querySelectorAll("label")].map((label) => {
            const box = label.getBoundingClientRect();
            return { x: box.x, y: box.y, width: box.width, height: box.height };
          });
          return { legend: { x: legend.x, y: legend.y, width: legend.width, height: legend.height }, labels };
        }),
      );
      assert.equal(layout.length, 7);
      const legendX = layout[0].legend.x;
      const firstX = layout[0].labels[0].x;
      const secondRows = layout.filter((row) => row.labels.length > 1);
      assert.equal(secondRows.length, 3);
      const secondX = secondRows[0].labels[1].x;
      for (const row of layout) {
        assert.ok(Math.abs(row.legend.x - legendX) <= 1, "all site legends share one column");
        assert.ok(Math.abs(row.labels[0].x - firstX) <= 1, "all first gestures share one column");
        assert.ok(row.labels[0].x >= row.legend.x + row.legend.width, "first gesture sits right of legend");
        for (const labelBox of row.labels) {
          assert.ok(Math.abs(labelBox.y - row.legend.y) <= 2, "gesture sits on the same row as legend");
          assert.ok(labelBox.height >= 32 && labelBox.height <= 40, "gesture label stays single-line height");
          assert.ok(labelBox.x + labelBox.width <= width, "gesture label fits within popup width");
        }
        if (row.labels.length > 1) {
          assert.ok(Math.abs(row.labels[1].x - secondX) <= 1, "all second gestures share one column");
          assert.ok(row.labels[1].x > row.labels[0].x, "second gesture sits right of first gesture");
        }
      }
    } finally {
      await page.close();
    }
  });

  test(`a site whose checks keep finding less than a working control says so under its switches (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" },
      readsEverySite: true,
      sitesNotFound: [
        { site: "pinterest", since: "2026-12-08", postsFound: true },
        { site: "github", since: "2026-12-01", postsFound: false },
      ],
    });
    const noteOf = (site) => page.getByRole("group", { name: `On ${site}`, exact: true }).locator(".site-not-found");
    const changed = "The site may have changed, so reactions given there may not be recorded.";
    try {
      await page.getByRole("button", { name: "Funny" }).waitFor();
      assert.equal(await page.locator("#sites-warning-dot").isVisible(), true);
      await openTab(page, "Sites");
      await noteOf("Pinterest").waitFor();
      assert.equal(await noteOf("Pinterest").innerText(), `Buttons not found since Dec 8. ${changed}`);
      assert.equal(await noteOf("GitHub").innerText(), `Posts not found since Dec 1. ${changed}`);
      for (const site of ["X", "YouTube", "Reddit", "Bluesky", "Discord"]) assert.equal(await noteOf(site).isVisible(), false, site);
      await assertFitsWidth(page, width);

      // A reply that does not say leaves the notes as they were.
      await page.getByRole("group", { name: "On Pinterest", exact: true }).getByRole("checkbox", { name: "Saves" }).uncheck();
      await page.waitForFunction(() => window.setting.excluded.includes("pinterest-save"));
      assert.equal(await noteOf("Pinterest").isVisible(), true);
    } finally {
      await page.close();
    }
  });

  test(`each site shows its preservation durability tier without host paths when reported (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" },
      readsEverySite: true,
      sitePreservationTiers: {
        x: "local-media-and-text",
        youtube: "link-only",
        reddit: "local-images-and-text",
        github: "link-only",
        bluesky: "local-images-and-text",
        pinterest: "local-image",
        discord: "local-media-and-text",
      },
    });
    const tierOf = (site) => page.getByRole("group", { name: `On ${site}`, exact: true }).locator(".site-tier");
    try {
      await page.getByRole("button", { name: "Funny" }).waitFor();
      await openTab(page, "Sites");
      await tierOf("X").waitFor();
      assert.equal(await tierOf("X").innerText(), "Saves: Local Media + Text");
      assert.equal(await tierOf("YouTube").innerText(), "Saves: Link Only");
      assert.equal(await tierOf("Pinterest").innerText(), "Saves: Local Image");
      assert.equal(await tierOf("Bluesky").innerText(), "Saves: Local Images + Text");
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`the one switch stops every record and leaves each own switch as it was (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/" }, readsEverySite: true, excluded: ["x-bookmark"] });
    try {
      await openTab(page, "Sites");
      const overAll = page.getByRole("checkbox", { name: "Record reactions given on sites" });
      const likes = underX(page, "Likes");
      const bookmarks = underX(page, "Bookmarks");
      await page.getByRole("button", { name: "Funny" }).waitFor();
      assert.equal(await bookmarks.isChecked(), false);

      await page.getByText("Record them").click();
      await page.waitForFunction(() => window.setting.recording === false);
      assert.deepEqual(await page.evaluate(() => window.sentRequests.at(-1).request), { version: 2, action: "set-recording", recorded: false });
      assert.equal(await overAll.isChecked(), false);
      assert.equal(await overAll.isEnabled(), true);
      assert.equal(await likes.isChecked(), true);
      assert.equal(await bookmarks.isChecked(), false);
      assert.equal(await likes.isDisabled(), true);
      assert.equal(await bookmarks.isDisabled(), true);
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
      readsEverySite: true,
      excluded: ["x-bookmark", "one-a-later-version-turned-off"],
      stored: { externalReactions: storedSetting("x-like") },
    });
    try {
      await page.getByRole("button", { name: "Funny" }).waitFor();
      await openTab(page, "Sites");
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
      await openTab(page, "Sites");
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

  test(`a setting the application could not keep is said, and the switch shows how it stands (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" },
      readsEverySite: true,
      setReply: { ok: false, error: "The setting could not be kept." },
    });
    try {
      await openTab(page, "Sites");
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
    const page = await openPopup(width, { tab: { url: "chrome://extensions/" }, readsEverySite: true });
    try {
      await page.getByRole("status").filter({ hasText: "Only pages with an http or https address" }).waitFor();
      assert.equal(await page.locator("#reactions button:disabled").count(), reactions.length);
      assert.equal(await page.locator("#capture-bar-host-row").isVisible(), false);
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`a private window explains why pages cannot be saved (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, { tab: { url: "https://example.com/", incognito: true }, readsEverySite: true });
    try {
      await page.getByRole("status").filter({ hasText: "Universal Like Button does not run in private windows." }).waitFor();
      assert.equal(await page.locator("#reactions button:disabled").count(), reactions.length);
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`a refused save shows the reason and lets the person try again (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/" },
      readsEverySite: true,
      saveReply: { ok: false, error: "The item could not be stored." },
    });
    try {
      await page.getByRole("button", { name: "Like" }).click();
      await page.getByRole("status").filter({ hasText: "The item could not be stored." }).waitFor();
      assert.equal(await page.locator("#reactions button:disabled").count(), 0);
      assert.equal(await page.evaluate(() => window.closeWasRequested ?? false), false);
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`diagnostics copies zero-PII page diagnostic JSON (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { id: 42, url: "https://x.com/someone/status/1" },
      readsEverySite: true,
    });
    try {
      await page.evaluate(() => {
        window.copiedDiagnostic = null;
        Object.defineProperty(navigator, "clipboard", {
          configurable: true,
          value: {
            writeText: async (text) => {
              window.copiedDiagnostic = text;
            },
          },
        });
        window.chrome.runtime.getManifest = () => ({ version: "0.1.48" });
        window.chrome.scripting = {
          executeScript: async () => [
            {
              result: {
                loadedHelpers: { common: true, watcher: true, xDom: true, captureDetectors: true, captureBar: true },
                counts: {
                  articles: 3,
                  shredditPosts: 0,
                  oldRedditThings: 0,
                  bskyFeedItems: 0,
                  youtubeLikeButtons: 0,
                  githubStarButtons: 0,
                  pinterestPins: 0,
                },
              },
            },
          ],
        };
      });
      await openTab(page, "More");
      await page.locator("#diagnostics summary").click();
      await page.getByRole("button", { name: "Copy page diagnostic" }).click();
      await page.locator("#diagnostic-status").filter({ hasText: "Copied page diagnostic to clipboard." }).waitFor();
      const parsed = JSON.parse(await page.evaluate(() => window.copiedDiagnostic));
      assert.deepEqual(parsed, {
        extensionVersion: "0.1.48",
        host: "x.com",
        loadedHelpers: { common: true, watcher: true, xDom: true, captureDetectors: true, captureBar: true },
        counts: {
          articles: 3,
          shredditPosts: 0,
          oldRedditThings: 0,
          bskyFeedItems: 0,
          youtubeLikeButtons: 0,
          githubStarButtons: 0,
          pinterestPins: 0,
        },
      });
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });

  test(`settings tabs keep every popup panel vertically compact and keyboard-navigable (${width}px)`, { skip }, async () => {
    const page = await openPopup(width, {
      tab: { url: "https://example.com/article" },
      readsEverySite: true,
    });
    try {
      await page.getByRole("button", { name: "Funny" }).waitFor();
      const captureTab = page.getByRole("tab", { name: "Capture Bar" });
      const sitesTab = page.getByRole("tab", { name: "Sites" });
      const moreTab = page.getByRole("tab", { name: "More" });

      assert.equal(await captureTab.getAttribute("aria-selected"), "true");
      assert.equal(await page.locator("#panel-capture").isVisible(), true);
      assert.equal(await page.locator("#panel-sites").isVisible(), false);
      assert.equal(await page.locator("#panel-more").isVisible(), false);
      const captureHeight = await page.evaluate(() => document.body.getBoundingClientRect().height);
      assert.ok(captureHeight <= 560, `Capture Bar tab is too tall (${captureHeight}px)`);

      await captureTab.focus();
      await page.keyboard.press("ArrowRight");
      assert.equal(await sitesTab.getAttribute("aria-selected"), "true");
      assert.equal(await page.locator("#panel-sites").isVisible(), true);
      assert.equal(await page.locator("#panel-capture").isVisible(), false);
      const sitesHeight = await page.evaluate(() => document.body.getBoundingClientRect().height);
      assert.ok(sitesHeight <= 580, `Sites tab is too tall (${sitesHeight}px)`);

      await page.keyboard.press("ArrowRight");
      assert.equal(await moreTab.getAttribute("aria-selected"), "true");
      assert.equal(await page.locator("#panel-more").isVisible(), true);
      assert.equal(await page.locator("#panel-sites").isVisible(), false);
      const moreHeight = await page.evaluate(() => document.body.getBoundingClientRect().height);
      assert.ok(moreHeight <= 560, `More tab is too tall (${moreHeight}px)`);
      await assertFitsWidth(page, width);
    } finally {
      await page.close();
    }
  });
}
