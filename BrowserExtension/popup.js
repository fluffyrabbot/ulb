// SPDX-License-Identifier: MIT
// The toolbar popup: one button per reaction to save the active tab's page, unified
// pointer capture bar controls (synchronized with HostSettings and browser permissions),
// external-reaction recording switches, reaction-rate counting, clipboard origin attribution,
// and zero-PII page diagnostics.

import {
  ALL_SITES,
  CAPTURE_BAR_DEFAULTS,
  CAPTURE_BAR_SETTING_KEY,
  EXTERNAL_REACTIONS,
  EXTERNAL_REACTIONS_SETTING_KEY,
  POSTS_SEEN_SETTING_KEY,
  RESCUE_START_MESSAGE_TYPE,
  detectBacklogRescueTarget,
  hostActions,
  isCounting,
  isDefaultExcludedHost,
  isHostAllowedByCaptureBar,
  isRecorded,
  isWebAddress,
  listReactionsRequest,
  normalizeCaptureBarConfiguration,
  normalizeHost,
  preservationTierLabel,
  reactionFace,
  recordingSwitches,
  requestHostSettings,
  saveRequestForPage,
  sendToHost,
  setCaptureBarConfigurationRequest,
  setCountingSeenRequest,
  setNotingClipboardOriginRequest,
  setRecordedRequest,
  setRecordingRequest,
  siteNotFoundText,
  sitePreservationTiers,
  sitesNotFound,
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

// MARK: Settings tabs

const tabButtons = [...document.querySelectorAll("#popup-tabs [role='tab']")];
const tabPanels = new Map(tabButtons.map((button) => [button.dataset.tab, document.getElementById(button.getAttribute("aria-controls"))]));
const sitesWarningDot = document.getElementById("sites-warning-dot");

function selectTab(tabName, { focus = false } = {}) {
  for (const button of tabButtons) {
    const selected = button.dataset.tab === tabName;
    button.setAttribute("aria-selected", selected ? "true" : "false");
    button.tabIndex = selected ? 0 : -1;
    const panel = tabPanels.get(button.dataset.tab);
    if (panel) panel.hidden = !selected;
    if (selected && focus) button.focus();
  }
}

function makeSettingsTabs() {
  for (const button of tabButtons) {
    button.addEventListener("click", () => selectTab(button.dataset.tab));
    button.addEventListener("keydown", (event) => {
      const index = tabButtons.indexOf(button);
      if (index < 0) return;
      let nextIndex = null;
      if (event.key === "ArrowRight") nextIndex = (index + 1) % tabButtons.length;
      else if (event.key === "ArrowLeft") nextIndex = (index - 1 + tabButtons.length) % tabButtons.length;
      else if (event.key === "Home") nextIndex = 0;
      else if (event.key === "End") nextIndex = tabButtons.length - 1;
      if (nextIndex !== null) {
        event.preventDefault();
        selectTab(tabButtons[nextIndex].dataset.tab, { focus: true });
      }
    });
  }
}

// MARK: Unified pointer capture bar controls

const scopeSelect = document.getElementById("capture-bar-scope");
const permissionWarning = document.getElementById("capture-bar-permission-warning");
const grantAllSitesButton = document.getElementById("grant-all-sites");
const availabilitySelect = document.getElementById("capture-bar-availability");
const orientationChoice = document.getElementById("capture-bar-orientation");
const hostRow = document.getElementById("capture-bar-host-row");
const hideHostCheckbox = document.getElementById("capture-bar-hide-host");
const hostLabel = document.getElementById("capture-bar-host-label");

let captureBarConfig = normalizeCaptureBarConfiguration(CAPTURE_BAR_DEFAULTS);
let hasAllSitesPermission = false;
let hostConnectedForCaptureBar = false;
let currentHost = null;

function renderCaptureBarControls() {
  scopeSelect.value = captureBarConfig.siteScope;
  scopeSelect.disabled = !hostConnectedForCaptureBar;

  const needsPermissionGrant = hostConnectedForCaptureBar && captureBarConfig.siteScope === "all-sites" && !hasAllSitesPermission;
  if (permissionWarning) permissionWarning.hidden = !needsPermissionGrant;
  grantAllSitesButton.hidden = !needsPermissionGrant;
  grantAllSitesButton.disabled = false;

  const controlsDisabled = !hostConnectedForCaptureBar || captureBarConfig.siteScope === "disabled";
  availabilitySelect.value = captureBarConfig.availability;
  availabilitySelect.disabled = controlsDisabled;

  for (const input of orientationChoice.querySelectorAll("input")) {
    input.checked = input.value === captureBarConfig.orientation;
  }
  orientationChoice.disabled = controlsDisabled;

  if (currentHost) {
    hostRow.hidden = false;
    hostLabel.textContent = `Hide on ${currentHost}`;
    hideHostCheckbox.checked = !isHostAllowedByCaptureBar({ ...captureBarConfig, siteScope: "all-sites" }, currentHost);
    hideHostCheckbox.disabled = controlsDisabled;
  } else {
    hostRow.hidden = true;
  }
}

function showCaptureBar(reply) {
  const raw = reply?.state?.captureBar;
  const hasValue = Boolean(raw && typeof raw === "object");
  if (hasValue) {
    captureBarConfig = normalizeCaptureBarConfiguration(raw);
    hostConnectedForCaptureBar = true;
  } else {
    hostConnectedForCaptureBar = false;
  }
  renderCaptureBarControls();
  return hasValue;
}

async function updateCaptureBarPatch(patch, errorFallback, grantedNow = false) {
  scopeSelect.disabled = true;
  availabilitySelect.disabled = true;
  orientationChoice.disabled = true;
  hideHostCheckbox.disabled = true;
  const reply = await requestHostSettings(api, setCaptureBarConfigurationRequest(patch));
  if (reply.ok) {
    applyHostReply(reply);
    if (grantedNow) showStatus("Browser access granted. The application enabled the capture bar on all sites.");
  } else {
    renderCaptureBarControls();
    const error = reply.error ?? errorFallback;
    showStatus(grantedNow ? `Browser access granted. The application did not change the setting. ${error}` : error, "error");
  }
  return reply;
}

async function makeCaptureBarControls(tabHost) {
  currentHost = tabHost;
  const [granted, stored] = await Promise.all([
    api.permissions.contains({ origins: ALL_SITES }),
    api.storage.local.get(CAPTURE_BAR_SETTING_KEY),
  ]);
  hasAllSitesPermission = Boolean(granted);
  if (stored[CAPTURE_BAR_SETTING_KEY]) {
    captureBarConfig = normalizeCaptureBarConfiguration(stored[CAPTURE_BAR_SETTING_KEY]);
  }
  renderCaptureBarControls();

  grantAllSitesButton.addEventListener("click", async () => {
    const allowed = await api.permissions.request({ origins: ALL_SITES });
    hasAllSitesPermission = Boolean(allowed);
    if (allowed) {
      showStatus("Browser access granted.");
    } else {
      showStatus("The browser was not given leave to read the sites you visit, so the reactions stay in the right-click menu.");
    }
    renderCaptureBarControls();
  });

  scopeSelect.addEventListener("change", async () => {
    const wanted = scopeSelect.value;
    let grantedNow = false;
    if (wanted === "all-sites" && !hasAllSitesPermission) {
      const allowed = await api.permissions.request({ origins: ALL_SITES });
      hasAllSitesPermission = Boolean(allowed);
      if (!allowed) {
        scopeSelect.value = captureBarConfig.siteScope;
        showStatus("The browser was not given leave to read the sites you visit, so the reactions stay in the right-click menu.");
        renderCaptureBarControls();
        return;
      }
      grantedNow = true;
    }
    const reply = await updateCaptureBarPatch({ siteScope: wanted }, "The capture bar scope was not changed.", grantedNow);
    if (reply.ok && wanted !== "all-sites" && hasAllSitesPermission) {
      await api.permissions.remove?.({ origins: ALL_SITES }).catch(() => {});
      hasAllSitesPermission = false;
      renderCaptureBarControls();
    }
  });

  availabilitySelect.addEventListener("change", async () => {
    await updateCaptureBarPatch({ availability: availabilitySelect.value }, "The capture bar targets were not changed.");
  });

  orientationChoice.addEventListener("change", async (event) => {
    await updateCaptureBarPatch({ orientation: event.target.value }, "The bar's layout was not changed.");
  });

  hideHostCheckbox.addEventListener("change", async () => {
    if (!currentHost) return;
    const hide = hideHostCheckbox.checked;
    const policy = hide ? "excluded" : (isDefaultExcludedHost(currentHost) ? "included" : null);
    await updateCaptureBarPatch({ hostRule: { host: currentHost, policy } }, "The site rule was not changed.");
  });
}

// MARK: External reactions switches

const recordingSwitch = document.getElementById("recording");
const externalSwitches = new Map();
/** Each site's preservation durability tier caption, shown when reported by the host. */
const siteTierNotes = new Map();
/** Each checked site's note, shown when its checks have not found a control the record can use. */
const siteNotFoundNotes = new Map();
const unavailableElement = document.getElementById("external-unavailable");
const SWITCH_NEEDS_APPLICATION = "The switches are the application's setting, so they work once the application is connected.";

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

/** Shows each site's preservation durability tier when reported by the host (never host paths). */
function showSitePreservationTiers(reply) {
  const tiers = sitePreservationTiers(reply);
  if (!tiers) return false;
  for (const [site, caption] of siteTierNotes) {
    const label = preservationTierLabel(tiers.get(site));
    caption.hidden = !label;
    caption.textContent = label ? `Saves: ${label}` : "";
  }
  return true;
}

/** Shows which sites are not found, when the reply says; one that does not leaves them as they were. */
function showSitesNotFound(reply) {
  const sites = sitesNotFound(reply);
  if (!sites) return false;
  let hasWarning = false;
  for (const [site, note] of siteNotFoundNotes) {
    const notFound = sites.get(site);
    note.hidden = !notFound;
    note.textContent = notFound ? siteNotFoundText(notFound) : "";
    if (notFound) hasWarning = true;
  }
  if (sitesWarningDot) sitesWarningDot.hidden = !hasWarning;
  return true;
}

let lastHostReply;
let activeTabForRescue = null;
const backlogRescueSection = document.getElementById("backlog-rescue");
const startScrollRescueButton = document.getElementById("start-scroll-rescue");

function showBacklogRescue(reply) {
  if (!backlogRescueSection || !startScrollRescueButton) return false;
  const target = activeTabForRescue?.incognito ? null : detectBacklogRescueTarget(activeTabForRescue?.url);
  const canRescue = hostActions(reply)?.has("list-external-keys") === true && target !== null;
  backlogRescueSection.hidden = !canRescue;
  if (canRescue) {
    startScrollRescueButton.textContent = `Start Scroll Rescue (${target.label})`;
    startScrollRescueButton.disabled = false;
  }
  return canRescue;
}

function makeBacklogRescueControl() {
  if (!startScrollRescueButton) return;
  startScrollRescueButton.addEventListener("click", async () => {
    if (!activeTabForRescue?.id) return;
    startScrollRescueButton.disabled = true;
    try {
      const reply = await api.tabs.sendMessage(activeTabForRescue.id, { type: RESCUE_START_MESSAGE_TYPE });
      if (reply?.ok) {
        window.close();
      } else {
        showStatus(reply?.error ?? "Could not start Scroll Rescue on this page.", "error");
        startScrollRescueButton.disabled = false;
      }
    } catch {
      showStatus("Reload the page and try Scroll Rescue again.", "error");
      startScrollRescueButton.disabled = false;
    }
  });
}

function applyHostReply(reply) {
  lastHostReply = reply;
  return {
    captureBar: showCaptureBar(reply),
    recorded: showRecorded(reply),
    sitePreservationTiers: showSitePreservationTiers(reply),
    sitesNotFound: showSitesNotFound(reply),
    counting: showCounting(reply),
    clipboardOrigin: showClipboardOrigin(reply),
    backlogRescue: showBacklogRescue(reply),
  };
}

async function setSwitch(box, request) {
  const wanted = box.checked;
  recordingSwitch.disabled = true;
  for (const each of externalSwitches.values()) each.disabled = true;
  const reply = await requestHostSettings(api, request);
  if (!applyHostReply(reply.ok ? reply : lastHostReply).recorded) box.checked = !wanted;
  if (!reply.ok) showStatus(reply.error ?? "The record was not turned on or off.", "error");
}

async function makeExternalSwitches() {
  const switches = document.getElementById("external-switches");
  const stored = (await api.storage.local.get(EXTERNAL_REACTIONS_SETTING_KEY))[EXTERNAL_REACTIONS_SETTING_KEY];
  recordingSwitch.checked = EXTERNAL_REACTIONS.some((reaction) => isRecorded(stored, reaction.identifier));
  recordingSwitch.setAttribute("aria-label", "Record reactions given on sites");
  recordingSwitch.addEventListener("change", () => setSwitch(recordingSwitch, setRecordingRequest(recordingSwitch.checked)));
  const sites = new Map();
  for (const reaction of EXTERNAL_REACTIONS) {
    let gestures = sites.get(reaction.site);
    if (!gestures) {
      const group = document.createElement("fieldset");
      const legend = document.createElement("legend");
      legend.textContent = `On ${reaction.site}`;
      gestures = document.createElement("div");
      gestures.className = "site-gestures";
      const tier = document.createElement("p");
      tier.className = "site-tier";
      tier.hidden = true;
      const note = document.createElement("p");
      note.className = "site-not-found";
      note.hidden = true;
      group.append(legend, gestures, tier, note);
      switches.append(group);
      siteTierNotes.set(reaction.siteIdentifier, tier);
      siteNotFoundNotes.set(reaction.siteIdentifier, note);
      sites.set(reaction.site, gestures);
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
    gestures.append(label);
    externalSwitches.set(reaction.identifier, box);
  }
}

// MARK: Post counting and clipboard origin

const countingSwitch = document.getElementById("counting");

function showCounting(reply) {
  const value = reply?.state?.countsPostsSeen;
  const hasValue = typeof value === "boolean";
  if (hasValue) countingSwitch.checked = value;
  countingSwitch.disabled = !hasValue;
  return hasValue;
}

async function makeCountingSwitch() {
  const stored = (await api.storage.local.get(POSTS_SEEN_SETTING_KEY))[POSTS_SEEN_SETTING_KEY];
  countingSwitch.checked = isCounting(stored);
  countingSwitch.addEventListener("change", async () => {
    const wanted = countingSwitch.checked;
    countingSwitch.disabled = true;
    const reply = await requestHostSettings(api, setCountingSeenRequest(wanted));
    if (!applyHostReply(reply.ok ? reply : lastHostReply).counting) countingSwitch.checked = !wanted;
    if (!reply.ok) showStatus(reply.error ?? "The count was not turned on or off.", "error");
  });
}

const clipboardOriginSection = document.getElementById("clipboard-origin");
const clipboardOriginSwitch = document.getElementById("noting-clipboard-origin");

function showClipboardOrigin(reply) {
  const value = reply?.state?.notesClipboardOrigin;
  // The application notes where copies come from only where its platform lets it.
  const hasValue = typeof value === "boolean" && hostActions(reply)?.has("set-noting-clipboard-origin") === true;
  if (hasValue) {
    clipboardOriginSwitch.checked = value;
    clipboardOriginSection.hidden = false;
  }
  clipboardOriginSwitch.disabled = !hasValue;
  return hasValue;
}

function makeClipboardOriginSwitch() {
  clipboardOriginSwitch.addEventListener("change", async () => {
    const wanted = clipboardOriginSwitch.checked;
    clipboardOriginSwitch.disabled = true;
    const reply = await requestHostSettings(api, setNotingClipboardOriginRequest(wanted));
    if (!applyHostReply(reply.ok ? reply : lastHostReply).clipboardOrigin) clipboardOriginSwitch.checked = !wanted;
    if (!reply.ok) showStatus(reply.error ?? "Noting where copies come from was not turned on or off.", "error");
  });
}

// MARK: Diagnostics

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
    loadedHelpers: { common: false, watcher: false, xDom: false, captureDetectors: false, captureBar: false },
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
          captureDetectors: Boolean(globalThis.universalLikeButtonCaptureDetectors),
          captureBar: Boolean(globalThis.universalLikeButtonBar?.isLive?.()),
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
  makeSettingsTabs();
  makeClipboardOriginSwitch();
  makeBacklogRescueControl();
  makeDiagnostics(() => activeTab);
  const [[tab], , , reply] = await Promise.all([
    api.tabs.query({ active: true, currentWindow: true }),
    makeExternalSwitches().catch((error) => console.warn("The record's switches could not be shown:", error)),
    makeCountingSwitch().catch((error) => console.warn("The count's switch could not be shown:", error)),
    requestHostSettings(api, listReactionsRequest()),
  ]);
  activeTab = tab ?? null;
  activeTabForRescue = activeTab;
  const tabHost = isWebAddress(tab?.url) ? normalizeHost(new URL(tab.url).hostname) : null;
  await makeCaptureBarControls(tabHost).catch((error) => console.warn("The capture bar controls could not be shown:", error));
  applyHostReply(reply);
  if (!reply.ok || !Array.isArray(reply.reactions)) {
    const message = reply.error ?? "The reactions could not be loaded.";
    showStatus(reply.detail ? `${message} (${reply.detail})` : message, "error");
    return;
  }
  const canSave = !tab?.incognito && isWebAddress(tab?.url);
  for (const reaction of reply.reactions.slice(0, 256)) {
    if (typeof reaction?.id !== "string" || !reaction.id || reaction.id.length > 256 || typeof reaction.title !== "string") continue;
    const button = document.createElement("button");
    button.type = "button";
    button.append(reactionFace(reaction, document));
    button.title = reaction.title;
    button.setAttribute("aria-label", reaction.title);
    button.disabled = !canSave;
    button.addEventListener("click", () => react(reaction, tab, button));
    reactionsElement.append(button);
  }
  if (!canSave) {
    showStatus(
      tab?.incognito
        ? "Universal Like Button does not run in private windows."
        : "Only pages with an http or https address can be saved.",
    );
  }
}

start();
