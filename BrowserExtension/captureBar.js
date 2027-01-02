// SPDX-License-Identifier: MIT
// The pointer capture bar: on a right-click over any enabled web target (selection,
// media/SVG/canvas/CSS background, site post/video/repo/pin, link/document, semantic
// block, or page), opens a target-aware bar of the application's reactions beside the
// pointer—to the left of the browser's own menu (or above near the right viewport edge).
//
// Driven by one unified `CaptureBarConfiguration` synced from the native host through
// `storage.local`. Passive capture listener: never cancels or
// stops `contextmenu`, never runs in private windows, and accepts only trusted clicks.

(() => {
  const {
    api,
    ALL_SITES_ACCESS_KEY,
    CAPTURE_BAR_DEFAULTS,
    CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE,
    CAPTURE_BAR_OPEN_KEYBOARD_MESSAGE_TYPE,
    CAPTURE_BAR_REACTIONS_MESSAGE_TYPE,
    CAPTURE_BAR_SAVE_MESSAGE_TYPE,
    CAPTURE_BAR_SETTING_KEY,
    EXTENSION_VERSION,
    isCheckoutOrPaymentURL,
    isHostAllowedByCaptureBar,
    isPassiveSiteAllowed,
    normalizeCaptureBarConfiguration,
    normalizeHost,
    observeLocalSettings,
    reactionFace,
    t,
    truncateUnicode,
  } = globalThis.universalLikeButtonCommon;
  const { resolveCandidates, resolveKeyboardCandidates } = globalThis.universalLikeButtonCaptureDetectors;

  const keyboardInjection = globalThis.universalLikeButtonKeyboardInjection === true;
  delete globalThis.universalLikeButtonKeyboardInjection;
  if (!["text/html", "application/xhtml+xml"].includes(document.contentType) || api.extension?.inIncognitoContext) return;
  const previous = globalThis.universalLikeButtonBar;
  if (previous?.isLive() && previous.version === EXTENSION_VERSION) {
    if (!keyboardInjection) previous.enablePointer?.();
    return;
  }
  previous?.retire?.();
  let retired = false;
  let pointerRequested = !keyboardInjection;
  let pointerAttached = false;
  let policyLoaded = false;
  let allSitesAccess = false;
  const isLive = () => !retired && Boolean(api.runtime?.id);

  const CELL_SIZE = 52;
  const MARGIN = 8;
  const SAVED_DELAY = 700;
  const MESSAGE_DELAY = 4000;
  const MESSAGE_ROOM = 40;
  /** Approximate width of Chromium's native OS context menu, for right-edge collision avoidance. */
  const NATIVE_MENU_WIDTH = 260;

  const STYLE = `
    :host { all: initial; }
    .bar {
      position: fixed;
      z-index: 2147483647;
      box-sizing: border-box;
      display: flex;
      flex-direction: column;
      gap: 4px;
      font: 13px/1.4 system-ui, -apple-system, sans-serif;
      color: #1d1d1f;
    }
    .context-strip {
      display: flex;
      align-items: center;
      gap: 4px;
      max-width: 100%;
      padding: 3px 6px;
      border: 1px solid rgb(0 0 0 / 0.12);
      border-radius: 14px;
      background: rgb(246 246 246 / 0.96);
      box-shadow: 0 4px 14px rgb(0 0 0 / 0.2);
      box-sizing: border-box;
      flex-wrap: wrap;
    }
    .candidates {
      display: flex;
      align-items: center;
      gap: 3px;
      flex-wrap: wrap;
      min-width: 0;
    }
    .candidate {
      all: unset;
      box-sizing: border-box;
      display: inline-flex;
      align-items: center;
      gap: 4px;
      padding: 2px 8px;
      border-radius: 10px;
      font-size: 11px;
      font-weight: 500;
      line-height: 1.3;
      color: rgb(29 29 31 / 0.72);
      cursor: pointer;
      max-width: 180px;
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }
    .candidate:hover,
    .candidate:focus-visible {
      background: rgb(0 0 0 / 0.08);
      color: #1d1d1f;
    }
    .candidate[aria-pressed="true"] {
      background: rgb(10 132 255 / 0.16);
      color: #0051a8;
      font-weight: 600;
    }
    .candidate-detail {
      font-weight: 400;
      opacity: 0.75;
      overflow: hidden;
      text-overflow: ellipsis;
    }
    .kbd-hint {
      font-size: 10px;
      line-height: 1.2;
      color: rgb(29 29 31 / 0.55);
      white-space: nowrap;
      padding: 0 4px;
    }
    .context-actions {
      margin-left: auto;
      display: inline-flex;
      align-items: center;
      gap: 2px;
    }
    .hide-host {
      all: unset;
      box-sizing: border-box;
      padding: 2px 6px;
      border-radius: 8px;
      font-size: 11px;
      line-height: 1.2;
      color: rgb(29 29 31 / 0.55);
      white-space: nowrap;
      cursor: pointer;
    }
    .dismiss-bar {
      all: unset;
      box-sizing: border-box;
      padding: 2px 6px;
      border-radius: 8px;
      font-size: 12px;
      line-height: 1.2;
      color: rgb(29 29 31 / 0.55);
      cursor: pointer;
    }
    .hide-host:hover,
    .hide-host:focus-visible,
    .dismiss-bar:hover,
    .dismiss-bar:focus-visible {
      background: rgb(0 0 0 / 0.08);
      color: #1d1d1f;
    }
    .reactions {
      display: flex;
      flex-wrap: wrap;
      justify-content: center;
      padding: 0;
      border: 1px solid rgb(0 0 0 / 0.12);
      border-radius: ${CELL_SIZE / 2}px;
      background: rgb(246 246 246 / 0.96);
      box-shadow: 0 6px 20px rgb(0 0 0 / 0.25);
    }
    .reactions:empty { display: none; }
    .bar[data-orientation="vertical"] { align-items: center; }
    .bar[data-orientation="vertical"] .reactions:not(:empty) {
      display: grid;
      grid-auto-flow: column;
      grid-auto-columns: ${CELL_SIZE}px;
    }
    .bar[data-orientation="vertical"] .message { width: max-content; max-width: 220px; }
    .reactions button {
      all: unset;
      box-sizing: border-box;
      position: relative;
      width: ${CELL_SIZE}px;
      height: ${CELL_SIZE}px;
      display: grid;
      place-items: center;
      font-size: 24px;
      line-height: 1;
      cursor: pointer;
      transition: font-size 80ms ease-out;
    }
    .reactions button::before {
      content: "";
      position: absolute;
      inset: 5px;
      border-radius: 50%;
      background: transparent;
    }
    .reactions button:hover:not(:disabled)::before,
    .reactions button:focus-visible::before { background: rgb(10 132 255 / 0.35); }
    .reactions button:hover:not(:disabled), .reactions button:focus-visible { font-size: 30px; }
    .reactions button .picture { width: 28px; height: 28px; border-radius: 5px; transition: width 80ms ease-out, height 80ms ease-out; }
    .reactions button:hover:not(:disabled) .picture, .reactions button:focus-visible .picture { width: 34px; height: 34px; }
    .reactions button:disabled { cursor: default; opacity: 0.5; }
    .reactions button[data-saved] { opacity: 1; }
    .reactions button[data-saved]::before { background: rgb(52 199 89 / 0.45); }
    .reactions button > span { position: relative; }
    .message {
      align-self: center;
      max-width: 100%;
      box-sizing: border-box;
      padding: 6px 10px;
      border-radius: 10px;
      background: rgb(246 246 246 / 0.96);
      box-shadow: 0 4px 14px rgb(0 0 0 / 0.2);
      overflow-wrap: anywhere;
    }
    .message:empty { display: none; }
    .message[data-kind="error"] { color: #b3261e; }
    .message[data-kind="warning"] { color: #9a5b00; }
    @media (prefers-color-scheme: dark) {
      .bar { color: #f5f5f7; }
      .context-strip, .reactions, .message { background: rgb(40 40 40 / 0.96); border-color: rgb(255 255 255 / 0.16); }
      .candidate { color: rgb(245 245 247 / 0.72); }
      .candidate:hover, .candidate:focus-visible { background: rgb(255 255 255 / 0.12); color: #f5f5f7; }
      .candidate[aria-pressed="true"] { background: rgb(10 132 255 / 0.35); color: #9ecbff; }
      .kbd-hint { color: rgb(245 245 247 / 0.55); }
      .hide-host, .dismiss-bar { color: rgb(245 245 247 / 0.55); }
      .hide-host:hover, .hide-host:focus-visible, .dismiss-bar:hover, .dismiss-bar:focus-visible { background: rgb(255 255 255 / 0.12); color: #f5f5f7; }
      .message[data-kind="error"] { color: #f2b8b5; }
      .message[data-kind="warning"] { color: #ffd166; }
    }
  `;

  let reactions = null;
  let revision = null;
  let configuration = normalizeCaptureBarConfiguration(CAPTURE_BAR_DEFAULTS);
  let shown = null;

  function arrange(bar, group) {
    const orientation = configuration.orientation;
    bar.dataset.orientation = orientation;
    if (orientation !== "vertical") {
      group.style.gridTemplateRows = "";
      return;
    }
    const room = document.documentElement.clientHeight - 2 * MARGIN - MESSAGE_ROOM - 34;
    const perColumn = Math.max(1, Math.floor(room / CELL_SIZE));
    const rows = Math.max(1, Math.min(group.childElementCount, perColumn));
    group.style.gridTemplateRows = `repeat(${rows}, ${CELL_SIZE}px)`;
  }

  const face = (reaction) => reactionFace(reaction, document);

  function barLabelFor(candidate) {
    switch (candidate.kind) {
      case "image": return t("bar.label.image");
      case "video": return t("bar.label.video");
      case "link": return t("bar.label.link");
      case "text":
        return candidate.family === "selection"
          ? t("bar.label.selection")
          : t("bar.label.text", { label: candidate.label.toLowerCase() });
      case "post": return t("bar.label.post");
      case "page": return t("bar.label.page");
      default: return t("bar.label.default");
    }
  }

  /**
   * Places the bar left of the pointer (or above the pointer near the right edge where
   * Chromium flips its native OS context menu leftward), aligning the reaction strip with
   * the pointer vertically and clamping inside the viewport.
   */
  function place(bar, group, x, y, placementHint = "pointer") {
    const right = document.documentElement.clientWidth;
    const bottom = document.documentElement.clientHeight;
    bar.style.maxWidth = `${Math.max(0, right - 2 * MARGIN)}px`;
    bar.style.left = "0px";
    bar.style.top = "0px";
    let { width, height } = bar.getBoundingClientRect();

    let left;
    let top;
    if (placementHint === "center") {
      const reactionsOffset = group ? group.offsetTop : 0;
      left = Math.max(MARGIN, Math.min(x - width / 2, right - MARGIN - width));
      top = Math.max(MARGIN, Math.min(y - reactionsOffset - CELL_SIZE / 2, bottom - MARGIN - height));
      bar.dataset.placement = "center";
    } else {
      const nearRightEdge = right >= NATIVE_MENU_WIDTH + 120 && right - x < NATIVE_MENU_WIDTH;
      if (nearRightEdge) {
        const reactionsOffset = group ? group.offsetTop : 0;
        left = Math.max(MARGIN, Math.min(x - width / 2, right - MARGIN - width));
        const aboveTop = y - MARGIN - height;
        if (aboveTop >= MARGIN) {
          top = aboveTop;
          bar.dataset.placement = "above";
        } else {
          top = Math.max(MARGIN, Math.min(y + MARGIN, bottom - MARGIN - height));
          bar.dataset.placement = "below";
        }
      } else {
        left = x - MARGIN - width;
        if (left < MARGIN) {
          const availableRight = right - MARGIN - (x + MARGIN);
          if (availableRight >= Math.min(width, 220) && availableRight < width) {
            bar.style.maxWidth = `${availableRight}px`;
            ({ width, height } = bar.getBoundingClientRect());
          }
          left = x + MARGIN;
        }
        const reactionsOffset = group ? group.offsetTop : 0;
        left = Math.max(MARGIN, Math.min(left, right - MARGIN - width));
        top = Math.max(MARGIN, Math.min(y - reactionsOffset - CELL_SIZE / 2, bottom - MARGIN - height));
        bar.dataset.placement = left + width <= x ? "left" : "right";
      }
    }
    bar.style.left = `${left}px`;
    bar.style.top = `${top}px`;
  }

  function close() {
    if (!shown) return;
    shown.dispose();
    shown = null;
  }

  async function ask(message) {
    try {
      return (await api.runtime.sendMessage({ ...message, version: EXTENSION_VERSION })) ??
        { ok: false, error: t("bar.noAnswer") };
    } catch {
      return { ok: false, error: t("bar.reloaded") };
    }
  }

  function buildContextStrip(candidates, { focusFirstReaction, onSelect }) {
    const contextStrip = document.createElement("div");
    contextStrip.className = "context-strip";
    const candidateGroup = document.createElement("div");
    candidateGroup.className = "candidates";
    candidateGroup.setAttribute("role", "group");
    candidateGroup.setAttribute("aria-label", t("bar.ariaTarget"));

    const chipEntries = candidates.map((candidate, index) => {
      const chip = document.createElement("button");
      chip.type = "button";
      chip.className = "candidate";
      chip.dataset.candidateKind = candidate.kind;
      chip.dataset.candidateFamily = candidate.family;
      const labelSpan = document.createElement("span");
      labelSpan.textContent = candidate.label;
      chip.append(labelSpan);
      let detailSpan = null;
      if (candidate.detail) {
        detailSpan = document.createElement("span");
        detailSpan.className = "candidate-detail";
        detailSpan.textContent = `· ${candidate.detail}`;
      }
      chip.addEventListener("click", (event) => {
        if (!event.isTrusted) return;
        onSelect(index, false);
      });
      chip.addEventListener("keydown", (event) => {
        if (!event.isTrusted || candidates.length <= 1) return;
        if (event.key === "ArrowRight") {
          event.preventDefault();
          onSelect(index + 1, true);
        } else if (event.key === "ArrowLeft") {
          event.preventDefault();
          onSelect(index - 1, true);
        }
      });
      candidateGroup.append(chip);
      return { chip, detailSpan };
    });

    const syncSelection = (activeIndex, focusChip = false) => {
      chipEntries.forEach(({ chip, detailSpan }, index) => {
        const active = index === activeIndex;
        chip.setAttribute("aria-pressed", String(active));
        if (detailSpan) {
          if (active && !detailSpan.isConnected) chip.append(detailSpan);
          else if (!active && detailSpan.isConnected) detailSpan.remove();
        }
      });
      if (focusChip) chipEntries[activeIndex]?.chip.focus({ preventScroll: true });
    };
    syncSelection(0);
    contextStrip.append(candidateGroup);

    if (focusFirstReaction) {
      const hint = document.createElement("span");
      hint.className = "kbd-hint";
      hint.setAttribute("aria-hidden", "true");
      hint.textContent = t(candidates.length > 1 ? "bar.kbdHintMulti" : "bar.kbdHintSingle");
      contextStrip.append(hint);
    }

    const actions = document.createElement("div");
    actions.className = "context-actions";
    const normalizedHost = normalizeHost(location.hostname);
    if (normalizedHost) {
      const hideButton = document.createElement("button");
      hideButton.type = "button";
      hideButton.className = "hide-host";
      hideButton.textContent = t("bar.hideOnSite");
      hideButton.title = t("bar.hideOnHost", { host: normalizedHost });
      hideButton.setAttribute("aria-label", t("bar.hideOnHost", { host: normalizedHost }));
      hideButton.addEventListener("click", async (event) => {
        if (!event.isTrusted) return;
        close();
        await ask({ type: CAPTURE_BAR_HIDE_HOST_MESSAGE_TYPE, host: normalizedHost });
      });
      actions.append(hideButton);
    }
    const closeButton = document.createElement("button");
    closeButton.type = "button";
    closeButton.className = "dismiss-bar";
    closeButton.textContent = "×";
    closeButton.title = t("bar.close");
    closeButton.setAttribute("aria-label", t("bar.close"));
    closeButton.addEventListener("click", (event) => {
      if (!event.isTrusted) return;
      close();
    });
    actions.append(closeButton);
    contextStrip.append(actions);

    return { contextStrip, syncSelection };
  }

  function attachBarListeners(host, root, {
    candidatesCount, focusFirstReaction, previousFocus, onCycleCandidate, onShortcutDigit,
  }) {
    const onPointerDown = (event) => {
      if (!event.composedPath().includes(host)) close();
    };
    const onKeyDown = (event) => {
      if (!event.isTrusted) return;
      if (event.key === "Escape") {
        close();
        if (focusFirstReaction && previousFocus?.isConnected) {
          previousFocus.focus({ preventScroll: true });
        }
        return;
      }
      if (!root.activeElement || !event.composedPath().includes(host)) return;
      if ((event.key === "[" || event.key === "]") && candidatesCount > 1) {
        event.preventDefault();
        onCycleCandidate(event.key === "]" ? 1 : -1);
        return;
      }
      if (/^[1-9]$/.test(event.key)) {
        if (onShortcutDigit(Number(event.key) - 1)) event.preventDefault();
      }
    };
    const openedAt = performance.now();
    const openedScrollX = window.scrollX;
    const openedScrollY = window.scrollY;
    const onScroll = (event) => {
      if (event.composedPath().includes(host)) return;
      if (performance.now() - openedAt < 120) return;
      if (event.target === document || event.target === document.documentElement || event.target === document.body) {
        if (Math.abs(window.scrollX - openedScrollX) < 12 && Math.abs(window.scrollY - openedScrollY) < 12) return;
      }
      close();
    };
    const onHistoryEntryChange = () => {
      if (isCheckoutOrPaymentURL(location.href)) close();
    };
    window.addEventListener("pointerdown", onPointerDown, true);
    window.addEventListener("keydown", onKeyDown, true);
    window.addEventListener("scroll", onScroll, true);
    window.addEventListener("resize", close);
    window.addEventListener("popstate", close);
    window.addEventListener("hashchange", close);
    window.navigation?.addEventListener("currententrychange", onHistoryEntryChange);

    return () => {
      window.removeEventListener("pointerdown", onPointerDown, true);
      window.removeEventListener("keydown", onKeyDown, true);
      window.removeEventListener("scroll", onScroll, true);
      window.removeEventListener("resize", close);
      window.removeEventListener("popstate", close);
      window.removeEventListener("hashchange", close);
      window.navigation?.removeEventListener("currententrychange", onHistoryEntryChange);
    };
  }

  function open(candidates, x, y, { focusFirstReaction = false, placementHint = "pointer" } = {}) {
    const labelText = (value) => typeof value === "string" ? truncateUnicode(value, 80).replace(/[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g, " ").trim() : "";
    candidates = candidates.map((candidate) => ({ ...candidate, label: labelText(candidate.label), detail: labelText(candidate.detail) }));
    close();
    const previousFocus = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    let activeIndex = 0;
    const activeCandidate = () => candidates[activeIndex];
    let renderedButtons = [];
    let focusedOnce = false;

    const host = document.createElement("div");
    host.setAttribute("data-universal-like-button-bar", "");
    const root = host.attachShadow({ mode: "closed" });
    const style = document.createElement("style");
    style.textContent = STYLE;

    const bar = document.createElement("div");
    bar.className = "bar";
    bar.setAttribute("role", "dialog");
    bar.setAttribute("aria-label", barLabelFor(activeCandidate()));

    const group = document.createElement("div");
    group.className = "reactions";
    group.setAttribute("role", "group");
    group.setAttribute("aria-label", t("bar.ariaReactions"));
    const message = document.createElement("div");
    message.className = "message";
    message.setAttribute("role", "status");
    message.setAttribute("aria-live", "polite");
    message.setAttribute("aria-atomic", "true");

    let syncSelection;
    const selectCandidate = (nextIndex, focusChip = false) => {
      activeIndex = (nextIndex + candidates.length) % candidates.length;
      bar.setAttribute("aria-label", barLabelFor(activeCandidate()));
      syncSelection(activeIndex, focusChip);
      place(bar, group, x, y, placementHint);
    };

    const strip = buildContextStrip(candidates, { focusFirstReaction, onSelect: selectCandidate });
    syncSelection = strip.syncSelection;

    bar.append(strip.contextStrip, group, message);
    root.append(style, bar);
    bar.style.maxWidth = `${document.documentElement.clientWidth - 2 * MARGIN}px`;
    document.documentElement.append(host);

    let closeTimer = null;
    const closeLater = (delay) => {
      clearTimeout(closeTimer);
      closeTimer = setTimeout(close, delay);
    };
    const showMessage = (text, kind = "information") => {
      const urgent = kind === "error" || kind === "warning";
      message.setAttribute("aria-live", urgent ? "assertive" : "polite");
      message.textContent = text;
      message.dataset.kind = kind;
      place(bar, group, x, y, placementHint);
    };

    let disposed = false;
    const detachListeners = attachBarListeners(host, root, {
      candidatesCount: candidates.length,
      focusFirstReaction,
      previousFocus,
      onCycleCandidate: (delta) => selectCandidate(activeIndex + delta),
      onShortcutDigit: (index) => {
        const entry = renderedButtons[index];
        if (!entry || entry.button.disabled) return false;
        save(entry.reaction, entry.button);
        return true;
      },
    });
    shown = {
      host,
      dispose() {
        disposed = true;
        clearTimeout(closeTimer);
        detachListeners();
        host.remove();
      },
    };

    const save = async (reaction, button) => {
      if (disposed) return;
      if ((!focusFirstReaction && !pointerAllowed()) || isCheckoutOrPaymentURL(location.href)) {
        close();
        return;
      }
      for (const each of group.querySelectorAll("button")) each.disabled = true;
      showMessage(t("bar.saving"));
      const reply = await ask({
        type: CAPTURE_BAR_SAVE_MESSAGE_TYPE,
        reaction: reaction.id,
        candidate: activeCandidate(),
      });
      if (disposed) return;
      if (!reply.ok) {
        showMessage(reply.error ?? t("bar.nothingSaved"), "error");
        for (const each of group.querySelectorAll("button")) each.disabled = false;
        closeLater(MESSAGE_DELAY);
        return;
      }
      button.dataset.saved = "";
      if (reply.complete) {
        showMessage(t("bar.savedUnder", { reaction: reaction.title }));
        closeLater(SAVED_DELAY);
      } else {
        showMessage(reply.title ?? t("bar.partiallySaved"), "warning");
        closeLater(MESSAGE_DELAY);
      }
    };

    const fill = (list) => {
      renderedButtons = [];
      for (const reaction of list.slice(0, 256)) {
        if (typeof reaction?.id !== "string" || !reaction.id || reaction.id.length > 256 || typeof reaction.title !== "string") continue;
        const button = document.createElement("button");
        button.type = "button";
        button.title = reaction.title;
        button.setAttribute("aria-label", reaction.title);
        if (renderedButtons.length < 9) {
          button.setAttribute("aria-keyshortcuts", String(renderedButtons.length + 1));
        }
        button.append(face(reaction));
        button.addEventListener("click", (event) => {
          if (event.isTrusted) save(reaction, button);
        });
        renderedButtons.push({ reaction, button });
        group.append(button);
      }
      arrange(bar, group);
      place(bar, group, x, y, placementHint);
      if (focusFirstReaction && !focusedOnce && renderedButtons.length > 0) {
        focusedOnce = true;
        renderedButtons[0].button.focus({ preventScroll: true });
      }
    };

    const cached = reactions;
    if (cached) fill(cached);
    else showMessage(t("bar.loading"));

    ask({ type: CAPTURE_BAR_REACTIONS_MESSAGE_TYPE }).then((reply) => {
      if (disposed) return;
      if (!reply.ok || !Array.isArray(reply.reactions) || reply.reactions.length === 0) {
        if (cached) return;
        showMessage(reply.error ?? t("bar.loadFailed"), "error");
        closeLater(MESSAGE_DELAY);
        return;
      }
      const nextRevision = reply.state?.revision ?? null;
      const changed = !cached || nextRevision !== revision;
      reactions = reply.reactions;
      revision = nextRevision;
      if (!changed) return;
      if (cached && group.querySelector("button:disabled")) return;
      group.replaceChildren();
      showMessage("");
      fill(reactions);
    });
  }

  function pointerAllowed() {
    return pointerRequested && policyLoaded &&
      isPassiveSiteAllowed(configuration, location.href, allSitesAccess) &&
      isHostAllowedByCaptureBar(configuration, location.hostname, location.href);
  }

  function detachPointer() {
    if (!pointerAttached) return;
    window.removeEventListener("contextmenu", onContextMenu, true);
    pointerAttached = false;
  }

  function syncPointer() {
    if (!isLive() || !pointerAllowed()) {
      detachPointer();
    } else if (!pointerAttached) {
      window.addEventListener("contextmenu", onContextMenu, { capture: true, passive: true });
      pointerAttached = true;
    }
  }

  function onContextMenu(event) {
    if (!isLive()) {
      retire();
      return;
    }
    if (!event.isTrusted || !pointerAllowed() || (shown && event.composedPath().includes(shown.host))) return;
    const candidates = resolveCandidates(event, configuration);
    if (candidates.length > 0) open(candidates, event.clientX, event.clientY);
    else close();
  }

  function onKeyboardMessage(message, sender, sendResponse) {
    if (!isLive() || sender?.id !== api.runtime.id || sender.tab || !message || Object.keys(message).length !== 1) return;
    if (message.type !== CAPTURE_BAR_OPEN_KEYBOARD_MESSAGE_TYPE) return;
    settings.ready.then(() => {
      const resolved = isLive() ? resolveKeyboardCandidates(configuration) : null;
      if (resolved?.candidates.length) {
        open(resolved.candidates, resolved.x, resolved.y, { focusFirstReaction: true, placementHint: "center" });
        sendResponse({ ok: true, count: resolved.candidates.length });
      } else {
        sendResponse({ ok: false });
      }
    });
    return true;
  }

  function retire() {
    retired = true;
    close();
    detachPointer();
    settings.dispose();
    try { api.runtime.onMessage.removeListener(onKeyboardMessage); } catch {}
  }

  const settings = observeLocalSettings([CAPTURE_BAR_SETTING_KEY, ALL_SITES_ACCESS_KEY], (stored) => {
    if (!isLive()) {
      retire();
      return;
    }
    const nextConfiguration = normalizeCaptureBarConfiguration(stored[CAPTURE_BAR_SETTING_KEY]);
    const nextAccess = stored[ALL_SITES_ACCESS_KEY] === true;
    if (JSON.stringify(configuration) !== JSON.stringify(nextConfiguration) || allSitesAccess !== nextAccess) close();
    configuration = nextConfiguration;
    allSitesAccess = nextAccess;
    policyLoaded = true;
    syncPointer();
  });

  api.runtime?.onMessage?.addListener?.(onKeyboardMessage);
  globalThis.universalLikeButtonBar = {
    isLive,
    version: EXTENSION_VERSION,
    retire,
    enablePointer() {
      pointerRequested = true;
      syncPointer();
    },
  };
})();
