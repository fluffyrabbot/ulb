// Shared helpers for the extension tests: paths, native message framing, a static
// file server, the store on disk and the browser to drive.

import { createHash } from "node:crypto";
import { existsSync, readdirSync } from "node:fs";
import { mkdtemp, readFile, readdir } from "node:fs/promises";
import { createServer } from "node:http";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { chromium } from "playwright";

export const repositoryDirectory = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
export const extensionDirectory = path.join(repositoryDirectory, "BrowserExtension");

/** The application's executable, which is also the native messaging host. */
export const hostExecutable =
  process.env.LIKE_BUTTON_HOST_EXECUTABLE ??
  path.join(
    repositoryDirectory,
    "build/Build/Products/Debug/Universal Like Button.app/Contents/MacOS/Universal Like Button",
  );

export const hostIsBuilt = existsSync(hostExecutable);
export const notBuiltReason = "the application is not built; run xcodebuild first";

export async function readManifest() {
  return JSON.parse(await readFile(path.join(extensionDirectory, "manifest.json"), "utf8"));
}

/** The identifier a Chromium browser derives from a manifest's public key. */
export function extensionIdentifier(key) {
  const digest = createHash("sha256").update(Buffer.from(key, "base64")).digest("hex").slice(0, 32);
  return [...digest].map((digit) => String.fromCharCode(97 + parseInt(digit, 16))).join("");
}

/** One native message: JSON preceded by its length as 32 bits in native byte order. */
export function frame(message) {
  const body = Buffer.from(JSON.stringify(message), "utf8");
  const header = Buffer.alloc(4);
  if (os.endianness() === "LE") header.writeUInt32LE(body.length);
  else header.writeUInt32BE(body.length);
  return Buffer.concat([header, body]);
}

/** Every native message in a buffer; throws if bytes are left over. */
export function unframe(buffer) {
  const messages = [];
  let offset = 0;
  while (offset < buffer.length) {
    const length = os.endianness() === "LE" ? buffer.readUInt32LE(offset) : buffer.readUInt32BE(offset);
    const end = offset + 4 + length;
    if (end > buffer.length) throw new Error("truncated native message");
    messages.push(JSON.parse(buffer.subarray(offset + 4, end).toString("utf8")));
    offset = end;
  }
  return messages;
}

export function temporaryDirectory(name) {
  return mkdtemp(path.join(os.tmpdir(), `like-button-${name}-`));
}

/** The item records in a store directory, in no particular order. */
export async function storedItems(storeDirectory) {
  const itemsDirectory = path.join(storeDirectory, "items");
  if (!existsSync(itemsDirectory)) return [];
  const items = [];
  for (const entry of await readdir(itemsDirectory)) {
    const record = path.join(itemsDirectory, entry, "item.json");
    if (existsSync(record)) items.push(JSON.parse(await readFile(record, "utf8")));
  }
  return items;
}

/** Polls until the store holds `count` items, then returns them. */
export async function waitForStoredItems(storeDirectory, count, timeout = 15000) {
  const deadline = Date.now() + timeout;
  for (;;) {
    const items = await storedItems(storeDirectory);
    if (items.length >= count) return items;
    if (Date.now() > deadline) throw new Error(`expected ${count} stored items, found ${items.length}`);
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
}

const contentTypes = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json",
  ".png": "image/png",
};

/** A 1 by 1 PNG. */
export const pngBytes = Buffer.from(
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==",
  "base64",
);

/**
 * Serves the extension's files, plus the given extra routes, on a loopback port.
 * Returns the origin and a function that stops the server.
 */
export async function startServer(routes = {}) {
  const server = createServer(async (request, response) => {
    const pathname = new URL(request.url, "http://localhost").pathname;
    if (pathname in routes) {
      const { type, body } = routes[pathname];
      response.writeHead(200, { "content-type": type });
      response.end(body);
      return;
    }
    const file = path.join(extensionDirectory, path.normalize(pathname));
    if (!file.startsWith(extensionDirectory) || !existsSync(file)) {
      response.writeHead(404).end();
      return;
    }
    response.writeHead(200, { "content-type": contentTypes[path.extname(file)] ?? "application/octet-stream" });
    response.end(await readFile(file));
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  return {
    origin: `http://127.0.0.1:${server.address().port}`,
    stop: () => new Promise((resolve) => server.close(resolve)),
  };
}

/**
 * The Chromium build to drive: the one this Playwright version expects, or failing
 * that the newest one already in Playwright's cache, so no download is needed.
 */
export function chromiumExecutable() {
  const expected = chromium.executablePath();
  if (existsSync(expected)) return expected;
  const match = expected.match(/^(.*[\\/])chromium-(\d+)([\\/].*)$/);
  if (!match) return null;
  const [, cache, , rest] = match;
  const revisions = readdirSync(cache)
    .map((name) => /^chromium-(\d+)$/.exec(name)?.[1])
    .filter(Boolean)
    .sort((left, right) => Number(right) - Number(left));
  for (const revision of revisions) {
    const candidate = `${cache}chromium-${revision}${rest}`;
    if (existsSync(candidate)) return candidate;
  }
  return null;
}
