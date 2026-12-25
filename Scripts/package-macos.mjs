// SPDX-License-Identifier: MIT
// Builds Universal Like Button.app (or a parameterized target via --repo-dir,
// --project-name, --scheme, and --license-public-key), signs it inside out with the
// Hardened Runtime, and packages it into a compressed macOS disk image (.dmg). A release
// (`--release`) is signed with Developer ID, notarized and stapled, assessed via Gatekeeper
// on both the `.dmg` and the mounted `.app`, and its Sparkle 2 appcast.xml is signed after
// stapling.
//
// Signing comes from the environment: APPLE_SIGNING_IDENTITY, APPLE_TEAM_ID and
// APPLE_NOTARY_PROFILE. A development build signs with the keychain's first Apple
// Development identity when APPLE_SIGNING_IDENTITY is unset. An explicit "-" selects ad hoc signing.
//
// Usage:
//   node Scripts/package-macos.mjs [--release] [--configuration Debug|Release] [--skip-build] \
//     [--repo-dir <path>] [--project-name <name>] [--scheme <name>] \
//     [--derived-data <path>] [--app <app-path>] [--copyright "..."] \
//     [--license-public-key <base64>] [--feed-url <https-url>] [--download-url <https-url>] \
//     [--sign-update <path>] [--ed-key-file <path>] [--account <name>] \
//     [--appcast-output <path>] [--homebrew-cask <path>] [--output <dmg-path>]

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { execFile } from "node:child_process";
import { access, mkdtemp, mkdir, link, lstat, realpath, readlink, open, readdir, readFile, rename, rm, symlink, writeFile } from "node:fs/promises";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { promisify } from "node:util";

import {
  REPOSITORY_DIRECTORY,
  isValidExtensionIdentifier,
  isValidPublicEdKey,
  parseProjectMetadata,
  readBuiltAppMetadata,
  readBuiltSafariExtensionMetadata,
  readLicenseKeySetting,
  readProjectMetadata,
  readSafariExtensionProductName,
  readStoreExtensionIdentifier,
} from "./lib/projectMetadata.mjs";
import { packagePath, parsePackagingOptions } from "./package-extension.mjs";
import {
  developmentSigning,
  notaryProfileProblem,
  readCodeSigningIdentities,
  releaseSigning,
  releaseSigningProblems,
} from "./lib/signing.mjs";
import { assertAppcastUrl, findSparkleTool, generateAppcast } from "./generate-appcast.mjs";

const execFileAsync = promisify(execFile);

export { REPOSITORY_DIRECTORY, isValidPublicEdKey, parseProjectMetadata };

const NESTED_BUNDLE_EXTENSIONS = new Set([".xpc", ".app", ".framework", ".appex", ".plugin", ".bundle"]);
const BUNDLE_CODE_SUBDIRECTORIES = ["Frameworks", "PlugIns", "XPCServices", "Library", "MacOS"];
const MACH_O_SIGNABLE_FILE_TYPES = new Set([2, 3, 6, 7, 8]); // MH_EXECUTE, MH_FVMLIB, MH_DYLIB, MH_DYLINKER, MH_BUNDLE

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
      assertAppcastUrl(value, flag);
    } catch (error) {
      problems.push(error.message);
    }
  }
  return problems;
}

/** What stops a release if the Chrome Web Store extension identifier is missing or malformed. */
export function releaseStoreExtensionProblems(storeExtensionIdentifier) {
  if (isValidExtensionIdentifier(storeExtensionIdentifier)) return [];
  const current = storeExtensionIdentifier ? `"${storeExtensionIdentifier}"` : "nil";
  return [
    `Sources/LikeButtonHost/Host/BrowserIntegration.swift must define a 32-character [a-p] storeExtensionIdentifier for a release (currently ${current}).`,
  ];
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
  licensePublicKey,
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
  if (configuration === "Release") buildArguments.push("CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO");
  if (copyright !== undefined && copyright !== null) buildArguments.push(`APP_COPYRIGHT=${copyright}`);
  if (feedUrl) buildArguments.push(`SPARKLE_FEED_URL=${feedUrl}`);
  if (licensePublicKey) buildArguments.push(`ULB_LICENSE_PUBLIC_KEY=${licensePublicKey}`);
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

/** Reads the string `key` of an `Info.plist` if defined, or returns `null` when the key is absent. */
async function optionalPlistStringValue(plistPath, key) {
  try {
    const { stdout } = await execFileAsync("plutil", ["-extract", key, "raw", "-o", "-", plistPath]);
    return stdout.trim();
  } catch {
    return null;
  }
}

/** Returns `true` when `filePath` is a Mach-O executable, shared library, bundle binary, or Universal fat binary. */
export async function isMachOFile(filePath) {
  let handle;
  try {
    handle = await open(filePath, "r");
    const buffer = Buffer.alloc(16);
    const { bytesRead } = await handle.read(buffer, 0, buffer.length, 0);
    if (bytesRead < 4) return false;
    const magicBE = buffer.readUInt32BE(0);
    const magicLE = buffer.readUInt32LE(0);
    if (magicBE === 0xfeedface || magicBE === 0xfeedfacf) {
      return bytesRead >= 16 && MACH_O_SIGNABLE_FILE_TYPES.has(buffer.readUInt32BE(12));
    }
    if (magicLE === 0xfeedface || magicLE === 0xfeedfacf) {
      return bytesRead >= 16 && MACH_O_SIGNABLE_FILE_TYPES.has(buffer.readUInt32LE(12));
    }
    if (magicBE === 0xcafebabe || magicBE === 0xcafebabf) {
      if (bytesRead < 8) return false;
      const fatArchCount = buffer.readUInt32BE(4);
      // Java .class files also start with 0xCAFEBABE, followed by minor + major (>= 45) version.
      return fatArchCount >= 1 && fatArchCount <= 20;
    }
    if (magicLE === 0xcafebabe || magicLE === 0xcafebabf) {
      if (bytesRead < 8) return false;
      const fatArchCount = buffer.readUInt32LE(4);
      return fatArchCount >= 1 && fatArchCount <= 20;
    }
    return false;
  } catch {
    return false;
  } finally {
    await handle?.close();
  }
}

async function bundleExecutableName(bundlePath, fallbackName) {
  const candidates = [
    path.join(bundlePath, "Contents", "Info.plist"),
    path.join(bundlePath, "Resources", "Info.plist"),
    path.join(bundlePath, "Info.plist"),
  ];
  for (const plistPath of candidates) {
    if (!(await exists(plistPath))) continue;
    const value = await optionalPlistStringValue(plistPath, "CFBundleExecutable");
    if (value) {
      assertFileName(value);
      return value;
    }
  }
  return fallbackName;
}

function isNestedBundleDirectory(entry) {
  return entry.isDirectory() && NESTED_BUNDLE_EXTENSIONS.has(path.extname(entry.name));
}

function shouldPreserveTargetEntitlements(targetPath) {
  const extension = path.extname(targetPath);
  if (NESTED_BUNDLE_EXTENSIONS.has(extension)) return true;
  return targetPath.split(path.sep).includes("Sparkle.framework");
}

/**
 * Recursively discovers all nested `.xpc`, `.app`, `.framework`, `.appex`, `.plugin`, `.bundle`,
 * `.dylib`, and Mach-O executables inside `Contents/{Frameworks,PlugIns,XPCServices,Library,MacOS}`
 * of `appPath`, ordered deepest-first so inner code is always signed before enclosing bundles.
 */
function assertFileName(name) {
  assert.ok(typeof name === "string" && name.trim() && !name.startsWith("-") && name !== "." && name !== ".." && !/[\/\\:\x00-\x1f]/.test(name), "invalid bundle path component");
}

async function validateBundle(appPath) {
  assert.ok((await lstat(appPath)).isDirectory(), "bundle must be a directory");
  const root = await realpath(appPath);
  async function visit(directory) {
    for (const entry of await readdir(directory, { withFileTypes: true })) {
      const file = path.join(directory, entry.name);
      if (entry.isDirectory()) await visit(file);
      else if (entry.isSymbolicLink()) {
        const target = await readlink(file);
        assert.ok(!path.isAbsolute(target) && !target.split(path.sep).includes(".."), "unsafe bundle symlink");
        const relative = path.relative(root, await realpath(file));
        assert.ok(relative && !relative.startsWith(".." + path.sep) && relative !== "..", "symlink leaves bundle");
      } else assert.ok(entry.isFile(), "unexpected bundle entry");
    }
  }
  await visit(root);
}

export async function nestedSigningTargets(appPath, productName) {
  const normalizedApp = await packagePath(appPath);
  await validateBundle(normalizedApp);
  const discovered = [];

  async function scanFrameworkDirectory(directoryPath, frameworkMainExecutableName, isVersionRoot) {
    const entries = (await readdir(directoryPath, { withFileTypes: true })).sort((a, b) =>
      a.name.localeCompare(b.name),
    );
    for (const entry of entries) {
      if (entry.isSymbolicLink()) continue;
      if (entry.name === "_CodeSignature") continue;
      const entryPath = path.join(directoryPath, entry.name);
      if (isNestedBundleDirectory(entry)) {
        await collectInsideBundle(entryPath, null);
        discovered.push(entryPath);
      } else if (entry.isDirectory()) {
        if (entry.name === "Versions") {
          const versions = (await readdir(entryPath, { withFileTypes: true })).sort((a, b) =>
            a.name.localeCompare(b.name),
          );
          for (const versionEntry of versions) {
            if (versionEntry.isSymbolicLink() || !versionEntry.isDirectory()) continue;
            const versionDir = path.join(entryPath, versionEntry.name);
            const versionExec = await bundleExecutableName(versionDir, frameworkMainExecutableName);
            await scanFrameworkDirectory(versionDir, versionExec, true);
          }
        } else {
          await scanFrameworkDirectory(entryPath, frameworkMainExecutableName, false);
        }
      } else if (entry.isFile()) {
        // The framework's own main shared library is signed when signing the `.framework` bundle.
        if (isVersionRoot && entry.name === frameworkMainExecutableName) continue;
        if (entry.name.endsWith(".dylib") || (await isMachOFile(entryPath))) {
          discovered.push(entryPath);
        }
      }
    }
  }

  async function scanBundleSubdirectory(directoryPath, mainExecutablePath) {
    const entries = (await readdir(directoryPath, { withFileTypes: true })).sort((a, b) =>
      a.name.localeCompare(b.name),
    );
    for (const entry of entries) {
      if (entry.isSymbolicLink()) continue;
      if (entry.name === "_CodeSignature") continue;
      const entryPath = path.join(directoryPath, entry.name);
      if (isNestedBundleDirectory(entry)) {
        await collectInsideBundle(entryPath, null);
        discovered.push(entryPath);
      } else if (entry.isDirectory()) {
        await scanBundleSubdirectory(entryPath, mainExecutablePath);
      } else if (entry.isFile()) {
        if (mainExecutablePath && entryPath === mainExecutablePath) continue;
        if (entry.name.endsWith(".dylib") || (await isMachOFile(entryPath))) {
          discovered.push(entryPath);
        }
      }
    }
  }

  async function collectInsideBundle(bundlePath, explicitMainExecutableName) {
    const extension = path.extname(bundlePath);
    if (extension === ".framework") {
      const frameworkExecName = await bundleExecutableName(bundlePath, path.basename(bundlePath, ".framework"));
      await scanFrameworkDirectory(bundlePath, frameworkExecName, true);
      return;
    }

    const fallbackName = explicitMainExecutableName ?? path.basename(bundlePath, extension);
    const execName = await bundleExecutableName(bundlePath, fallbackName);
    const contentsDir = path.join(bundlePath, "Contents");
    if (await exists(contentsDir)) {
      for (const subdir of BUNDLE_CODE_SUBDIRECTORIES) {
        const subdirPath = path.join(contentsDir, subdir);
        if (!(await exists(subdirPath))) continue;
        const mainExecutablePath =
          subdir === "MacOS" ? path.join(subdirPath, execName) : null;
        await scanBundleSubdirectory(subdirPath, mainExecutablePath);
        if (subdir === "MacOS" && explicitMainExecutableName && explicitMainExecutableName !== execName) {
          // Ensure an overridden productName executable is never signed before its enclosing bundle.
          const altPath = path.join(subdirPath, explicitMainExecutableName);
          const index = discovered.indexOf(altPath);
          if (index >= 0) discovered.splice(index, 1);
        }
      }
    } else if (extension === ".bundle") {
      await scanBundleSubdirectory(bundlePath, path.join(bundlePath, execName));
    }
  }

  await collectInsideBundle(normalizedApp, productName);

  const relativeComponents = (targetPath) => path.relative(normalizedApp, targetPath).split(path.sep);
  return discovered
    .sort((a, b) => {
      const aParts = relativeComponents(a);
      const bParts = relativeComponents(b);
      if (bParts.length !== aParts.length) return bParts.length - aParts.length;
      const aInMacOS = aParts[0] === "Contents" && aParts[1] === "MacOS" ? 1 : 0;
      const bInMacOS = bParts[0] === "Contents" && bParts[1] === "MacOS" ? 1 : 0;
      if (aInMacOS !== bInMacOS) return aInMacOS - bInMacOS;
      const aIsBundle = NESTED_BUNDLE_EXTENSIONS.has(path.extname(a)) ? 1 : 0;
      const bIsBundle = NESTED_BUNDLE_EXTENSIONS.has(path.extname(b)) ? 1 : 0;
      if (aIsBundle !== bIsBundle) return aIsBundle - bIsBundle;
      return a.localeCompare(b);
    })
    .map((targetPath) => ({
      path: targetPath,
      preserveEntitlements: shouldPreserveTargetEntitlements(targetPath),
    }));
}

/**
 * Signs the bundle innermost first: all nested `.xpc`, `.app`, `.framework`, `.appex`,
 * `.plugin`, `.bundle`, `.dylib`, and Mach-O executables inside `Contents/{Frameworks,PlugIns,
 * XPCServices,Library,MacOS}` deepest-first (preserving entitlements on Sparkle components
 * and nested bundles), then the application bundle itself, and verifies with `--deep --strict`.
 */
async function signAppInsideOut(appPath, productName, signing) {
  const frameworkPath = path.join(appPath, "Contents", "Frameworks", "Sparkle.framework");
  for (const expectedSparkleTarget of sparkleInnerSigningOrder(frameworkPath)) {
    assert.ok(await exists(expectedSparkleTarget), `Expected Sparkle component missing: ${expectedSparkleTarget}`);
  }
  const targets = await nestedSigningTargets(appPath, productName);
  for (const target of targets) {
    await execFileAsync(
      "codesign",
      codesignArguments(signing, target.path, { preserveEntitlements: target.preserveEntitlements }),
    );
  }
  await execFileAsync("codesign", codesignArguments(signing, appPath));
  await execFileAsync("codesign", ["--verify", "--deep", "--strict", "--verbose=2", appPath]);
  if (signing.timestamp) {
    const inspected = [appPath, ...targets.filter((target) => target.preserveEntitlements).map((target) => target.path)];
    for (const targetPath of inspected) {
      const { stdout } = await execFileAsync("codesign", ["-d", "--entitlements", "-", "--xml", targetPath]);
      assert.ok(
        !stdout.includes("com.apple.security.get-task-allow"),
        `Release binary carries forbidden com.apple.security.get-task-allow entitlement: ${targetPath}; rebuild without --skip-build`,
      );
    }
  }
}

/** Validates `--license-public-key` and the built `Info.plist`'s `ULBLicensePublicKey`. */
export function validateBuiltLicensePublicKey({ configuredLicensePublicKey, builtLicensePublicKey, release }) {
  if (configuredLicensePublicKey !== undefined) {
    assert.ok(
      isValidPublicEdKey(configuredLicensePublicKey),
      "--license-public-key must be a base64-encoded 32-byte Ed25519 public key",
    );
    assert.ok(
      builtLicensePublicKey !== null && builtLicensePublicKey !== undefined,
      "Built application's Info.plist does not define ULBLicensePublicKey",
    );
    assert.equal(
      builtLicensePublicKey,
      configuredLicensePublicKey.trim(),
      "The built application's ULBLicensePublicKey does not match --license-public-key; build it again without --skip-build",
    );
  }
  if (release && builtLicensePublicKey !== null && builtLicensePublicKey !== undefined) {
    assert.ok(
      configuredLicensePublicKey !== undefined,
      "--license-public-key is required for a release when the built Info.plist defines ULBLicensePublicKey",
    );
    assert.ok(
      isValidPublicEdKey(builtLicensePublicKey),
      "The built application's ULBLicensePublicKey is not a valid base64-encoded 32-byte Ed25519 public key",
    );
    assert.equal(
      builtLicensePublicKey,
      configuredLicensePublicKey.trim(),
      "The built application's ULBLicensePublicKey does not match --license-public-key",
    );
  }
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
 * Renders a Homebrew Cask definition for Universal Like Button matching `fluffyrabbot/homebrew-tap`
 * conventions while strictly keeping `~/Universal Like Button` out of `zap trash`.
 */
export function renderHomebrewCask({
  version,
  sha256,
  downloadUrl,
  appName = "Universal Like Button.app",
  bundleIdentifier = "com.memorysynchub.universal-like-button",
  homepage = "https://memorysynchub.com/universal-like-button/",
} = {}) {
  assert.ok(typeof version === "string" && /^[0-9A-Za-z._-]+$/.test(version), `Invalid cask version: ${version}`);
  assert.ok(typeof sha256 === "string" && /^[0-9a-f]{64}$/.test(sha256), `Invalid cask sha256: ${sha256}`);
  assert.ok(typeof downloadUrl === "string" && downloadUrl.startsWith("https://"), `Invalid cask downloadUrl: ${downloadUrl}`);
  assert.ok(!/["\\\n\r]/.test(appName), "Invalid appName");
  assert.ok(!/["\\\n\r]/.test(bundleIdentifier), "Invalid bundleIdentifier");
  assert.ok(!/["\\\n\r]/.test(homepage), "Invalid homepage");
  const expectedGithubUrl = `https://github.com/fluffyrabbot/ulb/releases/download/v${version}/UniversalLikeButton-${version}.dmg`;
  const urlLine =
    downloadUrl === expectedGithubUrl
      ? '  url "https://github.com/fluffyrabbot/ulb/releases/download/v#{version}/UniversalLikeButton-#{version}.dmg"'
      : `  url "${downloadUrl.replaceAll('"', '\\"')}"`;
  return `cask "universal-like-button" do
  version "${version}"
  sha256 "${sha256}"

${urlLine}
  name "Universal Like Button"
  desc "Drag photos, links, files, and text into reaction folders in Finder"
  homepage "${homepage}"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on macos: :sonoma
  depends_on arch: :arm64

  app "${appName}"

  uninstall quit: "${bundleIdentifier}"

  zap trash: [
    "~/Library/Application Support/${bundleIdentifier}",
    "~/Library/Caches/${bundleIdentifier}",
    "~/Library/HTTPStorages/${bundleIdentifier}",
    "~/Library/Preferences/${bundleIdentifier}.plist",
    "~/Library/Saved Application State/${bundleIdentifier}.savedState",
  ]
end
`;
}

/**
 * Generates the Xcode project, builds `Universal Like Button.app`, signs it inside out
 * with the Hardened Runtime, and creates a compressed `.dmg`. A release also signs,
 * notarizes and staples the disk image, signs it for Sparkle and writes the appcast, and
 * assesses both the `.dmg` and the mounted `.app` inside it with Gatekeeper.
 */
export async function packageMacOS(options = {}) {
  const release = options.release === true;
  const configuration = options.configuration ?? "Release";
  const repoDir = await packagePath(options.repoDir ?? REPOSITORY_DIRECTORY);
  const projectName = options.projectName ?? "UniversalLikeButton";
  const scheme = options.scheme ?? "UniversalLikeButton";
  const licensePublicKey =
    options.licensePublicKey !== undefined ? String(options.licensePublicKey).trim() : undefined;
  const derivedDataPath = await packagePath(options.derivedDataPath ?? path.join(repoDir, "build"));
  const environment = options.environment ?? process.env;

  assert.ok(projectName.trim().length > 0, "--project-name must not be empty");
  assertFileName(scheme);

  const metadata = await readProjectMetadata(repoDir);
  const licenseKeySetting = await readLicenseKeySetting(repoDir);
  for (const name of [projectName, configuration, metadata.productName, metadata.version]) assertFileName(name);
  const identities = !release && environment.APPLE_SIGNING_IDENTITY?.trim() === "-" ? [] : await readCodeSigningIdentities();
  let signing;
  if (release) {
    // Everything a release needs from this Mac is checked before anything is built.
    const storeExtensionIdentifier = await readStoreExtensionIdentifier(REPOSITORY_DIRECTORY);
    const licenseProblems = [];
    if (licensePublicKey !== undefined && !isValidPublicEdKey(licensePublicKey)) {
      licenseProblems.push("--license-public-key must be a base64-encoded 32-byte Ed25519 public key.");
    } else if (licenseKeySetting.defined && licensePublicKey === undefined) {
      licenseProblems.push("--license-public-key is required for a release when project.yml defines ULB_LICENSE_PUBLIC_KEY.");
    }
    const problems = [
      ...(configuration === "Release" ? [] : [`A release is built in the Release configuration, not ${configuration}.`]),
      ...releaseFeedProblems(options),
      ...releaseStoreExtensionProblems(storeExtensionIdentifier),
      ...licenseProblems,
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
    if (licensePublicKey !== undefined && !isValidPublicEdKey(licensePublicKey)) {
      throw new Error("--license-public-key must be a base64-encoded 32-byte Ed25519 public key.");
    }
    if (options.feedUrl) assertAppcastUrl(options.feedUrl, "--feed-url");
    if (options.downloadUrl) assertAppcastUrl(options.downloadUrl, "--download-url");
    signing = developmentSigning({ environment, identities });
  }

  if (!options.skipBuild) {
    await execFileAsync("xcodegen", ["generate"], { cwd: repoDir });
    const xcodebuildArguments = buildXcodebuildArguments({
      project: path.join(repoDir, `${projectName}.xcodeproj`),
      scheme,
      configuration,
      derivedDataPath,
      signing,
      copyright: options.copyright,
      feedUrl: options.feedUrl,
      licensePublicKey,
      quiet: options.quiet ?? true,
    });
    await execFileAsync("xcodebuild", xcodebuildArguments, { cwd: repoDir, maxBuffer: 64 * 1024 * 1024 });
  }

  const appPath = await packagePath(
    options.appPath ?? path.join(derivedDataPath, "Build", "Products", configuration, `${metadata.productName}.app`),
  );
  const dmgBaseName = metadata.productName.replace(/\s+/g, "") || projectName;
  const defaultOutputDir = release
    ? path.join(repoDir, "build", "release")
    : path.join(repoDir, "build", "debug");
  const outputDmg = await packagePath(
    options.output ?? path.join(defaultOutputDir, `${dmgBaseName}-${metadata.version}.dmg`),
  );
  const outputAppcast = release || options.downloadUrl ? await packagePath(
    options.appcastOutput ?? path.join(defaultOutputDir, "appcast.xml"),
  ) : null;
  const outputChecksums = release
    ? await packagePath(path.join(path.dirname(outputDmg), "SHA256SUMS"))
    : null;
  const outputHomebrewCask = release || options.homebrewCaskOutput
    ? await packagePath(options.homebrewCaskOutput ?? path.join(path.dirname(outputDmg), "universal-like-button.rb"))
    : null;
  assert.notEqual(outputDmg, outputAppcast, "appcast would overwrite its archive");
  for (const output of [outputDmg, outputAppcast, outputChecksums, outputHomebrewCask].filter(Boolean)) {
    const relative = path.relative(appPath, output);
    assert.ok(relative.startsWith(".." + path.sep) || path.isAbsolute(relative), "release output must be outside the app bundle");
    await assertReleaseOutput(output);
  }
  await validateBundle(appPath);
  for (const requiredRelative of [
    path.join("Contents", "MacOS", metadata.productName),
    path.join("Contents", "Frameworks", "Sparkle.framework"),
    path.join("Contents", "Info.plist"),
    path.join("Contents", "Resources", "PrivacyInfo.xcprivacy"),
  ]) {
    const requiredPath = path.join(appPath, requiredRelative);
    assert.ok(await exists(requiredPath), `Expected built app asset missing: ${requiredPath}`);
  }
  const built = await readBuiltAppMetadata(appPath, metadata);
  const safariExtensionName = await readSafariExtensionProductName(repoDir);
  if (safariExtensionName) {
    assertFileName(safariExtensionName);
    await readBuiltSafariExtensionMetadata(appPath, safariExtensionName, metadata);
    const safariPrivacyPath = path.join(
      appPath,
      "Contents",
      "PlugIns",
      `${safariExtensionName}.appex`,
      "Contents",
      "Resources",
      "PrivacyInfo.xcprivacy",
    );
    assert.ok(
      await exists(safariPrivacyPath),
      `Expected embedded Safari extension privacy manifest missing: ${safariPrivacyPath}`,
    );
  }
  const builtLicensePublicKey = await optionalPlistStringValue(
    path.join(appPath, "Contents", "Info.plist"),
    "ULBLicensePublicKey",
  );
  validateBuiltLicensePublicKey({
    configuredLicensePublicKey: licensePublicKey,
    builtLicensePublicKey,
    release,
  });

  if (release) {
    assert.equal(
      await infoPlistValue(appPath, "SUFeedURL"),
      options.feedUrl,
      "The built application's SUFeedURL is not --feed-url; build it again without --skip-build",
    );
  }

  await mkdir(path.dirname(outputDmg), { recursive: true });
  const stagingDirectory = await mkdtemp(path.join(path.dirname(outputDmg), ".ulb-release-"));
  let appcastDirectory;
  let mounted = false;
  try {
    const contentsDirectory = path.join(stagingDirectory, "contents");
    await mkdir(contentsDirectory);
    const stagedAppPath = path.join(contentsDirectory, `${metadata.productName}.app`);
    await execFileAsync("ditto", [appPath, stagedAppPath]);
    await signAppInsideOut(stagedAppPath, metadata.productName, signing);
    await symlink("/Applications", path.join(contentsDirectory, "Applications"));

    const stagedDmg = path.join(stagingDirectory, "archive.dmg");
    await execFileAsync("hdiutil", [
      "create", "-volname", metadata.productName, "-srcfolder", contentsDirectory,
      "-format", "UDZO", stagedDmg,
    ]);

    let notarySubmission = null;
    if (release) {
      await execFileAsync("codesign", ["--sign", signing.identity, "--timestamp", stagedDmg]);
      notarySubmission = await notarize(stagedDmg, signing.notaryProfile);
      await execFileAsync("xcrun", ["stapler", "staple", stagedDmg]);
      await execFileAsync("xcrun", ["stapler", "validate", stagedDmg]);
    }

    // Stapling changes the archive bytes. Sparkle signs and verifies the stapled image.
    let appcast = null;
    if (outputAppcast) {
      await mkdir(path.dirname(outputAppcast), { recursive: true });
      appcastDirectory = await mkdtemp(path.join(path.dirname(outputAppcast), ".ulb-appcast-"));
      appcast = await generateAppcast({
        archivePath: stagedDmg,
        appPath: stagedAppPath,
        repoDir,
        url: options.downloadUrl,
        signUpdatePath:
          options.signUpdatePath ??
          (await findSparkleTool("sign_update", { searchRoots: [sparkleToolDirectory(derivedDataPath)] })) ??
          undefined,
        edKeyFile: options.edKeyFile,
        account: options.account,
        outputPath: path.join(appcastDirectory, "appcast.xml"),
      });
    }

    if (release) {
      await execFileAsync("spctl", [
        "--assess", "--type", "open", "--context", "context:primary-signature", "--verbose", stagedDmg,
      ]);
      const mountDirectory = path.join(stagingDirectory, "mount");
      await mkdir(mountDirectory);
      await execFileAsync("hdiutil", ["attach", "-nobrowse", "-readonly", "-mountpoint", mountDirectory, stagedDmg]);
      mounted = true;
      try {
        const mountedAppPath = path.join(mountDirectory, `${metadata.productName}.app`);
        assert.ok(await exists(mountedAppPath), `Expected mounted app missing inside DMG: ${mountedAppPath}`);
        await execFileAsync("spctl", ["--assess", "--type", "execute", "--verbose", mountedAppPath]);
      } finally {
        await execFileAsync("hdiutil", ["detach", mountDirectory]).catch(() =>
          execFileAsync("hdiutil", ["detach", "-force", mountDirectory]));
        mounted = false;
      }
    }

    const dmgBytes = await readFile(stagedDmg);
    const sha256 = createHash("sha256").update(dmgBytes).digest("hex");
    await promoteRelease(stagedDmg, outputDmg, appcast?.outputPath, outputAppcast);
    if (appcast) appcast.outputPath = outputAppcast;
    if (outputChecksums) {
      const stagedChecksums = path.join(stagingDirectory, "SHA256SUMS");
      await writeFile(stagedChecksums, `${sha256}  ${path.basename(outputDmg)}\n`, "utf8");
      await rename(stagedChecksums, outputChecksums);
    }
    if (outputHomebrewCask && options.downloadUrl) {
      await mkdir(path.dirname(outputHomebrewCask), { recursive: true });
      const caskStagingDir = await mkdtemp(path.join(path.dirname(outputHomebrewCask), ".ulb-cask-"));
      try {
        const stagedCask = path.join(caskStagingDir, "universal-like-button.rb");
        const caskText = renderHomebrewCask({
          version: built.version,
          sha256,
          downloadUrl: options.downloadUrl,
          appName: `${metadata.productName}.app`,
        });
        await writeFile(stagedCask, caskText, "utf8");
        await rename(stagedCask, outputHomebrewCask);
      } finally {
        await rm(caskStagingDir, { recursive: true, force: true });
      }
    }
    return {
      outputDmg,
      appPath,
      productName: metadata.productName,
      version: built.version,
      build: built.build,
      signingIdentity: signing.name,
      notarySubmission,
      byteLength: dmgBytes.length,
      sha256,
      appcast,
      checksumsPath: outputChecksums,
      homebrewCaskPath: outputHomebrewCask && options.downloadUrl ? outputHomebrewCask : null,
    };
  } finally {
    if (appcastDirectory) await rm(appcastDirectory, { recursive: true, force: true });
    // Leave the staging directory available for inspection if both detach attempts failed.
    if (!mounted) await rm(stagingDirectory, { recursive: true, force: true });
  }
}

async function assertReleaseOutput(outputPath) {
  const entry = await lstat(outputPath).catch((error) => {
    if (error.code === "ENOENT") return null;
    throw error;
  });
  assert.ok(!entry || entry.isFile(), `Release output must be a regular file: ${outputPath}`);
  return entry !== null;
}

async function promoteRelease(stagedDmg, outputDmg, stagedAppcast, outputAppcast) {
  if (!stagedAppcast) {
    await rename(stagedDmg, outputDmg);
    return;
  }
  const previousDmg = path.join(path.dirname(stagedDmg), "previous", "archive.dmg");
  const hasPreviousDmg = await assertReleaseOutput(outputDmg);
  if (hasPreviousDmg) {
    await mkdir(path.dirname(previousDmg));
    await link(outputDmg, previousDmg);
  }
  await rename(stagedDmg, outputDmg);
  try {
    await rename(stagedAppcast, outputAppcast);
  } catch (error) {
    if (hasPreviousDmg) await rename(previousDmg, outputDmg);
    else await rm(outputDmg);
    throw error;
  }
}

export const COMMAND_LINE_OPTIONS = {
  release: { type: "boolean" },
  configuration: { type: "string" },
  "skip-build": { type: "boolean" },
  "repo-dir": { type: "string" },
  "project-name": { type: "string" },
  scheme: { type: "string" },
  "derived-data": { type: "string", key: "derivedDataPath" },
  app: { type: "string", key: "appPath" },
  copyright: { type: "string" },
  "license-public-key": { type: "string" },
  "feed-url": { type: "string" },
  "download-url": { type: "string" },
  "sign-update": { type: "string", key: "signUpdatePath" },
  "ed-key-file": { type: "string" },
  account: { type: "string" },
  "appcast-output": { type: "string" },
  "homebrew-cask": { type: "string", key: "homebrewCaskOutput" },
  output: { type: "string" },
};

export const USAGE =
  "Usage: node Scripts/package-macos.mjs [--release] [--configuration Debug|Release] [--skip-build] " +
  "[--repo-dir <path>] [--project-name <name>] [--scheme <name>] " +
  "[--derived-data <path>] [--app <app-path>] [--copyright <text>] [--license-public-key <base64>] " +
  "[--feed-url <https-url>] [--download-url <https-url>] " +
  "[--sign-update <path>] [--ed-key-file <path>] [--account <name>] " +
  "[--appcast-output <path>] [--homebrew-cask <path>] [--output <dmg-path>]\n" +
  "Signs with APPLE_SIGNING_IDENTITY (or the keychain's first Apple Development identity); " +
  "--release needs a Developer ID Application identity, APPLE_TEAM_ID and APPLE_NOTARY_PROFILE, " +
  "and --feed-url and --download-url.";

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  const options = parsePackagingOptions(process.argv.slice(2), COMMAND_LINE_OPTIONS, USAGE);
  let result;
  try {
    result = await packageMacOS(options);
  } catch (error) {
    console.error(error.message);
    process.exit(1);
  }
  console.log(
    `Packaged ${result.productName} v${result.version} (${result.build}), signed by ${result.signingIdentity}\n` +
      `  dmg: ${result.outputDmg} (${result.byteLength} bytes)\n` +
      `  sha256: ${result.sha256}`,
  );
  if (result.notarySubmission) console.log(`  notarized: submission ${result.notarySubmission}, stapled`);
  if (result.appcast) console.log(`  appcast: ${result.appcast.outputPath}`);
  if (result.checksumsPath) console.log(`  checksums: ${result.checksumsPath}`);
  if (result.homebrewCaskPath) console.log(`  homebrew-cask: ${result.homebrewCaskPath}`);
}
