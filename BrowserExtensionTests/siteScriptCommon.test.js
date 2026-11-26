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
