// Shared classic-script utilities and protocol constants exposed on `globalThis.universalLikeButtonCommon`
// so content scripts (`mediaBar.js`, `reactionWatcher.js`, `pageCopy.js`, `xDom.js`,
// and per-site reaction scripts) share one implementation with zero build step.

(() => {
  // A copy left in a page by the extension as it was before an update or a reload can
  // no longer reach it, and what it left here holds that copy's dead connection. Only
  // a copy that still reaches the extension is kept; any other is replaced, so the
  // scripts put into the page after this one are not given a connection that is gone.
  if (globalThis.universalLikeButtonCommon?.api?.runtime?.id) return;

  const api = globalThis.browser ?? globalThis.chrome;

  const MEDIA_BAR_REACTIONS_MESSAGE_TYPE = "media-bar-reactions";
  const MEDIA_BAR_SAVE_MESSAGE_TYPE = "media-bar-save";
  const PAGE_COPY_MESSAGE_TYPE = "page-copy";
  const EXTERNAL_REACTION_MESSAGE_TYPE = "external-reaction";
  const EXTERNAL_REACTIONS_SETTING_KEY = "externalReactions";
  const RECORDED_CHECK_MESSAGE_TYPE = "external-reactions-recorded-check";
  const POSTS_SEEN_SETTING_KEY = "countsPostsSeen";
  const POSTS_SEEN_MESSAGE_TYPE = "posts-seen";
  const REACTION_COUNTED_MESSAGE_TYPE = "reaction-counted";

  const MAXIMUM_SEEN_ADDRESSES = 200;
  const MAXIMUM_COPY_COUNT = 4;
  const MAXIMUM_TEXT_LENGTH = 200;

  /** Parses `href` (optionally against `base`), returning `null` instead of throwing. */
  function parseURL(href, base) {
    if (typeof href !== "string" || !href) return null;
    try {
      return base === undefined ? new URL(href) : new URL(href, base);
    } catch {
      return null;
    }
  }

  /** Whether an address is one the application can fetch: http or https. */
  function isWebAddress(address) {
    return typeof address === "string" && /^https?:\/\/[^/]/i.test(address);
  }

  /** An address without its query or hash, for telling whether two name the same file. */
  function withoutQuery(address) {
    const url = parseURL(address);
    return url ? url.origin + url.pathname : null;
  }

  /** The element drawing a reaction: the picture the application sent, or the symbol. */
  function reactionFace(reaction, doc = document) {
    if (typeof reaction?.picture === "string" && reaction.picture.startsWith("data:image/")) {
      const image = doc.createElement("img");
      image.src = reaction.picture;
      image.alt = "";
      image.className = "picture";
      return image;
    }
    const symbol = doc.createElement("span");
    symbol.textContent = reaction?.symbol ?? "";
    return symbol;
  }

  /** Text with every run of blank space made one space, and none at its ends. */
  function collapsed(text) {
    return (text ?? "").replace(/\s+/g, " ").trim();
  }

  /** Text cut to a length, with a mark that more followed. */
  function shortened(text, length) {
    return text.length > length ? `${text.slice(0, length - 1).trimEnd()}…` : text;
  }

  globalThis.universalLikeButtonCommon = {
    api,
    MEDIA_BAR_REACTIONS_MESSAGE_TYPE,
    MEDIA_BAR_SAVE_MESSAGE_TYPE,
    PAGE_COPY_MESSAGE_TYPE,
    EXTERNAL_REACTION_MESSAGE_TYPE,
    EXTERNAL_REACTIONS_SETTING_KEY,
    RECORDED_CHECK_MESSAGE_TYPE,
    POSTS_SEEN_SETTING_KEY,
    POSTS_SEEN_MESSAGE_TYPE,
    REACTION_COUNTED_MESSAGE_TYPE,
    MAXIMUM_SEEN_ADDRESSES,
    MAXIMUM_COPY_COUNT,
    MAXIMUM_TEXT_LENGTH,
    parseURL,
    isWebAddress,
    withoutQuery,
    reactionFace,
    collapsed,
    shortened,
  };
})();
