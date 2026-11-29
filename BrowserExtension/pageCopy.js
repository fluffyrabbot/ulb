// SPDX-License-Identifier: MIT
// Tells the service worker when something is copied or cut on the page, so that the
// application, while it notes where the clipboard's contents came from, knows the page
// a copy was made on. Only the time is sent; the service worker adds the page's address
// and title. What was copied is never read here, and nothing is told from a private
// window.
//
// It runs only while the application was last heard to note where the clipboard came
// from, which is off until the person turns it on there. It adds a listener to the
// page and changes none of it: it neither cancels the copy nor stops it.
//
// The browser runs this as a classic script, so it may not import; the message type is
// the one named in protocol.js.

(() => {
  const {
    api,
    PAGE_COPY_MESSAGE_TYPE,
    DISCORD_INCLUDE_DMS_SETTING_KEY,
  } = globalThis.universalLikeButtonCommon;
  if (api.extension?.inIncognitoContext) return;
  /** Whether this copy of the script can still reach its extension, which a reload or removal ends. */
  const isLive = () => Boolean(api.runtime?.id);
  // A page given the script twice, when it is registered and again as an open tab, keeps the first.
  if (globalThis.universalLikeButtonPageCopy?.isLive()) return;
  globalThis.universalLikeButtonPageCopy = { isLive };

  let includeDiscordDirectMessages = false;
  let onStorageChanged = null;
  if (api.storage?.local && DISCORD_INCLUDE_DMS_SETTING_KEY) {
    try {
      Promise.resolve(api.storage.local.get([DISCORD_INCLUDE_DMS_SETTING_KEY]))
        .then((stored) => {
          if (isLive()) {
            includeDiscordDirectMessages = stored?.[DISCORD_INCLUDE_DMS_SETTING_KEY] === true;
          }
        })
        .catch(() => {});
      if (api.storage.onChanged?.addListener) {
        onStorageChanged = (changes, area) => {
          if (!isLive()) {
            try { api.storage.onChanged.removeListener(onStorageChanged); } catch {}
            return;
          }
          if (area === "local" && Object.hasOwn(changes, DISCORD_INCLUDE_DMS_SETTING_KEY)) {
            includeDiscordDirectMessages = changes[DISCORD_INCLUDE_DMS_SETTING_KEY].newValue === true;
          }
        };
        api.storage.onChanged.addListener(onStorageChanged);
      }
    } catch {
      // Extension context may be unavailable in tests or after reload.
    }
  }

  function isExcludedDirectMessagePage() {
    if (includeDiscordDirectMessages) return false;
    return typeof location !== "undefined" &&
      location.hostname?.toLowerCase() === "discord.com" &&
      location.pathname?.startsWith("/channels/@me");
  }

  function tellOfCopy(event) {
    if (!event.isTrusted) return;
    if (isExcludedDirectMessagePage()) return;
    if (!isLive()) {
      document.removeEventListener("copy", tellOfCopy, true);
      document.removeEventListener("cut", tellOfCopy, true);
      if (onStorageChanged) {
        try { api.storage?.onChanged?.removeListener(onStorageChanged); } catch {}
      }
      return;
    }
    try {
      // No answer is waited for; a worker that cannot be reached is told nothing.
      Promise.resolve(api.runtime.sendMessage({ type: PAGE_COPY_MESSAGE_TYPE, time: Date.now() })).catch(() => {});
    } catch {
      // The extension went away between the check and the message.
    }
  }

  document.addEventListener("copy", tellOfCopy, true);
  document.addEventListener("cut", tellOfCopy, true);
})();
