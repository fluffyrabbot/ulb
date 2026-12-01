// SPDX-License-Identifier: MIT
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
  const {
    api,
    EXTERNAL_REACTION_MESSAGE_TYPE,
    EXTERNAL_REACTIONS_SETTING_KEY,
    RECORDED_CHECK_MESSAGE_TYPE,
    POSTS_SEEN_SETTING_KEY,
    POSTS_SEEN_MESSAGE_TYPE,
    REACTION_COUNTED_MESSAGE_TYPE,
    MAXIMUM_SEEN_ADDRESSES,
    MAXIMUM_COPY_COUNT,
    collapsed,
    shortened,
  } = globalThis.universalLikeButtonCommon;

  /** How long a post must stay on the screen to count as seen, in milliseconds. */
  const SEEN_DWELL = 1000;
  /** How long the addresses of posts seen are gathered before they go to the service worker, in milliseconds. */
  const SEEN_GATHERING = 2000;
  /** Minimum interval between visibility-triggered recording checks, in milliseconds. */
  const VISIBILITY_CHECK_INTERVAL_MS = 30_000;

  /** How long after the person's click or key press the control is read again, in milliseconds, unless a site says. */
  const SETTLE_DELAY = 1000;
  /** Quiet window after a qualifying DOM mutation before reporting an observed change, in milliseconds. */
  const SETTLE_QUIET_MS = 120;
  /** Cap per-page counted post addresses so infinite-scroll feeds keep bounded memory. */
  const MAXIMUM_COUNTED_ADDRESSES = 5000;
  /** Maximum DOM nodes examined in one idle or animation-frame callback. */
  const SEEN_MUTATION_NODE_BUDGET = 256;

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
    let remaining = 8192;
    const walk = (node, isInline, depth) => {
      if (depth >= 64) return;
      for (const child of node.childNodes) {
        if (--remaining < 0 || words.length >= 100_000) return;
        if (child.nodeType === Node.TEXT_NODE) words += child.data.slice(0, 100_000 - words.length);
        else if (child instanceof HTMLBRElement) words += "\n";
        else if (child instanceof HTMLImageElement) words += (child.alt ?? "").slice(0, 100_000 - words.length);
        else if (child instanceof Element) {
          const display = getComputedStyle(child).display;
          if (display === "none") continue;
          const isDrawnInline = display.startsWith("inline");
          const isLine = !isInline && !isDrawnInline && display !== "contents";
          if (isLine && words && !words.endsWith("\n")) words += "\n";
          walk(child, isInline || isDrawnInline, depth + 1);
          if (isLine && child.localName === "p") words += "\n\n";
          else if (isLine && !words.endsWith("\n")) words += "\n";
        }
      }
    };
    walk(element, false, 0);
    return words
      .replace(/[ \t\u00a0]+\n/g, "\n")
      .replace(/\n{3,}/g, "\n\n")
      .trim();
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
   * - `subjectIdentityOf(control)`: the same address and optional scope, without extracting payload.
   * - `keyScope()`: the thing the keyboard is on, for a site with keys.
   * - `settleDelay`: how long the site takes to change a control over, if longer than most.
   * - `identifier`: the application's name for the site, as a count names it.
   * - `posts`, for a site whose posts are counted when seen: `selector`, which matches
   *   each post's element in the page's own tree, and `addressOf(post)`, the post's own
   *   address in full, the one its reactions are given to, or null, and optional
   *   `identityAttributes` naming the attributes the site uses to recycle a post.
   */
  function watchExternalReactions(site) {
    if (api.extension?.inIncognitoContext) return;
    const isLive = () => Boolean(api.runtime?.id);
    const existing = globalThis.universalLikeButtonReactionWatcher;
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
      counting = stored === true && Boolean(site.identifier) && site.supportsSeenCounting !== false;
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
      if (globalThis.universalLikeButtonReactionWatcher === handle) delete globalThis.universalLikeButtonReactionWatcher;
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
      if (Object.hasOwn(changes, EXTERNAL_REACTIONS_SETTING_KEY)) readSetting(changes[EXTERNAL_REACTIONS_SETTING_KEY].newValue);
      if (Object.hasOwn(changes, POSTS_SEEN_SETTING_KEY)) readCounting(changes[POSTS_SEEN_SETTING_KEY].newValue);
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
      const wasGiven = read(() => gesture.isGiven(control));
      if (wasGiven === null) return;
      const recording = isRecorded(gesture);
      const subject = read(() => recording
        ? site.subjectOf(control, gesture)
        : site.subjectIdentityOf(control, gesture));
      if (!subject?.address) return;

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
        const currentSubject = read(() => site.subjectIdentityOf(now, gesture));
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
        if (recording && isRecorded(gesture)) {
          const message = {
            type: EXTERNAL_REACTION_MESSAGE_TYPE,
            externalReaction: gesture.externalReaction,
            address: subject.address,
            given: isGiven,
          };
          if (typeof subject.title === "string") message.title = subject.title.slice(0, 300);
          if (Array.isArray(subject.media) && subject.media.length) message.media = subject.media.slice(0, MAXIMUM_COPY_COUNT);
          if (typeof subject.words === "string" && subject.words) message.words = subject.words.slice(0, 100_000);
          report(message);
        }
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

    globalThis.universalLikeButtonReactionWatcher = handle;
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
    const observed = new Set();
    /** Visible rows, with the identity that started their dwell interval. */
    const onScreen = new Map();
    let scan = null;
    /** The addresses this page has gathered, and those not yet sent. */
    const counted = new Set();
    let gathered = [];
    let gatheringTimer = null;
    let intersections = null;
    let additions = null;
    const pendingAdded = new Set();
    const pendingRemoved = new Set();
    const pendingIdentity = new Set();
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

    function addressOf(post) {
      try {
        return posts.addressOf(post) ?? null;
      } catch {
        return null;
      }
    }

    function leaveScreen(post) {
      clearTimeout(onScreen.get(post)?.timer);
      onScreen.delete(post);
    }

    function refreshIdentity(post) {
      const previous = onScreen.get(post);
      if (!previous || !post.isConnected) return;
      const address = addressOf(post);
      if (previous.address === address) return;
      clearTimeout(previous.timer);
      const dwell = { address, timer: null };
      onScreen.set(post, dwell);
      if (address && !counted.has(address) && document.visibilityState === "visible") {
        dwell.timer = setTimeout(() => gather(post, dwell), SEEN_DWELL);
      }
    }

    function gather(post, dwell) {
      if (!ensureLive() || !post.isConnected || onScreen.get(post) !== dwell) return;
      dwell.timer = null;
      if (document.visibilityState !== "visible") return;
      const address = addressOf(post);
      if (address !== dwell.address) {
        refreshIdentity(post);
        return;
      }
      if (counted.has(address)) return;
      if (counted.size >= MAXIMUM_COUNTED_ADDRESSES) counted.delete(counted.values().next().value);
      counted.add(address);
      gathered.push(address);
      gatheringTimer ??= setTimeout(send, SEEN_GATHERING);
    }

    /** Whether enough of a post is on the screen for it to be seen. */
    function isSeen(entry) {
      if (!entry.isIntersecting) return false;
      const viewportHeight = entry.rootBounds?.height || window.innerHeight;
      return entry.intersectionRatio >= 0.5 || entry.intersectionRect.height >= viewportHeight / 2;
    }

    function observe(post) {
      if (observed.has(post) || !post.matches(posts.selector)) return;
      observed.add(post);
      intersections.observe(post);
    }

    function forget(post) {
      if (!observed.delete(post)) return;
      intersections.unobserve(post);
      leaveScreen(post);
    }

    function takeFirst(nodes) {
      const node = nodes.values().next().value;
      nodes.delete(node);
      return node;
    }

    function coveredByPendingAncestor(node, roots) {
      for (let parent = node.parentElement; parent; parent = parent.parentElement) {
        if (roots.has(parent)) return true;
      }
      return false;
    }

    function hasPendingWork() {
      return scan || pendingAdded.size || pendingRemoved.size || pendingIdentity.size;
    }

    function flushMutations(deadline) {
      flushHandle = null;
      if (!ensureLive() || !intersections) return;
      for (let visited = 0; visited < SEEN_MUTATION_NODE_BUDGET; visited++) {
        if (visited > 0 && usesIdleCallback && !deadline.didTimeout && deadline.timeRemaining() <= 0) break;
        if (pendingIdentity.size) {
          const post = takeFirst(pendingIdentity);
          if (post.isConnected && post.matches(posts.selector)) {
            observe(post);
            refreshIdentity(post);
          } else {
            forget(post);
          }
          continue;
        }
        if (!scan) {
          const adding = pendingRemoved.size === 0;
          const roots = adding ? pendingAdded : pendingRemoved;
          if (!roots.size) break;
          const root = takeFirst(roots);
          if (root.isConnected !== adding || coveredByPendingAncestor(root, roots)) continue;
          scan = { root, adding, walker: document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT), node: root };
        }
        const { node, root, adding, walker } = scan;
        if (root.isConnected !== adding) {
          scan = null;
          continue;
        }
        if (node !== root && !root.contains(node)) {
          walker.currentNode = root;
          scan.node = root;
          continue;
        }
        if (adding) {
          pendingAdded.delete(node);
          observe(node);
        } else {
          pendingRemoved.delete(node);
          forget(node);
        }
        scan.node = walker.nextNode();
        if (!scan.node) scan = null;
      }
      if (hasPendingWork()) scheduleFlush();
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
        for (const [post, dwell] of onScreen) {
          dwell.address = undefined;
          refreshIdentity(post);
        }
      } else {
        // A post on the screen of a page not shown is not seen; what was gathered goes now.
        for (const dwell of onScreen.values()) {
          clearTimeout(dwell.timer);
          dwell.timer = null;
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
      pendingIdentity.clear();
      scan = null;
      intersections.disconnect();
      additions.disconnect();
      intersections = null;
      additions = null;
      for (const dwell of onScreen.values()) clearTimeout(dwell.timer);
      onScreen.clear();
      observed.clear();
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
              if (!observed.has(post)) continue;
              if (isSeen(entry)) {
                if (!onScreen.has(post)) onScreen.set(post, { address: undefined, timer: null });
                refreshIdentity(post);
              } else {
                leaveScreen(post);
              }
            }
          },
          { threshold: [0, 0.5] },
        );
        additions = new MutationObserver((records) => {
          if (!ensureLive()) return;
          for (const record of records) {
            const target = record.target;
            if (target instanceof Element) {
              const post = observed.has(target) ? target : target.closest(posts.selector);
              if (post && (record.type === "attributes" || (record.type === "childList" && onScreen.has(post)))) {
                pendingIdentity.add(post);
              }
            }
            if (record.type !== "childList") continue;
            for (const node of record.removedNodes) {
              if (!(node instanceof Element)) continue;
              pendingAdded.delete(node);
              pendingRemoved.add(node);
            }
            for (const node of record.addedNodes) {
              if (!(node instanceof Element)) continue;
              pendingRemoved.delete(node);
              pendingAdded.add(node);
            }
          }
          if (hasPendingWork()) scheduleFlush();
        });
        const begin = () => {
          if (!intersections || !ensureLive()) return;
          const attributeFilter = posts.identityAttributes;
          additions.observe(document.documentElement, {
            childList: true,
            subtree: true,
            ...(attributeFilter?.length ? { attributeFilter } : {}),
          });
          pendingAdded.add(document.documentElement);
          scheduleFlush();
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
