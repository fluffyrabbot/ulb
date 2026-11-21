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
// The browser runs this as a classic script, so it may not import; the message types
// and the setting's key are those named in protocol.js.

(() => {
  const api = globalThis.browser ?? globalThis.chrome;

  const EXTERNAL_REACTION_MESSAGE_TYPE = "external-reaction";
  const EXTERNAL_REACTIONS_SETTING_KEY = "externalReactions";
  const RECORDED_CHECK_MESSAGE_TYPE = "external-reactions-recorded-check";

  /** How long after the person's click or key press the control is read again, in milliseconds, unless a site says. */
  const SETTLE_DELAY = 1000;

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
   */
  function watchExternalReactions(site) {
    if (api.extension?.inIncognitoContext) return;

    /** The external reactions the application was last heard to record. Nothing is looked at until it was heard. */
    let recorded = new Set();

    function readSetting(setting) {
      recorded = new Set(
        site.gestures.map((gesture) => gesture.externalReaction).filter((identifier) => setting?.[identifier] === true),
      );
    }

    function isRecorded(gesture) {
      return recorded.has(gesture.externalReaction);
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

    function report(message) {
      try {
        api.runtime.sendMessage(message).catch(() => {});
      } catch {
        // The extension was reloaded or removed since this page was opened.
      }
    }

    /** What a site's own reading gives, or null when the page is not laid out as the reading expects. */
    function read(reading) {
      try {
        return reading() ?? null;
      } catch {
        return null;
      }
    }

    /**
     * Follows a click or key press the person made on a gesture's control: reads the
     * control again once the site has had time to change it, and reports the reaction
     * when the control has changed over. What it is given to is read now, while the
     * page still shows it as it was acted on.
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
      setTimeout(() => {
        if (!isRecorded(gesture)) return;
        // A site may put another element in the control's place when it changes over.
        const now = control.isConnected
          ? control
          : subject.scope?.isConnected
            ? read(() => gesture.controlIn?.(subject.scope))
            : null;
        if (!now) return;
        const isGiven = read(() => gesture.isGiven(now));
        if (isGiven === null || isGiven === wasGiven) return;
        report({ ...message, given: isGiven });
      }, site.settleDelay ?? SETTLE_DELAY);
    }

    // Passive, and in the capture phase so the control is read before the site changes it.
    window.addEventListener(
      "click",
      (event) => {
        if (recorded.size === 0 || !event.isTrusted) return;
        // The path runs through every tree the click passed, a component's own included.
        for (const element of event.composedPath()) {
          if (!(element instanceof Element)) continue;
          const gesture = site.gestures.find((each) => isRecorded(each) && read(() => each.isControl(element)));
          if (!gesture) continue;
          follow(element, gesture);
          return;
        }
      },
      { capture: true, passive: true },
    );

    // A site may give a gesture a key, which acts on the thing that has the keyboard's attention.
    if (site.gestures.some((gesture) => gesture.key)) {
      window.addEventListener(
        "keydown",
        (event) => {
          if (recorded.size === 0 || !event.isTrusted || event.repeat) return;
          if (event.ctrlKey || event.metaKey || event.altKey) return;
          const gesture = site.gestures.find((each) => each.key === event.key && isRecorded(each));
          if (!gesture) return;
          const target = event.target;
          if (!(target instanceof Element) || target.closest("input, textarea, select") || target.isContentEditable) return;
          const scope = read(() => site.keyScope?.());
          const control = scope ? read(() => gesture.controlIn?.(scope)) : null;
          if (control) follow(control, gesture);
        },
        { capture: true, passive: true },
      );
    }
  }

  globalThis.watchExternalReactions = watchExternalReactions;
  globalThis.externalReactionText = { collapsed, shortened, wordsOf };
})();
