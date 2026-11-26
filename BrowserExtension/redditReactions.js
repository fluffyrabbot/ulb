// Reddit external-reaction adapter: watches post upvotes (`shreddit-post` and `old.reddit.com`
// `.thing.link`) and post saves (`old.reddit.com`), ignoring comment votes.
//
// Image posts on `i.redd.it` include their image URL; text posts include `[slot='text-body']`
// or `.usertext-body` text; galleries and streamed videos fall back to post text or link.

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

  /** Enclosing `.thing.link` post element on `old.reddit.com`, or null for comments. */
  function oldRedditPostOf(control) {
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
          (element.matches(".arrow.up, .arrow.upmod") && Boolean(oldRedditPostOf(element))),
        controlIn: (post) =>
          (post.localName === "shreddit-post" ? findControlInShadowTree(post, "button[upvote]") : null) ??
          post.querySelector(".midcol .arrow.up, .midcol .arrow.upmod"),
        isGiven(control) {
          if (currentPostOf(control)) {
            return control.hasAttribute("aria-pressed") ? control.getAttribute("aria-pressed") === "true" : null;
          }
          const vote = oldRedditPostOf(control)?.querySelector(".midcol");
          if (!vote) return null;
          if (vote.classList.contains("likes")) return true;
          return vote.classList.contains("unvoted") || vote.classList.contains("dislikes") ? false : null;
        },
      },
      {
        externalReaction: "reddit-save",
        isControl: (element) => element.matches("li.save-button a") && Boolean(oldRedditPostOf(element)),
        controlIn: (post) => post.querySelector("li.save-button a"),
        isGiven: (control) => oldRedditPostOf(control)?.classList.contains("saved") ?? null,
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
      const oldPost = oldRedditPostOf(control);
      if (!oldPost) return null;
      return subject(
        oldPost.dataset.permalink,
        oldPost.querySelector("a.title")?.textContent,
        oldPost.dataset.subredditPrefixed,
        oldPost,
        pictureAt(oldPost.dataset.url),
        wordsOf(oldPost.querySelector(".expando .usertext-body")),
      );
    },
  });
})();
