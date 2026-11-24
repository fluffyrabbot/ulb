// What notices a reaction given on a site's pages with the site's own control: a like,
// a save, an upvote, a star. Unless the person has turned its record off, in the
// application, a reaction they give or take back is reported to the service worker,
// which has the application record it or withdraw its record.
//
// This is the part every site shares. A site's own script, loaded after this one into
// the same pages, says how that site's controls are known, how each says whether the
// reaction is given, and what a control's reaction is given to; `watchExternalReactions`
// does the rest.
//
// The setting is the application's. The service worker stores what the application
// last said of it, which is what this reads; when a page is opened or shown again,
// this has the service worker ask the application, so a record turned on or off in the
// application's settings takes effect on coming back to the page. Until the
// application has been heard from, nothing is looked at.
//
// It only watches: it adds nothing to the page, and neither cancels nor stops any
// event. A reaction counts when the person's own click or key press is followed by
// the control changing over, so nothing is reported for a control the site did not
// change (as for someone not signed in), for a click the page's own script made, or
// for a thing reacted to before this page showed it. Where a control's state cannot
// be told, nothing is reported. It never runs in a private window.
//
// When a site changes its pages, reactions go unnoticed there until its script is
// brought up to date; nothing false is recorded meanwhile.
//
// Apart from the record, and only once the person has turned it on in the application,
// it counts the posts they see on a site whose script says what a post is, for the
// rate of reactions given to them. A post is seen once at least half of it, or half the
// window's height of a tall one, has been on the screen for a second in a page that is
// shown. Its address goes to the service worker, which counts each post once a day and
// sends the application the count alone; each reaction given or taken back goes too.
//
// The browser runs this as a classic script, so it may not import; the message types
// and the setting's key are those named in protocol.js.

(() => {
  const api = globalThis.browser ?? globalThis.chrome;

  const EXTERNAL_REACTION_MESSAGE_TYPE = "external-reaction";
  const EXTERNAL_REACTIONS_SETTING_KEY = "externalReactions";
  const RECORDED_CHECK_MESSAGE_TYPE = "external-reactions-recorded-check";
  const POSTS_SEEN_SETTING_KEY = "countsPostsSeen";
  const POSTS_SEEN_MESSAGE_TYPE = "posts-seen";
  const REACTION_COUNTED_MESSAGE_TYPE = "reaction-counted";

  /** How long a post must stay on the screen to count as seen, in milliseconds. */
  const SEEN_DWELL = 1000;
  /** How long the addresses of posts seen are gathered before they go to the service worker, in milliseconds. */
  const SEEN_GATHERING = 2000;
  /** Minimum interval between visibility-triggered recording checks, in milliseconds. */
  const VISIBILITY_CHECK_INTERVAL_MS = 30_000;
  /** The most addresses of posts one message carries, as protocol.js names it. */
  const MAXIMUM_SEEN_ADDRESSES = 200;

  /** How long after the person's click or key press the control is read again, in milliseconds, unless a site says. */
  const SETTLE_DELAY = 1000;
  /** Quiet window after a qualifying DOM mutation before reporting an observed change, in milliseconds. */
  const SETTLE_QUIET_MS = 120;
  /** Cap per-page counted post addresses so infinite-scroll feeds keep bounded memory. */
  const MAXIMUM_COUNTED_ADDRESSES = 5000;
  /** Leaf tags that cannot contain post containers in subtree scans. */
  const LEAF_TAGS = new Set([
    "SVG", "PATH", "USE", "IMG", "PICTURE", "VIDEO", "AUDIO", "SOURCE", "SPAN", "P", "TIME", "A",
    "BUTTON", "INPUT", "TEXTAREA", "SELECT", "OPTION", "LABEL", "STYLE", "SCRIPT", "LINK", "META",
    "BR", "HR", "CANVAS", "IFRAME", "STRONG", "EM", "SMALL", "CODE", "PRE",
  ]);

  /** Text with every run of blank space made one space, and none at its ends. */
  function collapsed(text) {
    return (text ?? "").replace(/\s+/g, " ").trim();
  }

  /** The most pictures and videos one record keeps, as protocol.js names it. */
  const MAXIMUM_COPY_COUNT = 4;

  /**
   * The words an element shows, as its text and line breaks say them, with an emoji a
   * page draws as a picture given as the character it stands for. An element begins a
   * line of its own where the page draws it as a block, and a paragraph ends after one
   * drawn as a block that is a `p`; one drawn inline, as X draws a mention, does not
   * break the line, nor does anything in it, which a browser draws as blocks inside an
   * element drawn `inline-flex`. What the page does not draw is left out. A run of
   * blank lines is one, and there is no blank space at the ends.
   */
  function wordsOf(element) {
    if (!element) return "";
    let words = "";
    const walk = (node, isInline) => {
      for (const child of node.childNodes) {
        if (child.nodeType === Node.TEXT_NODE) words += child.data;
        else if (child instanceof HTMLBRElement) words += "\n";
        else if (child instanceof HTMLImageElement) words += child.alt ?? "";
        else if (child instanceof Element) {
          const display = getComputedStyle(child).display;
          if (display === "none") continue;
          const isDrawnInline = display.startsWith("inline");
          const isLine = !isInline && !isDrawnInline && display !== "contents";
          if (isLine && words && !words.endsWith("\n")) words += "\n";
          walk(child, isInline || isDrawnInline);
          if (isLine && child.localName === "p") words += "\n\n";
          else if (isLine && !words.endsWith("\n")) words += "\n";
        }
      }
    };
    walk(element, false);
    return words
      .replace(/[ \t\u00a0]+\n/g, "\n")
      .replace(/\n{3,}/g, "\n\n")
      .trim();
  }

  /** Text cut to a length, with a mark that more followed. */
  function shortened(text, length) {
    return text.length > length ? `${text.slice(0, length - 1).trimEnd()}…` : text;
  }

  /**
   * Watches a site's pages. `site` holds:
   *
   * - `gestures`: the gestures watched, each with `externalReaction`, the identifier it
   *   is reported as; `isControl(element)`, whether an element is the gesture's control,
   *   in either state; `isGiven(control)`, whether the control shows the reaction as
   *   given, or null when that cannot be told; `controlIn(scope)`, the gesture's control
   *   within what a subject was read from, for a site that puts another element in the
   *   control's place when it changes over, and for a key; and `key`, the key the site
   *   gives the gesture, if it gives one.
   * - `subjectOf(control)`: what the control's reaction is given to, as `address`, its
   *   own address in full; `title`, what it is called; `scope`, the element it was read
   *   from, if any; `media`, the pictures and videos it shows, each with its `kind`
   *   (`image` or `video`) and how the service worker finds its file (an image's
   *   `address`; on X, a video's `source`, `poster` and `post`); and `words`, the words
   *   of a post. The record keeps copies of these. Null when the control is of nothing
   *   with an address.
   * - `keyScope()`: the thing the keyboard is on, for a site with keys.
   * - `settleDelay`: how long the site takes to change a control over, if longer than most.
   * - `identifier`: the application's name for the site, as a count names it.
   * - `posts`, for a site whose posts are counted when seen: `selector`, which matches
   *   each post's element in the page's own tree, and `addressOf(post)`, the post's own
   *   address in full, the one its reactions are given to, or null.
   */
  function watchExternalReactions(site) {
    if (api.extension?.inIncognitoContext) return;
    const isLive = () => Boolean(api.runtime?.id);
    const existing = globalThis.__ulbReactionWatcher;
    if (existing?.isLive()) return;
    existing?.dispose();
    if (!isLive()) return;

    let disposed = false;

    /** The external reactions the application was last heard to record. Nothing is looked at until it was heard. */
    let recorded = new Set();
    /** Whether the application was last heard to count the posts seen and the reactions given to them. */
    let counting = false;

    function readSetting(setting) {
      recorded = new Set(
        site.gestures.map((gesture) => gesture.externalReaction).filter((identifier) => setting?.[identifier] === true),
      );
    }

    function readCounting(stored) {
      counting = stored === true && Boolean(site.identifier);
      if (counting && !disposed) seenCounter.start();
      else seenCounter.stop();
    }

    function isRecorded(gesture) {
      return recorded.has(gesture.externalReaction);
    }

    /** Whether anything is looked at: a record, or the count. */
    function isWatching() {
      return !disposed && (recorded.size > 0 || counting);
    }

    let onStorageChanged = null;
    let onVisibilityChange = null;
    let onClick = null;
    let onKeyDown = null;
    const activeFollowCleanups = new Set();
    const handle = { isLive, dispose };

    function dispose() {
      if (disposed) return;
      disposed = true;
      for (const cleanup of [...activeFollowCleanups]) cleanup();
      activeFollowCleanups.clear();
      if (onStorageChanged) {
        try {
          api.storage.onChanged.removeListener(onStorageChanged);
        } catch {
          // The extension context is already gone.
        }
      }
      if (onVisibilityChange) document.removeEventListener("visibilitychange", onVisibilityChange);
      if (onClick) window.removeEventListener("click", onClick, { capture: true });
      if (onKeyDown) window.removeEventListener("keydown", onKeyDown, { capture: true });
      seenCounter.dispose();
      if (globalThis.__ulbReactionWatcher === handle) delete globalThis.__ulbReactionWatcher;
    }

    function ensureLive() {
      if (disposed || !isLive()) {
        dispose();
        return false;
      }
      return true;
    }

    const seenCounter = countsPostsSeen(site, report, ensureLive);

    onStorageChanged = (changes, area) => {
      if (!ensureLive() || area !== "local") return;
      if (EXTERNAL_REACTIONS_SETTING_KEY in changes) readSetting(changes[EXTERNAL_REACTIONS_SETTING_KEY].newValue);
      if (POSTS_SEEN_SETTING_KEY in changes) readCounting(changes[POSTS_SEEN_SETTING_KEY].newValue);
    };

    try {
      api.storage.local.get([EXTERNAL_REACTIONS_SETTING_KEY, POSTS_SEEN_SETTING_KEY]).then(
        (stored) => {
          if (!ensureLive()) return;
          readSetting(stored[EXTERNAL_REACTIONS_SETTING_KEY]);
          readCounting(stored[POSTS_SEEN_SETTING_KEY]);
        },
        () => {},
      );
      api.storage.onChanged.addListener(onStorageChanged);
    } catch {
      // The extension was reloaded or removed since this page was opened.
      dispose();
      return;
    }

    /** Has the service worker ask the application what is recorded. It says nothing of the page. */
    function askWhatIsRecorded() {
      if (!ensureLive()) return;
      try {
        api.runtime.sendMessage({ type: RECORDED_CHECK_MESSAGE_TYPE }).catch(() => {});
      } catch {
        // The extension was reloaded or removed since this page was opened.
        dispose();
      }
    }

    function report(message) {
      if (!ensureLive()) return;
      try {
        api.runtime.sendMessage(message).catch(() => {});
      } catch {
        // The extension was reloaded or removed since this page was opened.
        dispose();
      }
    }

    askWhatIsRecorded();
    let lastVisibilityCheckAt = 0;
    onVisibilityChange = () => {
      if (!ensureLive()) return;
      if (document.visibilityState === "visible") {
        const now = Date.now();
        if (now - lastVisibilityCheckAt < VISIBILITY_CHECK_INTERVAL_MS) return;
        lastVisibilityCheckAt = now;
        askWhatIsRecorded();
      }
    };
    document.addEventListener("visibilitychange", onVisibilityChange);

    /** What a site's own reading gives, or null when the page is not laid out as the reading expects. */
    function read(reading) {
      try {
        return reading() ?? null;
      } catch {
        return null;
      }
    }

    /**
     * Follows a click or key press the person made on a gesture's control: watches the
     * surrounding scope for DOM transitions (debounced quietly once flipped) with a fallback
     * deadline, verifies post identity on SPAs, and reports when the control changed over.
     */
    function follow(control, gesture) {
      const subject = read(() => site.subjectOf(control, gesture));
      if (!subject?.address) return;
      const wasGiven = read(() => gesture.isGiven(control));
      if (wasGiven === null) return;
      const message = {
        type: EXTERNAL_REACTION_MESSAGE_TYPE,
        externalReaction: gesture.externalReaction,
        address: subject.address,
        title: subject.title,
      };
      if (Array.isArray(subject.media) && subject.media.length > 0) message.media = subject.media.slice(0, MAXIMUM_COPY_COUNT);
      if (subject.words) message.words = subject.words;

      const maxWait = site.settleDelay ?? SETTLE_DELAY;
      let done = false;
      let quietTimer = null;
      let fallbackTimer = null;
      let observer = null;

      function resolveControl() {
        if (control.isConnected) return control;
        if (subject.scope?.isConnected) return read(() => gesture.controlIn?.(subject.scope));
        return null;
      }

      function cleanup() {
        if (done) return;
        done = true;
        clearTimeout(quietTimer);
        clearTimeout(fallbackTimer);
        quietTimer = null;
        fallbackTimer = null;
        observer?.disconnect();
        observer = null;
        activeFollowCleanups.delete(cleanup);
      }

      function verify(isFinal) {
        if (done || !ensureLive()) {
          cleanup();
          return;
        }
        if (!isRecorded(gesture) && !counting) {
          cleanup();
          return;
        }
        const now = resolveControl();
        if (!now) {
          if (isFinal) cleanup();
          return;
        }
        // Guard against SPA navigation or virtual-list node recycling to a different post.
        const currentSubject = read(() => site.subjectOf(now, gesture));
        if (currentSubject?.address !== subject.address) {
          cleanup();
          return;
        }
        const isGiven = read(() => gesture.isGiven(now));
        if (isGiven === null || isGiven === wasGiven) {
          if (isFinal) cleanup();
          return;
        }
        cleanup();
        if (counting) {
          report({ type: REACTION_COUNTED_MESSAGE_TYPE, externalReaction: gesture.externalReaction, address: subject.address, given: isGiven });
        }
        if (isRecorded(gesture)) report({ ...message, given: isGiven });
      }

      function checkTransition() {
        if (done || !ensureLive()) {
          cleanup();
          return;
        }
        const now = resolveControl();
        const isGiven = now ? read(() => gesture.isGiven(now)) : null;
        if (isGiven !== null && isGiven !== wasGiven) {
          clearTimeout(quietTimer);
          quietTimer = setTimeout(() => verify(false), SETTLE_QUIET_MS);
        } else {
          clearTimeout(quietTimer);
          quietTimer = null;
        }
      }

      const roots = new Set();
      if (subject.scope instanceof Node) roots.add(subject.scope);
      if (control.getRootNode() !== document) roots.add(control.parentNode ?? control);
      if (!subject.scope) roots.add(control.closest?.(".starring-container") ?? control.parentElement ?? control);
      if (roots.size > 0 && typeof MutationObserver === "function") {
        observer = new MutationObserver(checkTransition);
        for (const root of roots) {
          observer.observe(root, { attributes: true, childList: true, subtree: true, characterData: true });
        }
      }

      activeFollowCleanups.add(cleanup);
      fallbackTimer = setTimeout(() => verify(true), maxWait);
    }

    // Passive, and in the capture phase so the control is read before the site changes it.
    onClick = (event) => {
      if (!ensureLive() || !isWatching() || !event.isTrusted) return;
      // The path runs through every tree the click passed, a component's own included.
      for (const element of event.composedPath()) {
        if (!(element instanceof Element)) continue;
        const gesture = site.gestures.find((each) => (counting || isRecorded(each)) && read(() => each.isControl(element)));
        if (!gesture) continue;
        follow(element, gesture);
        return;
      }
    };
    window.addEventListener("click", onClick, { capture: true, passive: true });

    // A site may give a gesture a key, which acts on the thing that has the keyboard's attention.
    if (site.gestures.some((gesture) => gesture.key)) {
      onKeyDown = (event) => {
        if (!ensureLive() || !isWatching() || !event.isTrusted || event.repeat) return;
        if (event.ctrlKey || event.metaKey || event.altKey) return;
        const gesture = site.gestures.find((each) => each.key === event.key && (counting || isRecorded(each)));
        if (!gesture) return;
        const target = event.target;
        if (!(target instanceof Element) || target.closest("input, textarea, select") || target.isContentEditable) return;
        const scope = read(() => site.keyScope?.());
        const control = scope ? read(() => gesture.controlIn?.(scope)) : null;
        if (control) follow(control, gesture);
      };
      window.addEventListener("keydown", onKeyDown, { capture: true, passive: true });
    }

    globalThis.__ulbReactionWatcher = handle;
  }

  /**
   * The count of a site's posts seen, which does nothing until started. It notices
   * each post as the page adds it, follows how much of it is on the screen, and once
   * one has been seen gathers its address for the service worker, once for the page.
   * A site with no `posts` has nothing counted.
   */
  function countsPostsSeen(site, report, ensureLive) {
    const posts = site.posts;
    if (!posts || typeof IntersectionObserver !== "function") return { start() {}, stop() {}, dispose() {} };
    /** The posts on the screen enough to be seen, each with the timer that counts it. */
    const onScreen = new Map();
    /** The addresses this page has gathered, and those not yet sent. */
    const counted = new Set();
    let gathered = [];
    let gatheringTimer = null;
    let intersections = null;
    let additions = null;
    const pendingAdded = new Set();
    const pendingRemoved = new Set();
    let flushHandle = null;
    let usesIdleCallback = false;

    function cancelScheduledFlush() {
      if (flushHandle === null) return;
      if (usesIdleCallback && typeof cancelIdleCallback === "function") cancelIdleCallback(flushHandle);
      else if (typeof cancelAnimationFrame === "function") cancelAnimationFrame(flushHandle);
      else clearTimeout(flushHandle);
      flushHandle = null;
    }

    function send() {
      clearTimeout(gatheringTimer);
      gatheringTimer = null;
      if (!ensureLive()) return;
      while (gathered.length > 0) {
        report({ type: POSTS_SEEN_MESSAGE_TYPE, site: site.identifier, addresses: gathered.slice(0, MAXIMUM_SEEN_ADDRESSES) });
        gathered = gathered.slice(MAXIMUM_SEEN_ADDRESSES);
      }
    }

    function gather(post) {
      onScreen.delete(post);
      intersections?.unobserve(post);
      if (!ensureLive() || !post.isConnected) return;
      let address = null;
      try {
        address = posts.addressOf(post) ?? null;
      } catch {
        address = null;
      }
      if (!address || counted.has(address)) return;
      if (counted.size >= MAXIMUM_COUNTED_ADDRESSES) {
        counted.delete(counted.values().next().value);
      }
      counted.add(address);
      gathered.push(address);
      gatheringTimer ??= setTimeout(send, SEEN_GATHERING);
    }

    function startTimer(post) {
      if (document.visibilityState !== "visible") return null;
      return setTimeout(() => gather(post), SEEN_DWELL);
    }

    /** Whether enough of a post is on the screen for it to be seen. */
    function isSeen(entry) {
      if (!entry.isIntersecting) return false;
      const viewportHeight = entry.rootBounds?.height || window.innerHeight;
      return entry.intersectionRatio >= 0.5 || entry.intersectionRect.height >= viewportHeight / 2;
    }

    /** The posts an added or removed node is or holds. */
    function postsIn(node) {
      if (!(node instanceof Element)) return [];
      const selfMatches = node.matches(posts.selector);
      if (node.childElementCount === 0 || LEAF_TAGS.has(node.tagName.toUpperCase())) {
        return selfMatches ? [node] : [];
      }
      const inside = node.querySelectorAll(posts.selector);
      return selfMatches ? [node, ...inside] : [...inside];
    }

    function observe(node) {
      for (const post of postsIn(node)) intersections.observe(post);
    }

    /** Stops following posts the page took away, so a long list does not keep them all. */
    function forget(node) {
      for (const post of postsIn(node)) {
        if (post.isConnected) continue;
        intersections.unobserve(post);
        clearTimeout(onScreen.get(post));
        onScreen.delete(post);
      }
    }

    function flushMutations() {
      flushHandle = null;
      if (!ensureLive() || !intersections) {
        pendingAdded.clear();
        pendingRemoved.clear();
        return;
      }
      for (const node of pendingRemoved) forget(node);
      pendingRemoved.clear();
      for (const node of pendingAdded) {
        if (node.isConnected) observe(node);
      }
      pendingAdded.clear();
    }

    function scheduleFlush() {
      if (flushHandle !== null) return;
      if (typeof requestIdleCallback === "function") {
        usesIdleCallback = true;
        flushHandle = requestIdleCallback(flushMutations, { timeout: 100 });
      } else if (typeof requestAnimationFrame === "function") {
        usesIdleCallback = false;
        flushHandle = requestAnimationFrame(flushMutations);
      } else {
        usesIdleCallback = false;
        flushHandle = setTimeout(flushMutations, 16);
      }
    }

    function shownAgain() {
      if (!ensureLive() || !intersections) return;
      if (document.visibilityState === "visible") {
        for (const [post, timer] of onScreen) if (timer === null) onScreen.set(post, startTimer(post));
      } else {
        // A post on the screen of a page not shown is not seen; what was gathered goes now.
        for (const [post, timer] of onScreen) {
          clearTimeout(timer);
          onScreen.set(post, null);
        }
        send();
      }
    }

    function onPageHide() {
      send();
    }

    document.addEventListener("visibilitychange", shownAgain);
    window.addEventListener("pagehide", onPageHide);

    function stop() {
      if (!intersections) return;
      cancelScheduledFlush();
      pendingAdded.clear();
      pendingRemoved.clear();
      intersections.disconnect();
      additions.disconnect();
      intersections = null;
      additions = null;
      for (const timer of onScreen.values()) clearTimeout(timer);
      onScreen.clear();
      gathered = [];
      clearTimeout(gatheringTimer);
      gatheringTimer = null;
    }

    return {
      start() {
        if (intersections || !ensureLive()) return;
        intersections = new IntersectionObserver(
          (entries) => {
            if (!ensureLive()) return;
            for (const entry of entries) {
              const post = entry.target;
              if (isSeen(entry)) {
                if (!onScreen.has(post)) onScreen.set(post, startTimer(post));
              } else if (onScreen.has(post)) {
                clearTimeout(onScreen.get(post));
                onScreen.delete(post);
              }
            }
          },
          { threshold: [0, 0.5] },
        );
        additions = new MutationObserver((records) => {
          if (!ensureLive()) return;
          for (const record of records) {
            for (const node of record.removedNodes) {
              if (node instanceof Element) {
                pendingAdded.delete(node);
                pendingRemoved.add(node);
              }
            }
            for (const node of record.addedNodes) {
              if (node instanceof Element) {
                pendingRemoved.delete(node);
                pendingAdded.add(node);
              }
            }
          }
          if (pendingAdded.size > 0 || pendingRemoved.size > 0) scheduleFlush();
        });
        const begin = () => {
          if (!intersections || !ensureLive()) return;
          observe(document.documentElement);
          additions.observe(document.documentElement, { childList: true, subtree: true });
        };
        if (document.documentElement) begin();
        else document.addEventListener("DOMContentLoaded", begin, { once: true });
      },
      stop,
      dispose() {
        stop();
        document.removeEventListener("visibilitychange", shownAgain);
        window.removeEventListener("pagehide", onPageHide);
      },
    };
  }

  globalThis.watchExternalReactions = watchExternalReactions;
  globalThis.externalReactionText = { collapsed, shortened, wordsOf };
})();
