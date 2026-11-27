// Tests BrowserExtension/siteScriptCommon.js helpers and protocol constant parity.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";
import vm from "node:vm";

import {
  CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE,
  CAPTURE_BAR_REACTIONS_MESSAGE_TYPE,
  CAPTURE_BAR_SAVE_MESSAGE_TYPE,
  CAPTURE_BAR_SETTING_KEY,
  EXTERNAL_REACTIONS_SETTING_KEY,
  EXTERNAL_REACTION_MESSAGE_TYPE,
  MAXIMUM_COPY_COUNT,
  MAXIMUM_SEEN_ADDRESSES,
  PAGE_COPY_MESSAGE_TYPE,
  POSTS_SEEN_MESSAGE_TYPE,
  POSTS_SEEN_SETTING_KEY,
  REACTION_COUNTED_MESSAGE_TYPE,
  RECORDED_CHECK_MESSAGE_TYPE,
} from "../BrowserExtension/protocol.js";
import { extensionDirectory } from "./support.js";

async function loadContentShared() {
  const source = await readFile(path.join(extensionDirectory, "siteScriptCommon.js"), "utf8");
  const context = {
    globalThis: null,
    chrome: { runtime: { id: "test-extension" } },
    URL,
    document: {
      createElement(tag) {
        return { tagName: tag.toUpperCase(), className: "", textContent: "", src: "", alt: "" };
      },
    },
  };
  context.globalThis = context;
  vm.runInNewContext(source, context);
  return context.universalLikeButtonCommon;
}

test("siteScriptCommon exposes exact protocol constants matching protocol.js and xMedia.js", async () => {
  const shared = await loadContentShared();
  assert.equal(shared.CAPTURE_BAR_REACTIONS_MESSAGE_TYPE, CAPTURE_BAR_REACTIONS_MESSAGE_TYPE);
  assert.equal(shared.CAPTURE_BAR_SAVE_MESSAGE_TYPE, CAPTURE_BAR_SAVE_MESSAGE_TYPE);
  assert.equal(shared.CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE, CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE);
  assert.equal(shared.CAPTURE_BAR_SETTING_KEY, CAPTURE_BAR_SETTING_KEY);
  assert.equal(shared.PAGE_COPY_MESSAGE_TYPE, PAGE_COPY_MESSAGE_TYPE);
  assert.equal(shared.EXTERNAL_REACTION_MESSAGE_TYPE, EXTERNAL_REACTION_MESSAGE_TYPE);
  assert.equal(shared.EXTERNAL_REACTIONS_SETTING_KEY, EXTERNAL_REACTIONS_SETTING_KEY);
  assert.equal(shared.RECORDED_CHECK_MESSAGE_TYPE, RECORDED_CHECK_MESSAGE_TYPE);
  assert.equal(shared.POSTS_SEEN_SETTING_KEY, POSTS_SEEN_SETTING_KEY);
  assert.equal(shared.POSTS_SEEN_MESSAGE_TYPE, POSTS_SEEN_MESSAGE_TYPE);
  assert.equal(shared.REACTION_COUNTED_MESSAGE_TYPE, REACTION_COUNTED_MESSAGE_TYPE);
  assert.equal(shared.MAXIMUM_SEEN_ADDRESSES, MAXIMUM_SEEN_ADDRESSES);
  assert.equal(shared.MAXIMUM_COPY_COUNT, MAXIMUM_COPY_COUNT);
  assert.equal(shared.MAXIMUM_TEXT_LENGTH, 200);
});

test("siteScriptCommon URL and text helpers handle valid and invalid inputs without throwing", async () => {
  const shared = await loadContentShared();
  assert.equal(shared.parseURL(null), null);
  assert.equal(shared.parseURL(""), null);
  assert.equal(shared.parseURL("http://[invalid"), null);
  assert.equal(shared.parseURL("/r/swift/comments/1abc/", "https://www.reddit.com")?.href, "https://www.reddit.com/r/swift/comments/1abc/");

  assert.equal(shared.isWebAddress("https://example.com/a"), true);
  assert.equal(shared.isWebAddress("http://example.com/a"), true);
  assert.equal(shared.isWebAddress("javascript:alert(1)"), false);
  assert.equal(shared.isWebAddress("file:///etc/passwd"), false);

  assert.equal(shared.withoutQuery("https://pbs.twimg.com/media/abc.jpg?name=large#frag"), "https://pbs.twimg.com/media/abc.jpg");
  assert.equal(shared.withoutQuery("not a url"), null);

  assert.equal(shared.collapsed("  hello \n\t world  "), "hello world");
  assert.equal(shared.shortened("hello", 10), "hello");
  assert.equal(shared.shortened("hello world", 6), "hello…");

  const img = shared.reactionFace({ picture: "data:image/png;base64,abc", symbol: "👍" });
  assert.equal(img.tagName, "IMG");
  assert.equal(img.className, "picture");
  const span = shared.reactionFace({ symbol: "👍" });
  assert.equal(span.tagName, "SPAN");
  assert.equal(span.textContent, "👍");
});

test("srcset filtering bounds its work and chooses the greatest valid web candidate", async () => {
  const context = vm.createContext({ URL, document: { baseURI: "https://example.org/post" } });
  for (const file of ["siteScriptCommon.js", "captureDetectors.js"]) {
    vm.runInContext(await readFile(path.join(extensionDirectory, file), "utf8"), context);
  }
  const detect = context.universalLikeButtonCaptureDetectors.bestImageAddress;
  const image = srcset => ({ src: "https://example.org/fallback.png", getAttribute: () => srcset });
  assert.equal(detect(null), null);
  assert.equal(detect(image("/small.png 1x, /large.png 2x, javascript:void(0) 4x")), "https://example.org/large.png");
  assert.equal(detect(image("a".repeat(17000))), "https://example.org/fallback.png");
  assert.equal(detect({ src: "data:image/svg+xml;base64,PHN2Zy8+" }), null);
  assert.equal(detect({ src: "data:image/png;base64,PHN2Zy8+" }), null);
});

test("synthetic clipboard and context menu events and foreign keyboard messages are ignored", async () => {
  const sent = [];
  const listeners = new Map();
  const addEventListener = (name, listener) => listeners.set(name, listener);
  const context = vm.createContext({
    URL,
    window: { addEventListener },
    document: { contentType: "text/html", addEventListener },
    chrome: { runtime: {
      id: "extension",
      sendMessage: message => sent.push(message),
      onMessage: { addListener: listener => listeners.set("message", listener) },
    } },
  });
  for (const file of ["siteScriptCommon.js", "captureDetectors.js", "captureBar.js", "pageCopy.js"]) {
    vm.runInContext(await readFile(path.join(extensionDirectory, file), "utf8"), context);
  }
  listeners.get("contextmenu")({ isTrusted: false });
  listeners.get("copy")({ isTrusted: false });
  listeners.get("cut")({ isTrusted: false });
  assert.equal(listeners.get("message")({ type: "capture-bar-open-keyboard" }, { id: "foreign" }, assert.fail), undefined);
  assert.equal(sent.length, 0);
  listeners.get("copy")({ isTrusted: true });
  assert.equal(sent[0].type, "page-copy");
});

test("a bar put into the page by another extension version retires the bar it finds", async () => {
  let version = "0.1.0";
  const contextMenuListeners = [];
  const context = vm.createContext({
    URL,
    window: { addEventListener: (name, listener) => name === "contextmenu" && contextMenuListeners.push(listener), removeEventListener() {} },
    document: { contentType: "text/html", addEventListener() {} },
    chrome: { runtime: { id: "extension", getManifest: () => ({ version }), sendMessage() {}, onMessage: { addListener() {} } } },
  });
  const scripts = await Promise.all(["siteScriptCommon.js", "captureDetectors.js", "captureBar.js"]
    .map(file => readFile(path.join(extensionDirectory, file), "utf8")));
  const inject = () => scripts.forEach(source => vm.runInContext(source, context));

  inject();
  const first = context.universalLikeButtonBar;
  inject();
  assert.equal(context.universalLikeButtonBar, first, "a bar of the same version is kept");
  assert.equal(contextMenuListeners.length, 1);

  version = "0.2.0";
  inject();
  assert.equal(first.isLive(), false);
  assert.equal(context.universalLikeButtonBar.version, "0.2.0");
  assert.equal(context.universalLikeButtonCommon.EXTENSION_VERSION, "0.2.0");
  assert.equal(contextMenuListeners.length, 2);
});
