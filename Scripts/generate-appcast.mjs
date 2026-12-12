// SPDX-License-Identifier: MIT
// Generates a Sparkle 2 RSS appcast XML file for a packaged macOS release archive
// (.dmg or .zip) signed with Ed25519 (EdDSA).
//
// Usage:
//   node Scripts/generate-appcast.mjs --archive <path> --url <https-url> \
//     [--app <built-app-path>] [--repo-dir <path>] \
//     [--version 0.1.0] [--build 1] [--minimum-system-version 14.0] \
//     [--ed-signature <base64> | --sign-update <path> [--ed-key-file <path>] [--account <name>]] \
//     [--notes-html <html> | --notes-file <path>] [--pub-date <date>] [--output build/release/appcast.xml]

import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { createPublicKey, verify } from "node:crypto";
import { access, constants, mkdir, mkdtemp, readFile, lstat, rename, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { promisify } from "node:util";

import {
  REPOSITORY_DIRECTORY,
  assertValidHttpsUrl,
  isValidEdSignature,
  readBuiltAppMetadata,
  readProjectMetadata,
} from "./lib/projectMetadata.mjs";
import { packagePath, parsePackagingOptions } from "./package-extension.mjs";

const execFileAsync = promisify(execFile);

export { REPOSITORY_DIRECTORY, isValidEdSignature };
export const DEFAULT_APPCAST_OUTPUT = path.join(REPOSITORY_DIRECTORY, "build", "release", "appcast.xml");

export function assertAppcastUrl(value, field) {
  assertValidHttpsUrl(value, field);
  const url = new URL(value);
  assert.ok(typeof value === "string" && /^https:\/\/[^/\\\s]/i.test(value) && !/[\s\\\x00-\x1f\x7f]/.test(value) &&
    !url.username && !url.password, `${field} must be an absolute https:// URL without credentials`);
}

function xmlCharacters(value) {
  const text = String(value);
  assert.ok(!/[^\u0009\u000a\u000d\u0020-\ud7ff\ue000-\ufffd\u{10000}-\u{10ffff}]/u.test(text), "invalid XML character");
  return text;
}

/** Escapes XML text and attribute special characters. */
export function escapeXml(value) {
  return xmlCharacters(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

/** Extracts `edSignature` and optional byte `length` from Sparkle's `sign_update` stdout. */
export function parseSignUpdateOutput(output) {
  const signatureMatch = /sparkle:edSignature="([^"]+)"/.exec(output);
  if (!signatureMatch) {
    throw new Error(`Could not parse sparkle:edSignature from sign_update output: ${output.trim()}`);
  }
  const edSignature = signatureMatch[1].trim();
  if (!isValidEdSignature(edSignature)) {
    throw new Error("sign_update returned an invalid Ed25519 signature (expected 64 base64-decoded bytes)");
  }
  const lengthMatch = /\blength="(\d+)"/.exec(output);
  const length = lengthMatch ? Number.parseInt(lengthMatch[1], 10) : undefined;
  return { edSignature, length };
}

/** Builds a single `<item>` XML element for a Sparkle 2 appcast feed. */
export function buildAppcastItemXml({
  version,
  build,
  minimumSystemVersion,
  downloadUrl,
  length,
  edSignature,
  pubDate = new Date().toUTCString(),
  releaseNotesHtml,
  title,
}) {
  assert.ok(typeof version === "string" && version.trim().length > 0, "version must be a non-empty string");
  assert.ok(typeof build === "string" && build.trim().length > 0, "build must be a non-empty string");
  assert.ok(
    typeof minimumSystemVersion === "string" && minimumSystemVersion.trim().length > 0,
    "minimumSystemVersion must be a non-empty string",
  );
  assertAppcastUrl(downloadUrl, "downloadUrl");
  assert.ok(Number.isInteger(length) && length > 0, "length must be a positive integer");
  assert.ok(isValidEdSignature(edSignature), "edSignature must be a valid 64-byte base64 Ed25519 signature");

  const itemTitle = title?.trim() ? title.trim() : `Version ${version.trim()}`;
  const trimmedNotes = releaseNotesHtml?.trim();
  const safeCdataNotes = trimmedNotes ? xmlCharacters(trimmedNotes).replaceAll("]]>", "]]]]><![CDATA[>") : null;

  const lines = [
    "    <item>",
    `      <title>${escapeXml(itemTitle)}</title>`,
    `      <pubDate>${escapeXml(pubDate)}</pubDate>`,
    `      <sparkle:version>${escapeXml(build.trim())}</sparkle:version>`,
    `      <sparkle:shortVersionString>${escapeXml(version.trim())}</sparkle:shortVersionString>`,
    `      <sparkle:minimumSystemVersion>${escapeXml(minimumSystemVersion.trim())}</sparkle:minimumSystemVersion>`,
  ];
  if (safeCdataNotes) {
    lines.push(`      <description><![CDATA[${safeCdataNotes}]]></description>`);
  }
  lines.push(
    `      <enclosure url="${escapeXml(downloadUrl)}" length="${length}" type="application/octet-stream" sparkle:edSignature="${escapeXml(edSignature.trim())}" />`,
    "    </item>",
  );
  return lines.join("\n");
}

/** Renders appcast item records inside a complete Sparkle 2 RSS `<rss>` document. */
export function renderAppcastXml({
  title = "Universal Like Button Updates",
  description = "Updates for Universal Like Button",
  link = "https://memorysynchub.com/universal-like-button/",
  language = "en",
  items,
}) {
  assertAppcastUrl(link, "channel link");
  assert.ok(Array.isArray(items) && items.length > 0, "items must be a non-empty array");
  return [
    '<?xml version="1.0" encoding="utf-8"?>',
    '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">',
    "  <channel>",
    `    <title>${escapeXml(title)}</title>`,
    `    <link>${escapeXml(link)}</link>`,
    `    <description>${escapeXml(description)}</description>`,
    `    <language>${escapeXml(language)}</language>`,
    ...items.map(buildAppcastItemXml),
    "  </channel>",
    "</rss>",
    "",
  ].join("\n");
}

/** Searches SPARKLE_BIN_DIR and SPM artifact directories for a Sparkle CLI helper such as `sign_update`. */
export async function findSparkleTool(toolName, { searchRoots } = {}) {
  const roots = [
    ...(process.env.SPARKLE_BIN_DIR ? [process.env.SPARKLE_BIN_DIR] : []),
    ...(searchRoots ?? [path.join(REPOSITORY_DIRECTORY, "build", "SourcePackages", "artifacts", "sparkle", "Sparkle", "bin")]),
  ];
  for (const root of roots) {
    if (!root) continue;
    const candidate = path.join(root, toolName);
    try {
      await access(candidate, constants.X_OK);
      return candidate;
    } catch {
      // Keep checking remaining candidate roots.
    }
  }
  return null;
}

/** Invokes Sparkle's `sign_update` binary to sign `archivePath` with Ed25519. */
export async function signArchiveWithSparkle({ archivePath, signUpdatePath, edKeyFile, account }) {
  const resolvedTool = signUpdatePath ?? (await findSparkleTool("sign_update"));
  if (!resolvedTool) {
    throw new Error(
      "Could not find Sparkle's sign_update tool in SPARKLE_BIN_DIR or build/SourcePackages/artifacts/sparkle/Sparkle/bin. " +
        "Build the Xcode project first or pass --sign-update <path> or --ed-signature <base64>.",
    );
  }
  const signArguments = [];
  if (edKeyFile) signArguments.push("--ed-key-file", edKeyFile);
  else if (account) signArguments.push("--account", account);
  signArguments.push(path.resolve(archivePath));

  const { stdout } = await execFileAsync(resolvedTool, signArguments);
  return parseSignUpdateOutput(stdout);
}

/** Generates and writes a signed Sparkle 2 `appcast.xml` file for `archivePath`. */
export async function generateAppcast({
  archivePath,
  appPath,
  repoDir = REPOSITORY_DIRECTORY,
  url,
  version,
  build,
  minimumSystemVersion,
  edSignature,
  signUpdatePath,
  edKeyFile,
  account,
  releaseNotesHtml,
  notesFile,
  pubDate,
  outputPath = DEFAULT_APPCAST_OUTPUT,
  title,
  channelTitle,
  channelDescription,
  channelLink,
} = {}) {
  if (!archivePath) throw new Error("archivePath is required");
  if (!url) throw new Error("url is required");
  assertAppcastUrl(url, "url");

  assert.ok(!(notesFile && releaseNotesHtml !== undefined), "choose one release notes source");
  assert.ok(!(edSignature && (signUpdatePath || edKeyFile || account)), "choose one signature source");
  const resolvedArchive = await packagePath(archivePath);
  const archive = await lstat(resolvedArchive);
  assert.ok(archive.isFile(), "archive must be a regular file");
  const projectMetadata = await readProjectMetadata(repoDir);
  const resolvedApp = await packagePath(appPath ?? path.join(
    repoDir, "build", "Build", "Products", "Release", `${projectMetadata.productName}.app`,
  ));
  const built = await readBuiltAppMetadata(resolvedApp, projectMetadata);
  for (const [field, specified] of Object.entries({ version, build, minimumSystemVersion })) {
    if (specified !== undefined) assert.equal(specified, built[field], `${field} disagrees with the built Info.plist`);
  }

  let resolvedSignature = edSignature;
  let signedLength;
  if (!resolvedSignature) {
    const signed = await signArchiveWithSparkle({
      archivePath: resolvedArchive,
      signUpdatePath,
      edKeyFile,
      account,
    });
    resolvedSignature = signed.edSignature;
    signedLength = signed.length;
  }
  if (!isValidEdSignature(resolvedSignature)) {
    throw new Error("edSignature must be a valid 64-byte base64 Ed25519 signature");
  }
  const archiveBytes = await readFile(resolvedArchive);
  const length = archiveBytes.length;
  assert.ok(length > 0, `Archive file is empty: ${resolvedArchive}`);
  if (signedLength !== undefined) assert.equal(signedLength, length, `sign_update reported length ${signedLength}, expected ${length}`);
  const publicKey = createPublicKey({
    key: Buffer.concat([Buffer.from("302a300506032b6570032100", "hex"), Buffer.from(built.sparklePublicEdKey, "base64")]),
    format: "der",
    type: "spki",
  });
  assert.ok(
    verify(null, archiveBytes, publicKey, Buffer.from(resolvedSignature, "base64")),
    "Ed25519 signature over the archive does not verify against the built application's SUPublicEDKey",
  );

  let resolvedNotesHtml = releaseNotesHtml;
  if (!resolvedNotesHtml && notesFile) {
    resolvedNotesHtml = await readFile(path.resolve(notesFile), "utf8");
  }

  const item = {
    version: built.version,
    build: built.build,
    minimumSystemVersion: built.minimumSystemVersion,
    downloadUrl: url,
    length,
    edSignature: resolvedSignature,
    pubDate,
    releaseNotesHtml: resolvedNotesHtml,
    title,
  };

  const xml = renderAppcastXml({
    title: channelTitle,
    description: channelDescription,
    link: channelLink,
    items: [item],
  });

  const resolvedOutput = await packagePath(outputPath);
  assert.notEqual(resolvedArchive, resolvedOutput, "appcast would overwrite its archive");
  await mkdir(path.dirname(resolvedOutput), { recursive: true });
  const staging = await mkdtemp(path.join(path.dirname(resolvedOutput), ".appcast-"));
  try {
    const file = path.join(staging, "appcast.xml");
    await writeFile(file, xml, { flag: "wx" });
    await rename(file, resolvedOutput);
  } finally {
    await rm(staging, { recursive: true, force: true });
  }

  return {
    outputPath: resolvedOutput,
    xml,
    length,
    edSignature: resolvedSignature.trim(),
  };
}

export const COMMAND_LINE_OPTIONS = {
  archive: { type: "string", key: "archivePath" },
  app: { type: "string", key: "appPath" },
  "repo-dir": { type: "string", key: "repoDir" },
  url: { type: "string" },
  version: { type: "string" },
  build: { type: "string" },
  "minimum-system-version": { type: "string" },
  "ed-signature": { type: "string" },
  "sign-update": { type: "string", key: "signUpdatePath" },
  "ed-key-file": { type: "string" },
  account: { type: "string" },
  "notes-html": { type: "string", key: "releaseNotesHtml" },
  "notes-file": { type: "string" },
  output: { type: "string", key: "outputPath" },
  "pub-date": { type: "string" },
};

export const USAGE =
  "Usage: node Scripts/generate-appcast.mjs --archive <path> --url <https-url> " +
  "[--app <built-app-path>] [--repo-dir <path>] [--version <v>] [--build <b>] [--minimum-system-version <os>] " +
  "[--ed-signature <base64> | --sign-update <path> [--ed-key-file <path>] [--account <name>]] " +
  "[--notes-html <html> | --notes-file <path>] [--pub-date <date>] [--output <path>]";

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  const result = await generateAppcast(parsePackagingOptions(process.argv.slice(2), COMMAND_LINE_OPTIONS, USAGE));
  console.log(
    `Generated appcast (${result.length} bytes enclosure)\n` +
      `  file: ${result.outputPath}\n` +
      `  edSignature: ${result.edSignature}`,
  );
}
