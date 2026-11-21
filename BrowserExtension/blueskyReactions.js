// How reactions are known on Bluesky's pages: a like and a save, each given to a post.
// reactionWatcher.js, loaded before this, does the watching.
//
// As seen signed in on 20 November 2026, each control is a button named `likeBtn` or
// `postBookmarkBtn`, inside an element named for the post's author (`feedItem-by-…` in
// a list, `postThreadItem-by-…` on a post's page). Every button there carries
// `aria-pressed`, which says only whether it is being pressed, so a control's state is
// read from what it says, in English: "Like" or "Unlike", "Add to saved posts" or
// "Remove from saved posts". In another language nothing is reported. All but the last
// were seen; that one is from Bluesky's published source, the account having saved
// nothing. No reaction was given there.

(() => {
  const { collapsed, shortened } = globalThis.externalReactionText;

  /** The longest text of a post carried in the title of its record, in characters. */
  const MAXIMUM_TEXT_LENGTH = 200;
  const POST = "[data-testid^='feedItem-by-'], [data-testid^='postThreadItem-by-']";
  const POST_PATH = /^\/profile\/([^/]+)\/post\/([A-Za-z0-9]{1,64})(\/[a-z-]+)?\/?$/;

  /** A gesture: the name of its control, and what the control says when the reaction is not given and when it is. */
  function gesture(externalReaction, name, notGiven, given) {
    const selector = `[data-testid='${name}']`;
    return {
      externalReaction,
      isControl: (element) => element.matches(selector),
      controlIn: (post) => post.querySelector(selector),
      isGiven(control) {
        const label = control.getAttribute("aria-label") ?? "";
        if (given.test(label)) return true;
        if (notGiven.test(label)) return false;
        return null;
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
      const match = POST_PATH.exec(new URL(link.getAttribute("href"), location.href).pathname);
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

  globalThis.watchExternalReactions({
    gestures: [
      gesture("bluesky-like", "likeBtn", /^Like\b/, /^Unlike\b/),
      gesture("bluesky-save", "postBookmarkBtn", /^Add to saved\b/, /^Remove from saved\b/),
    ],
    subjectOf(control) {
      const post = control.closest(POST);
      const path = post ? pathOfPost(post) : null;
      if (!path) return null;
      return { address: `https://bsky.app${path}`, title: titleOfPost(post, path.split("/")[2]), scope: post };
    },
  });
})();
