import assert from "node:assert/strict";
import test from "node:test";

import {
  HOST_NAME,
  NOT_CONNECTED_MESSAGE,
  RETRY_MENU_ID,
  SAVE_MENUS,
  isWebAddress,
  listReactionsRequest,
  menuDefinitions,
  menuItemId,
  menuItemTarget,
  outcomeTitle,
  parentMenuId,
  retryMenuDefinition,
  saveRequestForPage,
  saveRequestFromMenuClick,
  sendToHost,
} from "../BrowserExtension/protocol.js";
import { readManifest } from "./support.js";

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

test("each kind of content has its own menu, shown only for its own context", () => {
  assert.deepEqual(
    SAVE_MENUS.map((menu) => [menu.kind, menu.context]),
    [["image", "image"], ["link", "link"], ["text", "selection"], ["page", "page"]],
  );
  const definitions = menuDefinitions(reactions);
  const parents = definitions.filter((definition) => !definition.parentId);
  assert.deepEqual(
    parents.map((parent) => [parent.id, parent.title, parent.contexts]),
    [
      ["save:image", "Save image with reaction", ["image"]],
      ["save:link", "Save link with reaction", ["link"]],
      ["save:text", "Save selected text with reaction", ["selection"]],
      ["save:page", "Save page with reaction", ["page"]],
    ],
  );
  for (const parent of parents) {
    const children = definitions.filter((definition) => definition.parentId === parent.id);
    assert.deepEqual(children.map((child) => child.title), ["👍 Like", "❤️ Love"]);
    // A child is offered exactly where its parent is, and names its parent's kind.
    for (const child of children) {
      assert.deepEqual(child.contexts, parent.contexts);
      assert.equal(parentMenuId(menuItemTarget(child.id).kind), parent.id);
    }
    assert.ok(definitions.indexOf(parent) < definitions.indexOf(children[0]), "a parent is created before its children");
  }
  assert.equal(new Set(definitions.map((definition) => definition.id)).size, definitions.length);
});

test("the not-connected item appears wherever a save menu would", () => {
  assert.deepEqual(retryMenuDefinition().contexts, ["image", "link", "selection", "page"]);
  assert.equal(retryMenuDefinition().id, RETRY_MENU_ID);
});

test("a menu item identifier carries its kind and reaction, and nothing else does", () => {
  assert.deepEqual(menuItemTarget(menuItemId("image", "heart")), { kind: "image", reactionId: "heart" });
  assert.deepEqual(menuItemTarget(menuItemId("text", "thumbs-up")), { kind: "text", reactionId: "thumbs-up" });
  for (const id of ["save:image", "save:image:", "save:video:heart", "reaction:heart", RETRY_MENU_ID, "", 42, undefined]) {
    assert.equal(menuItemTarget(id), null, String(id));
  }
});

test("the clicked menu decides what is saved, whatever else is under the pointer", () => {
  const request = (kind) => saveRequestFromMenuClick(everything, tab, { kind, reactionId: "heart" });
  const common = { version: 1, action: "save", reaction: "heart", ...page };
  assert.deepEqual(request("image"), { ...common, kind: "image", url: "https://cdn.example.com/cat.jpg" });
  assert.deepEqual(request("link"), { ...common, kind: "link", url: "https://example.com/big" });
  assert.deepEqual(request("text"), { ...common, kind: "text", text: "a sentence" });
  assert.deepEqual(request("page"), { ...common, kind: "page" });
});

test("a click that lacks the content its menu names saves nothing", () => {
  const target = (kind) => ({ kind, reactionId: "heart" });
  const linkOnly = { linkUrl: "https://example.com/big", pageUrl: tab.url };
  assert.equal(saveRequestFromMenuClick(linkOnly, tab, target("image")), null);
  assert.equal(saveRequestFromMenuClick(linkOnly, tab, target("text")), null);
  assert.equal(saveRequestFromMenuClick({ pageUrl: tab.url }, tab, target("link")), null);
  const video = { mediaType: "video", srcUrl: "https://cdn.example.com/clip.mp4", pageUrl: tab.url };
  assert.equal(saveRequestFromMenuClick(video, tab, target("image")), null);
  assert.equal(saveRequestFromMenuClick(everything, tab, { kind: "video", reactionId: "heart" }), null);
});

test("the page address comes from the click when the tab does not give one", () => {
  const request = saveRequestFromMenuClick({ pageUrl: "https://example.com/framed" }, undefined, { kind: "page", reactionId: "heart" });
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

test("the outcome names what was saved, and says when an image could only be stored as a link", () => {
  assert.equal(outcomeTitle({ ok: true, saved: "image" }, { kind: "image" }), "Image saved");
  assert.equal(outcomeTitle({ ok: true, saved: "link" }, { kind: "link" }), "Link saved");
  assert.equal(outcomeTitle({ ok: true, saved: "text" }, { kind: "text" }), "Selected text saved");
  assert.equal(outcomeTitle({ ok: true, saved: "link" }, { kind: "page" }), "Page saved");
  assert.match(outcomeTitle({ ok: true, saved: "link" }, { kind: "image" }), /Saved as a link/);
  assert.equal(outcomeTitle({ ok: false, error: "The item could not be stored." }, { kind: "page" }), "The item could not be stored.");
  assert.equal(outcomeTitle({ ok: false }, null), "Not saved");
});
