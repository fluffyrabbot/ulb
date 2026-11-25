// What the scripts read of the project: where the repository is, what `project.yml`
// says of the application, and whether an address or a key of an update is well formed.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const REPOSITORY_DIRECTORY = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");

/**
 * Parses version, build, minimum macOS version, product name, bundle ID, and the Sparkle
 * public key (`SPARKLE_PUBLIC_ED_KEY`) from `project.yml`.
 */
export function parseProjectMetadata(projectYamlText) {
  // A value is written in either kind of quotes or bare; a bare one ends where a comment begins.
  const value = String.raw`(?:"([^"\r\n]*)"|'([^'\r\n]*)'|([^\s#"'][^#\r\n]*?))[ \t]*(?:#.*)?$`;
  const valueOf = (key) => {
    const match = new RegExp(`${key}:[ \\t]*${value}`, "m").exec(projectYamlText);
    return (match?.[1] ?? match?.[2] ?? match?.[3])?.trim();
  };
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

/** Returns true when `value` is strict base64 encoding of `expectedByteLength` raw bytes. */
export function isValidBase64ByteLength(value, expectedByteLength) {
  if (typeof value !== "string") return false;
  const trimmed = value.trim();
  if (!trimmed || !/^[A-Za-z0-9+/]+={0,2}$/.test(trimmed)) return false;
  return Buffer.from(trimmed, "base64").length === expectedByteLength;
}

/** Returns true when `value` is a base64-encoded 32-byte Ed25519 public key. */
export function isValidPublicEdKey(value) {
  return isValidBase64ByteLength(value, 32);
}

/** Returns true when `value` is a base64-encoded 64-byte Ed25519 signature. */
export function isValidEdSignature(value) {
  return isValidBase64ByteLength(value, 64);
}
