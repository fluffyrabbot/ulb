// Likes given on X's pages. While the person has turned the record of them on, in the
// application, this notices a like they give or take back with X's own control and
// reports it to the service worker, which has the application record it or withdraw
// its record.
//
// The setting is the application's. The service worker stores what the application
// last said of it, which is what this reads; when a page is opened or shown again,
// this has the service worker ask the application, so a record turned on or off in the
// application's settings takes effect on coming back to the page.
//
// It only watches: it adds nothing to the page, and neither cancels nor stops any
// event. A like counts when the person's own click or key press is followed by the
// control changing over, so nothing is reported for a control X did not change (as
// for someone not signed in), for a click the page's own script made, or for a post
// that was liked before this page showed it. It never runs in a private window.
//
// X's pages carry no stable names for their parts, and have been laid out two ways:
// with `data-testid` on each control, and, as seen on 20 November 2026, with a plain
// button whose `aria-pressed` gives its state and whose icon is named `icon-heart`.
// Both are recognised. When X changes its pages again, likes go unnoticed until this
// is brought up to date; nothing false is recorded meanwhile.
//
// The browser runs this as a classic script, so it may not import; the message types
// and the setting's key are those named in protocol.js.

(() => {
  const api = globalThis.browser ?? globalThis.chrome;
  if (api.extension?.inIncognitoContext) return;

  const EXTERNAL_REACTION_MESSAGE_TYPE = "external-reaction";
  const EXTERNAL_REACTIONS_SETTING_KEY = "externalReactions";
  const RECORDED_CHECK_MESSAGE_TYPE = "external-reactions-recorded-check";
  const EXTERNAL_REACTION = "x-like";

  /** How long after the person's click or key press the control is read again, in milliseconds. */
  const SETTLE_DELAY = 1000;
  /** The longest text of a post carried in the title of its record, in characters. */
  const MAXIMUM_TEXT_LENGTH = 200;

  /** Whether the application was last heard to record likes. Nothing is looked at until it was. */
  let isRecorded = false;

  function readSetting(setting) {
    isRecorded = setting?.[EXTERNAL_REACTION] === true;
  }

  try {
    api.storage.local.get(EXTERNAL_REACTIONS_SETTING_KEY).then(
      (stored) => readSetting(stored[EXTERNAL_REACTIONS_SETTING_KEY]),
      () => {},
    );
    api.storage.onChanged.addListener((changes, area) => {
      if (area === "local" && EXTERNAL_REACTIONS_SETTING_KEY in changes) {
        readSetting(changes[EXTERNAL_REACTIONS_SETTING_KEY].newValue);
      }
    });
  } catch {
    // The extension was reloaded or removed since this page was opened.
    return;
  }

  /** Has the service worker ask the application what is recorded. It says nothing of the page. */
  function askWhatIsRecorded() {
    try {
      api.runtime.sendMessage({ type: RECORDED_CHECK_MESSAGE_TYPE }).catch(() => {});
    } catch {
      // The extension was reloaded or removed since this page was opened.
    }
  }

  askWhatIsRecorded();
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") askWhatIsRecorded();
  });

  /** Whether an element is X's control for liking a post, in either state. */
  function isLikeControl(element) {
    if (!(element instanceof Element)) return false;
    if (element.matches("[data-testid='like'], [data-testid='unlike']")) return true;
    if (!element.matches("button[aria-pressed]")) return false;
    if (element.querySelector("use[href^='#icon-heart']")) return true;
    // Without the icon's name, the control is known by what it says in English.
    return /\bLiked?$/.test(element.getAttribute("aria-label") ?? "");
  }

  /** The like control inside a post, or null. */
  function likeControlIn(post) {
    const candidates = post.querySelectorAll("[data-testid='like'], [data-testid='unlike'], button[aria-pressed]");
    return [...candidates].find(isLikeControl) ?? null;
  }

  /** Whether a like control shows the post as liked. */
  function isGiven(control) {
    const name = control.getAttribute("data-testid");
    if (name === "unlike") return true;
    if (name === "like") return false;
    return control.getAttribute("aria-pressed") === "true";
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

  function collapsed(text) {
    return (text ?? "").replace(/\s+/g, " ").trim();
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
    if (!text) return `${author} on X`;
    const shown = text.length > MAXIMUM_TEXT_LENGTH ? `${text.slice(0, MAXIMUM_TEXT_LENGTH - 1).trimEnd()}…` : text;
    return `${author} on X: "${shown}"`;
  }

  function report(message) {
    try {
      api.runtime.sendMessage(message).catch(() => {});
    } catch {
      // The extension was reloaded or removed since this page was opened.
    }
  }

  /**
   * Follows a click or key press the person made on a post's like control: reads the
   * control again once X has had time to change it, and reports the like when the
   * control has changed over. What the post is, is read now, while the page still
   * shows it as it was acted on.
   */
  function follow(control) {
    const post = control.closest("article");
    const path = post ? pathOfPost(post) : pagePostPath();
    if (!path) return;
    const wasGiven = isGiven(control);
    const message = {
      type: EXTERNAL_REACTION_MESSAGE_TYPE,
      externalReaction: EXTERNAL_REACTION,
      address: `https://x.com${path}`,
      // A post shown alone, outside any list, is the one the page is titled for.
      title: post ? titleOfPost(post, path) : collapsed(document.title.replace(/ \/ X$/, "")),
    };
    setTimeout(() => {
      if (!isRecorded) return;
      // X may put another element in the control's place when it changes over.
      const now = control.isConnected ? control : post?.isConnected ? likeControlIn(post) : null;
      if (!now || isGiven(now) === wasGiven) return;
      report({ ...message, given: !wasGiven });
    }, SETTLE_DELAY);
  }

  // Passive, and in the capture phase so the control is read before X changes it.
  window.addEventListener(
    "click",
    (event) => {
      if (!isRecorded || !event.isTrusted) return;
      const control = event.composedPath().find(isLikeControl);
      if (control) follow(control);
    },
    { capture: true, passive: true },
  );

  // X likes the post that has the keyboard's attention when L is pressed.
  window.addEventListener(
    "keydown",
    (event) => {
      if (!isRecorded || !event.isTrusted || event.repeat) return;
      if (event.key !== "l" || event.ctrlKey || event.metaKey || event.altKey) return;
      const target = event.target;
      if (!(target instanceof Element) || target.closest("input, textarea, select") || target.isContentEditable) return;
      const post = document.activeElement?.closest?.("article");
      const control = post ? likeControlIn(post) : null;
      if (control) follow(control);
    },
    { capture: true, passive: true },
  );
})();
