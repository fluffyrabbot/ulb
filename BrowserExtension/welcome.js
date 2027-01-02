// SPDX-License-Identifier: MIT
// The page opened when the extension is added: it asks, once, for browser permission
// to run the pointer capture bar across all sites outside the seven statically bundled sites.

import {
  ALL_SITES,
  applyDocumentTranslations,
  requestHostSettings,
  setCaptureBarConfigurationRequest,
  t,
} from "./protocol.js";

const api = globalThis.browser ?? globalThis.chrome;
const choices = document.getElementById("choices");
const statusElement = document.getElementById("status");
const allowButton = document.getElementById("allow");

applyDocumentTranslations(document);

function showGranted() {
  choices.hidden = true;
  statusElement.textContent = t("welcome.granted");
}

allowButton.addEventListener("click", async (event) => {
  if (!event.isTrusted) return;
  allowButton.disabled = true;
  try {
    const granted = await api.permissions.request({ origins: ALL_SITES });
    if (!granted) {
      statusElement.textContent = t("welcome.declined");
      return;
    }
    statusElement.textContent = t("welcome.waiting");
    const reply = await requestHostSettings(api, setCaptureBarConfigurationRequest({ siteScope: "all-sites" }));
    if (reply.ok === true) showGranted();
    else statusElement.textContent = t("welcome.failed", { error: reply.error ?? "" }).trim();
  } catch {
    statusElement.textContent = t("welcome.error");
  } finally {
    allowButton.disabled = false;
  }
});

document.getElementById("decline").addEventListener("click", () => {
  choices.hidden = true;
  statusElement.textContent = t("welcome.declined");
});

if (await api.permissions.contains({ origins: ALL_SITES })) {
  statusElement.textContent = t("welcome.alreadyGranted");
}
