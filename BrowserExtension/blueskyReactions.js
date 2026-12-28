// SPDX-License-Identifier: MIT
// Bluesky external-reaction adapter: watches post likes (`likeBtn`) and saves
// (`postBookmarkBtn`) inside `feedItem-by-…` and `postThreadItem-by-…` elements.
//
// Because Bluesky sets `aria-pressed` transiently on press rather than for toggled state,
// state is read from `aria-label` against English and `blueskyLabels.js` locale patterns.
// Collects full-size post images (`cdn.bsky.app/img/feed_fullsize/`) and `postText`,
// excluding quoted-post and external link-card thumbnails.

(() => {
  const {
    matchingElements,
    MAXIMUM_COPY_COUNT,
    MAXIMUM_TEXT_LENGTH,
    collapsed,
    parseURL,
    registerSiteExtractor,
    shortened,
  } = globalThis.universalLikeButtonCommon;
  const { wordsOf } = globalThis.externalReactionText;

  const POST = "[data-testid^='feedItem-by-'], [data-testid^='postThreadItem-by-']";
  const POST_PATH = /^\/profile\/([^/]+)\/post\/([A-Za-z0-9]{1,64})(\/[a-z-]+)?\/?$/;
  const LITERAL_ANCHORED_PATTERN = /^\^((?:[^.*+?^${}()|[\]\\]|\\[.*+?^${}()|[\]\\])+)\$$/;

  /** Builds a lazy matcher from `blueskyLabels.js` pattern sources, keeping exact labels in a Set. */
  function labelMatcher(fallback, sources) {
    let compiled = null;
    const ensureCompiled = () => {
      if (compiled) return compiled;
      const exact = new Set();
      const dynamicSources = [];
      for (const source of sources ?? []) {
        const literal = LITERAL_ANCHORED_PATTERN.exec(source);
        if (literal) {
          exact.add(literal[1].replace(/\\(.)/g, "$1"));
        } else {
          dynamicSources.push(source);
        }
      }
      let dynamicRegex = null;
      let dynamicList = null;
      if (dynamicSources.length > 0) {
        try {
          dynamicRegex = new RegExp(dynamicSources.map((source) => `(?:${source})`).join("|"), "su");
        } catch {
          dynamicList = dynamicSources.map((source) => new RegExp(source, "su"));
        }
      }
      compiled = { exact, dynamicRegex, dynamicList };
      return compiled;
    };
    return (label) => {
      if (fallback.test(label)) return true;
      const { exact, dynamicRegex, dynamicList } = ensureCompiled();
      if (exact.has(label)) return true;
      if (dynamicRegex) return dynamicRegex.test(label);
      return dynamicList ? dynamicList.some((pattern) => pattern.test(label)) : false;
    };
  }

  /**
   * A gesture: the name of its control, and what the control says when the reaction is
   * not given and when it is, in English and in each language of blueskyLabels.js.
   */
  function gesture(externalReaction, name, labels, notGiven, given) {
    const selector = `[data-testid='${name}']`;
    const matchesGiven = labelMatcher(given, labels?.given);
    const matchesNotGiven = labelMatcher(notGiven, labels?.notGiven);
    return {
      externalReaction,
      isControl: (element) => element.matches(selector),
      controlIn: (post) => post?.querySelector(selector) ?? null,
      isGiven(control) {
        const label = collapsed(control.getAttribute("aria-label"));
        const saysGiven = matchesGiven(label);
        const saysNotGiven = matchesNotGiven(label);
        // A label both could read says neither.
        return saysGiven === saysNotGiven ? null : saysGiven;
      },
    };
  }

  /**
   * The path of a post's own address, `/profile/author/post/key`, read from the post
   * as the page draws it; null when it cannot be told.
   *
   * Only links to the author's own posts count. The post a page is of links to the
   * lists about itself, of its likes, reposts and quotes; any other post links to
   * itself from its time of posting, a link that says only the time. A post the page
   * is of that has no such list yet is known by the page's address.
   */
  function pathOfPost(post) {
    const author = /-by-(.+)$/.exec(post.dataset.testid)?.[1]?.toLowerCase();
    if (!author) return null;
    let timeOfPosting = null;
    for (const link of matchingElements(post, "a[href*='/post/']")) {
      const url = parseURL(link.getAttribute("href"), location.href);
      const match = url ? POST_PATH.exec(url.pathname) : null;
      if (!match || match[1].toLowerCase() !== author) continue;
      const path = `/profile/${match[1]}/post/${match[2]}`;
      if (match[3]) return path;
      if (!timeOfPosting && !link.querySelector("img, [data-testid]") && collapsed(link.textContent).length <= 30) timeOfPosting = path;
    }
    if (timeOfPosting) return timeOfPosting;
    const ofPage = POST_PATH.exec(location.pathname);
    return ofPage && !ofPage[3] && ofPage[1].toLowerCase() === author ? `/profile/${ofPage[1]}/post/${ofPage[2]}` : null;
  }

  /** What a post is called: its author's name, or handle, then its text in quotation marks. */
  function titleOfPost(post, handle) {
    let author = "";
    for (const link of matchingElements(post, `a[href='/profile/${CSS.escape(handle)}' i]`)) {
      // A link may say the name and the handle together.
      const text = collapsed(link.textContent).replace(/\s*@\S+$/, "");
      if (text && !text.startsWith("@")) {
        author = text;
        break;
      }
    }
    author ||= `@${handle}`;
    const text = collapsed(post.querySelector("[data-testid='postText']")?.textContent);
    return text ? `${author} on Bluesky: "${shortened(text, MAXIMUM_TEXT_LENGTH)}"` : `${author} on Bluesky`;
  }

  const THUMBNAIL = "https://cdn.bsky.app/img/feed_thumbnail/";
  const FULL_SIZE = "https://cdn.bsky.app/img/feed_fullsize/";

  /** The post's own pictures, at the size they were posted, in the order it shows them. */
  function mediaOfPost(post) {
    const media = [];
    for (const image of matchingElements(post, `img[src^='${THUMBNAIL}']`)) {
      if (media.length >= MAXIMUM_COPY_COUNT) break;
      const quote = image.closest("[data-testid^='quotePost'], [role='link'], [aria-label^='Post by ']");
      if (quote && quote !== post && post.contains(quote)) continue;
      const link = image.closest("a[href]");
      const linkURL = link ? parseURL(link.getAttribute("href"), location.href) : null;
      if (linkURL && linkURL.origin !== location.origin) continue;
      const address = FULL_SIZE + image.src.slice(THUMBNAIL.length);
      if (!media.some((each) => each.address === address)) media.push({ kind: "image", address });
    }
    return media;
  }

  function postAddress(path) {
    return path ? `https://bsky.app${path}` : null;
  }

  function postedAtOfPost(post) {
    const raw = post?.querySelector?.("time[datetime]")?.getAttribute("datetime");
    if (raw) {
      const parsed = Date.parse(raw);
      if (Number.isFinite(parsed) && parsed > 0) return parsed;
    }
    return undefined;
  }

  function extractPost(post) {
    const path = post ? pathOfPost(post) : null;
    const address = postAddress(path);
    if (!address) return null;
    const postedAt = postedAtOfPost(post);
    return {
      address,
      title: titleOfPost(post, path.split("/")[2]),
      scope: post,
      media: mediaOfPost(post),
      words: wordsOf(post.querySelector("[data-testid='postText']")),
      ...(postedAt ? { postedAt } : {}),
    };
  }

  const gestures = [
    gesture("bluesky-like", "likeBtn", globalThis.blueskyLabels?.like, /^Like\b/, /^Unlike\b/),
    gesture("bluesky-save", "postBookmarkBtn", globalThis.blueskyLabels?.save, /^Add to saved\b/, /^Remove from saved\b/),
  ];

  registerSiteExtractor("bluesky", { postSelector: POST, extractPost, gestures });

  globalThis.watchExternalReactions({
    identifier: "bluesky",
    postSelector: POST,
    posts: {
      addressOf: (post) => postAddress(pathOfPost(post)),
      identityAttributes: ["href", "data-testid"],
    },
    gestures,
    subjectIdentityOf(control) {
      const scope = control.closest(POST);
      return { scope, address: postAddress(scope ? pathOfPost(scope) : null) };
    },
    subjectOf: (control) => extractPost(control.closest(POST)),
  });
})();
