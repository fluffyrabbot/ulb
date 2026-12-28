import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";

import {
  CAPTURE_BAR_REACTIONS_MESSAGE_TYPE,
  CAPTURE_BAR_SAVE_MESSAGE_TYPE,
  MAXIMUM_VIDEO_SIZE,
  NOT_X_MEDIA_REPLY,
  VIDEO_NOT_FOUND_REPLY,
  isPostIdentifier,
  isXMediaAddress,
  isXPageAddress,
  originalImageAddress,
  resolveMediaAddress,
  syndicationAddress,
  videoAddressFromPost,
} from "../BrowserExtension/xMedia.js";
import { BUNDLED_CAPTURE_BAR_SCRIPTS, saveRequestForCandidate } from "../BrowserExtension/protocol.js";
import { extensionDirectory, readManifest } from "./support.js";

const thumbnail = "https://pbs.twimg.com/ext_tw_video_thumb/1585341912877146112/pu/img/DwJ7wlGIe9iryk6N.jpg";
const files = (name) => [
  { content_type: "application/x-mpegURL", url: `https://video.twimg.com/${name}/pl/list.m3u8` },
  { content_type: "video/mp4", bitrate: 256000, url: `https://video.twimg.com/${name}/vid/480x270/a.mp4` },
  { content_type: "video/mp4", bitrate: 2176000, url: `https://video.twimg.com/${name}/vid/1280x720/b.mp4` },
  { content_type: "video/mp4", bitrate: 832000, url: `https://video.twimg.com/${name}/vid/640x360/c.mp4` },
];
const video = (still, name) => ({ type: "video", media_url_https: still, video_info: { variants: files(name) } });

test("only https addresses on X's two media hosts are X media", () => {
  assert.ok(isXMediaAddress("https://pbs.twimg.com/media/A?format=jpg&name=small"));
  assert.ok(isXMediaAddress("https://video.twimg.com/tweet_video/A.mp4"));
  assert.ok(!isXMediaAddress("http://pbs.twimg.com/media/A"));
  assert.ok(!isXMediaAddress("https://pbs.twimg.com.example.com/media/A"));
  assert.ok(!isXMediaAddress("https://example.com/media/A"));
  assert.ok(!isXMediaAddress("blob:https://x.com/1234"));
  assert.ok(!isXMediaAddress(undefined));
});

test("only https pages on X's own hosts are pages of X", () => {
  for (const address of ["https://x.com/home", "https://twitter.com/a/status/1", "https://mobile.x.com/", "https://mobile.twitter.com/a"]) {
    assert.ok(isXPageAddress(address), address);
  }
  assert.ok(!isXPageAddress("http://x.com/home"));
  assert.ok(!isXPageAddress("https://x.com.example.com/"));
  assert.ok(!isXPageAddress("https://example.com/x.com"));
  assert.ok(!isXPageAddress(undefined));
});

test("an image's address names the size it was posted at, as JPEG in place of WebP", () => {
  assert.equal(
    originalImageAddress("https://pbs.twimg.com/media/HXb7d?format=webp&name=small"),
    "https://pbs.twimg.com/media/HXb7d?format=jpg&name=orig",
  );
  assert.equal(
    originalImageAddress("https://pbs.twimg.com/media/HXb7d?format=png&name=900x900"),
    "https://pbs.twimg.com/media/HXb7d?format=png&name=orig",
  );
  assert.equal(originalImageAddress("https://pbs.twimg.com/media/HXb7d.jpg:large"), "https://pbs.twimg.com/media/HXb7d.jpg:orig");
  assert.equal(originalImageAddress("https://pbs.twimg.com/media/HXb7d.jpg"), "https://pbs.twimg.com/media/HXb7d.jpg?name=orig");
  // A still image that is no posted photo is left as it is.
  assert.equal(originalImageAddress(thumbnail), thumbnail);
});

test("the embedding service's address carries the post and the token derived from it", () => {
  const url = new URL(syndicationAddress("1585341984679469056"));
  assert.equal(`${url.origin}${url.pathname}`, "https://cdn.syndication.twimg.com/tweet-result");
  assert.equal(url.searchParams.get("id"), "1585341984679469056");
  const token = url.searchParams.get("token");
  assert.match(token, /^[0-9a-z]+$/);
  assert.equal(token, ((1585341984679469056 / 1e15) * Math.PI).toString(36).replace(/(0+|\.)/g, ""));
});

test("a post identifier is a decimal number and nothing else", () => {
  assert.ok(isPostIdentifier("1585341984679469056"));
  assert.ok(!isPostIdentifier("158534198467946905a"));
  assert.ok(!isPostIdentifier("1/../2"));
  assert.ok(!isPostIdentifier(1585341984679469056));
  assert.ok(!isPostIdentifier(""));
});

test("a video's best file is its MP4 with the highest bitrate", () => {
  const post = { mediaDetails: [video(thumbnail, "one")] };
  assert.equal(videoAddressFromPost(post, `${thumbnail}?name=small`), "https://video.twimg.com/one/vid/1280x720/b.mp4");
});

test("a long video's best file is the one of highest bitrate the application accepts", () => {
  // Anthropic's co-founders talking for nearly fifteen minutes: the 1080p file, at 450 MB,
  // is over the application's limit and would leave the record without the video.
  const variants = [
    { content_type: "application/x-mpegURL", url: "https://video.twimg.com/long/pl/list.m3u8" },
    { content_type: "video/mp4", bitrate: 256000, url: "https://video.twimg.com/long/vid/360x270/a.mp4" },
    { content_type: "video/mp4", bitrate: 10368000, url: "https://video.twimg.com/long/vid/1440x1080/d.mp4" },
    { content_type: "video/mp4", bitrate: 832000, url: "https://video.twimg.com/long/vid/480x360/b.mp4" },
    { content_type: "video/mp4", bitrate: 2176000, url: "https://video.twimg.com/long/vid/960x720/c.mp4" },
  ];
  const post = (duration_millis) => ({
    mediaDetails: [{ type: "video", media_url_https: thumbnail, video_info: { duration_millis, variants } }],
  });
  assert.equal(videoAddressFromPost(post(880_546), thumbnail), "https://video.twimg.com/long/vid/960x720/c.mp4");
  // A short one keeps its best.
  assert.equal(videoAddressFromPost(post(60_000), thumbnail), "https://video.twimg.com/long/vid/1440x1080/d.mp4");
  // At exactly the limit a file is accepted.
  const exactly = (MAXIMUM_VIDEO_SIZE * 8000) / 10368000;
  assert.equal(videoAddressFromPost(post(exactly), thumbnail), "https://video.twimg.com/long/vid/1440x1080/d.mp4");
  // One too long for any file gives its smallest, which is the likeliest to be accepted.
  assert.equal(videoAddressFromPost(post(10 * 3_600_000), thumbnail), "https://video.twimg.com/long/vid/360x270/a.mp4");
  // Without a length nothing can be estimated, so the best is the highest bitrate.
  assert.equal(videoAddressFromPost(post(undefined), thumbnail), "https://video.twimg.com/long/vid/1440x1080/d.mp4");
  assert.equal(videoAddressFromPost(post(0), thumbnail), "https://video.twimg.com/long/vid/1440x1080/d.mp4");
});

test("of several videos, the one whose still image is under the pointer is chosen, the quoted post's included", () => {
  const quotedStill = "https://pbs.twimg.com/amplify_video_thumb/22/img/q.jpg";
  const post = {
    mediaDetails: [video(thumbnail, "own"), video("https://pbs.twimg.com/ext_tw_video_thumb/33/pu/img/x.jpg", "second")],
    quoted_tweet: { mediaDetails: [video(quotedStill, "quoted")] },
  };
  assert.equal(videoAddressFromPost(post, quotedStill), "https://video.twimg.com/quoted/vid/1280x720/b.mp4");
  assert.equal(videoAddressFromPost(post, thumbnail), "https://video.twimg.com/own/vid/1280x720/b.mp4");
  // With no still image to go by, several videos give none rather than a guess.
  assert.equal(videoAddressFromPost(post, ""), null);
  assert.equal(videoAddressFromPost(post, "https://pbs.twimg.com/ext_tw_video_thumb/44/pu/img/z.jpg"), null);
});

test("a post with one video gives it even when its still image does not match", () => {
  const post = { mediaDetails: [{ type: "photo" }, video(thumbnail, "only")] };
  assert.equal(videoAddressFromPost(post, ""), "https://video.twimg.com/only/vid/1280x720/b.mp4");
});

test("a post with no video, no record, or no MP4 off X's hosts gives no address", () => {
  assert.equal(videoAddressFromPost(null, thumbnail), null);
  assert.equal(videoAddressFromPost({ mediaDetails: [{ type: "photo" }] }, thumbnail), null);
  const elsewhere = {
    mediaDetails: [{ type: "video", media_url_https: thumbnail, video_info: { variants: [{ content_type: "video/mp4", url: "https://example.com/a.mp4" }] } }],
  };
  assert.equal(videoAddressFromPost(elsewhere, thumbnail), null);
});

test("an image resolves to its posted size without asking the embedding service", async () => {
  const fetchPost = () => assert.fail("the service was asked");
  assert.deepEqual(
    await resolveMediaAddress({ kind: "image", address: "https://pbs.twimg.com/media/A?format=webp&name=small" }, fetchPost),
    { address: "https://pbs.twimg.com/media/A?format=jpg&name=orig" },
  );
  assert.deepEqual(await resolveMediaAddress({ kind: "image", address: "https://example.com/a.png" }, fetchPost), {
    failure: NOT_X_MEDIA_REPLY,
  });
});

test("an animated GIF's own file is used as it is", async () => {
  const source = "https://video.twimg.com/tweet_video/GIF.mp4";
  const fetchPost = () => assert.fail("the service was asked");
  assert.deepEqual(await resolveMediaAddress({ kind: "video", source, poster: "", post: "1" }, fetchPost), { address: source });
});

test("a streamed video resolves through its post's record", async () => {
  const asked = [];
  const fetchPost = async (identifier) => {
    asked.push(identifier);
    return { mediaDetails: [video(thumbnail, "streamed")] };
  };
  const media = { kind: "video", source: "blob:https://x.com/5", poster: thumbnail, post: "1585341984679469056" };
  assert.deepEqual(await resolveMediaAddress(media, fetchPost), { address: "https://video.twimg.com/streamed/vid/1280x720/b.mp4" });
  assert.deepEqual(asked, ["1585341984679469056"]);
});

test("a streamed video with no post, or a post the service will not give, resolves to a failure", async () => {
  const fetchPost = async () => null;
  const media = { kind: "video", source: "blob:https://x.com/5", poster: thumbnail };
  assert.deepEqual(await resolveMediaAddress({ ...media, post: null }, fetchPost), { failure: VIDEO_NOT_FOUND_REPLY });
  assert.deepEqual(await resolveMediaAddress({ ...media, post: "../1" }, fetchPost), { failure: VIDEO_NOT_FOUND_REPLY });
  assert.deepEqual(await resolveMediaAddress({ ...media, post: "15" }, fetchPost), { failure: VIDEO_NOT_FOUND_REPLY });
  assert.deepEqual(await resolveMediaAddress({ kind: "page" }, fetchPost), { failure: NOT_X_MEDIA_REPLY });
});

test("the request for media saved from the bar names the content and the page it was on", () => {
  const tab = { url: "https://x.com/NASA/status/1", title: "NASA on X" };
  assert.deepEqual(
    saveRequestForCandidate(tab, "heart", { kind: "video" }, { address: "https://video.twimg.com/a.mp4" }),
    {
      version: 2,
      action: "save",
      reaction: "heart",
      kind: "video",
      url: "https://video.twimg.com/a.mp4",
      pageURL: "https://x.com/NASA/status/1",
      pageTitle: "NASA on X",
    },
  );
});

test("the bar's script uses the message types the service worker answers", async () => {
  const shared = await readFile(path.join(extensionDirectory, "siteScriptCommon.js"), "utf8");
  const script = await readFile(path.join(extensionDirectory, "captureBar.js"), "utf8");
  assert.ok(shared.includes(`"${CAPTURE_BAR_REACTIONS_MESSAGE_TYPE}"`));
  assert.ok(shared.includes(`"${CAPTURE_BAR_SAVE_MESSAGE_TYPE}"`));
  assert.ok(script.includes("CAPTURE_BAR_REACTIONS_MESSAGE_TYPE"));
  assert.ok(script.includes("CAPTURE_BAR_SAVE_MESSAGE_TYPE"));
});

test("the manifest bundles the pointer capture bar on all seven supported sites and reads X's embedding service", async () => {
  const manifest = await readManifest();
  assert.equal(manifest.host_permissions[0], "https://cdn.syndication.twimg.com/*");
  const withBar = manifest.content_scripts.filter((script) => script.js.includes("captureBar.js"));
  assert.equal(withBar.length, 7);
  assert.deepEqual(withBar[0].js, BUNDLED_CAPTURE_BAR_SCRIPTS);
  assert.equal(withBar[0].run_at, "document_idle");
  for (const pattern of withBar[0].matches) {
    assert.match(pattern, /^https:\/\/(mobile\.)?(x|twitter)\.com\/\*$/);
  }
  const passiveX = manifest.content_scripts.find((script) => script.js.includes("xReactions.js"));
  assert.equal(passiveX.run_at, "document_start");
  assert.deepEqual(passiveX.js, ["siteScriptCommon.js", "xDom.js", "reactionWatcher.js", "xReactions.js", "rescueMode.js"]);
});

test("malformed syndication arrays and non-media addresses yield no media", () => {
  assert.equal(videoAddressFromPost({ mediaDetails: {} }), null);
  assert.equal(videoAddressFromPost({ mediaDetails: [{ type: "video", video_info: { variants: {} } }] }), null);
  assert.equal(originalImageAddress("data:image/svg+xml;base64,PHN2Zy8+"), null);
  assert.equal(originalImageAddress("https://user@pbs.twimg.com/media/a"), null);
});
