// SPDX-License-Identifier: MIT

import assert from "node:assert/strict";
import test, { mock } from "node:test";

import {
  BUNDLED_CAPTURE_BAR_SCRIPTS,
  CAPTURE_BAR_SCRIPTS,
  ALL_SITES,
  validInternalMessage,
  isFromAnotherVersion,
  ANOTHER_VERSION_REPLY,
  SITE_CHECK_FINDINGS,
  SITE_CHECK_MESSAGE_TYPE,
  siteNotFoundText,
  sitesNotFound,
  CAPTURE_BAR_DEFAULTS,
  CAPTURE_BAR_REACTIONS_MESSAGE_TYPE,
  CAPTURE_BAR_SAVE_MESSAGE_TYPE,
  CAPTURE_BAR_SETTING_KEY,
  CLIPBOARD_ORIGIN_SETTING_KEY,
  OPEN_CAPTURE_BAR_COMMAND,
  PAGE_COPY_MESSAGE_TYPE,
  bundledSiteMatches,
  captureBarScript,
  isHostAllowedByCaptureBar,
  isNotingClipboardOrigin,
  normalizeCaptureBarConfiguration,
  noteCopyRequest,
  setCaptureBarConfigurationRequest,
  setNotingClipboardOriginRequest,
  pageCopyScript,
  saveRequestForCandidate,
  EXTERNAL_REACTIONS,
  EXTERNAL_REACTION_MESSAGE_TYPE,
  HOST_NAME,
  MAXIMUM_EXTERNAL_TITLE_LENGTH,
  NOT_CONNECTED_MESSAGE,
  SAFARI_NOT_CONNECTED_MESSAGE,
  notConnectedMessage,
  NO_IMAGE_BEHIND_LINK_REPLY,
  RETRY_MENU_ID,
  ROOT_MENU_ID,
  SAVE_MENUS,
  externalReaction,
  externalReactionOutcomeTitle,
  externalReactionRequest,
  headingMenuId,
  isCompleteCaptureReply,
  isRecorded,
  recordedSetting,
  recordingSwitches,
  setRecordedRequest,
  setRecordingRequest,
  isWebAddress,
  isCheckoutOrPaymentURL,
  listReactionsRequest,
  menuDefinitions,
  menuItemId,
  menuItemTarget,
  menuTitle,
  outcomeTitle,
  pageNotReadableReply,
  parentMenuId,
  reactionFace,
  retryMenuDefinition,
  saveRequestForPage,
  saveRequestFromMenuClick,
  sendToHost,
  HOST_TIMEOUT_MESSAGE,
} from "../BrowserExtension/protocol.js";
import { readManifest } from "../TestSupport/index.mjs";

const tab = { id: 7, url: "https://example.com/gallery", title: "Cats" };
const page = { pageURL: "https://example.com/gallery", pageTitle: "Cats" };
const reactions = [
  { id: "thumbs-up", symbol: "👍", title: "Like" },
  { id: "heart", symbol: "❤️", title: "Love" },
];
/** A right-click on an image that is itself a link, with text selected: every kind is on offer. */
const everything = {
  mediaType: "image",
  srcUrl: "https://cdn.example.com/cat.jpg",
  linkUrl: "https://example.com/big",
  selectionText: "a sentence",
  pageUrl: tab.url,
};

test("host name uses only the characters a native messaging host may have", () => {
  assert.match(HOST_NAME, /^[a-z0-9_]+(\.[a-z0-9_]+)*$/);
});

test("each save menu is shown only for its own context, and names the kind it stores", () => {
  assert.deepEqual(
    SAVE_MENUS.map((menu) => [menu.name, menu.kind, menu.context, menu.placement]),
    [
      ["image", "image", "image", "direct"],
      ["video", "video", "video", "direct"],
      ["text", "text", "selection", "direct"],
      ["page", "page", "page", "direct"],
      ["link", "link", "link", "submenu"],
      ["image-behind-link", "image", "link", "submenu"],
    ],
  );
  assert.deepEqual(SAVE_MENUS.filter((menu) => menu.searchesPage).map((menu) => menu.name), ["image-behind-link"]);
});

test("everything is under one top-level menu, so the browser adds no menu of its own", () => {
  const definitions = menuDefinitions(reactions);
  assert.deepEqual(definitions.filter((definition) => !definition.parentId), [
    { id: ROOT_MENU_ID, title: "Save with reaction", contexts: ["image", "video", "selection", "page", "link"] },
  ]);
  assert.equal(new Set(definitions.map((definition) => definition.id)).size, definitions.length);
  // The browser needs a parent to exist before its children.
  for (const [index, definition] of definitions.entries()) {
    if (!definition.parentId) continue;
    const parentIndex = definitions.findIndex((candidate) => candidate.id === definition.parentId);
    assert.ok(parentIndex >= 0 && parentIndex < index, definition.id);
  }
});

/** What the top-level menu lists, top to bottom, for a click the browser reports these contexts for. */
function shownAtTopLevel(contexts) {
  return menuDefinitions(reactions)
    .filter((definition) => definition.parentId === ROOT_MENU_ID)
    .filter((definition) => definition.contexts.some((context) => contexts.includes(context)))
    .map((definition) => (definition.enabled === false ? `[${definition.title}]` : definition.title));
}

test("an image's reactions come first under a heading, and a link's menus are nested at the bottom", () => {
  assert.deepEqual(shownAtTopLevel(["image"]), ["[Save image]", "👍 Like", "❤️ Love"]);
  assert.deepEqual(shownAtTopLevel(["image", "link"]), [
    "[Save image]", "👍 Like", "❤️ Love", "Save link", "Save image behind link",
  ]);
  assert.deepEqual(shownAtTopLevel(["video"]), ["[Save video]", "👍 Like", "❤️ Love"]);
  assert.deepEqual(shownAtTopLevel(["link"]), ["Save link", "Save image behind link"]);
  assert.deepEqual(shownAtTopLevel(["selection"]), ["[Save selected text]", "👍 Like", "❤️ Love"]);
  assert.deepEqual(shownAtTopLevel(["selection", "link"]), [
    "[Save selected text]", "👍 Like", "❤️ Love", "Save link", "Save image behind link",
  ]);
  assert.deepEqual(shownAtTopLevel(["page"]), ["[Save page]", "👍 Like", "❤️ Love"]);
});

test("each reaction item names its save menu, wherever it is placed", () => {
  const definitions = menuDefinitions(reactions);
  for (const menu of SAVE_MENUS) {
    const items = definitions.filter((definition) => menuItemTarget(definition.id)?.menuName === menu.name);
    assert.deepEqual(items.map((item) => item.title), ["👍 Like", "❤️ Love"], menu.name);
    const parentId = menu.placement === "direct" ? ROOT_MENU_ID : parentMenuId(menu.name);
    for (const item of items) {
      assert.equal(item.parentId, parentId);
      assert.deepEqual(item.contexts, [menu.context]);
    }
    // A heading is not a reaction, and a nested menu's title is the only place its kind is named.
    const label = definitions.find((definition) => definition.id === (menu.placement === "direct" ? headingMenuId(menu.name) : parentId));
    assert.equal(label.title, menu.title);
    assert.equal(menuItemTarget(label.id), null);
  }
});

test("the not-connected item appears wherever a save menu would", () => {
  assert.deepEqual(retryMenuDefinition().contexts, ["image", "video", "selection", "page", "link"]);
  assert.equal(retryMenuDefinition().id, RETRY_MENU_ID);
});

test("a menu item identifier carries its menu and reaction, and nothing else does", () => {
  assert.deepEqual(menuItemTarget(menuItemId("image", "heart")), { menuName: "image", reactionId: "heart" });
  assert.deepEqual(menuItemTarget(menuItemId("text", "thumbs-up")), { menuName: "text", reactionId: "thumbs-up" });
  assert.deepEqual(menuItemTarget("save:image-behind-link:heart"), { menuName: "image-behind-link", reactionId: "heart" });
  for (const id of ["save:image", "save:image:", "save:audio:heart", "reaction:heart", "heading:image", ROOT_MENU_ID, RETRY_MENU_ID, "", 42, undefined]) {
    assert.equal(menuItemTarget(id), null, String(id));
  }
});

test("the clicked menu decides what is saved, whatever else is under the pointer", () => {
  const request = (menuName) => saveRequestFromMenuClick(everything, tab, { menuName, reactionId: "heart" });
  const common = { version: 2, action: "save", reaction: "heart", ...page };
  assert.deepEqual(request("image"), { ...common, kind: "image", url: "https://cdn.example.com/cat.jpg" });
  assert.deepEqual(request("link"), { ...common, kind: "link", url: "https://example.com/big" });
  assert.deepEqual(request("text"), { ...common, kind: "text", text: "a sentence" });
  assert.deepEqual(request("page"), { ...common, kind: "page" });
});

test("a click that lacks the content its menu names saves nothing", () => {
  const target = (menuName) => ({ menuName, reactionId: "heart" });
  const linkOnly = { linkUrl: "https://example.com/big", pageUrl: tab.url };
  assert.equal(saveRequestFromMenuClick(linkOnly, tab, target("image")), null);
  assert.equal(saveRequestFromMenuClick(linkOnly, tab, target("text")), null);
  assert.equal(saveRequestFromMenuClick({ pageUrl: tab.url }, tab, target("link")), null);
  const video = { mediaType: "video", srcUrl: "https://cdn.example.com/clip.mp4", pageUrl: tab.url };
  assert.equal(saveRequestFromMenuClick(video, tab, target("image")), null);
  assert.equal(saveRequestFromMenuClick(everything, tab, { menuName: "audio", reactionId: "heart" }), null);
});

test("a video is saved by its address, and only where the browser reports a video", () => {
  const target = { menuName: "video", reactionId: "laugh" };
  const click = { mediaType: "video", srcUrl: "https://i.example.com/clip.mp4", pageUrl: tab.url };
  assert.deepEqual(saveRequestFromMenuClick(click, tab, target), {
    version: 2, action: "save", reaction: "laugh", kind: "video", url: "https://i.example.com/clip.mp4", ...page,
  });
  // A same-origin stream is bookmarked using its page URL.
  assert.deepEqual(saveRequestFromMenuClick({ ...click, srcUrl: "blob:https://example.com/0a1b" }, tab, target), saveRequestForPage(tab, "laugh"));
  assert.equal(saveRequestFromMenuClick({ ...click, mediaType: "image" }, tab, target), null);
  assert.equal(saveRequestFromMenuClick({ ...click, mediaType: "audio" }, tab, target), null);
  assert.equal(saveRequestFromMenuClick({ mediaType: "video", pageUrl: tab.url }, tab, target), null);
  // The image menu does not take a video either.
  assert.equal(saveRequestFromMenuClick(click, tab, { menuName: "image", reactionId: "laugh" }), null);
});

test("the image behind a link is saved as an image, from the address the page search found", () => {
  const target = { menuName: "image-behind-link", reactionId: "heart" };
  const linkOnly = { linkUrl: "https://example.com/big", pageUrl: tab.url };
  assert.deepEqual(saveRequestFromMenuClick(linkOnly, tab, target, "https://cdn.example.com/hidden.jpg"), {
    version: 2, action: "save", reaction: "heart", kind: "image", url: "https://cdn.example.com/hidden.jpg", ...page,
  });
  // Without a found image nothing is saved: the link is never stored in its place.
  assert.equal(saveRequestFromMenuClick(linkOnly, tab, target), null);
  assert.equal(saveRequestFromMenuClick(linkOnly, tab, target, { address: "https://cdn.example.com/a.jpg" }), null);
  // The image the browser itself reported is not this menu's to save either.
  assert.equal(saveRequestFromMenuClick({ ...everything, linkUrl: undefined }, tab, target, "https://cdn.example.com/a.jpg"), null);
  // A found address changes nothing for the menus that do not search.
  assert.equal(
    saveRequestFromMenuClick(linkOnly, tab, { menuName: "link", reactionId: "heart" }, "https://cdn.example.com/a.jpg").url,
    "https://example.com/big",
  );
});

test("the page address comes from the click when the tab does not give one", () => {
  const request = saveRequestFromMenuClick({ pageUrl: "https://example.com/framed" }, undefined, { menuName: "page", reactionId: "heart" });
  assert.equal(request.pageURL, "https://example.com/framed");
  assert.equal(request.pageTitle, undefined);
  assert.ok(!("pageTitle" in JSON.parse(JSON.stringify(request))));
});

test("the toolbar asks for the page in the tab", () => {
  assert.deepEqual(saveRequestForPage(tab, "laugh"), {
    version: 2, action: "save", reaction: "laugh", kind: "page", ...page,
  });
  assert.equal(saveRequestForPage({ ...tab, incognito: true }, "laugh"), null);
});

test("only http and https addresses count as web addresses", () => {
  assert.ok(isWebAddress("https://example.com/"));
  assert.ok(isWebAddress("HTTP://example.com"));
  for (const address of ["chrome://extensions", "file:///tmp/a", "about:blank", "https://", "", undefined]) {
    assert.ok(!isWebAddress(address), String(address));
  }
});

test("a reply from the application is passed through", async () => {
  const calls = [];
  const api = { runtime: { sendNativeMessage: async (...parameters) => (calls.push(parameters), { ok: true, saved: "link" }) } };
  assert.deepEqual(await sendToHost(api, listReactionsRequest()), { ok: true, saved: "link" });
  assert.deepEqual(calls, [[HOST_NAME, { version: 2, action: "list-reactions" }]]);
});

test("an application that does not answer in time becomes a timeout reply, not a disconnection", async () => {
  mock.timers.enable({ apis: ["setTimeout"] });
  try {
    const api = { runtime: { sendNativeMessage: () => new Promise(() => {}) } };
    const reply = sendToHost(api, listReactionsRequest());
    mock.timers.tick(20_000);
    assert.deepEqual(await reply, { ok: false, outcomeUnknown: true, error: HOST_TIMEOUT_MESSAGE });
  } finally {
    mock.timers.reset();
  }
});

test("a missing application becomes a not-connected reply instead of an exception", async () => {
  const api = { runtime: { sendNativeMessage: async () => { throw new Error("Specified native messaging host not found."); } } };
  assert.deepEqual(await sendToHost(api, listReactionsRequest()), {
    ok: false, notConnected: true, error: NOT_CONNECTED_MESSAGE,
    detail: "Specified native messaging host not found.",
  });
  const sanitized = { runtime: { sendNativeMessage: async () => { throw new Error("bad\ncontrol\t" + "x".repeat(250)); } } };
  const sanitizedReply = await sendToHost(sanitized, listReactionsRequest());
  assert.equal(sanitizedReply.ok, false);
  assert.equal(sanitizedReply.notConnected, true);
  assert.equal(sanitizedReply.detail.length, 200);
  assert.ok(!/[\x00-\x1f\x7f]/.test(sanitizedReply.detail));

  const safariAPI = {
    runtime: {
      getURL: () => "safari-web-extension://example-id/",
      sendNativeMessage: async () => { throw new Error("Unable to reach host."); },
    },
  };
  assert.equal(notConnectedMessage(safariAPI), SAFARI_NOT_CONNECTED_MESSAGE);
  assert.equal(notConnectedMessage(api), NOT_CONNECTED_MESSAGE);
  assert.deepEqual(await sendToHost(safariAPI, listReactionsRequest()), {
    ok: false, notConnected: true, error: SAFARI_NOT_CONNECTED_MESSAGE,
    detail: "Unable to reach host.",
  });
});

test("what the pointer capture bar describes becomes a typed v2 save request", () => {
  const tab = { url: "https://example.com/post", title: "A post" };
  const base = { version: 2, action: "save", reaction: "heart", pageURL: tab.url, pageTitle: tab.title };
  assert.deepEqual(saveRequestForCandidate(tab, "heart", { kind: "image", address: "https://example.com/a.png" }), {
    ...base, kind: "image", url: "https://example.com/a.png",
  });
  assert.deepEqual(
    saveRequestForCandidate(tab, "heart", { kind: "image", address: "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jVZkAAAAASUVORK5CYII=", title: "Chart" }),
    { ...base, kind: "image", url: "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jVZkAAAAASUVORK5CYII=", title: "Chart" },
  );
  assert.deepEqual(saveRequestForCandidate(tab, "heart", { kind: "video", address: "https://example.com/a.mp4" }), {
    ...base, kind: "video", url: "https://example.com/a.mp4",
  });
  assert.deepEqual(
    saveRequestForCandidate(tab, "heart", { kind: "link", address: "https://example.com/next", title: "Next article" }),
    { ...base, kind: "link", url: "https://example.com/next", title: "Next article" },
  );
  assert.deepEqual(
    saveRequestForCandidate(tab, "heart", { kind: "text", text: "Some words", title: "Quote — A post" }),
    { ...base, kind: "text", text: "Some words", title: "Quote — A post" },
  );
  assert.deepEqual(saveRequestForCandidate(tab, "heart", { kind: "page", address: tab.url, title: "A post" }), {
    ...base, kind: "page",
  });
  assert.deepEqual(
    saveRequestForCandidate(
      tab,
      "heart",
      { kind: "post", address: "https://x.com/NASA/status/1", title: "NASA on X", text: "Liftoff" },
      { media: [{ kind: "image", url: "https://pbs.twimg.com/media/a?format=jpg&name=orig" }] },
    ),
    {
      ...base,
      kind: "post",
      url: "https://x.com/NASA/status/1",
      title: "NASA on X",
      text: "Liftoff",
      media: [{ kind: "image", url: "https://pbs.twimg.com/media/a?format=jpg&name=orig" }],
    },
  );
  // Nothing the application could be given.
  assert.equal(saveRequestForCandidate(tab, "heart", { kind: "image", address: "blob:https://example.com/1" }), null);
  assert.equal(saveRequestForCandidate(tab, "heart", { kind: "image", address: "data:text/html;base64,AA" }), null);
  assert.equal(saveRequestForCandidate(tab, "heart", { kind: "text", text: "   " }), null);
  assert.equal(saveRequestForCandidate(tab, "heart", { kind: "post", address: "javascript:alert(1)" }), null);
  assert.equal(saveRequestForCandidate(tab, "heart", { kind: "toString", address: "https://example.com/" }), null);
  assert.equal(saveRequestForCandidate(tab, "heart", null), null);
  assert.equal(saveRequestForCandidate(tab, "", { kind: "link", address: "https://example.com/" }), null);
});

test("unified capture bar configuration normalizes presets, host rules, and patch requests", () => {
  assert.deepEqual(normalizeCaptureBarConfiguration(undefined), CAPTURE_BAR_DEFAULTS);
  assert.equal(isHostAllowedByCaptureBar(CAPTURE_BAR_DEFAULTS, "example.com"), true);
  assert.equal(isHostAllowedByCaptureBar(CAPTURE_BAR_DEFAULTS, "figma.com"), false);
  assert.equal(
    isHostAllowedByCaptureBar({ ...CAPTURE_BAR_DEFAULTS, hostRules: { "figma.com": "included" } }, "figma.com"),
    true,
  );
  assert.equal(
    isHostAllowedByCaptureBar({ ...CAPTURE_BAR_DEFAULTS, hostRules: { "example.com": "excluded" } }, "EXAMPLE.COM."),
    false,
  );
  assert.equal(isHostAllowedByCaptureBar({ ...CAPTURE_BAR_DEFAULTS, siteScope: "disabled" }, "example.com"), false);
  assert.deepEqual(setCaptureBarConfigurationRequest({ orientation: "vertical" }), {
    version: 2,
    action: "set-capture-bar-configuration",
    captureBar: { orientation: "vertical" },
  });
});

test("an unusable reply becomes a failure", async () => {
  const api = { runtime: { sendNativeMessage: async () => undefined } };
  assert.equal((await sendToHost(api, listReactionsRequest())).ok, false);
});

test("the manifest's standing site access bundles the capture bar across all seven sites, and dynamic injection excludes them", async () => {
  const manifest = await readManifest();
  assert.equal(manifest.incognito, "not_allowed");
  assert.ok(manifest.description.length <= 132, `manifest description too long: ${manifest.description.length}`);
  assert.deepEqual([...manifest.permissions].sort(), ["activeTab", "alarms", "contextMenus", "nativeMessaging", "scripting", "storage"]);
  assert.deepEqual(manifest.optional_host_permissions, ALL_SITES);
  const script = captureBarScript(manifest);
  assert.deepEqual(script.matches, ALL_SITES);
  assert.deepEqual(script.js, CAPTURE_BAR_SCRIPTS);
  const scriptSites = bundledSiteMatches(manifest);
  assert.deepEqual(script.excludeMatches, scriptSites);
  assert.deepEqual(manifest.host_permissions, ["https://cdn.syndication.twimg.com/*", ...scriptSites]);
  // Every integrated site separates its document_start passive watcher (plus the
  // Pro-gated backlog rescue script on X, Reddit, and Bluesky) from its document_idle
  // capture bar scripts (which omit product and reading recognizers).
  const passiveEntries = manifest.content_scripts.filter((entry) => entry.run_at === "document_start");
  const captureEntries = manifest.content_scripts.filter((entry) => entry.run_at === "document_idle");
  assert.equal(passiveEntries.length + captureEntries.length, manifest.content_scripts.length);
  assert.deepEqual(passiveEntries.map((entry) => entry.js), [
    ["siteScriptCommon.js", "xDom.js", "reactionWatcher.js", "xReactions.js", "rescueMode.js"],
    ["siteScriptCommon.js", "reactionWatcher.js", "youtubeReactions.js"],
    ["siteScriptCommon.js", "reactionWatcher.js", "redditReactions.js", "rescueMode.js"],
    ["siteScriptCommon.js", "reactionWatcher.js", "githubReactions.js"],
    ["siteScriptCommon.js", "reactionWatcher.js", "blueskyLabels.js", "blueskyReactions.js", "rescueMode.js"],
    ["siteScriptCommon.js", "reactionWatcher.js", "pinterestReactions.js"],
    ["siteScriptCommon.js", "reactionWatcher.js", "discordReactions.js"],
  ]);
  assert.deepEqual(captureEntries.map((entry) => entry.js), Array.from({ length: 7 }, () => [...BUNDLED_CAPTURE_BAR_SCRIPTS]));
  assert.deepEqual(captureEntries.map((entry) => entry.matches), passiveEntries.map((entry) => entry.matches));
  assert.equal(BUNDLED_CAPTURE_BAR_SCRIPTS.includes("captureProduct.js"), false);
  assert.equal(BUNDLED_CAPTURE_BAR_SCRIPTS.includes("captureReading.js"), false);
  assert.equal(CAPTURE_BAR_SCRIPTS.includes("captureProduct.js"), true);
  assert.equal(CAPTURE_BAR_SCRIPTS.includes("captureReading.js"), true);
  const sitesOf = (entry) => [
    ...new Set(
      entry.matches.map((pattern) => {
        const match = /^https:\/\/(\*\.)?([a-z0-9.-]+)\/\*$/.exec(pattern);
        assert.ok(match, `${pattern} is not one site over https`);
        return match[2].split(".").at(match[2].startsWith("pinterest.") ? 0 : -2);
      }),
    ),
  ];
  assert.deepEqual(passiveEntries.map(sitesOf), [["x", "twitter"], ["youtube"], ["reddit"], ["github"], ["bsky"], ["pinterest"], ["discord"]]);
  const pinterest = passiveEntries.find((entry) => entry.js.includes("pinterestReactions.js")).matches;
  assert.ok(pinterest.includes("https://*.pinterest.com/*") && pinterest.includes("https://pinterest.co.uk/*"));
  assert.ok(pinterest.every((pattern) => /^https:\/\/(\*\.)?pinterest\.[a-z]{2,3}(\.[a-z]{2})?\/\*$/.test(pattern)));
  assert.ok(manifest.commands?.[OPEN_CAPTURE_BAR_COMMAND]?.description);
  assert.ok(manifest.commands?.[OPEN_CAPTURE_BAR_COMMAND]?.suggested_key?.default);
});

test("a like a page reports becomes a request to record it, and one taken back a request to withdraw it", () => {
  const xTab = { id: 7, url: "https://x.com/home", title: "Home / X", incognito: false };
  const message = { type: EXTERNAL_REACTION_MESSAGE_TYPE, externalReaction: "x-like", given: true, address: "https://x.com/NASA/status/1", title: "NASA on X" };
  assert.deepEqual(externalReactionRequest(xTab, message), {
    version: 2,
    action: "record-external-reaction",
    externalReaction: "x-like",
    url: "https://x.com/NASA/status/1",
    pageURL: "https://x.com/home",
    pageTitle: "Home / X",
    title: "NASA on X",
  });
  assert.equal(externalReactionRequest(xTab, { ...message, given: false }).action, "withdraw-external-reaction");
  const long = externalReactionRequest(xTab, { ...message, title: "x".repeat(MAXIMUM_EXTERNAL_TITLE_LENGTH + 50) });
  assert.equal(long.title.length, MAXIMUM_EXTERNAL_TITLE_LENGTH);
  assert.equal("title" in externalReactionRequest(xTab, { ...message, title: undefined }), false);
  assert.equal(externalReactionRequest(xTab, { ...message, externalReaction: "applause" }), null);
  assert.equal(externalReactionRequest(xTab, { ...message, address: "javascript:alert(1)" }), null);
  assert.equal(externalReactionRequest(xTab, null), null);
});

test("the browser records only what the application was heard to record", () => {
  assert.equal(isRecorded(undefined, "x-like"), false);
  assert.equal(isRecorded({}, "x-like"), false);
  assert.equal(isRecorded({ "x-like": false }, "x-like"), false);
  assert.equal(isRecorded({ "x-like": "yes" }, "x-like"), false);
  assert.equal(isRecorded({ "x-like": true }, "x-like"), true);
  assert.equal(isRecorded({ "x-like": true }, "x-bookmark"), false);
  assert.equal(isRecorded({ "x-like": true }, "youtube-like"), false);
});

/** The browser's copy of the setting when only the reactions named are recorded. */
const storedOnly = (...recorded) =>
  Object.fromEntries(EXTERNAL_REACTIONS.map((each) => [each.identifier, recorded.includes(each.identifier)]));

test("an external reaction is one gesture on one site, and the extension knows those of seven sites", () => {
  assert.deepEqual(
    EXTERNAL_REACTIONS.map((reaction) => [reaction.identifier, reaction.site, reaction.label]),
    [
      ["x-like", "X", "Likes"],
      ["x-bookmark", "X", "Bookmarks"],
      ["youtube-like", "YouTube", "Likes"],
      ["reddit-upvote", "Reddit", "Upvotes"],
      ["reddit-save", "Reddit", "Saves"],
      ["github-star", "GitHub", "Stars"],
      ["bluesky-like", "Bluesky", "Likes"],
      ["bluesky-save", "Bluesky", "Saves"],
      ["pinterest-save", "Pinterest", "Saves"],
      ["discord-save", "Discord", "Saves"],
    ],
  );
  const sites = EXTERNAL_REACTIONS.map((reaction) => reaction.site);
  assert.deepEqual(sites.filter((site, index) => site !== sites[index - 1]), [...new Set(sites)]);
  assert.equal(externalReaction("x-bookmark").given, "Bookmark on X recorded");
  assert.equal(externalReaction("reddit-upvote").withdrawn, "Upvote on Reddit withdrawn from the record");
  assert.equal(externalReaction("github-star").present, "Star on GitHub already on record");
  assert.equal(externalReaction("discord-save").given, "Save on Discord recorded");
  assert.equal(externalReaction("applause"), undefined);
});

test("saveRequestForCandidate preserves same-origin per-candidate pageURL and rejects cross-origin pageURL", () => {
  const discordTab = {
    url: "https://discord.com/channels/123456789012345678/234567890123456789",
    title: "#design | Discord",
  };
  const permalink = "https://discord.com/channels/123456789012345678/234567890123456789/345678901234567890";
  const imageRequest = saveRequestForCandidate(discordTab, "heart", {
    kind: "image",
    address: "https://cdn.discordapp.com/attachments/234567890123456789/999999999999999999/pic.png?ex=7fffffff&is=60000000&hm=abc",
    pageURL: permalink,
    title: "Alice on Discord",
  });
  assert.equal(imageRequest?.pageURL, permalink);
  assert.equal(imageRequest?.kind, "image");

  const spoofed = saveRequestForCandidate(discordTab, "heart", {
    kind: "image",
    address: "https://cdn.discordapp.com/attachments/234567890123456789/999999999999999999/pic.png",
    pageURL: "https://evil.example/channels/1/2/3",
  });
  assert.equal(spoofed, null);
});

test("the copies of what a reaction was given to go with the report that it was given, and with no other", () => {
  const tab = { url: "https://x.com/home", title: "Home / X" };
  const message = {
    externalReaction: "x-like",
    given: true,
    address: "https://x.com/NASA/status/1858000000000000000",
    title: "NASA on X: \"Liftoff\"",
    words: "Liftoff\n\nfrom the pad",
  };
  const picture = { kind: "image", url: "https://pbs.twimg.com/media/a?format=jpg&name=orig" };
  const video = { kind: "video", url: "https://video.twimg.com/ext_tw_video/1/pu/vid/a.mp4" };
  assert.deepEqual(externalReactionRequest(tab, message, [video, picture]), {
    version: 2,
    action: "record-external-reaction",
    externalReaction: "x-like",
    url: "https://x.com/NASA/status/1858000000000000000",
    pageURL: "https://x.com/home",
    pageTitle: "Home / X",
    title: "NASA on X: \"Liftoff\"",
    media: [video, picture],
    text: "Liftoff\n\nfrom the pad",
  });
  const withdrawn = externalReactionRequest(tab, { ...message, given: false }, [picture]);
  assert.deepEqual(["media", "text"].filter((key) => key in withdrawn), []);
  const many = [
    { kind: "image", url: "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jVZkAAAAASUVORK5CYII=" },
    { kind: "link", url: "https://pbs.twimg.com/media/b" },
    ...["c", "d", "e", "f", "g"].map((name) => ({ kind: "image", url: `https://pbs.twimg.com/media/${name}`, extra: true })),
  ];
  assert.deepEqual(externalReactionRequest(tab, message, many).media.map((each) => each.url.split("/").at(-1)), ["c", "d", "e", "f"]);
  assert.equal("extra" in externalReactionRequest(tab, message, many).media[0], false);
  assert.equal("text" in externalReactionRequest(tab, { ...message, words: "  \n " }), false);
  assert.equal("media" in externalReactionRequest(tab, message), false);
  assert.equal(externalReactionRequest(tab, { ...message, words: "a".repeat(100_005) }).text.length, 100_000);
});

test("what a reply says is recorded is read for each reaction the extension knows", () => {
  assert.deepEqual(recordedSetting({ ok: true, state: { recordedExternalReactions: ["x-like", "mastodon-favourite"] } }), storedOnly("x-like"));
  assert.deepEqual(recordedSetting({ ok: false, error: "refused", state: { recordedExternalReactions: [] } }), storedOnly());
  assert.equal(recordedSetting({ ok: true, reactions: [] }), null);
  assert.equal(recordedSetting({ ok: true, state: { recordedExternalReactions: "x-like" } }), null);
  assert.equal(recordedSetting(undefined), null);
  assert.deepEqual(setRecordedRequest("x-like", false), {
    version: 2, action: "set-external-reaction-recorded", externalReaction: "x-like", recorded: false,
  });
});

test("the switches are read apart from what is recorded: the one over all, and each reaction's own", () => {
  const paused = { ok: true, state: { recordedExternalReactions: [], recordsExternalReactions: false, includedExternalReactions: ["x-like"] } };
  assert.deepEqual(recordingSwitches(paused), { recording: false, included: storedOnly("x-like") });
  assert.deepEqual(recordedSetting(paused), storedOnly());
  const everything = {
    ok: true,
    state: {
      recordedExternalReactions: ["x-bookmark", "x-like"],
      recordsExternalReactions: true,
      includedExternalReactions: ["x-bookmark", "x-like", "one-of-a-later-version"],
    },
  };
  assert.deepEqual(recordingSwitches(everything), { recording: true, included: storedOnly("x-like", "x-bookmark") });
  assert.equal(recordingSwitches({ ok: true }), null);
  assert.equal(recordingSwitches(undefined), null);
  assert.deepEqual(setRecordingRequest(false), { version: 2, action: "set-recording", recorded: false });
  assert.deepEqual(setRecordingRequest(true), { version: 2, action: "set-recording", recorded: true });
});

test("native transport returns settings without writing the mirror", async () => {
  const reply = {
    ok: true,
    state: { recordedExternalReactions: ["x-like"], notesClipboardOrigin: true, captureBar: CAPTURE_BAR_DEFAULTS },
  };
  const api = {
    runtime: { sendNativeMessage: async () => reply },
    storage: { local: { get: assert.fail, set: assert.fail } },
  };
  assert.equal(await sendToHost(api, listReactionsRequest()), reply);
});

test("a copy on a page becomes a request that names the page and the time, and nothing that was copied", () => {
  const tab = { url: "https://example.com/essay#part", title: "An Essay", incognito: false };
  assert.deepEqual(noteCopyRequest(tab, { type: PAGE_COPY_MESSAGE_TYPE, time: 1_800_000_000_250 }), {
    version: 2,
    action: "note-copy",
    pageURL: "https://example.com/essay#part",
    pageTitle: "An Essay",
    time: 1_800_000_000_250,
  });
  const request = noteCopyRequest(tab, { type: PAGE_COPY_MESSAGE_TYPE, time: 5, text: "what was copied" });
  assert.deepEqual(Object.keys(request).sort(), ["action", "pageTitle", "pageURL", "time", "version"]);
  for (const address of [undefined, "", "chrome://extensions", "file:///tmp/page.html", "about:blank"]) {
    assert.equal(noteCopyRequest({ url: address, title: "A page" }, { time: 5 }), null, String(address));
  }
  for (const time of [undefined, null, "5", NaN, Infinity, 0, -5]) {
    assert.equal(noteCopyRequest(tab, { time }), null, String(time));
  }
  assert.equal(noteCopyRequest(undefined, { time: 5 }), null);
});

test("the script that tells of copies runs on every site once allowed, and until then on the sites the extension reads anyway", () => {
  const manifest = {
    content_scripts: [
      { matches: ["https://x.com/*", "https://twitter.com/*"], js: ["xReactions.js"] },
      { matches: ["https://bsky.app/*", "https://x.com/*"], js: ["blueskyReactions.js"] },
    ],
  };
  assert.deepEqual(pageCopyScript(true, manifest), {
    id: "page-copy",
    matches: ALL_SITES,
    js: ["siteScriptCommon.js", "pageCopy.js"],
    runAt: "document_start",
  });
  assert.deepEqual(pageCopyScript(false, manifest).matches, ["https://x.com/*", "https://twitter.com/*", "https://bsky.app/*"]);
  assert.deepEqual(pageCopyScript(false, {}).matches, []);
});

test("clipboard origin is opt-in", () => {
  assert.deepEqual(setNotingClipboardOriginRequest(true), { version: 2, action: "set-noting-clipboard-origin", noting: true });
  for (const stored of [undefined, null, false, "true", 1]) assert.equal(isNotingClipboardOrigin(stored), false, String(stored));
  assert.equal(isNotingClipboardOrigin(true), true);
});

test("the outcome of a reported reaction says whether it was recorded, already on record or withdrawn", () => {
  const given = { externalReaction: "x-like", given: true };
  assert.equal(externalReactionOutcomeTitle({ ok: true, saved: "link" }, given), "Like on X recorded");
  assert.equal(externalReactionOutcomeTitle({ ok: true }, given), "Like on X already on record");
  assert.equal(externalReactionOutcomeTitle({ ok: true, removed: 1 }, { ...given, given: false }), "Like on X withdrawn from the record");
  assert.equal(externalReactionOutcomeTitle({ ok: false, error: NOT_CONNECTED_MESSAGE }, given), NOT_CONNECTED_MESSAGE);
  assert.equal(externalReactionOutcomeTitle({ ok: false }, given), "Not recorded");
  const bookmark = { externalReaction: "x-bookmark", given: true };
  assert.equal(externalReactionOutcomeTitle({ ok: true, saved: "link" }, bookmark), "Bookmark on X recorded");
  assert.equal(externalReactionOutcomeTitle({ ok: true }, bookmark), "Bookmark on X already on record");
  assert.equal(
    externalReactionOutcomeTitle({ ok: true, removed: 1 }, { ...bookmark, given: false }),
    "Bookmark on X withdrawn from the record",
  );
});

test("the outcome names what was saved, and says when an image could only be stored as a link", () => {
  assert.equal(outcomeTitle({ ok: true, saved: "image" }, "image"), "Image saved");
  assert.equal(outcomeTitle({ ok: true, saved: "link" }, "link"), "Link saved");
  assert.equal(outcomeTitle({ ok: true, saved: "image" }, "image-behind-link"), "Image behind link saved");
  assert.equal(outcomeTitle({ ok: true, saved: "text" }, "text"), "Selected text saved");
  assert.equal(outcomeTitle({ ok: true, saved: "file" }, "video"), "Video saved");
  assert.equal(outcomeTitle({ ok: true, saved: "link" }, "video"), "Saved as a link: the video itself could not be fetched");
  assert.equal(outcomeTitle({ ok: true, saved: "link" }, "page"), "Page saved");
  assert.equal(outcomeTitle({ ok: true, saved: "image" }, "post"), "Post saved");
  for (const menuName of ["image", "image-behind-link"]) {
    assert.equal(outcomeTitle({ ok: true, saved: "link" }, menuName), "Saved as a link: the image itself could not be fetched");
  }
  assert.equal(outcomeTitle({ ok: false, error: "The item could not be stored." }, "page"), "The item could not be stored.");
  assert.equal(outcomeTitle({ ok: false }, undefined), "Not saved");
  assert.equal(outcomeTitle({ ok: true }, undefined), "Saved");

  // Additive captureSummary truthfully reports partial failures and background retries.
  const partialPost = {
    ok: true,
    saved: "image",
    captureSummary: { outcome: "partialFailure", savedCount: 2, queuedMediaCount: 0, failedMediaCount: 1 },
  };
  assert.equal(isCompleteCaptureReply(partialPost, "post"), false);
  assert.match(outcomeTitle(partialPost, "post"), /Partially saved: 1 attachment could not be downloaded/);

  const queuedPost = {
    ok: true,
    saved: "text",
    captureSummary: { outcome: "queuedMedia", savedCount: 1, queuedMediaCount: 2, failedMediaCount: 0 },
  };
  assert.equal(isCompleteCaptureReply(queuedPost, "post"), false);
  assert.match(outcomeTitle(queuedPost, "post"), /retrying 2 attachments in the background/);

  const cleanPost = {
    ok: true,
    saved: "image",
    captureSummary: { outcome: "saved", savedCount: 2, queuedMediaCount: 0, failedMediaCount: 0 },
  };
  assert.equal(isCompleteCaptureReply(cleanPost, "post"), true);
  assert.equal(outcomeTitle(cleanPost, "post"), "Post saved");

  const partialExternal = {
    ok: true,
    saved: "image",
    captureSummary: { outcome: "partialFailure", savedCount: 1, queuedMediaCount: 1, failedMediaCount: 1 },
  };
  assert.match(
    externalReactionOutcomeTitle(partialExternal, { externalReaction: "x-like", given: true }),
    /Like on X recorded \(1 attachment unavailable, 1 attachment retrying\)/,
  );
});

test("a failed page search says nothing was saved", () => {
  assert.match(outcomeTitle(NO_IMAGE_BEHIND_LINK_REPLY, "image-behind-link"), /No image was found.*nothing was saved/);
  const reply = pageNotReadableReply(new Error("Cannot access contents of the page."));
  assert.equal(reply.ok, false);
  assert.equal(Object.hasOwn(reply, "detail"), false);
  assert.match(outcomeTitle(reply, "image-behind-link"), /did not allow.*nothing was saved/);
});

test("a menu says what the application chose for a reaction, or its emoji and title from an older application", () => {
  assert.equal(menuTitle({ id: "heart", symbol: "❤️", title: "Love", menuTitle: "Love" }), "Love");
  assert.equal(menuTitle({ id: "heart", symbol: "❤️", title: "Love", menuTitle: "❤️ Love" }), "❤️ Love");
  assert.equal(menuTitle({ id: "heart", symbol: "❤️", title: "Love" }), "❤️ Love");
  const items = menuDefinitions([{ id: "heart", symbol: "❤️", title: "Love", menuTitle: "Love" }]);
  assert.ok(items.filter((item) => item.id.endsWith(":heart")).every((item) => item.title === "Love"));
});

test("a reaction is drawn as the picture the application sent, and only as a data: image, else as its emoji", () => {
  const document = {
    createElement: (name) => ({ name, set textContent(text) { this.text = text; } }),
  };
  const picture = reactionFace({ symbol: "❤️", picture: "data:image/svg+xml;base64,PHN2Zy8+" }, document);
  assert.deepEqual([picture.name, picture.text], ["span", "❤️"]);
  const emoji = reactionFace({ symbol: "❤️" }, document);
  assert.deepEqual([emoji.name, emoji.text], ["span", "❤️"]);
  const elsewhere = reactionFace({ symbol: "❤️", picture: "https://example.com/tracker.png" }, document);
  assert.deepEqual([elsewhere.name, elsewhere.text], ["span", "❤️"]);
});

test("capture boundaries reject unsafe addresses, unknown kinds and oversized identifiers", () => {
  for (const address of ["javascript:void(0)", "data:image/svg+xml;base64,PHN2Zy8+", "https://[", "https://user:pass@example.org", "https://a\nb.example", "https:///" + "x", "https://x/" + "x".repeat(8192)]) {
    assert.equal(isWebAddress(address), false);
    for (const kind of ["image", "link", "page"]) assert.equal(saveRequestForCandidate(tab, "heart", { kind, address }), null);
  }
  assert.equal(saveRequestForCandidate(tab, "heart", { kind: "constructor" }), null);
  assert.equal(saveRequestForPage(tab, "x".repeat(257)), null);
});

test("internal messages validate their sender, fields, media bounds and tab context", () => {
  const runtime = { id: "extension", getURL: path => "chrome-extension://extension/" + path };
  const sender = { id: runtime.id, tab: { url: "https://x.com/" } };
  const valid = { type: "capture-bar-save", reaction: "like", candidate: { kind: "page" }, version: "1.0" };
  const accepts = (message, origin = sender) => validInternalMessage(message, origin, runtime);
  assert.equal(accepts(valid), true);
  assert.equal(accepts({
    ...valid,
    candidate: {
      kind: "post",
      address: "https://shop.example/products/wool-coat?variant=42",
      title: "Merino Wool Coat — $249.00",
      product: {
        price: "$249.00",
        currency: "USD",
        brand: "North Loom",
        merchant: "North Loom",
        sku: "NL-COAT-42",
        availability: "In stock",
      },
    },
  }), true);
  assert.equal(accepts(valid, { ...sender, id: "foreign" }), false);
  assert.equal(accepts(valid, { ...sender, tab: { ...sender.tab, incognito: true } }), false);
  for (const message of [
    null, [], { type: "constructor" }, { ...valid, action: "save" },
    { ...valid, candidate: { kind: "page", extensionData: true } },
    { ...valid, candidate: { kind: "post", address: sender.tab.url, media: Array(5).fill({ kind: "image", address: sender.tab.url }) } },
    { ...valid, candidate: { kind: "page", product: { unknownField: "x" } } },
    { ...valid, candidate: { kind: "page", product: { currency: "U".repeat(17) } } },
    { ...valid, candidate: { kind: "page", product: { price: "9".repeat(201) } } },
    { ...valid, candidate: { kind: "page", product: { price: 249 } } },
    { type: "reaction-counted", externalReaction: "x-like", given: "true", address: sender.tab.url },
    { type: "capture-bar-hide-host", host: "another.example", version: "1.0" },
    { type: "capture-bar-reactions" },
    { ...valid, version: 1 },
    { type: "page-copy", time: 0 },
    { type: "application-connected" },
  ]) assert.equal(accepts(message), false, JSON.stringify(message));
  assert.equal(accepts({ type: "external-reactions-recorded-check" }, { id: runtime.id, tab: { id: 1 } }), true);
  assert.equal(accepts({ type: "external-reactions-recorded-check" }, { id: runtime.id, tab: { id: 1, url: "chrome://settings" } }), false);
  assert.equal(accepts({ type: "external-reactions-recorded-check" }, { id: runtime.id, tab: { id: 1, incognito: true } }), false);
});

test("only the popup and welcome page can ask the worker for host settings", () => {
  const runtime = { id: "extension", getURL: (path) => `chrome-extension://extension/${path}` };
  const accepts = (request, path, tab) => validInternalMessage(
    { type: "host-settings", request }, { id: runtime.id, url: runtime.getURL(path), tab }, runtime,
  );
  assert.equal(accepts(listReactionsRequest(), "popup.html"), true);
  assert.equal(accepts(setNotingClipboardOriginRequest(false), "popup.html"), true);
  assert.equal(accepts(setCaptureBarConfigurationRequest({ siteScope: "all-sites" }), "welcome.html", { id: 1 }), true);
  assert.equal(accepts(setNotingClipboardOriginRequest(false), "welcome.html"), false);
  assert.equal(accepts({ version: 2, action: "save" }, "popup.html"), false);
  assert.equal(accepts(listReactionsRequest(), "other.html"), false);
});

test("messages from page scripts of another extension version are told apart", () => {
  const runtime = { getManifest: () => ({ version: "0.2.0" }) };
  for (const type of ["capture-bar-reactions", "capture-bar-save", "capture-bar-hide-host", "site-check"]) {
    assert.equal(isFromAnotherVersion({ type, version: "0.2.0" }, runtime), false, type);
    assert.equal(isFromAnotherVersion({ type, version: "0.1.0" }, runtime), true, type);
    assert.equal(isFromAnotherVersion({ type }, runtime), true, type);
  }
  assert.equal(isFromAnotherVersion({ type: "media-bar-reactions" }, runtime), true);
  assert.equal(isFromAnotherVersion({ type: "posts-seen", site: "x", addresses: [] }, runtime), false);
  for (const message of [null, [], "capture-bar-reactions", { type: 1 }]) {
    assert.equal(isFromAnotherVersion(message, runtime), false, JSON.stringify(message));
  }
  assert.match(ANOTHER_VERSION_REPLY.error, /Reload the page/);
});

test("saveRequestForCandidate forwards sanitized product metadata on product post and link saves", () => {
  const tab = { url: "https://shop.example/products/wool-coat?variant=42", title: "Wool Coat", incognito: false };
  const overlongBrand = "B".repeat(250);
  const request = saveRequestForCandidate(tab, "like", {
    kind: "post",
    address: "https://shop.example/products/wool-coat?variant=42",
    title: "Merino Wool Coat — $249.00",
    text: "Merino Wool Coat",
    product: {
      price: "  $249.00\u0007 ",
      currency: "usdollarsarewaytoolong",
      brand: overlongBrand,
      merchant: "North\nLoom",
      sku: "NL-COAT-42",
      availability: "In stock",
      extraIgnored: "should not appear",
    },
  }, {
    media: [{ kind: "image", url: "https://cdn.shop.example/coat-hero.jpg" }],
  });
  assert.deepEqual(request.product, {
    price: "$249.00",
    currency: "USDOLLARSAREWAYT",
    brand: "B".repeat(200),
    merchant: "North Loom",
    sku: "NL-COAT-42",
    availability: "In stock",
  });

  const linkProduct = saveRequestForCandidate(tab, "like", {
    kind: "link",
    address: "https://shop.example/products/wool-coat?variant=42",
    title: "Minimal Product",
    product: { price: "   ", currency: "", brand: null },
  });
  assert.equal("product" in linkProduct, false);
});

test("count and reaction messages must name a site matching both tab and subject", async () => {
  const manifest = await readManifest();
  const runtime = { id: "extension", getManifest: () => manifest };
  const sender = { id: runtime.id, tab: { url: "https://mobile.x.com/" } };
  const message = { type: "posts-seen", site: "x", addresses: ["https://x.com/user/status/12"] };
  assert.equal(validInternalMessage(message, sender, runtime), true);
  assert.equal(validInternalMessage({ ...message, site: "github" }, sender, runtime), false);
  assert.equal(validInternalMessage({ ...message, addresses: ["https://x.com.example.org/"] }, sender, runtime), false);
});

test("a check of a site's page names that site, a finding, and its version, and nothing of the page", async () => {
  const manifest = await readManifest();
  const runtime = { id: "extension", getManifest: () => manifest };
  const sender = { id: runtime.id, tab: { url: "https://www.pinterest.com/pin/804103708517843932/" } };
  const message = { type: SITE_CHECK_MESSAGE_TYPE, site: "pinterest", found: "post", version: manifest.version };
  for (const found of SITE_CHECK_FINDINGS) {
    assert.equal(validInternalMessage({ ...message, found }, sender, runtime), true, found);
  }
  assert.equal(validInternalMessage({ ...message, site: "x" }, sender, runtime), false, "another site than the tab's");
  assert.equal(validInternalMessage({ ...message, site: "example" }, sender, runtime), false, "a site no reaction is given on");
  assert.equal(validInternalMessage({ ...message, found: "everything" }, sender, runtime), false, "a finding no check makes");
  assert.equal(validInternalMessage({ ...message, address: sender.tab.url }, sender, runtime), false, "an address of the page");
  assert.equal(validInternalMessage({ ...message, version: undefined }, sender, runtime), false, "no version");
  assert.equal(validInternalMessage(message, { ...sender, frameId: 2 }, runtime), false, "a frame within the page");
});

test("a reply's sites not found are read for the sites the extension knows, and said as the application says them", () => {
  assert.equal(sitesNotFound({ ok: true, state: {} }), null, "a reply that does not say leaves the notes as they were");
  const read = sitesNotFound({ ok: true, state: { sitesNotFound: [
    { site: "pinterest", since: "2026-12-08", postsFound: true },
    { site: "youtube", since: "2026-12-01", postsFound: false },
    { site: "mastodon", since: "2026-12-01", postsFound: false },
    { site: "x", since: "8 December", postsFound: true },
    { site: "reddit", since: "2026-12-01" },
  ] } });
  assert.deepEqual([...read.keys()], ["pinterest", "youtube"]);
  assert.equal(siteNotFoundText(read.get("pinterest"), "en-GB"),
    "Buttons not found since 8 Dec. The site may have changed, so reactions given there may not be recorded.");
  assert.equal(siteNotFoundText(read.get("youtube"), "en-US"),
    "Posts not found since Dec 1. The site may have changed, so reactions given there may not be recorded.");
});

test("checkout and hash-routed payment URLs are rejected at save and internal message boundaries", async () => {
  const manifest = await readManifest();
  const runtime = { id: "extension", getManifest: () => manifest };
  const productTab = { url: "https://shop.example/products/wool-coat", title: "Wool Coat" };
  const checkoutTabs = [
    { url: "https://shop.example/checkout", title: "Checkout" },
    { url: "https://shop.example/%63heckout", title: "Encoded Checkout" },
    { url: "https://shop.example/#/checkout", title: "SPA Checkout" },
    { url: "https://shop.example/#/%63art", title: "Encoded Hash Cart" },
    { url: "https://shop.example/#!/en-us/cart/1", title: "Hash Cart" },
    { url: "https://checkout.stripe.com/c/pay/cs_123", title: "Stripe" },
  ];

  for (const checkoutTab of checkoutTabs) {
    assert.equal(isCheckoutOrPaymentURL(checkoutTab.url), true, checkoutTab.url);
    assert.equal(
      saveRequestForCandidate(checkoutTab, "like", { kind: "page", address: checkoutTab.url, title: checkoutTab.title }),
      null,
    );
    assert.equal(
      saveRequestForCandidate(checkoutTab, "like", { kind: "link", address: "https://shop.example/products/wool-coat", title: "Coat" }),
      null,
    );
    const saveMessage = {
      type: CAPTURE_BAR_SAVE_MESSAGE_TYPE,
      version: manifest.version,
      reaction: "like",
      candidate: { kind: "post", address: "https://shop.example/products/wool-coat", title: "Coat" },
    };
    assert.equal(validInternalMessage(saveMessage, { id: runtime.id, tab: checkoutTab }, runtime), false);
    assert.equal(
      validInternalMessage({ type: CAPTURE_BAR_REACTIONS_MESSAGE_TYPE, version: manifest.version }, { id: runtime.id, tab: checkoutTab }, runtime),
      false,
    );
  }

  assert.equal(
    saveRequestForCandidate(productTab, "like", { kind: "link", address: "https://shop.example/#/checkout", title: "Checkout" }),
    null,
  );
  assert.equal(
    saveRequestForCandidate(productTab, "like", { kind: "link", address: "https://shop.example/products/coat", title: "Coat" }, { address: "https://shop.example/cart" }),
    null,
  );
  assert.equal(
    validInternalMessage(
      {
        type: CAPTURE_BAR_SAVE_MESSAGE_TYPE,
        version: manifest.version,
        reaction: "like",
        candidate: {
          kind: "video",
          address: "https://x.com/user/status/1",
          videoDescriptor: { kind: "video", post: "1" },
        },
      },
      { id: runtime.id, tab: { url: "https://x.com/user/status/1#/checkout" } },
      runtime,
    ),
    false,
  );
});
