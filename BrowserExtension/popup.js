// The toolbar popup: one button per reaction, each saving the page in the active tab,
// and a switch for each external reaction the application can keep a record of. The
// switches are the application's setting: they show what it says and ask it to change.

import {
  CONNECTED_MESSAGE_TYPE,
  EXTERNAL_REACTIONS,
  EXTERNAL_REACTIONS_SETTING_KEY,
  isRecorded,
  isWebAddress,
  listReactionsRequest,
  reactionFace,
  recordedSetting,
  saveRequestForPage,
  sendToHost,
  setRecordedRequest,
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

/** The switch of each external reaction, by the reaction's identifier. */
const externalSwitches = new Map();
const unavailableElement = document.getElementById("external-unavailable");

/** Why the switches cannot be used when the application is not connected, and when it is an earlier one. */
const SWITCH_NEEDS_APPLICATION = "The switch is the application's setting, so it works once the application is connected.";
const SWITCH_NEEDS_UPDATE = "This application is from before the switch was its setting. Update it to turn a record on or off.";

/**
 * Shows the switches as a reply from the application says the setting stands, and lets
 * them be used. A reply that does not say leaves them as they were, unusable, with the
 * reason given. Returns whether the reply said.
 */
function showRecorded(reply) {
  const setting = recordedSetting(reply);
  for (const [identifier, box] of externalSwitches) {
    if (setting) box.checked = setting[identifier];
    box.disabled = !setting;
  }
  unavailableElement.hidden = Boolean(setting);
  if (!setting) unavailableElement.textContent = reply?.ok ? SWITCH_NEEDS_UPDATE : SWITCH_NEEDS_APPLICATION;
  return Boolean(setting);
}

/** Asks the application to turn a record on or off, and shows what it then says. */
async function setRecorded(reaction, box) {
  const wanted = box.checked;
  box.disabled = true;
  const reply = await sendToHost(api, setRecordedRequest(reaction.identifier, wanted));
  // An application that did not answer has changed nothing.
  if (!showRecorded(reply)) box.checked = !wanted;
  if (!reply.ok) showStatus(reply.error ?? "The record was not turned on or off.", "error");
}

/**
 * Makes a switch for each external reaction, showing what the application was last
 * heard to record. They cannot be used until the application says how its setting
 * stands now.
 */
async function makeExternalSwitches() {
  const switches = document.getElementById("external-switches");
  const stored = await api.storage.local.get(EXTERNAL_REACTIONS_SETTING_KEY);
  for (const reaction of EXTERNAL_REACTIONS) {
    const label = document.createElement("label");
    const box = document.createElement("input");
    box.type = "checkbox";
    box.checked = isRecorded(stored[EXTERNAL_REACTIONS_SETTING_KEY], reaction.identifier);
    box.disabled = true;
    box.addEventListener("change", () => setRecorded(reaction, box));
    const text = document.createElement("span");
    text.textContent = reaction.label;
    label.append(box, text);
    switches.append(label);
    externalSwitches.set(reaction.identifier, box);
  }
}

async function start() {
  await makeExternalSwitches().catch((error) => console.warn("The record's switches could not be shown:", error));
  const [tab] = await api.tabs.query({ active: true, currentWindow: true });
  const reply = await sendToHost(api, listReactionsRequest());
  showRecorded(reply);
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
