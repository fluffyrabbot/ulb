// SPDX-License-Identifier: MIT
// What the scripts read of the project: where the repository is, what `project.yml`
// says of the application, and whether an address or a key of an update is well formed.

import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { mkdir, mkdtemp, readFile, rename, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);

export const REPOSITORY_DIRECTORY = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");

// A YAML scalar written in either kind of quotes or bare; a bare one ends where a comment begins.
const YAML_SCALAR_VALUE = String.raw`(?:"([^"\r\n]*)"|'([^'\r\n]*)'|([^\s#"'][^#\r\n]*?))[ \t]*(?:#.*)?$`;

/** Reads the raw scalar value for `key` from `projectYamlText`, or `undefined` when absent. */
export function parseProjectSetting(projectYamlText, key) {
  const match = new RegExp(`^[ \\t]*${key}:[ \\t]*${YAML_SCALAR_VALUE}`, "m").exec(projectYamlText);
  return (match?.[1] ?? match?.[2] ?? match?.[3])?.trim();
}

/** Reads every raw scalar value declared for `key` across `projectYamlText`. */
export function parseAllProjectSettings(projectYamlText, key) {
  const pattern = new RegExp(`^[ \\t]*${key}:[ \\t]*${YAML_SCALAR_VALUE}`, "gm");
  const values = [];
  let match;
  while ((match = pattern.exec(projectYamlText)) !== null) {
    const value = (match[1] ?? match[2] ?? match[3])?.trim();
    if (value !== undefined) values.push(value);
  }
  return values;
}

/** Returns `true` when `projectYamlText` declares a build setting or property named `key`. */
export function hasProjectSetting(projectYamlText, key) {
  return new RegExp(`^[ \\t]*${key}:[ \\t]*(?:#.*)?$|^[ \\t]*${key}:[ \\t]*${YAML_SCALAR_VALUE}`, "m").test(
    projectYamlText,
  );
}

/**
 * Parses version, build, minimum macOS version, product name, bundle ID, and the Sparkle
 * public key (`SPARKLE_PUBLIC_ED_KEY`) from `project.yml`, verifying that all targets in
 * `project.yml` agree on version and build number.
 */
export function parseProjectMetadata(projectYamlText) {
  const valueOf = (key) => parseProjectSetting(projectYamlText, key);
  const versions = parseAllProjectSettings(projectYamlText, "CFBundleShortVersionString");
  const builds = parseAllProjectSettings(projectYamlText, "CFBundleVersion");
  const version = versions[0];
  const build = builds[0];
  const minimumSystemVersion = valueOf(String.raw`deploymentTarget:[ \t]*\r?\n[ \t]*macOS`);
  const productName = valueOf("PRODUCT_NAME");
  const bundleIdentifier = valueOf("PRODUCT_BUNDLE_IDENTIFIER");
  const sparklePublicEdKey = valueOf("SPARKLE_PUBLIC_ED_KEY");

  assert.ok(version, "Could not read CFBundleShortVersionString from project.yml");
  assert.equal(
    new Set(versions).size,
    1,
    `CFBundleShortVersionString differs across targets in project.yml (${versions.join(", ")})`,
  );
  assert.ok(build, "Could not read CFBundleVersion from project.yml");
  assert.equal(
    new Set(builds).size,
    1,
    `CFBundleVersion differs across targets in project.yml (${builds.join(", ")})`,
  );
  assert.ok(minimumSystemVersion, "Could not read deploymentTarget.macOS from project.yml");
  assert.ok(productName, "Could not read PRODUCT_NAME from project.yml");
  assert.ok(bundleIdentifier, "Could not read PRODUCT_BUNDLE_IDENTIFIER from project.yml");
  assert.ok(
    isValidPublicEdKey(sparklePublicEdKey),
    "Could not read SPARKLE_PUBLIC_ED_KEY from project.yml as a base64-encoded 32-byte Ed25519 public key",
  );

  return { version, build, minimumSystemVersion, productName, bundleIdentifier, sparklePublicEdKey };
}

/**
 * Returns the `PRODUCT_NAME` of an embedded macOS Safari Web Extension target declared in
 * `projectYamlText`, or `null` when the project defines no Safari Web Extension target.
 */
export function parseSafariExtensionProductName(projectYamlText) {
  const marker = /^[ \t]*NSExtensionPointIdentifier:[ \t]*["']?com\.apple\.Safari\.web-extension["']?[ \t]*(?:#.*)?$/m.exec(
    projectYamlText,
  );
  if (!marker) return null;
  const boundaryPattern = /^[ ]{0,2}[^\s#][^:\r\n]*:[ \t]*(?:#.*)?$/gm;
  let start = 0;
  let end = projectYamlText.length;
  let match;
  while ((match = boundaryPattern.exec(projectYamlText)) !== null) {
    if (match.index < marker.index) {
      start = match.index;
    } else if (match.index > marker.index) {
      end = match.index;
      break;
    }
  }
  const section = projectYamlText.slice(start, end);
  const name = parseProjectSetting(section, "PRODUCT_NAME");
  assert.ok(name, "Could not read PRODUCT_NAME for Safari Web Extension target in project.yml");
  return name;
}

/** Reads the Safari Web Extension `PRODUCT_NAME` from `project.yml`, or `null` when absent. */
export async function readSafariExtensionProductName(repositoryDirectory = REPOSITORY_DIRECTORY) {
  const projectYaml = await readFile(path.join(repositoryDirectory, "project.yml"), "utf8");
  return parseSafariExtensionProductName(projectYaml);
}

/** Reads and parses `project.yml` metadata from `repositoryDirectory`. */
export async function readProjectMetadata(repositoryDirectory = REPOSITORY_DIRECTORY) {
  const projectYaml = await readFile(path.join(repositoryDirectory, "project.yml"), "utf8");
  return parseProjectMetadata(projectYaml);
}

/** Extracts a string value for `key` from `plistPath` via `plutil`. */
export async function readPlistString(plistPath, key, { optional = false } = {}) {
  try {
    const { stdout } = await execFileAsync("plutil", ["-extract", key, "raw", "-o", "-", plistPath]);
    return stdout.trim();
  } catch (error) {
    if (optional) return null;
    throw error;
  }
}

/** Atomically writes `content` to `outputPath` via a sibling temporary directory and `rename`. */
export async function writeFileAtomically(outputPath, content, { prefix = ".tmp-", encoding = "utf8" } = {}) {
  const parent = path.dirname(outputPath);
  await mkdir(parent, { recursive: true });
  const staging = await mkdtemp(path.join(parent, prefix));
  try {
    const stagedFile = path.join(staging, path.basename(outputPath));
    await writeFile(stagedFile, content, { encoding, flag: "wx" });
    await rename(stagedFile, outputPath);
  } finally {
    await rm(staging, { recursive: true, force: true });
  }
}

/** Reads release metadata from the built bundle and rejects an out-of-date build. */
export async function readBuiltAppMetadata(appPath, projectMetadata) {
  const plist = path.join(appPath, "Contents", "Info.plist");
  const fields = [
    ["version", "CFBundleShortVersionString"],
    ["build", "CFBundleVersion"],
    ["bundleIdentifier", "CFBundleIdentifier"],
    ["minimumSystemVersion", "LSMinimumSystemVersion"],
    ["sparklePublicEdKey", "SUPublicEDKey"],
  ];
  const entries = await Promise.all(fields.map(async ([field, key]) => [field, key, await readPlistString(plist, key)]));
  const mismatches = entries.filter(([field, , value]) => value !== projectMetadata[field]);
  assert.ok(mismatches.length === 0,
    `Built application's Info.plist disagrees with project.yml for ${mismatches.map(([, key]) => key).join(", ")}; rebuild the application`);
  return Object.fromEntries(entries.map(([field, , value]) => [field, value]));
}

/** Verifies an embedded Safari Web Extension bundle exists and matches `projectMetadata` version/build. */
export async function readBuiltSafariExtensionMetadata(appPath, safariExtensionName, projectMetadata) {
  const appexPath = path.join(appPath, "Contents", "PlugIns", `${safariExtensionName}.appex`);
  const plist = path.join(appexPath, "Contents", "Info.plist");
  const fields = [
    ["version", "CFBundleShortVersionString"],
    ["build", "CFBundleVersion"],
  ];
  let entries;
  try {
    entries = await Promise.all(fields.map(async ([field, key]) => [field, key, await readPlistString(plist, key)]));
  } catch {
    throw new Error(`Expected embedded Safari Web Extension Info.plist missing or unreadable: ${plist}`);
  }
  const mismatches = entries.filter(([field, , value]) => value !== projectMetadata[field]);
  assert.ok(
    mismatches.length === 0,
    `Embedded Safari extension's Info.plist disagrees with project.yml for ${mismatches.map(([, key]) => key).join(", ")}; rebuild the application`,
  );
  return Object.fromEntries(entries.map(([field, , value]) => [field, value]));
}

/** Reads `project.yml` from `repositoryDirectory` and reports whether `ULB_LICENSE_PUBLIC_KEY` is defined. */
export async function readLicenseKeySetting(repositoryDirectory = REPOSITORY_DIRECTORY) {
  const projectYaml = await readFile(path.join(repositoryDirectory, "project.yml"), "utf8");
  return {
    defined: hasProjectSetting(projectYaml, "ULB_LICENSE_PUBLIC_KEY"),
    value: parseProjectSetting(projectYaml, "ULB_LICENSE_PUBLIC_KEY") ?? "",
  };
}

/** Returns true when `identifier` matches Chromium's 32-character lowercase `[a-p]` extension ID format. */
export function isValidExtensionIdentifier(identifier) {
  return typeof identifier === "string" && /^[a-p]{32}$/.test(identifier.trim());
}

/** Extracts `BrowserIntegration.storeExtensionIdentifier` (`string` or `null`) from `BrowserIntegration.swift`. */
export function parseStoreExtensionIdentifier(browserIntegrationSwiftText) {
  const match =
    /^[ \t]*(?:(?:package|public|internal|private|fileprivate)[ \t]+)?static[ \t]+let[ \t]+storeExtensionIdentifier\b[^=\r\n]*=[ \t]*(?:(nil)|"([^"\r\n]*)")[ \t]*(?:\/\/.*)?$/m.exec(
      browserIntegrationSwiftText,
    );
  if (!match) {
    throw new Error("Could not find storeExtensionIdentifier declaration in BrowserIntegration.swift");
  }
  if (match[1] === "nil") return null;
  return match[2].trim();
}

/** Reads `BrowserIntegration.storeExtensionIdentifier` from `repositoryDirectory`. */
export async function readStoreExtensionIdentifier(repositoryDirectory = REPOSITORY_DIRECTORY) {
  const sourcePath = path.join(repositoryDirectory, "Sources", "LikeButtonHost", "Host", "BrowserIntegration.swift");
  const swiftText = await readFile(sourcePath, "utf8");
  return parseStoreExtensionIdentifier(swiftText);
}

/** Asserts that `rawUrl` is a well-formed `https://` URL with a non-empty host. */
export function assertValidHttpsUrl(rawUrl, fieldName) {
  let parsed;
  try {
    parsed = new URL(String(rawUrl ?? "").trim());
  } catch {
    throw new Error(`${fieldName} must be a valid https:// URL: ${rawUrl}`);
  }
  if (parsed.protocol !== "https:" || !parsed.hostname) {
    throw new Error(`${fieldName} must be an https:// URL with a non-empty host: ${rawUrl}`);
  }
  return parsed.href;
}

/** Returns true when `value` is strict canonical base64 encoding of `expectedByteLength` raw bytes. */
export function isValidBase64ByteLength(value, expectedByteLength) {
  if (typeof value !== "string") return false;
  const trimmed = value.trim();
  if (!trimmed || trimmed.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(trimmed)) return false;
  const decoded = Buffer.from(trimmed, "base64");
  return decoded.length === expectedByteLength && decoded.toString("base64") === trimmed;
}

/** Returns true when `value` is a base64-encoded 32-byte Ed25519 public key. */
export function isValidPublicEdKey(value) {
  return isValidBase64ByteLength(value, 32);
}

/** Returns true when `value` is a base64-encoded 64-byte Ed25519 signature. */
export function isValidEdSignature(value) {
  return isValidBase64ByteLength(value, 64);
}
