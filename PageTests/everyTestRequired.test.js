// Where every test is required, as on a machine being verified, the want of a browser
// fails the run. Elsewhere the journeys that need it are passed over.

import assert from "node:assert/strict";
import { chosenEngines } from "./support.js";
import { test } from "node:test";
import { emptyBrowserCache, runSupportProbe } from "../TestSupport/requiredBrowserTests.mjs";

const support = new URL("./support.js", import.meta.url).href;
const loadHelpers = (environment) => runSupportProbe(`await import(${JSON.stringify(support)});`, environment);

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
