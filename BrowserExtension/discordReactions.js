// SPDX-License-Identifier: MIT
// Discord Web Tier-1 capture adapter (`discord.com`): extracts right-clicked message
// attachments, message transcripts (with code blocks and quoted replies), and external
// embed links with canonical message permalinks (`https://discord.com/channels/...`)
// without scanning unclicked rows. Never emits post-impression counts.

(() => {
  const {
    api,
    EXTERNAL_REACTION_MESSAGE_TYPE,
    EXTERNAL_REACTIONS_SETTING_KEY,
    RECORDED_CHECK_MESSAGE_TYPE,
    DISCORD_SAVE_EMOJI_SETTING_KEY,
    DISCORD_INCLUDE_DMS_SETTING_KEY,
    DEFAULT_DISCORD_SAVE_EMOJI,
    MAXIMUM_COPY_COUNT,
    MAXIMUM_TEXT_LENGTH,
    collapsed,
    isWebAddress,
    matchingElements,
    normalizeDiscordSaveEmoji,
    observeLocalSettings,
    parseURL,
    shortened,
  } = globalThis.universalLikeButtonCommon;
  const wordsOf = globalThis.externalReactionText?.wordsOf ?? ((element) => collapsed(element?.textContent));

  const EXTERNAL_REACTION_ID = "discord-save";
  const MESSAGE_SELECTOR = "[id^='chat-messages-'], [data-list-item-id^='chat-messages___chat-messages-'], [role='article'][data-message-id]";
  const SNOWFLAKE = /^\d{17,20}$/;
  const CHANNEL_PATH = /^\/channels\/(@me|\d{17,20})\/(\d{17,20})(?:\/(\d{17,20}))?\/?$/;
  const MESSAGE_ID_ATTR = /^chat-messages-(\d{17,20})-(\d{17,20})$/;
  const LIST_ITEM_ID_ATTR = /^chat-messages___chat-messages-(\d{17,20})-(\d{17,20})$/;
  const ATTACHMENT_HOSTS = new Set(["cdn.discordapp.com", "media.discordapp.net"]);
  const VIDEO_EXTENSIONS = new Set(["mp4", "mov", "webm", "m4v"]);

  function isDiscordAttachmentURL(raw) {
    const parsed = parseURL(raw, location.href);
    if (!parsed || parsed.protocol !== "https:") return false;
    return ATTACHMENT_HOSTS.has(parsed.hostname.toLowerCase()) && parsed.pathname.startsWith("/attachments/");
  }

  function mediaKindForURL(raw, fallbackKind = "image") {
    const parsed = parseURL(raw, location.href);
    if (!parsed) return fallbackKind;
    const extension = parsed.pathname.split(".").pop()?.toLowerCase() ?? "";
    if (VIDEO_EXTENSIONS.has(extension)) return "video";
    return fallbackKind;
  }

  function messageAddressOf(messageElement, route = CHANNEL_PATH.exec(location.pathname)) {
    if (!messageElement || !route) return null;
    const [, guild, routeChannel] = route;
    const id = messageElement.id || "";
    const listId = messageElement.getAttribute("data-list-item-id");
    const messageId = messageElement.getAttribute("data-message-id");
    const rowId = MESSAGE_ID_ATTR.exec(id) ?? LIST_ITEM_ID_ATTR.exec(listId ?? "");
    let channel = rowId?.[1] ?? routeChannel;
    let message = rowId?.[2] ?? messageId;

    if (!SNOWFLAKE.test(message ?? "")) {
      if (id.startsWith("chat-messages-") || listId !== null || messageId !== null) return null;
      // A link can supply an identity only when the row supplies none.
      for (const link of matchingElements(messageElement, "a[href*='/channels/']")) {
        const parsed = parseURL(link.getAttribute("href"), location.href);
        if (parsed?.origin !== "https://discord.com") continue;
        const match = CHANNEL_PATH.exec(parsed.pathname);
        if (match?.[1] === guild && match[2] === routeChannel && match[3]) {
          [, , channel, message] = match;
          break;
        }
      }
    }

    if (!SNOWFLAKE.test(message ?? "")) return null;
    return {
      guild,
      channel,
      message,
      permalink: `https://discord.com/channels/${guild}/${channel}/${message}`,
      isDirectMessage: guild === "@me",
    };
  }

  function authorOf(messageElement) {
    const usernameNode =
      messageElement.querySelector("[id^='message-username-']") ??
      messageElement.querySelector("h3 [role='button'], h3 span[class*='username'], span[class*='username']");
    if (!usernameNode) return null;
    // Live Discord (2026-11-29) nests the name in `[data-text]` beside a `[role=img]` APP/BOT badge.
    const named = usernameNode.matches("[data-text]") ? usernameNode : usernameNode.querySelector("[data-text]");
    const labelled = collapsed(named?.getAttribute("data-text"));
    if (labelled) return labelled;
    const unbadged = usernameNode.cloneNode(true);
    for (const badge of matchingElements(unbadged, "[role='img']")) badge.remove();
    return collapsed(unbadged.textContent) || null;
  }

  function transcriptOf(messageElement) {
    const parts = [];
    const replyContext = messageElement.querySelector("[id^='message-reply-context-']");
    const replyText = collapsed(replyContext?.textContent);
    if (replyText) {
      parts.push(`> ${replyText}`);
    }
    const contentNode = messageElement.querySelector("[id^='message-content-']");
    const contentText = contentNode ? wordsOf(contentNode) : "";
    if (contentText) {
      parts.push(contentText);
    }
    return parts.join("\n").trim();
  }

  function titleOf(author, transcript) {
    const who = author || "Message";
    if (transcript) {
      return `${who} on Discord: "${shortened(collapsed(transcript), MAXIMUM_TEXT_LENGTH)}"`;
    }
    const pageTitle = collapsed(document.title).replace(/\s*\|\s*Discord\s*$/i, "");
    if (pageTitle && pageTitle !== "Discord") {
      return `${who} on Discord (${shortened(pageTitle, 80)})`;
    }
    return `${who} on Discord`;
  }

  /** Collects up to `MAXIMUM_COPY_COUNT` attachment descriptors from a Discord message. */
  function attachmentsOf(messageElement) {
    const scope = messageElement.querySelector("[id^='message-accessories-']") ?? messageElement;
    const media = [];
    const seenPaths = new Set();

    const add = (kind, rawURL) => {
      if (media.length >= MAXIMUM_COPY_COUNT || !isDiscordAttachmentURL(rawURL)) return;
      const parsed = parseURL(rawURL, location.href);
      if (!parsed) return;
      const key = `${kind}:${parsed.pathname}`;
      if (seenPaths.has(key)) return;
      seenPaths.add(key);
      media.push({ kind, address: parsed.href });
    };

    const videos = [];
    const anchors = [];
    const images = [];
    for (const node of matchingElements(scope, "video, a[href], img")) {
      if (node.localName === "video" || (!node.localName && node.matches("video"))) videos.push(node);
      else if (node.localName === "a" || (!node.localName && node.matches("a[href]"))) anchors.push(node);
      else if (node.localName === "img" || (!node.localName && node.matches("img"))) images.push(node);
    }

    for (const video of videos) {
      if (media.length >= MAXIMUM_COPY_COUNT) break;
      const source = video.currentSrc || video.src || video.querySelector("source[src]")?.src || "";
      add("video", source);
    }

    // Prefer original attachment anchor hrefs (cdn.discordapp.com) over resized proxy thumbnails.
    for (const anchor of anchors) {
      if (media.length >= MAXIMUM_COPY_COUNT) break;
      const href = anchor.getAttribute("href");
      if (!isDiscordAttachmentURL(href)) continue;
      const kind = mediaKindForURL(href, anchor.querySelector("video") ? "video" : "image");
      add(kind, href);
    }

    for (const img of images) {
      if (media.length >= MAXIMUM_COPY_COUNT) break;
      const src = img.currentSrc || img.src || "";
      if (!isDiscordAttachmentURL(src)) continue;
      add("image", src);
    }

    return media;
  }

  function pointedAttachment(nodes, messageElement) {
    for (const node of nodes) {
      if (!(node instanceof Element) || !messageElement.contains(node)) continue;
      if (node instanceof HTMLVideoElement) {
        const src = node.currentSrc || node.src || node.querySelector("source[src]")?.src || "";
        if (isDiscordAttachmentURL(src)) {
          return { kind: "video", address: src, element: node };
        }
      }
      if (node instanceof HTMLImageElement) {
        const wrappingLink = node.closest("a[href]");
        const linkHref = wrappingLink?.getAttribute("href") ?? "";
        if (wrappingLink && messageElement.contains(wrappingLink) && isDiscordAttachmentURL(linkHref)) {
          return { kind: mediaKindForURL(linkHref, "image"), address: linkHref, element: node };
        }
        const src = node.currentSrc || node.src || "";
        if (isDiscordAttachmentURL(src)) {
          return { kind: "image", address: src, element: node };
        }
      }
      if (node instanceof HTMLAnchorElement) {
        const href = node.getAttribute("href") ?? "";
        if (isDiscordAttachmentURL(href)) {
          return { kind: mediaKindForURL(href, "image"), address: href, element: node };
        }
      }
    }
    return null;
  }

  function pointedExternalLink(nodes, messageElement) {
    for (const node of nodes) {
      if (!(node instanceof Element) || !messageElement.contains(node)) continue;
      const anchor = node instanceof HTMLAnchorElement ? node : node.closest("a[href]");
      if (!anchor || !messageElement.contains(anchor)) continue;
      const parsed = parseURL(anchor.getAttribute("href"), location.href);
      if (!parsed || !isWebAddress(parsed.href)) continue;
      const host = parsed.hostname.toLowerCase();
      if (host === "discord.com" || ATTACHMENT_HOSTS.has(host)) continue;
      const title = collapsed(anchor.textContent) || collapsed(anchor.getAttribute("title")) || parsed.hostname;
      return { address: parsed.href, title };
    }
    return null;
  }

  function extractPost(messageElement, info = messageAddressOf(messageElement)) {
    if (!info) return null;
    const author = authorOf(messageElement);
    const transcript = transcriptOf(messageElement);
    const media = attachmentsOf(messageElement);
    return {
      address: info.permalink,
      title: titleOf(author, transcript),
      scope: messageElement,
      media,
      words: transcript,
      author,
      isDirectMessage: info.isDirectMessage,
    };
  }

  function findMessageAt(path, atPoint) {
    for (const node of path) {
      if (node instanceof Element) {
        const found = node.closest(MESSAGE_SELECTOR);
        if (found) return found;
      }
    }
    for (const node of atPoint()) {
      if (!(node instanceof Element)) continue;
      const found = node.closest(MESSAGE_SELECTOR);
      if (found) return found;
    }
    return null;
  }

  /** Tier-1 pointer capture candidates for a right-clicked Discord message. */
  function candidatesAt(_event, {
    path = [], x = 0, y = 0, enabled = null,
    atPoint = () => document.elementsFromPoint?.(x, y) ?? [],
  } = {}) {
    const messageElement = findMessageAt(path, atPoint);
    if (!messageElement) return [];
    const identity = messageAddressOf(messageElement);
    if (!identity) return [];

    const includePost = !enabled || enabled.has("posts-and-cards");
    const includeMedia = !enabled || enabled.has("media");
    const includeLink = !enabled || enabled.has("links");
    const pointedNodes = path.length ? path : atPoint();
    const pointedMedia = includeMedia && pointedAttachment(pointedNodes, messageElement);
    const extracted = includePost ? extractPost(messageElement, identity) : null;
    const candidates = [];
    if (pointedMedia) {
      const author = extracted ? extracted.author : authorOf(messageElement);
      const title = extracted ? extracted.title : titleOf(author, transcriptOf(messageElement));
      candidates.push({
        family: "media",
        kind: pointedMedia.kind,
        source: "site",
        site: "discord",
        label: pointedMedia.kind === "video" ? "Video" : "Image",
        detail: author || "Discord",
        address: pointedMedia.address,
        pageURL: identity.permalink,
        title,
      });
    }

    if (extracted) candidates.push({
      family: "posts-and-cards",
      kind: "post",
      source: "site",
      site: "discord",
      label: "Message",
      detail: extracted.author || "Discord",
      address: extracted.address,
      pageURL: extracted.address,
      title: extracted.title,
      text: extracted.words || undefined,
      media: extracted.media,
    });

    const externalLink = includeLink && pointedExternalLink(pointedNodes, messageElement);
    if (externalLink) {
      candidates.push({
        family: "links",
        kind: "link",
        source: "site",
        site: "discord",
        label: "Link",
        detail: "Discord",
        address: externalLink.address,
        pageURL: identity.permalink,
        title: externalLink.title,
      });
    }

    return candidates;
  }

  (globalThis.universalLikeButtonSiteExtractors ??= {}).discord = {
    identifier: "discord",
    externalReaction: EXTERNAL_REACTION_ID,
    postSelector: MESSAGE_SELECTOR,
    supportsSeenCounting: false,
    extractPost,
    candidatesAt,
  };

  // MARK: - Opt-In Trigger-Emoji Watcher (Milestone 1B)

  const PILL_SELECTOR = "button[aria-pressed], [role='button'][aria-pressed]";
  const PICKER_CONTAINER_SELECTOR = "[role='dialog'], [id*='emoji-picker' i], [class*='emojiPicker' i], [data-emoji-picker]";
  const PICKER_ITEM_SELECTOR = "button, [role='button'], [role='gridcell'], [role='option']";
  const PICKER_BIND_TIMEOUT_MS = 15_000;
  const SETTLE_DELAY_MS = 1200;
  const SETTLE_QUIET_MS = 120;
  const VISIBILITY_CHECK_INTERVAL_MS = 30_000;

  function canonicalEmoji(raw) {
    if (typeof raw !== "string") return "";
    return raw.trim().normalize("NFC").replace(/\uFE0F/g, "");
  }

  /** A glyph, not a shortcode: Discord's `data-name` and custom-emoji `alt` hold names such as `bookmark` or `:tiny:`. */
  function emojiGlyph(raw) {
    const normalized = canonicalEmoji(raw ?? "");
    return normalized && !/[A-Za-z_:~]/.test(normalized) ? normalized : "";
  }

  /**
   * The Unicode emoji an element shows, from the element or its descendants. Live Discord (2026-11-29) puts
   * the glyph in `data-surrogates` on picker items (whose picture is a sprite) and in `img.emoji[alt][data-name]`
   * on reaction pills; custom emoji carry only names and yield "".
   */
  function emojiFromElement(element) {
    if (!element) return "";
    const nodes = [element, ...element.querySelectorAll("[data-surrogates], [data-emoji], img[alt], [data-name]")];
    for (const node of nodes) {
      const glyph =
        emojiGlyph(node.getAttribute("data-surrogates")) ||
        emojiGlyph(node.getAttribute("data-emoji")) ||
        (node instanceof HTMLImageElement ? emojiGlyph(node.getAttribute("alt")) : "") ||
        emojiGlyph(node.getAttribute("data-name"));
      if (glyph) return glyph;
    }
    return "";
  }

  function elementMatchesTriggerEmoji(element, triggerEmoji) {
    if (!element) return false;
    const target = canonicalEmoji(triggerEmoji);
    if (!target) return false;
    const explicit = emojiFromElement(element);
    if (explicit) return explicit === target;
    const ariaLabel = canonicalEmoji(element.getAttribute("aria-label") || "");
    if (ariaLabel && ariaLabel.includes(target)) return true;
    const textWithoutCounts = canonicalEmoji((element.textContent || "").replace(/[\d,.\s]+/g, ""));
    return textWithoutCounts === target;
  }

  function pillIsActive(pill) {
    if (!pill) return null;
    const pressed = pill.getAttribute("aria-pressed");
    if (pressed === "true") return true;
    if (pressed === "false") return false;
    return null;
  }

  function isAddReactionOpener(element) {
    if (!(element instanceof Element)) return null;
    const button = element.closest("button, [role='button']");
    if (!button || button.hasAttribute("aria-pressed")) return null;
    const label = collapsed(button.getAttribute("aria-label") || button.getAttribute("title") || "").toLowerCase();
    if (!label || label.includes("super reaction")) return null;
    if (label.includes("add reaction") || label === "react" || label.startsWith("react ")) {
      return button;
    }
    return null;
  }

  function findMessageByIdentity(identity) {
    const route = CHANNEL_PATH.exec(location.pathname);
    if (route?.[1] !== identity.guild) return null;
    const matches = (element) => messageAddressOf(element, route)?.permalink === identity.permalink;
    const direct = document.getElementById(`chat-messages-${identity.channel}-${identity.message}`);
    if (direct?.isConnected && matches(direct)) return direct;
    for (const element of matchingElements(document.body, MESSAGE_SELECTOR)) {
      if (element.isConnected && matches(element)) return element;
    }
    return null;
  }

  function findTriggerPillInMessage(messageElement, triggerEmoji) {
    if (!messageElement || !messageElement.isConnected) return null;
    for (const pill of matchingElements(messageElement, PILL_SELECTOR)) {
      if (elementMatchesTriggerEmoji(pill, triggerEmoji)) return pill;
    }
    return null;
  }

  function buildReactionMessage(snapshot, given) {
    const message = {
      type: EXTERNAL_REACTION_MESSAGE_TYPE,
      externalReaction: EXTERNAL_REACTION_ID,
      given,
      address: snapshot.address,
    };
    if (typeof snapshot.title === "string" && snapshot.title) {
      message.title = snapshot.title.slice(0, 300);
    }
    if (given) {
      if (Array.isArray(snapshot.media) && snapshot.media.length > 0) {
        message.media = snapshot.media.slice(0, MAXIMUM_COPY_COUNT);
      }
      if (typeof snapshot.words === "string" && snapshot.words) {
        message.words = snapshot.words.slice(0, 100_000);
      }
    }
    return message;
  }

  function watchDiscordTriggerReactions() {
    if (!api?.runtime || api.extension?.inIncognitoContext) return;
    const isLive = () => Boolean(api.runtime?.id);
    const existing = globalThis.universalLikeButtonDiscordWatcher;
    if (existing?.isLive()) return;
    existing?.dispose();
    if (!isLive()) return;

    let disposed = false;
    let isRecorded = false;
    let triggerEmoji = DEFAULT_DISCORD_SAVE_EMOJI;
    let includeDirectMessages = false;
    let pendingPicker = null;
    const activeCleanups = new Set();
    let settings;

    function clearPendingPicker() {
      if (!pendingPicker) return;
      clearTimeout(pendingPicker.timer);
      pendingPicker = null;
    }

    function dispose() {
      if (disposed) return;
      disposed = true;
      clearPendingPicker();
      for (const cleanup of [...activeCleanups]) cleanup();
      activeCleanups.clear();
      settings?.dispose();
      document.removeEventListener("visibilitychange", onVisibilityChange);
      window.removeEventListener("click", onClick, { capture: true });
      window.removeEventListener("keydown", onKeyDown, { capture: true });
      window.removeEventListener("popstate", onNavigation);
      window.removeEventListener("hashchange", onNavigation);
      if (globalThis.universalLikeButtonDiscordWatcher === handle) {
        delete globalThis.universalLikeButtonDiscordWatcher;
      }
    }

    function ensureLive() {
      if (disposed || !isLive()) {
        dispose();
        return false;
      }
      return true;
    }

    function report(message) {
      if (!ensureLive()) return;
      try {
        Promise.resolve(api.runtime.sendMessage(message)).catch(() => {});
      } catch {
        dispose();
      }
    }

    function askWhatIsRecorded() {
      if (!ensureLive()) return;
      try {
        Promise.resolve(api.runtime.sendMessage({ type: RECORDED_CHECK_MESSAGE_TYPE })).catch(() => {});
      } catch {
        dispose();
      }
    }

    function observeMessageTransition({ info, expectedEmoji, wasActive, expectAdditionOnly }) {
      const route = location.pathname;
      const initialMessage = findMessageByIdentity(info);
      if (!initialMessage) return;

      let done = false;
      let quietTimer = null;
      let deadlineTimer = null;
      let observer = null;

      function cleanup() {
        if (done) return;
        done = true;
        clearTimeout(quietTimer);
        clearTimeout(deadlineTimer);
        quietTimer = null;
        deadlineTimer = null;
        observer?.disconnect();
        observer = null;
        activeCleanups.delete(cleanup);
      }

      function evaluateState() {
        const mounted = location.pathname === route ? findMessageByIdentity(info) : null;
        // Guard against virtualized row unmount or channel navigation: never emit a false withdrawal.
        if (!mounted || !mounted.isConnected) return { settled: false, unmounted: true };
        const currentPill = findTriggerPillInMessage(mounted, expectedEmoji);
        if (currentPill) {
          const nowActive = pillIsActive(currentPill);
          if (nowActive === null) return { settled: false, unmounted: false };
          if (expectAdditionOnly) {
            return nowActive && !wasActive
              ? { settled: true, given: true, mounted }
              : { settled: false, unmounted: false };
          }
          if (nowActive !== wasActive) {
            return { settled: true, given: nowActive, mounted };
          }
          return { settled: false, unmounted: false };
        }
        // The pill itself unmounted while the exact same (channel, messageId) stayed mounted:
        // that is a real last-pill withdrawal, not a virtualized row unmount.
        if (!expectAdditionOnly && wasActive === true) {
          return { settled: true, given: false, mounted };
        }
        return { settled: false, unmounted: false };
      }

      function finish(isDeadline) {
        if (done || !ensureLive() || !isRecorded) {
          cleanup();
          return;
        }
        if (info.isDirectMessage && !includeDirectMessages) {
          cleanup();
          return;
        }
        const outcome = evaluateState();
        if (outcome.unmounted) {
          cleanup();
          return;
        }
        if (!outcome.settled) {
          if (isDeadline) cleanup();
          return;
        }
        const payloadSnapshot = outcome.given ? extractPost(outcome.mounted, info) : { address: info.permalink };
        cleanup();
        report(buildReactionMessage(payloadSnapshot, outcome.given));
      }

      function scheduleQuietCheck() {
        if (done || !ensureLive()) {
          cleanup();
          return;
        }
        const outcome = evaluateState();
        if (outcome.unmounted) {
          cleanup();
          return;
        }
        if (outcome.settled) {
          clearTimeout(quietTimer);
          quietTimer = setTimeout(() => finish(false), SETTLE_QUIET_MS);
        } else {
          clearTimeout(quietTimer);
          quietTimer = null;
        }
      }

      if (typeof MutationObserver === "function") {
        observer = new MutationObserver(scheduleQuietCheck);
        observer.observe(initialMessage, {
          subtree: true,
          childList: true,
          attributes: true,
          attributeFilter: ["aria-pressed", "class", "aria-label"],
        });
      }
      deadlineTimer = setTimeout(() => finish(true), SETTLE_DELAY_MS);
      activeCleanups.add(cleanup);
    }

    function onNavigation() {
      clearPendingPicker();
    }

    function onKeyDown(event) {
      if (!event.isTrusted || !ensureLive()) return;
      if (event.key === "Escape") {
        clearPendingPicker();
      }
    }

    function onClick(event) {
      if (!event.isTrusted || !ensureLive() || !isRecorded) return;
      const target = event.target instanceof Element ? event.target : null;
      if (!target) return;

      // Step 2: Confirm trigger-emoji click inside a detached portaled emoji picker.
      const pickerContainer = target.closest(PICKER_CONTAINER_SELECTOR);
      if (pickerContainer) {
        if (!pendingPicker) return;
        if (location.pathname !== pendingPicker.route) {
          clearPendingPicker();
          return;
        }
        const item = target.closest(PICKER_ITEM_SELECTOR);
        if (!item || !pickerContainer.contains(item)) return;
        const bound = pendingPicker;
        if (elementMatchesTriggerEmoji(item, bound.triggerEmoji)) {
          clearPendingPicker();
          if (bound.info.isDirectMessage && !includeDirectMessages) return;
          if (!findMessageByIdentity(bound.info)) return;
          observeMessageTransition({
            info: bound.info,
            expectedEmoji: bound.triggerEmoji,
            wasActive: bound.wasAlreadyActive,
            expectAdditionOnly: true,
          });
        }
        return;
      }

      // Clicking outside a detached picker (backdrop or another control) cancels any pending binding.
      clearPendingPicker();

      const messageElement = target.closest(MESSAGE_SELECTOR);
      if (!messageElement) return;

      // Enforce DM exclusion before reading any message text or attachments.
      const route = CHANNEL_PATH.exec(location.pathname);
      if (!route || (route[1] === "@me" && !includeDirectMessages)) return;
      const info = messageAddressOf(messageElement, route);
      if (!info) return;

      // Path A: Direct click on an inline reaction pill matching the trigger emoji.
      const pill = target.closest(PILL_SELECTOR);
      if (pill && messageElement.contains(pill)) {
        if (!elementMatchesTriggerEmoji(pill, triggerEmoji)) return;
        const wasActive = pillIsActive(pill);
        if (wasActive === null) return;
        observeMessageTransition({
          info,
          expectedEmoji: triggerEmoji,
          wasActive,
          expectAdditionOnly: false,
        });
        return;
      }

      // Path B Step 1: Click on a message's "Add Reaction" opener binds (channel, messageId) for 15s.
      const opener = isAddReactionOpener(target);
      if (opener && messageElement.contains(opener)) {
        const existingPill = findTriggerPillInMessage(messageElement, triggerEmoji);
        const wasAlreadyActive = existingPill ? pillIsActive(existingPill) === true : false;
        const activeEmoji = triggerEmoji;
        pendingPicker = {
          info,
          triggerEmoji: activeEmoji,
          wasAlreadyActive,
          route: location.pathname,
          timer: setTimeout(clearPendingPicker, PICKER_BIND_TIMEOUT_MS),
        };
        return;
      }

      // Path C: Quick-react hover button directly inside the message toolbar matching trigger emoji.
      const quickButton = target.closest("button, [role='button']");
      if (
        quickButton &&
        messageElement.contains(quickButton) &&
        !quickButton.hasAttribute("aria-pressed") &&
        !quickButton.closest("[id^='message-content-']") &&
        elementMatchesTriggerEmoji(quickButton, triggerEmoji)
      ) {
        const existingPill = findTriggerPillInMessage(messageElement, triggerEmoji);
        const wasAlreadyActive = existingPill ? pillIsActive(existingPill) === true : false;
        observeMessageTransition({
          info,
          expectedEmoji: triggerEmoji,
          wasActive: wasAlreadyActive,
          expectAdditionOnly: true,
        });
      }
    }

    let lastVisibilityCheckAt = 0;
    function onVisibilityChange() {
      if (!ensureLive()) return;
      if (document.visibilityState === "visible") {
        const now = Date.now();
        if (now - lastVisibilityCheckAt < VISIBILITY_CHECK_INTERVAL_MS) return;
        lastVisibilityCheckAt = now;
        askWhatIsRecorded();
      }
    }

    const handle = { isLive, dispose };

    settings = observeLocalSettings([
      EXTERNAL_REACTIONS_SETTING_KEY,
      DISCORD_SAVE_EMOJI_SETTING_KEY,
      DISCORD_INCLUDE_DMS_SETTING_KEY,
    ], (stored) => {
      if (!ensureLive()) return;
      isRecorded = stored[EXTERNAL_REACTIONS_SETTING_KEY]?.[EXTERNAL_REACTION_ID] === true;
      triggerEmoji = normalizeDiscordSaveEmoji(stored[DISCORD_SAVE_EMOJI_SETTING_KEY]);
      includeDirectMessages = stored[DISCORD_INCLUDE_DMS_SETTING_KEY] === true;
      if (!isRecorded || (pendingPicker?.info.isDirectMessage && !includeDirectMessages)) clearPendingPicker();
    });

    askWhatIsRecorded();
    document.addEventListener("visibilitychange", onVisibilityChange);
    window.addEventListener("click", onClick, { capture: true, passive: true });
    window.addEventListener("keydown", onKeyDown, { capture: true, passive: true });
    window.addEventListener("popstate", onNavigation);
    window.addEventListener("hashchange", onNavigation);

    globalThis.universalLikeButtonDiscordWatcher = handle;
  }

  watchDiscordTriggerReactions();
})();
