// Runs the built application executable the way a browser does: with the extension's
// origin as its argument and one framed request on standard input.

import assert from "node:assert/strict";
import { readFile, rm } from "node:fs/promises";
import test from "node:test";

import {
  frame,
  hostIsBuilt,
  hostReactionRatesFile,
  hostSettingsFile,
  notBuiltReason,
  removeHostStateFiles,
  runHost,
  storedItems,
  temporaryDirectory,
  unframe,
} from "./support.js";
import { CAPTURE_BAR_DEFAULTS } from "../BrowserExtension/protocol.js";
import { REQUEST_DEFINITION } from "../BrowserExtension/requestDefinition.js";
import { EVERY_EXTERNAL_REACTION } from "./reactionStandIn.js";

test("the executable answers one request with exactly one framed reply and exits", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  try {
    const result = await runHost(storeDirectory, frame({ version: 2, action: "list-reactions" }));
    assert.equal(result.status, 0);
    const replies = unframe(result.output);
    assert.equal(replies.length, 1);
    assert.equal(replies[0].ok, true);
    assert.ok(replies[0].reactions.length > 0);
    assert.match(replies[0].state.revision, /^[0-9a-f]{16}$/);
    for (const reaction of replies[0].reactions) {
      const keys = Object.keys(reaction).sort();
      // A picture is sent when the application draws reactions as icons or one has a picture.
      assert.deepEqual(keys.filter((key) => key !== "picture"), ["id", "menuTitle", "symbol", "title"]);
    }
    assert.deepEqual(await storedItems(storeDirectory), []);
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
    await removeHostStateFiles(storeDirectory);
  }
});

/**
 * The actions the host performs with no Pro license: on a Mac every one but Scroll
 * Rescue's key listing, and elsewhere none that notes where the clipboard came from.
 */
const HOST_ACTIONS = Object.keys(REQUEST_DEFINITION.actions).filter((action) =>
  action !== "list-external-keys" &&
  (process.platform === "darwin" || !["note-copy", "set-noting-clipboard-origin"].includes(action)));

test("a save request puts one item in the store named by the environment", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  try {
    const result = await runHost(
      storeDirectory,
      frame({
        version: 2, action: "save", reaction: "heart", kind: "text", text: "piped in",
        pageURL: "https://example.com/essay", pageTitle: "An essay",
      }),
    );
    assert.equal(result.status, 0);
    const [reply, ...rest] = unframe(result.output);
    assert.deepEqual(rest, []);
    // Every reply names the revision of the reactions, so a stale menu learns of changes.
    assert.match(reply.state.revision, /^[0-9a-f]{16}$/);
    assert.deepEqual(
      { ...reply, state: { ...reply.state, revision: undefined } },
      {
        ok: true,
        saved: "text",
        captureSummary: {
          outcome: "saved",
          savedCount: 1,
          queuedMediaCount: 0,
          failedMediaCount: 0,
        },
        state: {
          revision: undefined,
          recordedExternalReactions: EVERY_EXTERNAL_REACTION,
          recordsExternalReactions: true,
          includedExternalReactions: EVERY_EXTERNAL_REACTION,
          countsPostsSeen: false,
          captureBar: CAPTURE_BAR_DEFAULTS,
          discordSaveEmoji: "🔖",
          discordIncludeDirectMessages: false,
          notesClipboardOrigin: false,
          actions: HOST_ACTIONS,
        },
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
    await removeHostStateFiles(storeDirectory);
  }
});

test("clipboard origin setting is tracked on macOS via settings.json and refused elsewhere", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  try {
    const copy = frame({ version: 2, action: "note-copy", pageURL: "https://example.com/essay", pageTitle: "An essay", time: Date.now() });
    const result = await runHost(storeDirectory, copy);
    assert.equal(result.status, 0);
    const [reply] = unframe(result.output);
    assert.equal(reply.ok, false);
    assert.match(reply.error, /turned off in the application/);
    assert.deepEqual(await storedItems(storeDirectory), []);

    if (process.platform === "darwin") {
      assert.equal(reply.state.notesClipboardOrigin, false);
      const [listed] = unframe((await runHost(storeDirectory, frame({ version: 2, action: "list-reactions" }))).output);
      assert.equal(listed.state.notesClipboardOrigin, false);

      const [set] = unframe((await runHost(storeDirectory, frame({ version: 2, action: "set-noting-clipboard-origin", noting: true }))).output);
      assert.equal(set.ok, true);
      assert.equal(set.state.notesClipboardOrigin, true);
      const kept = JSON.parse(await readFile(hostSettingsFile(storeDirectory), "utf8"));
      assert.equal(kept.notesClipboardOrigin, true);

      const [accepted] = unframe((await runHost(storeDirectory, copy)).output);
      assert.equal(accepted.ok, true);
      assert.equal(accepted.state.notesClipboardOrigin, true);
      assert.deepEqual(await storedItems(storeDirectory), []);
    } else {
      // A host with no application beside it names neither action and notes nothing.
      assert.equal(reply.state.notesClipboardOrigin, false);
      const [listed] = unframe((await runHost(storeDirectory, frame({ version: 2, action: "list-reactions" }))).output);
      assert.equal(listed.state.actions.includes("note-copy"), false);
      assert.equal(listed.state.actions.includes("set-noting-clipboard-origin"), false);
      const [set] = unframe((await runHost(storeDirectory, frame({ version: 2, action: "set-noting-clipboard-origin", noting: true }))).output);
      assert.equal(set.ok, false);
      assert.equal(set.error, "The setting could not be kept.");
      assert.equal(set.state.notesClipboardOrigin, false);
    }
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
    await removeHostStateFiles(storeDirectory);
  }
});

test("a like is recorded from the start, and refused once the one switch is off, which the setting named by the environment keeps", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  const like = frame({ version: 2, action: "record-external-reaction", externalReaction: "x-like", url: "https://x.com/NASA/status/1" });
  const bookmark = frame({ version: 2, action: "record-external-reaction", externalReaction: "x-bookmark", url: "https://x.com/NASA/status/1" });
  try {
    const [recorded] = unframe((await runHost(storeDirectory, like)).output);
    assert.equal(recorded.ok, true);
    assert.equal(recorded.saved, "link");
    assert.deepEqual(recorded.state.recordedExternalReactions, EVERY_EXTERNAL_REACTION);
    assert.equal((await storedItems(storeDirectory)).length, 1);

    const [set] = unframe((await runHost(storeDirectory, frame({ version: 2, action: "set-recording", recorded: false }))).output);
    assert.equal(set.ok, true);
    assert.deepEqual(set.state.recordedExternalReactions, []);
    assert.equal(set.state.recordsExternalReactions, false);
    // Each reaction's own switch is as it was.
    assert.deepEqual(set.state.includedExternalReactions, EVERY_EXTERNAL_REACTION);
    const kept = JSON.parse(await readFile(hostSettingsFile(storeDirectory), "utf8"));
    assert.deepEqual([kept.recordsExternalReactions, kept.excludedExternalReactions], [false, []]);

    // Another process, as a browser starts one for each request, reads what was kept.
    const [refused] = unframe((await runHost(storeDirectory, bookmark)).output);
    assert.equal(refused.ok, false);
    assert.match(refused.error, /turned off in the application/);
    assert.equal((await storedItems(storeDirectory)).length, 1);

    // One reaction's own switch, turned off while the one over all is turned on again.
    await runHost(storeDirectory, frame({ version: 2, action: "set-external-reaction-recorded", externalReaction: "x-like", recorded: false }));
    const [resumed] = unframe((await runHost(storeDirectory, frame({ version: 2, action: "set-recording", recorded: true }))).output);
    assert.deepEqual(resumed.state.recordedExternalReactions, EVERY_EXTERNAL_REACTION.filter((identifier) => identifier !== "x-like"));
    assert.equal(unframe((await runHost(storeDirectory, like)).output)[0].ok, false);
    const [second] = unframe((await runHost(storeDirectory, bookmark)).output);
    assert.equal(second.saved, "link");
    const items = await storedItems(storeDirectory);
    assert.deepEqual(items.map((item) => item.reactionIdentifier).sort(), ["x-bookmark", "x-like"]);
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
    await removeHostStateFiles(storeDirectory);
  }
});

test("a request for a local file is refused and stores nothing", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  try {
    const result = await runHost(
      storeDirectory,
      frame({ version: 2, action: "save", reaction: "heart", kind: "image", url: "file:///etc/passwd" }),
    );
    assert.equal(result.status, 0);
    const [reply] = unframe(result.output);
    assert.equal(reply.ok, false);
    assert.deepEqual(await storedItems(storeDirectory), []);
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
    await removeHostStateFiles(storeDirectory);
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
    await removeHostStateFiles(storeDirectory);
  }
});

test("the pointer capture bar configuration is kept beside the record in settings, and every reply says it", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  try {
    const [listed] = unframe((await runHost(storeDirectory, frame({ version: 2, action: "list-reactions" }))).output);
    assert.deepEqual(listed.state.captureBar, CAPTURE_BAR_DEFAULTS);

    await runHost(storeDirectory, frame({ version: 2, action: "set-counting-seen", counting: true }));
    const [turned] = unframe((await runHost(
      storeDirectory,
      frame({
        version: 2,
        action: "set-capture-bar-configuration",
        captureBar: {
          orientation: "vertical",
          availability: "content-only",
          hostRule: { host: "example.com", policy: "excluded" },
        },
      }),
    )).output);
    assert.equal(turned.ok, true);
    assert.equal(turned.state.captureBar.orientation, "vertical");
    assert.equal(turned.state.captureBar.availability, "content-only");
    assert.deepEqual(turned.state.captureBar.hostRules, { "example.com": "excluded" });
    assert.equal(turned.state.countsPostsSeen, true);
    const kept = JSON.parse(await readFile(hostSettingsFile(storeDirectory), "utf8"));
    assert.deepEqual([kept.captureBar.orientation, kept.captureBar.availability, kept.countsPostsSeen], ["vertical", "content-only", true]);

    // Another process, as a browser starts one for each request, reads what was kept.
    const [again] = unframe((await runHost(storeDirectory, frame({ version: 2, action: "list-reactions" }))).output);
    assert.equal(again.state.captureBar.orientation, "vertical");
    assert.equal(again.state.captureBar.availability, "content-only");
    assert.deepEqual(again.state.captureBar.hostRules, { "example.com": "excluded" });
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
    await removeHostStateFiles(storeDirectory);
  }
});

test("a pooled host session answers multiple framed requests in order, honors knownRevision, and accepts batched count-seen", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const storeDirectory = await temporaryDirectory("host");
  const ratesFile = hostReactionRatesFile(storeDirectory);
  try {
    const [initial] = unframe((await runHost(storeDirectory, frame({ version: 2, action: "list-reactions" }))).output);
    assert.ok(Array.isArray(initial.reactions) && initial.reactions.length > 0);
    const revision = initial.state.revision;

    const today = new Date().toISOString().slice(0, 10);
    const messages = Buffer.concat([
      frame({ version: 2, action: "set-counting-seen", counting: true }),
      frame({ version: 2, action: "list-reactions", knownRevision: revision }),
      frame({
        version: 2,
        action: "count-seen",
        counts: [
          { day: today, site: "x", seen: 3, given: { "x-like": 1 } },
          { day: today, site: "bluesky", seen: 5, given: { "bluesky-like": 2 } },
        ],
      }),
      frame({ version: 2, action: "save", reaction: "heart", kind: "text", text: "pooled save", pageURL: "https://example.com/" }),
    ]);
    const result = await runHost(storeDirectory, messages);
    assert.equal(result.status, 0);
    const replies = unframe(result.output);
    assert.equal(replies.length, 4);
    assert.equal(replies[0].state.countsPostsSeen, true);
    assert.equal(replies[1].ok, true);
    assert.equal(replies[1].state.revision, revision);
    assert.equal("reactions" in replies[1], false);
    assert.equal(replies[2].ok, true);
    assert.equal(replies[3].ok, true);
    assert.equal(replies[3].saved, "text");

    const rates = JSON.parse(await readFile(ratesFile, "utf8"));
    assert.equal(rates.days.length, 2);
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
    await removeHostStateFiles(storeDirectory);
  }
});
