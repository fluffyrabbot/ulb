// Direct unit tests for the pure post-rooted site extractors exposed on
// `globalThis.universalLikeButtonSiteExtractors` across all 7 supported sites.
// Each test loads the classic content scripts into a standalone Playwright page
// without activating the reaction watcher and exercises `postSelector`,
// `extractPost(post)`, `controlIn(post)`, and `isGivenIn(post)` directly on static DOM.

import assert from "node:assert/strict";
import path from "node:path";
import test, { after, before } from "node:test";
import { chromium } from "playwright";

import { CAPTURE_BAR_SCRIPTS } from "../BrowserExtension/protocol.js";

import { chromiumExecutable, extensionDirectory, pngBytes } from "./support.js";

const skip = !chromiumExecutable() && "no Chromium build is installed for Playwright";

let browser;

before(async () => {
  if (skip) return;
  browser = await chromium.launch({
    executablePath: chromiumExecutable(),
    headless: true,
  });
});

after(async () => {
  await browser?.close();
});

async function openFixture({ url, html, scripts }) {
  const context = await browser.newContext();
  await context.route(/^https:\/\/(pbs\.twimg\.com|cdn\.bsky\.app|i\.redd\.it|i\.pinimg\.com|example\.com)\//, (route) =>
    route.fulfill({ status: 200, contentType: "image/png", body: pngBytes }),
  );
  await context.route(url, (route) =>
    route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: html }),
  );
  const page = await context.newPage();
  // Provide an inert `chrome` object without `runtime.id` so `watchExternalReactions` is a pure no-op.
  await page.addInitScript(() => {
    globalThis.chrome = {};
  });
  await page.goto(url);
  for (const script of scripts) {
    await page.addScriptTag({ path: path.join(extensionDirectory, script) });
  }
  const watcherInstalled = await page.evaluate(() => Boolean(globalThis.universalLikeButtonReactionWatcher));
  assert.equal(watcherInstalled, false, "extractor registration must not start the reaction watcher without runtime.id");
  return {
    page,
    close: () => context.close(),
  };
}

test("X extractor extracts address, title, text, media, and gesture states from post roots", { skip }, async () => {
  const fixture = await openFixture({
    url: "https://x.com/NASA/status/1001",
    html: `<!doctype html>
<title>NASA on X: "Fallback page title" / X</title>
<article id="media-post">
  <div data-testid="User-Name"><a href="/NASA">NASA</a><a href="/NASA">@NASA</a></div>
  <a href="/NASA/status/1001"><time datetime="2026-11-21">Nov 21</time></a>
  <div data-testid="tweetText"><span>First line</span><br><span>Second line </span><img alt="🚀" src="https://abs-0.twimg.com/emoji/v2/svg/1f680.svg"></div>
  <img src="https://pbs.twimg.com/profile_images/1/avatar.jpg" alt="avatar">
  <img src="https://pbs.twimg.com/media/photo1?format=jpg&name=large" alt="photo 1">
  <img src="https://pbs.twimg.com/media/poster1?format=jpg&name=small" alt="video poster still">
  <video src="https://video.twimg.com/ext_tw_video/1001/pu/vid/clip.mp4" poster="https://pbs.twimg.com/media/poster1?format=jpg&name=large"></video>
  <div role="link">
    <img src="https://pbs.twimg.com/media/quoted?format=jpg&name=large" alt="quoted media">
    <a href="/ESA/status/9999">Quoted post</a>
  </div>
  <button data-testid="unlike" aria-label="Liked">unlike</button>
  <button data-testid="bookmark" aria-label="Bookmark">bookmark</button>
</article>
<article id="aria-post">
  <a href="/ESA">ESA</a>
  <a href="/ESA/status/2002"><time datetime="2026-11-21">Nov 21</time></a>
  <div lang="en">Aria controls post</div>
  <button aria-pressed="false" aria-label="12 Likes. Like"><svg><use href="#icon-heart-outline"></use></svg></button>
  <button aria-pressed="true" aria-label="Bookmarked"><svg><use href="#icon-bookmark-filled"></use></svg></button>
</article>
<article id="empty-post">
  <div>No status link or controls</div>
</article>`,
    scripts: ["siteScriptCommon.js", "xDom.js", "reactionWatcher.js", "xReactions.js"],
  });

  try {
    const result = await fixture.page.evaluate(() => {
      const extractor = globalThis.universalLikeButtonSiteExtractors.x;
      const posts = [...document.querySelectorAll(extractor.postSelector)];
      const mediaPost = document.querySelector("#media-post");
      const ariaPost = document.querySelector("#aria-post");
      const emptyPost = document.querySelector("#empty-post");
      const extractedMedia = extractor.extractPost(mediaPost);
      const extractedAria = extractor.extractPost(ariaPost);
      const extractedFallback = extractor.extractPost(null);
      return {
        identifier: extractor.identifier,
        postCount: posts.length,
        mediaPost: {
          address: extractedMedia.address,
          title: extractedMedia.title,
          words: extractedMedia.words,
          media: extractedMedia.media,
          scopeMatches: extractedMedia.scope === mediaPost,
          liked: extractor.gestures["x-like"].isGivenIn(mediaPost),
          bookmarked: extractor.gestures["x-bookmark"].isGivenIn(mediaPost),
        },
        ariaPost: {
          address: extractedAria.address,
          title: extractedAria.title,
          words: extractedAria.words,
          liked: extractor.gestures["x-like"].isGivenIn(ariaPost),
          bookmarked: extractor.gestures["x-bookmark"].isGivenIn(ariaPost),
        },
        emptyPost: {
          extracted: extractor.extractPost(emptyPost),
          liked: extractor.gestures["x-like"].isGivenIn(emptyPost),
          bookmarked: extractor.gestures["x-bookmark"].isGivenIn(emptyPost),
        },
        fallback: {
          address: extractedFallback.address,
          title: extractedFallback.title,
          scope: extractedFallback.scope,
          media: extractedFallback.media,
          words: extractedFallback.words,
        },
      };
    });

    assert.equal(result.identifier, "x");
    assert.equal(result.postCount, 3);
    assert.deepEqual(result.mediaPost, {
      address: "https://x.com/NASA/status/1001",
      title: 'NASA on X: "First lineSecond line"',
      words: "First line\nSecond line 🚀",
      media: [
        { kind: "image", address: "https://pbs.twimg.com/media/photo1?format=jpg&name=large" },
        {
          kind: "video",
          source: "https://video.twimg.com/ext_tw_video/1001/pu/vid/clip.mp4",
          poster: "https://pbs.twimg.com/media/poster1?format=jpg&name=large",
          post: "1001",
        },
      ],
      scopeMatches: true,
      liked: true,
      bookmarked: false,
    });
    assert.deepEqual(result.ariaPost, {
      address: "https://x.com/ESA/status/2002",
      title: 'ESA on X: "Aria controls post"',
      words: "Aria controls post",
      liked: false,
      bookmarked: true,
    });
    assert.deepEqual(result.emptyPost, {
      extracted: null,
      liked: null,
      bookmarked: null,
    });
    assert.deepEqual(result.fallback, {
      address: "https://x.com/NASA/status/1001",
      title: 'NASA on X: "Fallback page title"',
      scope: null,
      media: [],
      words: "",
    });
  } finally {
    await fixture.close();
  }
});

test("Bluesky extractor handles multi-image posts, quoted exclusions, and localized labels", { skip }, async () => {
  const fixture = await openFixture({
    url: "https://bsky.app/profile/bsky.app/post/3focalpost",
    html: `<!doctype html>
<title>Bluesky</title>
<div id="multi-image" data-testid="feedItem-by-bsky.app">
  <a href="/profile/bsky.app">Bluesky @bsky.app</a>
  <a href="/profile/bsky.app/post/3pictured" aria-label="Oct 19, 2024">· Oct 19</a>
  <div data-testid="postText">Two pictures<br>in one post</div>
  <div data-testid="contentHider-post">
    <img src="https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:abc/one@jpeg" alt="one">
    <img src="https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:abc/two@jpeg" alt="two">
    <a href="https://example.com/article"><img src="https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:abc/card@jpeg" alt="card"></a>
    <div role="link" aria-label="Post by someone.bsky.social">
      <img src="https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:other/quoted@jpeg" alt="quoted">
    </div>
  </div>
  <button data-testid="likeBtn" aria-label="Unlike (42 likes)">like</button>
  <button data-testid="postBookmarkBtn" aria-label="Add to saved posts">save</button>
</div>
<div id="german" data-testid="feedItem-by-jemand.bsky.social">
  <a href="/profile/jemand.bsky.social/post/3german">· 18. Okt.</a>
  <div data-testid="postText">Hallo Welt</div>
  <button data-testid="likeBtn" aria-label="Gefällt mir nicht mehr (4 Gefällt mir)">like</button>
  <button data-testid="postBookmarkBtn" aria-label="Aus gespeicherten Posts entfernen">save</button>
</div>
<div id="unknown" data-testid="postThreadItem-by-bsky.app">
  <div data-testid="postText">Focal thread post</div>
  <button data-testid="likeBtn" aria-label="Qapla' (3)">like</button>
</div>`,
    scripts: ["siteScriptCommon.js", "reactionWatcher.js", "blueskyLabels.js", "blueskyReactions.js"],
  });

  try {
    const result = await fixture.page.evaluate(() => {
      const extractor = globalThis.universalLikeButtonSiteExtractors.bluesky;
      const multi = document.querySelector("#multi-image");
      const german = document.querySelector("#german");
      const unknown = document.querySelector("#unknown");
      const extractedMulti = extractor.extractPost(multi);
      const extractedGerman = extractor.extractPost(german);
      const extractedUnknown = extractor.extractPost(unknown);
      return {
        identifier: extractor.identifier,
        postCount: document.querySelectorAll(extractor.postSelector).length,
        multi: {
          address: extractedMulti.address,
          title: extractedMulti.title,
          words: extractedMulti.words,
          media: extractedMulti.media,
          liked: extractor.gestures["bluesky-like"].isGivenIn(multi),
          saved: extractor.gestures["bluesky-save"].isGivenIn(multi),
        },
        german: {
          address: extractedGerman.address,
          title: extractedGerman.title,
          liked: extractor.gestures["bluesky-like"].isGivenIn(german),
          saved: extractor.gestures["bluesky-save"].isGivenIn(german),
        },
        unknown: {
          address: extractedUnknown.address,
          title: extractedUnknown.title,
          liked: extractor.gestures["bluesky-like"].isGivenIn(unknown),
          saved: extractor.gestures["bluesky-save"].isGivenIn(unknown),
        },
      };
    });

    assert.equal(result.identifier, "bluesky");
    assert.equal(result.postCount, 3);
    assert.deepEqual(result.multi, {
      address: "https://bsky.app/profile/bsky.app/post/3pictured",
      title: 'Bluesky on Bluesky: "Two picturesin one post"',
      words: "Two pictures\nin one post",
      media: [
        { kind: "image", address: "https://cdn.bsky.app/img/feed_fullsize/plain/did:plc:abc/one@jpeg" },
        { kind: "image", address: "https://cdn.bsky.app/img/feed_fullsize/plain/did:plc:abc/two@jpeg" },
      ],
      liked: true,
      saved: false,
    });
    assert.deepEqual(result.german, {
      address: "https://bsky.app/profile/jemand.bsky.social/post/3german",
      title: '@jemand.bsky.social on Bluesky: "Hallo Welt"',
      liked: true,
      saved: true,
    });
    assert.deepEqual(result.unknown, {
      address: "https://bsky.app/profile/bsky.app/post/3focalpost",
      title: '@bsky.app on Bluesky: "Focal thread post"',
      liked: null,
      saved: null,
    });
  } finally {
    await fixture.close();
  }
});

test("Reddit extractor handles modern shreddit-post shadow trees and old.reddit.com upvote and save", { skip }, async () => {
  const modernFixture = await openFixture({
    url: "https://www.reddit.com/r/swift/",
    html: `<!doctype html>
<title>r/swift</title>
<shreddit-post id="image-post" permalink="/r/swift/comments/2pic/a_picture" post-title="A picture" subreddit-prefixed-name="r/swift"
  post-type="image" content-href="https://i.redd.it/current.jpeg">
  <template shadowrootmode="open">
    <shreddit-action-bar>
      <template shadowrootmode="open">
        <button upvote aria-pressed="true">up</button>
      </template>
    </shreddit-action-bar>
    <slot name="post-overflow-menu"></slot>
    <slot></slot>
  </template>
  <shreddit-post-overflow-menu slot="post-overflow-menu">
    <template shadowrootmode="open">
      <faceplate-menu role="menu">
        <li id="post-overflow-save" role="menuitem"><span>Remove from saved</span></li>
      </faceplate-menu>
    </template>
  </shreddit-post-overflow-menu>
  <shreddit-comment id="nested-comment" permalink="/r/swift/comments/2pic/comment/c1/">
    <template shadowrootmode="open"><button upvote aria-pressed="false">up</button></template>
  </shreddit-comment>
</shreddit-post>
<shreddit-post id="text-post" permalink="/r/swift/comments/3txt/some_words/" post-title="Some   words" subreddit-prefixed-name="r/swift"
  post-type="text">
  <template shadowrootmode="open">
    <button upvote aria-pressed="false">up</button>
    <slot name="post-overflow-menu"></slot>
    <slot name="text-body"></slot>
  </template>
  <shreddit-post-overflow-menu slot="post-overflow-menu" post-saved="false"></shreddit-post-overflow-menu>
  <div slot="text-body"><p>First paragraph</p><p>Second<br>line</p></div>
</shreddit-post>
<shreddit-post id="disabled-post" permalink="/r/swift/comments/8dis/disabled/" post-title="Disabled" subreddit-prefixed-name="r/swift">
  <shreddit-post-overflow-menu slot="post-overflow-menu">
    <li id="post-overflow-save" role="menuitem" aria-disabled="true"><span>Save</span></li>
  </shreddit-post-overflow-menu>
</shreddit-post>`,
    scripts: ["siteScriptCommon.js", "reactionWatcher.js", "redditReactions.js"],
  });

  try {
    const modern = await modernFixture.page.evaluate(() => {
      const extractor = globalThis.universalLikeButtonSiteExtractors.reddit;
      const imagePost = document.querySelector("#image-post");
      const textPost = document.querySelector("#text-post");
      const disabledPost = document.querySelector("#disabled-post");
      const comment = document.querySelector("#nested-comment");
      const extractedImage = extractor.extractPost(imagePost);
      const extractedText = extractor.extractPost(textPost);
      return {
        identifier: extractor.identifier,
        postCount: document.querySelectorAll(extractor.postSelector).length,
        imagePost: {
          address: extractedImage.address,
          title: extractedImage.title,
          media: extractedImage.media,
          words: extractedImage.words,
          upvoted: extractor.gestures["reddit-upvote"].isGivenIn(imagePost),
          saved: extractor.gestures["reddit-save"].isGivenIn(imagePost),
        },
        textPost: {
          address: extractedText.address,
          title: extractedText.title,
          media: extractedText.media,
          words: extractedText.words,
          upvoted: extractor.gestures["reddit-upvote"].isGivenIn(textPost),
          saved: extractor.gestures["reddit-save"].isGivenIn(textPost),
        },
        disabledPost: {
          upvoted: extractor.gestures["reddit-upvote"].isGivenIn(disabledPost),
          saved: extractor.gestures["reddit-save"].isGivenIn(disabledPost),
        },
        commentExtracted: extractor.extractPost(comment),
      };
    });

    assert.equal(modern.identifier, "reddit");
    assert.equal(modern.postCount, 3);
    assert.deepEqual(modern.imagePost, {
      address: "https://www.reddit.com/r/swift/comments/2pic/a_picture/",
      title: "A picture : r/swift",
      media: [{ kind: "image", address: "https://i.redd.it/current.jpeg" }],
      words: "",
      upvoted: true,
      saved: true,
    });
    assert.deepEqual(modern.textPost, {
      address: "https://www.reddit.com/r/swift/comments/3txt/some_words/",
      title: "Some words : r/swift",
      media: [],
      words: "First paragraph\n\nSecond\nline",
      upvoted: false,
      saved: false,
    });
    assert.deepEqual(modern.disabledPost, {
      upvoted: null,
      saved: null,
    });
    assert.equal(modern.commentExtracted, null);
  } finally {
    await modernFixture.close();
  }

  const oldFixture = await openFixture({
    url: "https://old.reddit.com/r/swift/",
    html: `<!doctype html>
<title>swift</title>
<div id="old-saved" class="thing link saved" data-permalink="/r/swift/comments/9zz/saved_before/" data-subreddit-prefixed="r/swift"
  data-url="https://i.redd.it/earlier.png">
  <div class="midcol likes"><div class="arrow upmod" role="button">▲</div></div>
  <div class="entry">
    <p class="title"><a class="title" href="https://i.redd.it/earlier.png">Saved before</a></p>
    <ul class="flat-list buttons"><li class="link-unsave-button save-button"><a href="#">unsave</a></li></ul>
  </div>
</div>
<div id="old-text" class="thing link" data-permalink="/r/swift/comments/3txt/some_words/" data-subreddit-prefixed="r/swift"
  data-url="/r/swift/comments/3txt/some_words/">
  <div class="midcol unvoted"><div class="arrow up" role="button">▲</div></div>
  <div class="entry">
    <p class="title"><a class="title" href="/r/swift/comments/3txt/some_words/">Some words</a></p>
    <div class="expando"><div class="usertext-body"><div class="md"><p>Old Reddit body</p></div></div></div>
    <ul class="flat-list buttons"><li class="link-save-button save-button"><a href="#">save</a></li></ul>
  </div>
</div>
<div id="old-comment" class="thing comment" data-permalink="/r/swift/comments/9zz/saved_before/c1/">
  <div class="midcol likes"><div class="arrow upmod" role="button">▲</div></div>
  <ul class="flat-list buttons"><li class="save-button"><a href="#">save</a></li></ul>
</div>`,
    scripts: ["siteScriptCommon.js", "reactionWatcher.js", "redditReactions.js"],
  });

  try {
    const oldResult = await oldFixture.page.evaluate(() => {
      const extractor = globalThis.universalLikeButtonSiteExtractors.reddit;
      const saved = document.querySelector("#old-saved");
      const text = document.querySelector("#old-text");
      const comment = document.querySelector("#old-comment");
      const extractedSaved = extractor.extractPost(saved);
      const extractedText = extractor.extractPost(text);
      return {
        postCount: document.querySelectorAll(extractor.postSelector).length,
        saved: {
          address: extractedSaved.address,
          title: extractedSaved.title,
          media: extractedSaved.media,
          upvoted: extractor.gestures["reddit-upvote"].isGivenIn(saved),
          saved: extractor.gestures["reddit-save"].isGivenIn(saved),
        },
        text: {
          address: extractedText.address,
          title: extractedText.title,
          words: extractedText.words,
          upvoted: extractor.gestures["reddit-upvote"].isGivenIn(text),
          saved: extractor.gestures["reddit-save"].isGivenIn(text),
        },
        comment: {
          extracted: extractor.extractPost(comment),
          upvoted: extractor.gestures["reddit-upvote"].isGivenIn(comment),
          saved: extractor.gestures["reddit-save"].isGivenIn(comment),
        },
      };
    });

    assert.equal(oldResult.postCount, 2);
    assert.deepEqual(oldResult.saved, {
      address: "https://www.reddit.com/r/swift/comments/9zz/saved_before/",
      title: "Saved before : r/swift",
      media: [{ kind: "image", address: "https://i.redd.it/earlier.png" }],
      upvoted: true,
      saved: true,
    });
    assert.deepEqual(oldResult.text, {
      address: "https://www.reddit.com/r/swift/comments/3txt/some_words/",
      title: "Some words : r/swift",
      words: "Old Reddit body",
      upvoted: false,
      saved: false,
    });
    assert.deepEqual(oldResult.comment, {
      extracted: null,
      upvoted: null,
      saved: null,
    });
  } finally {
    await oldFixture.close();
  }
});

test("GitHub extractor handles repository pages and starring-container lists", { skip }, async () => {
  const repoFixture = await openFixture({
    url: "https://github.com/swiftlang/swift",
    html: `<!doctype html>
<title>swiftlang/swift: The Swift Programming Language</title>
<meta name="octolytics-dimension-repository_nwo" content="swiftlang/swift">
<button id="star" data-testid="star-button" type="button"><svg class="octicon octicon-star"></svg><span>Star</span></button>
<button id="unstar" data-testid="unstar-button" type="button"><svg class="octicon octicon-star-fill"></svg><span>Starred</span></button>
<a id="signed-out" data-testid="star-button" href="#sign-in">Star</a>`,
    scripts: ["siteScriptCommon.js", "reactionWatcher.js", "githubReactions.js"],
  });

  try {
    const repoResult = await repoFixture.page.evaluate(() => {
      const extractor = globalThis.universalLikeButtonSiteExtractors.github;
      const star = document.querySelector("#star");
      const unstar = document.querySelector("#unstar");
      const signedOut = document.querySelector("#signed-out");
      return {
        identifier: extractor.identifier,
        postCount: document.querySelectorAll(extractor.postSelector).length,
        extracted: extractor.extractPost(star),
        starGiven: extractor.gestures["github-star"].isGivenIn(star),
        unstarGiven: extractor.gestures["github-star"].isGivenIn(unstar),
        signedOutControl: extractor.gestures["github-star"].controlIn(signedOut),
      };
    });

    assert.equal(repoResult.identifier, "github");
    assert.equal(repoResult.postCount, 2);
    assert.deepEqual(repoResult.extracted, {
      address: "https://github.com/swiftlang/swift",
      title: "swiftlang/swift: The Swift Programming Language",
    });
    assert.equal(repoResult.starGiven, false);
    assert.equal(repoResult.unstarGiven, true);
    assert.equal(repoResult.signedOutControl, null);
  } finally {
    await repoFixture.close();
  }

  const listFixture = await openFixture({
    url: "https://github.com/trending",
    html: `<!doctype html>
<title>Trending repositories on GitHub today</title>
<article id="unstarred-repo">
  <div class="starring-container">
    <form action="/apple/swift-nio/unstar" method="post"><button type="submit">Starred</button></form>
    <form action="/apple/swift-nio/star" method="post"><button type="submit">Star</button></form>
  </div>
</article>
<article id="starred-repo">
  <div class="starring-container on">
    <form action="/apple/swift-argument-parser/unstar" method="post"><button type="submit">Starred</button></form>
    <form action="/apple/swift-argument-parser/star" method="post"><button type="submit">Star</button></form>
  </div>
</article>`,
    scripts: ["siteScriptCommon.js", "reactionWatcher.js", "githubReactions.js"],
  });

  try {
    const listResult = await listFixture.page.evaluate(() => {
      const extractor = globalThis.universalLikeButtonSiteExtractors.github;
      const unstarred = document.querySelector("#unstarred-repo");
      const starred = document.querySelector("#starred-repo");
      return {
        postCount: document.querySelectorAll(extractor.postSelector).length,
        unstarred: {
          extracted: extractor.extractPost(unstarred),
          given: extractor.gestures["github-star"].isGivenIn(unstarred),
        },
        starred: {
          extracted: extractor.extractPost(starred),
          given: extractor.gestures["github-star"].isGivenIn(starred),
        },
      };
    });

    assert.equal(listResult.postCount, 2);
    assert.deepEqual(listResult.unstarred, {
      extracted: { address: "https://github.com/apple/swift-nio", title: "apple/swift-nio" },
      given: false,
    });
    assert.deepEqual(listResult.starred, {
      extracted: { address: "https://github.com/apple/swift-argument-parser", title: "apple/swift-argument-parser" },
      given: true,
    });
  } finally {
    await listFixture.close();
  }
});

test("YouTube extractor handles watch/shorts video likes and excludes comments and non-video pages", { skip }, async () => {
  const watchFixture = await openFixture({
    url: "https://www.youtube.com/watch?v=jNQXAC9IVRw&t=4s",
    html: `<!doctype html>
<title>(2) Me at the zoo - YouTube</title>
<div id="movie_player">
  <like-button-view-model><button id="over" aria-pressed="true">like</button></like-button-view-model>
</div>
<ytd-watch-metadata>
  <like-button-view-model><button id="under" aria-pressed="false">like</button></like-button-view-model>
</ytd-watch-metadata>
<ytd-comments><ytd-comment-view-model id="comment">
  <like-button-view-model><button id="comment-like" aria-pressed="true">like</button></like-button-view-model>
</ytd-comment-view-model></ytd-comments>`,
    scripts: ["siteScriptCommon.js", "reactionWatcher.js", "youtubeReactions.js"],
  });

  try {
    const watchResult = await watchFixture.page.evaluate(() => {
      const extractor = globalThis.universalLikeButtonSiteExtractors.youtube;
      const player = document.querySelector("#movie_player");
      const meta = document.querySelector("ytd-watch-metadata");
      const comment = document.querySelector("#comment");
      return {
        identifier: extractor.identifier,
        postCount: document.querySelectorAll(extractor.postSelector).length,
        metaExtracted: extractor.extractPost(meta),
        metaGiven: extractor.gestures["youtube-like"].isGivenIn(meta),
        playerGiven: extractor.gestures["youtube-like"].isGivenIn(player),
        commentExtracted: extractor.extractPost(comment),
        commentGiven: extractor.gestures["youtube-like"].isGivenIn(comment),
      };
    });

    assert.equal(watchResult.identifier, "youtube");
    assert.equal(watchResult.postCount, 2);
    assert.deepEqual(watchResult.metaExtracted, {
      address: "https://www.youtube.com/watch?v=jNQXAC9IVRw",
      title: "Me at the zoo",
    });
    assert.equal(watchResult.metaGiven, false);
    assert.equal(watchResult.playerGiven, true);
    assert.equal(watchResult.commentExtracted, null);
    assert.equal(watchResult.commentGiven, null);
  } finally {
    await watchFixture.close();
  }

  const channelFixture = await openFixture({
    url: "https://www.youtube.com/@jawed",
    html: `<!doctype html><title>jawed - YouTube</title><ytd-watch-metadata></ytd-watch-metadata>`,
    scripts: ["siteScriptCommon.js", "reactionWatcher.js", "youtubeReactions.js"],
  });

  try {
    const extracted = await channelFixture.page.evaluate(() =>
      globalThis.universalLikeButtonSiteExtractors.youtube.extractPost(document.querySelector("ytd-watch-metadata")),
    );
    assert.equal(extracted, null);
  } finally {
    await channelFixture.close();
  }
});

test("Pinterest extractor handles closeup pins, listed grid pins, srcset resolution, and save states", { skip }, async () => {
  const fixture = await openFixture({
    url: "https://www.pinterest.com/pin/99360735500167749/",
    html: `<!doctype html>
<title>(12) Fallback Pin Title</title>
<div data-grid-item="true"><div id="closeup" data-test-id="closeup-body">
  <div data-test-id="closeup-image-main">
    <img src="https://i.pinimg.com/736x/a7/66/56/pic.jpg"
      srcset="https://i.pinimg.com/736x/a7/66/56/pic.jpg 736w, https://i.pinimg.com/1200x/a7/66/56/pic.jpg 1200w">
  </div>
  <div data-test-id="quick-save-button"><button type="button"><div>Saved</div></button></div>
  <div data-test-id="pinTitle"><h1>Goodbye Live   Tweeting</h1></div>
</div></div>
<div id="listed" data-grid-item="true"><div data-test-id="pin"><div data-test-id="pinWrapper">
  <a href="/pin/485825878526052520/" aria-label="What a cute animal pin page">
    <img alt="animal" src="https://i.pinimg.com/236x/df/09/e9/listed.jpg"
      srcset="https://i.pinimg.com/236x/df/09/e9/listed.jpg 1x, https://i.pinimg.com/originals/df/09/e9/listed.jpg 4x">
  </a>
  <div data-test-id="quick-save-button"><button type="button"><div>Save</div></button></div>
</div></div></div>
<div id="unlinked" data-grid-item="true"><div data-test-id="pin"><div data-test-id="pinWrapper">
  <img alt="" src="https://i.pinimg.com/236x/cc/dd/unlinked.jpg">
  <div data-test-id="quick-save-button"><button type="button"><div>Save</div></button></div>
</div></div></div>
<div id="german" data-grid-item="true"><div data-test-id="pin"><div data-test-id="pinWrapper">
  <a href="/pin/ein-pin--8/" aria-label="Ein Pin"><img alt="" src="https://example.com/elsewhere.jpg"></a>
  <div data-test-id="PinBetterSaveButton"><button type="button"><div>Merken</div></button></div>
</div></div></div>`,
    scripts: ["siteScriptCommon.js", "reactionWatcher.js", "pinterestReactions.js"],
  });

  try {
    const result = await fixture.page.evaluate(() => {
      const extractor = globalThis.universalLikeButtonSiteExtractors.pinterest;
      const closeup = document.querySelector("#closeup");
      const listed = document.querySelector("#listed");
      const unlinked = document.querySelector("#unlinked");
      const german = document.querySelector("#german");
      const extractedCloseup = extractor.extractPost(closeup);
      const extractedListed = extractor.extractPost(listed);
      const extractedGerman = extractor.extractPost(german);
      return {
        identifier: extractor.identifier,
        closeup: {
          address: extractedCloseup.address,
          title: extractedCloseup.title,
          media: extractedCloseup.media,
          saved: extractor.gestures["pinterest-save"].isGivenIn(closeup),
        },
        listed: {
          address: extractedListed.address,
          title: extractedListed.title,
          media: extractedListed.media,
          saved: extractor.gestures["pinterest-save"].isGivenIn(listed),
        },
        unlinkedExtracted: extractor.extractPost(unlinked),
        german: {
          address: extractedGerman.address,
          title: extractedGerman.title,
          media: extractedGerman.media,
          saved: extractor.gestures["pinterest-save"].isGivenIn(german),
        },
      };
    });

    assert.equal(result.identifier, "pinterest");
    assert.deepEqual(result.closeup, {
      address: "https://www.pinterest.com/pin/99360735500167749/",
      title: "Goodbye Live Tweeting",
      media: [{ kind: "image", address: "https://i.pinimg.com/1200x/a7/66/56/pic.jpg" }],
      saved: true,
    });
    assert.deepEqual(result.listed, {
      address: "https://www.pinterest.com/pin/485825878526052520/",
      title: "What a cute animal",
      media: [{ kind: "image", address: "https://i.pinimg.com/originals/df/09/e9/listed.jpg" }],
      saved: false,
    });
    assert.equal(result.unlinkedExtracted, null);
    assert.deepEqual(result.german, {
      address: "https://www.pinterest.com/pin/8/",
      title: "Ein Pin",
      media: [],
      saved: null,
    });
  } finally {
    await fixture.close();
  }
});

test("Discord Tier-1 extractor resolves message permalinks, attachments, transcripts, links, and skips editable composer", { skip }, async () => {
  const guildId = "123456789012345678";
  const channelId = "234567890123456789";
  const messageId = "345678901234567890";
  const expectedPermalink = `https://discord.com/channels/${guildId}/${channelId}/${messageId}`;
  const fullImageURL = `https://cdn.discordapp.com/attachments/${channelId}/999999999999999999/diagram.png?ex=7fffffff&is=60000000&hm=abc`;
  const proxyImageURL = `https://media.discordapp.net/attachments/${channelId}/999999999999999999/diagram.png?ex=7fffffff&is=60000000&hm=abc&width=640`;
  const videoURL = `https://cdn.discordapp.com/attachments/${channelId}/888888888888888888/demo.mp4?ex=7fffffff&is=60000000&hm=def`;

  const fixture = await openFixture({
    url: `https://discord.com/channels/${guildId}/${channelId}`,
    html: `<!doctype html>
      <title>#design | Studio | Discord</title>
      <ol>
        <li id="chat-messages-${channelId}-${messageId}" data-list-item-id="chat-messages___chat-messages-${channelId}-${messageId}">
          <img src="https://cdn.discordapp.com/avatars/111111111111111111/avatar.png" alt="avatar" width="40" height="40">
          <div id="message-reply-context-${messageId}">Bob: Check the diagram</div>
          <h3><span id="message-username-${messageId}"><span data-text="Alice" role="button" tabindex="0">Alice</span><span role="img" aria-label="App"><span>APP</span></span></span></h3>
          <div id="message-content-${messageId}">
            <span>Here is the spec</span>
            <pre><code>let x = 42</code></pre>
            <img src="https://cdn.discordapp.com/emojis/777777777777777777.png" alt=":shipit:" width="20" height="20">
            <a id="ext-link" href="https://example.org/spec">Design Spec</a>
          </div>
          <div id="message-accessories-${messageId}">
            <a id="img-link" href="${fullImageURL}">
              <img id="att-img" src="${proxyImageURL}" width="320" height="180">
            </a>
            <video id="att-video" src="${videoURL}" width="320" height="180"></video>
          </div>
        </li>
      </ol>
      <div id="composer" role="textbox" contenteditable="true">Draft message</div>
    `,
    scripts: ["siteScriptCommon.js", "reactionWatcher.js", "discordReactions.js", ...CAPTURE_BAR_SCRIPTS.slice(1, -1)],
  });
  try {
    const result = await fixture.page.evaluate(() => {
      const extractor = globalThis.universalLikeButtonSiteExtractors.discord;
      const detectors = globalThis.universalLikeButtonCaptureDetectors;
      const atElement = (selector) => {
        const el = document.querySelector(selector);
        const box = el.getBoundingClientRect();
        let captured = [];
        const onContextMenu = (ev) => {
          captured = detectors.resolveCandidates(ev);
        };
        el.addEventListener("contextmenu", onContextMenu, { once: true });
        const event = new MouseEvent("contextmenu", {
          bubbles: true,
          composed: true,
          clientX: box.left + box.width / 2,
          clientY: box.top + box.height / 2,
        });
        el.dispatchEvent(event);
        return captured;
      };
      const message = document.querySelector("li");
      return {
        identifier: extractor.identifier,
        supportsSeenCounting: extractor.supportsSeenCounting,
        extracted: extractor.extractPost(message),
        onImage: atElement("#att-img"),
        onVideo: atElement("#att-video"),
        onLink: atElement("#ext-link"),
        onComposer: atElement("#composer"),
      };
    });

    assert.equal(result.identifier, "discord");
    assert.equal(result.supportsSeenCounting, false);
    assert.equal(result.extracted.address, expectedPermalink);
    // Discord's APP/BOT badge sits inside the username node (live discord.com, 2026-11-29) and is not part of the name.
    assert.match(result.extracted.title, /^Alice on Discord: /);
    assert.ok(result.extracted.words.includes("> Bob: Check the diagram"));
    assert.ok(result.extracted.words.includes("Here is the spec"));
    assert.ok(result.extracted.words.includes("let x = 42"));
    // Avatars and custom emojis are excluded from attachments; original cdn.discordapp.com URL is preferred over proxy.
    assert.deepEqual(result.extracted.media, [
      { kind: "video", address: videoURL },
      { kind: "image", address: fullImageURL },
    ]);

    const imgCandidate = result.onImage.find((c) => c.kind === "image" && c.site === "discord");
    assert.equal(imgCandidate?.address, fullImageURL);
    assert.equal(imgCandidate?.pageURL, expectedPermalink);
    const postCandidate = result.onImage.find((c) => c.kind === "post" && c.site === "discord");
    assert.equal(postCandidate?.address, expectedPermalink);
    assert.equal(postCandidate?.pageURL, expectedPermalink);

    const videoCandidate = result.onVideo.find((c) => c.kind === "video" && c.site === "discord");
    assert.equal(videoCandidate?.address, videoURL);
    assert.equal(videoCandidate?.pageURL, expectedPermalink);

    const linkCandidate = result.onLink.find((c) => c.kind === "link" && c.site === "discord");
    assert.equal(linkCandidate?.address, "https://example.org/spec");
    assert.equal(linkCandidate?.pageURL, expectedPermalink);

    assert.deepEqual(result.onComposer, []);
  } finally {
    await fixture.close();
  }
});
