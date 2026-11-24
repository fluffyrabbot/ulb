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
  parseProjectMetadata,
  sparkleInnerSigningOrder,
  validateReleaseOptions,
} from "../Scripts/package-macos.mjs";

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

test("package-macos helpers parse project.yml, validate options, build xcodebuild args, and order Sparkle signing inside-out", async () => {
  const projectYaml = await readFile(path.join(repositoryDirectory, "project.yml"), "utf8");
  const metadata = parseProjectMetadata(projectYaml);
  assert.equal(REPOSITORY_DIRECTORY, repositoryDirectory);
  assert.equal(metadata.version, release.version);
  assert.equal(metadata.minimumSystemVersion, release.minimumSystemVersion);
  assert.match(metadata.build, /^\d+$/);
  assert.equal(metadata.productName, "Universal Like Button");
  assert.equal(metadata.bundleIdentifier, "io.github.fluffyrabbot.universal-like-button");

  // A value bare or in either kind of quotes, and a comment after it, read the same.
  const written = [
    "options:",
    "  deploymentTarget:",
    "    macOS: 14.0 # the least",
    "CFBundleShortVersionString: 0.2.0 # the next",
    "CFBundleVersion: '7'",
    "PRODUCT_NAME: Universal Like Button",
    'PRODUCT_BUNDLE_IDENTIFIER: "io.example.application"   # its own',
    "",
  ].join("\n");
  assert.deepEqual(parseProjectMetadata(written), {
    version: "0.2.0",
    build: "7",
    minimumSystemVersion: "14.0",
    productName: "Universal Like Button",
    bundleIdentifier: "io.example.application",
  });

  const parsedOptions = parseCommandLineOptions(
    ["--configuration", "Debug", "--skip-build"],
    { configuration: { type: "string" }, "skip-build": { type: "boolean" } },
    "usage",
  );
  assert.deepEqual(parsedOptions, { configuration: "Debug", skipBuild: true });

  validateReleaseOptions({});
  validateReleaseOptions({
    signIdentity: "Developer ID Application: Example LLC (TEAM123456)",
    notaryProfile: "ulb-notary",
    feedUrl: "https://example.com/ulb/appcast.xml",
    publicEdKey: VALID_PUBLIC_ED_KEY,
  });

  assert.throws(() => validateReleaseOptions({ signIdentity: "-", notaryProfile: "ulb-notary" }), /notaryProfile/);
  assert.throws(() => validateReleaseOptions({ feedUrl: "https://example.com/appcast.xml" }), /both/);
  assert.throws(
    () => validateReleaseOptions({ feedUrl: "http://example.com/appcast.xml", publicEdKey: VALID_PUBLIC_ED_KEY }),
    /https:\/\//,
  );
  assert.throws(
    () => validateReleaseOptions({ feedUrl: "https://example.com/appcast.xml", publicEdKey: "bad-key" }),
    /32-byte/,
  );

  const adHocArguments = buildXcodebuildArguments();
  assert.ok(adHocArguments.includes("CODE_SIGN_IDENTITY=-"));
  assert.ok(adHocArguments.includes("ENABLE_HARDENED_RUNTIME=NO"));
  assert.ok(!adHocArguments.includes("OTHER_CODE_SIGN_FLAGS=--timestamp"));

  const developerIdentityArguments = buildXcodebuildArguments({
    signIdentity: "Developer ID Application: Example LLC (TEAM123456)",
    developmentTeam: "TEAM123456",
    copyright: "© 2026 Example LLC",
    feedUrl: "https://example.com/ulb/appcast.xml",
    publicEdKey: VALID_PUBLIC_ED_KEY,
  });
  assert.ok(developerIdentityArguments.includes("CODE_SIGN_IDENTITY=Developer ID Application: Example LLC (TEAM123456)"));
  assert.ok(developerIdentityArguments.includes("ENABLE_HARDENED_RUNTIME=YES"));
  assert.ok(developerIdentityArguments.includes("OTHER_CODE_SIGN_FLAGS=--timestamp"));
  assert.ok(developerIdentityArguments.includes("DEVELOPMENT_TEAM=TEAM123456"));
  assert.ok(developerIdentityArguments.includes("APP_COPYRIGHT=© 2026 Example LLC"));
  assert.ok(developerIdentityArguments.includes("SPARKLE_FEED_URL=https://example.com/ulb/appcast.xml"));
  assert.ok(developerIdentityArguments.includes(`SPARKLE_PUBLIC_ED_KEY=${VALID_PUBLIC_ED_KEY}`));

  const order = sparkleInnerSigningOrder("/tmp/Universal Like Button.app/Contents/Frameworks/Sparkle.framework/");
  assert.deepEqual(order, [
    "/tmp/Universal Like Button.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc",
    "/tmp/Universal Like Button.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc",
    "/tmp/Universal Like Button.app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate",
    "/tmp/Universal Like Button.app/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app",
    "/tmp/Universal Like Button.app/Contents/Frameworks/Sparkle.framework",
  ]);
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
