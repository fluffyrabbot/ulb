// How reactions are known on X's pages: a like and a bookmark, each given to a post.
// reactionWatcher.js, loaded before this, does the watching.
//
// X's pages carry no stable names for their parts, and are laid out two ways, both
// seen on 20 November 2026: signed in, with `data-testid` on each control (`like` and
// `unlike`, `bookmark` and `removeBookmark`); not signed in, with a plain button whose
// `aria-pressed` gives its state and whose icon is named, `icon-heart` for a like and
// `icon-bookmark` for a bookmark. Both are recognised. A like and a bookmark given to
// a post of Anthropic's and taken back, that day, were each recorded and withdrawn.
//
// The record keeps copies of the post: its pictures, served from pbs.twimg.com under
// `/media/`, and its videos, which play from `blob:` addresses, so the service worker
// asks X's embedding service for their files as the reaction bar does. Seen without a
// sign-in on 21 November 2026, a video's still image is itself a `/media/` picture, so a
// picture that is a video's still image is the video and is not kept apart; an emoji in
// a post's text is a picture whose `alt` is the emoji. Signed in, a mention in the
// text is an element of its own drawn inline, which does not break the line. A link's card (`/card_img/`) and
// an author's picture are not the post's. A post quoted in another is drawn inside it
// as an element that acts as a link, and its pictures are left to it.

(() => {
  const { collapsed, shortened, wordsOf } = globalThis.externalReactionText;

  /** The longest text of a post carried in the title of its record, in characters. */
  const MAXIMUM_TEXT_LENGTH = 200;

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
      controlIn: (post) => [...post.querySelectorAll(`${earlier}, button[aria-pressed]`)].find(isControl) ?? null,
      isGiven(control) {
        const name = control.getAttribute("data-testid");
        if (name === given) return true;
        if (name === notGiven) return false;
        return control.getAttribute("aria-pressed") === "true";
      },
    };
  }

  /** The path of a post's own address, `/author/status/number`, in a path that is one; else null. */
  function postPath(path) {
    return /^\/[A-Za-z0-9_]{1,15}\/status\/\d{1,20}$/.exec(path)?.[0] ?? null;
  }

  /** The path of the post this page is of, when it is the page of one post, with or without a part of it. */
  function pagePostPath() {
    return /^\/[A-Za-z0-9_]{1,15}\/status\/\d{1,20}/.exec(location.pathname)?.[0] ?? null;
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

  /**
   * What a post is called, as X titles the post's own page: its author's name, then
   * its text in quotation marks. The author is the first link to their profile that
   * says anything but their handle; without one, the handle.
   */
  function titleOfPost(post, path) {
    const handle = path.split("/")[1];
    let author = collapsed(post.querySelector("[data-testid='User-Name'] a")?.textContent);
    if (!author) {
      for (const link of post.querySelectorAll(`a[href='/${handle}' i]`)) {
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

  /** An address without its query, for telling whether two name the same file. */
  function withoutQuery(address) {
    try {
      const url = new URL(address);
      return url.origin + url.pathname;
    } catch {
      return null;
    }
  }

  /**
   * The pictures and videos a post shows, in the order it shows them, described as the
   * reaction bar describes them for the service worker. Those of a post quoted in it,
   * or of another post laid out inside it, are left out.
   */
  function mediaOfPost(post, number) {
    const own = (element) => element.closest("article") === post && !element.parentElement?.closest("div[role='link']");
    const elements = [...post.querySelectorAll("video, img")].filter(own);
    const stills = new Set(
      elements.filter((element) => element instanceof HTMLVideoElement && element.poster).map((video) => withoutQuery(video.poster)),
    );
    const media = [];
    for (const element of elements) {
      if (element instanceof HTMLVideoElement) {
        media.push({
          kind: "video",
          source: element.currentSrc || element.src || element.querySelector("source")?.src || "",
          poster: element.poster || "",
          post: number,
        });
        continue;
      }
      const address = element.currentSrc || element.src;
      if (!/^https:\/\/pbs\.twimg\.com\/media\//.test(address) || stills.has(withoutQuery(address))) continue;
      if (!media.some((each) => each.address === address)) media.push({ kind: "image", address });
    }
    return media;
  }

  globalThis.watchExternalReactions({
    gestures: [
      gesture({ externalReaction: "x-like", notGiven: "like", given: "unlike", icon: "#icon-heart", label: /\bLiked?$/, key: "l" }),
      gesture({
        externalReaction: "x-bookmark",
        notGiven: "bookmark",
        given: "removeBookmark",
        icon: "#icon-bookmark",
        label: /\bBookmark(ed)?$/,
        key: "b",
      }),
    ],
    subjectOf(control) {
      const post = control.closest("article");
      const path = post ? pathOfPost(post) : pagePostPath();
      if (!path) return null;
      return {
        address: `https://x.com${path}`,
        // A post shown alone, outside any list, is the one the page is titled for.
        title: post ? titleOfPost(post, path) : collapsed(document.title.replace(/ \/ X$/, "")),
        scope: post,
        media: post ? mediaOfPost(post, path.split("/")[3]) : [],
        words: post ? wordsOf(textOf(post)) : "",
      };
    },
    // X's keys act on the post that has the keyboard's attention: L likes it, B bookmarks it.
    keyScope: () => document.activeElement?.closest?.("article"),
  });
})();
