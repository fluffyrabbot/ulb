// The extension reloading itself when the copy on disk declares another version: the
// decision as a pure function, then the whole path in a real browser on an editable copy.

import assert from "node:assert/strict";
import { readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import test, { after, before } from "node:test";

import {
  DEVELOPMENT_INSTALL_TYPE,
  UPDATE_CHECK_ALARM_NAME,
  UPDATE_CHECK_PERIOD_IN_MINUTES,
  shouldReload,
  versionOnDisk,
} from "../BrowserExtension/updateCheck.js";
import {
  chromiumExecutable,
  enableDeveloperMode,
  hostIsBuilt,
  launchExtension,
  notBuiltReason,
  pngBytes,
  readManifest,
  startServer,
  storedItems,
  waitFor,
  waitForStoredItems,
} from "./support.js";

const quiet = { installType: DEVELOPMENT_INSTALL_TYPE, loadedVersion: "0.1.0", savesInFlight: 0, popupIsOpen: false };
const manifest = (version) => JSON.stringify({ manifest_version: 3, name: "Universal Like Button", version });

test("the version is read from a manifest's text, and anything else has none", () => {
  assert.equal(versionOnDisk(manifest("0.1.1")), "0.1.1");
  // A file caught while it is being written, or one that is no manifest.
  for (const text of ['{"manifest_version": 3, "vers', "", "[]", "null", '{"version": 2}', '{"version": ""}', "{}"]) {
    assert.equal(versionOnDisk(text), null, text);
  }
});

test("another version on disk reloads an unpacked extension that is idle", () => {
  assert.equal(shouldReload({ ...quiet, manifestText: manifest("0.1.1") }), true);
  // Any difference counts, not only a higher number: the copy on disk is the one wanted.
  assert.equal(shouldReload({ ...quiet, manifestText: manifest("0.0.9") }), true);
  assert.equal(shouldReload({ ...quiet, manifestText: manifest("0.1.0") }), false);
});

test("nothing reloads on a manifest that cannot be read", () => {
  assert.equal(shouldReload({ ...quiet, manifestText: '{"version": "0.1.' }), false);
  assert.equal(shouldReload({ ...quiet, manifestText: "" }), false);
});

test("nothing reloads under a save or an open popup", () => {
  const newer = { ...quiet, manifestText: manifest("0.1.1") };
  assert.equal(shouldReload({ ...newer, savesInFlight: 1 }), false);
  assert.equal(shouldReload({ ...newer, popupIsOpen: true }), false);
});

test("a packed extension never reloads itself", () => {
  for (const installType of ["normal", "admin", "sideload", "other", undefined]) {
    assert.equal(shouldReload({ ...quiet, installType, manifestText: manifest("0.1.1") }), false, String(installType));
  }
});

test("the check runs every half minute, the shortest period a browser allows", () => {
  assert.equal(UPDATE_CHECK_PERIOD_IN_MINUTES, 0.5);
});

// The whole path, on a copy of the extension the test may edit.

const skip = (!hostIsBuilt && notBuiltReason) || (!chromiumExecutable() && "no Chromium build is installed for Playwright");

let browser;
let worker;
let loadedVersion;
let server;
/** The response to the request for the slow image, once the application has asked for it. */
let heldResponse = null;

before(async () => {
  if (skip) return;
  server = await startServer({ "/slow.png": { respond: (response) => { heldResponse = response; } } });
  browser = await launchExtension({ copy: true });
  worker = browser.worker;
  await enableDeveloperMode(browser.context);
  loadedVersion = (await readManifest()).version;
});

after(async () => {
  await browser?.close();
  await server?.stop();
});

const file = (name) => path.join(browser.loadedDirectory, name);
const tick = () => worker.evaluate((name) => chrome.alarms.onAlarm.dispatch({ name }), UPDATE_CHECK_ALARM_NAME);
const state = () =>
  worker.evaluate(async (alarmName) => ({
    version: chrome.runtime.getManifest().version,
    marker: globalThis.marker ?? null,
    alarm: (await chrome.alarms.get(alarmName)) !== undefined,
  }), alarmName());
const alarmName = () => UPDATE_CHECK_ALARM_NAME;

/** Runs the check and reports whether the worker was replaced within two seconds. */
async function reloadsOnTick() {
  let replaced = null;
  const listener = (created) => { replaced = created; };
  browser.context.on("serviceworker", listener);
  try {
    await tick().catch(() => {});
    for (let attempt = 0; attempt < 20 && !replaced; attempt += 1) {
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
    if (replaced) worker = replaced;
    return replaced !== null;
  } finally {
    browser.context.off("serviceworker", listener);
  }
}

test("an unpacked extension checks from the moment its worker starts", { skip }, async () => {
  await waitFor(async () => (await state()).alarm, "the update check alarm");
  assert.deepEqual(await state(), { version: loadedVersion, marker: null, alarm: true });
});

test("the same version on disk reloads nothing, even when other files have changed", { skip }, async () => {
  assert.equal(await reloadsOnTick(), false);
  // A change in progress: the worker's script is edited but the version is not yet raised.
  const script = await readFile(file("background.js"), "utf8");
  await writeFile(file("background.js"), script.replace("const api =", 'globalThis.marker = "changed";\nconst api ='));
  assert.equal(await reloadsOnTick(), false);
  assert.equal((await state()).marker, null);
});

test("a manifest caught half written reloads nothing", { skip }, async () => {
  const text = await readFile(file("manifest.json"), "utf8");
  await writeFile(file("manifest.json"), text.slice(0, text.length / 2));
  try {
    assert.equal(await reloadsOnTick(), false);
  } finally {
    await writeFile(file("manifest.json"), text);
  }
});

const raisedVersion = () => `${loadedVersion}.1`;

test("a raised version waits for a save in flight", { skip }, async () => {
  const text = await readFile(file("manifest.json"), "utf8");
  assert.ok(text.includes(`"version": "${loadedVersion}"`));
  await writeFile(file("manifest.json"), text.replace(`"version": "${loadedVersion}"`, `"version": "${raisedVersion()}"`));

  const before = (await storedItems(browser.storeDirectory)).length;
  const pageURL = `${server.origin}/popup.html`;
  const info = { menuItemId: "save:image:heart", mediaType: "image", srcUrl: `${server.origin}/slow.png`, pageUrl: pageURL, frameId: 0, editable: false };
  await worker.evaluate(([info, tab]) => chrome.contextMenus.onClicked.dispatch(info, tab), [info, { url: pageURL, title: "A fixture" }]);
  await waitFor(() => heldResponse !== null, "the application's request for the image");

  assert.equal(await reloadsOnTick(), false);
  assert.equal((await state()).version, loadedVersion);

  heldResponse.writeHead(200, { "content-type": "image/png" });
  heldResponse.end(pngBytes);
  const items = await waitForStoredItems(browser.storeDirectory, before + 1);
  // The item from the held request, named by the page it was saved from.
  assert.ok(items.some((item) => / A fixture\.png$/.test(item.payload.image?.fileName ?? "")), JSON.stringify(items.map((item) => item.id)));
});

test("a raised version reloads the extension, which then runs the files on disk", { skip }, async () => {
  const raised = raisedVersion();
  // The save is stored a moment before the worker has finished with its click.
  await waitFor(reloadsOnTick, "the reload");
  // The new worker runs the edited script, has its menus, and checks again from now on.
  await waitFor(async () => (await state()).alarm, "the update check alarm after the reload");
  assert.deepEqual(await state(), { version: raised, marker: "changed", alarm: true });
  await waitFor(
    () => worker.evaluate(() => new Promise((resolve) => chrome.contextMenus.update("save:image:heart", {}, () => resolve(!chrome.runtime.lastError)))),
    "the menu after the reload",
  );
});

test("once reloaded, it does not reload again", { skip }, async () => {
  assert.equal(await reloadsOnTick(), false);
  assert.equal(await reloadsOnTick(), false);
});
