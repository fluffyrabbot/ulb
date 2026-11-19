// Runs the built application executable the way a browser does: with the extension's
// origin as its argument and one framed request on standard input.

import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { rm } from "node:fs/promises";
import test from "node:test";

import {
  extensionIdentifier,
  frame,
  hostExecutable,
  hostIsBuilt,
  notBuiltReason,
  readManifest,
  storedItems,
  temporaryDirectory,
  unframe,
} from "./support.js";

async function runHost(storeDirectory, input) {
  const origin = `chrome-extension://${extensionIdentifier((await readManifest()).key)}/`;
  const child = spawn(hostExecutable, [origin], {
    env: { ...process.env, LIKE_BUTTON_STORE_DIRECTORY: storeDirectory },
  });
  const output = [];
  const errors = [];
  child.stdout.on("data", (chunk) => output.push(chunk));
  child.stderr.on("data", (chunk) => errors.push(chunk));
  child.stdin.end(input);
  const status = await new Promise((resolve) => child.on("close", resolve));
  return { status, output: Buffer.concat(output), errors: Buffer.concat(errors).toString("utf8") };
}

test("the executable answers one request with exactly one framed reply and exits", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  try {
    const result = await runHost(storeDirectory, frame({ version: 1, action: "list-reactions" }));
    assert.equal(result.status, 0);
    const replies = unframe(result.output);
    assert.equal(replies.length, 1);
    assert.equal(replies[0].ok, true);
    assert.ok(replies[0].reactions.length > 0);
    assert.match(replies[0].revision, /^[0-9a-f]{16}$/);
    for (const reaction of replies[0].reactions) {
      const keys = Object.keys(reaction).sort();
      // A picture is sent when the application draws reactions as icons or one has a picture.
      assert.deepEqual(keys.filter((key) => key !== "picture"), ["id", "menuTitle", "symbol", "title"]);
    }
    assert.deepEqual(await storedItems(storeDirectory), []);
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
  }
});

test("a save request puts one item in the store named by the environment", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  try {
    const result = await runHost(
      storeDirectory,
      frame({
        version: 1, action: "save", reaction: "heart", kind: "text", text: "piped in",
        pageURL: "https://example.com/essay", pageTitle: "An essay",
      }),
    );
    assert.equal(result.status, 0);
    const [reply, ...rest] = unframe(result.output);
    assert.deepEqual(rest, []);
    // Every reply names the revision of the reactions, so a stale menu learns of changes.
    assert.match(reply.revision, /^[0-9a-f]{16}$/);
    assert.deepEqual({ ...reply, revision: undefined }, { ok: true, saved: "text", revision: undefined });
    const items = await storedItems(storeDirectory);
    assert.equal(items.length, 1);
    assert.deepEqual(items[0].payload, { text: { _0: "piped in" } });
    assert.equal(items[0].reactionIdentifier, "heart");
    assert.equal(items[0].provenance.method, "browser-extension");
    assert.equal(items[0].provenance.pageURL, "https://example.com/essay");
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
  }
});

test("a request for a local file is refused and stores nothing", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  try {
    const result = await runHost(
      storeDirectory,
      frame({ version: 1, action: "save", reaction: "heart", kind: "image", url: "file:///etc/passwd" }),
    );
    assert.equal(result.status, 0);
    const [reply] = unframe(result.output);
    assert.equal(reply.ok, false);
    assert.deepEqual(await storedItems(storeDirectory), []);
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
  }
});

test("nothing but the reply is written to standard output", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  try {
    const result = await runHost(storeDirectory, Buffer.from("garbage that is not a framed message"));
    // The first four bytes are read as a length far beyond the limit, so the host gives up without replying.
    assert.equal(result.output.length, 0);
    assert.notEqual(result.status, 0);
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
  }
});
