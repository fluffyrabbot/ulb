// How reactions are known on Bluesky's pages: a like and a save, each given to a post.
// reactionWatcher.js, loaded before this, does the watching.
//
// As seen signed in on 20 November 2026, each control is a button named `likeBtn` or
// `postBookmarkBtn`, inside an element named for the post's author (`feedItem-by-…` in
// a list, `postThreadItem-by-…` on a post's page). Every button there carries
// `aria-pressed`, which says only whether it is being pressed, so a control's state is
// read from what it says: in English "Like (3 likes)" or "Unlike (4 likes)", "Add to
// saved posts" or "Remove from saved posts". What it says in each other language
// Bluesky ships is in blueskyLabels.js, written from Bluesky's own translations by
// Scripts/write-bluesky-labels.mjs. A label is taken to say a state only when it
// matches that state's patterns and none of the other's; in a language Bluesky does not
// ship, nothing is reported. A post saved and unsaved that day was recorded and
// withdrawn; no like was given, and "Unlike" was read on posts already liked. A label
// in another language has not been seen on the site, only in the translations.
//
// The record keeps copies of the post. Seen without a sign-in on 21 November 2026, a
// post's pictures are images from cdn.bsky.app under `/img/feed_thumbnail/`, which the
// same address under `/img/feed_fullsize/` gives at the size posted; a post it quotes is
// drawn inside it in an element named "Post by" its author, in English, and a link's
// card is a link to another site, and neither's pictures are the post's. A video plays
// from a `blob:` address and is streamed in pieces, so it is not kept. A post's text is
// in `postText`, with its line breaks as they were written.

(() => {
  const { MAXIMUM_TEXT_LENGTH, collapsed, parseURL, shortened } = globalThis.universalLikeButtonCommon;
  const { wordsOf } = globalThis.externalReactionText;

  const POST = "[data-testid^='feedItem-by-'], [data-testid^='postThreadItem-by-']";
  const POST_PATH = /^\/profile\/([^/]+)\/post\/([A-Za-z0-9]{1,64})(\/[a-z-]+)?\/?$/;

  /** Patterns from the sources of blueskyLabels.js, which reads the whole of a label. */
  const patterns = (sources) => (sources ?? []).map((source) => new RegExp(source, "su"));

  /**
   * A gesture: the name of its control, and what the control says when the reaction is
   * not given and when it is, in English and in each language of blueskyLabels.js.
   */
  function gesture(externalReaction, name, labels, notGiven, given) {
    const selector = `[data-testid='${name}']`;
    const givenPatterns = [given, ...patterns(labels?.given)];
    const notGivenPatterns = [notGiven, ...patterns(labels?.notGiven)];
    return {
      externalReaction,
      isControl: (element) => element.matches(selector),
      controlIn: (post) => post.querySelector(selector),
      isGiven(control) {
        const label = collapsed(control.getAttribute("aria-label"));
        const saysGiven = givenPatterns.some((pattern) => pattern.test(label));
        const saysNotGiven = notGivenPatterns.some((pattern) => pattern.test(label));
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
    for (const link of post.querySelectorAll("a[href*='/post/']")) {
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
    for (const link of post.querySelectorAll(`a[href='/profile/${handle}' i]`)) {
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
    for (const image of post.querySelectorAll(`img[src^='${THUMBNAIL}']`)) {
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

  globalThis.watchExternalReactions({
    identifier: "bluesky",
    posts: {
      selector: POST,
      addressOf(post) {
        const path = pathOfPost(post);
        return path ? `https://bsky.app${path}` : null;
      },
    },
    gestures: [
      gesture("bluesky-like", "likeBtn", globalThis.blueskyLabels?.like, /^Like\b/, /^Unlike\b/),
      gesture("bluesky-save", "postBookmarkBtn", globalThis.blueskyLabels?.save, /^Add to saved\b/, /^Remove from saved\b/),
    ],
    subjectOf(control) {
      const post = control.closest(POST);
      const path = post ? pathOfPost(post) : null;
      if (!path) return null;
      return {
        address: `https://bsky.app${path}`,
        title: titleOfPost(post, path.split("/")[2]),
        scope: post,
        media: mediaOfPost(post),
        words: wordsOf(post.querySelector("[data-testid='postText']")),
      };
    },
  });
})();
