// The page opened when the extension is added: it asks, once, for leave to read the
// sites the person visits, which the reaction bar needs on every site but X. The
// browser shows its own prompt only for a click on the page, so the request is made
// straight from the button's click. Declining leaves the right-click menu, which
// needs no such leave; the toolbar popup can ask again.

import { ALL_SITES, REACTION_BAR_SETTING_KEY } from "./protocol.js";

const api = globalThis.browser ?? globalThis.chrome;
const choices = document.getElementById("choices");
const statusElement = document.getElementById("status");

/** What the page says once the bar is shown on every site. */
const GRANTED_TEXT = "Done. Right-click an image, a video, a link or selected text on any site to see your reactions.";
/** What the page says when the person declines, here or at the browser's prompt. */
const DECLINED_TEXT = "The reactions stay in the right-click menu, under Save with reaction. To show them beside the pointer later, use the switch in the extension's toolbar popup.";

function showGranted() {
  choices.hidden = true;
  statusElement.textContent = GRANTED_TEXT;
}

document.getElementById("allow").addEventListener("click", async () => {
  // Asked first, while the click still counts as the person's.
  const granted = await api.permissions.request({ origins: ALL_SITES });
  if (!granted) {
    statusElement.textContent = DECLINED_TEXT;
    return;
  }
  await api.storage.local.set({ [REACTION_BAR_SETTING_KEY]: true });
  showGranted();
});

document.getElementById("decline").addEventListener("click", () => {
  choices.hidden = true;
  statusElement.textContent = DECLINED_TEXT;
});

if (await api.permissions.contains({ origins: ALL_SITES })) showGranted();
