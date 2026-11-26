// YouTube external-reaction adapter: watches video and Short like controls
// (`like-button-view-model button[aria-pressed]`), excluding comment and community-post likes.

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
