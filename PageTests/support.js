// Shared helpers for the page's tests: paths, a static file server for `docs/`, and
// the browsers to drive.

import path from "node:path";
import { chromium, webkit } from "playwright";

import {
  cachedBrowserExecutable,
  isEveryTestRequired,
  repositoryDirectory,
  startStaticServer,
} from "../TestSupport/index.mjs";

export { isEveryTestRequired, repositoryDirectory };
export const pageDirectory = path.join(repositoryDirectory, "docs");

/**
 * Serves a directory's files on a loopback port: the page's, as GitHub Pages serves
 * `docs/`, unless another is given. A path in `replacements` is answered with the given
 * JavaScript source in place of its file.
 * Returns the origin and a function that stops the server.
 */
export async function startServer(replacements = {}, directory = pageDirectory) {
  return startStaticServer({ rootDirectory: directory, replacements, defaultFile: "index.html" });
}

/**
 * The browsers named by `LIKE_BUTTON_PAGE_ENGINES`, a list of names separated by commas,
 * or all of `known` when it names none. Playwright builds its WebKit for a few Linux
 * distributions, and on another the build is in the cache and cannot start, so a
 * machine may have to leave it out. A name that is no browser's is an error: a
 * misspelt list would otherwise run nothing and pass.
 */
export function chosenEngines(known, list = process.env.LIKE_BUTTON_PAGE_ENGINES ?? "") {
  const names = list.split(",").map((name) => name.trim()).filter(Boolean);
  if (names.length === 0) return known;
  const unknown = names.filter((name) => !known.some((engine) => engine.name === name));
  if (unknown.length > 0) {
    throw new Error(`LIKE_BUTTON_PAGE_ENGINES names ${unknown.join(", ")}, which the journeys do not run in.`);
  }
  return known.filter((engine) => names.includes(engine.name));
}

/**
 * The browsers the journeys run in: Chromium, and WebKit as the nearest thing to Safari.
 *
 * `loadsVideo` is false for Playwright's WebKit build for Windows. It says it can play
 * the page's video, then never asks for the file and never gives up on it: the element
 * stays at "loading" with nothing loaded, whatever its `preload` says (WebKit 27.2 on
 * Windows 11). A journey there cannot check a video, and the page's load event, which
 * waits for the video, never comes.
 */
export const engines = chosenEngines([
  { name: "Chromium", browserType: chromium, executablePath: cachedBrowserExecutable(chromium), loadsVideo: true },
  {
    name: "WebKit",
    browserType: webkit,
    executablePath: cachedBrowserExecutable(webkit),
    loadsVideo: process.platform !== "win32",
  },
]);

/**
 * Takes a browser's page to an address of the page under test and waits until the page's
 * own script has set it up. The browser's load event is not waited for: no journey needs
 * what it adds, and it waits for the video, which one browser never finishes with.
 *
 * An address that differs from the open one only in its fragment loads nothing: the page
 * is set up already and acts on the fragment when it hears of it, after this returns, so
 * a journey waits for what the page does with it.
 */
export async function navigate(page, address) {
  await page.goto(address, { waitUntil: "domcontentloaded" });
  await page.waitForSelector("html[data-ready=true]");
}

if (isEveryTestRequired) {
  const missing = engines.filter((engine) => !engine.executablePath).map((engine) => engine.name);
  if (missing.length > 0) {
    throw new Error(`Every test is required, and no ${missing.join(" or ")} build is installed for Playwright.`);
  }
}
