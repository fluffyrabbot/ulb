// SPDX-License-Identifier: MIT
// Copies the Tabler icon font and a catalog of its outline icons into the application.
//
// Usage:
//   node Scripts/import-tabler-icons.mjs <@tabler/icons package directory> <@tabler/icons-webfont package directory>
//
// Both directories are unpacked npm packages of the same version, for example from
// `npm pack @tabler/icons @tabler/icons-webfont`. The catalog lists, for each outline
// icon, its name, its code point in the font, its category and its tags.

import { copyFile, lstat, mkdir, mkdtemp, readFile, rename, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import { pathToFileURL } from "node:url";

import { REPOSITORY_DIRECTORY } from "./lib/projectMetadata.mjs";

export const DEFAULT_TABLER_DESTINATION = path.join(
  REPOSITORY_DIRECTORY,
  "Sources",
  "LikeButtonCore",
  "Resources",
  "TablerIcons",
);

/** Builds sorted `[name, codePoint, category, tags]` entries for every outline Tabler icon. */
export function buildTablerCatalog(iconsObject) {
  const catalog = [];
  const names = Object.keys(iconsObject).sort((left, right) => (left < right ? -1 : left > right ? 1 : 0));
  for (const name of names) {
    const icon = iconsObject[name];
    const outline = icon?.styles?.outline;
    if (!outline) continue;
    const tags = Array.isArray(icon.tags) ? icon.tags.map((tag) => String(tag)).join(" ") : "";
    // An icon whose place in the font is not given cannot be drawn: it is refused here,
    // not listed with no code point.
    if (typeof outline.unicode !== "string" || !/^[0-9A-Fa-f]+$/.test(outline.unicode)) {
      throw new Error(`${name}: no code point`);
    }
    catalog.push([name, Number.parseInt(outline.unicode, 16), icon.category ?? "", tags]);
  }
  return catalog;
}

/** Imports Tabler catalog JSON, font TTF, and LICENSE into `destinationDirectory`. */
export async function importTablerIcons({
  iconsPackageDirectory,
  webfontPackageDirectory,
  destinationDirectory = DEFAULT_TABLER_DESTINATION,
}) {
  if (!iconsPackageDirectory || !webfontPackageDirectory) {
    throw new Error(
      "Usage: node Scripts/import-tabler-icons.mjs <@tabler/icons package directory> <@tabler/icons-webfont package directory>",
    );
  }
  const [iconsText, packageText, webfontPackageText] = await Promise.all([
    readFile(path.join(iconsPackageDirectory, "icons.json"), "utf8"),
    readFile(path.join(iconsPackageDirectory, "package.json"), "utf8"),
    readFile(path.join(webfontPackageDirectory, "package.json"), "utf8"),
  ]);
  const icons = JSON.parse(iconsText);
  const { version } = JSON.parse(packageText);
  const { version: webfontVersion } = JSON.parse(webfontPackageText);
  if (typeof version !== "string" || !version.trim() || version !== webfontVersion) {
    throw new Error(`Tabler catalog version ${version} does not match webfont package version ${webfontVersion}`);
  }
  const catalog = buildTablerCatalog(icons);

  await mkdir(destinationDirectory, { recursive: true });
  const stage = await mkdtemp(path.join(destinationDirectory, ".tabler-"));
  const replaced = [];
  let keepBackups = false;
  try {
    // Finish the entire import before replacing anything a reader can see.
    await writeFile(path.join(stage, "tabler-icons.json"), JSON.stringify({ version, icons: catalog }), "utf8");
    await copyFile(path.join(webfontPackageDirectory, "dist", "fonts", "tabler-icons.ttf"), path.join(stage, "tabler-icons.ttf"));
    await copyFile(path.join(webfontPackageDirectory, "LICENSE"), path.join(stage, "LICENSE"));

    // The importer has one writer. Each rename is atomic, the three together
    // are not. Keep the previous bytes until every replacement succeeds.
    for (const name of ["tabler-icons.json", "tabler-icons.ttf", "LICENSE"]) {
      const target = path.join(destinationDirectory, name);
      const previous = await lstat(target).catch(error => {
        if (error.code !== "ENOENT") throw error;
      });
      if (previous && !previous.isFile()) throw new Error(`Expected a regular file at ${target}`);
      const backup = previous && path.join(stage, name + ".old");
      if (backup) await copyFile(target, backup);
      await rename(path.join(stage, name), target);
      replaced.push({ target, backup });
    }
  } catch (error) {
    const failures = [error];
    for (const { target, backup } of replaced.reverse()) {
      try {
        if (backup) await rename(backup, target);
        else await rm(target, { force: true });
      } catch (restoreError) {
        failures.push(restoreError);
      }
    }
    if (failures.length > 1) {
      keepBackups = true;
      throw new AggregateError(failures, `Icon update and rollback failed. Recover the previous files from ${stage}`);
    }
    throw error;
  } finally {
    if (!keepBackups) await rm(stage, { recursive: true, force: true });
  }
  return { version, count: catalog.length };
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  const [iconsPackageDirectory, webfontPackageDirectory] = process.argv.slice(2);
  const result = await importTablerIcons({ iconsPackageDirectory, webfontPackageDirectory });
  console.log(`Tabler Icons ${result.version}: ${result.count} outline icons`);
}
