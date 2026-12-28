// SPDX-License-Identifier: MIT
// Reddit external-reaction adapter: watches post upvotes (`shreddit-post` and `old.reddit.com`
// `.thing.link`) and post saves (`shreddit-post` and `old.reddit.com` `.thing.link`), ignoring
// comment votes and comment saves (`shreddit-comment` and `.thing.comment`).
//
// Modern `www.reddit.com` (`shreddit-post`) Save DOM assumptions:
// - Save controls may reside in light DOM or nested open shadow roots under `shreddit-post`
//   (excluding nested `shreddit-comment` subtrees, nested crossposted `shreddit-post` subtrees,
//   `[slot='text-body']` post content, anchor navigation/login links `a[href]`, and overflow
//   menu trigger buttons), either inside `shreddit-post-overflow-menu` (e.g. `#post-overflow-save`,
//   `#post-overflow-unsave`, `[data-testid='post-overflow-save']`, `[data-action='save' | 'unsave']`,
//   `[noun='save' | 'unsave']`, `menuitem`, or `button` / `[role='menuitem']` / `li` labeled
//   Save/Unsave/Remove from saved) or as a direct save button on the post (`button[save]`,
//   `[data-testid='save-button' | 'post-save-button']`, etc.).
// - Saved state is read deterministically from: disabled/aria-disabled guards (returning `null`),
//   explicit saved attributes (`saved`, `is-saved`, `post-saved`, `is-post-saved`, `data-saved`)
//   on the control, its save wrapper, `shreddit-post-overflow-menu`, or `shreddit-post`,
//   `SAVED_LABEL` (`Remove from saved`, `Unsave`, `Saved`), `aria-checked`/`aria-pressed`, explicit
//   unsave identifiers/actions, or `SAVE_LABEL` (`Save`, `Save post`). Controls omitting readable
//   state (or unauthenticated clicks that leave state unchanged) return `null` or unchanged state
//   and do not fire.
//
// Image posts on `i.redd.it` include their image URL; text posts include `[slot='text-body']`
// or `.usertext-body` text; galleries and streamed videos fall back to post text or link.

(() => {
  const { collapsed, parseURL, registerSiteExtractor } = globalThis.universalLikeButtonCommon;
  const { wordsOf } = globalThis.externalReactionText;

  const REDDIT_HOSTS = new Set(["reddit.com", "www.reddit.com", "old.reddit.com", "new.reddit.com", "np.reddit.com", "sh.reddit.com"]);

  const SAVE_INTERACTIVE_SELECTOR = "button, [role='menuitem'], [role='menuitemcheckbox'], menuitem, [role='button']";
  const EXPLICIT_UNSAVE_SELECTOR =
    "#post-overflow-unsave, [data-testid='post-overflow-unsave'], [data-testid='unsave-button'], [action='unsave'], [data-action='unsave'], [noun='unsave']";
  const EXPLICIT_CURRENT_SAVE_SELECTOR = [
    "#post-overflow-save",
    "[data-testid='post-overflow-save']",
    "[data-testid='save-button']",
    "[data-testid='post-save-button']",
    "button[save]",
    "[role='menuitem'][save]",
    "menuitem[slot='save']",
    "[action='save']",
    "[data-action='save']",
    "[noun='save']",
    EXPLICIT_UNSAVE_SELECTOR,
  ].join(", ");
  const SAVED_STATE_ATTRIBUTES = ["saved", "is-saved", "post-saved", "is-post-saved", "data-saved"];
  const SAVE_LABEL = /^save(?:\s+post)?$/i;
  const SAVED_LABEL = /^(?:saved(?:\s+post)?|unsave(?:\s+post)?|remove\s+from\s+saved(?:\s+posts?)?)$/i;

  /** The picture at an address on i.redd.it, as the record keeps it; else none. */
  function pictureAt(address) {
    const url = parseURL(address, location.href);
    return url && url.protocol === "https:" && url.hostname === "i.redd.it" ? [{ kind: "image", address: url.href }] : [];
  }

  /** Walks upward from `element` across light DOM and open shadow boundaries, stopping at comments or after `shreddit-post`. */
  function findAncestorInPost(element, predicate) {
    let node = element;
    for (let depth = 0; node && depth < 64; depth++) {
      if (node.localName === "shreddit-comment") return null;
      if (predicate(node)) return node;
      if (node.localName === "shreddit-post") return null;
      node = node.parentElement ?? node.getRootNode()?.host ?? null;
    }
    return null;
  }

  /** The enclosing `shreddit-post` across light DOM and nested open shadow roots, stopping at comments. */
  function currentPostOf(control) {
    return findAncestorInPost(control, (node) => node.localName === "shreddit-post");
  }

  /** Finds the first matching control in `root` or open shadow descendants, skipping comments and nested posts. */
  function findControlInShadowTree(root, matches, budget = { remaining: 4096 }, depth = 0) {
    if (!root || depth >= 64 || budget.remaining <= 0) return null;
    if (root.shadowRoot) {
      const match = findControlInShadowTree(root.shadowRoot, matches, budget, depth + 1);
      if (match) return match;
    }
    for (const child of root.children ?? []) {
      if (--budget.remaining < 0) return null;
      if (child.localName === "shreddit-comment" || child.localName === "shreddit-post") continue;
      if (matches(child)) return child;
      const match = findControlInShadowTree(child, matches, budget, depth + 1);
      if (match) return match;
    }
    return null;
  }

  /** Closest enclosing `shreddit-post-overflow-menu` within the current post. */
  function overflowMenuOf(element) {
    return findAncestorInPost(element, (node) => node.localName === "shreddit-post-overflow-menu");
  }

  /** Collapsed text inside `element`, ignoring `<svg>`, `<style>`, and `<script>` subtrees. */
  function controlTextOf(element) {
    const parts = [];
    let remaining = 1024;
    const walk = (node, depth) => {
      if (depth >= 64) return;
      for (const child of node.childNodes) {
        if (--remaining < 0) return;
        if (child.nodeType === 3) {
          const chunk = collapsed(child.data.slice(0, 256));
          if (chunk) parts.push(chunk);
        } else if (child.nodeType === 1) {
          const tag = child.localName;
          if (tag === "svg" || tag === "style" || tag === "script") continue;
          walk(child, depth + 1);
        }
      }
    };
    walk(element, 0);
    return parts.join(" ");
  }

  /** Accessible labels/text of a save control. */
  function labelsOf(element) {
    return [collapsed(element.getAttribute("aria-label")), controlTextOf(element), collapsed(element.getAttribute("title"))].filter(Boolean);
  }

  /** Reads an explicit boolean saved attribute from `element`, or null if omitted. */
  function readSavedAttribute(element) {
    if (!element) return null;
    for (const name of SAVED_STATE_ATTRIBUTES) {
      if (!element.hasAttribute(name)) continue;
      const value = (element.getAttribute(name) ?? "").trim().toLowerCase();
      if (value === "" || value === "true" || value === name) return true;
      if (value === "false") return false;
    }
    return null;
  }

  function isDisabledControl(element) {
    return Boolean(
      element && (element.disabled === true || element.hasAttribute?.("disabled") || element.getAttribute?.("aria-disabled") === "true"),
    );
  }

  function hasNestedSaveControl(element) {
    return Boolean(
      findControlInShadowTree(
        element,
        (descendant) => descendant.matches?.(SAVE_INTERACTIVE_SELECTOR) || descendant.matches?.(EXPLICIT_CURRENT_SAVE_SELECTOR),
      ),
    );
  }

  function inspectPostAncestors(element) {
    let node = element;
    let post = null;
    let inTextBody = false;
    let hasAnchorAncestor = false;
    let hasExplicitAncestor = false;
    let inOverflowMenu = false;
    for (let depth = 0; node && depth < 64; depth++) {
      if (node.localName === "shreddit-comment") return null;
      if (node.getAttribute?.("slot") === "text-body") inTextBody = true;
      if (node.localName === "a" && node.hasAttribute("href")) hasAnchorAncestor = true;
      if (node.matches?.(EXPLICIT_CURRENT_SAVE_SELECTOR)) hasExplicitAncestor = true;
      if (node.localName === "shreddit-post-overflow-menu") inOverflowMenu = true;
      if (node.localName === "shreddit-post") {
        post = node;
        break;
      }
      node = node.parentElement ?? node.getRootNode()?.host ?? null;
    }
    return post ? { post, inTextBody, hasAnchorAncestor, hasExplicitAncestor, inOverflowMenu } : null;
  }

  /** Whether `element` is a `shreddit-post` Save control (button or overflow menuitem), ignoring comments and login links. */
  function isCurrentSaveControl(element) {
    const isInteractive = element.matches(SAVE_INTERACTIVE_SELECTOR);
    const isExplicit = element.matches(EXPLICIT_CURRENT_SAVE_SELECTOR);
    if (!isInteractive && !isExplicit && element.localName !== "li") return false;
    if (element.localName === "a" && element.hasAttribute("href")) return false;
    const ancestors = inspectPostAncestors(element);
    if (!ancestors || ancestors.inTextBody || ancestors.hasAnchorAncestor) return false;
    if (!isExplicit && !ancestors.hasExplicitAncestor) {
      if (element.localName === "li" && !isInteractive && !ancestors.inOverflowMenu) return false;
      if (!labelsOf(element).some((label) => SAVE_LABEL.test(label) || SAVED_LABEL.test(label))) return false;
    }
    if (findControlInShadowTree(element, (descendant) => descendant.localName === "a" && descendant.hasAttribute("href"))) {
      return false;
    }
    return !hasNestedSaveControl(element);
  }

  /** Locates the active Save control on a `shreddit-post`, falling back to a stateful overflow menu or post host if unmounted. */
  function findCurrentSaveControlIn(post) {
    return (
      findControlInShadowTree(post, isCurrentSaveControl) ??
      findControlInShadowTree(post, (element) => element.localName === "shreddit-post-overflow-menu" && readSavedAttribute(element) !== null) ??
      (readSavedAttribute(post) !== null ? post : null)
    );
  }

  /** Deterministic saved state of a `shreddit-post` save control, or null when disabled or unreadable. */
  function currentSaveState(control) {
    const post = currentPostOf(control);
    if (!post) return null;
    const overflowMenu = overflowMenuOf(control);
    const saveWrapper = findAncestorInPost(control, (node) => node.matches?.(EXPLICIT_CURRENT_SAVE_SELECTOR));
    if (isDisabledControl(control) || isDisabledControl(saveWrapper) || isDisabledControl(overflowMenu)) return null;

    const directState = readSavedAttribute(control) ?? readSavedAttribute(saveWrapper);
    if (directState !== null) return directState;

    const labels = labelsOf(control);
    if (labels.some((label) => SAVED_LABEL.test(label))) return true;

    const containerState = readSavedAttribute(overflowMenu) ?? readSavedAttribute(post);
    if (containerState !== null) return containerState;

    for (const target of [control, saveWrapper]) {
      if (!target) continue;
      for (const attribute of ["aria-checked", "aria-pressed"]) {
        if (!target.hasAttribute(attribute)) continue;
        const value = target.getAttribute(attribute);
        if (value === "true") return true;
        if (value === "false") return false;
      }
    }

    for (const target of [control, saveWrapper]) {
      if (target?.matches?.(EXPLICIT_UNSAVE_SELECTOR)) return true;
    }

    if (labels.some((label) => SAVE_LABEL.test(label))) return false;
    return null;
  }

  /** Enclosing `.thing.link` post element on `old.reddit.com`, or null for comments. */
  function oldRedditPostOf(control) {
    const thing = control.closest(".thing");
    return thing?.matches(".link") ? thing : null;
  }

  function postAddress(post) {
    if (!post) return null;
    const path = post.localName === "shreddit-post" ? post.getAttribute("permalink") : post.dataset?.permalink;
    const address = parseURL(path, "https://www.reddit.com");
    if (!address || address.protocol !== "https:" || !REDDIT_HOSTS.has(address.hostname.toLowerCase())) return null;
    if (!/\/comments\/[A-Za-z0-9]+/.test(address.pathname)) return null;
    const canonicalPath = address.pathname.endsWith("/") ? address.pathname : `${address.pathname}/`;
    return `https://www.reddit.com${canonicalPath}`;
  }

  function subject(address, title, community, scope, media, words, postedAt) {
    const called = collapsed(title);
    // Reddit titles a post's page with the post's title and its community.
    return {
      address,
      title: called && community ? `${called} : ${collapsed(community)}` : called,
      scope,
      media,
      words,
      ...(postedAt ? { postedAt } : {}),
    };
  }

  function parseTimestamp(raw) {
    if (typeof raw !== "string" || !raw.trim()) return undefined;
    const parsed = Date.parse(raw);
    return Number.isFinite(parsed) && parsed > 0 ? parsed : undefined;
  }

  const POST = "shreddit-post, .thing.link";

  function extractPost(post) {
    if (!post) return null;
    const address = postAddress(post);
    if (!address) return null;
    if (post.localName === "shreddit-post") {
      const postedAt =
        parseTimestamp(post.getAttribute("created-timestamp")) ??
        parseTimestamp(post.querySelector("time[datetime]")?.getAttribute("datetime"));
      return subject(
        address,
        post.getAttribute("post-title"),
        post.getAttribute("subreddit-prefixed-name"),
        post,
        post.getAttribute("post-type") === "image" ? pictureAt(post.getAttribute("content-href")) : [],
        wordsOf(post.querySelector("[slot='text-body']")),
        postedAt,
      );
    }
    if (post.matches?.(".thing.link")) {
      const postedAt = parseTimestamp(post.querySelector("time[datetime]")?.getAttribute("datetime"));
      return subject(
        address,
        post.querySelector("a.title")?.textContent,
        post.dataset.subredditPrefixed,
        post,
        pictureAt(post.dataset.url),
        wordsOf(post.querySelector(".expando .usertext-body")),
        postedAt,
      );
    }
    return null;
  }

  const gestures = [
    {
      externalReaction: "reddit-upvote",
      isControl: (element) =>
        (element.matches("button[upvote]") && Boolean(currentPostOf(element))) ||
        (element.matches(".arrow.up, .arrow.upmod") && Boolean(oldRedditPostOf(element))),
      controlIn: (post) =>
        !post
          ? null
          : (post.localName === "shreddit-post" ? findControlInShadowTree(post, (element) => element.matches("button[upvote]")) : null) ??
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
      isControl: (element) =>
        isCurrentSaveControl(element) || (element.matches("li.save-button a") && Boolean(oldRedditPostOf(element))),
      controlIn: (post) =>
        !post
          ? null
          : (post.localName === "shreddit-post" ? findCurrentSaveControlIn(post) : null) ?? post.querySelector("li.save-button a"),
      isGiven: (control) =>
        currentPostOf(control) ? currentSaveState(control) : (oldRedditPostOf(control)?.classList.contains("saved") ?? null),
    },
  ];

  registerSiteExtractor("reddit", { postSelector: POST, extractPost, gestures });

  globalThis.watchExternalReactions({
    identifier: "reddit",
    // A post is counted where it is listed, in either layout, by the address its reactions are given to.
    postSelector: POST,
    posts: {
      addressOf: postAddress,
      identityAttributes: ["permalink", "data-permalink"],
    },
    gestures,
    subjectIdentityOf(control) {
      const scope = currentPostOf(control) ?? oldRedditPostOf(control);
      return { scope, address: postAddress(scope) };
    },
    subjectOf: (control) => extractPost(currentPostOf(control) ?? oldRedditPostOf(control)),
  });
})();
