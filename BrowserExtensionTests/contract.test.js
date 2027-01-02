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
  BACKLOG_RESCUE_AVAILABLE_KEY,
  BUNDLED_CAPTURE_BAR_SCRIPTS,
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
  PRESERVATION_TIER_LABELS,
  PROTOCOL_VERSION,
  REACTION_COUNTED_MESSAGE_TYPE,
  RECORDED_CHECK_MESSAGE_TYPE,
  RESCUE_LIST_KEYS_MESSAGE_TYPE,
  RESCUE_START_MESSAGE_TYPE,
  SAVE_KINDS,
  SITE_CHECK_FINDINGS,
  countSeenBatchRequest,
  detectBacklogRescueTarget,
  externalReactionOutcomeTitle,
  externalReactionRequest,
  externalSubjectKey,
  hostActions,
  isCounting,
  isDefinedRequest,
  isHostSettingsRequest,
  isNotingClipboardOrigin,
  listExternalKeysRequest,
  listReactionsRequest,
  menuTitle,
  normalizeCaptureBarConfiguration,
  normalizeDiscordSaveEmoji,
  noteCopyRequest,
  noteSiteCheckRequest,
  outcomeTitle,
  preservationTierLabel,
  recordedSetting,
  recordingSwitches,
  sitePreservationTiers,
  sitesNotFound,
  requestHostSettings,
  saveRequestForCandidate,
  saveRequestForPage,
  saveRequestFromMenuClick,
  sendToHost,
  setCaptureBarConfigurationRequest,
  setCountingSeenRequest,
  setNotingClipboardOriginRequest,
  setRecordedRequest,
  setRecordingRequest,
} from "../BrowserExtension/protocol.js";
import { REQUEST_DEFINITION } from "../BrowserExtension/requestDefinition.js";
import { dayOf } from "../BrowserExtension/seenCount.js";
import { MAXIMUM_VIDEO_SIZE } from "../BrowserExtension/xMedia.js";
import { readManifest, repositoryDirectory } from "../TestSupport/index.mjs";

const readRepositoryFile = (...segments) => readFile(path.join(repositoryDirectory, ...segments), "utf8");

/** The reply a host that cannot decode a request gives, as for a kind it does not know. */
const UNREADABLE_ERROR = "The request could not be read.";

/** The reply a host gives to an action it does not define, as an older application does. */
const unsupportedActionError = (action) =>
  `This version of the application does not support "${action}". Update the application.`;

/**
 * Asks the host, in a store and setting of its own that are removed afterwards. Each
 * request is sent in one session, in order; returns the replies and what the store holds.
 */
async function askHost(requests, { frame, removeHostStateFiles, runHost, storedItems, temporaryDirectory, unframe }) {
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

// Keep the Playwright harness behind the native checks so the fixture suite needs only Node.
function nativeHostTest(name, check) {
  test(`native host: ${name}`, async (context) => {
    const support = await import("./support.js");
    if (!support.hostIsBuilt) {
      context.skip(support.notBuiltReason);
      return;
    }
    await check((requests) => askHost(requests, support));
  });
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

const tab = { url: "https://x.com/example", title: "Example page" };
const page = { pageURL: "https://x.com/example", pageTitle: "Example page" };
const postURL = "https://x.com/example/status/123";
const imageURL = "https://pbs.twimg.com/media/example.jpg";
const media = [{ kind: "image", url: imageURL }];
const reaction = { externalReaction: "x-like", address: postURL, title: "Example post", words: "Post text" };
const externalFields = { ...page, externalReaction: "x-like", url: postURL, title: "Example post" };
const captureBarPatch = { orientation: "vertical", hostRule: { host: "figma.com", policy: null } };
const counts = [{ day: "2025-01-08", site: "x", seen: 2, given: { "x-like": 1, "x-bookmark": 0 } }];
const requestCases = [
  [listReactionsRequest(), { action: "list-reactions" }],
  [listReactionsRequest("digest"), { action: "list-reactions", knownRevision: "digest" }],
  [saveRequestForPage(tab, "heart"), { action: "save", reaction: "heart", kind: "page", ...page }],
  [saveRequestForCandidate(tab, "heart", { kind: "image", address: imageURL }), {
    action: "save", reaction: "heart", kind: "image", ...page, url: imageURL,
  }],
  [saveRequestFromMenuClick({ selectionText: "Selected text" }, tab, { menuName: "text", reactionId: "heart" }), {
    action: "save", reaction: "heart", kind: "text", ...page, text: "Selected text",
  }],
  [saveRequestForCandidate(tab, "heart", {
    kind: "post", address: postURL, title: " Example post ", text: "Post text",
  }, { media }), {
    action: "save", reaction: "heart", kind: "post", ...page, url: postURL, title: "Example post", text: "Post text", media,
  }],
  [saveRequestForCandidate(tab, "heart", {
    kind: "page", address: "https://x.com/shop/item", product: { price: "10.00", currency: "usd" },
  }), {
    action: "save", reaction: "heart", kind: "page", ...page, url: "https://x.com/shop/item",
    product: { price: "10.00", currency: "USD" },
  }],
  [externalReactionRequest(tab, { ...reaction, given: true }, media), {
    action: "record-external-reaction", ...externalFields, media, text: "Post text",
  }],
  [externalReactionRequest(tab, { ...reaction, given: true, postedAt: 1_750_000_000_000, silent: true }), {
    action: "record-external-reaction", ...externalFields, text: "Post text", postedAt: 1_750_000_000_000, silent: true,
  }],
  [externalReactionRequest(tab, { ...reaction, given: false }, media), {
    action: "withdraw-external-reaction", ...externalFields,
  }],
  [listExternalKeysRequest("x-bookmark"), {
    action: "list-external-keys", externalReaction: "x-bookmark",
  }],
  [listExternalKeysRequest("x-bookmark", "cur1"), {
    action: "list-external-keys", externalReaction: "x-bookmark", cursor: "cur1",
  }],
  [setRecordedRequest("x-like", false), {
    action: "set-external-reaction-recorded", externalReaction: "x-like", recorded: false,
  }],
  [setRecordingRequest(false), { action: "set-recording", recorded: false }],
  [countSeenBatchRequest(counts), {
    action: "count-seen", counts: [{ day: "2025-01-08", site: "x", seen: 2, given: { "x-like": 1 } }],
  }],
  [setCountingSeenRequest(true), { action: "set-counting-seen", counting: true }],
  [setCaptureBarConfigurationRequest(captureBarPatch), {
    action: "set-capture-bar-configuration",
    captureBar: { orientation: "vertical", hostRule: { host: "figma.com", policy: null } },
  }],
  [noteCopyRequest(tab, { time: 123, text: "Clipboard contents" }), { action: "note-copy", ...page, time: 123 }],
  [setNotingClipboardOriginRequest(true), { action: "set-noting-clipboard-origin", noting: true }],
  [noteSiteCheckRequest("pinterest", "post"), { action: "note-site-check", site: "pinterest", found: "post" }],
].map(([actual, expected]) => ({ actual, expected: { version: 2, ...expected } }));

const replyFixture = {
  ok: true,
  reactions: [{ id: "heart", title: "Heart", symbol: "♥", menuTitle: "♥ Heart" }],
  state: {
    revision: "digest",
    recordedExternalReactions: [],
    recordsExternalReactions: false,
    includedExternalReactions: ["x-like"],
    countsPostsSeen: true,
    captureBar: { availability: "content-only", enabledTargets: ["media", 42] },
    notesClipboardOrigin: true,
    discordSaveEmoji: "e\u0301",
    discordIncludeDirectMessages: false,
    actions: Object.keys(REQUEST_DEFINITION.actions),
    sitesNotFound: [],
    sitePreservationTiers: {
      x: "local-media-and-text",
      youtube: "link-only",
      reddit: "local-images-and-text",
      github: "link-only",
      bluesky: "local-images-and-text",
      pinterest: "local-image",
      discord: "local-media-and-text",
    },
  },
};

test("the request builders send only the fields the application defines, and between them every one", () => {
  for (const { actual, expected } of requestCases) {
    assert.deepEqual(actual, expected, expected.action);
    assert.ok(isDefinedRequest(actual), expected.action);
  }
  const sent = new Map();
  for (const { expected } of requestCases) {
    const fields = sent.get(expected.action) ?? new Set();
    Object.keys(expected).filter((key) => !REQUEST_DEFINITION.envelope.includes(key)).forEach((key) => fields.add(key));
    sent.set(expected.action, fields);
  }
  assert.deepEqual([...sent.keys()].sort(), Object.keys(REQUEST_DEFINITION.actions).sort());
  for (const [action, { fields }] of Object.entries(REQUEST_DEFINITION.actions)) {
    assert.deepEqual([...sent.get(action)].sort(), [...fields].sort(), action);
  }
});

test("a request of another version, for an action not defined, or with a field its action does not define is not sent", async () => {
  const api = { runtime: { sendNativeMessage: async () => assert.fail("nothing is sent") } };
  const refusal = { ok: false, error: "Invalid application request." };
  const request = listReactionsRequest();
  assert.deepEqual(await sendToHost(api, { ...request, version: PROTOCOL_VERSION + 1 }), refusal);
  assert.deepEqual(await sendToHost(api, { ...request, action: "an-action-no-one-sends" }), refusal);
  assert.deepEqual(await sendToHost(api, { ...request, knownRevison: "digest" }), refusal);
  assert.equal(isDefinedRequest({ ...request, knownRevision: undefined }), true);
  assert.equal(isHostSettingsRequest({ ...setRecordingRequest(true), counting: true }), false);
});

test("v2 replies are read through native transport, settings relay, and outcome readers", async () => {
  const request = listReactionsRequest();
  const reply = await sendToHost({ runtime: {
    async sendNativeMessage(host, message) {
      assert.equal(host, HOST_NAME);
      assert.deepEqual(message, request);
      return replyFixture;
    },
  } }, request);
  assert.deepEqual(reply, replyFixture);
  assert.equal(menuTitle(reply.reactions[0]), "♥ Heart");

  const patch = setCaptureBarConfigurationRequest(captureBarPatch);
  assert.equal(isHostSettingsRequest(patch), true);
  const settings = await requestHostSettings({ runtime: {
    async sendMessage(message) {
      assert.deepEqual(message, { type: "host-settings", request: patch });
      return reply;
    },
  } }, patch);
  assert.deepEqual(settings, replyFixture);
  const identifiers = EXTERNAL_REACTIONS.map(({ identifier }) => identifier);
  assert.deepEqual(recordedSetting(settings), Object.fromEntries(identifiers.map((id) => [id, false])));
  assert.deepEqual(recordingSwitches(settings), {
    recording: false,
    included: Object.fromEntries(identifiers.map((id) => [id, id === "x-like"])),
  });
  assert.equal(isCounting(settings.state.countsPostsSeen), true);
  assert.equal(isNotingClipboardOrigin(settings.state.notesClipboardOrigin), true);
  assert.deepEqual(hostActions(settings), new Set(Object.keys(REQUEST_DEFINITION.actions)));
  assert.equal(normalizeDiscordSaveEmoji(settings.state.discordSaveEmoji), "é");
  assert.deepEqual(normalizeCaptureBarConfiguration(settings.state.captureBar), {
    ...CAPTURE_BAR_DEFAULTS,
    availability: "content-only",
    enabledTargets: ["media", "selection", "posts-and-cards", "links", "blocks"],
  });
  assert.equal(outcomeTitle({ ok: true, saved: "image" }, "image"), "Image saved");
  assert.equal(outcomeTitle({ ok: true, saved: "link" }, "video"), "Saved as a link: the video itself could not be fetched");
  assert.equal(externalReactionOutcomeTitle({ ok: true, saved: "image" }, { ...reaction, given: true }), "Like on X recorded");
  assert.equal(externalReactionOutcomeTitle({ ok: true }, { ...reaction, given: true }), "Like on X already on record");
  assert.equal(externalReactionOutcomeTitle({ ok: true, removed: 1 }, { ...reaction, given: false }), "Like on X withdrawn from the record");
});

test("malformed reply fixtures are rejected by the v2 readers", async () => {
  const api = { runtime: { sendNativeMessage: async () => ({ ok: true, reactions: [{ title: "Missing ID" }] }) } };
  assert.deepEqual(await sendToHost(api, listReactionsRequest()), {
    ok: false, outcomeUnknown: true, error: "The application sent no usable reply.",
  });
  assert.equal(recordedSetting({ ok: true, state: { recordedExternalReactions: "x-like" } }), null);
  assert.equal(recordingSwitches({ ok: true, state: { recordsExternalReactions: true } }), null);
  assert.equal(hostActions({ ok: true, state: { actions: "save" } }), null);
  assert.equal(hostActions({ ok: true, state: {} }), null);
  const refusal = { ok: false, error: "The application refused the request." };
  assert.equal(outcomeTitle(refusal, "image"), refusal.error);
  assert.equal(externalReactionOutcomeTitle(refusal, { ...reaction, given: true }), refusal.error);
});

nativeHostTest("the host accepts the extension's protocol version and refuses the versions either side of it", async (askHost) => {
  const { replies } = await askHost([
    { version: PROTOCOL_VERSION, action: "list-reactions" },
    { version: PROTOCOL_VERSION + 1, action: "list-reactions" },
    { version: PROTOCOL_VERSION - 1, action: "list-reactions" },
    { version: PROTOCOL_VERSION + 1, action: "an-action-of-a-later-version" },
    { version: PROTOCOL_VERSION, action: "an-action-of-a-later-application" },
  ]);
  const [accepted, later, earlier, laterAction, laterApplication] = replies;
  assert.equal(accepted.ok, true);
  // Each refusal names the side to update: the one sending the other version, whatever
  // action it names, and for an action of the same version the application.
  assert.equal(later.ok, false);
  assert.equal(later.error, `Request version ${PROTOCOL_VERSION + 1} is not supported. Update the application.`);
  assert.equal(earlier.ok, false);
  assert.equal(earlier.error, `Request version ${PROTOCOL_VERSION - 1} is not supported. Update the browser extension.`);
  assert.equal(laterAction.error, `Request version ${PROTOCOL_VERSION + 1} is not supported. Update the application.`);
  assert.equal(laterApplication.error, unsupportedActionError("an-action-of-a-later-application"));
});

nativeHostTest("the host reads every action the extension sends and every kind of thing it saves", async (askHost) => {
  const actions = [...new Set(requestCases.map(({ actual }) => actual.action))].sort();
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
  const unread = requests.filter((_, index) =>
    [UNREADABLE_ERROR, unsupportedActionError(requests[index].action)].includes(replies[index].error));
  assert.deepEqual(unread, requests.slice(-2), "only the action and the kind the extension never sends are refused unread");
  assert.equal(replies.at(-2).error, unsupportedActionError("an-action-no-one-sends"));
  assert.equal(replies.at(-1).error, UNREADABLE_ERROR);
  assert.deepEqual(items, []);
});

nativeHostTest("every part of the state in the host's replies is read by the extension", async (askHost) => {
  const { replies } = await askHost([{ version: PROTOCOL_VERSION, action: "list-reactions" }]);
  const { state } = replies[0];
  assert.deepEqual(Object.keys(state).sort(), Object.keys(replyFixture.state).sort());
  // With no Pro license the host lists no keys for Scroll Rescue, and where no
  // application is beside it, notes nothing of the clipboard.
  const performed = Object.keys(REQUEST_DEFINITION.actions).filter((action) => action !== "list-external-keys" &&
    (process.platform === "darwin" || !["note-copy", "set-noting-clipboard-origin"].includes(action)));
  assert.deepEqual(hostActions(replies[0]), new Set(performed));
  assert.equal(typeof state.revision, "string");
  assert.ok(recordedSetting(replies[0]));
  assert.ok(recordingSwitches(replies[0]));
  assert.deepEqual(sitesNotFound(replies[0]), new Map());
  assert.ok(sitePreservationTiers(replies[0]) instanceof Map);
  assert.deepEqual(normalizeCaptureBarConfiguration(state.captureBar), state.captureBar);
});

nativeHostTest("the host records the external reactions the extension knows, each counted on the site the extension names", async (askHost) => {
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

nativeHostTest("the host reads each check of a site the extension can send, and no other", async (askHost) => {
  const sites = [...new Set(EXTERNAL_REACTIONS.map((reaction) => reaction.siteIdentifier))];
  const requests = [
    ...sites.flatMap((site) => SITE_CHECK_FINDINGS.map((found) => noteSiteCheckRequest(site, found))),
    noteSiteCheckRequest("a-site-no-one-checks", "post"),
    noteSiteCheckRequest("x", "a-finding-no-check-makes"),
  ];
  const { replies } = await askHost(requests);
  const unreadable = "The check of the site could not be read.";
  for (const [index, request] of requests.slice(0, -2).entries()) {
    // Kept, or refused for the site having no reaction recorded: either way, read.
    assert.notEqual(replies[index].error, unreadable, `${request.site} ${request.found}`);
    assert.ok(Array.isArray(replies[index].state.sitesNotFound), `${request.site} ${request.found}`);
  }
  assert.deepEqual(replies.slice(-2).map((reply) => reply.error), [unreadable, unreadable]);

  const findings = swiftRawCases(
    swiftDeclarationBody(await swiftDeclaration(["Sources", "LikeButtonCore"], /\benum SiteCheckFinding:\s*String\b/)),
  );
  assert.deepEqual(findings, SITE_CHECK_FINDINGS, "the same findings, from least to most");
});

nativeHostTest("the host keeps as many characters of text as the extension sends", async (askHost) => {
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

  assert.equal(normalizeCaptureBarConfiguration, globalThis.universalLikeButtonCommon.normalizeCaptureBarConfiguration);
  for (const { name, input, overrides } of contract.decodingCases) {
    const expected = { ...contract.defaults, ...overrides };
    assert.deepEqual(clone(common.normalizeCaptureBarConfiguration(input)), expected, name);
    assert.deepEqual(normalizeCaptureBarConfiguration(input), expected, name);
  }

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
  assert.equal(common.BACKLOG_RESCUE_AVAILABLE_KEY, BACKLOG_RESCUE_AVAILABLE_KEY);
  assert.equal(common.RESCUE_LIST_KEYS_MESSAGE_TYPE, RESCUE_LIST_KEYS_MESSAGE_TYPE);
  assert.equal(common.RESCUE_START_MESSAGE_TYPE, RESCUE_START_MESSAGE_TYPE);
  assert.equal(typeof common.detectBacklogRescueTarget, "function");
  assert.equal(typeof common.externalSubjectKey, "function");
  assert.deepEqual(detectBacklogRescueTarget("https://x.com/i/bookmarks"), {
    site: "x", externalReaction: "x-bookmark", label: "X Bookmarks",
  });
  assert.equal(externalSubjectKey("x-bookmark", "https://x.com/NASA/status/123456"), "123456");

  const manifest = await readManifest();
  assert.ok(manifest.content_scripts.length >= 6);
  const captureEntries = manifest.content_scripts.filter((script) => script.js.includes("captureBar.js"));
  assert.equal(captureEntries.length, 7);
  for (const script of manifest.content_scripts) {
    assert.equal(script.js[0], "siteScriptCommon.js", "every content_scripts entry must load siteScriptCommon.js first");
    if (script.js.includes("captureBar.js")) {
      assert.equal(script.run_at, "document_idle", "bundled capture bar entries must load at document_idle");
      assert.deepEqual(script.js, BUNDLED_CAPTURE_BAR_SCRIPTS, "every bundled capture bar entry must omit product/reading recognizers and stay ordered");
    } else {
      assert.equal(script.run_at, "document_start", "passive site watchers must load at document_start");
    }
    for (const file of script.js) {
      await access(path.join(repositoryDirectory, "BrowserExtension", file));
    }
  }
});

test("host rules sort raw keys before applying the cap and allow overrides until the first excess host", () => {
  const entries = Array.from({ length: CAPTURE_BAR_MAXIMUM_HOST_RULES - 1 }, (_, index) => [
    `host-${String(index).padStart(3, "0")}.example`,
    "included",
  ]);
  const expected = Object.fromEntries([...entries, ["z.example", "excluded"]]);
  const raw = Object.fromEntries([
    ...entries,
    ["z.example", "included"],
    ["z.example.", "excluded"],
    ["zz.example", "included"],
    ["\u200bhost-000.example", "excluded"],
  ].reverse());
  assert.deepEqual(normalizeCaptureBarConfiguration({ hostRules: raw }).hostRules, expected);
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

nativeHostTest("the host takes a pin on each of the Pinterest hosts the manifest names, and has no other", async (askHost) => {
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

test("PRESERVATION_TIER_LABELS matches PreservationTier raw values in LikeButtonCore", async () => {
  const declaration = await swiftDeclaration(["Sources", "LikeButtonCore"], /\bpublic enum PreservationTier:\s*String\b/);
  const swiftTiers = swiftRawCases(swiftDeclarationBody(declaration)).sort();
  assert.deepEqual(Object.keys(PRESERVATION_TIER_LABELS).sort(), swiftTiers);
});

nativeHostTest("list-reactions reports per-site preservation tiers without host filesystem paths", async (askHost) => {
  const { replies } = await askHost([listReactionsRequest()]);
  const reply = replies[0];
  assert.equal(reply.ok, true);
  const tiers = sitePreservationTiers(reply);
  assert.ok(tiers instanceof Map);
  const expectedSites = [...new Set(EXTERNAL_REACTIONS.map((each) => each.siteIdentifier))].sort();
  assert.deepEqual([...tiers.keys()].sort(), expectedSites);
  assert.equal(preservationTierLabel(tiers.get("x")), "Local Media + Text");
  assert.equal(preservationTierLabel(tiers.get("youtube")), "Link Only");
  assert.equal(preservationTierLabel(tiers.get("pinterest")), "Local Image");
  const serializedState = JSON.stringify(reply.state ?? {});
  assert.ok(!serializedState.includes("/Users/") && !serializedState.includes("/var/"), "HostState must never expose host paths");
});
