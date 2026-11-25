// The toolbar popup: one button per reaction, each saving the page in the active tab,
// the switch of the reaction bar on every site, which is the extension's own,
// the switches of what the application records of reactions given on sites: one
// over every record, and one for each gesture under its site; and the switch of the
// count of posts seen; the choice of a row or a column for the reaction bar; and the
// switch of noting where copies come from, shown where the application can note it. The
// switches but the bar's own, and the choice, are the application's setting: they show
// what it says and ask it to change.

import {
  ALL_SITES,
  CONNECTED_MESSAGE_TYPE,
  EXTERNAL_REACTIONS,
  EXTERNAL_REACTIONS_SETTING_KEY,
  POSTS_SEEN_SETTING_KEY,
  REACTION_BAR_SETTING_KEY,
  isCounting,
  isReactionBarWanted,
  isRecorded,
  isWebAddress,
  listReactionsRequest,
  reactionFace,
  recordingSwitches,
  saveRequestForPage,
  sendToHost,
  setCountingSeenRequest,
  setNotingClipboardOriginRequest,
  setReactionBarOrientationRequest,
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

/** Why the switches cannot be used when the application is not connected. */
const SWITCH_NEEDS_APPLICATION = "The switches are the application's setting, so they work once the application is connected.";

/**
 * Shows the switches as a reply from the application says the setting stands, and lets
 * them be used. A reply that does not say leaves them as they were, unusable, with the
 * reason given. While nothing is recorded, each reaction's own switch shows how it
 * stands and waits for the one over all. Returns whether the reply said.
 */
function showRecorded(reply) {
  const switches = recordingSwitches(reply);
  const isRecording = switches ? switches.recording : false;
  if (switches) recordingSwitch.checked = isRecording;
  recordingSwitch.disabled = !switches;
  for (const [identifier, box] of externalSwitches) {
    if (switches) box.checked = switches.included[identifier];
    box.disabled = !switches || !isRecording;
  }
  const reason = switches ? null : SWITCH_NEEDS_APPLICATION;
  unavailableElement.hidden = reason === null;
  unavailableElement.textContent = reason ?? "";
  return Boolean(switches);
}

/** Applies all host-controlled settings reflected on `reply` in one pass. */
function applyHostReply(reply) {
  return {
    recorded: showRecorded(reply),
    counting: showCounting(reply),
    orientation: showOrientation(reply),
    clipboardOrigin: showClipboardOrigin(reply),
  };
}

/** Asks the application to change a switch, and shows what it then says. */
async function setSwitch(box, request) {
  const wanted = box.checked;
  recordingSwitch.disabled = true;
  for (const each of externalSwitches.values()) each.disabled = true;
  const reply = await sendToHost(api, request);
  // An application that did not answer has changed nothing.
  if (!applyHostReply(reply).recorded) box.checked = !wanted;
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
  const value = reply?.state?.countsPostsSeen;
  const says = typeof value === "boolean";
  if (says) countingSwitch.checked = value;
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
    if (!applyHostReply(reply).counting) countingSwitch.checked = !wanted;
    if (!reply.ok) showStatus(reply.error ?? "The count was not turned on or off.", "error");
  });
}

/**
 * The switch of noting where copies come from, and the section it is in, which is
 * shown only once the application says how the setting stands: an application from
 * before the note does not offer it, nor does a host with no application beside it.
 */
const clipboardOriginSection = document.getElementById("clipboard-origin");
const clipboardOriginSwitch = document.getElementById("noting-clipboard-origin");

/** Shows the switch as a reply says it stands, and lets it be used when the reply says. Returns whether it said. */
function showClipboardOrigin(reply) {
  const value = reply?.state?.notesClipboardOrigin;
  const says = typeof value === "boolean";
  if (says) {
    clipboardOriginSwitch.checked = value;
    clipboardOriginSection.hidden = false;
  }
  clipboardOriginSwitch.disabled = !says;
  return says;
}

function makeClipboardOriginSwitch() {
  clipboardOriginSwitch.addEventListener("change", async () => {
    const wanted = clipboardOriginSwitch.checked;
    clipboardOriginSwitch.disabled = true;
    const reply = await sendToHost(api, setNotingClipboardOriginRequest(wanted));
    if (!applyHostReply(reply).clipboardOrigin) clipboardOriginSwitch.checked = !wanted;
    if (!reply.ok) showStatus(reply.error ?? "Noting where copies come from was not turned on or off.", "error");
  });
}

/** The choice of a row or a column for the reaction bar, which an application from before the choice does not offer. */
const orientationChoice = document.getElementById("reaction-bar-orientation");

/** Shows the choice as a reply says it stands, and lets it be used when the reply says. Returns whether it said. */
function showOrientation(reply) {
  const said = reply?.state?.reactionBarOrientation;
  const says = said === "horizontal" || said === "vertical";
  if (says) for (const input of orientationChoice.querySelectorAll("input")) input.checked = input.value === said;
  orientationChoice.disabled = !says;
  return says;
}

function makeOrientationChoice() {
  orientationChoice.addEventListener("change", async (event) => {
    const wanted = event.target.value;
    const before = wanted === "vertical" ? "horizontal" : "vertical";
    orientationChoice.disabled = true;
    const reply = await sendToHost(api, setReactionBarOrientationRequest(wanted));
    if (!applyHostReply(reply).orientation) {
      for (const input of orientationChoice.querySelectorAll("input")) input.checked = input.value === before;
    }
    if (!reply.ok) showStatus(reply.error ?? "The bar's layout was not changed.", "error");
  });
}

/**
 * The switch of the reaction bar on every site. It is on while the person wants the bar
 * and the browser lets the extension read the sites they visit. Turning it on asks the
 * browser for that leave when it is not given yet; turning it off keeps the leave and
 * only hides the bar, which the browser's own settings can revoke.
 */
async function makeReactionBarSwitch() {
  const box = document.getElementById("reaction-bar-everywhere");
  const [granted, stored] = await Promise.all([
    api.permissions.contains({ origins: ALL_SITES }),
    api.storage.local.get(REACTION_BAR_SETTING_KEY),
  ]);
  box.checked = granted && isReactionBarWanted(stored[REACTION_BAR_SETTING_KEY]);
  box.disabled = false;
  box.addEventListener("change", async () => {
    if (!box.checked) {
      await api.storage.local.set({ [REACTION_BAR_SETTING_KEY]: false });
      return;
    }
    // Asked first, while the click still counts as the person's.
    if (!(await api.permissions.request({ origins: ALL_SITES }))) {
      box.checked = false;
      showStatus("The browser was not given leave to read the sites you visit, so the reactions stay in the right-click menu.");
      return;
    }
    await api.storage.local.set({ [REACTION_BAR_SETTING_KEY]: true });
  });
}

async function collectPageDiagnostic(tab) {
  const extensionVersion = api.runtime?.getManifest?.()?.version ?? null;
  let host = null;
  try {
    if (tab?.url) host = new URL(tab.url).host || null;
  } catch {
    host = null;
  }
  const fallback = {
    extensionVersion,
    host,
    loadedHelpers: { common: false, watcher: false, xDom: false },
    counts: {
      articles: 0,
      shredditPosts: 0,
      oldRedditThings: 0,
      bskyFeedItems: 0,
      youtubeLikeButtons: 0,
      githubStarButtons: 0,
      pinterestPins: 0,
    },
  };
  if (!tab?.id || !isWebAddress(tab.url) || typeof api.scripting?.executeScript !== "function") {
    return fallback;
  }
  try {
    const [result] = await api.scripting.executeScript({
      target: { tabId: tab.id },
      func: () => ({
        loadedHelpers: {
          common: Boolean(globalThis.universalLikeButtonCommon),
          watcher: Boolean(globalThis.watchExternalReactions),
          xDom: Boolean(globalThis.xDom),
        },
        counts: {
          articles: document.querySelectorAll("article").length,
          shredditPosts: document.querySelectorAll("shreddit-post").length,
          oldRedditThings: document.querySelectorAll(".thing.link").length,
          bskyFeedItems: document.querySelectorAll("[data-testid^='feedItem-by-'], [data-testid^='postThreadItem-by-']").length,
          youtubeLikeButtons: document.querySelectorAll("like-button-view-model button").length,
          githubStarButtons: document.querySelectorAll("button[data-testid='star-button'], button[data-testid='unstar-button'], .starring-container").length,
          pinterestPins: document.querySelectorAll("[data-test-id='pin'], [data-test-id='pinWrapper'], [data-test-id='closeup-body']").length,
        },
      }),
    });
    if (result?.result) {
      return {
        extensionVersion,
        host,
        loadedHelpers: result.result.loadedHelpers,
        counts: result.result.counts,
      };
    }
  } catch {
    // Restricted or unloaded tabs keep the zero-PII fallback counts.
  }
  return fallback;
}

function makeDiagnostics(tabProvider) {
  const button = document.getElementById("copy-diagnostic");
  const status = document.getElementById("diagnostic-status");
  if (!button || !status) return;
  button.addEventListener("click", async () => {
    button.disabled = true;
    try {
      const report = await collectPageDiagnostic(tabProvider());
      await navigator.clipboard.writeText(JSON.stringify(report, null, 2));
      status.textContent = "Copied page diagnostic to clipboard.";
    } catch {
      status.textContent = "Could not copy diagnostic to clipboard.";
    } finally {
      button.disabled = false;
    }
  });
}

async function start() {
  let activeTab = null;
  makeOrientationChoice();
  makeClipboardOriginSwitch();
  makeDiagnostics(() => activeTab);
  const [, , , [tab], reply] = await Promise.all([
    makeReactionBarSwitch().catch((error) => console.warn("The reaction bar's switch could not be shown:", error)),
    makeExternalSwitches().catch((error) => console.warn("The record's switches could not be shown:", error)),
    makeCountingSwitch().catch((error) => console.warn("The count's switch could not be shown:", error)),
    api.tabs.query({ active: true, currentWindow: true }),
    sendToHost(api, listReactionsRequest()),
  ]);
  activeTab = tab ?? null;
  applyHostReply(reply);
  if (!reply.ok || !Array.isArray(reply.reactions)) {
    const message = reply.error ?? "The reactions could not be loaded.";
    showStatus(reply.detail ? `${message} (${reply.detail})` : message, "error");
    return;
  }
  // The context menu may still say the application is missing; let the worker rebuild it.
  // The reactions may have changed since the menu was built; the revision tells the worker.
  const revision = reply.state?.revision;
  const connected = typeof revision === "string" ? { type: CONNECTED_MESSAGE_TYPE, state: { revision } } : { type: CONNECTED_MESSAGE_TYPE };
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
