// How a like is known on YouTube's pages: given to the video the page is of.
// reactionWatcher.js, loaded before this, does the watching.
//
// As seen signed in on 20 November 2026, the like control under a video, the one over
// the player and the one beside a Short are each a button inside a
// `like-button-view-model` element, whose `aria-pressed` gives its state: it was read
// `true` on a video already liked. The video is known by the page's address. A like
// given to a video of Anthropic's and taken back, that day, was recorded and withdrawn.

(() => {
  const { collapsed, parseURL } = globalThis.universalLikeButtonCommon;

  const CONTROL = "like-button-view-model button[aria-pressed]";
  /** What has like controls of its own under a video: its comments, and a channel's posts. */
  const NOT_THE_VIDEO = "ytd-comments, ytd-comment-view-model, ytd-comment-thread-renderer, ytd-backstage-post-renderer, ytd-post-renderer";

  /** The identifier of the video this page is of, or null on any other page. */
  function videoIdentifier() {
    const address = parseURL(location.href);
    if (!address) return null;
    const identifier =
      address.pathname === "/watch"
        ? address.searchParams.get("v")
        : /^\/(?:shorts|live)\/([^/]+)/.exec(address.pathname)?.[1];
    return /^[A-Za-z0-9_-]{6,20}$/.test(identifier ?? "") ? identifier : null;
  }

  globalThis.watchExternalReactions({
    gestures: [
      {
        externalReaction: "youtube-like",
        isControl: (element) => element.matches(CONTROL) && !element.closest(NOT_THE_VIDEO),
        isGiven: (control) => control.getAttribute("aria-pressed") === "true",
      },
    ],
    subjectOf() {
      const identifier = videoIdentifier();
      if (!identifier) return null;
      return {
        address: `https://www.youtube.com/watch?v=${identifier}`,
        // The page is titled for its video, after a count of what is new and before the site's name.
        title: collapsed(document.title.replace(/^\(\d+\+?\)\s*/, "").replace(/ - YouTube$/, "")),
      };
    },
  });
})();
