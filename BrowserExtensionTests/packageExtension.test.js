// SPDX-License-Identifier: MIT
// Chrome Web Store zip and Safari resource staging checks.

import assert from "node:assert/strict";
import { execFile, spawnSync } from "node:child_process";
import { cp, mkdir, symlink, mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { promisify } from "node:util";

import { BUNDLED_CAPTURE_BAR_SCRIPTS, CAPTURE_BAR_SCRIPTS } from "../BrowserExtension/protocol.js";
import { shouldReload } from "../BrowserExtension/updateCheck.js";
import {
  CHROME_WEB_STORE_MAX_DESCRIPTION_LENGTH,
  copyExtensionFiles,
  packageExtension,
  referencedManifestFiles,
  stripKeyForStore,
  validateArchiveEntries,
} from "../Scripts/package-extension.mjs";
import { stageSafariExtension } from "../Scripts/stage-safari-extension.mjs";
import { extensionDirectory, readManifest } from "./support.js";

const execFileAsync = promisify(execFile);

// The archive is made and read by the `zip` and `unzip` programs, which macOS and most
// Linux systems have and Windows does not. The package is made on the Mac for release,
// so the test is left out where either is missing.
const missingArchiver = ["zip", "unzip"].find((program) => spawnSync(program, ["-v"]).error);
const archiverAbsence = missingArchiver ? `\`${missingArchiver}\` is not installed` : false;

test("stripKeyForStore removes only the development key and keeps manifest fields intact", async () => {
  const rawText = await readFile(path.join(extensionDirectory, "manifest.json"), "utf8");
  const original = JSON.parse(rawText);
  assert.ok(typeof original.key === "string" && original.key.length > 0);

  const stripped = JSON.parse(stripKeyForStore(rawText));
  assert.equal("key" in stripped, false);
  const { key: _omitted, ...expected } = original;
  assert.deepEqual(stripped, expected);
});

test("stripKeyForStore enforces Chrome Web Store description length limit", () => {
  const base = {
    manifest_version: 3,
    name: "Universal Like Button",
    version: "0.1.46",
    description: "a".repeat(CHROME_WEB_STORE_MAX_DESCRIPTION_LENGTH),
  };

  assert.equal(JSON.parse(stripKeyForStore(JSON.stringify(base))).description.length, 132);
  assert.throws(
    () => stripKeyForStore(JSON.stringify({ ...base, description: "a".repeat(CHROME_WEB_STORE_MAX_DESCRIPTION_LENGTH + 1) })),
    /at most 132 characters/,
  );
  assert.throws(() => stripKeyForStore(JSON.stringify({ ...base, description: "   " })), /at most 132 characters/);
  const { description: _omitted, ...withoutDescription } = base;
  assert.throws(() => stripKeyForStore(JSON.stringify(withoutDescription)), /at most 132 characters/);
});

test("packageExtension produces a clean archive at root with no key, dotfiles, or test files", { skip: archiverAbsence }, async () => {
  const workspace = await mkdtemp(path.join(os.tmpdir(), "ulb-cws-test-"));
  try {
    const sourceCopy = path.join(workspace, "extension");
    await cp(extensionDirectory, sourceCopy, { recursive: true });
    await writeFile(path.join(sourceCopy, ".DS_Store"), "junk");
    await writeFile(path.join(sourceCopy, "private.pem"), "secret");
    await writeFile(path.join(sourceCopy, "extra.test.js"), "test()");

    const outputFile = path.join(workspace, "out", "store.zip");
    const result = await packageExtension({ sourceDirectory: sourceCopy, outputFile });
    const manifest = await readManifest();

    assert.equal(result.outputFile, outputFile);
    assert.equal(result.version, manifest.version);
    assert.ok(result.byteLength > 0);
    assert.match(result.sha256, /^[0-9a-f]{64}$/);

    const { stdout: listing } = await execFileAsync("unzip", ["-Z1", outputFile]);
    const { stdout: packagedManifestText } = await execFileAsync("unzip", ["-p", outputFile, "manifest.json"]);
    const packagedManifest = JSON.parse(packagedManifestText);
    const archivedFiles = validateArchiveEntries(listing.split(/\r?\n/), packagedManifest);

    assert.equal("key" in packagedManifest, false);
    for (const file of referencedManifestFiles(packagedManifest)) {
      assert.ok(archivedFiles.includes(file), `${file} is missing`);
    }
    assert.equal(archivedFiles.includes("private.pem"), false);
    assert.equal(archivedFiles.includes("extra.test.js"), false);
    assert.equal(archivedFiles.includes("updateCheck.js"), true);
    assert.ok(archivedFiles.includes("LICENSE"));
  } finally {
    await rm(workspace, { recursive: true, force: true });
  }
});

test("Safari stages the shared runtime verbatim apart from removing the development key", async (context) => {
  const repoDir = await mkdtemp(path.join(os.tmpdir(), "ulb-safari-test-"));
  context.after(() => rm(repoDir, { recursive: true, force: true }));
  const source = path.join(repoDir, "BrowserExtension");
  const outputDir = path.join(repoDir, "Extension.appex", "Contents", "Resources");
  await cp(extensionDirectory, source, { recursive: true });
  const expectedFiles = (await readdir(source, { recursive: true, withFileTypes: true }))
    .filter((entry) => entry.isFile() && !/^\.|\.test\.js$|\.pem$/i.test(entry.name))
    .map((entry) => path.relative(source, path.join(entry.parentPath, entry.name)))
    .filter((file) => !file.split(path.sep).some((segment) => segment.startsWith(".")))
    .sort();
  for (const file of [".hidden", "private.pem", "fixture.test.js", "icons/.hidden", "icons/private.pem", "icons/fixture.test.js"]) {
    await writeFile(path.join(source, file), "excluded");
  }
  await mkdir(path.join(outputDir, "icons", "stale-subdir"), { recursive: true });
  await writeFile(path.join(outputDir, "bundle-resource"), "keep");
  await writeFile(path.join(outputDir, "stale.js"), "old script");
  await writeFile(path.join(outputDir, "stale.css"), "old style");
  await writeFile(path.join(outputDir, "stale.html"), "<p>old</p>");
  await writeFile(path.join(outputDir, "icons", "stale-subdir", "old-icon.png"), "old icon");
  await writeFile(path.join(outputDir, "background.js"), "previous build");

  const result = await stageSafariExtension({ repoDir, outputDir });
  const actualFiles = (await readdir(outputDir, { recursive: true, withFileTypes: true }))
    .filter((entry) => entry.isFile())
    .map((entry) => path.relative(outputDir, path.join(entry.parentPath, entry.name)))
    .sort();
  assert.deepEqual(actualFiles, [...expectedFiles, "bundle-resource"].sort());
  assert.equal(result.fileCount, expectedFiles.length);
  assert.equal(result.prunedCount, 4);
  assert.equal(await readFile(path.join(outputDir, "bundle-resource"), "utf8"), "keep");
  await assert.rejects(readdir(path.join(outputDir, "icons", "stale-subdir")), { code: "ENOENT" });
  assert.ok(expectedFiles.includes("LICENSE"));
  const { key, ...manifest } = await readManifest();
  assert.ok(key);
  assert.deepEqual(JSON.parse(await readFile(path.join(outputDir, "manifest.json"), "utf8")), manifest);
  for (const file of expectedFiles.filter((file) => file !== "manifest.json")) {
    assert.deepEqual(await readFile(path.join(outputDir, file)), await readFile(path.join(source, file)), file);
  }
});

test("archive verification requires the shared capture scripts and their manifest order", async () => {
  const manifest = await readManifest();
  delete manifest.key;
  const inventory = ["manifest.json", ...await readdir(extensionDirectory),
    ...referencedManifestFiles(manifest)];
  const swapped = structuredClone(manifest);
  const captureEntry = swapped.content_scripts.find((entry) => entry.js.includes("captureBar.js"));
  assert.ok(captureEntry, "manifest must contain a static captureBar.js entry");
  const scripts = captureEntry.js;
  const firstHelper = scripts.indexOf(BUNDLED_CAPTURE_BAR_SCRIPTS[1]);
  [scripts[firstHelper], scripts[firstHelper + 1]] = [scripts[firstHelper + 1], scripts[firstHelper]];
  assert.throws(() => validateArchiveEntries(inventory, swapped), /protocol inventory in order/);

  // Registration and shortcuts still need all helpers (including product and reading)
  // even when omitted from static entries or with no static capture entries at all.
  const dynamicOnly = { ...manifest, content_scripts: [] };
  for (const helper of [CAPTURE_BAR_SCRIPTS[1], "captureProduct.js", "captureReading.js"]) {
    assert.throws(() => validateArchiveEntries(inventory.filter((file) => file !== helper), dynamicOnly),
      { message: `missing required file in archive: ${helper}` });
  }
});

test("unpacked packaging preserves the manifest key, license and nested runtime assets", async (context) => {
  const directory = await mkdtemp(path.join(os.tmpdir(), "ulb-unpacked-package-"));
  context.after(() => rm(directory, { recursive: true, force: true }));
  const source = path.join(directory, "source");
  const output = path.join(directory, "output");
  await mkdir(path.join(source, "nested"), { recursive: true });
  await mkdir(output);
  const manifest = await readManifest();
  await writeFile(path.join(source, "manifest.json"), JSON.stringify(manifest));
  await writeFile(path.join(source, "LICENSE"), "MIT");
  for (const name of ["runtime.js", ".hidden", "fixture.test.js", "private.pem"]) {
    await writeFile(path.join(source, "nested", name), name);
  }
  await copyExtensionFiles(source, output);
  assert.deepEqual(JSON.parse(await readFile(path.join(output, "manifest.json"), "utf8")), manifest);
  assert.equal(await readFile(path.join(output, "LICENSE"), "utf8"), "MIT");
  assert.equal(await readFile(path.join(output, "nested", "runtime.js"), "utf8"), "runtime.js");
  for (const name of [".hidden", "fixture.test.js", "private.pem"]) {
    await assert.rejects(readFile(path.join(output, "nested", name)), { code: "ENOENT" });
  }
});

test("store installs never attempt unpacked self-reload", async () => {
  const manifest = await readManifest();
  const newerManifest = JSON.stringify({ ...manifest, version: "9.9.9" });
  assert.equal(
    shouldReload({
      installType: "normal",
      loadedVersion: manifest.version,
      manifestText: newerManifest,
      savesInFlight: 0,
      popupIsOpen: false,
    }),
    false,
  );
});

test("extension staging rejects linked assets and preserves an existing output", async context => {
  const directory = await mkdtemp(path.join(os.tmpdir(), "ulb-package-"));
  context.after(() => rm(directory, { recursive: true, force: true }));
  const sourceDirectory = path.join(directory, "source");
  const outputFile = path.join(directory, "output.zip");
  await cp(extensionDirectory, sourceDirectory, { recursive: true });
  await writeFile(outputFile, "original");
  await symlink(outputFile, path.join(sourceDirectory, "linked.js"));
  await assert.rejects(packageExtension({ sourceDirectory, outputFile }), /symlink/);
  assert.equal(await readFile(outputFile, "utf8"), "original");
});

test("archive entry names and version components cannot traverse directories", async () => {
  const manifest = await readManifest();
  delete manifest.key;
  for (const name of ["../a", "icons/../../a", "icons\\..\\a", "-r", "a\nb"]) {
    assert.throws(() => validateArchiveEntries([name], manifest), /entry/);
  }
  assert.throws(() => stripKeyForStore(JSON.stringify({ ...manifest, version: "../dev" })), /version/);
});
