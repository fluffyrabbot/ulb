// The extension's version changes whenever its files do: the rule an unpacked copy's
// reloading of itself rests on.

import assert from "node:assert/strict";
import { cp, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";

import {
  RECORD_COMMAND,
  extensionDigest,
  nextVersion,
  recordExtensionVersion,
  recordedVersion,
} from "./extensionVersion.js";
import { extensionDirectory, readManifest } from "./support.js";

test("the manifest's version is the one recorded for the extension's files as they are", async () => {
  const record = await recordedVersion();
  const stale = `The extension's files have changed since its version was recorded. When the change is complete, run: ${RECORD_COMMAND}`;
  assert.ok(record, stale);
  assert.equal(await extensionDigest(), record.digest, stale);
  assert.equal((await readManifest()).version, record.version, stale);
});

test("the next version raises the last number", () => {
  assert.equal(nextVersion("0.1.0"), "0.1.1");
  assert.equal(nextVersion("0.1.9"), "0.1.10");
  assert.equal(nextVersion("2"), "3");
  for (const version of ["", "0.1.x", "1.-1", "1.5.5.5.beta"]) assert.throws(() => nextVersion(version), version);
});

/** A copy of the extension and a record file that a test may change. */
async function editableCopy(run) {
  const directory = await mkdtemp(path.join(os.tmpdir(), "ulb-version-"));
  try {
    const copy = path.join(directory, "extension");
    await cp(extensionDirectory, copy, { recursive: true });
    await run(copy, path.join(directory, "extension-version.json"));
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
}

const versionOf = async (copy) => JSON.parse(await readFile(path.join(copy, "manifest.json"), "utf8")).version;

test("the digest covers every file and leaves the version out", async () => {
  await editableCopy(async (copy) => {
    const digest = await extensionDigest(copy);
    assert.equal(digest, await extensionDigest());

    const manifestFile = path.join(copy, "manifest.json");
    const manifestText = await readFile(manifestFile, "utf8");
    await writeFile(manifestFile, manifestText.replace(/"version": "[^"]*"/, '"version": "9.9.9"'));
    assert.equal(await extensionDigest(copy), digest, "the version alone");
    await writeFile(path.join(copy, ".DS_Store"), "the system's");
    assert.equal(await extensionDigest(copy), digest, "a hidden file");

    await writeFile(manifestFile, manifestText.replace('"alarms"', '"alarms", "tabs"'));
    assert.notEqual(await extensionDigest(copy), digest, "another member of the manifest");
    await writeFile(manifestFile, manifestText);

    for (const file of ["background.js", "popup.css", "icons/icon-16.png"]) {
      const original = await readFile(path.join(copy, file));
      await writeFile(path.join(copy, file), Buffer.concat([original, Buffer.from("\n")]));
      assert.notEqual(await extensionDigest(copy), digest, file);
      await writeFile(path.join(copy, file), original);
    }
    await writeFile(path.join(copy, "icons", "added.js"), "");
    assert.notEqual(await extensionDigest(copy), digest, "an added file");
  });
});

test("recording raises the version once per change", async () => {
  await editableCopy(async (copy, recordFile) => {
    const first = await versionOf(copy);

    const recorded = await recordExtensionVersion(copy, recordFile);
    assert.deepEqual(recorded, { version: nextVersion(first), isNew: true });
    assert.equal(await versionOf(copy), recorded.version);
    assert.deepEqual(await recordedVersion(recordFile), { version: recorded.version, digest: await extensionDigest(copy) });
    // Everything in the manifest but the version is as it was, formatting included.
    assert.equal(
      await readFile(path.join(copy, "manifest.json"), "utf8"),
      (await readFile(path.join(extensionDirectory, "manifest.json"), "utf8")).replace(`"version": "${first}"`, `"version": "${recorded.version}"`),
    );

    assert.deepEqual(await recordExtensionVersion(copy, recordFile), { version: recorded.version, isNew: false });

    await writeFile(path.join(copy, "popup.css"), "body { margin: 0; }\n");
    assert.deepEqual(await recordExtensionVersion(copy, recordFile), { version: nextVersion(recorded.version), isNew: true });
  });
});
