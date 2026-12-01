// SPDX-License-Identifier: MIT
// What the scripts read of the project: where the repository is, what `project.yml`
// says of the application, and whether an address or a key of an update is well formed.

import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { readFile } from "node:fs/promises";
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

/** Returns `true` when `projectYamlText` declares a build setting or property named `key`. */
export function hasProjectSetting(projectYamlText, key) {
  return new RegExp(`^[ \\t]*${key}:[ \\t]*(?:#.*)?$|^[ \\t]*${key}:[ \\t]*${YAML_SCALAR_VALUE}`, "m").test(
    projectYamlText,
  );
}

/**
 * Parses version, build, minimum macOS version, product name, bundle ID, and the Sparkle
 * public key (`SPARKLE_PUBLIC_ED_KEY`) from `project.yml`.
 */
export function parseProjectMetadata(projectYamlText) {
  const valueOf = (key) => parseProjectSetting(projectYamlText, key);
  const version = valueOf("CFBundleShortVersionString");
  const build = valueOf("CFBundleVersion");
  const minimumSystemVersion = valueOf(String.raw`deploymentTarget:[ \t]*\r?\n[ \t]*macOS`);
  const productName = valueOf("PRODUCT_NAME");
  const bundleIdentifier = valueOf("PRODUCT_BUNDLE_IDENTIFIER");
  const sparklePublicEdKey = valueOf("SPARKLE_PUBLIC_ED_KEY");

  assert.ok(version, "Could not read CFBundleShortVersionString from project.yml");
  assert.ok(build, "Could not read CFBundleVersion from project.yml");
  assert.ok(minimumSystemVersion, "Could not read deploymentTarget.macOS from project.yml");
  assert.ok(productName, "Could not read PRODUCT_NAME from project.yml");
  assert.ok(bundleIdentifier, "Could not read PRODUCT_BUNDLE_IDENTIFIER from project.yml");
  assert.ok(
    isValidPublicEdKey(sparklePublicEdKey),
    "Could not read SPARKLE_PUBLIC_ED_KEY from project.yml as a base64-encoded 32-byte Ed25519 public key",
  );

  return { version, build, minimumSystemVersion, productName, bundleIdentifier, sparklePublicEdKey };
}

/** Reads and parses `project.yml` metadata from `repositoryDirectory`. */
export async function readProjectMetadata(repositoryDirectory = REPOSITORY_DIRECTORY) {
  const projectYaml = await readFile(path.join(repositoryDirectory, "project.yml"), "utf8");
  return parseProjectMetadata(projectYaml);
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
  const entries = await Promise.all(fields.map(async ([field, key]) => {
    const { stdout } = await execFileAsync("plutil", ["-extract", key, "raw", "-o", "-", plist]);
    return [field, key, stdout.trim()];
  }));
  const mismatches = entries.filter(([field, , value]) => value !== projectMetadata[field]);
  assert.ok(mismatches.length === 0,
    `Built application's Info.plist disagrees with project.yml for ${mismatches.map(([, key]) => key).join(", ")}; rebuild the application`);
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
