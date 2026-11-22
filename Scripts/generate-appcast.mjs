// Generates a Sparkle 2 RSS appcast XML file for a packaged macOS release archive
// (.dmg or .zip) signed with Ed25519 (EdDSA).
//
// Usage:
//   node Scripts/generate-appcast.mjs --archive <path> --url <https-url> \
//     [--version 0.1.0] [--build 1] [--minimum-system-version 14.0] \
//     [--ed-signature <base64> | --sign-update <path> [--ed-key-file <path>] [--account <name>]] \
//     [--notes-html <html> | --notes-file <path>] [--output build/release/appcast.xml]

import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { access, constants, mkdir, readFile, stat, writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);

const SCRIPT_DIRECTORY = path.dirname(fileURLToPath(import.meta.url));
export const REPOSITORY_DIRECTORY = path.resolve(SCRIPT_DIRECTORY, "..");
export const DEFAULT_APPCAST_OUTPUT = path.join(REPOSITORY_DIRECTORY, "build", "release", "appcast.xml");

/** Escapes XML text and attribute special characters. */
export function escapeXml(value) {
  return String(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

/** Returns true when `signature` is valid base64 encoding of a 64-byte Ed25519 signature. */
export function isValidEdSignature(signature) {
  if (typeof signature !== "string") return false;
  const trimmed = signature.trim();
  if (!trimmed || !/^[A-Za-z0-9+/]+={0,2}$/.test(trimmed)) return false;
  const decoded = Buffer.from(trimmed, "base64");
  return decoded.length === 64;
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

function assertValidHttpsUrl(rawUrl, fieldName) {
  let parsed;
  try {
    parsed = new URL(rawUrl);
  } catch {
    throw new Error(`${fieldName} must be a valid https:// URL: ${rawUrl}`);
  }
  if (parsed.protocol !== "https:" || !parsed.hostname) {
    throw new Error(`${fieldName} must be an https:// URL with a non-empty host: ${rawUrl}`);
  }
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
  assertValidHttpsUrl(downloadUrl, "downloadUrl");
  assert.ok(Number.isInteger(length) && length > 0, "length must be a positive integer");
  assert.ok(isValidEdSignature(edSignature), "edSignature must be a valid 64-byte base64 Ed25519 signature");

  const itemTitle = title?.trim() ? title.trim() : `Version ${version.trim()}`;
  const trimmedNotes = releaseNotesHtml?.trim();
  const safeCdataNotes = trimmedNotes ? trimmedNotes.replaceAll("]]>", "]]]]><![CDATA[>") : null;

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

/** Wraps appcast `<item>` XML blocks inside a complete Sparkle 2 RSS `<rss>` document. */
export function renderAppcastXml({
  title = "Universal Like Button Updates",
  description = "Updates for Universal Like Button",
  link = "https://fluffyrabbot.github.io/ulb/",
  language = "en",
  items,
}) {
  assert.ok(Array.isArray(items) && items.length > 0, "items must be a non-empty array");
  return [
    '<?xml version="1.0" encoding="utf-8"?>',
    '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">',
    "  <channel>",
    `    <title>${escapeXml(title)}</title>`,
    `    <link>${escapeXml(link)}</link>`,
    `    <description>${escapeXml(description)}</description>`,
    `    <language>${escapeXml(language)}</language>`,
    ...items,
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
  const args = [];
  if (account) args.push("--account", account);
  if (edKeyFile) args.push("--ed-key-file", edKeyFile);
  args.push(archivePath);

  const { stdout } = await execFileAsync(resolvedTool, args);
  return parseSignUpdateOutput(stdout);
}

async function readDefaultMetadataFromProjectYaml() {
  const projectPath = path.join(REPOSITORY_DIRECTORY, "project.yml");
  const text = await readFile(projectPath, "utf8");
  const version = /CFBundleShortVersionString:\s*"([^"]+)"/.exec(text)?.[1];
  const build = /CFBundleVersion:\s*"([^"]+)"/.exec(text)?.[1];
  const minimumSystemVersion = /macOS:\s*"([^"]+)"/.exec(text)?.[1];
  return { version, build, minimumSystemVersion };
}

/** Generates and writes a signed Sparkle 2 `appcast.xml` file for `archivePath`. */
export async function generateAppcast({
  archivePath,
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
  assertValidHttpsUrl(url, "url");

  const resolvedArchive = path.resolve(archivePath);
  const { size: length } = await stat(resolvedArchive);
  assert.ok(length > 0, `Archive file is empty: ${resolvedArchive}`);

  const defaults = !version || !build || !minimumSystemVersion ? await readDefaultMetadataFromProjectYaml() : {};
  const resolvedVersion = version ?? defaults.version;
  const resolvedBuild = build ?? defaults.build;
  const resolvedMinOS = minimumSystemVersion ?? defaults.minimumSystemVersion;

  let resolvedSignature = edSignature;
  if (!resolvedSignature) {
    const signed = await signArchiveWithSparkle({
      archivePath: resolvedArchive,
      signUpdatePath,
      edKeyFile,
      account,
    });
    resolvedSignature = signed.edSignature;
    if (signed.length !== undefined) {
      assert.equal(signed.length, length, `sign_update reported length ${signed.length}, expected ${length}`);
    }
  }
  if (!isValidEdSignature(resolvedSignature)) {
    throw new Error("edSignature must be a valid 64-byte base64 Ed25519 signature");
  }

  let resolvedNotesHtml = releaseNotesHtml;
  if (!resolvedNotesHtml && notesFile) {
    resolvedNotesHtml = await readFile(path.resolve(notesFile), "utf8");
  }

  const itemXml = buildAppcastItemXml({
    version: resolvedVersion,
    build: resolvedBuild,
    minimumSystemVersion: resolvedMinOS,
    downloadUrl: url,
    length,
    edSignature: resolvedSignature,
    pubDate,
    releaseNotesHtml: resolvedNotesHtml,
    title,
  });

  const xml = renderAppcastXml({
    title: channelTitle,
    description: channelDescription,
    link: channelLink,
    items: [itemXml],
  });

  const resolvedOutput = path.resolve(outputPath);
  await mkdir(path.dirname(resolvedOutput), { recursive: true });
  await writeFile(resolvedOutput, xml, "utf8");

  return {
    outputPath: resolvedOutput,
    xml,
    length,
    edSignature: resolvedSignature.trim(),
  };
}

function parseCliArguments(argv) {
  const options = {};
  const takeValue = (flag, index) => {
    const value = argv[index + 1];
    if (!value) throw new Error(`${flag} requires a value`);
    return value;
  };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--archive") options.archivePath = takeValue(arg, i++);
    else if (arg === "--url") options.url = takeValue(arg, i++);
    else if (arg === "--version") options.version = takeValue(arg, i++);
    else if (arg === "--build") options.build = takeValue(arg, i++);
    else if (arg === "--minimum-system-version") options.minimumSystemVersion = takeValue(arg, i++);
    else if (arg === "--ed-signature") options.edSignature = takeValue(arg, i++);
    else if (arg === "--sign-update") options.signUpdatePath = takeValue(arg, i++);
    else if (arg === "--ed-key-file") options.edKeyFile = takeValue(arg, i++);
    else if (arg === "--account") options.account = takeValue(arg, i++);
    else if (arg === "--notes-html") options.releaseNotesHtml = takeValue(arg, i++);
    else if (arg === "--notes-file") options.notesFile = takeValue(arg, i++);
    else if (arg === "--output") options.outputPath = takeValue(arg, i++);
    else if (arg === "--pub-date") options.pubDate = takeValue(arg, i++);
    else if (arg === "--help" || arg === "-h") {
      console.log(
        "Usage: node Scripts/generate-appcast.mjs --archive <path> --url <https-url> " +
          "[--version <v>] [--build <b>] [--minimum-system-version <os>] " +
          "[--ed-signature <base64> | --sign-update <path> [--ed-key-file <path>] [--account <name>]] " +
          "[--notes-html <html> | --notes-file <path>] [--output <path>]",
      );
      process.exit(0);
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }
  return options;
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  const result = await generateAppcast(parseCliArguments(process.argv.slice(2)));
  console.log(
    `Generated appcast (${result.length} bytes enclosure)\n` +
      `  file: ${result.outputPath}\n` +
      `  edSignature: ${result.edSignature}`,
  );
}
