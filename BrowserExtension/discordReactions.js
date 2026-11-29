// SPDX-License-Identifier: MIT
// Discord Web Tier-1 capture adapter (`discord.com`): extracts right-clicked message
// attachments, message transcripts (with code blocks and quoted replies), and external
// embed links with canonical message permalinks (`https://discord.com/channels/...`)
// without scanning unclicked rows. Never emits post-impression counts.

(() => {
  const {
    MAXIMUM_COPY_COUNT,
    MAXIMUM_TEXT_LENGTH,
    collapsed,
    isWebAddress,
    matchingElements,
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

  /** Resolves `(guild, channel, message)` and canonical permalink for a Discord message node. */
  function messageAddressOf(messageElement) {
    if (!messageElement) return null;

    // 1. Check explicit permalink anchor inside the message if present.
    for (const link of matchingElements(messageElement, "a[href*='/channels/']")) {
      const parsed = parseURL(link.getAttribute("href"), location.href);
      if (!parsed || parsed.hostname.toLowerCase() !== "discord.com") continue;
      const match = CHANNEL_PATH.exec(parsed.pathname);
      if (match && match[3]) {
        return {
          guild: match[1],
          channel: match[2],
          message: match[3],
          permalink: `https://discord.com/channels/${match[1]}/${match[2]}/${match[3]}`,
          isDirectMessage: match[1] === "@me",
        };
      }
    }

    // 2. Derive from current tab route + message DOM id / data-list-item-id / data-message-id.
    const routeMatch = CHANNEL_PATH.exec(location.pathname);
    const guild = routeMatch?.[1] ?? null;
    const routeChannel = routeMatch?.[2] ?? null;
    if (!guild) return null;

    let channel = routeChannel;
    let messageId = null;

    const idMatch = MESSAGE_ID_ATTR.exec(messageElement.id || "");
    if (idMatch) {
      channel = idMatch[1];
      messageId = idMatch[2];
    } else {
      const listMatch = LIST_ITEM_ID_ATTR.exec(messageElement.getAttribute("data-list-item-id") || "");
      if (listMatch) {
        channel = listMatch[1];
        messageId = listMatch[2];
      } else {
        const attrId = messageElement.getAttribute("data-message-id") || "";
        if (SNOWFLAKE.test(attrId)) {
          messageId = attrId;
        }
      }
    }

    if (!channel || !messageId || !SNOWFLAKE.test(channel) || !SNOWFLAKE.test(messageId)) return null;
    return {
      guild,
      channel,
      message: messageId,
      permalink: `https://discord.com/channels/${guild}/${channel}/${messageId}`,
      isDirectMessage: guild === "@me",
    };
  }

  function authorOf(messageElement) {
    const usernameNode =
      messageElement.querySelector("[id^='message-username-']") ??
      messageElement.querySelector("h3 [role='button'], h3 span[class*='username'], span[class*='username']");
    const name = collapsed(usernameNode?.textContent);
    return name || null;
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

    for (const video of matchingElements(scope, "video")) {
      const source = video.currentSrc || video.src || video.querySelector("source[src]")?.src || "";
      add("video", source);
    }

    // Prefer original attachment anchor hrefs (cdn.discordapp.com) over resized proxy thumbnails.
    for (const anchor of matchingElements(scope, "a[href]")) {
      const href = anchor.getAttribute("href");
      if (!isDiscordAttachmentURL(href)) continue;
      const kind = mediaKindForURL(href, anchor.querySelector("video") ? "video" : "image");
      add(kind, href);
    }

    for (const img of matchingElements(scope, "img")) {
      const src = img.currentSrc || img.src || "";
      if (!isDiscordAttachmentURL(src)) continue;
      add("image", src);
    }

    return media;
  }

  function nodesAtPointer(path, x, y) {
    if (Array.isArray(path) && path.length > 0) return path;
    return typeof document.elementsFromPoint === "function" ? document.elementsFromPoint(x, y) : [];
  }

  function pointedAttachment(path, x, y, messageElement) {
    for (const node of nodesAtPointer(path, x, y)) {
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

  function pointedExternalLink(path, x, y, messageElement) {
    for (const node of nodesAtPointer(path, x, y)) {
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

  function extractPost(messageElement) {
    const info = messageAddressOf(messageElement);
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

  function findMessageAt(path, x, y) {
    for (const node of path) {
      if (node instanceof Element) {
        const found = node.closest(MESSAGE_SELECTOR);
        if (found) return found;
      }
    }
    if (typeof document.elementsFromPoint === "function") {
      for (const node of document.elementsFromPoint(x, y)) {
        if (node instanceof Element) {
          const found = node.closest(MESSAGE_SELECTOR);
          if (found) return found;
        }
      }
    }
    return null;
  }

  /** Tier-1 pointer capture candidates for a right-clicked Discord message. */
  function candidatesAt(_event, { path = [], x = 0, y = 0 } = {}) {
    const messageElement = findMessageAt(path, x, y);
    if (!messageElement) return [];
    const extracted = extractPost(messageElement);
    if (!extracted?.address) return [];

    const candidates = [];
    const pointedMedia = pointedAttachment(path, x, y, messageElement);
    if (pointedMedia) {
      candidates.push({
        family: "media",
        kind: pointedMedia.kind,
        source: "site",
        site: "discord",
        label: pointedMedia.kind === "video" ? "Video" : "Image",
        detail: extracted.author || "Discord",
        address: pointedMedia.address,
        pageURL: extracted.address,
        title: extracted.title,
      });
    }

    candidates.push({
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

    const externalLink = pointedExternalLink(path, x, y, messageElement);
    if (externalLink) {
      candidates.push({
        family: "links",
        kind: "link",
        source: "site",
        site: "discord",
        label: "Link",
        detail: "Discord",
        address: externalLink.address,
        pageURL: extracted.address,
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
})();
