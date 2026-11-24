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

/** The browsers the journeys run in: Chromium, and WebKit as the nearest thing to Safari. */
export const engines = chosenEngines([
  { name: "Chromium", browserType: chromium, executablePath: cachedBrowserExecutable(chromium) },
  { name: "WebKit", browserType: webkit, executablePath: cachedBrowserExecutable(webkit) },
]);

if (isEveryTestRequired) {
  const missing = engines.filter((engine) => !engine.executablePath).map((engine) => engine.name);
  if (missing.length > 0) {
    throw new Error(`Every test is required, and no ${missing.join(" or ")} build is installed for Playwright.`);
  }
}
