// The toolbar popup: one button per reaction, each saving the page in the active tab,
// the switches of what the application records of reactions given on sites: one
// over every record, and one for each gesture under its site; and the switch of the
// count of posts seen. The switches are the application's setting: they show what it
// says and ask it to change.

import {
  CONNECTED_MESSAGE_TYPE,
  EXTERNAL_REACTIONS,
  EXTERNAL_REACTIONS_SETTING_KEY,
  POSTS_SEEN_SETTING_KEY,
  isCounting,
  isRecorded,
  isWebAddress,
  listReactionsRequest,
  reactionFace,
  recordingSwitches,
  saveRequestForPage,
  sendToHost,
  setCountingSeenRequest,
  setRecordedRequest,
  setRecordingRequest,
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

/** The switch over every record, and the switch of each external reaction, by the reaction's identifier. */
const recordingSwitch = document.getElementById("recording");
const externalSwitches = new Map();
const unavailableElement = document.getElementById("external-unavailable");

/** Why the switches cannot be used when the application is not connected, and when it is an earlier one. */
const SWITCH_NEEDS_APPLICATION = "The switches are the application's setting, so they work once the application is connected.";
const SWITCH_NEEDS_UPDATE = "This application is from before the switches were its setting. Update it to turn a record on or off.";
const SWITCH_OVER_ALL_NEEDS_UPDATE = "This application is from before there was one switch over every record. Update it to use that switch.";

/**
 * Shows the switches as a reply from the application says the setting stands, and lets
 * them be used. A reply that does not say leaves them as they were, unusable, with the
 * reason given. While nothing is recorded, each reaction's own switch shows how it
 * stands and waits for the one over all. Returns whether the reply said.
 */
function showRecorded(reply) {
  const switches = recordingSwitches(reply);
  // An application from before the switch over all records whatever its own switches say.
  const isRecording = switches ? switches.recording ?? true : false;
  if (switches) recordingSwitch.checked = isRecording;
  recordingSwitch.disabled = !switches || switches.recording === null;
  for (const [identifier, box] of externalSwitches) {
    if (switches) box.checked = switches.included[identifier];
    box.disabled = !switches || !isRecording;
  }
  const reason = !switches
    ? reply?.ok
      ? SWITCH_NEEDS_UPDATE
      : SWITCH_NEEDS_APPLICATION
    : switches.recording === null
      ? SWITCH_OVER_ALL_NEEDS_UPDATE
      : null;
  unavailableElement.hidden = reason === null;
  unavailableElement.textContent = reason ?? "";
  return Boolean(switches);
}

/** Asks the application to change a switch, and shows what it then says. */
async function setSwitch(box, request) {
  const wanted = box.checked;
  recordingSwitch.disabled = true;
  for (const each of externalSwitches.values()) each.disabled = true;
  const reply = await sendToHost(api, request);
  // An application that did not answer has changed nothing.
  if (!showRecorded(reply)) box.checked = !wanted;
  if (!reply.ok) showStatus(reply.error ?? "The record was not turned on or off.", "error");
}

/**
 * Makes a switch for each external reaction, under the site it is given on, showing
 * what the application was last heard to record. They cannot be used until the
 * application says how its setting stands now.
 */
async function makeExternalSwitches() {
  const switches = document.getElementById("external-switches");
  const stored = (await api.storage.local.get(EXTERNAL_REACTIONS_SETTING_KEY))[EXTERNAL_REACTIONS_SETTING_KEY];
  recordingSwitch.checked = EXTERNAL_REACTIONS.some((reaction) => isRecorded(stored, reaction.identifier));
  recordingSwitch.setAttribute("aria-label", "Record reactions given on sites");
  recordingSwitch.addEventListener("change", () => setSwitch(recordingSwitch, setRecordingRequest(recordingSwitch.checked)));
  const sites = new Map();
  for (const reaction of EXTERNAL_REACTIONS) {
    let group = sites.get(reaction.site);
    if (!group) {
      group = document.createElement("fieldset");
      const legend = document.createElement("legend");
      legend.textContent = `On ${reaction.site}`;
      group.append(legend);
      switches.append(group);
      sites.set(reaction.site, group);
    }
    const label = document.createElement("label");
    const box = document.createElement("input");
    box.type = "checkbox";
    box.checked = isRecorded(stored, reaction.identifier);
    box.disabled = true;
    box.addEventListener("change", () => setSwitch(box, setRecordedRequest(reaction.identifier, box.checked)));
    const text = document.createElement("span");
    text.textContent = reaction.label;
    label.append(box, text);
    group.append(label);
    externalSwitches.set(reaction.identifier, box);
  }
}

/** The switch of the count of posts seen, which an application from before the count does not offer. */
const countingSwitch = document.getElementById("counting");

/** Shows the count's switch as a reply says it stands, and lets it be used when the reply says. Returns whether it said. */
function showCounting(reply) {
  const says = typeof reply?.countsPostsSeen === "boolean";
  if (says) countingSwitch.checked = reply.countsPostsSeen;
  countingSwitch.disabled = !says;
  return says;
}

async function makeCountingSwitch() {
  const stored = (await api.storage.local.get(POSTS_SEEN_SETTING_KEY))[POSTS_SEEN_SETTING_KEY];
  countingSwitch.checked = isCounting(stored);
  countingSwitch.addEventListener("change", async () => {
    const wanted = countingSwitch.checked;
    countingSwitch.disabled = true;
    const reply = await sendToHost(api, setCountingSeenRequest(wanted));
    if (!showCounting(reply)) countingSwitch.checked = !wanted;
    if (!reply.ok) showStatus(reply.error ?? "The count was not turned on or off.", "error");
  });
}

async function start() {
  await makeExternalSwitches().catch((error) => console.warn("The record's switches could not be shown:", error));
  await makeCountingSwitch().catch((error) => console.warn("The count's switch could not be shown:", error));
  const [tab] = await api.tabs.query({ active: true, currentWindow: true });
  const reply = await sendToHost(api, listReactionsRequest());
  showRecorded(reply);
  showCounting(reply);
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
