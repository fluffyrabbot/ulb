// SPDX-License-Identifier: MIT
// X external-reaction adapter: watches post likes and bookmarks via `reactionWatcher.js`.
//
// Supports both `data-testid` controls (`like`/`unlike`, `bookmark`/`removeBookmark`) and
// `button[aria-pressed]` controls identified by `#icon-heart` / `#icon-bookmark` or English
// `aria-label`. Collects own post images (`pbs.twimg.com/media/`) and video descriptors
// while excluding video poster stills, link cards, avatars, and quoted-post media.

(() => {
  const { matchingElements, MAXIMUM_COPY_COUNT, MAXIMUM_TEXT_LENGTH, collapsed, shortened, withoutQuery } = globalThis.universalLikeButtonCommon;
  const { wordsOf } = globalThis.externalReactionText;
  const { isXMediaImage, pathOfPost, pagePostPath, videoDescriptor } = globalThis.xDom;

  const POST = "article";

  /**
   * A gesture on X: the names the earlier layout gives its control when the reaction is
   * not given and when it is, how the control's icon is named, what the control says in
   * English, and the key X gives the gesture.
   */
  function gesture({ externalReaction, notGiven, given, icon, label, key }) {
    const earlier = `[data-testid='${notGiven}'], [data-testid='${given}']`;
    function isControl(element) {
      if (element.matches(earlier)) return true;
      if (!element.matches("button[aria-pressed]")) return false;
      if (element.querySelector(`use[href^='${icon}']`)) return true;
      // Without the icon's name, the control is known by what it says in English.
      return label.test(element.getAttribute("aria-label") ?? "");
    }
    return {
      externalReaction,
      key,
      isControl,
      controlIn: (post) => (post ? (matchingElements(post, `${earlier}, button[aria-pressed]`).find(isControl) ?? null) : null),
      isGiven(control) {
        const name = control.getAttribute("data-testid");
        if (name === given) return true;
        if (name === notGiven) return false;
        return control.getAttribute("aria-pressed") === "true";
      },
    };
  }

  /**
   * What a post is called, as X titles the post's own page: its author's name, then
   * its text in quotation marks. The author is the first link to their profile that
   * says anything but their handle; without one, the handle.
   */
  function titleOfPost(post, path) {
    const handle = path.split("/")[1];
    let author = collapsed(post.querySelector("[data-testid='User-Name'] a")?.textContent);
    if (!author) {
      for (const link of matchingElements(post, `a[href='/${handle}' i]`)) {
        const text = collapsed(link.textContent);
        if (text && !text.startsWith("@")) {
          author = text;
          break;
        }
      }
    }
    author ||= `@${handle}`;
    const text = collapsed(textOf(post)?.textContent);
    return text ? `${author} on X: "${shortened(text, MAXIMUM_TEXT_LENGTH)}"` : `${author} on X`;
  }

  /** The element a post's text is in. */
  function textOf(post) {
    return post.querySelector("[data-testid='tweetText']") ?? post.querySelector("[lang]");
  }

  /**
   * The pictures and videos a post shows, in the order it shows them, described as the
   * reaction bar describes them for the service worker. Those of a post quoted in it,
   * or of another post laid out inside it, are left out.
   */
  function mediaOfPost(post, number) {
    const own = (element) => element.closest("article") === post && !element.parentElement?.closest("div[role='link']");
    const elements = matchingElements(post, "video, img").filter(own);
    const stills = new Set(
      elements.filter((element) => element instanceof HTMLVideoElement && element.poster).map((video) => withoutQuery(video.poster)),
    );
    const media = [];
    for (const element of elements) {
      if (media.length >= MAXIMUM_COPY_COUNT) break;
      if (element instanceof HTMLVideoElement) {
        media.push(videoDescriptor(element, number));
        continue;
      }
      const address = element.currentSrc || element.src;
      if (!isXMediaImage(address) || stills.has(withoutQuery(address))) continue;
      if (!media.some((each) => each.address === address)) media.push({ kind: "image", address });
    }
    return media;
  }

  function postAddress(path) {
    return path ? `https://x.com${path}` : null;
  }

  const X_SNOWFLAKE_EPOCH_MS = 1_288_834_974_657;

  function postedAtOfPost(post, statusId) {
    const raw = post?.querySelector?.("time[datetime]")?.getAttribute("datetime");
    if (raw) {
      const parsed = Date.parse(raw);
      if (Number.isFinite(parsed) && parsed > 0) return parsed;
    }
    if (typeof statusId === "string" && /^\d{1,20}$/.test(statusId)) {
      try {
        const ms = Number(BigInt(statusId) >> 22n);
        if (ms >= 86_400_000) return X_SNOWFLAKE_EPOCH_MS + ms;
      } catch {
        // Ignore malformed status identifiers.
      }
    }
    return undefined;
  }

  function extractPost(post) {
    const path = post ? pathOfPost(post) : pagePostPath();
    const address = postAddress(path);
    if (!address) return null;
    const statusId = path.split("/")[3];
    const postedAt = postedAtOfPost(post, statusId);
    return {
      address,
      // A post shown alone, outside any list, is the one the page is titled for.
      title: post ? titleOfPost(post, path) : collapsed(document.title.replace(/ \/ X$/, "")),
      scope: post ?? null,
      media: post ? mediaOfPost(post, statusId) : [],
      words: post ? wordsOf(textOf(post)) : "",
      ...(postedAt ? { postedAt } : {}),
    };
  }

  const gestures = [
    gesture({ externalReaction: "x-like", notGiven: "like", given: "unlike", icon: "#icon-heart", label: /\bLiked?$/, key: "l" }),
    gesture({
      externalReaction: "x-bookmark",
      notGiven: "bookmark",
      given: "removeBookmark",
      icon: "#icon-bookmark",
      label: /\bBookmark(ed)?$/,
      key: "b",
    }),
  ];

  (globalThis.universalLikeButtonSiteExtractors ??= {}).x = {
    identifier: "x",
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
    identifier: "x",
    // Each post in a list, and the one a post's page is of, is an `article`.
    postSelector: POST,
    posts: {
      addressOf: (post) => postAddress(pathOfPost(post)),
      identityAttributes: ["href"],
    },
    gestures,
    subjectIdentityOf(control) {
      const scope = control.closest(POST);
      return { scope, address: postAddress(scope ? pathOfPost(scope) : pagePostPath()) };
    },
    subjectOf: (control) => extractPost(control.closest(POST)),
    // X's keys act on the post that has the keyboard's attention: L likes it, B bookmarks it.
    keyScope: () => document.activeElement?.closest?.(POST),
  });
})();
