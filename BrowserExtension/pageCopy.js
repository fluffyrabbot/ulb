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
    ALL_SITES_ACCESS_KEY,
    CAPTURE_BAR_SETTING_KEY,
    CLIPBOARD_ORIGIN_SETTING_KEY,
    DISCORD_INCLUDE_DMS_SETTING_KEY,
    EXTENSION_VERSION,
    PAGE_COPY_MESSAGE_TYPE,
    isDiscordDirectMessagePage,
    isPassiveSiteAllowed,
    normalizeCaptureBarConfiguration,
    observeLocalSettings,
  } = globalThis.universalLikeButtonCommon;
  if (api.extension?.inIncognitoContext) return;
  const previous = globalThis.universalLikeButtonPageCopy;
  if (previous?.isLive() && previous.version === EXTENSION_VERSION) return;
  previous?.dispose?.();

  let disposed = false;
  let listening = false;
  let includeDiscordDirectMessages = false;
  let noting = false;
  let configuration;
  let allSitesAccess = false;
  const isLive = () => !disposed && Boolean(api.runtime?.id);

  function allowed() {
    return noting && isPassiveSiteAllowed(configuration, location.href, allSitesAccess);
  }

  function setListening(enabled) {
    if (listening === enabled) return;
    listening = enabled;
    for (const type of ["copy", "cut"]) {
      if (enabled) document.addEventListener(type, tellOfCopy, true);
      else document.removeEventListener(type, tellOfCopy, true);
    }
  }

  function dispose() {
    disposed = true;
    setListening(false);
    settings.dispose();
  }

  function tellOfCopy(event) {
    if (!isLive()) {
      dispose();
      return;
    }
    if (!event.isTrusted || !allowed() || (!includeDiscordDirectMessages && isDiscordDirectMessagePage(location.href))) return;
    try {
      Promise.resolve(api.runtime.sendMessage({ type: PAGE_COPY_MESSAGE_TYPE, time: Date.now() })).catch(() => {});
    } catch {
      dispose();
    }
  }

  const settings = observeLocalSettings([
    ALL_SITES_ACCESS_KEY, CAPTURE_BAR_SETTING_KEY, CLIPBOARD_ORIGIN_SETTING_KEY, DISCORD_INCLUDE_DMS_SETTING_KEY,
  ], (stored) => {
    if (!isLive()) {
      dispose();
      return;
    }
    configuration = normalizeCaptureBarConfiguration(stored[CAPTURE_BAR_SETTING_KEY]);
    allSitesAccess = stored[ALL_SITES_ACCESS_KEY] === true;
    noting = stored[CLIPBOARD_ORIGIN_SETTING_KEY] === true;
    includeDiscordDirectMessages = stored[DISCORD_INCLUDE_DMS_SETTING_KEY] === true;
    setListening(allowed());
  });
  globalThis.universalLikeButtonPageCopy = { isLive, version: EXTENSION_VERSION, dispose };
})();
