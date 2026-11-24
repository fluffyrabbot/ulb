// The address of a passage, as the application makes it for a saved clipboard, opened in
// a browser: the browser goes to that passage. `passages/essay.html` holds the passages
// and `passages/passages.json` the text a browser copies of each with the fragment the
// application makes of that text, which `ClipboardOriginTests.swift` holds it to. Each
// passage is opened at 320 pixels and at a desktop width, in Chromium and in WebKit.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import path from "node:path";
import test, { after, before } from "node:test";

import { engines, repositoryDirectory, startServer } from "./support.js";

const passagesDirectory = path.join(repositoryDirectory, "PageTests", "passages");
const passages = JSON.parse(readFileSync(path.join(passagesDirectory, "passages.json"), "utf8"));
const widths = [320, 1280];

/** Engines put one new line or two between blocks; the application reads either alike. */
const withSingleNewLines = (text) => text.replace(/\n+/g, "\n");

let server;

before(async () => {
  server = await startServer({}, passagesDirectory);
});

after(async () => {
  await server?.stop();
});

/** Whether the element a passage begins in is on screen. */
const beginsOnScreen = (name) => {
  const box = document.querySelector(`[data-begin="${name}"]`).getBoundingClientRect();
  return box.bottom > 0 && box.top < innerHeight;
};

for (const engine of engines) {
  const skip = !engine.executablePath && `no ${engine.name} build is installed for Playwright`;
  let browser;

  before(async () => {
    if (!skip) browser = await engine.browserType.launch({ executablePath: engine.executablePath });
  });
  after(async () => {
    await browser?.close();
  });

  /** Opens the essay at a fragment, in a page of its own: a fragment is acted on as a page loads. */
  async function openEssay(width, fragment = "") {
    const page = await browser.newPage({ viewport: { width, height: 720 }, reducedMotion: "reduce" });
    await page.goto(`${server.origin}/essay.html${fragment && `#${fragment}`}`);
    return page;
  }

  test(`${engine.name}: the essay has every passage on record, and none other`, { skip }, async () => {
    const page = await openEssay(1280);
    const names = await page.evaluate(() => ({
      begun: [...document.querySelectorAll("[data-begin]")].map((element) => element.dataset.begin),
      ended: [...document.querySelectorAll("[data-end]")].map((element) => element.dataset.end),
    }));
    assert.deepEqual(names.begun, passages.map((passage) => passage.name));
    assert.deepEqual([...names.ended].sort(), [...names.begun].sort());
    await page.close();
  });

  for (const width of widths) {
    test(`${engine.name} at ${width}: what is copied of each passage is the text on record`, { skip }, async () => {
      const page = await openEssay(width);
      const copied = await page.evaluate(() =>
        [...document.querySelectorAll("[data-begin]")].map((begin) => {
          const end = document.querySelector(`[data-end="${begin.dataset.begin}"]`);
          const range = document.createRange();
          range.setStart(begin, 0);
          range.setEnd(end, end.childNodes.length);
          getSelection().removeAllRanges();
          getSelection().addRange(range);
          return String(getSelection());
        }),
      );
      assert.deepEqual(copied.map(withSingleNewLines), passages.map((passage) => withSingleNewLines(passage.text)));
      await page.close();
    });

    test(`${engine.name} at ${width}: the essay opens with no passage on screen`, { skip }, async () => {
      const plain = await openEssay(width);
      // Words the essay does not have: the page stays where it opened.
      const unmatched = await openEssay(width, ":~:text=no%20such%20words%20here");
      for (const page of [plain, unmatched]) {
        // A scroll to a passage would come after the page opens; it is given time to.
        await page.waitForTimeout(300);
        for (const passage of passages) {
          assert.equal(await page.evaluate(beginsOnScreen, passage.name), false, passage.name);
        }
        await page.close();
      }
    });

    for (const passage of passages) {
      test(`${engine.name} at ${width}: the address of "${passage.name}" opens at that passage`, { skip }, async () => {
        const page = await openEssay(width, passage.fragment);
        try {
          await page.waitForFunction(beginsOnScreen, passage.name, { timeout: 5000 });
        } catch {
          assert.fail(`the browser did not go to the passage at ${passage.fragment}`);
        } finally {
          await page.close();
        }
      });
    }
  }
}
