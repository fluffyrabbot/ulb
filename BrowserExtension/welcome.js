// SPDX-License-Identifier: MIT
// The page opened when the extension is added: it asks, once, for browser permission
// to run the pointer capture bar across all sites outside the seven statically bundled sites.

import {
  ALL_SITES,
  requestHostSettings,
  setCaptureBarConfigurationRequest,
} from "./protocol.js";

const api = globalThis.browser ?? globalThis.chrome;
const choices = document.getElementById("choices");
const statusElement = document.getElementById("status");
const allowButton = document.getElementById("allow");

const GRANTED_TEXT = "Browser access granted. The application enabled the capture bar on all sites.";
const DECLINED_TEXT = "The reactions stay in the right-click menu under Save with reaction, and the bar works on X, Bluesky, Reddit, YouTube, GitHub, Pinterest, and Discord. To enable all sites later, use the extension's toolbar popup.";

function showGranted() {
  choices.hidden = true;
  statusElement.textContent = GRANTED_TEXT;
}

allowButton.addEventListener("click", async (event) => {
  if (!event.isTrusted) return;
  allowButton.disabled = true;
  try {
    const granted = await api.permissions.request({ origins: ALL_SITES });
    if (!granted) {
      statusElement.textContent = DECLINED_TEXT;
      return;
    }
    statusElement.textContent = "Browser access granted. Waiting for the application.";
    const reply = await requestHostSettings(api, setCaptureBarConfigurationRequest({ siteScope: "all-sites" }));
    if (reply.ok === true) showGranted();
    else statusElement.textContent = `Browser access granted. The application did not enable the capture bar on all sites. ${reply.error ?? ""}`.trim();
  } catch {
    statusElement.textContent = "Browser access could not be requested.";
  } finally {
    allowButton.disabled = false;
  }
});

document.getElementById("decline").addEventListener("click", () => {
  choices.hidden = true;
  statusElement.textContent = DECLINED_TEXT;
});

if (await api.permissions.contains({ origins: ALL_SITES })) {
  statusElement.textContent = "Browser access is already granted. Click “Show reactions on every site” to turn on the capture bar in Universal Like Button.";
}
