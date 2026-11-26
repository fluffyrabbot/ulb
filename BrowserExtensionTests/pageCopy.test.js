// Word of a copy made on a page, in a real browser: told only while the application
// was last heard to note where the clipboard's contents came from, and then with the
// page and the time and nothing of what was copied. No site is reached: the browser is
// answered by a page made here, and the application is replaced with a stand-in.

import assert from "node:assert/strict";
import test, { after, before } from "node:test";

import {
  CAPTURE_BAR_DEFAULTS,
  CAPTURE_BAR_SETTING_KEY,
  CLIPBOARD_ORIGIN_SETTING_KEY,
  PAGE_COPY_SCRIPT_IDENTIFIER,
} from "../BrowserExtension/protocol.js";
import { chromiumExecutable, installMockNativeTransport, launchExtension, waitFor } from "./support.js";

const skip = !chromiumExecutable() && "no Chromium build is installed for Playwright";

const ARTICLE_ADDRESS = "https://example.com/article";
const ARTICLE_PAGE = `<!doctype html>
<title>An article</title>
<p id="words">Words worth keeping, said plainly.</p>
<input id="field" value="Typed in a field">
<script>
  window.copies = [];
  for (const type of ["copy", "cut"]) document.addEventListener(type, (event) => window.copies.push(event.defaultPrevented));
</script>`;

let browser;
let worker;

before(async () => {
  if (skip) return;
  browser = await launchExtension({ registerHost: false, hostPermissions: ["http://*/*", "https://*/*"] });
  worker = browser.worker;
  await browser.context.route(/^https:\/\/example\.com\//, (route) =>
    route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: ARTICLE_PAGE }),
  );
  // A stand-in that keeps what it is asked, and says, as the application does in
  // every reply, whether it notes where copies come from.
  await worker.evaluate((defaults) => {
    globalThis.asked = [];
    globalThis.noting = false;
    globalThis.universalLikeButtonTestHostHandler = async (request) => {
      if (request.action !== "list-reactions") globalThis.asked.push(request);
      const common = {
        state: {
          revision: "first",
          recordedExternalReactions: [],
          recordsExternalReactions: true,
          includedExternalReactions: [],
          countsPostsSeen: false,
          captureBar: defaults,
          notesClipboardOrigin: globalThis.noting,
        },
      };
      if (request.action === "note-copy" && !globalThis.noting) return { ok: false, error: "turned off", ...common };
      return { ok: true, reactions: [], ...common };
    };
  }, CAPTURE_BAR_DEFAULTS);
  await installMockNativeTransport(worker);
});

after(async () => {
  await browser?.close();
});

/** Has the browser hear, as from a reply, whether the application notes where copies come from. */
async function hear(noting) {
  await worker.evaluate(
    async ({ key, noting }) => {
      globalThis.noting = noting;
      await chrome.storage.local.set({ [key]: noting });
    },
    { key: CLIPBOARD_ORIGIN_SETTING_KEY, noting },
  );
  await waitFor(async () => (await registeredSites()) !== null === noting, `the script to be ${noting ? "registered" : "removed"}`);
}

/** The sites the script that tells of copies is registered on, or null when it is not registered. */
const registeredSites = () =>
  worker.evaluate(
    async (identifier) => (await chrome.scripting.getRegisteredContentScripts({ ids: [identifier] }))[0]?.matches ?? null,
    PAGE_COPY_SCRIPT_IDENTIFIER,
  );

const asked = () => worker.evaluate(() => globalThis.asked);
const forget = () => worker.evaluate(() => void (globalThis.asked = []));

async function openArticle() {
  const page = await browser.context.newPage();
  await page.goto(ARTICLE_ADDRESS);
  await page.waitForLoadState("load");
  return page;
}

/** Selects the words of the article and copies them, as a person does with the keyboard. */
async function copyWords(page) {
  const before = await page.evaluate(() => window.copies.length);
  await page.locator("#words").click({ clickCount: 3 });
  await page.keyboard.press("ControlOrMeta+C");
  await waitFor(async () => (await page.evaluate(() => window.copies.length)) > before, "the page to see the copy");
}

/** Long enough for word of a copy to have reached the stand-in, had any been sent. */
const settle = () => new Promise((resolve) => setTimeout(resolve, 700));

test("until the application is heard to note where copies come from, no script is registered and nothing is told", { skip }, async () => {
  assert.equal(await registeredSites(), null);
  const page = await openArticle();
  try {
    await copyWords(page);
    await settle();
    assert.deepEqual(await asked(), []);
  } finally {
    await page.close();
  }
});

test("once it is heard to, a copy tells the application the page and the time, and nothing of what was copied", { skip }, async () => {
  // Open before the script is registered: it is put into the open tab too.
  const page = await openArticle();
  try {
    await hear(true);
    assert.deepEqual(await registeredSites(), ["http://*/*", "https://*/*"]);
    await forget();
    const earliest = Date.now();
    await copyWords(page);
    await waitFor(async () => (await asked()).length > 0, "the copy to be told");
    await settle();
    const requests = await asked();
    assert.equal(requests.length, 1);
    const [{ time, ...request }] = requests;
    assert.deepEqual(request, { version: 2, action: "note-copy", pageURL: ARTICLE_ADDRESS, pageTitle: "An article" });
    assert.ok(time >= earliest - 1000 && time <= Date.now() + 1000, `the time of the copy: ${time}`);
    assert.doesNotMatch(JSON.stringify(requests), /Words|keeping|plainly/);
    // The copy itself was left to the page and the browser.
    assert.deepEqual(await page.evaluate(() => window.copies), [false]);
  } finally {
    await page.close();
  }
});

test("a page opened afterwards tells of a cut as of a copy, once each, however often it is given the script", { skip }, async () => {
  await hear(true);
  const page = await openArticle();
  try {
    await worker.evaluate(async (address) => {
      const [tab] = await chrome.tabs.query({ url: address });
      await chrome.scripting.executeScript({ target: { tabId: tab.id }, files: ["siteScriptCommon.js", "pageCopy.js"] });
    }, ARTICLE_ADDRESS);
    await forget();
    await page.locator("#field").click({ clickCount: 3 });
    await page.keyboard.press("ControlOrMeta+X");
    await waitFor(async () => (await asked()).length > 0, "the cut to be told");
    await settle();
    const requests = await asked();
    assert.equal(requests.length, 1);
    assert.equal(requests[0].action, "note-copy");
    assert.doesNotMatch(JSON.stringify(requests), /Typed/);
  } finally {
    await page.close();
  }
});

test("when it is heard not to any longer, the script is removed, and a page that still holds it tells the application nothing", { skip }, async () => {
  await hear(true);
  const page = await openArticle();
  try {
    await hear(false);
    assert.equal(await registeredSites(), null);
    await forget();
    await copyWords(page);
    await settle();
    assert.deepEqual(await asked(), []);
  } finally {
    await page.close();
  }
});

test("a refusal from the application, its setting turned off since, is heard and removes the script", { skip }, async () => {
  await hear(true);
  const page = await openArticle();
  try {
    // Turned off in the application, which the browser has not yet heard.
    await worker.evaluate(() => void (globalThis.noting = false));
    await forget();
    await copyWords(page);
    await waitFor(async () => (await registeredSites()) === null, "the script to be removed");
    assert.equal((await asked()).length, 1);
    assert.equal(
      await worker.evaluate(async (key) => (await chrome.storage.local.get(key))[key], CLIPBOARD_ORIGIN_SETTING_KEY),
      false,
    );
  } finally {
    await page.close();
  }
});

test("narrowing capture bar scope restricts pageCopy registration to the manifest's watched sites", { skip }, async () => {
  await hear(true);
  assert.deepEqual(await registeredSites(), ["http://*/*", "https://*/*"]);
  try {
    await worker.evaluate(
      ({ key, config }) => chrome.storage.local.set({ [key]: config }),
      { key: CAPTURE_BAR_SETTING_KEY, config: { ...CAPTURE_BAR_DEFAULTS, siteScope: "integrated-sites-only" } },
    );
    await waitFor(async () => {
      const sites = await registeredSites();
      return Array.isArray(sites) && !sites.includes("http://*/*");
    }, "pageCopy to narrow to watched sites");
    const narrowed = await registeredSites();
    assert.ok(narrowed.includes("https://x.com/*"));
    assert.equal(narrowed.includes("http://*/*"), false);
  } finally {
    await worker.evaluate(
      ({ key, config }) => chrome.storage.local.set({ [key]: config }),
      { key: CAPTURE_BAR_SETTING_KEY, config: CAPTURE_BAR_DEFAULTS },
    );
    await waitFor(async () => (await registeredSites())?.includes("http://*/*"), "pageCopy to restore all-sites");
  }
});
