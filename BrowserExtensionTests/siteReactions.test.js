// The record of reactions given on YouTube, Reddit, GitHub, Bluesky and Pinterest, in
// a real browser. No site is ever reached: the browser is answered for each with pages
// laid out as that site lays out its controls, as far as that is known (each site's
// script says what was seen and what was not), with a script that changes a control
// over as the site does. The application is replaced with a stand-in that records what
// it is asked; the last test has the built application record in a real store.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import test, { after, before } from "node:test";

import { BUNDLED_CAPTURE_BAR_SCRIPTS, EXTERNAL_REACTIONS } from "../BrowserExtension/protocol.js";
import { EVERY_EXTERNAL_REACTION, openWatchedPage, requestsTo, settle, siteChecksTo, standIn } from "./reactionStandIn.js";
import {
  chromiumExecutable,
  extensionDirectory,
  hostIsBuilt,
  launchExtension,
  notBuiltReason,
  pngBytes,
  readManifest,
  waitFor,
  waitForStoredItems,
} from "./support.js";

const skip = !chromiumExecutable() && "no Chromium build is installed for Playwright";
const skipWithoutHost = skip || (!hostIsBuilt && notBuiltReason);

const STYLE = `<style>
  body { margin: 0; font: 15px system-ui; }
  article, .thing, shreddit-post, shreddit-post-overflow-menu, [data-testid^="feedItem"], [data-testid^="postThreadItem"], [data-grid-item] {
    display: block; width: 400px; margin: 12px; padding: 8px; border: 1px solid #ccc;
  }
  button, .arrow, .save-button a, li[role="menuitem"] { display: inline-block; min-width: 44px; min-height: 32px; }
</style>`;

// MARK: YouTube

const VIDEO = "jNQXAC9IVRw";

/**
 * A page of YouTube's, as seen on 20 November 2026: a like control over the player and
 * one under the video, each a button inside `like-button-view-model`, kept alike; a
 * dislike control beside each; and a comment with a like control of its own.
 */
const youtubePage = (title) => `<!doctype html>
<title>${title}</title>
${STYLE}
<div id="movie_player"><yt-player-quick-action-buttons>
  <like-button-view-model><toggle-button-view-model><button-view-model>
    <button id="over" class="video-like" aria-pressed="false" aria-label="like this video along with 2,527 other people"><span>2.5K</span></button>
  </button-view-model></toggle-button-view-model></like-button-view-model>
</yt-player-quick-action-buttons></div>
<ytd-watch-metadata>
  <h1>Me at the zoo</h1>
  <segmented-like-dislike-button-view-model>
    <like-button-view-model><toggle-button-view-model><button-view-model>
      <button id="under" class="video-like" aria-pressed="false" aria-label="like this video along with 2,527 other people"><span>2.5K</span></button>
    </button-view-model></toggle-button-view-model></like-button-view-model>
    <dislike-button-view-model><toggle-button-view-model><button-view-model>
      <button id="dislike" aria-pressed="false" aria-label="Dislike this video">dislike</button>
    </button-view-model></toggle-button-view-model></dislike-button-view-model>
  </segmented-like-dislike-button-view-model>
</ytd-watch-metadata>
<ytd-comments><ytd-comment-view-model>
  <like-button-view-model><button id="comment" aria-pressed="false" aria-label="Like this comment">like</button></like-button-view-model>
</ytd-comment-view-model></ytd-comments>
<script>
  document.addEventListener("click", (event) => {
    const control = event.target.closest("button[aria-pressed]");
    if (!control) return;
    const given = control.getAttribute("aria-pressed") !== "true";
    // The video's like controls say the same thing.
    for (const each of control.matches(".video-like") ? document.querySelectorAll(".video-like") : [control]) {
      each.setAttribute("aria-pressed", String(given));
    }
  });
</script>`;

// MARK: Reddit

/**
 * A list of posts in Reddit's current layout, as others' code reads it: each post an
 * element with its address and title as attributes and its vote and save controls in
 * light DOM or nested open shadow trees; and comments, whose votes and saves are not
 * reactions on a post.
 */
const REDDIT_SHADOW_MENU_STYLE = `<style>button, li[role="menuitem"] { display: inline-block; min-width: 44px; min-height: 24px; cursor: pointer; }</style>`;

const REDDIT_PAGE = `<!doctype html>
<title>r/swift</title>
${STYLE}
<shreddit-post id="post" permalink="/r/swift/comments/1abc2d/a_title_of_words/" post-title="A title   of words" subreddit-prefixed-name="r/swift">
  <template shadowrootmode="open">
    <span><button upvote aria-pressed="false">up</button><button downvote aria-pressed="false">down</button></span>
    <slot name="post-overflow-menu"></slot>
    <slot></slot>
  </template>
  <shreddit-post-overflow-menu slot="post-overflow-menu">
    <template shadowrootmode="open">
      ${REDDIT_SHADOW_MENU_STYLE}
      <button type="button" aria-label="Open user actions" aria-haspopup="menu">...</button>
      <faceplate-menu role="menu">
        <li role="menuitem"><span>Hide</span></li>
        <li id="post-overflow-save" role="menuitem"><div><span>Save</span></div></li>
      </faceplate-menu>
    </template>
  </shreddit-post-overflow-menu>
  <a href="/r/swift/comments/1abc2d/a_title_of_words/">A title of words</a>
</shreddit-post>
<shreddit-post id="pictured" permalink="/r/swift/comments/2pic/a_picture/" post-title="A picture" subreddit-prefixed-name="r/swift"
  post-type="image" content-href="https://i.redd.it/current.jpeg">
  <template shadowrootmode="open"><span><button upvote aria-pressed="false">up</button></span><slot name="post-overflow-menu"></slot><slot></slot></template>
  <shreddit-post-overflow-menu slot="post-overflow-menu">
    <template shadowrootmode="open">
      ${REDDIT_SHADOW_MENU_STYLE}
      <faceplate-menu role="menu"><li id="post-overflow-save" role="menuitem"><span>Save</span></li></faceplate-menu>
    </template>
  </shreddit-post-overflow-menu>
  <img alt="" width="40" height="40" src="https://i.redd.it/current.jpeg">
</shreddit-post>
<shreddit-post id="worded" permalink="/r/swift/comments/3txt/some_words/" post-title="Some words" subreddit-prefixed-name="r/swift"
  post-type="text">
  <template shadowrootmode="open"><span><button upvote aria-pressed="false">up</button></span><slot name="post-overflow-menu"></slot><slot name="text-body"></slot><slot></slot></template>
  <shreddit-post-overflow-menu slot="post-overflow-menu">
    <template shadowrootmode="open">
      ${REDDIT_SHADOW_MENU_STYLE}
      <faceplate-menu role="menu"><li id="post-overflow-save" role="menuitem"><span>Save</span></li></faceplate-menu>
    </template>
  </shreddit-post-overflow-menu>
  <div slot="text-body"><p>A first paragraph</p><p>A second, with a line<br>break</p></div>
</shreddit-post>
<shreddit-comment id="comment" permalink="/r/swift/comments/1abc2d/comment/k9zzz1/">
  <template shadowrootmode="open">
    <button upvote aria-pressed="false">up</button>
    <slot></slot>
  </template>
  <shreddit-comment-action-row>
    <template shadowrootmode="open">
      <shreddit-overflow-menu>
        <template shadowrootmode="open">
          ${REDDIT_SHADOW_MENU_STYLE}
          <li id="comment-overflow-save" role="menuitem"><span>Save</span></li>
        </template>
      </shreddit-overflow-menu>
    </template>
  </shreddit-comment-action-row>
</shreddit-comment>
<shreddit-post id="nested" permalink="/r/swift/comments/4nest/nested_shadow/" post-title="Nested shadow" subreddit-prefixed-name="r/swift">
  <template shadowrootmode="open">
    <shreddit-action-bar>
      <template shadowrootmode="open">
        <button upvote aria-pressed="false">up</button>
        <button save aria-pressed="false">Save</button>
      </template>
    </shreddit-action-bar>
    <slot></slot>
  </template>
  <shreddit-comment id="nested-comment" permalink="/r/swift/comments/4nest/comment/c1/">
    <template shadowrootmode="open">
      <button upvote aria-pressed="false">up</button>
      <slot></slot>
    </template>
    <shreddit-overflow-menu>
      <template shadowrootmode="open">
        ${REDDIT_SHADOW_MENU_STYLE}
        <li id="post-overflow-save" role="menuitem"><span>Save</span></li>
      </template>
    </shreddit-overflow-menu>
  </shreddit-comment>
  <a href="/r/swift/comments/4nest/nested_shadow/">Nested shadow</a>
</shreddit-post>
<shreddit-post id="saved-shreddit" permalink="/r/swift/comments/5sav/saved_shreddit/" post-title="Saved earlier" subreddit-prefixed-name="r/swift">
  <shreddit-post-overflow-menu slot="post-overflow-menu" is-saved="true">
    <li id="post-overflow-save" role="menuitem"><span>Remove from saved</span></li>
  </shreddit-post-overflow-menu>
</shreddit-post>
<shreddit-post id="unmount-menu" permalink="/r/swift/comments/6unm/unmounted_menu/" post-title="Unmounted menu" subreddit-prefixed-name="r/swift">
  <shreddit-post-overflow-menu slot="post-overflow-menu" post-saved="false" data-unmounts>
    <template shadowrootmode="open">
      ${REDDIT_SHADOW_MENU_STYLE}
      <button type="button" aria-label="Open user actions" aria-haspopup="menu">...</button>
      <li id="post-overflow-save" role="menuitem"><span>Save</span></li>
    </template>
  </shreddit-post-overflow-menu>
</shreddit-post>
<shreddit-post id="refused-save" permalink="/r/swift/comments/7ref/refused_save/" post-title="Refused save" subreddit-prefixed-name="r/swift">
  <shreddit-post-overflow-menu slot="post-overflow-menu">
    <template shadowrootmode="open">
      ${REDDIT_SHADOW_MENU_STYLE}
      <li id="post-overflow-save" role="menuitem" data-refuses><span>Save</span></li>
    </template>
  </shreddit-post-overflow-menu>
</shreddit-post>
<shreddit-post id="disabled-save" permalink="/r/swift/comments/8dis/disabled_save/" post-title="Disabled save" subreddit-prefixed-name="r/swift">
  <shreddit-post-overflow-menu slot="post-overflow-menu">
    <li id="post-overflow-save" role="menuitem" aria-disabled="true"><span>Save</span></li>
  </shreddit-post-overflow-menu>
</shreddit-post>
<shreddit-post id="stateless-save" permalink="/r/swift/comments/9stl/stateless_save/" post-title="Stateless save" subreddit-prefixed-name="r/swift">
  <shreddit-post-overflow-menu slot="post-overflow-menu">
    <li id="post-overflow-save" role="menuitem" data-stateless><span aria-hidden="true">•••</span></li>
  </shreddit-post-overflow-menu>
</shreddit-post>
<shreddit-post id="login-link-save" permalink="/r/swift/comments/10log/login_link/" post-title="Login link" subreddit-prefixed-name="r/swift">
  <shreddit-post-overflow-menu slot="post-overflow-menu">
    <li id="post-overflow-save" role="menuitem"><a href="/login">Save</a></li>
  </shreddit-post-overflow-menu>
</shreddit-post>
<script>
  document.addEventListener("click", (event) => {
    const path = event.composedPath();
    const findInPath = (selector) => path.find((node) => node instanceof Element && node.matches(selector));
    const loginLink = findInPath("a[href='/login']");
    if (loginLink) {
      event.preventDefault();
      return;
    }
    const vote = findInPath("button[upvote], button[downvote]");
    if (vote) {
      vote.setAttribute("aria-pressed", String(vote.getAttribute("aria-pressed") !== "true"));
      return;
    }
    const saveButton = findInPath("button[save]");
    if (saveButton && !saveButton.hasAttribute("data-refuses") && saveButton.getAttribute("aria-disabled") !== "true") {
      saveButton.setAttribute("aria-pressed", String(saveButton.getAttribute("aria-pressed") !== "true"));
      return;
    }
    const trigger = findInPath("button[aria-label='Open user actions']");
    if (trigger) {
      const menu = path.find((node) => node instanceof Element && node.localName === "shreddit-post-overflow-menu");
      if (menu?.hasAttribute("data-unmounts") && !menu.shadowRoot.querySelector("#post-overflow-save")) {
        const item = document.createElement("li");
        item.id = "post-overflow-save";
        item.setAttribute("role", "menuitem");
        item.innerHTML = "<span>" + (menu.getAttribute("post-saved") === "true" ? "Remove from saved" : "Save") + "</span>";
        menu.shadowRoot.appendChild(item);
      }
      return;
    }
    const menuItem = findInPath("#post-overflow-save, #comment-overflow-save");
    if (
      !menuItem ||
      menuItem.hasAttribute("data-refuses") ||
      menuItem.hasAttribute("data-stateless") ||
      menuItem.getAttribute("aria-disabled") === "true"
    ) {
      return;
    }
    const menu = path.find((node) => node instanceof Element && node.localName === "shreddit-post-overflow-menu");
    const label = menuItem.querySelector("span") ?? menuItem;
    const saved = label.textContent.trim() === "Save";
    if (menu?.hasAttribute("is-saved")) menu.setAttribute("is-saved", String(saved));
    if (menu?.hasAttribute("data-unmounts")) {
      menu.setAttribute("post-saved", String(saved));
      menuItem.remove();
      return;
    }
    label.textContent = saved ? "Remove from saved" : "Save";
  });
</script>`;

/** The same in the layout of old.reddit.com: a post is a thing, marked with how it is voted on and whether it is saved. */
const OLD_REDDIT_PAGE = `<!doctype html>
<title>swift</title>
${STYLE}
<div id="post" class="thing link" data-fullname="t3_1abc2d" data-permalink="/r/swift/comments/1abc2d/a_title_of_words/" data-subreddit-prefixed="r/swift">
  <div class="midcol unvoted"><div class="arrow up" role="button" aria-label="upvote">▲</div><div class="arrow down" role="button">▼</div></div>
  <div class="entry">
    <p class="title"><a class="title" href="https://example.com/elsewhere">A title of words</a></p>
    <ul class="flat-list buttons"><li class="link-save-button save-button"><a href="#">save</a></li></ul>
  </div>
</div>
<div id="saved" class="thing link saved" data-fullname="t3_9zz" data-permalink="/r/swift/comments/9zz/saved_before/" data-subreddit-prefixed="r/swift">
  <div class="midcol likes"><div class="arrow upmod" role="button">▲</div></div>
  <div class="entry">
    <p class="title"><a class="title" href="/r/swift/comments/9zz/saved_before/">Saved before</a></p>
    <ul class="flat-list buttons"><li class="link-unsave-button save-button"><a href="#">unsave</a></li></ul>
  </div>
</div>
<div id="pictured" class="thing link" data-fullname="t3_2pic" data-permalink="/r/swift/comments/2pic/a_picture/" data-subreddit-prefixed="r/swift"
  data-url="https://i.redd.it/earlier.png" data-domain="i.redd.it">
  <div class="midcol unvoted"><div class="arrow up" role="button">▲</div></div>
  <div class="entry"><p class="title"><a class="title" href="https://i.redd.it/earlier.png">A picture</a></p></div>
</div>
<div id="worded" class="thing link" data-fullname="t3_3txt" data-permalink="/r/swift/comments/3txt/some_words/" data-subreddit-prefixed="r/swift"
  data-url="/r/swift/comments/3txt/some_words/" data-domain="self.swift">
  <div class="midcol unvoted"><div class="arrow up" role="button">▲</div></div>
  <div class="entry">
    <p class="title"><a class="title" href="/r/swift/comments/3txt/some_words/">Some words</a></p>
    <div class="expando"><form><div class="usertext-body"><div class="md"><p>Words of an earlier post</p></div></div></form></div>
  </div>
</div>
<div id="comment" class="thing comment" data-fullname="t1_k9zzz1" data-permalink="/r/swift/comments/1abc2d/a_title_of_words/k9zzz1/">
  <div class="midcol unvoted"><div class="arrow up" role="button">▲</div></div>
  <ul class="flat-list buttons"><li class="save-button"><a href="#">save</a></li></ul>
</div>
<script>
  document.addEventListener("click", (event) => {
    const thing = event.target.closest(".thing");
    if (event.target.matches(".arrow.up, .arrow.upmod")) {
      const given = event.target.classList.toggle("upmod");
      event.target.classList.toggle("up", !given);
      const vote = thing.querySelector(".midcol");
      vote.classList.toggle("likes", given);
      vote.classList.toggle("unvoted", !given);
    }
    if (event.target.matches(".save-button a")) {
      event.preventDefault();
      const saved = thing.classList.toggle("saved");
      event.target.textContent = saved ? "unsave" : "save";
    }
  });
</script>`;

// MARK: GitHub

/**
 * A repository's page as GitHub draws it, seen signed in and not on 20 November 2026.
 * Signed in, the control is a button that says "Star owner/name" with the outlined
 * star, or "Unstar owner/name" with the filled one, and the page says what the
 * repository is for in its title alone. Not signed in, the control is a link to sign in.
 */
const githubRepositoryPage = (signedIn) => `<!doctype html>
<title>${signedIn ? "swiftlang/swift: The Swift Programming Language" : "GitHub - swiftlang/swift: The Swift Programming Language · GitHub"}</title>
<meta name="octolytics-dimension-repository_nwo" content="swiftlang/swift">
${signedIn ? "" : `<meta property="og:title" content="GitHub - swiftlang/swift: The Swift Programming Language">`}
${STYLE}
${
  signedIn
    ? `<button id="star" data-testid="star-button" type="button" aria-label="Star swiftlang/swift"><svg class="octicon octicon-star" width="16" height="16"></svg><span>Star</span></button>`
    : `<a id="star" data-testid="star-button" type="button" href="#sign-in"><svg class="octicon octicon-star" width="16" height="16"></svg><span>Star</span></a>`
}
<script>
  document.addEventListener("click", (event) => {
    const control = event.target.closest("button[data-testid='star-button']");
    if (!control) return;
    const starred = control.querySelector("svg").classList.toggle("octicon-star-fill");
    control.querySelector("svg").classList.toggle("octicon-star", !starred);
    control.setAttribute("aria-label", (starred ? "Unstar" : "Star") + " swiftlang/swift");
    control.querySelector("span").textContent = starred ? "Starred" : "Star";
  });
</script>`;

/** A list of repositories in the earlier layout: two forms to a repository, in a container marked while it is starred. */
const GITHUB_LIST_PAGE = `<!doctype html>
<title>Trending repositories on GitHub today</title>
<meta property="og:title" content="Trending repositories on GitHub today">
${STYLE}
<article id="listed">
  <h2><a href="/apple/swift-nio">apple / swift-nio</a></h2>
  <div class="js-toggler-container js-social-container starring-container">
    <form class="starred js-social-form" action="/apple/swift-nio/unstar" method="post"><button type="submit" aria-label="Unstar this repository">Starred</button></form>
    <form class="unstarred js-social-form" action="/apple/swift-nio/star" method="post"><button type="submit" aria-label="Star this repository">Star</button></form>
  </div>
</article>
<style>.starring-container .starred, .starring-container.on .unstarred { display: none; } .starring-container.on .starred { display: block; }</style>
<script>
  document.addEventListener("submit", (event) => {
    event.preventDefault();
    event.target.closest(".starring-container").classList.toggle("on");
  });
</script>`;

// MARK: Bluesky

const BLUESKY_SCRIPT = `<script>
  const says = {
    likeBtn: ["Like (63,827 likes)", "Unlike (63,828 likes)"],
    postBookmarkBtn: ["Add to saved posts", "Remove from saved posts"],
    // As Bluesky's German catalog has it, where the label of a like given begins as the other's does.
    german: ["Gefällt mir (3 Gefällt mir)", "Gefällt mir nicht mehr (4 Gefällt mir)"],
    // A language Bluesky does not ship.
    unknown: ["Qapla' (3)", "Qapla' ghobe' (4)"],
  };
  document.addEventListener("click", (event) => {
    const control = event.target.closest("button[data-testid]");
    const labels = says[control?.dataset.says ?? control?.dataset.testid];
    if (!labels || control.dataset.refuses !== undefined) return;
    control.setAttribute("aria-label", labels[control.getAttribute("aria-label") === labels[0] ? 1 : 0]);
  });
</script>`;

/** A post's controls as seen on 20 November 2026: every button carries \`aria-pressed\`, which says nothing of its state. */
const blueskyControls = ({ refuses = false, language = null } = {}) => `
  <button data-testid="replyBtn" aria-pressed="false" aria-label="Reply (8,776 replies)">reply</button>
  <button data-testid="likeBtn" aria-pressed="false" ${language ? `data-says="${language}" aria-label="${{ german: "Gefällt mir (3 Gefällt mir)", unknown: "Qapla' (3)" }[language]}"` : `aria-label="Like (63,827 likes)"`}${refuses ? " data-refuses" : ""}><div><div data-testid="likeCount">63K</div></div></button>
  <button data-testid="postBookmarkBtn" aria-pressed="false" aria-label="Add to saved posts">save</button>`;

/** A list of posts: one by Bluesky that quotes another of its own, one a person not signed in is refused, one in German and one in a language Bluesky does not ship. */
const BLUESKY_LIST_PAGE = `<!doctype html>
<title>Bluesky (@bsky.app) — Bluesky</title>
${STYLE}
<div id="listed" data-testid="feedItem-by-bsky.app" role="link">
  <a href="/profile/bsky.app"><img alt="" width="20" height="20"></a>
  <a href="/profile/bsky.app">Bluesky</a> <a href="/profile/bsky.app"> @bsky.app</a>
  <a href="/profile/bsky.app/post/3l6oveex3ii2l" aria-label="October 17, 2024 at 12:06 AM">· Oct 17, 2024</a>
  <div data-testid="postText">Bluesky is an   open social network</div>
  <a href="/profile/bsky.app/post/3quoted"><div data-testid="contentHider-post">Bluesky @bsky.app · Oct 1, 2024 An earlier post of ours, quoted here</div></a>
  ${blueskyControls()}
</div>
<div id="pictured" data-testid="feedItem-by-bsky.app">
  <a href="/profile/bsky.app/post/3pictured" aria-label="October 19, 2024 at 1:00 AM">· Oct 19, 2024</a>
  <div data-testid="postText">Two pictures
in a post</div>
  <div data-testid="contentHider-post">
    <img alt="One" width="40" height="40" src="https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:z72i7hdynmk6r22z27h6tvur/one@jpeg">
    <img alt="Two" width="40" height="40" src="https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:z72i7hdynmk6r22z27h6tvur/two@jpeg">
    <a href="https://example.com/article"><img alt="" width="40" height="40" src="https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:z72i7hdynmk6r22z27h6tvur/card@jpeg"></a>
    <div role="link" aria-label="Post by someone.bsky.social">
      <img alt="Quoted" width="40" height="40" src="https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:someone/quoted@jpeg">
    </div>
    <div role="link" aria-label="Beitrag von jemand.bsky.social">
      <img alt="Zitiert" width="40" height="40" src="https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:jemand/quoted-de@jpeg">
    </div>
  </div>
  ${blueskyControls()}
</div>
<div id="refusing" data-testid="feedItem-by-someone.bsky.social">
  <a href="/profile/someone.bsky.social/post/3refused" aria-label="October 18, 2024 at 1:00 AM">· Oct 18, 2024</a>
  ${blueskyControls({ refuses: true })}
</div>
<div id="german" data-testid="feedItem-by-jemand.bsky.social">
  <a href="/profile/jemand.bsky.social/post/3german" aria-label="18. Oktober 2024 um 01:00">· 18. Okt. 2024</a>
  ${blueskyControls({ language: "german" })}
</div>
<div id="unknown" data-testid="feedItem-by-qeylis.bsky.social">
  <a href="/profile/qeylis.bsky.social/post/3unknown" aria-label="2024">· 2024</a>
  ${blueskyControls({ language: "unknown" })}
</div>
${BLUESKY_SCRIPT}`;

/**
 * The page of one post: the post the page is of quotes another of its author's ahead of
 * the lists about itself and has no time of posting to link from; a reply under it
 * links to itself; and a post with no lists about it yet is known by the page alone.
 */
const blueskyPostPage = (withLists) => `<!doctype html>
<title>Post by @bsky.app — Bluesky</title>
${STYLE}
<div id="focal" data-testid="postThreadItem-by-bsky.app">
  <a href="/profile/bsky.app">Bluesky@bsky.app</a>
  <div data-testid="postText">Bluesky is an open social network</div>
  <a href="/profile/bsky.app/post/3quoted"><div data-testid="contentHider-post">Bluesky @bsky.app · Oct 1, 2024 An earlier post of ours, quoted here</div></a>
  ${
    withLists
      ? `<a href="/profile/bsky.app/post/3l6oveex3ii2l/reposted-by" aria-label="Reposts of this post">9.5K reposts</a>
  <a href="/profile/bsky.app/post/3l6oveex3ii2l/liked-by" aria-label="Likes on this post">63K likes</a>`
      : ""
  }
  ${blueskyControls()}
</div>
<div id="reply" data-testid="postThreadItem-by-other.bsky.social">
  <a href="/profile/other.bsky.social">Other</a>
  <a href="/profile/other.bsky.social/post/3reply" aria-label="October 17, 2024 at 12:07 AM">· Oct 17, 2024</a>
  <div data-testid="postText">A reply</div>
  ${blueskyControls()}
</div>
${BLUESKY_SCRIPT}`;

// MARK: Pinterest

const PIN = "99360735500167749";
const PICTURE = "a7/66/56/a76656e966b1958f568d63c3f1c05aec.jpg";

/**
 * A pin's own page, as seen signed in on 20 November 2026. The pin the page is of is
 * laid out in an item of the same grid the pins under it are in, and links to no page
 * of its own; its Save control is beside it, named as the one on every pin in the list
 * is, and says "Saved" once the pin is saved, as one pin saved that day did. Of the pins
 * under it one has no link, one has its control under a name others' code knows, and
 * one has it in German.
 */
const PINTEREST_PAGE = `<!doctype html>
<title>(12) Goodbye Live Tweeting, Hello Live Pinning | Share button ideas</title>
${STYLE}
<div data-test-id="closeup-container"><div data-grid-item="true"><div data-test-id="closeup-body">
  <div data-test-id="closeup-image-main"><img width="100" height="100" alt="" elementtiming="closeup-image-main-MainPinImage"
    src="https://i.pinimg.com/736x/${PICTURE}"
    srcset="https://i.pinimg.com/736x/${PICTURE} 736w, https://i.pinimg.com/1200x/${PICTURE} 1200w"></div>
  <div data-test-id="closeupActionBar">
    <button id="react" data-test-id="react-button" aria-label="React" type="button">react</button>
    <div data-test-id="quick-save-button"><button id="save" type="button" aria-label="Save"><div>Save</div></button></div>
  </div>
  <div data-test-id="closeup-title"><div data-test-id="pinTitle"><h1>Goodbye Live   Tweeting, Hello Live Pinning</h1></div></div>
</div></div></div>
<div id="listed" data-grid-item="true"><div data-test-id="pin"><div data-test-id="pinWrapper">
  <a href="/pin/485825878526052520/" aria-label="What a cute animal pin page"><img width="60" height="60" alt="an animal"
    src="https://i.pinimg.com/236x/df/09/e9/listed.jpg"
    srcset="https://i.pinimg.com/236x/df/09/e9/listed.jpg 1x, https://i.pinimg.com/474x/df/09/e9/listed.jpg 2x, https://i.pinimg.com/originals/df/09/e9/listed.jpg 4x"></a>
  <div data-test-id="contentLayer"><div data-test-id="quick-save-button"><button type="button" aria-label="Save"><div>Save</div></button></div></div>
</div></div></div>
<div id="unlinked" data-grid-item="true"><div data-test-id="pin"><div data-test-id="pinWrapper">
  <img width="60" height="60" alt="" src="https://i.pinimg.com/236x/cc/dd/unlinked.jpg">
  <div data-test-id="quick-save-button"><button type="button" aria-label="Save"><div>Save</div></button></div>
</div></div></div>
<div id="elsewhere" data-grid-item="true"><div data-test-id="pinWrapper">
  <a href="/pin/a-picture-from-elsewhere--7/" aria-label="A picture served from elsewhere"><img width="60" height="60" alt="" src="https://example.com/elsewhere.jpg"></a>
  <div data-test-id="PinBetterSaveButton"><button type="button"><div>Save</div></button></div>
</div></div>
<div id="role-button" data-grid-item="true"><div data-test-id="pin"><div data-test-id="pinWrapper">
  <a href="/pin/9/" aria-label="Role button pin page"><img width="60" height="60" alt="role pin"
    src="https://i.pinimg.com/236x/aa/bb/role.jpg"
    srcset="https://i.pinimg.com/236x/aa/bb/role.jpg 236w, https://i.pinimg.com/736x/aa/bb/role.jpg 736w, https://i.pinimg.com/474x/aa/bb/role.jpg 4x"></a>
  <div data-test-id="quick-save-button"><div role="button" tabindex="0"><div>Save</div></div></div>
</div></div></div>
<div id="german" data-grid-item="true"><div data-test-id="pin"><div data-test-id="pinWrapper">
  <a href="/pin/8/" aria-label="Ein Pin"><img width="60" height="60" alt="" src="https://i.pinimg.com/236x/aa/bb/german.jpg"></a>
  <div data-test-id="quick-save-button"><button type="button" data-given="Gemerkt"><div>Merken</div></button></div>
</div></div></div>
<script>
  // Pinterest puts another button in the control's place once the pin is saved.
  document.addEventListener("click", (event) => {
    const control = event.target.closest("[data-test-id='quick-save-button'] button, [data-test-id='quick-save-button'] [role='button'], [data-test-id='PinBetterSaveButton'] button");
    if (!control) return;
    const [notGiven, given] = control.dataset.given ? ["Merken", control.dataset.given] : ["Save", "Saved"];
    const changed = control.cloneNode(true);
    const text = changed.querySelector("div");
    text.textContent = text.textContent === notGiven ? given : notGiven;
    control.replaceWith(changed);
  });
</script>`;

// MARK: Discord

const DISCORD_CHANNEL = "222222222222222222";
const DISCORD_GUILD = "111111111111111111";
const DISCORD_MSG_PICKER = "333333333333333333";
const DISCORD_MSG_INLINE = "333333333333333334";
const DISCORD_MSG_QUICK = "333333333333333335";
const DISCORD_ATTACHMENT_URL = `https://cdn.discordapp.com/attachments/${DISCORD_CHANNEL}/444444444444444444/diagram.png?ex=6666&is=5555&hm=abcd`;

// Markup copied from live discord.com on 2026-11-29: message rows are `li#chat-messages-*` around a
// `div[role=article]`, reaction pills and toolbar buttons are `div[role=button]`, pills carry the glyph
// in `img.emoji[alt][data-name]`, and the portaled picker's Unicode items carry it only in
// `button[data-surrogates]` (their `data-name` is the shortcode, the picture a sprite).
const discordPill = (emoji, count, pressed, extra = "") =>
  `<div class="reactionInner" role="button" tabindex="0" aria-pressed="${pressed}" data-count="${count}" aria-label="${emoji}, ${count} reactions"${extra}><div><img class="emoji" data-type="emoji" data-name="${emoji}" alt="${emoji}" src="https://discord.com/assets/e.svg"></div><div class="count">${count}</div></div>`;
const discordQuick = (id, name, emoji) =>
  `<div id="${id}" class="hoverBarButton" role="button" tabindex="0" aria-label="Click to react with ${name}"><div class="buttonContent"><img class="emoji" data-type="emoji" data-name="${emoji}" alt="${emoji}" src="https://discord.com/assets/e.svg"></div></div>`;
const discordMessage = (messageId, author, text, inner) =>
  `<li id="chat-messages-${DISCORD_CHANNEL}-${messageId}"><div role="article" data-list-item-id="chat-messages___chat-messages-${DISCORD_CHANNEL}-${messageId}">
    <h3><span id="message-username-${messageId}"><span data-text="${author}" role="button" tabindex="0">${author}</span><span role="img" aria-label="App"><span>APP</span></span></span></h3>
    <div id="message-content-${messageId}">${text}</div>
    ${inner}
  </div></li>`;

const DISCORD_PAGE = `<!doctype html>
<title>#design | Discord</title>
${STYLE}
<div id="backdrop" style="padding: 8px; border: 1px dashed #aaa;">Backdrop</div>
<ol id="messages">
  ${discordMessage(DISCORD_MSG_PICKER, "Alice", "Ship the spec", `
    <div id="message-accessories-${DISCORD_MSG_PICKER}">
      <a href="${DISCORD_ATTACHMENT_URL}"><img alt="diagram" src="${DISCORD_ATTACHMENT_URL}"></a>
    </div>
    <div class="reactions"></div>
    <div class="toolbar"><div id="open-picker-1" class="hoverBarButton" role="button" tabindex="0" aria-label="Add Reaction">+</div></div>`)}
  ${discordMessage(DISCORD_MSG_INLINE, "Bob", "Inline reaction toggle", `
    <div class="reactions">
      ${discordPill("🔖", 2, true, ' id="inline-bookmark"')}
      ${discordPill("🔖", 1, true, ' id="inline-unmount" data-unmount-row="true"')}
    </div>`)}
  ${discordMessage(DISCORD_MSG_QUICK, "Carol", "Quick react message", `
    <div class="reactions"></div>
    <div class="toolbar">
      ${discordQuick("quick-bookmark", "bookmark", "🔖")}
      ${discordQuick("quick-star", "star", "⭐")}
    </div>`)}
</ol>
<script>
  const pillMarkup = ${discordPill.toString()};
  let pickerTargetMessage = null;
  function closePicker() {
    document.getElementById("emoji-picker-tab-panel")?.remove();
    pickerTargetMessage = null;
  }
  function addOrActivatePill(messageEl, emoji) {
    const reactions = messageEl.querySelector(".reactions");
    let pill = [...reactions.querySelectorAll("[aria-pressed]")].find((b) => b.querySelector("img")?.alt === emoji);
    if (!pill) {
      reactions.insertAdjacentHTML("beforeend", pillMarkup(emoji, 1, true));
    } else {
      pill.setAttribute("aria-pressed", "true");
    }
  }
  const pickerItem = (name, surrogates, column) =>
    '<li role="gridcell" id="emoji-picker-grid-' + column + '-0"><button id="picker-' + name + '" tabindex="-1" class="emojiItem" data-type="emoji" data-name="' + name + '" data-surrogates="' + surrogates + '"><div class="emojiSpriteImage"><span class="hiddenVisually">:' + name + ':</span></div></button></li>';
  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape") closePicker();
  });
  document.addEventListener("click", (event) => {
    const target = event.target;
    if (!(target instanceof Element)) return;
    const pickerEmoji = target.closest("#emoji-picker-tab-panel button[data-type='emoji']");
    if (pickerEmoji) {
      const emoji = pickerEmoji.dataset.surrogates;
      const bound = pickerTargetMessage;
      closePicker();
      if (bound && emoji) addOrActivatePill(bound, emoji);
      return;
    }
    if (target.closest("#emoji-picker-tab-panel [role='tab']")) return;
    if (target.closest("#backdrop")) {
      closePicker();
      return;
    }
    const opener = target.closest("[aria-label='Add Reaction']");
    if (opener) {
      closePicker();
      pickerTargetMessage = opener.closest("li");
      const dialog = document.createElement("div");
      dialog.id = "emoji-picker-tab-panel";
      dialog.setAttribute("role", "dialog");
      dialog.innerHTML =
        '<div class="emojiPicker"><div id="picker-tab-objects" role="tab" aria-label="Objects">Objects</div>' +
        '<ul id="emoji-picker-grid" role="grid">' +
        '<li role="gridcell" id="emoji-picker-grid-0-0"><button id="picker-red-bookmark" tabindex="0" class="emojiItem" data-type="emoji" data-id="695723866990968972" data-name="red_bookmark"><img alt=":red_bookmark:" aria-label=":red_bookmark: from The Bookery" src="https://cdn.discordapp.com/emojis/695723866990968972.webp"></button></li>' +
        pickerItem("bookmark", "🔖", 1) + pickerItem("star", "⭐", 2) + pickerItem("fire", "🔥", 3) +
        '</ul></div>';
      document.body.append(dialog);
      return;
    }
    const quick = target.closest("#quick-bookmark, #quick-star");
    if (quick) {
      const emoji = quick.querySelector("img")?.alt;
      if (emoji) addOrActivatePill(quick.closest("li"), emoji);
      return;
    }
    const pill = target.closest("[aria-pressed]");
    if (pill) {
      if (pill.dataset.unmountRow === "true") {
        // Simulate Discord's virtualized list unmounting the entire message row.
        pill.closest("li")?.remove();
        return;
      }
      const active = pill.getAttribute("aria-pressed") === "true";
      const count = Number(pill.dataset.count || "1");
      if (active && count <= 1) {
        pill.remove();
      } else {
        const nextCount = active ? count - 1 : count + 1;
        pill.dataset.count = String(nextCount);
        pill.setAttribute("aria-pressed", String(!active));
        pill.querySelector(".count").textContent = String(nextCount);
      }
    }
  });
</script>`;

// MARK: The browser

/** Answers the browser for every site with the pages above, and for the hosts pictures are served from with a picture. */
async function serveSites(context) {
  const page = (body) => (route) => route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body });
  await context.route(/^https:\/\/www\.youtube\.com\//, (route) => {
    const { pathname } = new URL(route.request().url());
    return page(youtubePage(pathname.startsWith("/@") ? "jawed - YouTube" : "(2) Me at the zoo - YouTube"))(route);
  });
  await context.route(/^https:\/\/www\.reddit\.com\//, page(REDDIT_PAGE));
  await context.route(/^https:\/\/old\.reddit\.com\//, page(OLD_REDDIT_PAGE));
  await context.route(/^https:\/\/github\.com\//, (route) => {
    const { pathname, searchParams } = new URL(route.request().url());
    if (pathname === "/trending") return page(GITHUB_LIST_PAGE)(route);
    return page(githubRepositoryPage(!searchParams.has("signed-out")))(route);
  });
  await context.route(/^https:\/\/bsky\.app\//, (route) => {
    const { pathname, searchParams } = new URL(route.request().url());
    if (pathname.includes("/post/")) return page(blueskyPostPage(!searchParams.has("new")))(route);
    return page(BLUESKY_LIST_PAGE)(route);
  });
  await context.route(/^https:\/\/([a-z]+\.)?pinterest\.(com|co\.uk)\//, page(PINTEREST_PAGE));
  await context.route(/^https:\/\/discord\.com\//, page(DISCORD_PAGE));
  await context.route(/^https:\/\/(i\.pinimg\.com|cdn\.bsky\.app|i\.redd\.it|cdn\.discordapp\.com|example\.com)\//, (route) =>
    route.fulfill({ status: 200, contentType: "image/png", body: pngBytes }),
  );
}

let browser;
let worker;

before(async () => {
  if (skip) return;
  browser = await launchExtension({ registerHost: false });
  worker = browser.worker;
  await serveSites(browser.context);
});

after(async () => {
  await browser?.close();
});

const open = (address) => openWatchedPage(browser.context, worker, address);
const requests = () => requestsTo(worker);
const reported = (count) => waitFor(async () => (await requests()).length === count, `${count} to be reported`);
/** What a request asks, in short. */
const asked = (request) => [request.action, request.externalReaction, request.url];
/** Longer than the longest a site's script waits before it reads a control again. */
const settleLong = () => settle(2800);

test("every external reaction the extension knows is watched for by the script of its own site, and by no other", async () => {
  const manifest = await readManifest();
  const watched = new Map();
  for (const entry of manifest.content_scripts) {
    if (entry.js.includes("captureBar.js")) {
      assert.equal(entry.run_at, "document_idle");
      assert.deepEqual(entry.js, BUNDLED_CAPTURE_BAR_SCRIPTS);
      continue;
    }
    // The shared watcher is loaded at document_start before the site's own script, with
    // nothing between them but what the site's controls say (e.g. Bluesky's labels),
    // optionally followed by the Pro-gated backlog rescue script.
    assert.equal(entry.run_at, "document_start");
    const watcher = entry.js.indexOf("reactionWatcher.js");
    const reactionsIndex = entry.js.findIndex((file) => /Reactions\.js$/.test(file));
    assert.ok(watcher >= 0 && reactionsIndex > watcher, "the shared watcher is loaded before the site's own script");
    for (const between of entry.js.slice(watcher + 1, reactionsIndex)) assert.match(between, /Labels\.js$/);
    const reactionsFile = entry.js[reactionsIndex];
    const expectsRescue = ["xReactions.js", "redditReactions.js", "blueskyReactions.js"].includes(reactionsFile);
    assert.deepEqual(entry.js.slice(reactionsIndex + 1), expectsRescue ? ["rescueMode.js"] : []);
    const script = await readFile(path.join(extensionDirectory, reactionsFile), "utf8");
    for (const [, identifier] of script.matchAll(/"([a-z]+-[a-z]+)"/g)) {
      if (!EVERY_EXTERNAL_REACTION.includes(identifier)) continue;
      assert.equal(watched.has(identifier), false, `${identifier} is watched for twice`);
      watched.set(identifier, reactionsFile);
    }
  }
  assert.deepEqual([...watched.keys()].sort(), EVERY_EXTERNAL_REACTION);
  for (const reaction of EXTERNAL_REACTIONS) {
    assert.equal(watched.get(reaction.identifier), `${reaction.site === "X" ? "x" : reaction.site.toLowerCase()}Reactions.js`);
  }
});

test("a like given to a video on YouTube is reported by the video's address, and taken back for withdrawal", { skip }, async () => {
  await standIn(worker);
  const page = await open(`https://www.youtube.com/watch?v=${VIDEO}&t=4s`);
  try {
    await page.locator("#under").click();
    await reported(1);
    assert.deepEqual((await requests())[0], {
      version: 2,
      action: "record-external-reaction",
      externalReaction: "youtube-like",
      url: `https://www.youtube.com/watch?v=${VIDEO}`,
      pageURL: `https://www.youtube.com/watch?v=${VIDEO}&t=4s`,
      pageTitle: "(2) Me at the zoo - YouTube",
      title: "Me at the zoo",
    });
    // The control over the player says the same and takes the like back.
    await page.locator("#over").click();
    await reported(2);
    assert.deepEqual(asked((await requests())[1]), ["withdraw-external-reaction", "youtube-like", `https://www.youtube.com/watch?v=${VIDEO}`]);

    // A dislike, and a like of a comment, are not likes of the video.
    await page.locator("#dislike").click();
    await page.locator("#comment").click();
    await settle();
    assert.equal((await requests()).length, 2);
  } finally {
    await page.close();
  }
});

test("a video shown as a Short is the same video, and a page of no video reports nothing", { skip }, async () => {
  await standIn(worker);
  const short = await open(`https://www.youtube.com/shorts/${VIDEO}`);
  const channel = await open("https://www.youtube.com/@jawed");
  try {
    await short.locator("#under").click();
    await reported(1);
    assert.deepEqual(asked((await requests())[0]), ["record-external-reaction", "youtube-like", `https://www.youtube.com/watch?v=${VIDEO}`]);
    await channel.locator("#under").click();
    await settle();
    assert.equal((await requests()).length, 1);
  } finally {
    await short.close();
    await channel.close();
  }
});

test("an upvote on Reddit is read from the post's own tree, and a vote on a comment is left alone", { skip }, async () => {
  await standIn(worker);
  const page = await open("https://www.reddit.com/r/swift/");
  try {
    await page.locator("#post").getByRole("button", { name: "up" }).click();
    await reported(1);
    assert.deepEqual((await requests())[0], {
      version: 2,
      action: "record-external-reaction",
      externalReaction: "reddit-upvote",
      url: "https://www.reddit.com/r/swift/comments/1abc2d/a_title_of_words/",
      pageURL: "https://www.reddit.com/r/swift/",
      pageTitle: "r/swift",
      title: "A title of words : r/swift",
    });
    await page.locator("#post").getByRole("button", { name: "down" }).click();
    await page.locator("#comment").getByRole("button", { name: "up" }).click();
    await settle();
    assert.equal((await requests()).length, 1);
    await page.locator("#post").getByRole("button", { name: "up" }).click();
    await reported(2);
    assert.equal((await requests())[1].action, "withdraw-external-reaction");

    // Nested custom-component shadow roots under a post are found, while nested comments inside it are ignored.
    await page.locator("#nested shreddit-action-bar").getByRole("button", { name: "up" }).click();
    await reported(3);
    assert.deepEqual(asked((await requests())[2]), [
      "record-external-reaction",
      "reddit-upvote",
      "https://www.reddit.com/r/swift/comments/4nest/nested_shadow/",
    ]);
    await page.locator("#nested-comment").getByRole("button", { name: "up" }).click();
    await settle();
    assert.equal((await requests()).length, 3);
    await page.locator("#nested shreddit-action-bar").getByRole("button", { name: "up" }).click();
    await reported(4);
    assert.deepEqual(asked((await requests())[3]), [
      "withdraw-external-reaction",
      "reddit-upvote",
      "https://www.reddit.com/r/swift/comments/4nest/nested_shadow/",
    ]);
  } finally {
    await page.close();
  }
});

test("on old Reddit an upvote and a save are each reported for the post, apart, and not for a comment", { skip }, async () => {
  await standIn(worker);
  const page = await open("https://old.reddit.com/r/swift/");
  try {
    await page.locator("#post .arrow.up").click();
    await reported(1);
    await page.locator("#post .save-button a").click();
    await reported(2);
    const address = "https://www.reddit.com/r/swift/comments/1abc2d/a_title_of_words/";
    assert.deepEqual((await requests()).map(asked), [
      ["record-external-reaction", "reddit-upvote", address],
      ["record-external-reaction", "reddit-save", address],
    ]);
    assert.equal((await requests())[1].title, "A title of words : r/swift");

    // Saved and upvoted before this page showed it: each is taken back.
    await page.locator("#saved .save-button a").click();
    await reported(3);
    await page.locator("#saved .arrow.upmod").click();
    await reported(4);
    assert.deepEqual((await requests()).slice(2).map(asked), [
      ["withdraw-external-reaction", "reddit-save", "https://www.reddit.com/r/swift/comments/9zz/saved_before/"],
      ["withdraw-external-reaction", "reddit-upvote", "https://www.reddit.com/r/swift/comments/9zz/saved_before/"],
    ]);

    await page.locator("#comment .arrow.up").click();
    await page.locator("#comment .save-button a").click();
    await page.locator("#post .arrow.down").click();
    await settle();
    assert.equal((await requests()).length, 4);
  } finally {
    await page.close();
  }
});

test("a save on modern Reddit is read across shadow trees on the post, withdraws on unsave, and ignores comments and refused clicks", { skip }, async () => {
  await standIn(worker);
  const page = await open("https://www.reddit.com/r/swift/");
  try {
    // Opening the overflow menu or clicking non-save menu items must not trigger a save.
    await page.locator("#post shreddit-post-overflow-menu").getByRole("button", { name: "Open user actions" }).click();
    await page.locator("#post shreddit-post-overflow-menu").getByRole("menuitem", { name: "Hide" }).click();
    await settle();
    assert.equal((await requests()).length, 0);

    // Clicking the inner text of `#post-overflow-save` inside an open shadow overflow menu records `reddit-save`, then withdraws on unsave.
    await page.locator("#post shreddit-post-overflow-menu #post-overflow-save span").click();
    await reported(1);
    assert.deepEqual((await requests())[0], {
      version: 2,
      action: "record-external-reaction",
      externalReaction: "reddit-save",
      url: "https://www.reddit.com/r/swift/comments/1abc2d/a_title_of_words/",
      pageURL: "https://www.reddit.com/r/swift/",
      pageTitle: "r/swift",
      title: "A title of words : r/swift",
    });
    await page.locator("#post shreddit-post-overflow-menu #post-overflow-save").click();
    await reported(2);
    assert.deepEqual(asked((await requests())[1]), [
      "withdraw-external-reaction",
      "reddit-save",
      "https://www.reddit.com/r/swift/comments/1abc2d/a_title_of_words/",
    ]);

    // Pre-saved post in light DOM `shreddit-post-overflow-menu` (`is-saved="true"`): first click withdraws, second re-records.
    await page.locator("#saved-shreddit #post-overflow-save").click();
    await reported(3);
    await page.locator("#saved-shreddit #post-overflow-save").click();
    await reported(4);
    assert.deepEqual((await requests()).slice(2).map(asked), [
      ["withdraw-external-reaction", "reddit-save", "https://www.reddit.com/r/swift/comments/5sav/saved_shreddit/"],
      ["record-external-reaction", "reddit-save", "https://www.reddit.com/r/swift/comments/5sav/saved_shreddit/"],
    ]);

    // Direct save button inside nested open shadow roots (`shreddit-post` -> `shreddit-action-bar`).
    await page.locator("#nested shreddit-action-bar").getByRole("button", { name: "Save" }).click();
    await reported(5);
    await page.locator("#nested shreddit-action-bar").getByRole("button", { name: "Save" }).click();
    await reported(6);
    assert.deepEqual((await requests()).slice(4).map(asked), [
      ["record-external-reaction", "reddit-save", "https://www.reddit.com/r/swift/comments/4nest/nested_shadow/"],
      ["withdraw-external-reaction", "reddit-save", "https://www.reddit.com/r/swift/comments/4nest/nested_shadow/"],
    ]);

    // Overflow menuitem that unmounts on close while updating `post-saved` on `shreddit-post-overflow-menu`.
    await page.locator("#unmount-menu #post-overflow-save").click();
    await reported(7);
    await page.locator("#unmount-menu").getByRole("button", { name: "Open user actions" }).click();
    await page.locator("#unmount-menu #post-overflow-save").click();
    await reported(8);
    assert.deepEqual((await requests()).slice(6).map(asked), [
      ["record-external-reaction", "reddit-save", "https://www.reddit.com/r/swift/comments/6unm/unmounted_menu/"],
      ["withdraw-external-reaction", "reddit-save", "https://www.reddit.com/r/swift/comments/6unm/unmounted_menu/"],
    ]);

    // Comment saves (standalone and nested inside a post) and refused/unauthenticated variants must not fire.
    await page.locator("#comment #comment-overflow-save").click();
    await page.locator("#nested-comment #post-overflow-save").click();
    await page.locator("#refused-save #post-overflow-save").click();
    await page.locator("#disabled-save #post-overflow-save").click({ force: true });
    await page.locator("#stateless-save #post-overflow-save").click();
    await page.locator("#login-link-save #post-overflow-save a").click();
    await settleLong();
    assert.equal((await requests()).length, 8);
    assert.equal(await page.locator("#comment #comment-overflow-save").innerText(), "Remove from saved");
    assert.equal(await page.locator("#nested-comment #post-overflow-save").innerText(), "Remove from saved");
  } finally {
    await page.close();
  }
});

test("a star on GitHub is reported for the repository the page is of, and the link shown to someone not signed in is not one", { skip }, async () => {
  await standIn(worker);
  const page = await open("https://github.com/swiftlang/swift/issues");
  const signedOut = await open("https://github.com/swiftlang/swift?signed-out");
  try {
    await page.locator("#star").click();
    await reported(1);
    assert.deepEqual((await requests())[0], {
      version: 2,
      action: "record-external-reaction",
      externalReaction: "github-star",
      url: "https://github.com/swiftlang/swift",
      pageURL: "https://github.com/swiftlang/swift/issues",
      pageTitle: "swiftlang/swift: The Swift Programming Language",
      title: "swiftlang/swift: The Swift Programming Language",
    });
    await page.locator("#star").click();
    await reported(2);
    assert.equal((await requests())[1].action, "withdraw-external-reaction");

    await signedOut.locator("#star").click();
    await settleLong();
    assert.equal((await requests()).length, 2);
  } finally {
    await page.close();
    await signedOut.close();
  }
});

test("in a list of repositories a star is reported for the repository its form names", { skip }, async () => {
  await standIn(worker);
  const page = await open("https://github.com/trending");
  try {
    await page.getByRole("button", { name: "Star this repository" }).click();
    await reported(1);
    assert.deepEqual((await requests())[0], {
      version: 2,
      action: "record-external-reaction",
      externalReaction: "github-star",
      url: "https://github.com/apple/swift-nio",
      pageURL: "https://github.com/trending",
      pageTitle: "Trending repositories on GitHub today",
      title: "apple/swift-nio",
    });
    await page.getByRole("button", { name: "Unstar this repository" }).click();
    await reported(2);
    assert.deepEqual(asked((await requests())[1]), ["withdraw-external-reaction", "github-star", "https://github.com/apple/swift-nio"]);
  } finally {
    await page.close();
  }
});

test("a like and a save on Bluesky are read from what each control says, for the post and not one it quotes", { skip }, async () => {
  await standIn(worker);
  const page = await open("https://bsky.app/profile/bsky.app");
  try {
    await page.locator("#listed [data-testid='likeCount']").click();
    await reported(1);
    assert.deepEqual((await requests())[0], {
      version: 2,
      action: "record-external-reaction",
      externalReaction: "bluesky-like",
      url: "https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l",
      pageURL: "https://bsky.app/profile/bsky.app",
      pageTitle: "Bluesky (@bsky.app) — Bluesky",
      title: 'Bluesky on Bluesky: "Bluesky is an open social network"',
      text: "Bluesky is an   open social network",
    });
    await page.locator("#listed [data-testid='postBookmarkBtn']").click();
    await reported(2);
    await page.locator("#listed [data-testid='likeBtn']").click();
    await reported(3);
    assert.deepEqual((await requests()).slice(1).map(asked), [
      ["record-external-reaction", "bluesky-save", "https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l"],
      ["withdraw-external-reaction", "bluesky-like", "https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l"],
    ]);

    // A like given in German is read as one, in any language Bluesky ships.
    await page.locator("#german [data-testid='likeBtn']").click();
    await reported(4);
    assert.deepEqual(asked((await requests())[3]), ["record-external-reaction", "bluesky-like", "https://bsky.app/profile/jemand.bsky.social/post/3german"]);

    // Another control of the post; a control that does not change over, as for someone
    // not signed in; and one that says what it does in a language Bluesky does not ship.
    await page.locator("#listed [data-testid='replyBtn']").click();
    await page.locator("#refusing [data-testid='likeBtn']").click();
    await page.locator("#unknown [data-testid='likeBtn']").click();
    assert.equal(await page.locator("#unknown [data-testid='likeBtn']").getAttribute("aria-label"), "Qapla' ghobe' (4)");
    await settle();
    assert.equal((await requests()).length, 4);
  } finally {
    await page.close();
  }
});

test("on the page of one Bluesky post, that post is known by the lists about it or by the page, and a reply by its own link", { skip }, async () => {
  await standIn(worker);
  const page = await open("https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l");
  const fresh = await open("https://bsky.app/profile/bsky.app/post/3fresh?new");
  try {
    await page.locator("#focal [data-testid='likeBtn']").click();
    await reported(1);
    await page.locator("#reply [data-testid='postBookmarkBtn']").click();
    await reported(2);
    // A post with no likes or reposts yet has no lists to link to.
    await fresh.locator("#focal [data-testid='likeBtn']").click();
    await reported(3);
    assert.deepEqual((await requests()).map(asked), [
      ["record-external-reaction", "bluesky-like", "https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l"],
      ["record-external-reaction", "bluesky-save", "https://bsky.app/profile/other.bsky.social/post/3reply"],
      ["record-external-reaction", "bluesky-like", "https://bsky.app/profile/bsky.app/post/3fresh"],
    ]);
    assert.equal((await requests())[1].title, 'Other on Bluesky: "A reply"');
  } finally {
    await page.close();
    await fresh.close();
  }
});

test("a like on Bluesky sends the post's own pictures at full size, and its words, and not a card's or a quoted post's", { skip }, async () => {
  await standIn(worker);
  const page = await open("https://bsky.app/profile/bsky.app");
  try {
    await page.locator("#pictured [data-testid='likeBtn']").click();
    await reported(1);
    const [given] = await requests();
    assert.equal(given.url, "https://bsky.app/profile/bsky.app/post/3pictured");
    assert.deepEqual(given.media, [
      { kind: "image", url: "https://cdn.bsky.app/img/feed_fullsize/plain/did:plc:z72i7hdynmk6r22z27h6tvur/one@jpeg" },
      { kind: "image", url: "https://cdn.bsky.app/img/feed_fullsize/plain/did:plc:z72i7hdynmk6r22z27h6tvur/two@jpeg" },
    ]);
    assert.equal(given.text, "Two pictures\nin a post");
  } finally {
    await page.close();
  }
});

test("an upvote on Reddit sends a post's one picture to be kept, or the words the page shows of it, in either layout", { skip }, async () => {
  await standIn(worker);
  const current = await open("https://www.reddit.com/r/swift/");
  const earlier = await open("https://old.reddit.com/r/swift/");
  try {
    await current.locator("#pictured").getByRole("button", { name: "up" }).click();
    await reported(1);
    await current.locator("#worded").getByRole("button", { name: "up" }).click();
    await reported(2);
    await earlier.locator("#pictured .arrow.up").click();
    await reported(3);
    await earlier.locator("#worded .arrow.up").click();
    await reported(4);
    assert.deepEqual(
      (await requests()).map((request) => [request.url, request.media ?? null, request.text ?? null]),
      [
        ["https://www.reddit.com/r/swift/comments/2pic/a_picture/", [{ kind: "image", url: "https://i.redd.it/current.jpeg" }], null],
        ["https://www.reddit.com/r/swift/comments/3txt/some_words/", null, "A first paragraph\n\nA second, with a line\nbreak"],
        ["https://www.reddit.com/r/swift/comments/2pic/a_picture/", [{ kind: "image", url: "https://i.redd.it/earlier.png" }], null],
        ["https://www.reddit.com/r/swift/comments/3txt/some_words/", null, "Words of an earlier post"],
      ],
    );
  } finally {
    await current.close();
    await earlier.close();
  }
});

test("a save on modern Reddit sends a post's one picture or its words", { skip }, async () => {
  await standIn(worker);
  const current = await open("https://www.reddit.com/r/swift/");
  try {
    await current.locator("#pictured #post-overflow-save").click();
    await reported(1);
    await current.locator("#worded #post-overflow-save").click();
    await reported(2);
    assert.deepEqual(
      (await requests()).map((request) => [request.externalReaction, request.url, request.media ?? null, request.text ?? null]),
      [
        ["reddit-save", "https://www.reddit.com/r/swift/comments/2pic/a_picture/", [{ kind: "image", url: "https://i.redd.it/current.jpeg" }], null],
        ["reddit-save", "https://www.reddit.com/r/swift/comments/3txt/some_words/", null, "A first paragraph\n\nA second, with a line\nbreak"],
      ],
    );
  } finally {
    await current.close();
  }
});

test("a pin saved on Pinterest is reported with its picture at the largest size the page offers", { skip }, async () => {
  await standIn(worker);
  const page = await open(`https://www.pinterest.com/pin/${PIN}/`);
  try {
    await page.locator("#save").click();
    await reported(1);
    assert.deepEqual((await requests())[0], {
      version: 2,
      action: "record-external-reaction",
      externalReaction: "pinterest-save",
      url: `https://www.pinterest.com/pin/${PIN}/`,
      pageURL: `https://www.pinterest.com/pin/${PIN}/`,
      pageTitle: "(12) Goodbye Live Tweeting, Hello Live Pinning | Share button ideas",
      title: "Goodbye Live Tweeting, Hello Live Pinning",
      media: [{ kind: "image", url: `https://i.pinimg.com/1200x/${PICTURE}` }],
    });

    // A pin in a list under it: its own number, name and picture, from a country's own host too.
    await page.locator("#listed button").click();
    await reported(2);
    const listed = (await requests())[1];
    assert.deepEqual(asked(listed), ["record-external-reaction", "pinterest-save", "https://www.pinterest.com/pin/485825878526052520/"]);
    assert.equal(listed.title, "What a cute animal");
    assert.deepEqual(listed.media, [{ kind: "image", url: "https://i.pinimg.com/originals/df/09/e9/listed.jpg" }]);

    // A picture served from elsewhere is not sent, and the record is then a link.
    await page.locator("#elsewhere button").click();
    await reported(3);
    const elsewhere = (await requests())[2];
    assert.equal("media" in elsewhere, false);

    // A pin whose save control uses role="button" and mixes w/x descriptors in srcset.
    await page.locator("#role-button [role='button']").click();
    await reported(4);
    const rolePin = (await requests())[3];
    assert.deepEqual(asked(rolePin), ["record-external-reaction", "pinterest-save", "https://www.pinterest.com/pin/9/"]);
    assert.deepEqual(rolePin.media, [{ kind: "image", url: "https://i.pinimg.com/736x/aa/bb/role.jpg" }]);

    // Another control of the pin, a pin that links to no page of its own, and a Save
    // control in a language this cannot read.
    await page.locator("#react").click();
    await page.locator("#unlinked button").click();
    await page.locator("#german button").click();
    assert.equal(await page.locator("#german button").innerText(), "Gemerkt");
    await settleLong();
    assert.equal((await requests()).length, 4);
  } finally {
    await page.close();
  }
});

test("Discord trigger-emoji reactions work across detached picker, inline toggle, last-pill removal, quick-react, virtualized unmount, custom emoji, and DM exclusion", { skip }, async () => {
  await standIn(worker);
  const page = await open(`https://discord.com/channels/${DISCORD_GUILD}/${DISCORD_CHANNEL}`);
  try {
    // 1. Detached portaled emoji picker (switching category tab keeps binding intact).
    await page.locator("#open-picker-1").click();
    await page.locator("#picker-tab-objects").click();
    await page.locator("#picker-bookmark span").click();
    await reported(1);
    assert.deepEqual((await requests())[0], {
      version: 2,
      action: "record-external-reaction",
      externalReaction: "discord-save",
      url: `https://discord.com/channels/${DISCORD_GUILD}/${DISCORD_CHANNEL}/${DISCORD_MSG_PICKER}`,
      title: 'Alice on Discord: "Ship the spec"',
      text: "Ship the spec",
      media: [{ kind: "image", url: DISCORD_ATTACHMENT_URL }],
      pageURL: `https://discord.com/channels/${DISCORD_GUILD}/${DISCORD_CHANNEL}`,
      pageTitle: "#design | Discord",
    });

    // 2. Last-pill removal (pill unmounts while message stays mounted) emits withdrawal.
    await page.locator(`#chat-messages-${DISCORD_CHANNEL}-${DISCORD_MSG_PICKER} [aria-pressed="true"]`).click();
    await reported(2);
    assert.deepEqual(asked((await requests())[1]), [
      "withdraw-external-reaction",
      "discord-save",
      `https://discord.com/channels/${DISCORD_GUILD}/${DISCORD_CHANNEL}/${DISCORD_MSG_PICKER}`,
    ]);

    // 3. Inline pill toggle off and back on.
    await page.locator("#inline-bookmark").click();
    await reported(3);
    assert.deepEqual(asked((await requests())[2]), [
      "withdraw-external-reaction",
      "discord-save",
      `https://discord.com/channels/${DISCORD_GUILD}/${DISCORD_CHANNEL}/${DISCORD_MSG_INLINE}`,
    ]);
    await page.locator("#inline-bookmark").click();
    await reported(4);
    assert.deepEqual(asked((await requests())[3]), [
      "record-external-reaction",
      "discord-save",
      `https://discord.com/channels/${DISCORD_GUILD}/${DISCORD_CHANNEL}/${DISCORD_MSG_INLINE}`,
    ]);

    // 4. Quick-react hover toolbar button records when active pill appears.
    await page.locator("#quick-bookmark").click();
    await reported(5);
    assert.deepEqual(asked((await requests())[4]), [
      "record-external-reaction",
      "discord-save",
      `https://discord.com/channels/${DISCORD_GUILD}/${DISCORD_CHANNEL}/${DISCORD_MSG_QUICK}`,
    ]);

    // 5. Escape cancels pending detached picker; virtualized row unmount emits NO withdrawal.
    await page.locator("#open-picker-1").click();
    await page.keyboard.press("Escape");
    await page.locator("#inline-unmount").click();
    await settleLong();
    assert.equal((await requests()).length, 5);
  } finally {
    await page.close();
  }

  // 6. Custom trigger emoji (⭐) ignores 🔖 and records ⭐.
  await standIn(worker, { discordSaveEmoji: "⭐" });
  const customPage = await open(`https://discord.com/channels/${DISCORD_GUILD}/${DISCORD_CHANNEL}`);
  try {
    await customPage.locator("#quick-bookmark").click();
    await settleLong();
    assert.equal((await requests()).length, 0);

    await customPage.locator("#quick-star").click();
    await reported(1);
    assert.deepEqual(asked((await requests())[0]), [
      "record-external-reaction",
      "discord-save",
      `https://discord.com/channels/${DISCORD_GUILD}/${DISCORD_CHANNEL}/${DISCORD_MSG_QUICK}`,
    ]);
  } finally {
    await customPage.close();
  }

  // 7. Direct Messages (/channels/@me) are excluded by default and included only when opted in.
  await standIn(worker, { discordIncludeDirectMessages: false });
  const dmExcluded = await open(`https://discord.com/channels/@me/${DISCORD_CHANNEL}`);
  try {
    await dmExcluded.locator("#quick-bookmark").click();
    await settleLong();
    assert.equal((await requests()).length, 0);
  } finally {
    await dmExcluded.close();
  }

  await standIn(worker, { discordIncludeDirectMessages: true });
  const dmIncluded = await open(`https://discord.com/channels/@me/${DISCORD_CHANNEL}`);
  try {
    await dmIncluded.locator("#quick-bookmark").click();
    await reported(1);
    assert.deepEqual(asked((await requests())[0]), [
      "record-external-reaction",
      "discord-save",
      `https://discord.com/channels/@me/${DISCORD_CHANNEL}/${DISCORD_MSG_QUICK}`,
    ]);
  } finally {
    await dmIncluded.close();
  }
});

test("with a site's record turned off its reactions are not reported, and the others' are", { skip }, async () => {
  await standIn(worker, { recorded: EVERY_EXTERNAL_REACTION.filter((identifier) => !["reddit-upvote", "github-star"].includes(identifier)) });
  const reddit = await open("https://old.reddit.com/r/swift/");
  const currentReddit = await open("https://www.reddit.com/r/swift/");
  const github = await open("https://github.com/swiftlang/swift");
  try {
    await reddit.locator("#post .arrow.up").click();
    await currentReddit.locator("#post").getByRole("button", { name: "up" }).click();
    await github.locator("#star").click();
    await settleLong();
    assert.deepEqual(await requests(), []);
    await reddit.locator("#post .save-button a").click();
    await reported(1);
    await currentReddit.locator("#pictured #post-overflow-save").click();
    await reported(2);
    assert.deepEqual((await requests()).map(asked), [
      ["record-external-reaction", "reddit-save", "https://www.reddit.com/r/swift/comments/1abc2d/a_title_of_words/"],
      ["record-external-reaction", "reddit-save", "https://www.reddit.com/r/swift/comments/2pic/a_picture/"],
    ]);
  } finally {
    await reddit.close();
    await currentReddit.close();
    await github.close();
  }
});

test("a page of a site whose reactions are recorded is checked, and what was found reaches the application once a day", { skip }, async () => {
  await standIn(worker, { recorded: ["youtube-like", "pinterest-save"] });
  const checked = (count) => waitFor(async () => (await siteChecksTo(worker)).length === count, `${count} checks to reach the application`);
  const pages = [];
  try {
    pages.push(await open(`https://www.youtube.com/watch?v=${VIDEO}`));
    await checked(1);
    // A second page of the site the same day finds what the first did, which is no news.
    pages.push(await open(`https://www.youtube.com/shorts/${VIDEO}`));
    pages.push(await open(`https://www.pinterest.com/pin/${PIN}/`));
    await checked(2);
    // A site with no reaction recorded is not checked.
    pages.push(await open("https://github.com/octocat/Hello-World"));
    await settle(3500);
    assert.deepEqual(await siteChecksTo(worker), [["youtube", "control"], ["pinterest", "control"]]);
    assert.deepEqual(await requests(), [], "a check is not a reaction");
  } finally {
    for (const page of pages) await page.close();
  }
});

test("the built application files each site's reaction under a reaction of its own", { skip: skipWithoutHost }, async () => {
  const real = await launchExtension();
  try {
    await serveSites(real.context);
    const reddit = await real.context.newPage();
    await reddit.goto("https://old.reddit.com/r/swift/");
    await waitFor(
      async () => (await real.worker.evaluate(async () => (await chrome.storage.local.get("externalReactions")).externalReactions?.["reddit-upvote"])) === true,
      "the browser hears that upvotes are recorded",
    );
    await reddit.locator("#post .arrow.up").click();
    await waitForStoredItems(real.storeDirectory, 1);
    await reddit.locator("#post .save-button a").click();
    await waitForStoredItems(real.storeDirectory, 2);

    const github = await real.context.newPage();
    await github.goto("https://github.com/swiftlang/swift");
    await github.locator("#star").click();
    await waitForStoredItems(real.storeDirectory, 3);

    const youtube = await real.context.newPage();
    await youtube.goto(`https://www.youtube.com/watch?v=${VIDEO}`);
    await youtube.locator("#under").click();
    const items = await waitForStoredItems(real.storeDirectory, 4);

    const filed = Object.fromEntries(items.map((item) => [item.reactionIdentifier, item]));
    assert.deepEqual(Object.keys(filed).sort(), ["github-star", "reddit-save", "reddit-upvote", "youtube-like"]);
    // A file's name takes neither the colon nor the stroke of the title.
    assert.match(filed["reddit-upvote"].id, /^⬆️ Upvoted on Reddit\/.* A title of words - r-swift/u);
    assert.match(filed["reddit-save"].id, /^📥 Saved on Reddit\//u);
    assert.match(filed["github-star"].id, /^🌟 Starred on GitHub\//u);
    assert.match(filed["youtube-like"].id, /^▶️ Liked on YouTube\/.* Me at the zoo/u);
    assert.deepEqual(filed["github-star"].payload, { link: { _0: "https://github.com/swiftlang/swift" } });
    assert.deepEqual(filed["youtube-like"].payload, { link: { _0: `https://www.youtube.com/watch?v=${VIDEO}` } });
    assert.equal(filed["reddit-save"].provenance.externalReaction, "reddit-save");
    assert.equal(filed["reddit-upvote"].provenance.pageURL, "https://old.reddit.com/r/swift/");

    // The star taken back withdraws its record and leaves the others.
    await github.locator("#star").click();
    await waitFor(async () => (await waitForStoredItems(real.storeDirectory, 3)).length === 3, "the star's record is withdrawn");
  } finally {
    await real.close();
  }
});
