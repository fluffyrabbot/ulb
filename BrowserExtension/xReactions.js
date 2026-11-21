// How reactions are known on X's pages: a like and a bookmark, each given to a post.
// reactionWatcher.js, loaded before this, does the watching.
//
// X's pages carry no stable names for their parts, and are laid out two ways, both
// seen on 20 November 2026: signed in, with `data-testid` on each control (`like` and
// `unlike`, `bookmark` and `removeBookmark`); not signed in, with a plain button whose
// `aria-pressed` gives its state and whose icon is named, `icon-heart` for a like and
// `icon-bookmark` for a bookmark. Both are recognised. A like and a bookmark given to
// a post of Anthropic's and taken back, that day, were each recorded and withdrawn.

(() => {
  const { collapsed, shortened } = globalThis.externalReactionText;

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
    const text = collapsed((post.querySelector("[data-testid='tweetText']") ?? post.querySelector("[lang]"))?.textContent);
    return text ? `${author} on X: "${shortened(text, MAXIMUM_TEXT_LENGTH)}"` : `${author} on X`;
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
      };
    },
    // X's keys act on the post that has the keyboard's attention: L likes it, B bookmarks it.
    keyScope: () => document.activeElement?.closest?.("article"),
  });
})();
