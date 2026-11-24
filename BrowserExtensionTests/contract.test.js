// Contract checks verifying Swift <-> JavaScript protocol, identifier, and host-pattern parity.

import assert from "node:assert/strict";
import { access, readFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";
import vm from "node:vm";

import {
  EXTERNAL_REACTIONS,
  EXTERNAL_REACTIONS_SETTING_KEY,
  EXTERNAL_REACTION_MESSAGE_TYPE,
  HOST_NAME,
  MAXIMUM_COPY_COUNT,
  MAXIMUM_SEEN_ADDRESSES,
  MAXIMUM_WORDS_LENGTH,
  PAGE_COPY_MESSAGE_TYPE,
  POSTS_SEEN_MESSAGE_TYPE,
  POSTS_SEEN_SETTING_KEY,
  PROTOCOL_VERSION,
  REACTION_COUNTED_MESSAGE_TYPE,
  RECORDED_CHECK_MESSAGE_TYPE,
  SAVE_MENUS,
} from "../BrowserExtension/protocol.js";
import { MAXIMUM_VIDEO_SIZE } from "../BrowserExtension/xMedia.js";

const repoRoot = path.resolve(import.meta.dirname, "..");

const readRepoFile = (...segments) => readFile(path.join(repoRoot, ...segments), "utf8");

function swiftDeclarationBody(source, declarationPattern) {
  const start = source.search(declarationPattern);
  assert.ok(start !== -1, `missing enum matching ${declarationPattern}`);
  const open = source.indexOf("{", start);
  let depth = 0;
  for (let index = open; index < source.length; index += 1) {
    if (source[index] === "{") depth += 1;
    else if (source[index] === "}") {
      depth -= 1;
      if (depth === 0) return source.slice(open + 1, index);
    }
  }
  assert.fail(`unterminated block for ${declarationPattern}`);
}

function swiftRawCases(blockSource) {
  const rawValues = [];
  for (const line of blockSource.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed.startsWith("case ")) continue;
    const body = trimmed.slice("case ".length);
    for (const part of body.split(",")) {
      const explicit = /^\s*(\w+)\s*=\s*"([^"]+)"\s*$/.exec(part);
      if (explicit) rawValues.push(explicit[2]);
      else {
        const implicit = /^\s*(\w+)\s*$/.exec(part);
        if (implicit) rawValues.push(implicit[1]);
      }
    }
  }
  return rawValues;
}

test("BrowserMessage protocol version, actions, kinds, and HostState match extension JS", async () => {
  const swift = await readRepoFile("Sources/LikeButtonHost/Protocol/BrowserMessage.swift");
  const versionMatch = /public static let currentVersion\s*=\s*(\d+)/.exec(swift);
  assert.ok(versionMatch, "BrowserRequest.currentVersion must be declared");
  assert.equal(Number(versionMatch[1]), PROTOCOL_VERSION);

  const swiftActions = swiftRawCases(swiftDeclarationBody(swift, /public enum Action:\s*String/)).sort();
  const protocolSource = await readRepoFile("BrowserExtension/protocol.js");
  const jsActions = [
    ...new Set(
      [...protocolSource.matchAll(/\baction:\s*([^,\n}]+)/g)].flatMap((m) =>
        [...m[1].matchAll(/"([^"]+)"/g)].map((s) => s[1]),
      ),
    ),
  ].sort();
  assert.deepEqual(jsActions, swiftActions);

  const swiftKinds = swiftRawCases(swiftDeclarationBody(swift, /public enum Kind:\s*String/)).sort();
  const jsKinds = [...new Set(SAVE_MENUS.map((menu) => menu.kind))].sort();
  assert.deepEqual(jsKinds, swiftKinds);

  const hostStateBlock = swiftDeclarationBody(swift, /public struct HostState:/);
  const hostStateProperties = [...hostStateBlock.matchAll(/public var\s+(\w+):/g)].map((m) => m[1]);
  assert.ok(hostStateProperties.includes("revision"));
  const [backgroundSource, popupSource, mediaBarSource] = await Promise.all([
    readRepoFile("BrowserExtension/background.js"),
    readRepoFile("BrowserExtension/popup.js"),
    readRepoFile("BrowserExtension/mediaBar.js"),
  ]);
  const combinedExtensionSource = `${protocolSource}\n${backgroundSource}\n${popupSource}\n${mediaBarSource}`;
  for (const property of hostStateProperties) {
    assert.ok(combinedExtensionSource.includes(property), `HostState.${property} must be referenced by extension JS`);
  }
});

test("ExternalReaction cases, sites, and copy limits match protocol.js and Swift host", async () => {
  const [externalSwift, mediaDownloaderSwift, plannerSwift] = await Promise.all([
    readRepoFile("Sources/LikeButtonCore/Domain/ExternalReaction.swift"),
    readRepoFile("Sources/LikeButtonHost/Host/MediaDownloader.swift"),
    readRepoFile("Sources/LikeButtonHost/Protocol/BrowserCapturePlanner.swift"),
  ]);

  const casesSection = externalSwift.split("public enum Site")[0];
  const swiftIdentifiers = [...casesSection.matchAll(/case\s+\w+\s*=\s*"([^"]+)"/g)].map((match) => match[1]).sort();
  const jsIdentifiers = EXTERNAL_REACTIONS.map((reaction) => reaction.identifier).sort();
  assert.ok(swiftIdentifiers.length > 0);
  assert.deepEqual(jsIdentifiers, swiftIdentifiers);

  const swiftSites = swiftRawCases(swiftDeclarationBody(externalSwift, /public enum Site:\s*String/)).sort();
  const jsSites = [...new Set(EXTERNAL_REACTIONS.map((reaction) => reaction.siteIdentifier))].sort();
  assert.deepEqual(jsSites, swiftSites);

  const maxCopyMatch = /public static let maximumCopyCount\s*=\s*(\d+)/.exec(externalSwift);
  assert.ok(maxCopyMatch, "maximumCopyCount must be declared in ExternalReaction.swift");
  assert.equal(Number(maxCopyMatch[1]), MAXIMUM_COPY_COUNT);

  const maxVideoMatch = /static let maximumVideoSize\s*=\s*([\d_* ]+)/.exec(mediaDownloaderSwift);
  assert.ok(maxVideoMatch, "maximumVideoSize must be declared in MediaDownloader.swift");
  const swiftVideoBytes = maxVideoMatch[1]
    .replaceAll("_", "")
    .split("*")
    .reduce((product, term) => product * Number(term.trim()), 1);
  assert.equal(MAXIMUM_VIDEO_SIZE, swiftVideoBytes);

  const maxTextMatch = /public static let maximumTextLength\s*=\s*([\d_]+)/.exec(plannerSwift);
  assert.ok(maxTextMatch, "maximumTextLength must be declared in BrowserCapturePlanner.swift");
  assert.equal(MAXIMUM_WORDS_LENGTH, Number(maxTextMatch[1].replaceAll("_", "")));
});

test("siteScriptCommon.js constants match protocol.js and manifest content scripts are properly ordered", async () => {
  const sharedSource = await readRepoFile("BrowserExtension/siteScriptCommon.js");
  const context = { globalThis: {} };
  vm.runInNewContext(sharedSource, context);
  const ulb = context.globalThis.universalLikeButtonCommon;
  assert.ok(ulb, "siteScriptCommon.js must populate globalThis.universalLikeButtonCommon");

  assert.equal(ulb.PAGE_COPY_MESSAGE_TYPE, PAGE_COPY_MESSAGE_TYPE);
  assert.equal(ulb.EXTERNAL_REACTION_MESSAGE_TYPE, EXTERNAL_REACTION_MESSAGE_TYPE);
  assert.equal(ulb.EXTERNAL_REACTIONS_SETTING_KEY, EXTERNAL_REACTIONS_SETTING_KEY);
  assert.equal(ulb.RECORDED_CHECK_MESSAGE_TYPE, RECORDED_CHECK_MESSAGE_TYPE);
  assert.equal(ulb.POSTS_SEEN_SETTING_KEY, POSTS_SEEN_SETTING_KEY);
  assert.equal(ulb.POSTS_SEEN_MESSAGE_TYPE, POSTS_SEEN_MESSAGE_TYPE);
  assert.equal(ulb.REACTION_COUNTED_MESSAGE_TYPE, REACTION_COUNTED_MESSAGE_TYPE);
  assert.equal(ulb.MAXIMUM_SEEN_ADDRESSES, MAXIMUM_SEEN_ADDRESSES);
  assert.equal(ulb.MAXIMUM_COPY_COUNT, MAXIMUM_COPY_COUNT);

  const manifest = JSON.parse(await readRepoFile("BrowserExtension/manifest.json"));
  assert.ok(manifest.content_scripts.length >= 6);
  for (const script of manifest.content_scripts) {
    assert.equal(script.js[0], "siteScriptCommon.js", "every content_scripts entry must load siteScriptCommon.js first");
    for (const file of script.js) {
      await access(path.join(repoRoot, "BrowserExtension", file));
    }
  }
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
  const browserIntegrationSwift = await readRepoFile("Sources/LikeButtonHost/Host/BrowserIntegration.swift");
  const hostMatch = /static let hostName\s*=\s*"([^"]+)"/.exec(browserIntegrationSwift);
  assert.ok(hostMatch, "hostName must be declared in BrowserIntegration.swift");
  assert.equal(hostMatch[1], HOST_NAME);
});
