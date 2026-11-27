// SPDX-License-Identifier: MIT
// The page opened when the extension is added: it asks, once, for browser permission
// to run the pointer capture bar across all sites outside the six statically bundled sites.

import {
  ALL_SITES,
  CAPTURE_BAR_SETTING_KEY,
  normalizeCaptureBarConfiguration,
  sendToHost,
  setCaptureBarConfigurationRequest,
} from "./protocol.js";

const api = globalThis.browser ?? globalThis.chrome;
const choices = document.getElementById("choices");
const statusElement = document.getElementById("status");

const GRANTED_TEXT = "Done. Right-click an image, video, link, post, block, selection, or page on any site to see your reactions.";
const DECLINED_TEXT = "The reactions stay in the right-click menu under Save with reaction, and the bar works on X, Bluesky, Reddit, YouTube, GitHub, and Pinterest. To enable all sites later, use the extension's toolbar popup.";

function showGranted() {
  choices.hidden = true;
  statusElement.textContent = GRANTED_TEXT;
}

document.getElementById("allow").addEventListener("click", async (event) => {
  if (!event.isTrusted) return;
  const granted = await api.permissions.request({ origins: ALL_SITES });
  if (!granted) {
    statusElement.textContent = DECLINED_TEXT;
    return;
  }
  const stored = (await api.storage.local.get(CAPTURE_BAR_SETTING_KEY))[CAPTURE_BAR_SETTING_KEY];
  const updated = normalizeCaptureBarConfiguration({ ...stored, siteScope: "all-sites" });
  await api.storage.local.set({ [CAPTURE_BAR_SETTING_KEY]: updated });
  await sendToHost(api, setCaptureBarConfigurationRequest({ siteScope: "all-sites" })).catch(() => {});
  showGranted();
});

document.getElementById("decline").addEventListener("click", () => {
  choices.hidden = true;
  statusElement.textContent = DECLINED_TEXT;
});

if (await api.permissions.contains({ origins: ALL_SITES })) showGranted();
