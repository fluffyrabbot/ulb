// SPDX-License-Identifier: MIT
// Stages the shared Web Extension runtime in an Xcode extension's Resources directory.

import assert from "node:assert/strict";
import { lstat, mkdir, mkdtemp, readFile, rename, rm, writeFile } from "node:fs/promises";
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
    return { outputDir: output, fileCount: inventory.length };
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
