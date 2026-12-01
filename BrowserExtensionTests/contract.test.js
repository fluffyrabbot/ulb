// Checks that the extension and the application agree on the protocol between them,
// the identifiers of external reactions and the sites' hosts. Where a reply can show
// a fact, the built host is asked, in a store and setting of the test's own; a fact no
// reply shows is read from the declaration in the application's source.

import assert from "node:assert/strict";
import { access, readFile, readdir, rm } from "node:fs/promises";
import path from "node:path";
import test from "node:test";
import vm from "node:vm";

import {
  CAPTURE_BAR_SCRIPTS,
  CAPTURE_BAR_AVAILABILITIES,
  CAPTURE_BAR_AVAILABILITY_PRESETS,
  CAPTURE_BAR_DEFAULTS,
  CAPTURE_BAR_DEFAULT_EXCLUDED_HOSTS,
  CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE,
  CAPTURE_BAR_HOST_POLICIES,
  CAPTURE_BAR_MAXIMUM_CANDIDATES,
  CAPTURE_BAR_MAXIMUM_HOST_RULES,
  CAPTURE_BAR_MODIFIER_BEHAVIORS,
  CAPTURE_BAR_OPEN_KEYBOARD_MESSAGE_TYPE,
  CAPTURE_BAR_REACTIONS_MESSAGE_TYPE,
  CAPTURE_BAR_SAVE_MESSAGE_TYPE,
  CAPTURE_BAR_SETTING_KEY,
  CAPTURE_BAR_SITE_SCOPES,
  CAPTURE_BAR_TARGET_FAMILIES,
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
  SAVE_KINDS,
} from "../BrowserExtension/protocol.js";
import { dayOf } from "../BrowserExtension/seenCount.js";
import { MAXIMUM_VIDEO_SIZE } from "../BrowserExtension/xMedia.js";
import {
  frame,
  hostIsBuilt,
  notBuiltReason,
  readManifest,
  removeHostStateFiles,
  repositoryDirectory,
  runHost,
  storedItems,
  temporaryDirectory,
  unframe,
} from "./support.js";

const readRepositoryFile = (...segments) => readFile(path.join(repositoryDirectory, ...segments), "utf8");

/** The reply a host that cannot decode a request gives: for an action or a kind it does not know. */
const UNREADABLE_ERROR = "The request could not be read.";

/**
 * Asks the host, in a store and setting of its own that are removed afterwards. Each
 * request is sent in one session, in order; returns the replies and what the store holds.
 */
async function askHost(requests) {
  const storeDirectory = await temporaryDirectory("contract");
  try {
    const result = await runHost(storeDirectory, Buffer.concat(requests.map(frame)));
    assert.equal(result.status, 0, result.errors);
    const replies = unframe(result.output);
    assert.equal(replies.length, requests.length);
    return { replies, items: await storedItems(storeDirectory) };
  } finally {
    await rm(storeDirectory, { recursive: true, force: true });
    await removeHostStateFiles(storeDirectory);
  }
}

/** The text of every Swift file under a directory of the repository, each with its path. */
async function swiftSources(...segments) {
  const directory = path.join(repositoryDirectory, ...segments);
  const entries = await readdir(directory, { recursive: true, withFileTypes: true });
  const files = entries
    .filter((entry) => entry.isFile() && entry.name.endsWith(".swift"))
    .map((entry) => path.join(entry.parentPath ?? entry.path, entry.name))
    .sort();
  return Promise.all(files.map(async (file) => ({ file, source: await readFile(file, "utf8") })));
}

/**
 * The one declaration matching `pattern` among the Swift files under a directory: the
 * file's text and the match. It fails unless exactly one file declares it, once, so a
 * declaration moved to another file of the directory is still found.
 */
async function swiftDeclaration(directory, pattern) {
  const everyMatch = new RegExp(pattern.source, `${pattern.flags.replace("g", "")}g`);
  const found = (await swiftSources(...directory)).flatMap(({ file, source }) =>
    [...source.matchAll(everyMatch)].map((match) => ({ file, source, match })),
  );
  assert.equal(found.length, 1, `exactly one declaration matching ${pattern} under ${directory.join("/")}: ${found.map((each) => each.file)}`);
  return found[0];
}

/** The text between the braces that open after a declaration and the one that closes them. */
function swiftDeclarationBody({ source, match }) {
  const open = source.indexOf("{", match.index);
  let depth = 0;
  for (let index = open; index < source.length; index += 1) {
    if (source[index] === "{") depth += 1;
    else if (source[index] === "}") {
      depth -= 1;
      if (depth === 0) return source.slice(open + 1, index);
    }
  }
  assert.fail(`unterminated block for ${match[0]}`);
}

/** The raw values of the cases of a Swift enumeration with raw values that are strings. */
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

/** The actions the extension's requests name, as protocol.js writes them. */
async function extensionActions() {
  const protocolSource = await readRepositoryFile("BrowserExtension", "protocol.js");
  return [
    ...new Set(
      [...protocolSource.matchAll(/\baction:\s*([^,\n}]+)/g)].flatMap((match) =>
        [...match[1].matchAll(/"([^"]+)"/g)].map((string) => string[1]),
      ),
    ),
  ].sort();
}

test("the host accepts the extension's protocol version and refuses the versions either side of it", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const { replies } = await askHost([
    { version: PROTOCOL_VERSION, action: "list-reactions" },
    { version: PROTOCOL_VERSION + 1, action: "list-reactions" },
    { version: PROTOCOL_VERSION - 1, action: "list-reactions" },
  ]);
  const [accepted, later, earlier] = replies;
  assert.equal(accepted.ok, true);
  // Each refusal names the side to update: the one sending the other version.
  assert.equal(later.ok, false);
  assert.equal(later.error, `Request version ${PROTOCOL_VERSION + 1} is not supported. Update the application.`);
  assert.equal(earlier.ok, false);
  assert.equal(earlier.error, `Request version ${PROTOCOL_VERSION - 1} is not supported. Update the browser extension.`);
});

test("the host reads every action the extension sends and every kind of thing it saves", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const actions = await extensionActions();
  const kinds = [...SAVE_KINDS].sort();
  assert.ok(actions.length > 0 && kinds.length > 0);
  // Each request leaves out what its action needs, so nothing is saved or changed:
  // a request the host can decode is refused for what it lacks, not as unreadable.
  const requests = [
    ...actions.map((action) => ({ version: PROTOCOL_VERSION, action })),
    ...kinds.map((kind) => ({ version: PROTOCOL_VERSION, action: "save", kind })),
    { version: PROTOCOL_VERSION, action: "an-action-no-one-sends" },
    { version: PROTOCOL_VERSION, action: "save", kind: "a-kind-no-one-saves" },
  ];
  const { replies, items } = await askHost(requests);
  const unread = requests.filter((_, index) => replies[index].error === UNREADABLE_ERROR);
  assert.deepEqual(unread, requests.slice(-2), "only the action and the kind the extension never sends are unreadable");
  assert.deepEqual(items, []);

  // The host declares no action and no kind the extension does not send. A reply
  // cannot show what the host would read beyond what it is sent, so this is read from
  // the declarations in the host's source.
  const requestTypes = ["Sources", "LikeButtonHost"];
  const hostActions = swiftRawCases(swiftDeclarationBody(await swiftDeclaration(requestTypes, /\benum Action:\s*String\b/))).sort();
  assert.deepEqual(hostActions, actions);
  const hostKinds = swiftRawCases(swiftDeclarationBody(await swiftDeclaration(requestTypes, /\benum Kind:\s*String\b/))).sort();
  assert.deepEqual(hostKinds, kinds);
});

test("every part of the state in the host's replies is read by the extension", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const { replies } = await askHost([{ version: PROTOCOL_VERSION, action: "list-reactions" }]);
  const properties = Object.keys(replies[0].state);
  assert.ok(properties.includes("revision"));
  const sources = await Promise.all(
    ["protocol.js", "background.js", "popup.js", "captureBar.js"].map((name) => readRepositoryFile("BrowserExtension", name)),
  );
  const extensionSource = sources.join("\n");
  for (const property of properties) {
    assert.ok(extensionSource.includes(property), `the state's ${property} must be read by the extension`);
  }
});

test("the host records the external reactions the extension knows, each counted on the site the extension names", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const identifiers = EXTERNAL_REACTIONS.map((reaction) => reaction.identifier).sort();
  const today = dayOf(new Date());
  const requests = [
    { version: PROTOCOL_VERSION, action: "list-reactions" },
    // The count is off in a setting of the test's own, so a count the host can read is
    // refused for that alone; one of another site, or of none, could not be read.
    ...EXTERNAL_REACTIONS.map((reaction) => ({
      version: PROTOCOL_VERSION,
      action: "count-seen",
      counts: [{ day: today, site: reaction.siteIdentifier, seen: 0, given: { [reaction.identifier]: 0 } }],
    })),
    { version: PROTOCOL_VERSION, action: "count-seen", counts: [{ day: today, site: "a-site-no-one-counts", seen: 0 }] },
  ];
  const { replies } = await askHost(requests);
  // Until the person turns a switch off, every external reaction the host has is included.
  assert.deepEqual(replies[0].state.includedExternalReactions, identifiers);
  const notCounted = "The count of posts seen is turned off in the application, so nothing was counted.";
  for (const [index, reaction] of EXTERNAL_REACTIONS.entries()) {
    assert.equal(replies[index + 1].error, notCounted, `${reaction.identifier} on ${reaction.siteIdentifier}`);
  }
  assert.equal(replies.at(-1).error, "The count could not be read.");

  // The host has no site the extension does not count on. A reply cannot name a site
  // the host has but no reaction is given on, so this is read from its declaration.
  const sites = swiftRawCases(
    swiftDeclarationBody(await swiftDeclaration(["Sources", "LikeButtonCore"], /\benum Site:\s*String\b/)),
  ).sort();
  assert.deepEqual(sites, [...new Set(EXTERNAL_REACTIONS.map((reaction) => reaction.siteIdentifier))].sort());
});

test("the host keeps as many characters of text as the extension sends", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const { replies, items } = await askHost([
    { version: PROTOCOL_VERSION, action: "save", reaction: "heart", kind: "text", text: "a".repeat(MAXIMUM_WORDS_LENGTH + 10) },
  ]);
  assert.equal(replies[0].saved, "text");
  assert.equal(items.length, 1);
  assert.equal(items[0].payload.text._0.length, MAXIMUM_WORDS_LENGTH);
});

test("the copies kept of a reaction and the size of a video are bounded as in the application", async () => {
  // A reply shows neither bound: copies are fetched from a site's own hosts alone, and a
  // video would have to be larger than the bound. Both are read from their declarations.
  const copyCount = await swiftDeclaration(["Sources", "LikeButtonCore"], /\bstatic let maximumCopyCount\s*=\s*(\d+)/);
  assert.equal(Number(copyCount.match[1]), MAXIMUM_COPY_COUNT);

  const videoSize = await swiftDeclaration(["Sources", "LikeButtonHost"], /\bstatic let maximumVideoSize\s*=\s*([\d_* ]+)/);
  const bytes = videoSize.match[1]
    .replaceAll("_", "")
    .split("*")
    .reduce((product, term) => product * Number(term.trim()), 1);
  assert.equal(MAXIMUM_VIDEO_SIZE, bytes);
});

test("siteScriptCommon.js constants match protocol.js, shared capture bar contract, and manifest content scripts", async () => {
  const sharedSource = await readRepositoryFile("BrowserExtension", "siteScriptCommon.js");
  const contract = JSON.parse(await readRepositoryFile("TestSupport", "captureBarContract.json"));
  const context = { globalThis: {} };
  vm.runInNewContext(sharedSource, context);
  const common = context.globalThis.universalLikeButtonCommon;
  assert.ok(common, "siteScriptCommon.js must populate globalThis.universalLikeButtonCommon");

  const clone = (value) => JSON.parse(JSON.stringify(value));
  assert.equal(common.CAPTURE_BAR_REACTIONS_MESSAGE_TYPE, CAPTURE_BAR_REACTIONS_MESSAGE_TYPE);
  assert.equal(common.CAPTURE_BAR_SAVE_MESSAGE_TYPE, CAPTURE_BAR_SAVE_MESSAGE_TYPE);
  assert.equal(common.CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE, CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE);
  assert.equal(common.CAPTURE_BAR_OPEN_KEYBOARD_MESSAGE_TYPE, CAPTURE_BAR_OPEN_KEYBOARD_MESSAGE_TYPE);
  assert.equal(common.CAPTURE_BAR_SETTING_KEY, CAPTURE_BAR_SETTING_KEY);
  assert.deepEqual(clone(common.CAPTURE_BAR_SITE_SCOPES), contract.siteScopes);
  assert.deepEqual(clone(common.CAPTURE_BAR_AVAILABILITIES), contract.availabilities);
  assert.deepEqual(clone(common.CAPTURE_BAR_TARGET_FAMILIES), contract.targetFamilies);
  assert.deepEqual(clone(common.CAPTURE_BAR_MODIFIER_BEHAVIORS), contract.modifierBehaviors);
  assert.deepEqual(clone(common.CAPTURE_BAR_HOST_POLICIES), contract.hostPolicies);
  assert.deepEqual(clone(common.CAPTURE_BAR_AVAILABILITY_PRESETS), contract.availabilityPresets);
  assert.deepEqual(clone(common.CAPTURE_BAR_DEFAULT_EXCLUDED_HOSTS), contract.defaultExcludedHosts);
  assert.deepEqual(clone(common.CAPTURE_BAR_DEFAULTS), contract.defaults);
  assert.equal(common.CAPTURE_BAR_MAXIMUM_CANDIDATES, contract.maximumCandidates);
  assert.equal(common.CAPTURE_BAR_MAXIMUM_HOST_RULES, contract.maximumHostRuleCount);

  assert.deepEqual(CAPTURE_BAR_SITE_SCOPES, contract.siteScopes);
  assert.deepEqual(CAPTURE_BAR_AVAILABILITIES, contract.availabilities);
  assert.deepEqual(CAPTURE_BAR_TARGET_FAMILIES, contract.targetFamilies);
  assert.deepEqual(CAPTURE_BAR_MODIFIER_BEHAVIORS, contract.modifierBehaviors);
  assert.deepEqual(CAPTURE_BAR_HOST_POLICIES, contract.hostPolicies);
  assert.deepEqual(CAPTURE_BAR_AVAILABILITY_PRESETS, contract.availabilityPresets);
  assert.deepEqual(CAPTURE_BAR_DEFAULT_EXCLUDED_HOSTS, contract.defaultExcludedHosts);
  assert.deepEqual(CAPTURE_BAR_DEFAULTS, contract.defaults);
  assert.equal(CAPTURE_BAR_MAXIMUM_CANDIDATES, contract.maximumCandidates);
  assert.equal(CAPTURE_BAR_MAXIMUM_HOST_RULES, contract.maximumHostRuleCount);

  assert.equal(common.PAGE_COPY_MESSAGE_TYPE, PAGE_COPY_MESSAGE_TYPE);
  assert.equal(common.EXTERNAL_REACTION_MESSAGE_TYPE, EXTERNAL_REACTION_MESSAGE_TYPE);
  assert.equal(common.EXTERNAL_REACTIONS_SETTING_KEY, EXTERNAL_REACTIONS_SETTING_KEY);
  assert.equal(common.RECORDED_CHECK_MESSAGE_TYPE, RECORDED_CHECK_MESSAGE_TYPE);
  assert.equal(common.POSTS_SEEN_SETTING_KEY, POSTS_SEEN_SETTING_KEY);
  assert.equal(common.POSTS_SEEN_MESSAGE_TYPE, POSTS_SEEN_MESSAGE_TYPE);
  assert.equal(common.REACTION_COUNTED_MESSAGE_TYPE, REACTION_COUNTED_MESSAGE_TYPE);
  assert.equal(common.MAXIMUM_SEEN_ADDRESSES, MAXIMUM_SEEN_ADDRESSES);
  assert.equal(common.MAXIMUM_COPY_COUNT, MAXIMUM_COPY_COUNT);

  const manifest = await readManifest();
  assert.ok(manifest.content_scripts.length >= 6);
  for (const script of manifest.content_scripts) {
    assert.equal(script.js[0], "siteScriptCommon.js", "every content_scripts entry must load siteScriptCommon.js first");
    assert.deepEqual(script.js.slice(1 - CAPTURE_BAR_SCRIPTS.length), CAPTURE_BAR_SCRIPTS.slice(1), "every bundled site must load the ordered capture scripts");
    for (const file of script.js) {
      await access(path.join(repositoryDirectory, "BrowserExtension", file));
    }
  }
});

/** The endings after `pinterest.` of the hosts the manifest gives Pinterest's script. */
async function manifestEndingsOfPinterest() {
  const manifest = await readManifest();
  const pinterestScript = manifest.content_scripts.find((script) => script.js.includes("pinterestReactions.js"));
  assert.ok(pinterestScript, "manifest must contain pinterestReactions.js content script");
  return [
    ...new Set(
      pinterestScript.matches.map((pattern) => {
        const match = /^https:\/\/(?:\*\.)?pinterest\.([a-z.]+)\/\*$/.exec(pattern);
        assert.ok(match, `unexpected Pinterest match pattern: ${pattern}`);
        return match[1];
      }),
    ),
  ].sort();
}

test("the host takes a pin on each of the Pinterest hosts the manifest names, and has no other", { skip: !hostIsBuilt && notBuiltReason }, async () => {
  const endings = await manifestEndingsOfPinterest();
  // Withdrawing a reaction never given removes nothing, so asking changes nothing.
  const withdrawal = (ending) => ({
    version: PROTOCOL_VERSION,
    action: "withdraw-external-reaction",
    externalReaction: "pinterest-save",
    url: `https://www.pinterest.${ending}/pin/1234567890/`,
  });
  const { replies } = await askHost([...endings.map(withdrawal), withdrawal("example")]);
  for (const [index, ending] of endings.entries()) {
    assert.deepEqual([replies[index].ok, replies[index].removed], [true, 0], `pinterest.${ending}`);
  }
  assert.equal(replies.at(-1).error, "That address is not of something the reaction is given to, so nothing was recorded.");

  // A reply cannot name a host the manifest leaves out, so the host's own list is read
  // from its declaration.
  const declaration = await swiftDeclaration(["Sources", "LikeButtonCore"], /\bendingsOfPinterest:\s*Set<String>\s*=\s*\[([\s\S]*?)\]/);
  const hostEndings = [...declaration.match[1].matchAll(/"([^"]+)"/g)].map((match) => match[1]).sort();
  assert.deepEqual(hostEndings, endings);
});

test("the application registers its host under HOST_NAME", async () => {
  // The host's replies do not name it, and the application registers it only where a
  // person's browsers look, so the name is read from its declaration.
  const declaration = await swiftDeclaration(["Sources", "LikeButtonHost"], /\bstatic let hostName\s*=\s*"([^"]+)"/);
  assert.equal(declaration.match[1], HOST_NAME);
});
