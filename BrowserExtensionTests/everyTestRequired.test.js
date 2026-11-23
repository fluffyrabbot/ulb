// Where every test is required, as on a machine being verified, the want of the host
// or of a browser fails the run. Elsewhere the tests that need them are passed over.

import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { after, before, test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { promisify } from "node:util";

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
 * Loads the helpers in a process of its own, as a test file does, and asks them for
 * the browser. Returns whether that failed and what it wrote of the failure.
 */
async function loadHelpers(environment) {
  const script = `const support = await import(${JSON.stringify(support)}); support.chromiumExecutable();`;
  try {
    await execFileAsync(process.execPath, ["--input-type=module", "--eval", script], {
      env: { ...process.env, ...environment },
    });
    return { failed: false, message: "" };
  } catch (error) {
    return { failed: true, message: String(error.stderr) };
  }
}

/** A file that is certainly there, to stand for a host that is built. */
const builtHost = process.execPath;
const missingHost = path.join(os.tmpdir(), "like-button-no-such-host");

test("a host that is not built fails the run where every test is required", async () => {
  const outcome = await loadHelpers({ LIKE_BUTTON_EVERY_TEST_REQUIRED: "1", LIKE_BUTTON_HOST_EXECUTABLE: missingHost });
  assert.equal(outcome.failed, true);
  assert.match(outcome.message, /Every test is required/);
  assert.match(outcome.message, /like-button-no-such-host/);
});

test("a host that is not built is no failure where tests may be passed over", async () => {
  const outcome = await loadHelpers({
    LIKE_BUTTON_EVERY_TEST_REQUIRED: "",
    LIKE_BUTTON_HOST_EXECUTABLE: missingHost,
    PLAYWRIGHT_BROWSERS_PATH: emptyBrowserCache,
  });
  assert.deepEqual(outcome, { failed: false, message: "" });
});

test("a browser that is not installed fails the run where every test is required", async () => {
  const outcome = await loadHelpers({
    LIKE_BUTTON_EVERY_TEST_REQUIRED: "1",
    LIKE_BUTTON_HOST_EXECUTABLE: builtHost,
    PLAYWRIGHT_BROWSERS_PATH: emptyBrowserCache,
  });
  assert.equal(outcome.failed, true);
  assert.match(outcome.message, /Every test is required, and no Chromium build is installed/);
});

test("with the host built and a browser installed, nothing fails where every test is required", async (context) => {
  const { chromiumExecutable } = await import("./support.js");
  if (!chromiumExecutable()) return context.skip("no Chromium build is installed for Playwright");
  const outcome = await loadHelpers({ LIKE_BUTTON_EVERY_TEST_REQUIRED: "1", LIKE_BUTTON_HOST_EXECUTABLE: builtHost });
  assert.deepEqual(outcome, { failed: false, message: "" });
});
