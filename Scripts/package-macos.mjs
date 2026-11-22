// Builds, optionally signs/notarizes, and packages Universal Like Button.app into a
// compressed macOS disk image (.dmg), and can optionally emit Sparkle 2's appcast.xml.
//
// Usage:
//   node Scripts/package-macos.mjs [--configuration Debug|Release] [--skip-build] \
//     [--sign-identity "-" | "Developer ID Application: ..."] [--team-id <id>] \
//     [--copyright "..."] [--notary-profile <profile>] \
//     [--feed-url <https-url>] [--public-ed-key <base64>] \
//     [--download-url <https-url>] [--ed-signature <base64>] [--sign-update <path>] \
//     [--ed-key-file <path>] [--appcast-output <path>] [--output <dmg-path>]

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { execFile } from "node:child_process";
import { access, mkdir, mkdtemp, readFile, rm, stat, symlink } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { promisify } from "node:util";

import { generateAppcast } from "./generate-appcast.mjs";

const execFileAsync = promisify(execFile);

const SCRIPT_DIRECTORY = path.dirname(fileURLToPath(import.meta.url));
export const REPOSITORY_DIRECTORY = path.resolve(SCRIPT_DIRECTORY, "..");

/** Parses version, build, minimum macOS version, product name, and bundle ID from `project.yml`. */
export function parseProjectMetadata(projectYamlText) {
  const version = /CFBundleShortVersionString:\s*"?([^"\r\n]+)"?/.exec(projectYamlText)?.[1]?.trim();
  const build = /CFBundleVersion:\s*"?([^"\r\n]+)"?/.exec(projectYamlText)?.[1]?.trim();
  const minimumSystemVersion = /deploymentTarget:\s*\r?\n\s*macOS:\s*"?([^"\r\n]+)"?/.exec(projectYamlText)?.[1]?.trim();
  const productName = /PRODUCT_NAME:\s*"?([^"\r\n]+)"?/.exec(projectYamlText)?.[1]?.trim();
  const bundleIdentifier = /PRODUCT_BUNDLE_IDENTIFIER:\s*"?([^"\r\n]+)"?/.exec(projectYamlText)?.[1]?.trim();

  assert.ok(version, "Could not read CFBundleShortVersionString from project.yml");
  assert.ok(build, "Could not read CFBundleVersion from project.yml");
  assert.ok(minimumSystemVersion, "Could not read deploymentTarget.macOS from project.yml");
  assert.ok(productName, "Could not read PRODUCT_NAME from project.yml");
  assert.ok(bundleIdentifier, "Could not read PRODUCT_BUNDLE_IDENTIFIER from project.yml");

  return { version, build, minimumSystemVersion, productName, bundleIdentifier };
}

function isValidPublicEdKey(value) {
  if (typeof value !== "string") return false;
  const trimmed = value.trim();
  if (!trimmed || !/^[A-Za-z0-9+/]+={0,2}$/.test(trimmed)) return false;
  return Buffer.from(trimmed, "base64").length === 32;
}

/** Validates release signing, notarization, and Sparkle feed/key options together. */
export function validateReleaseOptions(options = {}) {
  const signIdentity = options.signIdentity ?? "-";
  if (options.notaryProfile && signIdentity === "-") {
    throw new Error("notaryProfile requires a non-ad-hoc signIdentity (cannot notarize with '-')");
  }

  const hasFeedUrl = typeof options.feedUrl === "string" && options.feedUrl.trim().length > 0;
  const hasPublicKey = typeof options.publicEdKey === "string" && options.publicEdKey.trim().length > 0;
  if (hasFeedUrl !== hasPublicKey) {
    throw new Error("feedUrl and publicEdKey must either both be provided or both be omitted");
  }
  if (hasFeedUrl) {
    let parsed;
    try {
      parsed = new URL(options.feedUrl.trim());
    } catch {
      throw new Error(`feedUrl must be a valid https:// URL: ${options.feedUrl}`);
    }
    if (parsed.protocol !== "https:" || !parsed.hostname) {
      throw new Error(`feedUrl must be an https:// URL with a non-empty host: ${options.feedUrl}`);
    }
    if (!isValidPublicEdKey(options.publicEdKey)) {
      throw new Error("publicEdKey must be a base64-encoded 32-byte Ed25519 public key");
    }
  }
}

/** Builds the `xcodebuild` invocation arguments for ad-hoc or Developer ID builds. */
export function buildXcodebuildArgs({
  project = path.join(REPOSITORY_DIRECTORY, "UniversalLikeButton.xcodeproj"),
  scheme = "UniversalLikeButton",
  configuration = "Release",
  derivedDataPath = path.join(REPOSITORY_DIRECTORY, "build"),
  signIdentity = "-",
  developmentTeam,
  copyright,
  feedUrl,
  publicEdKey,
  quiet = true,
} = {}) {
  const args = [
    "-project",
    project,
    "-scheme",
    scheme,
    "-configuration",
    configuration,
    "-derivedDataPath",
  ];
  args.push(derivedDataPath);
  if (quiet) args.push("-quiet");

  args.push("CODE_SIGN_STYLE=Manual", `CODE_SIGN_IDENTITY=${signIdentity}`);
  if (signIdentity === "-") {
    args.push("ENABLE_HARDENED_RUNTIME=NO");
  } else {
    args.push("ENABLE_HARDENED_RUNTIME=YES", "OTHER_CODE_SIGN_FLAGS=--timestamp");
  }

  if (developmentTeam) args.push(`DEVELOPMENT_TEAM=${developmentTeam}`);
  if (copyright !== undefined && copyright !== null) args.push(`APP_COPYRIGHT=${copyright}`);
  if (feedUrl !== undefined && feedUrl !== null && feedUrl !== "") args.push(`SPARKLE_FEED_URL=${feedUrl}`);
  if (publicEdKey !== undefined && publicEdKey !== null && publicEdKey !== "") {
    args.push(`SPARKLE_PUBLIC_ED_KEY=${publicEdKey}`);
  }
  args.push("build");
  return args;
}

/**
 * Returns the inside-out signing order for Sparkle.framework nested executables and XPC
 * services so Developer ID signing never relies on `codesign --deep`.
 */
export function sparkleInnerSigningOrder(frameworkPath) {
  const normalized = frameworkPath.replace(/\/+$/, "");
  return [
    `${normalized}/Versions/B/XPCServices/Downloader.xpc`,
    `${normalized}/Versions/B/XPCServices/Installer.xpc`,
    `${normalized}/Versions/B/Autoupdate`,
    `${normalized}/Versions/B/Updater.app`,
    normalized,
  ];
}

async function exists(targetPath) {
  try {
    await access(targetPath);
    return true;
  } catch {
    return false;
  }
}

async function signAppInsideOut(appPath, signIdentity) {
  const frameworkPath = path.join(appPath, "Contents", "Frameworks", "Sparkle.framework");
  for (const nestedTarget of sparkleInnerSigningOrder(frameworkPath)) {
    if (!(await exists(nestedTarget))) continue;
    await execFileAsync("codesign", ["--force", "--options", "runtime", "--timestamp", "--sign", signIdentity, nestedTarget]);
  }
  await execFileAsync("codesign", ["--force", "--options", "runtime", "--timestamp", "--sign", signIdentity, appPath]);
  await execFileAsync("codesign", ["--verify", "--deep", "--strict", "--verbose=2", appPath]);
}

/**
 * Generates the Xcode project, builds `Universal Like Button.app`, verifies Sparkle embedding,
 * optionally Developer ID signs and notarizes inside-out, and creates a compressed `.dmg`.
 */
export async function packageMacOS(options = {}) {
  const configuration = options.configuration ?? "Release";
  const signIdentity = options.signIdentity ?? "-";
  const derivedDataPath = path.resolve(options.derivedDataPath ?? path.join(REPOSITORY_DIRECTORY, "build"));

  const projectYaml = await readFile(path.join(REPOSITORY_DIRECTORY, "project.yml"), "utf8");
  const metadata = parseProjectMetadata(projectYaml);
  validateReleaseOptions({ ...options, signIdentity });

  if (!options.skipBuild) {
    await execFileAsync("xcodegen", ["generate"], { cwd: REPOSITORY_DIRECTORY });
    const xcodeArgs = buildXcodebuildArgs({
      project: path.join(REPOSITORY_DIRECTORY, "UniversalLikeButton.xcodeproj"),
      configuration,
      derivedDataPath,
      signIdentity,
      developmentTeam: options.developmentTeam,
      copyright: options.copyright,
      feedUrl: options.feedUrl,
      publicEdKey: options.publicEdKey,
      quiet: options.quiet ?? true,
    });
    await execFileAsync("xcodebuild", xcodeArgs, { cwd: REPOSITORY_DIRECTORY });
  }

  const appPath = path.resolve(
    options.appPath ?? path.join(derivedDataPath, "Build", "Products", configuration, `${metadata.productName}.app`),
  );
  for (const requiredRelative of [
    path.join("Contents", "MacOS", metadata.productName),
    path.join("Contents", "Frameworks", "Sparkle.framework"),
    path.join("Contents", "Info.plist"),
  ]) {
    const requiredPath = path.join(appPath, requiredRelative);
    assert.ok(await exists(requiredPath), `Expected built app asset missing: ${requiredPath}`);
  }

  if (signIdentity !== "-") {
    await signAppInsideOut(appPath, signIdentity);
  }

  const outputDmg = path.resolve(
    options.output ?? path.join(REPOSITORY_DIRECTORY, "build", "release", `UniversalLikeButton-${metadata.version}.dmg`),
  );
  await mkdir(path.dirname(outputDmg), { recursive: true });
  await rm(outputDmg, { force: true });

  const stagingDirectory = await mkdtemp(path.join(os.tmpdir(), "ulb-dmg-"));
  try {
    const stagedAppPath = path.join(stagingDirectory, `${metadata.productName}.app`);
    await execFileAsync("ditto", [appPath, stagedAppPath]);
    await symlink("/Applications", path.join(stagingDirectory, "Applications"));
    await execFileAsync("hdiutil", [
      "create",
      "-volname",
      metadata.productName,
      "-srcfolder",
      stagingDirectory,
      "-ov",
      "-format",
      "UDZO",
      outputDmg,
    ]);
  } finally {
    await rm(stagingDirectory, { recursive: true, force: true });
  }

  if (options.notaryProfile) {
    await execFileAsync("codesign", ["--force", "--timestamp", "--sign", signIdentity, outputDmg]);
    await execFileAsync("xcrun", ["notarytool", "submit", outputDmg, "--keychain-profile", options.notaryProfile, "--wait"]);
    await execFileAsync("xcrun", ["stapler", "staple", outputDmg]);
    await execFileAsync("xcrun", ["stapler", "validate", outputDmg]);
  }

  const dmgBytes = await readFile(outputDmg);
  const { size: byteLength } = await stat(outputDmg);
  const sha256 = createHash("sha256").update(dmgBytes).digest("hex");

  let appcast = null;
  if (options.downloadUrl && (options.edSignature || options.signUpdatePath || options.edKeyFile || options.account)) {
    appcast = await generateAppcast({
      archivePath: outputDmg,
      url: options.downloadUrl,
      version: metadata.version,
      build: metadata.build,
      minimumSystemVersion: metadata.minimumSystemVersion,
      edSignature: options.edSignature,
      signUpdatePath: options.signUpdatePath,
      edKeyFile: options.edKeyFile,
      account: options.account,
      outputPath: options.appcastOutput,
    });
  }

  return {
    outputDmg,
    appPath,
    version: metadata.version,
    build: metadata.build,
    signingMode: signIdentity === "-" ? "ad-hoc" : signIdentity,
    byteLength,
    sha256,
    appcast,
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
    if (arg === "--configuration") options.configuration = takeValue(arg, i++);
    else if (arg === "--skip-build") options.skipBuild = true;
    else if (arg === "--derived-data") options.derivedDataPath = takeValue(arg, i++);
    else if (arg === "--app") options.appPath = takeValue(arg, i++);
    else if (arg === "--sign-identity") options.signIdentity = takeValue(arg, i++);
    else if (arg === "--team-id") options.developmentTeam = takeValue(arg, i++);
    else if (arg === "--copyright") options.copyright = takeValue(arg, i++);
    else if (arg === "--notary-profile") options.notaryProfile = takeValue(arg, i++);
    else if (arg === "--feed-url") options.feedUrl = takeValue(arg, i++);
    else if (arg === "--public-ed-key") options.publicEdKey = takeValue(arg, i++);
    else if (arg === "--download-url") options.downloadUrl = takeValue(arg, i++);
    else if (arg === "--ed-signature") options.edSignature = takeValue(arg, i++);
    else if (arg === "--sign-update") options.signUpdatePath = takeValue(arg, i++);
    else if (arg === "--ed-key-file") options.edKeyFile = takeValue(arg, i++);
    else if (arg === "--account") options.account = takeValue(arg, i++);
    else if (arg === "--appcast-output") options.appcastOutput = takeValue(arg, i++);
    else if (arg === "--output") options.output = takeValue(arg, i++);
    else if (arg === "--help" || arg === "-h") {
      console.log(
        "Usage: node Scripts/package-macos.mjs [--configuration Debug|Release] [--skip-build] " +
          "[--sign-identity <id>] [--team-id <team>] [--copyright <text>] [--notary-profile <profile>] " +
          "[--feed-url <https-url>] [--public-ed-key <base64>] [--output <dmg-path>]",
      );
      process.exit(0);
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }
  return options;
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  const result = await packageMacOS(parseCliArguments(process.argv.slice(2)));
  console.log(
    `Packaged Universal Like Button v${result.version} (${result.build}) [${result.signingMode}]\n` +
      `  dmg: ${result.outputDmg} (${result.byteLength} bytes)\n` +
      `  sha256: ${result.sha256}`,
  );
  if (result.appcast) {
    console.log(`  appcast: ${result.appcast.outputPath}`);
  }
}
