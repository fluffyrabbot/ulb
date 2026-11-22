// Runs the built application executable the way a browser does: with the extension's
// origin as its argument and one framed request on standard input.

import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFile, rm } from "node:fs/promises";
import path from "node:path";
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
import { EVERY_EXTERNAL_REACTION } from "./reactionStandIn.js";

/** The file a run of the host keeps its setting in: beside the store, not where a person's is kept. */
const settingsFile = (storeDirectory) => path.join(storeDirectory, "..", `${path.basename(storeDirectory)}-settings.json`);

async function runHost(storeDirectory, input) {
  const origin = `chrome-extension://${extensionIdentifier((await readManifest()).key)}/`;
  const child = spawn(hostExecutable, [origin], {
    env: {
      ...process.env,
      LIKE_BUTTON_STORE_DIRECTORY: storeDirectory,
      LIKE_BUTTON_SETTINGS_FILE: settingsFile(storeDirectory),
      LIKE_BUTTON_REACTION_RATES_FILE: path.join(storeDirectory, "..", `${path.basename(storeDirectory)}-reaction-rates.json`),
    },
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
    // And what the application records, which is everything until a switch says not,
    // whether it counts posts seen, which it does not until a switch says so, and how
    // the reaction bar is laid out, a row until chosen otherwise. Of noting where copies
    // come from it says nothing: a host whose settings a file stands in for notes none.
    assert.deepEqual(
      { ...reply, revision: undefined },
      {
        ok: true,
        saved: "text",
        revision: undefined,
        recordedExternalReactions: EVERY_EXTERNAL_REACTION,
        recordsExternalReactions: true,
        includedExternalReactions: EVERY_EXTERNAL_REACTION,
        countsPostsSeen: false,
        reactionBarOrientation: "horizontal",
      },
    );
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

test("word of a copy is refused by a host with no application beside it, which stores nothing and has no such setting", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  try {
    const copy = frame({ version: 1, action: "note-copy", pageURL: "https://example.com/essay", pageTitle: "An essay", time: Date.now() });
    const result = await runHost(storeDirectory, copy);
    assert.equal(result.status, 0);
    const [reply] = unframe(result.output);
    assert.equal(reply.ok, false);
    assert.match(reply.error, /turned off in the application/);
    assert.equal("notesClipboardOrigin" in reply, false);
    assert.deepEqual(await storedItems(storeDirectory), []);

    const [set] = unframe((await runHost(storeDirectory, frame({ version: 1, action: "set-noting-clipboard-origin", noting: true }))).output);
    assert.equal(set.ok, false);
    assert.equal(set.error, "The setting could not be kept.");
    assert.equal("notesClipboardOrigin" in set, false);
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
  }
});

test("a like is recorded from the start, and refused once the one switch is off, which the setting named by the environment keeps", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  const like = frame({ version: 1, action: "record-external-reaction", externalReaction: "x-like", url: "https://x.com/NASA/status/1" });
  const bookmark = frame({ version: 1, action: "record-external-reaction", externalReaction: "x-bookmark", url: "https://x.com/NASA/status/1" });
  try {
    const [recorded] = unframe((await runHost(storeDirectory, like)).output);
    assert.equal(recorded.ok, true);
    assert.equal(recorded.saved, "link");
    assert.deepEqual(recorded.recordedExternalReactions, EVERY_EXTERNAL_REACTION);
    assert.equal((await storedItems(storeDirectory)).length, 1);

    const [set] = unframe((await runHost(storeDirectory, frame({ version: 1, action: "set-recording", recorded: false }))).output);
    assert.equal(set.ok, true);
    assert.deepEqual(set.recordedExternalReactions, []);
    assert.equal(set.recordsExternalReactions, false);
    // Each reaction's own switch is as it was.
    assert.deepEqual(set.includedExternalReactions, EVERY_EXTERNAL_REACTION);
    const kept = JSON.parse(await readFile(settingsFile(storeDirectory), "utf8"));
    assert.deepEqual([kept.recordsExternalReactions, kept.excludedExternalReactions], [false, []]);

    // Another process, as a browser starts one for each request, reads what was kept.
    const [refused] = unframe((await runHost(storeDirectory, bookmark)).output);
    assert.equal(refused.ok, false);
    assert.match(refused.error, /turned off in the application/);
    assert.equal((await storedItems(storeDirectory)).length, 1);

    // One reaction's own switch, turned off while the one over all is turned on again.
    await runHost(storeDirectory, frame({ version: 1, action: "set-external-reaction-recorded", externalReaction: "x-like", recorded: false }));
    const [resumed] = unframe((await runHost(storeDirectory, frame({ version: 1, action: "set-recording", recorded: true }))).output);
    assert.deepEqual(resumed.recordedExternalReactions, EVERY_EXTERNAL_REACTION.filter((identifier) => identifier !== "x-like"));
    assert.equal(unframe((await runHost(storeDirectory, like)).output)[0].ok, false);
    const [second] = unframe((await runHost(storeDirectory, bookmark)).output);
    assert.equal(second.saved, "link");
    const items = await storedItems(storeDirectory);
    assert.deepEqual(items.map((item) => item.reactionIdentifier).sort(), ["x-bookmark", "x-like"]);
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
    await rm(settingsFile(storeDirectory), { force: true });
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

test("the reaction bar's layout is kept beside the record in the setting named by the environment, and every reply says it", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  try {
    const [listed] = unframe((await runHost(storeDirectory, frame({ version: 1, action: "list-reactions" }))).output);
    assert.equal(listed.reactionBarOrientation, "horizontal");

    await runHost(storeDirectory, frame({ version: 1, action: "set-counting-seen", counting: true }));
    const [turned] = unframe((await runHost(storeDirectory, frame({ version: 1, action: "set-reaction-bar-orientation", orientation: "vertical" }))).output);
    assert.equal(turned.ok, true);
    assert.equal(turned.reactionBarOrientation, "vertical");
    assert.equal(turned.countsPostsSeen, true);
    const kept = JSON.parse(await readFile(settingsFile(storeDirectory), "utf8"));
    assert.deepEqual([kept.reactionBarOrientation, kept.countsPostsSeen], ["vertical", true]);

    // Another process, as a browser starts one for each request, reads what was kept.
    const [again] = unframe((await runHost(storeDirectory, frame({ version: 1, action: "list-reactions" }))).output);
    assert.equal(again.reactionBarOrientation, "vertical");
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
    await rm(settingsFile(storeDirectory), { force: true });
  }
});
