// The toolbar popup: one button per reaction, each saving the page in the active tab.

import {
  CONNECTED_MESSAGE_TYPE,
  isWebAddress,
  listReactionsRequest,
  reactionFace,
  saveRequestForPage,
  sendToHost,
} from "./protocol.js";

const api = globalThis.browser ?? globalThis.chrome;
const reactionsElement = document.getElementById("reactions");
const statusElement = document.getElementById("status");

function showStatus(text, kind = "information") {
  statusElement.textContent = text;
  statusElement.dataset.kind = kind;
}

function setButtonsDisabled(disabled) {
  for (const button of reactionsElement.querySelectorAll("button")) button.disabled = disabled;
}

async function react(reaction, tab, button) {
  setButtonsDisabled(true);
  const reply = await sendToHost(api, saveRequestForPage(tab, reaction.id));
  if (!reply.ok) {
    showStatus(reply.error ?? "The page was not saved.", "error");
    setButtonsDisabled(false);
    return;
  }
  button.dataset.saved = "";
  showStatus(`Saved under ${reaction.title}.`);
  setTimeout(() => window.close(), 800);
}

async function start() {
  const [tab] = await api.tabs.query({ active: true, currentWindow: true });
  const reply = await sendToHost(api, listReactionsRequest());
  if (!reply.ok || !Array.isArray(reply.reactions)) {
    const message = reply.error ?? "The reactions could not be loaded.";
    showStatus(reply.detail ? `${message} (${reply.detail})` : message, "error");
    return;
  }
  // The context menu may still say the application is missing; let the worker rebuild it.
  // The reactions may have changed since the menu was built; the revision tells the worker.
  const connected = typeof reply.revision === "string" ? { type: CONNECTED_MESSAGE_TYPE, revision: reply.revision } : { type: CONNECTED_MESSAGE_TYPE };
  api.runtime.sendMessage(connected).catch(() => {});
  const canSave = isWebAddress(tab?.url);
  for (const reaction of reply.reactions) {
    const button = document.createElement("button");
    button.type = "button";
    button.append(reactionFace(document, reaction));
    button.title = reaction.title;
    button.setAttribute("aria-label", reaction.title);
    button.disabled = !canSave;
    button.addEventListener("click", () => react(reaction, tab, button));
    reactionsElement.append(button);
  }
  if (!canSave) showStatus("Only pages with an http or https address can be saved.");
}

start();
