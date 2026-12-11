// SPDX-License-Identifier: MIT
// User-scrolled Day-Zero Backlog Rescue HUD (Pro-gated).
//
// Activates strictly when the application names `list-external-keys` among the actions it
// performs (stored as `backlogRescueAvailable`) and the user is viewing a supported backlog
// page (X Bookmarks/Likes, Bluesky Saved/Likes, or Reddit Saved/Upvoted). Never
// auto-scrolls; extracts posts rendered as the user scrolls,
// deduplicates against `list-external-keys`, and submits silent `record-external-reaction`
// messages at a bounded, backoff-aware pace.

(() => {
  if (globalThis.window && globalThis.window.top !== globalThis.window) return;

  const common = globalThis.universalLikeButtonCommon;
  if (!common) return;

  const {
    api,
    EXTENSION_VERSION,
    BACKLOG_RESCUE_AVAILABLE_KEY,
    EXTERNAL_REACTION_MESSAGE_TYPE,
    RESCUE_LIST_KEYS_MESSAGE_TYPE,
    RESCUE_START_MESSAGE_TYPE,
    detectBacklogRescueTarget,
    externalSubjectKey,
    matchingElements,
    observeLocalSettings,
  } = common;

  const existing = globalThis.universalLikeButtonRescue;
  if (existing?.EXTENSION_VERSION === EXTENSION_VERSION) return;
  existing?.dispose?.();

  const BASE_PACE_MS = 350;
  const MAX_BACKOFF_MS = 5000;
  const SCAN_THROTTLE_MS = 250;
  const ROUTE_POLL_MS = 1000;
  const HUD_HOST_ATTR = "data-ulb-rescue-hud";

  function buildKeyMatcher(externalReaction, keys) {
    const exact = new Set();
    const blueskyDidRkeys = new Set();
    const blueskyHandleRkeys = new Set();
    const isBluesky = externalReaction === "bluesky-like" || externalReaction === "bluesky-save";

    function add(key) {
      if (typeof key !== "string" || !key) return;
      exact.add(key);
      if (isBluesky) {
        const slash = key.indexOf("/");
        if (slash > 0 && slash < key.length - 1) {
          const repo = key.slice(0, slash);
          const rkey = key.slice(slash + 1);
          if (repo.startsWith("did:")) blueskyDidRkeys.add(rkey);
          else blueskyHandleRkeys.add(rkey);
        }
      }
    }

    for (const key of keys ?? []) add(key);

    return {
      add,
      has(candidateKey) {
        if (!candidateKey) return false;
        if (exact.has(candidateKey)) return true;
        if (!isBluesky) return false;
        const slash = candidateKey.indexOf("/");
        if (slash <= 0 || slash >= candidateKey.length - 1) return false;
        const repo = candidateKey.slice(0, slash);
        const rkey = candidateKey.slice(slash + 1);
        return repo.startsWith("did:") ? blueskyHandleRkeys.has(rkey) : blueskyDidRkeys.has(rkey);
      },
    };
  }

  let available = false;
  let currentTarget = null;
  let dismissedForRoute = null;
  let state = "idle"; // "idle" | "loading" | "running" | "paused" | "error"
  let errorMessage = "";
  let savedCount = 0;
  let alreadyArchivedCount = 0;
  let failedCount = 0;
  let knownKeys = null;
  let seenInSession = new Set();
  let queue = [];
  let drainTimer = null;
  let draining = false;
  let consecutiveFailures = 0;
  let scanTimer = null;
  let domObserver = null;
  let scrollListenerInstalled = false;
  let routeTimer = null;
  let hudHost = null;
  let hudShadow = null;
  let disposed = false;

  function extractorFor(target) {
    return target ? (globalThis.universalLikeButtonSiteExtractors?.[target.site] ?? null) : null;
  }

  function routeKey() {
    return `${location.origin}${location.pathname}`;
  }

  function clearSessionWork() {
    if (drainTimer) {
      clearTimeout(drainTimer);
      drainTimer = null;
    }
    if (scanTimer) {
      clearTimeout(scanTimer);
      scanTimer = null;
    }
    if (domObserver) {
      domObserver.disconnect();
      domObserver = null;
    }
    if (scrollListenerInstalled) {
      window.removeEventListener("scroll", scheduleScan, true);
      scrollListenerInstalled = false;
    }
    draining = false;
    queue = [];
    seenInSession = new Set();
    knownKeys = null;
    consecutiveFailures = 0;
  }

  function unmountHUD() {
    if (hudHost) {
      hudHost.remove();
      hudHost = null;
      hudShadow = null;
    }
  }

  function stopRescue(keepHUD = true) {
    clearSessionWork();
    state = "idle";
    errorMessage = "";
    savedCount = 0;
    alreadyArchivedCount = 0;
    failedCount = 0;
    if (keepHUD && available && currentTarget && dismissedForRoute !== routeKey()) {
      renderHUD();
    } else {
      unmountHUD();
    }
  }

  function ensureHUD() {
    if (hudHost && hudShadow) return true;
    if (!document.documentElement) return false;
    hudHost = document.createElement("div");
    hudHost.setAttribute(HUD_HOST_ATTR, "true");
    hudHost.style.cssText = "all: initial; position: fixed; right: 16px; bottom: 16px; z-index: 2147483647; pointer-events: auto;";
    hudShadow = hudHost.attachShadow({ mode: "open" });

    const style = document.createElement("style");
    style.textContent = `
      .card {
        font: 12px/1.4 -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
        color: #111827;
        background: rgba(255, 255, 255, 0.96);
        border: 1px solid rgba(17, 24, 39, 0.14);
        border-radius: 12px;
        box-shadow: 0 8px 24px rgba(0, 0, 0, 0.16);
        padding: 10px 12px;
        min-width: 240px;
        max-width: 340px;
        backdrop-filter: blur(10px);
      }
      @media (prefers-color-scheme: dark) {
        .card {
          color: #f3f4f6;
          background: rgba(28, 28, 30, 0.96);
          border-color: rgba(255, 255, 255, 0.16);
        }
        .muted { color: #9ca3af; }
        button { background: rgba(255, 255, 255, 0.1); color: #f3f4f6; border-color: rgba(255, 255, 255, 0.18); }
        button.primary { background: #2563eb; color: #ffffff; border-color: transparent; }
      }
      .header { display: flex; align-items: center; justify-content: space-between; gap: 8px; }
      .title { font-weight: 600; font-size: 12.5px; }
      .muted { color: #4b5563; font-size: 11.5px; margin-top: 4px; }
      .error { color: #b91c1c; font-size: 11.5px; margin-top: 4px; }
      .actions { display: flex; gap: 6px; margin-top: 8px; align-items: center; }
      button {
        font: inherit;
        font-size: 11.5px;
        font-weight: 500;
        padding: 4px 10px;
        border-radius: 7px;
        border: 1px solid rgba(17, 24, 39, 0.18);
        background: #f9fafb;
        color: #111827;
        cursor: pointer;
      }
      button.primary { background: #1d4ed8; color: #ffffff; border-color: transparent; }
      button.icon { padding: 2px 6px; border: none; background: transparent; font-size: 14px; line-height: 1; }
      button:disabled { opacity: 0.55; cursor: default; }
    `;
    const card = document.createElement("div");
    card.className = "card";
    hudShadow.append(style, card);
    document.documentElement.append(hudHost);
    return true;
  }

  function renderHUD() {
    if (!available || !currentTarget || disposed) {
      unmountHUD();
      return;
    }
    if (state === "idle" && dismissedForRoute === routeKey()) {
      unmountHUD();
      return;
    }
    if (!ensureHUD()) return;
    const card = hudShadow.querySelector(".card");
    if (!card) return;
    card.textContent = "";

    const header = document.createElement("div");
    header.className = "header";
    const title = document.createElement("span");
    title.className = "title";
    title.textContent = `Scroll Rescue · ${currentTarget.label}`;
    header.append(title);

    if (state === "idle" || state === "error") {
      const dismiss = document.createElement("button");
      dismiss.type = "button";
      dismiss.className = "icon";
      dismiss.setAttribute("aria-label", "Dismiss Scroll Rescue");
      dismiss.textContent = "×";
      dismiss.addEventListener("click", () => {
        dismissedForRoute = routeKey();
        stopRescue(false);
      });
      header.append(dismiss);
    }
    card.append(header);

    const detail = document.createElement("div");
    detail.className = state === "error" ? "error" : "muted";
    if (state === "idle") {
      detail.textContent = "Scroll through this list manually to archive unrecorded posts locally.";
    } else if (state === "loading") {
      detail.textContent = "Checking already archived items…";
    } else if (state === "running") {
      detail.textContent = `Saved: ${savedCount} · Already archived: ${alreadyArchivedCount} · Queued: ${queue.length}` +
        (failedCount > 0 ? ` · Failed: ${failedCount}` : "");
    } else if (state === "paused") {
      detail.textContent = `Paused · Saved: ${savedCount} · Already archived: ${alreadyArchivedCount} · Queued: ${queue.length}`;
    } else if (state === "error") {
      detail.textContent = errorMessage || "Scroll Rescue stopped due to an error.";
    }
    card.append(detail);

    const actions = document.createElement("div");
    actions.className = "actions";
    if (state === "idle" || state === "error") {
      const startBtn = document.createElement("button");
      startBtn.type = "button";
      startBtn.className = "primary";
      startBtn.textContent = state === "error" ? "Retry" : "Start Rescue";
      startBtn.addEventListener("click", () => { startRescue(); });
      actions.append(startBtn);
    } else if (state === "loading") {
      const cancelBtn = document.createElement("button");
      cancelBtn.type = "button";
      cancelBtn.textContent = "Cancel";
      cancelBtn.addEventListener("click", () => stopRescue(true));
      actions.append(cancelBtn);
    } else {
      const toggleBtn = document.createElement("button");
      toggleBtn.type = "button";
      toggleBtn.textContent = state === "paused" ? "Resume" : "Pause";
      toggleBtn.addEventListener("click", () => {
        if (state === "paused") {
          state = "running";
          scanVisiblePosts();
          scheduleDrain(0);
        } else {
          state = "paused";
          if (drainTimer) {
            clearTimeout(drainTimer);
            drainTimer = null;
          }
        }
        renderHUD();
      });
      const stopBtn = document.createElement("button");
      stopBtn.type = "button";
      stopBtn.textContent = "Stop";
      stopBtn.addEventListener("click", () => stopRescue(true));
      actions.append(toggleBtn, stopBtn);
    }
    card.append(actions);
  }

  function scanVisiblePosts() {
    if (state !== "running" || !currentTarget || !knownKeys) return;
    const extractor = extractorFor(currentTarget);
    if (!extractor || typeof extractor.extractPost !== "function") return;
    const root = document.body ?? document.documentElement;
    if (!root) return;

    const elements = matchingElements(root, extractor.postSelector);
    let enqueuedAny = false;
    for (const element of elements) {
      const post = extractor.extractPost(element);
      if (!post?.address) continue;
      const key = externalSubjectKey(currentTarget.externalReaction, post.address);
      if (!key || seenInSession.has(key)) continue;
      seenInSession.add(key);

      if (knownKeys.has(key)) {
        alreadyArchivedCount += 1;
        continue;
      }

      queue.push({
        key,
        message: {
          type: EXTERNAL_REACTION_MESSAGE_TYPE,
          externalReaction: currentTarget.externalReaction,
          given: true,
          address: post.address,
          ...(post.title ? { title: post.title } : {}),
          ...(post.words ? { words: post.words } : {}),
          ...(Array.isArray(post.media) && post.media.length > 0 ? { media: post.media } : {}),
          ...(typeof post.postedAt === "number" && Number.isFinite(post.postedAt) ? { postedAt: post.postedAt } : {}),
          silent: true,
        },
      });
      enqueuedAny = true;
    }

    renderHUD();
    if (enqueuedAny) scheduleDrain(0);
  }

  function scheduleScan() {
    if (state !== "running" || scanTimer) return;
    scanTimer = setTimeout(() => {
      scanTimer = null;
      scanVisiblePosts();
    }, SCAN_THROTTLE_MS);
  }

  function scheduleDrain(delayMs) {
    if (state !== "running" || draining || drainTimer || queue.length === 0) return;
    drainTimer = setTimeout(() => {
      drainTimer = null;
      drainNext();
    }, delayMs);
  }

  async function drainNext() {
    if (state !== "running" || draining || queue.length === 0) return;
    draining = true;
    const item = queue.shift();
    renderHUD();
    let nextDelay = BASE_PACE_MS;

    try {
      const reply = await api.runtime.sendMessage(item.message);
      if (state !== "running") return;
      if (reply?.ok) {
        consecutiveFailures = 0;
        knownKeys?.add(item.key);
        if (reply.saved) savedCount += 1;
        else alreadyArchivedCount += 1;
      } else if (reply?.notConnected || reply?.error?.includes("turned off")) {
        clearSessionWork();
        state = "error";
        errorMessage = reply.error || "Universal Like Button is not connected.";
        renderHUD();
        return;
      } else {
        failedCount += 1;
        consecutiveFailures += 1;
        nextDelay = Math.min(MAX_BACKOFF_MS, BASE_PACE_MS * (2 ** Math.min(consecutiveFailures, 4)));
      }
    } catch {
      if (state !== "running") return;
      failedCount += 1;
      consecutiveFailures += 1;
      nextDelay = Math.min(MAX_BACKOFF_MS, BASE_PACE_MS * (2 ** Math.min(consecutiveFailures, 4)));
    } finally {
      draining = false;
    }

    renderHUD();
    if (state === "running" && queue.length > 0) {
      scheduleDrain(nextDelay);
    }
  }

  async function startRescue() {
    if (!available || disposed) return { ok: false, error: "Backlog rescue requires Pro." };
    currentTarget = detectBacklogRescueTarget(location.href);
    if (!currentTarget) return { ok: false, error: "Open a supported Bookmarks or Saved page first." };
    if (state === "running" || state === "loading") return { ok: true };

    clearSessionWork();
    dismissedForRoute = null;
    savedCount = 0;
    alreadyArchivedCount = 0;
    failedCount = 0;
    errorMessage = "";
    state = "loading";
    renderHUD();

    const activeRoute = routeKey();
    const targetReaction = currentTarget.externalReaction;
    let reply;
    try {
      reply = await api.runtime.sendMessage({
        type: RESCUE_LIST_KEYS_MESSAGE_TYPE,
        externalReaction: targetReaction,
      });
    } catch {
      reply = { ok: false, error: "Could not reach Universal Like Button." };
    }

    if (disposed || routeKey() !== activeRoute || state !== "loading") {
      return { ok: false };
    }

    if (!reply?.ok) {
      state = "error";
      errorMessage = reply?.error || "Backlog rescue is unavailable.";
      renderHUD();
      return reply ?? { ok: false };
    }

    knownKeys = buildKeyMatcher(targetReaction, reply.keys ?? []);
    state = "running";

    if (!scrollListenerInstalled) {
      window.addEventListener("scroll", scheduleScan, { passive: true, capture: true });
      scrollListenerInstalled = true;
    }
    if (document.body && typeof MutationObserver === "function") {
      domObserver = new MutationObserver(scheduleScan);
      domObserver.observe(document.body, { childList: true, subtree: true });
    }

    scanVisiblePosts();
    return { ok: true };
  }

  function syncRoute() {
    if (disposed) return;
    if (!available) {
      if (state !== "idle" || hudHost) stopRescue(false);
      return;
    }
    const next = detectBacklogRescueTarget(location.href);
    const changed = next?.externalReaction !== currentTarget?.externalReaction || (next !== null) !== (currentTarget !== null);
    currentTarget = next;
    if (!next) {
      if (state !== "idle" || hudHost) stopRescue(false);
      return;
    }
    if (changed && state !== "idle") {
      stopRescue(true);
      return;
    }
    renderHUD();
  }

  function startRouteWatching() {
    if (routeTimer) return;
    window.addEventListener("popstate", syncRoute);
    window.addEventListener("hashchange", syncRoute);
    routeTimer = setInterval(syncRoute, ROUTE_POLL_MS);
  }

  function stopRouteWatching() {
    if (!routeTimer) return;
    window.removeEventListener("popstate", syncRoute);
    window.removeEventListener("hashchange", syncRoute);
    clearInterval(routeTimer);
    routeTimer = null;
  }

  const settingsObserver = observeLocalSettings([BACKLOG_RESCUE_AVAILABLE_KEY], (values) => {
    const nextAvailable = values[BACKLOG_RESCUE_AVAILABLE_KEY] === true;
    if (nextAvailable === available) return;
    available = nextAvailable;
    if (available) {
      startRouteWatching();
      syncRoute();
    } else {
      stopRouteWatching();
      stopRescue(false);
    }
  });

  function onRuntimeMessage(message, _sender, sendResponse) {
    if (message?.type !== RESCUE_START_MESSAGE_TYPE) return;
    dismissedForRoute = null;
    startRescue().then(sendResponse, () => sendResponse({ ok: false }));
    return true;
  }

  api?.runtime?.onMessage?.addListener?.(onRuntimeMessage);

  globalThis.universalLikeButtonRescue = {
    EXTENSION_VERSION,
    buildKeyMatcher,
    startRescue,
    stopRescue,
    syncRoute,
    status: () => ({
      available,
      state,
      target: currentTarget,
      savedCount,
      alreadyArchivedCount,
      failedCount,
      queuedCount: queue.length,
    }),
    dispose() {
      disposed = true;
      stopRouteWatching();
      clearSessionWork();
      unmountHUD();
      settingsObserver?.dispose?.();
      try { api?.runtime?.onMessage?.removeListener?.(onRuntimeMessage); } catch {}
    },
  };
})();
