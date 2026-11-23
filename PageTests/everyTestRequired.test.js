// Where every test is required, as on a machine being verified, the want of a browser
// fails the run. Elsewhere the journeys that need it are passed over.

import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { after, before, test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { promisify } from "node:util";

import { chosenEngines } from "./support.js";

const execFileAsync = promisify(execFile);
const support = pathToFileURL(path.join(path.dirname(fileURLToPath(import.meta.url)), "support.js")).href;

let emptyBrowserCache;

before(async () => {
  emptyBrowserCache = await mkdtemp(path.join(os.tmpdir(), "like-button-no-browsers-"));
});

after(async () => {
  await rm(emptyBrowserCache, { recursive: true, force: true });
});

/**
 * Loads the helpers in a process of its own, as a test file does. Returns whether
 * that failed and what it wrote of the failure.
 */
async function loadHelpers(environment) {
  try {
    await execFileAsync(process.execPath, ["--input-type=module", "--eval", `await import(${JSON.stringify(support)});`], {
      env: { ...process.env, ...environment },
    });
    return { failed: false, message: "" };
  } catch (error) {
    return { failed: true, message: String(error.stderr) };
  }
}

test("a browser that is not installed fails the run where every test is required", async () => {
  const outcome = await loadHelpers({
    LIKE_BUTTON_EVERY_TEST_REQUIRED: "1",
    LIKE_BUTTON_PAGE_ENGINES: "",
    PLAYWRIGHT_BROWSERS_PATH: emptyBrowserCache,
  });
  assert.equal(outcome.failed, true);
  assert.match(outcome.message, /Every test is required, and no Chromium or WebKit build is installed/);
});

test("a browser that is not installed is no failure where tests may be passed over", async () => {
  const outcome = await loadHelpers({
    LIKE_BUTTON_EVERY_TEST_REQUIRED: "",
    LIKE_BUTTON_PAGE_ENGINES: "",
    PLAYWRIGHT_BROWSERS_PATH: emptyBrowserCache,
  });
  assert.deepEqual(outcome, { failed: false, message: "" });
});

test("only the browsers a machine names are required of it", async () => {
  const outcome = await loadHelpers({
    LIKE_BUTTON_EVERY_TEST_REQUIRED: "1",
    LIKE_BUTTON_PAGE_ENGINES: "Chromium",
    PLAYWRIGHT_BROWSERS_PATH: emptyBrowserCache,
  });
  assert.equal(outcome.failed, true);
  assert.match(outcome.message, /Every test is required, and no Chromium build is installed/);
});

test("the journeys run in the browsers named, and in all of them when none is", () => {
  const known = [{ name: "Chromium" }, { name: "WebKit" }];
  assert.deepEqual(chosenEngines(known, ""), known);
  assert.deepEqual(chosenEngines(known, "Chromium"), [{ name: "Chromium" }]);
  assert.deepEqual(chosenEngines(known, " WebKit , Chromium "), known);
});

test("a name that is no browser's is an error, so a misspelt list does not run nothing", () => {
  assert.throws(() => chosenEngines([{ name: "Chromium" }, { name: "WebKit" }], "chrome"), /names chrome, which the journeys do not run in/);
});
