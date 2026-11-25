// Builds Universal Like Button.app, signs it inside out with the Hardened Runtime, and
// packages it into a compressed macOS disk image (.dmg). A release (`--release`) is signed
// with Developer ID, notarized and stapled, and its Sparkle 2 appcast.xml is signed after
// stapling, in the order of environment-configured Apple signing.
//
// Signing comes from the environment: APPLE_SIGNING_IDENTITY, APPLE_TEAM_ID and
// APPLE_NOTARY_PROFILE. A development build signs with the keychain's first Apple
// Development identity when APPLE_SIGNING_IDENTITY is unset; nothing is signed ad hoc.
//
// Usage:
//   node Scripts/package-macos.mjs [--release] [--configuration Debug|Release] [--skip-build] \
//     [--derived-data <path>] [--app <app-path>] [--copyright "..."] \
//     [--feed-url <https-url>] [--download-url <https-url>] \
//     [--sign-update <path>] [--ed-key-file <path>] [--account <name>] \
//     [--appcast-output <path>] [--output <dmg-path>]

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { execFile } from "node:child_process";
import { access, mkdir, mkdtemp, readdir, readFile, rm, stat, symlink } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { promisify } from "node:util";

import {
  REPOSITORY_DIRECTORY,
  assertValidHttpsUrl,
  parseProjectMetadata,
  readProjectMetadata,
} from "./lib/projectMetadata.mjs";
import { parseCommandLineOptions } from "./lib/commandLine.mjs";
import {
  developmentSigning,
  notaryProfileProblem,
  readCodeSigningIdentities,
  releaseSigning,
  releaseSigningProblems,
} from "./lib/signing.mjs";
import { findSparkleTool, generateAppcast } from "./generate-appcast.mjs";

const execFileAsync = promisify(execFile);

export { REPOSITORY_DIRECTORY, parseProjectMetadata };

/**
 * What stops a release for want of an update feed, each said as what to do: a release
 * names the feed its copies check (`--feed-url`) and the address of its disk image
 * (`--download-url`), so that its appcast can be written.
 */
export function releaseFeedProblems({ feedUrl, downloadUrl } = {}) {
  const problems = [];
  for (const [value, flag] of [
    [feedUrl, "--feed-url"],
    [downloadUrl, "--download-url"],
  ]) {
    if (typeof value !== "string" || value.trim().length === 0) {
      problems.push(`${flag} is required for a release.`);
      continue;
    }
    try {
      assertValidHttpsUrl(value, flag);
    } catch (error) {
      problems.push(error.message);
    }
  }
  return problems;
}

/** Builds the `xcodebuild` invocation arguments for a build signed as `signing` says. */
export function buildXcodebuildArguments({
  project = path.join(REPOSITORY_DIRECTORY, "UniversalLikeButton.xcodeproj"),
  scheme = "UniversalLikeButton",
  configuration = "Release",
  derivedDataPath = path.join(REPOSITORY_DIRECTORY, "build"),
  signing,
  copyright,
  feedUrl,
  quiet = true,
}) {
  assert.ok(signing?.identity, "signing.identity is required: the application is never signed ad hoc");
  const buildArguments = [
    "-project",
    project,
    "-scheme",
    scheme,
    "-configuration",
    configuration,
    "-derivedDataPath",
    derivedDataPath,
  ];
  if (quiet) buildArguments.push("-quiet");

  // project.yml signs the application target alone, with the Hardened Runtime, by these
  // two settings; CODE_SIGN_IDENTITY given here would sign SwiftPM's resource bundles too.
  buildArguments.push(`APPLE_SIGNING_IDENTITY=${signing.identity}`);
  if (signing.team) buildArguments.push(`APPLE_TEAM_ID=${signing.team}`);
  if (signing.timestamp) buildArguments.push("OTHER_CODE_SIGN_FLAGS=--timestamp");
  if (copyright !== undefined && copyright !== null) buildArguments.push(`APP_COPYRIGHT=${copyright}`);
  if (feedUrl) buildArguments.push(`SPARKLE_FEED_URL=${feedUrl}`);
  buildArguments.push("build");
  return buildArguments;
}

/**
 * Returns the inside-out signing order for Sparkle.framework's nested executables and XPC
 * services, then the framework itself, so that signing never relies on `codesign --deep`.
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

/** The `codesign` arguments that sign `target` with the Hardened Runtime as `signing` says. */
export function codesignArguments(signing, target, { preserveEntitlements = false } = {}) {
  return [
    "--force",
    "--options",
    "runtime",
    signing.timestamp ? "--timestamp" : "--timestamp=none",
    ...(preserveEntitlements ? ["--preserve-metadata=entitlements"] : []),
    "--sign",
    signing.identity,
    target,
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

/**
 * Signs the bundle innermost first: Sparkle's XPC services, Autoupdate, Updater.app and
 * framework (keeping the entitlements Sparkle gave them), the other code beside the main
 * executable (a Debug build's dylibs), then the application, and verifies the result.
 */
async function signAppInsideOut(appPath, productName, signing) {
  const frameworkPath = path.join(appPath, "Contents", "Frameworks", "Sparkle.framework");
  for (const nestedTarget of sparkleInnerSigningOrder(frameworkPath)) {
    assert.ok(await exists(nestedTarget), `Expected Sparkle component missing: ${nestedTarget}`);
    await execFileAsync("codesign", codesignArguments(signing, nestedTarget, { preserveEntitlements: true }));
  }
  const executableDirectory = path.join(appPath, "Contents", "MacOS");
  for (const entry of await readdir(executableDirectory)) {
    if (entry === productName) continue;
    await execFileAsync("codesign", codesignArguments(signing, path.join(executableDirectory, entry)));
  }
  await execFileAsync("codesign", codesignArguments(signing, appPath));
  await execFileAsync("codesign", ["--verify", "--deep", "--strict", "--verbose=2", appPath]);
}

/** Reads the string `key` of the built application's Info.plist. */
async function infoPlistValue(appPath, key) {
  const { stdout } = await execFileAsync("plutil", [
    "-extract",
    key,
    "raw",
    "-o",
    "-",
    path.join(appPath, "Contents", "Info.plist"),
  ]);
  return stdout.trim();
}

/** Stops unless the Sparkle key in the login keychain is the one the application trusts. */
async function assertSparkleKeyMatches({ derivedDataPath, account, expectedPublicKey }) {
  const generateKeys = await findSparkleTool("generate_keys", { searchRoots: [sparkleToolDirectory(derivedDataPath)] });
  assert.ok(generateKeys, `Could not find Sparkle's generate_keys in ${sparkleToolDirectory(derivedDataPath)}`);
  const { stdout } = await execFileAsync(generateKeys, [...(account ? ["--account", account] : []), "-p"]);
  const keychainPublicKey = stdout.trim();
  assert.equal(
    keychainPublicKey,
    expectedPublicKey,
    "The Sparkle key in the login keychain is not the one SPARKLE_PUBLIC_ED_KEY in project.yml names; " +
      "updates it signed would be refused by every installed copy.",
  );
}

function sparkleToolDirectory(derivedDataPath) {
  return path.join(derivedDataPath, "SourcePackages", "artifacts", "sparkle", "Sparkle", "bin");
}

/** Submits `dmgPath` for notarization, waits, and stops unless Apple accepted it. */
async function notarize(dmgPath, notaryProfile) {
  let stdout;
  try {
    ({ stdout } = await execFileAsync(
      "xcrun",
      ["notarytool", "submit", dmgPath, "--keychain-profile", notaryProfile, "--wait", "--output-format", "json"],
      { maxBuffer: 16 * 1024 * 1024 },
    ));
  } catch (error) {
    throw new Error(`notarytool submit failed: ${`${error.stderr ?? ""}${error.stdout ?? ""}`.trim() || error.message}`);
  }
  const submission = JSON.parse(stdout);
  if (submission.status !== "Accepted") {
    throw new Error(
      `Notarization ended as ${submission.status} (submission ${submission.id}); ` +
        `xcrun notarytool log ${submission.id} --keychain-profile "${notaryProfile}" names the failing binary.`,
    );
  }
  return submission.id;
}

/**
 * Generates the Xcode project, builds `Universal Like Button.app`, signs it inside out
 * with the Hardened Runtime, and creates a compressed `.dmg`. A release also signs,
 * notarizes and staples the disk image, signs it for Sparkle and writes the appcast, and
 * assesses both with Gatekeeper.
 */
export async function packageMacOS(options = {}) {
  const release = options.release === true;
  const configuration = options.configuration ?? "Release";
  const derivedDataPath = path.resolve(options.derivedDataPath ?? path.join(REPOSITORY_DIRECTORY, "build"));
  const environment = options.environment ?? process.env;

  const metadata = await readProjectMetadata(REPOSITORY_DIRECTORY);
  const identities = await readCodeSigningIdentities();
  let signing;
  if (release) {
    // Everything a release needs from this Mac is checked before anything is built.
    const problems = [
      ...(configuration === "Release" ? [] : [`A release is built in the Release configuration, not ${configuration}.`]),
      ...releaseFeedProblems(options),
      ...releaseSigningProblems({
        environment,
        identities,
        notaryProfileProblem: await notaryProfileProblem(environment.APPLE_NOTARY_PROFILE?.trim()),
      }),
    ];
    if (problems.length > 0) {
      throw new Error(`A release cannot be made:\n${problems.map((problem) => `  - ${problem}`).join("\n")}`);
    }
    signing = releaseSigning({ environment, identities });
  } else {
    if (options.feedUrl) assertValidHttpsUrl(options.feedUrl, "--feed-url");
    if (options.downloadUrl) assertValidHttpsUrl(options.downloadUrl, "--download-url");
    signing = developmentSigning({ environment, identities });
  }

  if (!options.skipBuild) {
    await execFileAsync("xcodegen", ["generate"], { cwd: REPOSITORY_DIRECTORY });
    const xcodebuildArguments = buildXcodebuildArguments({
      project: path.join(REPOSITORY_DIRECTORY, "UniversalLikeButton.xcodeproj"),
      configuration,
      derivedDataPath,
      signing,
      copyright: options.copyright,
      feedUrl: options.feedUrl,
      quiet: options.quiet ?? true,
    });
    await execFileAsync("xcodebuild", xcodebuildArguments, { cwd: REPOSITORY_DIRECTORY, maxBuffer: 64 * 1024 * 1024 });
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
  assert.equal(
    await infoPlistValue(appPath, "SUPublicEDKey"),
    metadata.sparklePublicEdKey,
    "The built application's SUPublicEDKey is not SPARKLE_PUBLIC_ED_KEY from project.yml",
  );
  if (release) {
    assert.equal(
      await infoPlistValue(appPath, "SUFeedURL"),
      options.feedUrl,
      "The built application's SUFeedURL is not --feed-url; build it again without --skip-build",
    );
    await assertSparkleKeyMatches({
      derivedDataPath,
      account: options.account,
      expectedPublicKey: metadata.sparklePublicEdKey,
    });
  }

  await signAppInsideOut(appPath, metadata.productName, signing);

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

  let notarySubmission = null;
  if (release) {
    await execFileAsync("codesign", ["--sign", signing.identity, "--timestamp", outputDmg]);
    notarySubmission = await notarize(outputDmg, signing.notaryProfile);
    await execFileAsync("xcrun", ["stapler", "staple", outputDmg]);
    await execFileAsync("xcrun", ["stapler", "validate", outputDmg]);
  }

  // Stapling changes the disk image's bytes, so it is measured and signed for Sparkle after.
  const dmgBytes = await readFile(outputDmg);
  const { size: byteLength } = await stat(outputDmg);
  const sha256 = createHash("sha256").update(dmgBytes).digest("hex");

  let appcast = null;
  if (release || options.downloadUrl) {
    appcast = await generateAppcast({
      archivePath: outputDmg,
      url: options.downloadUrl,
      version: metadata.version,
      build: metadata.build,
      minimumSystemVersion: metadata.minimumSystemVersion,
      signUpdatePath:
        options.signUpdatePath ??
        (await findSparkleTool("sign_update", { searchRoots: [sparkleToolDirectory(derivedDataPath)] })) ??
        undefined,
      edKeyFile: options.edKeyFile,
      account: options.account,
      outputPath: options.appcastOutput,
    });
  }

  if (release) {
    await execFileAsync("spctl", ["--assess", "--type", "open", "--context", "context:primary-signature", "--verbose", outputDmg]);
    await execFileAsync("spctl", ["--assess", "--type", "execute", "--verbose", appPath]);
  }

  return {
    outputDmg,
    appPath,
    version: metadata.version,
    build: metadata.build,
    signingIdentity: signing.name,
    notarySubmission,
    byteLength,
    sha256,
    appcast,
  };
}

export const COMMAND_LINE_OPTIONS = {
  release: { type: "boolean" },
  configuration: { type: "string" },
  "skip-build": { type: "boolean" },
  "derived-data": { type: "string", key: "derivedDataPath" },
  app: { type: "string", key: "appPath" },
  copyright: { type: "string" },
  "feed-url": { type: "string" },
  "download-url": { type: "string" },
  "sign-update": { type: "string", key: "signUpdatePath" },
  "ed-key-file": { type: "string" },
  account: { type: "string" },
  "appcast-output": { type: "string" },
  output: { type: "string" },
};

export const USAGE =
  "Usage: node Scripts/package-macos.mjs [--release] [--configuration Debug|Release] [--skip-build] " +
  "[--derived-data <path>] [--app <app-path>] [--copyright <text>] " +
  "[--feed-url <https-url>] [--download-url <https-url>] " +
  "[--sign-update <path>] [--ed-key-file <path>] [--account <name>] " +
  "[--appcast-output <path>] [--output <dmg-path>]\n" +
  "Signs with APPLE_SIGNING_IDENTITY (or the keychain's first Apple Development identity); " +
  "--release needs a Developer ID Application identity, APPLE_TEAM_ID and APPLE_NOTARY_PROFILE, " +
  "and --feed-url and --download-url.";

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  const options = parseCommandLineOptions(process.argv.slice(2), COMMAND_LINE_OPTIONS, USAGE);
  let result;
  try {
    result = await packageMacOS(options);
  } catch (error) {
    console.error(error.message);
    process.exit(1);
  }
  console.log(
    `Packaged Universal Like Button v${result.version} (${result.build}), signed by ${result.signingIdentity}\n` +
      `  dmg: ${result.outputDmg} (${result.byteLength} bytes)\n` +
      `  sha256: ${result.sha256}`,
  );
  if (result.notarySubmission) console.log(`  notarized: submission ${result.notarySubmission}, stapled`);
  if (result.appcast) console.log(`  appcast: ${result.appcast.outputPath}`);
}
