// SPDX-License-Identifier: MIT
// YouTube external-reaction adapter: watches video and Short like controls
// (`like-button-view-model button[aria-pressed]`), excluding comment and community-post likes.

(() => {
  const { matchingElements, collapsed, parseURL } = globalThis.universalLikeButtonCommon;

  const CONTROL = "like-button-view-model button[aria-pressed]";
  const POST = "ytd-watch-metadata, ytd-reel-video-renderer, #movie_player";
  /** What has like controls of its own under a video: its comments, and a channel's posts. */
  const NOT_THE_VIDEO = "ytd-comments, ytd-comment-view-model, ytd-comment-thread-renderer, ytd-backstage-post-renderer, ytd-post-renderer";

  function isLikeControl(element) {
    return element.matches(CONTROL) && !element.closest(NOT_THE_VIDEO);
  }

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

  function videoAddress(post) {
    if (post?.closest?.(NOT_THE_VIDEO)) return null;
    const identifier = videoIdentifier();
    return identifier ? `https://www.youtube.com/watch?v=${identifier}` : null;
  }

  function extractPost(post) {
    const address = videoAddress(post);
    if (!address) return null;
    return {
      address,
      // The page is titled for its video, after a count of what is new and before the site's name.
      title: collapsed(document.title.replace(/^\(\d+\+?\)\s*/, "").replace(/ - YouTube$/, "")),
    };
  }

  const gestures = [
    {
      externalReaction: "youtube-like",
      isControl: isLikeControl,
      controlIn(post) {
        if (!post || post.closest?.(NOT_THE_VIDEO)) return null;
        if (isLikeControl(post)) return post;
        return matchingElements(post, CONTROL).find((element) => !element.closest(NOT_THE_VIDEO)) ?? null;
      },
      isGiven: (control) => control.getAttribute("aria-pressed") === "true",
    },
  ];

  (globalThis.universalLikeButtonSiteExtractors ??= {}).youtube = {
    identifier: "youtube",
    postSelector: POST,
    extractPost,
    gestures: Object.fromEntries(
      gestures.map((each) => [
        each.externalReaction,
        {
          controlIn: each.controlIn,
          isGivenIn(post) {
            const control = each.controlIn(post);
            return control ? each.isGiven(control) : null;
          },
        },
      ]),
    ),
  };

  globalThis.watchExternalReactions({
    identifier: "youtube",
    postSelector: POST,
    // The home page's player, which previews videos, has no like control of its own.
    isCheckedPage: () => videoIdentifier() !== null,
    gestures,
    subjectIdentityOf: (control) => ({ address: videoAddress(control) }),
    subjectOf: (control) => extractPost(control),
  });
})();
