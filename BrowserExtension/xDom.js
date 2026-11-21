// Shared DOM and URL helpers for X content scripts (`mediaBar.js` and `xReactions.js`).
// Runs as a classic content script before `mediaBar.js`, so it attaches to `globalThis.xDom`.

(() => {
  /** An address without its query, for telling whether two name the same file. */
  function withoutQuery(address) {
    try {
      const url = new URL(address);
      return url.origin + url.pathname;
    } catch {
      return null;
    }
  }

  /** Whether `address` is an X media image URL. */
  function isXMediaImage(address) {
    return /^https:\/\/pbs\.twimg\.com\/media\//.test(address);
  }

  /** The path of a post's own address, `/author/status/number`, in a path that is one; else null. */
  function postPath(path) {
    return /^\/[A-Za-z0-9_]{1,15}\/status\/\d{1,20}$/.exec(path)?.[0] ?? null;
  }

  /** The path of the post this page is of, when it is the page of one post, with or without a part of it. */
  function pagePostPath() {
    return /^\/[A-Za-z0-9_]{1,15}\/status\/\d{1,20}/.exec(location.pathname)?.[0] ?? null;
  }

  /** Extracts the trailing numeric status identifier from a canonical post path. */
  function postNumber(path) {
    return path ? (/\/status\/(\d+)$/.exec(path)?.[1] ?? null) : null;
  }

  /**
   * The path of a post's own address, read from the post as the page draws it.
   *
   * A post links to itself from its time of posting. Where the page marks that time
   * with a `time` element, the link around it is the one. Otherwise the post this page
   * is of is known by the page's own address, when the post links to it; and any other
   * post by the first link to a post in it, which is its time of posting in its
   * heading, ahead of any post its text links to or quotes.
   */
  function pathOfPost(post) {
    if (!post) return null;
    const paths = [];
    for (const link of post.querySelectorAll("a[href*='/status/']")) {
      let address;
      try {
        address = new URL(link.getAttribute("href"), location.href);
      } catch {
        continue;
      }
      const path = address.origin === location.origin ? postPath(address.pathname) : null;
      if (!path) continue;
      if (link.querySelector("time")) return path;
      paths.push(path);
    }
    const ofPage = pagePostPath();
    if (ofPage && paths.some((path) => path.toLowerCase() === ofPage.toLowerCase())) return ofPage;
    return paths[0] ?? null;
  }

  /** The numeric identifier of the post containing `element`, or the page's post as fallback. */
  function postIdentifier(element) {
    return (
      postNumber(pathOfPost(element.closest("article"))) ??
      postNumber(pagePostPath()) ??
      (/\/status\/(\d+)/.exec(location.pathname)?.[1] ?? null)
    );
  }

  /** Describes an X video element for the service worker. */
  function videoDescriptor(video, post) {
    return {
      kind: "video",
      source: video.currentSrc || video.src || video.querySelector("source")?.src || "",
      poster: video.poster || "",
      post,
    };
  }

  globalThis.xDom = {
    withoutQuery,
    isXMediaImage,
    postPath,
    pagePostPath,
    postNumber,
    pathOfPost,
    postIdentifier,
    videoDescriptor,
  };
})();
