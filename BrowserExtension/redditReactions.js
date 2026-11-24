// How reactions are known on Reddit's pages: an upvote and a save, each given to a post.
// reactionWatcher.js, loaded before this, does the watching.
//
// Reddit's pages could not be opened where this was written or where the other sites
// were checked: both browsers refuse the site. So nothing here was seen.
// The current layout is read as others' published code reads it: a post is a
// `shreddit-post` element that carries its address and title as attributes, and its
// upvote control is a `button[upvote]` inside that element's own tree, with
// `aria-pressed` giving its state. How that layout marks a saved post is not known,
// so a save is noticed only on old.reddit.com, whose layout has not changed in years:
// a post is a `.thing.link` with its address in `data-permalink`, marked `saved` once
// saved, and its vote in the class of its `.midcol`.
//
// A vote on a comment is not a vote on the post, and is left alone.
//
// The record keeps copies of the post, read as others' code reads them and also
// unseen: a post of one picture says so as `post-type="image"` and gives the picture's
// address, on i.redd.it, as `content-href`; on old.reddit.com the same address is the
// thing's `data-url`. A post's text is the element in the slot `text-body`, or on
// old.reddit.com the `.usertext-body` shown under the post, where the page shows it.
// A gallery, and a video, which is streamed in pieces, are kept as their words or a link.

(() => {
  const { collapsed, parseURL } = globalThis.universalLikeButtonCommon;
  const { wordsOf } = globalThis.externalReactionText;

  const REDDIT_HOSTS = new Set(["reddit.com", "www.reddit.com", "old.reddit.com", "new.reddit.com", "np.reddit.com", "sh.reddit.com"]);

  /** The picture at an address on i.redd.it, as the record keeps it; else none. */
  function pictureAt(address) {
    const url = parseURL(address, location.href);
    return url && url.protocol === "https:" && url.hostname === "i.redd.it" ? [{ kind: "image", address: url.href }] : [];
  }

  /** The enclosing `shreddit-post` across light DOM and nested open shadow roots, stopping at comments. */
  function currentPostOf(control) {
    let node = control;
    while (node) {
      if (node.localName === "shreddit-comment") return null;
      if (node.localName === "shreddit-post") return node;
      node = node.parentElement ?? node.getRootNode()?.host ?? null;
    }
    return null;
  }

  /** Finds the first matching control in `root` or open shadow descendants, skipping comments. */
  function findControlInShadowTree(root, selector) {
    if (!root) return null;
    if (root.shadowRoot) {
      const match = findControlInShadowTree(root.shadowRoot, selector);
      if (match) return match;
    }
    for (const child of root.children ?? []) {
      if (child.localName === "shreddit-comment") continue;
      if (child.matches?.(selector)) return child;
      const match = findControlInShadowTree(child, selector);
      if (match) return match;
    }
    return null;
  }

  /** The post of the earlier layout a control is in, or null: the nearest thing, when it is a post. */
  function earlierPostOf(control) {
    const thing = control.closest(".thing");
    return thing?.matches(".link") ? thing : null;
  }

  function subject(path, title, community, scope, media, words) {
    const address = parseURL(path, "https://www.reddit.com");
    if (!address || address.protocol !== "https:" || !REDDIT_HOSTS.has(address.hostname.toLowerCase())) return null;
    if (!/\/comments\/[A-Za-z0-9]+/.test(address.pathname)) return null;
    const canonicalPath = address.pathname.endsWith("/") ? address.pathname : `${address.pathname}/`;
    const called = collapsed(title);
    // Reddit titles a post's page with the post's title and its community.
    return {
      address: `https://www.reddit.com${canonicalPath}`,
      title: called && community ? `${called} : ${collapsed(community)}` : called,
      scope,
      media,
      words,
    };
  }

  globalThis.watchExternalReactions({
    identifier: "reddit",
    // A post is counted where it is listed, in either layout, by the address its reactions are given to.
    posts: {
      selector: "shreddit-post, .thing.link",
      addressOf(post) {
        const path = post.localName === "shreddit-post" ? post.getAttribute("permalink") : post.dataset.permalink;
        return subject(path, "", "", post, [], "")?.address ?? null;
      },
    },
    gestures: [
      {
        externalReaction: "reddit-upvote",
        isControl: (element) =>
          (element.matches("button[upvote]") && Boolean(currentPostOf(element))) ||
          (element.matches(".arrow.up, .arrow.upmod") && Boolean(earlierPostOf(element))),
        controlIn: (post) =>
          (post.localName === "shreddit-post" ? findControlInShadowTree(post, "button[upvote]") : null) ??
          post.querySelector(".midcol .arrow.up, .midcol .arrow.upmod"),
        isGiven(control) {
          if (currentPostOf(control)) {
            return control.hasAttribute("aria-pressed") ? control.getAttribute("aria-pressed") === "true" : null;
          }
          const vote = earlierPostOf(control)?.querySelector(".midcol");
          if (!vote) return null;
          if (vote.classList.contains("likes")) return true;
          return vote.classList.contains("unvoted") || vote.classList.contains("dislikes") ? false : null;
        },
      },
      {
        externalReaction: "reddit-save",
        isControl: (element) => element.matches("li.save-button a") && Boolean(earlierPostOf(element)),
        controlIn: (post) => post.querySelector("li.save-button a"),
        isGiven: (control) => earlierPostOf(control)?.classList.contains("saved") ?? null,
      },
    ],
    subjectOf(control) {
      const current = currentPostOf(control);
      if (current) {
        return subject(
          current.getAttribute("permalink"),
          current.getAttribute("post-title"),
          current.getAttribute("subreddit-prefixed-name"),
          current,
          current.getAttribute("post-type") === "image" ? pictureAt(current.getAttribute("content-href")) : [],
          wordsOf(current.querySelector("[slot='text-body']")),
        );
      }
      const earlier = earlierPostOf(control);
      if (!earlier) return null;
      return subject(
        earlier.dataset.permalink,
        earlier.querySelector("a.title")?.textContent,
        earlier.dataset.subredditPrefixed,
        earlier,
        pictureAt(earlier.dataset.url),
        wordsOf(earlier.querySelector(".expando .usertext-body")),
      );
    },
  });
})();
