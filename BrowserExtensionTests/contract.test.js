// Contract checks verifying Swift <-> JavaScript protocol, identifier, and host-pattern parity.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";

import { EXTERNAL_REACTIONS, HOST_NAME, MAXIMUM_COPY_COUNT } from "../BrowserExtension/protocol.js";

const repoRoot = path.resolve(import.meta.dirname, "..");

const readRepoFile = (...segments) => readFile(path.join(repoRoot, ...segments), "utf8");

test("ExternalReaction cases and maximumCopyCount match protocol.js", async () => {
  const swift = await readRepoFile("Sources/LikeButtonCore/Domain/ExternalReaction.swift");
  const casesSection = swift.split("public enum Site")[0];
  const swiftIdentifiers = [...casesSection.matchAll(/case\s+\w+\s*=\s*"([^"]+)"/g)].map((match) => match[1]).sort();
  const jsIdentifiers = EXTERNAL_REACTIONS.map((reaction) => reaction.identifier).sort();

  assert.ok(swiftIdentifiers.length > 0);
  assert.deepEqual(swiftIdentifiers, jsIdentifiers);

  const maxCopyMatch = /public static let maximumCopyCount\s*=\s*(\d+)/.exec(swift);
  assert.ok(maxCopyMatch, "maximumCopyCount must be declared in ExternalReaction.swift");
  assert.equal(Number(maxCopyMatch[1]), MAXIMUM_COPY_COUNT);
});

test("Pinterest domain endings match between ExternalSiteDescriptor.swift and manifest.json", async () => {
  const parsersSwift = await readRepoFile("Sources/LikeButtonCore/Domain/ExternalSiteDescriptor.swift");
  const endingsBlock = /endingsOfPinterest:\s*Set<String>\s*=\s*\[([\s\S]*?)\]/.exec(parsersSwift);
  assert.ok(endingsBlock, "endingsOfPinterest must be declared in ExternalSiteDescriptor.swift");
  const swiftEndings = [...endingsBlock[1].matchAll(/"([^"]+)"/g)].map((match) => match[1]).sort();

  const manifest = JSON.parse(await readRepoFile("BrowserExtension/manifest.json"));
  const pinterestScript = manifest.content_scripts.find((script) => script.js.includes("pinterestReactions.js"));
  assert.ok(pinterestScript, "manifest must contain pinterestReactions.js content script");

  const manifestEndings = [
    ...new Set(
      pinterestScript.matches.map((pattern) => {
        const match = /^https:\/\/(?:\*\.)?pinterest\.([a-z.]+)\/\*$/.exec(pattern);
        assert.ok(match, `unexpected Pinterest match pattern: ${pattern}`);
        return match[1];
      }),
    ),
  ].sort();

  assert.deepEqual(swiftEndings, manifestEndings);
});

test("BrowserIntegration.hostName matches HOST_NAME in protocol.js", async () => {
  const browserIntegrationSwift = await readRepoFile("Sources/LikeButtonHost/BrowserIntegration.swift");
  const hostMatch = /static let hostName\s*=\s*"([^"]+)"/.exec(browserIntegrationSwift);
  assert.ok(hostMatch, "hostName must be declared in BrowserIntegration.swift");
  assert.equal(hostMatch[1], HOST_NAME);
});
