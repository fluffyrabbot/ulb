// Shared Node/Playwright test helpers used by both BrowserExtensionTests and PageTests.

import { existsSync, readdirSync, statSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { createServer } from "node:http";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const repositoryDirectory = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
export const extensionDirectory = path.join(repositoryDirectory, "BrowserExtension");

export async function readManifest() {
  return JSON.parse(await readFile(path.join(extensionDirectory, "manifest.json"), "utf8"));
}

/**
 * Whether every test must run (`LIKE_BUTTON_EVERY_TEST_REQUIRED=1`): missing host
 * or Playwright browsers become hard failures rather than skipped tests.
 */
export const isEveryTestRequired = process.env.LIKE_BUTTON_EVERY_TEST_REQUIRED === "1";

const DEFAULT_CONTENT_TYPES = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".webp": "image/webp",
};

/**
 * Returns the executable path Playwright expects. Local runs may use the newest
 * matching cached build instead. Returns null when no eligible executable exists.
 */
export function cachedBrowserExecutable(browserType) {
  const expected = browserType.executablePath();
  if (existsSync(expected)) return expected;
  if (isEveryTestRequired) return null;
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
 * Serves `rootDirectory` on a loopback port with optional custom `routes` (`{ type, body, respond }`),
 * per-pathname JS `replacements`, and optional `defaultFile` for `"/"`.
 */
export async function startStaticServer({
  rootDirectory,
  routes = {},
  replacements = {},
  defaultFile = null,
  contentTypes = DEFAULT_CONTENT_TYPES,
}) {
  const resolvedRoot = path.resolve(rootDirectory);
  const server = createServer(async (request, response) => {
    const rawPathname = new URL(request.url, "http://localhost").pathname;
    if (rawPathname in routes) {
      const { type, body, respond } = routes[rawPathname];
      if (respond) {
        respond(response);
        return;
      }
      response.writeHead(200, { "content-type": type });
      response.end(body);
      return;
    }
    if (rawPathname in replacements) {
      response.writeHead(200, { "content-type": contentTypes[".js"] ?? "text/javascript; charset=utf-8" });
      response.end(replacements[rawPathname]);
      return;
    }
    let decodedPathname;
    try {
      decodedPathname = decodeURIComponent(rawPathname);
    } catch {
      response.writeHead(400).end();
      return;
    }
    const mappedPathname = defaultFile && decodedPathname === "/" ? `/${defaultFile.replace(/^\/+/, "")}` : decodedPathname;
    const relative = path.posix.normalize(mappedPathname).replace(/^\/+/, "");
    const file = path.resolve(resolvedRoot, relative);
    let isRegularFile = false;
    try {
      isRegularFile = statSync(file).isFile();
    } catch {
      isRegularFile = false;
    }
    if ((file !== resolvedRoot && !file.startsWith(resolvedRoot + path.sep)) || !isRegularFile) {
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
