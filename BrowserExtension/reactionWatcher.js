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
// brought up to date; nothing false is recorded meanwhile. So that this shows, while a
// reaction given on the site is recorded, the page is checked: a few times after it
// opens or the site shows another page in it, and on the post the pointer rests on, for
// a site that draws a post's controls only then. A check looks for posts, and in them
// for a control read as a click on it is read. The service worker passes the
// application what the checks of a page found, the site and the finding alone, and the
// application shows a site whose checks keep finding less than a working control.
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
    SITE_CHECK_MESSAGE_TYPE,
    SITE_CHECK_FINDINGS,
    EXTENSION_VERSION,
    collapsed,
    observeLocalSettings,
    shortened,
    truncateUnicode,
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

  /** When a page is checked, in milliseconds after it is shown, or after the site shows another page in it. */
  const CHECK_DELAYS = [3_000, 10_000, 30_000];
  /** How long the pointer rests on a post before that post is checked, in milliseconds. */
  const POINTED_CHECK_DELAY = 600;
  /** Most posts looked at in one check of a page. */
  const MAXIMUM_CHECKED_POSTS = 24;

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
        if (child.nodeType === Node.TEXT_NODE) {
          const piece = truncateUnicode(child.data, 100_000 - words.length);
          if (!piece && child.data.length > 0) return;
          words += piece;
        } else if (child instanceof HTMLBRElement) words += "\n";
        else if (child instanceof HTMLImageElement) {
          const alt = child.alt ?? "";
          const piece = truncateUnicode(alt, 100_000 - words.length);
          if (!piece && alt.length > 0) return;
          words += piece;
        } else if (child instanceof Element) {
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
   * - `identifier`: the application's name for the site, as a count and a check name it.
   * - `postSelector`: what matches each post's element in the page's own tree, which
   *   holds the post's controls, or is one, as a gesture's `controlIn` finds them.
   * - `isCheckedPage()`, optional: whether the page shown now is one whose posts have
   *   controls the record can use, for a site that matches posts elsewhere too.
   * - `posts`, for a site whose posts are counted when seen: `addressOf(post)`, the
   *   post's own address in full, the one its reactions are given to, or null, and
   *   optional `identityAttributes` naming the attributes the site uses to recycle a post.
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
      if (recorded.size > 0 && !disposed) pageChecks.start();
      else pageChecks.stop();
    }

    function readCounting(stored) {
      counting = stored === true && Boolean(site.identifier) && Boolean(site.posts) && site.supportsSeenCounting !== false;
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

    let settingsObserver = null;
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
      settingsObserver?.dispose();
      settingsObserver = null;
      if (onVisibilityChange) document.removeEventListener("visibilitychange", onVisibilityChange);
      if (onClick) window.removeEventListener("click", onClick, { capture: true });
      if (onKeyDown) window.removeEventListener("keydown", onKeyDown, { capture: true });
      seenCounter.dispose();
      pageChecks.dispose();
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
    const pageChecks = checksPages(site, report, ensureLive, findingIn);

    try {
      settingsObserver = observeLocalSettings(
        [EXTERNAL_REACTIONS_SETTING_KEY, POSTS_SEEN_SETTING_KEY],
        (stored) => {
          if (!ensureLive()) return;
          readSetting(stored[EXTERNAL_REACTIONS_SETTING_KEY]);
          readCounting(stored[POSTS_SEEN_SETTING_KEY]);
        },
      );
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
     * What a check finds in `post`: `control` when a recorded gesture's control is in it
     * and reads as a click on it is read (the control is known as one, whether its
     * reaction is given can be told, and what it is given to has an address), else `post`.
     */
    function findingIn(post) {
      for (const gesture of site.gestures) {
        if (!isRecorded(gesture)) continue;
        const control = read(() => gesture.controlIn?.(post));
        if (!(control instanceof Element) || read(() => gesture.isControl(control)) !== true) continue;
        if (read(() => gesture.isGiven(control)) === null) continue;
        if (!read(() => site.subjectIdentityOf(control, gesture))?.address) continue;
        return "control";
      }
      return "post";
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
        // A control that changed over as the person clicked it is one that works.
        pageChecks.noteControl();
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
          if (typeof subject.title === "string") message.title = truncateUnicode(subject.title, 300);
          if (Array.isArray(subject.media) && subject.media.length) message.media = subject.media.slice(0, MAXIMUM_COPY_COUNT);
          if (typeof subject.words === "string" && subject.words) message.words = truncateUnicode(subject.words, 100_000);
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
   * The checks of a site's pages, which do nothing until started. A page is checked when
   * it has been shown a while, three times, unless a control is found first; a page the
   * site shows in its place begins again. Until a control is found, a post the pointer
   * rests on is checked too, for a site that draws a post's controls only then. Once a
   * page's checks are over, or it is left, what the furthest of them found is reported;
   * a control is reported at once, and ends the checks for as long as the page is open.
   * Only posts that are shown are looked at, and only on a page the site has checked. A
   * site that names no posts is not checked.
   */
  function checksPages(site, report, ensureLive, findingIn) {
    const postSelector = site.postSelector;
    if (!site.identifier || typeof postSelector !== "string") return { start() {}, stop() {}, noteControl() {}, dispose() {} };
    const rank = (finding) => SITE_CHECK_FINDINGS.indexOf(finding);
    let started = false;
    /** Whether a control was found while the page was open, which ends its checks. */
    let found = false;
    /** The address of the page being checked, or null between pages. */
    let address = null;
    /** The furthest a check of the page got, or null before its first. */
    let best = null;
    /** What was reported of the page, or null. */
    let reported = null;
    /** The address of the last page whose checks were all made, which is not checked again. */
    let lastChecked = null;
    let timers = [];
    let pointedTimer = null;

    function send(finding) {
      reported = finding;
      if (!ensureLive()) return;
      report({ type: SITE_CHECK_MESSAGE_TYPE, site: site.identifier, found: finding, version: EXTENSION_VERSION });
    }

    function clearTimers() {
      for (const timer of timers) clearTimeout(timer);
      timers = [];
      clearTimeout(pointedTimer);
      pointedTimer = null;
    }

    /** Ends the checks of the page, reporting what they found unless that was reported. */
    function endPage() {
      clearTimers();
      if (best !== null && reported === null) send(best);
      address = null;
      best = null;
      reported = null;
    }

    /** Begins the checks of the page shown now, while it is on the screen. */
    function beginPage() {
      endPage();
      if (!started || found || document.visibilityState !== "visible") return;
      address = location.href;
      timers = CHECK_DELAYS.map((delay, index) => setTimeout(() => checkPage(index === CHECK_DELAYS.length - 1), delay));
    }

    function note(finding) {
      if (best === null || rank(finding) > rank(best)) best = finding;
      if (best !== "control") return;
      found = true;
      clearTimers();
      if (reported !== "control") send("control");
      removeListeners();
    }

    function isCheckedPage() {
      try {
        return site.isCheckedPage?.() ?? true;
      } catch {
        return false;
      }
    }

    function checkPage(isLast) {
      if (!started || found || !ensureLive()) return;
      // A page put away, or replaced by another, is checked again when it is shown.
      if (document.visibilityState !== "visible" || location.href !== address) {
        beginPage();
        return;
      }
      if (isCheckedPage()) {
        let finding = "nothing";
        const shown = Array.from(document.querySelectorAll(postSelector)).filter((post) => post.checkVisibility?.() !== false);
        for (const post of shown.slice(0, MAXIMUM_CHECKED_POSTS)) {
          finding = findingIn(post);
          if (finding === "control") break;
        }
        note(finding);
      }
      if (isLast && !found) {
        lastChecked = address;
        endPage();
      }
    }

    /** Each post the pointer is over, innermost first: a site may draw a post's controls in the post around it. */
    function postsPointedAt(event) {
      return event.composedPath().filter((element) => element instanceof Element && element.matches(postSelector));
    }

    function onPointerOver(event) {
      if (!started || found || !event.isTrusted || pointedTimer !== null) return;
      const posts = postsPointedAt(event);
      if (posts.length === 0) return;
      pointedTimer = setTimeout(() => {
        pointedTimer = null;
        if (!started || found || !ensureLive()) return;
        if (posts.some((post) => post.isConnected && findingIn(post) === "control")) note("control");
      }, POINTED_CHECK_DELAY);
    }

    function onShown() {
      if (document.visibilityState === "visible" && timers.length === 0 && location.href !== lastChecked) beginPage();
    }

    function onNavigated() {
      if (location.href !== address) beginPage();
    }

    function addListeners() {
      window.addEventListener("pointerover", onPointerOver, { capture: true, passive: true });
      document.addEventListener("visibilitychange", onShown);
      globalThis.navigation?.addEventListener?.("navigatesuccess", onNavigated);
    }

    function removeListeners() {
      window.removeEventListener("pointerover", onPointerOver, { capture: true });
      document.removeEventListener("visibilitychange", onShown);
      globalThis.navigation?.removeEventListener?.("navigatesuccess", onNavigated);
    }

    function stop() {
      if (!started) return;
      started = false;
      clearTimers();
      removeListeners();
      address = null;
      best = null;
      reported = null;
    }

    return {
      start() {
        if (started) return;
        started = true;
        if (found) return;
        addListeners();
        beginPage();
      },
      stop,
      noteControl() {
        if (started && !found) note("control");
      },
      dispose: stop,
    };
  }

  /**
   * The count of a site's posts seen, which does nothing until started. It notices
   * each post as the page adds it, follows how much of it is on the screen, and once
   * one has been seen gathers its address for the service worker, once for the page.
   * A site with no `posts` has nothing counted.
   */
  function countsPostsSeen(site, report, ensureLive) {
    const posts = site.posts;
    if (!posts || typeof site.postSelector !== "string" || typeof IntersectionObserver !== "function") {
      return { start() {}, stop() {}, dispose() {} };
    }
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
      if (observed.has(post) || !post.matches(site.postSelector)) return;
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
          if (post.isConnected && post.matches(site.postSelector)) {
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
          const targetPosts = new Map();
          const postForTarget = (target) => {
            if (targetPosts.has(target)) return targetPosts.get(target);
            const post = observed.has(target) ? target : target.closest(site.postSelector);
            targetPosts.set(target, post);
            return post;
          };
          for (const record of records) {
            const target = record.target;
            if (
              target instanceof Element &&
              (record.type === "attributes" || (record.type === "childList" && onScreen.size > 0))
            ) {
              const post = postForTarget(target);
              if (post && (record.type === "attributes" || onScreen.has(post))) {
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
