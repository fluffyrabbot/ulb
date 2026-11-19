// The extension is loaded before the application is registered with the browser.
// It must find the application afterwards without being reloaded.

import assert from "node:assert/strict";
import test, { after, before } from "node:test";

import { chromiumExecutable, hostIsBuilt, launchExtension, notBuiltReason, waitFor } from "./support.js";

const skip = (!hostIsBuilt && notBuiltReason) || (!chromiumExecutable() && "no Chromium build is installed for Playwright");

let browser;

before(async () => {
  if (skip) return;
  browser = await launchExtension({ registerHost: false });
});

after(async () => {
  await browser?.close();
});

const retryAlarm = () => browser.worker.evaluate(() => chrome.alarms.get("retry-connection"));

async function waitUntilDisconnected() {
  await waitFor(async () => (await browser.menuState()).retry, "the not-connected menu item");
  assert.deepEqual(await browser.menuState(), { retry: true, reactions: false, any: false });
}

async function waitUntilConnected() {
  await waitFor(async () => (await browser.menuState()).reactions, "the reaction menu items");
  assert.deepEqual(await browser.menuState(), { retry: false, reactions: true, any: true });
  assert.equal(await retryAlarm(), undefined, "the retry alarm keeps running after connecting");
}

/** Puts the extension back in the state of having looked for the application and not found it. */
async function disconnect() {
  await browser.unregister();
  await browser.worker.evaluate(() => chrome.runtime.onStartup.dispatch());
  await waitUntilDisconnected();
}

test("without the application the menu says so and a retry is scheduled", { skip }, async () => {
  await waitUntilDisconnected();
  const alarm = await waitFor(retryAlarm, "the retry alarm");
  assert.equal(alarm.periodInMinutes, 0.5);
});

test("the scheduled retry finds an application registered after the extension loaded", { skip }, async () => {
  await browser.register();
  await browser.worker.evaluate(() => chrome.alarms.onAlarm.dispatch({ name: "retry-connection" }));
  await waitUntilConnected();
});

test("clicking the not-connected item finds the application", { skip }, async () => {
  await disconnect();
  await browser.register();
  await browser.worker.evaluate(() =>
    chrome.contextMenus.onClicked.dispatch({ menuItemId: "retry-connection", pageUrl: "https://example.com/" }, { id: 1 }),
  );
  await waitUntilConnected();
});

test("opening the toolbar popup finds the application", { skip }, async () => {
  await disconnect();
  await browser.register();
  const page = await browser.context.newPage();
  try {
    await page.goto(`chrome-extension://${browser.identifier}/popup.html`);
    await page.getByRole("button", { name: "Love" }).waitFor();
    await waitUntilConnected();
  } finally {
    await page.close();
  }
});

test("an unrelated alarm or message leaves the menu alone", { skip }, async () => {
  await disconnect();
  await browser.register();
  await browser.worker.evaluate(() => {
    chrome.alarms.onAlarm.dispatch({ name: "something-else" });
    chrome.runtime.onMessage.dispatch({ type: "something-else" }, {}, () => {});
  });
  await new Promise((resolve) => setTimeout(resolve, 700));
  assert.deepEqual(await browser.menuState(), { retry: true, reactions: false, any: false });
});
