import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { pathToFileURL } from "node:url";

import { parseCommandLineOptions } from "../Scripts/lib/commandLine.mjs";
import { REPOSITORY_DIRECTORY } from "../Scripts/lib/projectMetadata.mjs";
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
  buildXcodebuildArguments,
  codesignArguments,
  parseProjectMetadata,
  releaseFeedProblems,
  sparkleInnerSigningOrder,
} from "../Scripts/package-macos.mjs";
import {
  developmentSigning,
  parseCodeSigningIdentities,
  releaseSigning,
  releaseSigningProblems,
} from "../Scripts/lib/signing.mjs";

const VALID_ED_SIGNATURE = Buffer.alloc(64, 0x3b).toString("base64");
const VALID_PUBLIC_ED_KEY = Buffer.alloc(32, 0x19).toString("base64");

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

test("generateAppcast creates a valid Sparkle 2 RSS feed and rejects insecure URLs or bad signatures", async () => {
  const dir = await mkdtemp(path.join(os.tmpdir(), "ulb-appcast-test-"));
  try {
    const archivePath = path.join(dir, "UniversalLikeButton-0.1.0.dmg");
    const outputPath = path.join(dir, "appcast.xml");
    await writeFile(archivePath, Buffer.alloc(2048, 0x41));

    const result = await generateAppcast({
      archivePath,
      url: "https://github.com/fluffyrabbot/ulb/releases/download/v0.1.0/UniversalLikeButton-0.1.0.dmg",
      version: "0.1.0",
      build: "1",
      minimumSystemVersion: "14.0",
      edSignature: VALID_ED_SIGNATURE,
      pubDate: "Sat, 21 Nov 2026 18:30:00 GMT",
      releaseNotesHtml: "<p>Initial <strong>free</strong> release &amp; notes.</p>",
      outputPath,
    });

    assert.equal(result.length, 2048);
    assert.equal(result.edSignature, VALID_ED_SIGNATURE);
    const xml = await readFile(outputPath, "utf8");
    assert.match(xml, /<rss version="2\.0" xmlns:sparkle=/);
    assert.match(xml, /<sparkle:version>1<\/sparkle:version>/);
    assert.match(xml, /<sparkle:shortVersionString>0\.1\.0<\/sparkle:shortVersionString>/);
    assert.match(xml, /<sparkle:minimumSystemVersion>14\.0<\/sparkle:minimumSystemVersion>/);
    assert.match(xml, /length="2048"/);
    assert.match(xml, new RegExp(`sparkle:edSignature="${VALID_ED_SIGNATURE.replace(/[+/=]/g, "\\$&")}"`));
    assert.match(xml, /<!\[CDATA\[<p>Initial <strong>free<\/strong> release &amp; notes\.<\/p>\]\]>/);

    await assert.rejects(
      () =>
        generateAppcast({
          archivePath,
          url: "http://example.com/UniversalLikeButton-0.1.0.dmg",
          version: "0.1.0",
          build: "1",
          minimumSystemVersion: "14.0",
          edSignature: VALID_ED_SIGNATURE,
          outputPath,
        }),
      /https:\/\//,
    );

    assert.throws(
      () =>
        renderAppcastXml({
          items: [
            buildAppcastItemXml({
              version: "0.1.0",
              build: "1",
              minimumSystemVersion: "14.0",
              downloadUrl: "https://example.com/app.dmg",
              length: 100,
              edSignature: "invalid",
            }),
          ],
        }),
      /64-byte base64/,
    );
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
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

  const parsedOptions = parseCommandLineOptions(
    ["--configuration", "Debug", "--skip-build"],
    { configuration: { type: "string" }, "skip-build": { type: "boolean" } },
    "usage",
  );
  assert.deepEqual(parsedOptions, { configuration: "Debug", skipBuild: true });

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
    signing: releaseSigned,
    copyright: "© 2026 Example LLC",
    feedUrl: "https://example.com/ulb/appcast.xml",
  });
  assert.ok(releaseArguments.includes(`APPLE_SIGNING_IDENTITY=${releaseSigned.identity}`));
  assert.ok(releaseArguments.includes("OTHER_CODE_SIGN_FLAGS=--timestamp"));
  assert.ok(releaseArguments.includes("APPLE_TEAM_ID=TEAM123456"));
  assert.ok(releaseArguments.includes("APP_COPYRIGHT=© 2026 Example LLC"));
  assert.ok(releaseArguments.includes("SPARKLE_FEED_URL=https://example.com/ulb/appcast.xml"));
  assert.ok(!releaseArguments.some((argument) => argument.startsWith("SPARKLE_PUBLIC_ED_KEY=")), "the key is project.yml's");
  assert.ok(!releaseArguments.some((argument) => /^(CODE_SIGN_IDENTITY|DEVELOPMENT_TEAM)=/.test(argument)), "set for every target");

  const developmentArguments = buildXcodebuildArguments({
    signing: { identity: "FEDCBA9876543210FEDCBA9876543210FEDCBA98", timestamp: false },
  });
  assert.ok(developmentArguments.includes("APPLE_SIGNING_IDENTITY=FEDCBA9876543210FEDCBA9876543210FEDCBA98"));
  assert.ok(!developmentArguments.includes("OTHER_CODE_SIGN_FLAGS=--timestamp"));
  assert.ok(!developmentArguments.some((argument) => argument.startsWith("APPLE_TEAM_ID=")));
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

test("signing takes the identity and team from the environment, an Apple Development identity when unset, and never signs ad hoc", () => {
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
