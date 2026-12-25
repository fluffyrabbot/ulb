// SPDX-License-Identifier: MIT
// Stages the shared Web Extension runtime in an Xcode extension's Resources directory.

import assert from "node:assert/strict";
import { lstat, mkdir, mkdtemp, readdir, readFile, rename, rm, rmdir, writeFile } from "node:fs/promises";
import path from "node:path";
import { pathToFileURL } from "node:url";

import {
  REPOSITORY_DIRECTORY,
  copyExtensionFiles,
  packagePath,
  parsePackagingOptions,
  stripKeyForStore,
  validateArchiveEntries,
} from "./package-extension.mjs";

const PRESERVED_RESOURCE_FILES = new Set(["PrivacyInfo.xcprivacy", "Assets.car"]);
const PRESERVED_RESOURCE_EXTENSIONS = [".lproj", ".strings", ".xcstrings", ".storyboardc", ".nib", ".momd"];

function isPreservedXcodeResource(relativePosixPath) {
  const segments = relativePosixPath.split("/");
  if (segments.length === 1 && PRESERVED_RESOURCE_FILES.has(segments[0])) return true;
  if (segments.some((segment) => segment.endsWith(".lproj") || segment.endsWith(".storyboardc") || segment.endsWith(".momd"))) {
    return true;
  }
  const base = segments[segments.length - 1];
  return PRESERVED_RESOURCE_EXTENSIONS.some((ext) => base.endsWith(ext));
}

async function pruneStaleFiles(rootDir, expectedFiles) {
  const expected = new Set(expectedFiles.map((file) => file.split(path.sep).join("/")));
  let prunedCount = 0;

  async function walk(directory) {
    let entries;
    try {
      entries = await readdir(directory, { withFileTypes: true });
    } catch (error) {
      if (error.code === "ENOENT") return;
      throw error;
    }
    for (const entry of entries) {
      const fullPath = path.join(directory, entry.name);
      const rel = path.relative(rootDir, fullPath).split(path.sep).join("/");
      if (isPreservedXcodeResource(rel)) continue;
      if (entry.isDirectory() && !entry.isSymbolicLink()) {
        await walk(fullPath);
        const remaining = await readdir(fullPath);
        if (remaining.length === 0) await rmdir(fullPath);
      } else if (!expected.has(rel)) {
        await rm(fullPath, { force: true });
        prunedCount += 1;
      }
    }
  }

  await walk(rootDir);
  return prunedCount;
}

export async function stageSafariExtension({ repoDir = REPOSITORY_DIRECTORY, outputDir } = {}) {
  const source = await packagePath(path.join(repoDir, "BrowserExtension"));
  const output = await packagePath(outputDir);
  assert.ok((await lstat(source)).isDirectory(), "expected extension directory");
  const relative = path.relative(source, output);
  assert.ok(
    relative.startsWith(".." + path.sep) || path.isAbsolute(relative),
    "output must be outside extension source",
  );

  await mkdir(path.dirname(output), { recursive: true });
  const staging = await mkdtemp(path.join(path.dirname(output), ".safari-extension-"));
  try {
    const files = await copyExtensionFiles(source, staging);
    const manifestPath = path.join(staging, "manifest.json");
    const manifestText = stripKeyForStore(await readFile(manifestPath, "utf8"));
    const inventory = validateArchiveEntries(files, JSON.parse(manifestText));
    await writeFile(manifestPath, manifestText);

    // Xcode can already have populated Resources. Validate paths before updating its assets.
    const destinations = await Promise.all(inventory.map((file) => packagePath(path.join(output, file))));
    for (const [index, file] of inventory.entries()) {
      const destination = destinations[index];
      await mkdir(path.dirname(destination), { recursive: true });
      await rename(path.join(staging, file), destination);
    }
    const prunedCount = await pruneStaleFiles(output, inventory);
    return { outputDir: output, fileCount: inventory.length, prunedCount };
  } finally {
    await rm(staging, { recursive: true, force: true });
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  const usage = "Usage: node Scripts/stage-safari-extension.mjs --output <dir>";
  const options = parsePackagingOptions(process.argv.slice(2), { output: { type: "string", key: "outputDir" } }, usage);
  assert.ok(options.outputDir, usage);
  const { outputDir, fileCount } = await stageSafariExtension(options);
  console.log(`Staged ${fileCount} Safari Web Extension files in ${outputDir}`);
}
