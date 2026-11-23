// Shared helpers for the page's tests: paths, a static file server for `docs/`, and
// the browsers to drive.

import { existsSync, readdirSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { createServer } from "node:http";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { chromium, webkit } from "playwright";

export const repositoryDirectory = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
export const pageDirectory = path.join(repositoryDirectory, "docs");

const contentTypes = {
  ".html": "text/html; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".svg": "image/svg+xml",
  ".png": "image/png",
};

/**
 * Serves a directory's files on a loopback port: the page's, as GitHub Pages serves
 * `docs/`, unless another is given. A path in `replacements` is answered with the given
 * JavaScript source in place of its file.
 * Returns the origin and a function that stops the server.
 */
export async function startServer(replacements = {}, directory = pageDirectory) {
  const server = createServer(async (request, response) => {
    const pathname = new URL(request.url, "http://localhost").pathname;
    if (pathname in replacements) {
      response.writeHead(200, { "content-type": contentTypes[".js"] });
      response.end(replacements[pathname]);
      return;
    }
    const file = path.join(directory, path.normalize(pathname === "/" ? "/index.html" : pathname));
    if (!file.startsWith(directory) || !existsSync(file)) {
      response.writeHead(404).end();
      return;
    }
    response.writeHead(200, { "content-type": contentTypes[path.extname(file)] ?? "application/octet-stream" });
    response.end(await readFile(file));
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  return {
    origin: `http://127.0.0.1:${server.address().port}`,
    stop: () =>
      new Promise((resolve) => {
        server.close(resolve);
        server.closeAllConnections();
      }),
  };
}

/**
 * The build of a browser to drive: the one this Playwright version expects, or failing
 * that the newest one already in Playwright's cache, so no download is needed. Null
 * when the cache has none.
 */
function cachedExecutable(browserType) {
  const expected = browserType.executablePath();
  if (existsSync(expected)) return expected;
  const match = expected.match(/^(.*[\\/])([a-z]+)-(\d+)([\\/].*)$/);
  if (!match) return null;
  const [, cache, name, , rest] = match;
  if (!existsSync(cache)) return null;
  const revisions = readdirSync(cache)
    .map((entry) => new RegExp(`^${name}-(\\d+)$`).exec(entry)?.[1])
    .filter(Boolean)
    .sort((left, right) => Number(right) - Number(left));
  for (const revision of revisions) {
    const candidate = `${cache}${name}-${revision}${rest}`;
    if (existsSync(candidate)) return candidate;
  }
  return null;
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
  { name: "Chromium", browserType: chromium, executablePath: cachedExecutable(chromium) },
  { name: "WebKit", browserType: webkit, executablePath: cachedExecutable(webkit) },
]);

/**
 * Whether every test must run: `LIKE_BUTTON_EVERY_TEST_REQUIRED=1`, which the scripts
 * that verify a machine set. A journey left out for want of a browser is reported as
 * passed over, and a run of such journeys ends well; so where every test is required,
 * the want of a browser is an error and the run fails.
 */
export const isEveryTestRequired = process.env.LIKE_BUTTON_EVERY_TEST_REQUIRED === "1";

if (isEveryTestRequired) {
  const missing = engines.filter((engine) => !engine.executablePath).map((engine) => engine.name);
  if (missing.length > 0) {
    throw new Error(`Every test is required, and no ${missing.join(" or ")} build is installed for Playwright.`);
  }
}
