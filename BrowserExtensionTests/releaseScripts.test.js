import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { generateKeyPairSync, sign } from "node:crypto";
import { mkdir, mkdtemp, readFile, readdir, rm, symlink, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { pathToFileURL } from "node:url";
import { promisify } from "node:util";

import { parseCommandLineOptions } from "../Scripts/lib/commandLine.mjs";
import {
  REPOSITORY_DIRECTORY,
  isValidExtensionIdentifier,
  isValidPublicEdKey,
  parseAllProjectSettings,
  parseSafariExtensionProductName,
  parseStoreExtensionIdentifier,
  readLicenseKeySetting,
  readProjectMetadata,
  readStoreExtensionIdentifier,
} from "../Scripts/lib/projectMetadata.mjs";
import { release } from "../docs/release.js";
import { repositoryDirectory } from "./support.js";
import {
  escapeXml,
  generateAppcast,
  isValidEdSignature,
  parseSignUpdateOutput,
  renderAppcastXml,
  buildAppcastItemXml,
} from "../Scripts/generate-appcast.mjs";
import {
  COMMAND_LINE_OPTIONS as PACKAGE_MACOS_OPTIONS,
  buildXcodebuildArguments,
  codesignArguments,
  isMachOFile,
  nestedSigningTargets,
  parseProjectMetadata,
  releaseFeedProblems,
  releaseStoreExtensionProblems,
  sparkleInnerSigningOrder,
  validateBuiltLicensePublicKey,
} from "../Scripts/package-macos.mjs";
import {
  developmentSigning,
  parseCodeSigningIdentities,
  releaseSigning,
  releaseSigningProblems,
} from "../Scripts/lib/signing.mjs";

const VALID_ED_SIGNATURE = Buffer.alloc(64, 0x3b).toString("base64");
const VALID_PUBLIC_ED_KEY = Buffer.alloc(32, 0x19).toString("base64");
const VALID_STORE_EXTENSION_ID = "abcdefghijklmnopabcdefghijklmnop";

/** Writes a minimal 32-byte 64-bit little-endian Mach-O header (`MH_EXECUTE` = 2 or `MH_DYLIB` = 6). */
async function writeSyntheticMachO(filePath, fileType = 2) {
  await mkdir(path.dirname(filePath), { recursive: true });
  const header = Buffer.alloc(32);
  header.writeUInt32LE(0xfeedfacf, 0); // MH_MAGIC_64
  header.writeUInt32LE(fileType, 12);
  await writeFile(filePath, header);
}

async function writePlistExecutable(plistPath, executableName) {
  await mkdir(path.dirname(plistPath), { recursive: true });
  await writeFile(
    plistPath,
    `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>${executableName}</string></dict></plist>\n`,
    "utf8",
  );
}

test("escapeXml and signature helpers validate Sparkle Ed25519 outputs", () => {
  assert.equal(escapeXml(`A & <B> "C" 'D'`), "A &amp; &lt;B&gt; &quot;C&quot; &apos;D&apos;");
  assert.equal(isValidEdSignature(VALID_ED_SIGNATURE), true);
  assert.equal(isValidEdSignature(Buffer.alloc(32, 1).toString("base64")), false);
  assert.equal(isValidEdSignature("not-valid!"), false);
  assert.equal(isValidEdSignature(""), false);

  const parsed = parseSignUpdateOutput(
    `sparkle:edSignature="${VALID_ED_SIGNATURE}" length="1234567"\n`,
  );
  assert.deepEqual(parsed, { edSignature: VALID_ED_SIGNATURE, length: 1234567 });
  assert.throws(() => parseSignUpdateOutput("no signature here"), /sparkle:edSignature/);
});

test("isValidPublicEdKey and validateBuiltLicensePublicKey enforce 32-byte base64 license keys", () => {
  assert.equal(isValidPublicEdKey(VALID_PUBLIC_ED_KEY), true);
  assert.equal(isValidPublicEdKey("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="), true);
  assert.equal(isValidPublicEdKey("g1qgCwcmNzSlptCz1nCEgfN9/mGeg897jVnffyp3E/g="), true);
  assert.equal(isValidPublicEdKey(""), false);
  assert.equal(isValidPublicEdKey("   "), false);
  assert.equal(isValidPublicEdKey("$(ULB_LICENSE_PUBLIC_KEY)"), false);
  assert.equal(isValidPublicEdKey("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"), false);
  assert.equal(isValidPublicEdKey(Buffer.alloc(31, 0x19).toString("base64")), false);
  assert.equal(isValidPublicEdKey(Buffer.alloc(33, 0x19).toString("base64")), false);
  assert.equal(isValidPublicEdKey("not-valid!"), false);
  assert.equal(isValidPublicEdKey(null), false);

  validateBuiltLicensePublicKey({
    configuredLicensePublicKey: VALID_PUBLIC_ED_KEY,
    builtLicensePublicKey: VALID_PUBLIC_ED_KEY,
    release: false,
  });
  validateBuiltLicensePublicKey({
    configuredLicensePublicKey: VALID_PUBLIC_ED_KEY,
    builtLicensePublicKey: VALID_PUBLIC_ED_KEY,
    release: true,
  });
  validateBuiltLicensePublicKey({
    configuredLicensePublicKey: undefined,
    builtLicensePublicKey: null,
    release: true,
  });

  assert.throws(
    () =>
      validateBuiltLicensePublicKey({
        configuredLicensePublicKey: "bad-key",
        builtLicensePublicKey: "bad-key",
        release: false,
      }),
    /--license-public-key must be a base64-encoded 32-byte/,
  );
  assert.throws(
    () =>
      validateBuiltLicensePublicKey({
        configuredLicensePublicKey: VALID_PUBLIC_ED_KEY,
        builtLicensePublicKey: null,
        release: false,
      }),
    /does not define ULBLicensePublicKey/,
  );
  assert.throws(
    () =>
      validateBuiltLicensePublicKey({
        configuredLicensePublicKey: VALID_PUBLIC_ED_KEY,
        builtLicensePublicKey: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
        release: false,
      }),
    /does not match --license-public-key/,
  );
  assert.throws(
    () =>
      validateBuiltLicensePublicKey({
        configuredLicensePublicKey: undefined,
        builtLicensePublicKey: "",
        release: true,
      }),
    /--license-public-key is required for a release/,
  );
  assert.throws(
    () =>
      validateBuiltLicensePublicKey({
        configuredLicensePublicKey: undefined,
        builtLicensePublicKey: VALID_PUBLIC_ED_KEY,
        release: true,
      }),
    /--license-public-key is required for a release/,
  );
});

const execFileAsync = promisify(execFile);
const releaseToolingSkip = process.platform === "win32" ? "Uses POSIX command fixtures" : false;

async function releaseFixture(context) {
  const directory = await mkdtemp(path.join(os.tmpdir(), "ulb-release-test-"));
  context.after(() => rm(directory, { recursive: true, force: true }));
  const tools = path.join(directory, "tools");
  const app = path.join(directory, "Universal Like Button.app");
  const archive = path.join(directory, "release.dmg");
  const appcast = path.join(directory, "appcast.xml");
  const keyFile = path.join(directory, "signing.pem");
  const wrongKeyFile = path.join(directory, "wrong.pem");
  const signingKey = generateKeyPairSync("ed25519");
  const wrongKey = generateKeyPairSync("ed25519");
  const publicKey = signingKey.publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("base64");
  const project = (await readFile(path.join(repositoryDirectory, "project.yml"), "utf8"))
    .replace(/^( *SPARKLE_PUBLIC_ED_KEY:).*$/m, `$1 "${publicKey}"`);
  const built = parseProjectMetadata(project);
  const safariExtensionName = parseSafariExtensionProductName(project);
  const feed = "https://example.com/appcast.xml";
  const download = "https://example.com/release.dmg";
  const identity = "Developer ID Application: Test Fixture (TESTTEAM01)";
  const writePlist = async ({ version = built.version, build = built.build } = {}) => {
    const plist = {
      CFBundleExecutable: built.productName,
      CFBundleShortVersionString: version,
      CFBundleVersion: build,
      CFBundleIdentifier: built.bundleIdentifier,
      LSMinimumSystemVersion: built.minimumSystemVersion,
      SUPublicEDKey: publicKey,
      SUFeedURL: feed,
    };
    await writeFile(path.join(app, "Contents", "Info.plist"), `<?xml version="1.0"?>
<plist version="1.0"><dict>${Object.entries(plist)
  .map(([key, value]) => `<key>${key}</key><string>${value}</string>`).join("")}</dict></plist>`);
    await mkdir(path.join(app, "Contents", "Resources"), { recursive: true });
    await writeFile(
      path.join(app, "Contents", "Resources", "PrivacyInfo.xcprivacy"),
      `<?xml version="1.0"?><plist version="1.0"><dict><key>NSPrivacyTracking</key><false/></dict></plist>`,
    );
  };
  const writeSafariPlist = async ({ version = built.version, build = built.build } = {}) => {
    if (!safariExtensionName) return;
    const appex = path.join(app, "Contents", "PlugIns", `${safariExtensionName}.appex`);
    await writeSyntheticMachO(path.join(appex, "Contents", "MacOS", safariExtensionName));
    const plist = {
      CFBundleExecutable: safariExtensionName,
      CFBundleShortVersionString: version,
      CFBundleVersion: build,
    };
    await writeFile(path.join(appex, "Contents", "Info.plist"), `<?xml version="1.0"?>
<plist version="1.0"><dict>${Object.entries(plist)
  .map(([key, value]) => `<key>${key}</key><string>${value}</string>`).join("")}</dict></plist>`);
    await mkdir(path.join(appex, "Contents", "Resources"), { recursive: true });
    await writeFile(
      path.join(appex, "Contents", "Resources", "PrivacyInfo.xcprivacy"),
      `<?xml version="1.0"?><plist version="1.0"><dict><key>NSPrivacyTracking</key><false/></dict></plist>`,
    );
  };
  await mkdir(tools);
  await writeFile(path.join(directory, "project.yml"), project);
  await writeSyntheticMachO(path.join(app, "Contents", "MacOS", built.productName));
  for (const target of sparkleInnerSigningOrder(path.join(app, "Contents", "Frameworks", "Sparkle.framework"))) {
    if (target.endsWith("/Autoupdate")) await writeSyntheticMachO(target);
    else await mkdir(target, { recursive: true });
  }
  await writePlist();
  await writeSafariPlist();
  const archiveBytes = Buffer.from("original disk image");
  await writeFile(archive, archiveBytes);
  await writeFile(appcast, "original appcast");
  await writeFile(keyFile, signingKey.privateKey.export({ type: "pkcs8", format: "pem" }));
  await writeFile(wrongKeyFile, wrongKey.privateKey.export({ type: "pkcs8", format: "pem" }));

  // Stand-ins for platform tools. The fixture signs the staged bytes with real Ed25519 keys.
  const commands = path.join(tools, "commands.mjs");
  await writeFile(commands, `
import { sign } from "node:crypto";
import { appendFileSync, cpSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
const [tool, ...args] = process.argv.slice(2);
const last = args.at(-1);
switch (tool) {
  case "plutil": {
    const text = readFileSync(last, "utf8");
    const field = new RegExp("<key>" + args[1] + "</key><string>([^<]*)</string>").exec(text);
    if (!field) process.exit(1);
    console.log(field[1]);
    break;
  }
  case "security":
    console.log('1) ' + "A".repeat(40) + ' "' + process.env.APPLE_SIGNING_IDENTITY + '"');
    break;
  case "ditto":
    cpSync(args[0], last, { recursive: true });
    break;
  case "hdiutil":
    if (args[0] === "create") writeFileSync(last, "unsigned image");
    if (args[0] === "attach") mkdirSync(path.join(args[args.indexOf("-mountpoint") + 1], "Universal Like Button.app"));
    break;
  case "xcrun":
    if (args[1] === "submit") console.log(JSON.stringify({ status: "Accepted", id: "fixture" }));
    if (args[1] === "staple") appendFileSync(last, " with notary staple");
    break;
  case "spctl":
    if (process.env.ULB_TEST_FAIL_GATEKEEPER === "1" && args.includes("execute")) {
      console.error("fixture Gatekeeper rejected the mounted app");
      process.exit(1);
    }
    break;
  case "sign_update": {
    if (args[0] !== "--ed-key-file" || args.length !== 3) process.exit(2);
    const archive = readFileSync(last);
    const signature = sign(null, archive, readFileSync(args[1])).toString("base64");
    console.log('sparkle:edSignature="' + signature + '" length="' + archive.length + '"');
    break;
  }
  case "codesign":
    if (process.env.ULB_TEST_GET_TASK_ALLOW === "1" && args.includes("--entitlements")) {
      console.log("<plist><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>");
    }
    break;
  default:
    process.exit(2);
}
`);
  for (const tool of ["plutil", "security", "ditto", "hdiutil", "xcrun", "spctl", "sign_update", "codesign"]) {
    await writeFile(path.join(tools, tool), `#!/bin/sh
exec "${process.execPath}" "${commands}" "${tool}" "$@"
`, { mode: 0o755 });
  }
  const environment = {
    ...process.env,
    PATH: tools + path.delimiter + process.env.PATH,
    SPARKLE_BIN_DIR: tools,
    APPLE_SIGNING_IDENTITY: identity,
    APPLE_TEAM_ID: "TESTTEAM01",
    APPLE_NOTARY_PROFILE: "fixture",
  };
  const run = (script, args, env = {}) => execFileAsync(process.execPath, [
    path.join(repositoryDirectory, "Scripts", script), ...args,
  ], { cwd: directory, env: { ...environment, ...env } });
  const packageRelease = (key = keyFile, env = {}) => run("package-macos.mjs", [
    "--release", "--skip-build", "--repo-dir", directory, "--app", app, "--output", archive,
    "--feed-url", feed, "--download-url", download, "--appcast-output", appcast,
    "--ed-key-file", key, "--account", "unused-fixture-account",
  ], env);
  return {
    directory, app, archive, appcast, built, download, run, packageRelease,
    writePlist, writeSafariPlist, wrongKeyFile, archiveBytes, signingKey,
  };
}

test("a release verifies the Sparkle signature over the final stapled DMG", { skip: releaseToolingSkip }, async (context) => {
  const fixture = await releaseFixture(context);
  await fixture.packageRelease();
  const archive = await readFile(fixture.archive);
  assert.equal(archive.toString(), "unsigned image with notary staple");
  const xml = await readFile(fixture.appcast, "utf8");
  assert.match(xml, /<rss version="2\.0" xmlns:sparkle=/);
  for (const [tag, value] of [
    ["version", fixture.built.build],
    ["shortVersionString", fixture.built.version],
    ["minimumSystemVersion", fixture.built.minimumSystemVersion],
  ]) {
    assert.ok(xml.includes(`<sparkle:${tag}>${value}</sparkle:${tag}>`));
  }
  assert.ok(xml.includes(`length="${archive.length}"`));
  assert.ok(xml.includes(`sparkle:edSignature="${sign(null, archive, fixture.signingKey.privateKey).toString("base64")}"`));
});

test("a well-formed Sparkle signature made with the wrong key file is rejected", { skip: releaseToolingSkip }, async (context) => {
  const fixture = await releaseFixture(context);
  await assert.rejects(fixture.packageRelease(fixture.wrongKeyFile), /Ed25519 signature.*SUPublicEDKey/);
  assert.deepEqual(await readFile(fixture.archive), fixture.archiveBytes);
  assert.equal(await readFile(fixture.appcast, "utf8"), "original appcast");
});

test("release packaging rejects a stale prebuilt plist version and build", { skip: releaseToolingSkip }, async (context) => {
  const fixture = await releaseFixture(context);
  await fixture.writePlist({ version: "999.99.0", build: "999" });
  await assert.rejects(fixture.packageRelease(), /Info\.plist disagrees with project\.yml for CFBundleShortVersionString, CFBundleVersion/);
});

test("release packaging rejects a stale or missing embedded Safari extension", { skip: releaseToolingSkip }, async (context) => {
  const fixture = await releaseFixture(context);
  await fixture.writeSafariPlist({ version: "999.99.0", build: "999" });
  await assert.rejects(
    fixture.packageRelease(),
    /Embedded Safari extension's Info\.plist disagrees with project\.yml for CFBundleShortVersionString, CFBundleVersion/,
  );

  await rm(path.join(fixture.app, "Contents", "PlugIns"), { recursive: true, force: true });
  await assert.rejects(
    fixture.packageRelease(),
    /Expected embedded Safari Web Extension Info\.plist missing or unreadable/,
  );
});

test("release packaging rejects missing PrivacyInfo.xcprivacy on app or Safari extension", { skip: releaseToolingSkip }, async (context) => {
  const fixture = await releaseFixture(context);
  const safariPrivacy = path.join(
    fixture.app,
    "Contents",
    "PlugIns",
    "Universal Like Button Safari Extension.appex",
    "Contents",
    "Resources",
    "PrivacyInfo.xcprivacy",
  );
  await rm(safariPrivacy);
  await assert.rejects(fixture.packageRelease(), /Expected embedded Safari extension privacy manifest missing/);

  const appPrivacy = path.join(fixture.app, "Contents", "Resources", "PrivacyInfo.xcprivacy");
  await rm(appPrivacy);
  await assert.rejects(fixture.packageRelease(), /Expected built app asset missing:.*PrivacyInfo\.xcprivacy/);
});

test("macOS, iOS, release metadata, and BuildVersion.fallback stay in version and build lockstep", async () => {
  const macProject = await readFile(path.join(repositoryDirectory, "project.yml"), "utf8");
  const iosProject = await readFile(path.join(repositoryDirectory, "iOS", "project.yml"), "utf8");
  const buildVersionSwift = await readFile(
    path.join(repositoryDirectory, "Sources", "LikeButtonHost", "Commands", "BuildVersion.swift"),
    "utf8",
  );
  const metadata = parseProjectMetadata(macProject);

  assert.equal(parseSafariExtensionProductName(macProject), "Universal Like Button Safari Extension");
  const reorderedSafariYaml = [
    "targets:",
    "  SafariExt:",
    "    settings:",
    "      base:",
    "        PRODUCT_NAME: Reordered Safari Extension",
    "    info:",
    "      properties:",
    "        NSExtension:",
    "          NSExtensionPointIdentifier: com.apple.Safari.web-extension",
    "schemes:",
    "  App:",
    "    PRODUCT_NAME: Should Not Match",
    "",
  ].join("\n");
  assert.equal(parseSafariExtensionProductName(reorderedSafariYaml), "Reordered Safari Extension");
  assert.throws(
    () => parseProjectMetadata(macProject.replace(/CFBundleShortVersionString: "[^"]+"/, 'CFBundleShortVersionString: "9.9.9"')),
    /CFBundleShortVersionString differs across targets/,
  );
  assert.throws(
    () => parseProjectMetadata(macProject.replace(/CFBundleVersion: "[^"]+"/, 'CFBundleVersion: "999"')),
    /CFBundleVersion differs across targets/,
  );

  const iosVersions = parseAllProjectSettings(iosProject, "CFBundleShortVersionString");
  const iosBuilds = parseAllProjectSettings(iosProject, "CFBundleVersion");
  assert.ok(iosVersions.length >= 3, "Expected all three iOS targets to declare CFBundleShortVersionString");
  assert.ok(iosBuilds.length >= 3, "Expected all three iOS targets to declare CFBundleVersion");
  assert.deepEqual([...new Set(iosVersions)], [metadata.version]);
  assert.deepEqual([...new Set(iosBuilds)], [metadata.build]);

  assert.equal(release.version, metadata.version);
  const fallbackMatch = /package static let fallback = "([^"]+)"/.exec(buildVersionSwift);
  assert.ok(fallbackMatch, "Could not find BuildVersion.fallback in BuildVersion.swift");
  assert.equal(fallbackMatch[1], metadata.version);
});

test("mounted-app Gatekeeper failure preserves the previously published DMG and appcast", { skip: releaseToolingSkip }, async (context) => {
  const fixture = await releaseFixture(context);
  await assert.rejects(fixture.packageRelease(undefined, { ULB_TEST_FAIL_GATEKEEPER: "1" }), /Gatekeeper rejected/);
  assert.deepEqual(await readFile(fixture.archive), fixture.archiveBytes);
  assert.equal(await readFile(fixture.appcast, "utf8"), "original appcast");
  assert.ok((await readdir(fixture.directory)).every((name) => !name.startsWith(".ulb-")));
});

test("release packaging rejects forbidden com.apple.security.get-task-allow entitlement before notarizing", { skip: releaseToolingSkip }, async (context) => {
  const fixture = await releaseFixture(context);
  await assert.rejects(
    fixture.packageRelease(undefined, { ULB_TEST_GET_TASK_ALLOW: "1" }),
    /forbidden com\.apple\.security\.get-task-allow entitlement/,
  );
  assert.deepEqual(await readFile(fixture.archive), fixture.archiveBytes);
  assert.equal(await readFile(fixture.appcast, "utf8"), "original appcast");
});

test("generateAppcast verifies explicit signatures and writes release notes", { skip: releaseToolingSkip }, async (context) => {
  const fixture = await releaseFixture(context);
  const args = [
    "--archive", fixture.archive, "--app", fixture.app, "--repo-dir", fixture.directory,
    "--url", fixture.download, "--output", fixture.appcast, "--notes-html", "<p>Release notes.</p>",
  ];
  const run = (signature) => fixture.run("generate-appcast.mjs", [...args, "--ed-signature", signature]);
  await assert.rejects(run("invalid"), /64-byte base64/);
  await assert.rejects(run(VALID_ED_SIGNATURE), /Ed25519 signature.*SUPublicEDKey/);
  assert.equal(await readFile(fixture.appcast, "utf8"), "original appcast");
  await run(sign(null, fixture.archiveBytes, fixture.signingKey.privateKey).toString("base64"));
  assert.match(await readFile(fixture.appcast, "utf8"), /<!\[CDATA\[<p>Release notes\.<\/p>\]\]>/);
});

test("generateAppcast rejects insecure URLs and appcast items reject malformed signatures", async () => {
  const input = {
    archivePath: "unused.dmg",
    url: "http://example.com/unused.dmg",
  };
  await assert.rejects(generateAppcast(input), /https:\/\//);
  assert.throws(() => buildAppcastItemXml({
    version: "0.1.0",
    build: "1",
    minimumSystemVersion: "14.0",
    downloadUrl: "https://example.com/app.dmg",
    length: 100,
    edSignature: "invalid",
  }), /64-byte base64/);
});

test("package-macos helpers parse project.yml, check a release's feed, build xcodebuild args, and order Sparkle signing inside-out", async () => {
  const projectYaml = await readFile(path.join(repositoryDirectory, "project.yml"), "utf8");
  const metadata = parseProjectMetadata(projectYaml);
  assert.equal(REPOSITORY_DIRECTORY, repositoryDirectory);
  assert.equal(metadata.version, release.version);
  assert.equal(metadata.minimumSystemVersion, release.minimumSystemVersion);
  assert.match(metadata.build, /^\d+$/);
  assert.equal(metadata.productName, "Universal Like Button");
  assert.equal(metadata.bundleIdentifier, "com.memorysynchub.universal-like-button");
  assert.equal(metadata.sparklePublicEdKey, "g1qgCwcmNzSlptCz1nCEgfN9/mGeg897jVnffyp3E/g=");
  // The application is signed with the Hardened Runtime, by an identity from the environment, never ad hoc.
  assert.match(projectYaml, /^\s*ENABLE_HARDENED_RUNTIME: true$/m);
  assert.match(projectYaml, /^\s*CODE_SIGN_IDENTITY: "\$\(APPLE_SIGNING_IDENTITY:default=Apple Development\)"$/m);
  assert.match(projectYaml, /^\s*DEVELOPMENT_TEAM: "\$\(APPLE_TEAM_ID\)"$/m);

  // A value bare or in either kind of quotes, and a comment after it, read the same.
  const written = [
    "options:",
    "  deploymentTarget:",
    "    macOS: 14.0 # the least",
    "CFBundleShortVersionString: 0.2.0 # the next",
    "CFBundleVersion: '7'",
    "PRODUCT_NAME: Universal Like Button",
    'PRODUCT_BUNDLE_IDENTIFIER: "io.example.application"   # its own',
    `SPARKLE_PUBLIC_ED_KEY: "${VALID_PUBLIC_ED_KEY}"`,
    "",
  ].join("\n");
  assert.deepEqual(parseProjectMetadata(written), {
    version: "0.2.0",
    build: "7",
    minimumSystemVersion: "14.0",
    productName: "Universal Like Button",
    bundleIdentifier: "io.example.application",
    sparklePublicEdKey: VALID_PUBLIC_ED_KEY,
  });
  assert.throws(() => parseProjectMetadata(written.replace(VALID_PUBLIC_ED_KEY, "")), /SPARKLE_PUBLIC_ED_KEY/);

  const tempRepo = await mkdtemp(path.join(os.tmpdir(), "custom-appject-meta-"));
  try {
    await writeFile(
      path.join(tempRepo, "project.yml"),
      `${written}ULB_LICENSE_PUBLIC_KEY: ""\n`,
      "utf8",
    );
    const customMeta = await readProjectMetadata(tempRepo);
    assert.equal(customMeta.version, "0.2.0");
    assert.deepEqual(await readLicenseKeySetting(tempRepo), { defined: true, value: "" });
    assert.deepEqual(await readLicenseKeySetting(repositoryDirectory), { defined: false, value: "" });
  } finally {
    await rm(tempRepo, { recursive: true, force: true });
  }

  const parsedOptions = parseCommandLineOptions(
    [
      "--configuration",
      "Debug",
      "--skip-build",
      "--repo-dir",
      "/tmp/custom-app",
      "--project-name",
      "CustomApp",
      "--scheme",
      "CustomApp",
      "--license-public-key",
      VALID_PUBLIC_ED_KEY,
    ],
    PACKAGE_MACOS_OPTIONS,
    "usage",
  );
  assert.deepEqual(parsedOptions, {
    configuration: "Debug",
    skipBuild: true,
    repoDir: "/tmp/custom-app",
    projectName: "CustomApp",
    scheme: "CustomApp",
    licensePublicKey: VALID_PUBLIC_ED_KEY,
  });

  assert.deepEqual(
    releaseFeedProblems({
      feedUrl: "https://example.com/ulb/appcast.xml",
      downloadUrl: "https://example.com/ulb/UniversalLikeButton-0.1.0.dmg",
    }),
    [],
  );
  assert.deepEqual(releaseFeedProblems({}), ["--feed-url is required for a release.", "--download-url is required for a release."]);
  assert.match(
    releaseFeedProblems({ feedUrl: "http://example.com/appcast.xml", downloadUrl: "https://example.com/a.dmg" }).join(),
    /https:\/\//,
  );

  const releaseSigned = {
    identity: "0123456789ABCDEF0123456789ABCDEF01234567",
    name: "Developer ID Application: Example LLC (TEAM123456)",
    team: "TEAM123456",
    timestamp: true,
  };
  const releaseArguments = buildXcodebuildArguments({
    project: "/tmp/custom-app/CustomApp.xcodeproj",
    scheme: "CustomApp",
    derivedDataPath: "/tmp/custom-app/build",
    signing: releaseSigned,
    copyright: "© 2026 Example LLC",
    feedUrl: "https://example.com/ulb/appcast.xml",
    licensePublicKey: VALID_PUBLIC_ED_KEY,
  });
  assert.ok(releaseArguments.includes("-project"));
  assert.ok(releaseArguments.includes("/tmp/custom-app/CustomApp.xcodeproj"));
  assert.ok(releaseArguments.includes("CustomApp"));
  assert.ok(releaseArguments.includes("/tmp/custom-app/build"));
  assert.ok(releaseArguments.includes(`APPLE_SIGNING_IDENTITY=${releaseSigned.identity}`));
  assert.ok(releaseArguments.includes("OTHER_CODE_SIGN_FLAGS=--timestamp"));
  assert.ok(releaseArguments.includes("CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO"));
  assert.ok(releaseArguments.includes("APPLE_TEAM_ID=TEAM123456"));
  assert.ok(releaseArguments.includes("APP_COPYRIGHT=© 2026 Example LLC"));
  assert.ok(releaseArguments.includes("SPARKLE_FEED_URL=https://example.com/ulb/appcast.xml"));
  assert.ok(releaseArguments.includes(`ULB_LICENSE_PUBLIC_KEY=${VALID_PUBLIC_ED_KEY}`));
  assert.ok(!releaseArguments.some((argument) => argument.startsWith("SPARKLE_PUBLIC_ED_KEY=")), "the key is project.yml's");
  assert.ok(!releaseArguments.some((argument) => /^(CODE_SIGN_IDENTITY|DEVELOPMENT_TEAM)=/.test(argument)), "set for every target");

  const developmentArguments = buildXcodebuildArguments({
    configuration: "Debug",
    signing: { identity: "FEDCBA9876543210FEDCBA9876543210FEDCBA98", timestamp: false },
  });
  assert.ok(developmentArguments.includes("APPLE_SIGNING_IDENTITY=FEDCBA9876543210FEDCBA9876543210FEDCBA98"));
  assert.ok(!developmentArguments.includes("OTHER_CODE_SIGN_FLAGS=--timestamp"));
  assert.ok(!developmentArguments.includes("CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO"));
  assert.ok(!developmentArguments.some((argument) => argument.startsWith("APPLE_TEAM_ID=")));
  assert.ok(!developmentArguments.some((argument) => argument.startsWith("ULB_LICENSE_PUBLIC_KEY=")));
  assert.throws(() => buildXcodebuildArguments({ signing: { identity: "" } }), /never signed ad hoc/);

  assert.deepEqual(codesignArguments(releaseSigned, "/tmp/A.app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate", { preserveEntitlements: true }), [
    "--force",
    "--options",
    "runtime",
    "--timestamp",
    "--preserve-metadata=entitlements",
    "--sign",
    releaseSigned.identity,
    "/tmp/A.app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate",
  ]);
  assert.deepEqual(codesignArguments({ identity: "FEDCBA9876543210FEDCBA9876543210FEDCBA98", timestamp: false }, "/tmp/A.app"), [
    "--force",
    "--options",
    "runtime",
    "--timestamp=none",
    "--sign",
    "FEDCBA9876543210FEDCBA9876543210FEDCBA98",
    "/tmp/A.app",
  ]);

  const order = sparkleInnerSigningOrder("/tmp/Universal Like Button.app/Contents/Frameworks/Sparkle.framework/");
  assert.deepEqual(order, [
    "/tmp/Universal Like Button.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc",
    "/tmp/Universal Like Button.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc",
    "/tmp/Universal Like Button.app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate",
    "/tmp/Universal Like Button.app/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app",
    "/tmp/Universal Like Button.app/Contents/Frameworks/Sparkle.framework",
  ]);
});

test("recursive inside-out bundle discovery finds nested bundles, dylibs, and Mach-O executables deepest-first", async () => {
  const dir = await mkdtemp(path.join(os.tmpdir(), "ulb-nested-sign-"));
  try {
    const appPath = path.join(dir, "Universal Like Button.app");
    const productName = "Universal Like Button";

    // Main app executable (signed last via appPath itself, never pre-signed) + debug dylib + helper Mach-O + text file.
    await writePlistExecutable(path.join(appPath, "Contents", "Info.plist"), productName);
    await writeSyntheticMachO(path.join(appPath, "Contents", "MacOS", productName), 2);
    await writeSyntheticMachO(path.join(appPath, "Contents", "MacOS", `${productName}.debug.dylib`), 6);
    await writeSyntheticMachO(path.join(appPath, "Contents", "MacOS", "helper-tool"), 2);
    await writeFile(path.join(appPath, "Contents", "MacOS", "README.txt"), "not mach-o", "utf8");

    // Sparkle framework layout with symlinks that must not be duplicated.
    const sparkleB = path.join(appPath, "Contents", "Frameworks", "Sparkle.framework", "Versions", "B");
    await writePlistExecutable(path.join(sparkleB, "Resources", "Info.plist"), "Sparkle");
    await writeSyntheticMachO(path.join(sparkleB, "Sparkle"), 6);
    await writeSyntheticMachO(path.join(sparkleB, "Autoupdate"), 2);
    await writePlistExecutable(path.join(sparkleB, "Updater.app", "Contents", "Info.plist"), "Updater");
    await writeSyntheticMachO(path.join(sparkleB, "Updater.app", "Contents", "MacOS", "Updater"), 2);
    await writePlistExecutable(path.join(sparkleB, "XPCServices", "Downloader.xpc", "Contents", "Info.plist"), "Downloader");
    await writeSyntheticMachO(path.join(sparkleB, "XPCServices", "Downloader.xpc", "Contents", "MacOS", "Downloader"), 2);
    await writePlistExecutable(path.join(sparkleB, "XPCServices", "Installer.xpc", "Contents", "Info.plist"), "Installer");
    await writeSyntheticMachO(path.join(sparkleB, "XPCServices", "Installer.xpc", "Contents", "MacOS", "Installer"), 2);
    await symlink("B", path.join(appPath, "Contents", "Frameworks", "Sparkle.framework", "Versions", "Current"));
    await symlink("Versions/Current/Updater.app", path.join(appPath, "Contents", "Frameworks", "Sparkle.framework", "Updater.app"));
    await symlink("Versions/Current/Sparkle", path.join(appPath, "Contents", "Frameworks", "Sparkle.framework", "Sparkle"));

    // Additional nested bundle types across PlugIns, XPCServices, and Library.
    const shareAppex = path.join(appPath, "Contents", "PlugIns", "Share.appex");
    await writePlistExecutable(path.join(shareAppex, "Contents", "Info.plist"), "Share");
    await writeSyntheticMachO(path.join(shareAppex, "Contents", "MacOS", "Share"), 2);
    const helperFramework = path.join(shareAppex, "Contents", "Frameworks", "Helper.framework", "Versions", "A");
    await writePlistExecutable(path.join(helperFramework, "Resources", "Info.plist"), "Helper");
    await writeSyntheticMachO(path.join(helperFramework, "Helper"), 6);
    await writeSyntheticMachO(path.join(helperFramework, "libextra.dylib"), 6);

    await writePlistExecutable(path.join(appPath, "Contents", "PlugIns", "Filter.plugin", "Contents", "Info.plist"), "Filter");
    await writeSyntheticMachO(path.join(appPath, "Contents", "PlugIns", "Filter.plugin", "Contents", "MacOS", "Filter"), 8);
    await writePlistExecutable(path.join(appPath, "Contents", "XPCServices", "Worker.xpc", "Contents", "Info.plist"), "Worker");
    await writeSyntheticMachO(path.join(appPath, "Contents", "XPCServices", "Worker.xpc", "Contents", "MacOS", "Worker"), 2);
    await writePlistExecutable(path.join(appPath, "Contents", "Library", "LoginItems", "Launcher.app", "Contents", "Info.plist"), "Launcher");
    await writeSyntheticMachO(path.join(appPath, "Contents", "Library", "LoginItems", "Launcher.app", "Contents", "MacOS", "Launcher"), 2);
    await writePlistExecutable(path.join(appPath, "Contents", "Library", "QuickLook", "Preview.bundle", "Contents", "Info.plist"), "Preview");
    await writeSyntheticMachO(path.join(appPath, "Contents", "Library", "QuickLook", "Preview.bundle", "Contents", "MacOS", "Preview"), 8);

    // Resource bundle under Contents/Resources is outside code subdirectories and must not be pre-signed.
    await mkdir(path.join(appPath, "Contents", "Resources", "Assets.bundle"), { recursive: true });
    await writeFile(path.join(appPath, "Contents", "Resources", "Assets.bundle", "data.txt"), "asset", "utf8");

    assert.equal(await isMachOFile(path.join(appPath, "Contents", "MacOS", "README.txt")), false);
    assert.equal(await isMachOFile(path.join(appPath, "Contents", "MacOS", "helper-tool")), true);

    const targets = await nestedSigningTargets(appPath, productName);
    const rel = (target) => path.relative(appPath, target.path);
    const indexOf = (relativePath) => targets.findIndex((target) => rel(target) === relativePath);

    assert.equal(indexOf(path.join("Contents", "MacOS", productName)), -1);
    assert.equal(indexOf(path.join("Contents", "MacOS", "README.txt")), -1);
    assert.equal(indexOf(path.join("Contents", "Frameworks", "Sparkle.framework", "Versions", "B", "Sparkle")), -1);
    assert.equal(indexOf(path.join("Contents", "Frameworks", "Sparkle.framework", "Updater.app")), -1);
    assert.equal(indexOf(path.join("Contents", "Resources", "Assets.bundle")), -1);

    const expectedRelatives = [
      path.join("Contents", "Frameworks", "Sparkle.framework", "Versions", "B", "XPCServices", "Downloader.xpc"),
      path.join("Contents", "Frameworks", "Sparkle.framework", "Versions", "B", "XPCServices", "Installer.xpc"),
      path.join("Contents", "Frameworks", "Sparkle.framework", "Versions", "B", "Autoupdate"),
      path.join("Contents", "Frameworks", "Sparkle.framework", "Versions", "B", "Updater.app"),
      path.join("Contents", "Frameworks", "Sparkle.framework"),
      path.join("Contents", "PlugIns", "Share.appex", "Contents", "Frameworks", "Helper.framework", "Versions", "A", "libextra.dylib"),
      path.join("Contents", "PlugIns", "Share.appex", "Contents", "Frameworks", "Helper.framework"),
      path.join("Contents", "PlugIns", "Share.appex"),
      path.join("Contents", "PlugIns", "Filter.plugin"),
      path.join("Contents", "XPCServices", "Worker.xpc"),
      path.join("Contents", "Library", "LoginItems", "Launcher.app"),
      path.join("Contents", "Library", "QuickLook", "Preview.bundle"),
      path.join("Contents", "MacOS", `${productName}.debug.dylib`),
      path.join("Contents", "MacOS", "helper-tool"),
    ];
    for (const expected of expectedRelatives) {
      assert.notEqual(indexOf(expected), -1, `missing target ${expected}`);
    }
    assert.equal(targets.length, expectedRelatives.length);

    // Strictly inside-out ordering invariants.
    assert.ok(
      indexOf(path.join("Contents", "Frameworks", "Sparkle.framework", "Versions", "B", "XPCServices", "Downloader.xpc")) <
        indexOf(path.join("Contents", "Frameworks", "Sparkle.framework")),
    );
    assert.ok(
      indexOf(path.join("Contents", "Frameworks", "Sparkle.framework", "Versions", "B", "Autoupdate")) <
        indexOf(path.join("Contents", "Frameworks", "Sparkle.framework")),
    );
    assert.ok(
      indexOf(path.join("Contents", "PlugIns", "Share.appex", "Contents", "Frameworks", "Helper.framework", "Versions", "A", "libextra.dylib")) <
        indexOf(path.join("Contents", "PlugIns", "Share.appex", "Contents", "Frameworks", "Helper.framework")),
    );
    assert.ok(
      indexOf(path.join("Contents", "PlugIns", "Share.appex", "Contents", "Frameworks", "Helper.framework")) <
        indexOf(path.join("Contents", "PlugIns", "Share.appex")),
    );

    // Entitlement preservation flags.
    assert.equal(
      targets[indexOf(path.join("Contents", "Frameworks", "Sparkle.framework", "Versions", "B", "Autoupdate"))].preserveEntitlements,
      true,
    );
    assert.equal(targets[indexOf(path.join("Contents", "PlugIns", "Share.appex"))].preserveEntitlements, true);
    assert.equal(targets[indexOf(path.join("Contents", "Library", "QuickLook", "Preview.bundle"))].preserveEntitlements, true);
    assert.equal(targets[indexOf(path.join("Contents", "MacOS", "helper-tool"))].preserveEntitlements, false);
    assert.equal(targets[indexOf(path.join("Contents", "MacOS", `${productName}.debug.dylib`))].preserveEntitlements, false);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test("release preflight validates BrowserIntegration.storeExtensionIdentifier", async () => {
  assert.equal(isValidExtensionIdentifier(VALID_STORE_EXTENSION_ID), true);
  assert.equal(isValidExtensionIdentifier("abcdefghijklmnopabcdefghijklmno"), false);
  assert.equal(isValidExtensionIdentifier("abcdefghijklmnopabcdefghijklmnopq"), false);
  assert.equal(isValidExtensionIdentifier("ABCDEFGHIJKLMNOPABCDEFGHIJKLMNOP"), false);
  assert.equal(isValidExtensionIdentifier(null), false);

  assert.equal(
    parseStoreExtensionIdentifier('    package static let storeExtensionIdentifier: String? = nil\n'),
    null,
  );
  assert.equal(
    parseStoreExtensionIdentifier(`    package static let storeExtensionIdentifier: String? = "${VALID_STORE_EXTENSION_ID}" // CWS\n`),
    VALID_STORE_EXTENSION_ID,
  );
  assert.throws(() => parseStoreExtensionIdentifier("package enum BrowserIntegration {}"), /storeExtensionIdentifier/);

  const currentStoreId = await readStoreExtensionIdentifier(repositoryDirectory);
  assert.equal(currentStoreId, "ebolahjpimdoggellhhphincnkkgnfaj");
  assert.equal(isValidExtensionIdentifier(currentStoreId), true);

  assert.deepEqual(releaseStoreExtensionProblems(VALID_STORE_EXTENSION_ID), []);
  assert.match(releaseStoreExtensionProblems(null).join(), /storeExtensionIdentifier.*currently nil/);
  assert.match(releaseStoreExtensionProblems("invalid").join(), /storeExtensionIdentifier.*currently "invalid"/);
});

test("signing takes the identity and team from the environment, an Apple Development identity when unset, and requires a release identity", () => {
  const identities = parseCodeSigningIdentities(
    [
      '  1) 1111111111111111111111111111111111111111 "Apple Development: someone@example.com (PERSONAL01)"',
      '  2) 2222222222222222222222222222222222222222 "Developer ID Application: Example LLC (TEAM123456)"',
      "     2 valid identities found",
      "",
    ].join("\n"),
  );
  assert.deepEqual(identities, [
    { hash: "1111111111111111111111111111111111111111", name: "Apple Development: someone@example.com (PERSONAL01)" },
    { hash: "2222222222222222222222222222222222222222", name: "Developer ID Application: Example LLC (TEAM123456)" },
  ]);

  assert.deepEqual(developmentSigning({ environment: {}, identities }), {
    identity: "1111111111111111111111111111111111111111",
    name: "Apple Development: someone@example.com (PERSONAL01)",
    team: undefined,
    timestamp: false,
  });
  assert.deepEqual(
    developmentSigning({
      environment: { APPLE_SIGNING_IDENTITY: "Developer ID Application: Example LLC (TEAM123456)", APPLE_TEAM_ID: "TEAM123456" },
      identities,
    }),
    {
      identity: "2222222222222222222222222222222222222222",
      name: "Developer ID Application: Example LLC (TEAM123456)",
      team: "TEAM123456",
      timestamp: false,
    },
  );
  assert.throws(() => developmentSigning({ environment: {}, identities: identities.slice(1) }), /never signed ad hoc/);
  assert.throws(
    () => developmentSigning({ environment: { APPLE_SIGNING_IDENTITY: "Developer ID Application: Other (OTHER12345)" }, identities }),
    /no valid identity/,
  );

  const releaseEnvironment = {
    APPLE_SIGNING_IDENTITY: "Developer ID Application: Example LLC (TEAM123456)",
    APPLE_TEAM_ID: "TEAM123456",
    APPLE_NOTARY_PROFILE: "memorysynchub",
  };
  assert.deepEqual(releaseSigningProblems({ environment: releaseEnvironment, identities, notaryProfileProblem: null }), []);
  assert.deepEqual(releaseSigning({ environment: releaseEnvironment, identities }), {
    identity: "2222222222222222222222222222222222222222",
    name: "Developer ID Application: Example LLC (TEAM123456)",
    team: "TEAM123456",
    timestamp: true,
    notaryProfile: "memorysynchub",
  });

  const unset = releaseSigningProblems({ environment: {}, identities, notaryProfileProblem: null });
  assert.equal(unset.length, 3);
  assert.match(unset[0], /^APPLE_SIGNING_IDENTITY is unset/);
  assert.match(unset[1], /^APPLE_TEAM_ID is unset/);
  assert.match(unset[2], /^APPLE_NOTARY_PROFILE is unset/);

  const development = releaseSigningProblems({
    environment: { ...releaseEnvironment, APPLE_SIGNING_IDENTITY: "Apple Development: someone@example.com (PERSONAL01)" },
    identities,
    notaryProfileProblem: "No Keychain password item found for profile: memorysynchub",
  });
  assert.deepEqual(development, [
    'APPLE_SIGNING_IDENTITY is "Apple Development: someone@example.com (PERSONAL01)"; a release is signed with a "Developer ID Application:" identity.',
    'APPLE_NOTARY_PROFILE "memorysynchub" cannot be used: No Keychain password item found for profile: memorysynchub',
  ]);
  assert.match(
    releaseSigningProblems({ environment: { ...releaseEnvironment, APPLE_TEAM_ID: "OTHER12345" }, identities, notaryProfileProblem: null }).join(),
    /not of the team APPLE_TEAM_ID names/,
  );
  assert.match(
    releaseSigningProblems({ environment: releaseEnvironment, identities: identities.slice(0, 1), notaryProfileProblem: null }).join(),
    /no valid identity in the keychain/,
  );
});

/** The scripts that make a release, each of which reads its command line by its own table of options and usage text. */
const RELEASE_SCRIPTS = ["package-macos.mjs", "generate-appcast.mjs", "package-extension.mjs"];

/** Runs a script as a person does, with Node, in `directory`; gives its exit status and what it wrote. */
function runScript(name, argumentsGiven, directory) {
  return new Promise((resolve) => {
    execFile(
      process.execPath,
      [path.join(repositoryDirectory, "Scripts", name), ...argumentsGiven],
      { cwd: directory },
      (error, stdout, stderr) => resolve({ status: error ? error.code : 0, stdout, stderr }),
    );
  });
}

for (const name of RELEASE_SCRIPTS) {
  test(`${name} names in its usage every option it reads, and no other`, async () => {
    const { COMMAND_LINE_OPTIONS, USAGE } = await import(pathToFileURL(path.join(repositoryDirectory, "Scripts", name)).href);
    assert.match(USAGE, new RegExp(`^Usage: node Scripts/${name.replace(".", "\\.")} `));
    const named = [...new Set([...USAGE.matchAll(/--([a-z][a-z-]*)/g)].map((match) => match[1]))].sort();
    assert.deepEqual(named, Object.keys(COMMAND_LINE_OPTIONS).sort());
  });

  test(`${name} prints its usage for --help and -h, and refuses an option it does not read, before doing any work`, async () => {
    const { USAGE } = await import(pathToFileURL(path.join(repositoryDirectory, "Scripts", name)).href);
    const directory = await mkdtemp(path.join(os.tmpdir(), "like-button-release-script-"));
    // Where the script would write what it made, were it to begin its work.
    const output = path.join(directory, "output");
    try {
      for (const help of ["--help", "-h"]) {
        const result = await runScript(name, ["--output", output, help], directory);
        assert.deepEqual(result, { status: 0, stdout: `${USAGE}\n`, stderr: "" }, help);
      }
      const duplicate = await runScript(name, ["--output", output, "--output", output], directory);
      assert.match(duplicate.stderr, /duplicate option/);
      const refused = await runScript(name, ["--output", output, "--an-option-no-script-reads"], directory);
      assert.equal(refused.status, 1);
      assert.equal(refused.stdout, "");
      assert.match(refused.stderr, /Unknown option '--an-option-no-script-reads'/);
      assert.deepEqual(await readdir(directory), []);
    } finally {
      await rm(directory, { recursive: true, force: true });
    }
  });
}

test("ad hoc development signing requires an explicit identity and cannot sign a release", () => {
  const environment = { APPLE_SIGNING_IDENTITY: "-", APPLE_TEAM_ID: "TEAM123456", APPLE_NOTARY_PROFILE: "profile" };
  assert.deepEqual(developmentSigning({ environment, identities: [] }), {
    identity: "-", name: "Ad hoc", team: undefined, timestamp: false,
  });
  assert.match(releaseSigningProblems({ environment, identities: [] }).join("\n"), /Developer ID Application/);
  assert.throws(() => developmentSigning({ environment: { APPLE_SIGNING_IDENTITY: "  " }, identities: [] }), /never signed ad hoc/);
});

test("appcast channel links require HTTPS and XML rejects forbidden code points", () => {
  assert.throws(() => renderAppcastXml({ link: "file:///feed", items: ["<item/>"] }), /https/);
  for (const value of ["\0", "\u000b", "\ud800", "\uffff"]) assert.throws(() => escapeXml(value), /XML/);
  assert.equal(escapeXml("A 🌿"), "A 🌿");
});

test("bundle validation rejects symlinks leaving the app before scanning code", async context => {
  const directory = await mkdtemp(path.join(os.tmpdir(), "ulb-bundle-"));
  context.after(() => rm(directory, { recursive: true, force: true }));
  await mkdir(path.join(directory, "Test.app"));
  await symlink("..", path.join(directory, "Test.app", "Contents"));
  await assert.rejects(nestedSigningTargets(path.join(directory, "Test.app"), "Test"), /symlink/);
});
