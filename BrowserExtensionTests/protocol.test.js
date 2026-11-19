import assert from "node:assert/strict";
import test from "node:test";

import {
  HOST_NAME,
  NOT_CONNECTED_MESSAGE,
  isWebAddress,
  listReactionsRequest,
  menuItemId,
  outcomeTitle,
  reactionIdFromMenuItemId,
  saveRequestForPage,
  saveRequestFromMenuClick,
  sendToHost,
} from "../BrowserExtension/protocol.js";
import { readManifest } from "./support.js";

const tab = { id: 7, url: "https://example.com/gallery", title: "Cats" };
const page = { pageURL: "https://example.com/gallery", pageTitle: "Cats" };

test("host name uses only the characters a native messaging host may have", () => {
  assert.match(HOST_NAME, /^[a-z0-9_]+(\.[a-z0-9_]+)*$/);
});

test("menu item identifiers carry the reaction and nothing else does", () => {
  assert.equal(reactionIdFromMenuItemId(menuItemId("heart")), "heart");
  assert.equal(reactionIdFromMenuItemId("save-with-reaction"), null);
  assert.equal(reactionIdFromMenuItemId("reaction:"), null);
  assert.equal(reactionIdFromMenuItemId(42), null);
});

test("an image click asks for the image", () => {
  const info = { mediaType: "image", srcUrl: "https://cdn.example.com/cat.jpg", linkUrl: "https://example.com/big", pageUrl: tab.url };
  assert.deepEqual(saveRequestFromMenuClick(info, tab, "heart"), {
    version: 1, action: "save", reaction: "heart", kind: "image", url: "https://cdn.example.com/cat.jpg", ...page,
  });
});

test("a selection wins over the link it sits in", () => {
  const info = { selectionText: "a sentence", linkUrl: "https://example.com/other", pageUrl: tab.url };
  assert.deepEqual(saveRequestFromMenuClick(info, tab, "star"), {
    version: 1, action: "save", reaction: "star", kind: "text", text: "a sentence", ...page,
  });
});

test("a link click asks for the link", () => {
  const info = { linkUrl: "https://example.com/other", pageUrl: tab.url };
  assert.deepEqual(saveRequestFromMenuClick(info, tab, "bookmark"), {
    version: 1, action: "save", reaction: "bookmark", kind: "link", url: "https://example.com/other", ...page,
  });
});

test("a click on the page itself asks for the page", () => {
  assert.deepEqual(saveRequestFromMenuClick({ pageUrl: tab.url }, tab, "thumbs-up"), {
    version: 1, action: "save", reaction: "thumbs-up", kind: "page", ...page,
  });
});

test("a video click is treated as a click on the page", () => {
  const info = { mediaType: "video", srcUrl: "https://cdn.example.com/clip.mp4", pageUrl: tab.url };
  assert.equal(saveRequestFromMenuClick(info, tab, "heart").kind, "page");
});

test("the page address comes from the click when the tab does not give one", () => {
  const request = saveRequestFromMenuClick({ pageUrl: "https://example.com/framed" }, undefined, "heart");
  assert.equal(request.pageURL, "https://example.com/framed");
  assert.equal(request.pageTitle, undefined);
  assert.ok(!("pageTitle" in JSON.parse(JSON.stringify(request))));
});

test("the toolbar asks for the page in the tab", () => {
  assert.deepEqual(saveRequestForPage(tab, "laugh"), {
    version: 1, action: "save", reaction: "laugh", kind: "page", ...page,
  });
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
  assert.deepEqual(calls, [[HOST_NAME, { version: 1, action: "list-reactions" }]]);
});

test("a missing application becomes a not-connected reply instead of an exception", async () => {
  const api = { runtime: { sendNativeMessage: async () => { throw new Error("Specified native messaging host not found."); } } };
  assert.deepEqual(await sendToHost(api, listReactionsRequest()), {
    ok: false, notConnected: true, error: NOT_CONNECTED_MESSAGE,
    detail: "Specified native messaging host not found.",
  });
});

test("an unusable reply becomes a failure", async () => {
  const api = { runtime: { sendNativeMessage: async () => undefined } };
  assert.equal((await sendToHost(api, listReactionsRequest())).ok, false);
});

test("the manifest asks for no site access", async () => {
  const manifest = await readManifest();
  assert.deepEqual([...manifest.permissions].sort(), ["activeTab", "alarms", "contextMenus", "nativeMessaging"]);
  assert.equal(manifest.host_permissions, undefined);
  assert.equal(manifest.content_scripts, undefined);
});

test("the outcome says when an image could only be stored as a link", () => {
  assert.equal(outcomeTitle({ ok: true, saved: "image" }, { kind: "image" }), "Saved");
  assert.equal(outcomeTitle({ ok: true, saved: "link" }, { kind: "link" }), "Saved");
  assert.match(outcomeTitle({ ok: true, saved: "link" }, { kind: "image" }), /Saved as a link/);
  assert.equal(outcomeTitle({ ok: false, error: "The item could not be stored." }, { kind: "page" }), "The item could not be stored.");
  assert.equal(outcomeTitle({ ok: false }, { kind: "page" }), "Not saved");
});
