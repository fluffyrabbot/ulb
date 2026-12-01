// The tie between the extension's version and its files. An unpacked copy reloads itself
// when the version on disk changes (see BrowserExtension/updateCheck.js), so the version
// must change whenever a file does. The record file holds the version and a digest of
// the files it was given to; a test fails while the two disagree with the directory.

import { createHash } from "node:crypto";
import { readFile, readdir, writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { extensionDirectory } from "../TestSupport/index.mjs";

export const recordFile = path.join(path.dirname(fileURLToPath(import.meta.url)), "extension-version.json");
export const RECORD_COMMAND = "npm --prefix BrowserExtensionTests run record-extension-version";

const versionMember = /"version"\s*:\s*"[^"]*"/;

/** The paths of every file under a directory, relative to it, sorted. Hidden files are the system's, not the extension's. */
async function filesIn(directory, prefix = "") {
  const paths = [];
  for (const entry of await readdir(path.join(directory, prefix), { withFileTypes: true })) {
    if (entry.name.startsWith(".")) continue;
    const relative = prefix ? `${prefix}/${entry.name}` : entry.name;
    if (entry.isDirectory()) paths.push(...(await filesIn(directory, relative)));
    else paths.push(relative);
  }
  return paths.sort();
}

/** A digest of every file of the extension, with the manifest's version left out. */
export async function extensionDigest(directory = extensionDirectory) {
  const hash = createHash("sha256");
  for (const relative of await filesIn(directory)) {
    let content = await readFile(path.join(directory, relative));
    if (relative === "manifest.json") content = Buffer.from(content.toString("utf8").replace(versionMember, '"version": ""'));
    hash.update(`${relative}\0${content.length}\0`).update(content);
  }
  return hash.digest("hex");
}

/** The recorded version and digest, or null when nothing has been recorded. */
export async function recordedVersion(file = recordFile) {
  try {
    return JSON.parse(await readFile(file, "utf8"));
  } catch (error) {
    if (error.code === "ENOENT") return null;
    throw error;
  }
}

/** The version after the given one: its last number raised by one. */
export function nextVersion(version) {
  // A browser accepts one to four numbers.
  if (!/^\d+(\.\d+){0,3}$/.test(version)) throw new Error(`"${version}" is not a version of dot-separated numbers.`);
  const numbers = version.split(".").map(Number);
  numbers[numbers.length - 1] += 1;
  return numbers.join(".");
}

/**
 * Gives the files as they are now a version: the recorded one when they have not changed
 * since, otherwise the next one, written to the manifest and the record. Returns the
 * version and whether it is new.
 */
export async function recordExtensionVersion(directory = extensionDirectory, file = recordFile) {
  const manifestFile = path.join(directory, "manifest.json");
  const manifestText = await readFile(manifestFile, "utf8");
  const version = JSON.parse(manifestText).version;
  const digest = await extensionDigest(directory);
  const record = await recordedVersion(file);
  if (record && record.digest === digest && record.version === version) return { version, isNew: false };

  const raised = nextVersion(version);
  if (!versionMember.test(manifestText)) throw new Error("The manifest has no version to raise.");
  await writeFile(manifestFile, manifestText.replace(versionMember, `"version": "${raised}"`));
  await writeFile(file, `${JSON.stringify({ version: raised, digest }, null, 2)}\n`);
  return { version: raised, isNew: true };
}
