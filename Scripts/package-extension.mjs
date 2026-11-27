// SPDX-License-Identifier: MIT
// Packages BrowserExtension/ into a Chrome Web Store zip with the development "key"
// field removed, and validates the generated archive's entries and manifest.
// Usage: node Scripts/package-extension.mjs [--output <zip-path>]

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { execFile } from "node:child_process";
import { cp, mkdir, mkdtemp, readFile, readdir, rm, stat, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { promisify } from "node:util";

import { parseCommandLineOptions } from "./lib/commandLine.mjs";
import { REPOSITORY_DIRECTORY } from "./lib/projectMetadata.mjs";

const execFileAsync = promisify(execFile);

export { REPOSITORY_DIRECTORY };
export const DEFAULT_SOURCE_DIRECTORY = path.join(REPOSITORY_DIRECTORY, "BrowserExtension");
export const CHROME_WEB_STORE_MAX_DESCRIPTION_LENGTH = 132;

/**
 * Parses `manifest.json`, verifies required MV3 fields, removes the pinned
 * development `"key"` (which Chrome Web Store rejects), and returns formatted JSON.
 */
export function stripKeyForStore(manifestText) {
  const manifest = JSON.parse(manifestText);
  assert.equal(manifest.manifest_version, 3, "manifest_version must be 3");
  assert.ok(typeof manifest.name === "string" && manifest.name.trim().length > 0, "manifest must have a name");
  assert.ok(typeof manifest.version === "string" && manifest.version.trim().length > 0, "manifest must have a version");
  assert.ok(
    typeof manifest.description === "string" &&
      manifest.description.trim().length > 0 &&
      manifest.description.length <= CHROME_WEB_STORE_MAX_DESCRIPTION_LENGTH,
    `manifest description must be a non-empty string of at most ${CHROME_WEB_STORE_MAX_DESCRIPTION_LENGTH} characters (got ${typeof manifest.description === "string" ? manifest.description.length : typeof manifest.description})`,
  );
  delete manifest.key;
  return `${JSON.stringify(manifest, null, 2)}\n`;
}

/** Collects every relative file path declared in a parsed MV3 manifest. */
export function referencedManifestFiles(manifest) {
  const files = new Set();
  const add = (value) => {
    if (typeof value === "string" && value.length > 0) files.add(value);
  };
  add(manifest.background?.service_worker);
  add(manifest.action?.default_popup);
  if (typeof manifest.action?.default_icon === "string") add(manifest.action.default_icon);
  else if (manifest.action?.default_icon && typeof manifest.action.default_icon === "object") {
    for (const icon of Object.values(manifest.action.default_icon)) add(icon);
  }
  if (manifest.icons && typeof manifest.icons === "object") {
    for (const icon of Object.values(manifest.icons)) add(icon);
  }
  for (const script of manifest.content_scripts ?? []) {
    for (const file of script.js ?? []) add(file);
    for (const file of script.css ?? []) add(file);
  }
  return [...files].sort();
}

/** Runtime modules and pages loaded via ES imports or HTML outside `manifest.json`. */
const REQUIRED_RUNTIME_FILES = [
  "captureBar.js",
  "captureDetectors.js",
  "hostClient.js",
  "imageBehindLink.js",
  "pageCopy.js",
  "popup.css",
  "popup.js",
  "protocol.js",
  "seenCount.js",
  "siteScriptCommon.js",
  "updateCheck.js",
  "welcome.css",
  "welcome.html",
  "welcome.js",
  "xMedia.js",
];

/** Validates zip archive entry paths and checks that every manifest and runtime asset is included. */
export function validateArchiveEntries(entries, storeManifest) {
  assert.equal("key" in storeManifest, false, 'store manifest must not include "key"');

  const files = new Set();
  for (const rawEntry of entries) {
    const entry = rawEntry.trim();
    if (!entry) continue;
    assert.ok(!entry.startsWith("__MACOSX/") && entry !== "__MACOSX", `unexpected __MACOSX entry: ${entry}`);
    const segments = entry.replace(/\/$/, "").split("/");
    for (const segment of segments) {
      assert.ok(segment && segment !== "." && !segment.startsWith("."), `unexpected dot/relative entry: ${entry}`);
    }
    assert.ok(!entry.endsWith(".pem"), `unexpected key file in archive: ${entry}`);
    assert.ok(!entry.endsWith(".test.js"), `unexpected test file in archive: ${entry}`);
    if (!entry.endsWith("/")) files.add(entry);
  }

  assert.ok(files.has("manifest.json"), "manifest.json must be at archive root");
  for (const file of [...referencedManifestFiles(storeManifest), ...REQUIRED_RUNTIME_FILES]) {
    assert.ok(files.has(file), `missing required file in archive: ${file}`);
  }
  return [...files].sort();
}

async function copyExtensionFiles(sourceDirectory, destinationDirectory) {
  for (const entry of await readdir(sourceDirectory, { withFileTypes: true })) {
    if (entry.name.startsWith(".") || entry.name === "__MACOSX") continue;
    const sourcePath = path.join(sourceDirectory, entry.name);
    const destinationPath = path.join(destinationDirectory, entry.name);
    if (entry.isDirectory()) {
      await mkdir(destinationPath, { recursive: true });
      await copyExtensionFiles(sourcePath, destinationPath);
    } else if (entry.isFile()) {
      if (entry.name.endsWith(".pem") || entry.name.endsWith(".test.js")) continue;
      await cp(sourcePath, destinationPath);
    }
  }
}

/**
 * Stages `sourceDirectory`, strips `"key"` from `manifest.json`, writes a zip at
 * `outputFile`, and validates the resulting zip with `unzip`.
 */
export async function packageExtension({
  sourceDirectory = DEFAULT_SOURCE_DIRECTORY,
  outputFile,
} = {}) {
  const manifestText = await readFile(path.join(sourceDirectory, "manifest.json"), "utf8");
  const storeManifestText = stripKeyForStore(manifestText);
  const storeManifest = JSON.parse(storeManifestText);

  const resolvedOutput = path.resolve(
    outputFile ??
      path.join(
        REPOSITORY_DIRECTORY,
        "build",
        "cws",
        `universal-like-button-extension-${storeManifest.version}.zip`,
      ),
  );

  const stagingDirectory = await mkdtemp(path.join(os.tmpdir(), "ulb-cws-"));
  try {
    await copyExtensionFiles(sourceDirectory, stagingDirectory);
    await writeFile(path.join(stagingDirectory, "manifest.json"), storeManifestText, "utf8");

    await mkdir(path.dirname(resolvedOutput), { recursive: true });
    await rm(resolvedOutput, { force: true });

    const topLevelEntries = (await readdir(stagingDirectory)).sort();
    await execFileAsync("zip", ["-q", "-X", "-r", resolvedOutput, ...topLevelEntries], {
      cwd: stagingDirectory,
    });

    const { stdout: listing } = await execFileAsync("unzip", ["-Z1", resolvedOutput]);
    const { stdout: packagedManifestText } = await execFileAsync("unzip", ["-p", resolvedOutput, "manifest.json"]);
    const packagedManifest = JSON.parse(packagedManifestText);
    assert.equal(packagedManifest.version, storeManifest.version, "packaged manifest version mismatch");

    const archiveFiles = validateArchiveEntries(listing.split(/\r?\n/), packagedManifest);
    const archiveBytes = await readFile(resolvedOutput);
    const { size: byteLength } = await stat(resolvedOutput);
    const sha256 = createHash("sha256").update(archiveBytes).digest("hex");

    return {
      outputFile: resolvedOutput,
      version: packagedManifest.version,
      fileCount: archiveFiles.length,
      byteLength,
      sha256,
    };
  } finally {
    await rm(stagingDirectory, { recursive: true, force: true });
  }
}

export const COMMAND_LINE_OPTIONS = {
  output: { type: "string", key: "outputFile" },
};

export const USAGE = "Usage: node Scripts/package-extension.mjs [--output <zip-path>]";

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  const result = await packageExtension(parseCommandLineOptions(process.argv.slice(2), COMMAND_LINE_OPTIONS, USAGE));
  console.log(
    `Packaged v${result.version} (${result.fileCount} files, ${result.byteLength} bytes)\n` +
      `  file: ${result.outputFile}\n` +
      `  sha256: ${result.sha256}`,
  );
}
