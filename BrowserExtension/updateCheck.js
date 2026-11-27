// SPDX-License-Identifier: MIT
// Keeps an unpacked copy of the extension current. A browser reads an unpacked
// extension's files only when it is loaded or reloaded, so a copy loaded from a working
// directory goes on running old code after the files change. The worker therefore looks
// at the manifest on disk every half minute and reloads the extension when its version
// differs from the one that was loaded.
//
// The version is the signal, not the files themselves: the files of a working directory
// pass through states that do not run, and a reload that landed on one would leave no
// worker to recover. The version is raised once a change is complete.
//
// Everything here is a pure function, so it runs unchanged under Node for tests.

/** The alarm that looks at the manifest on disk. An alarm does not survive a reload. */
export const UPDATE_CHECK_ALARM_NAME = "update-check";
export const UPDATE_CHECK_PERIOD_IN_MINUTES = 0.5;

/** What the browser calls an extension loaded unpacked. A packed one is updated by its store. */
export const DEVELOPMENT_INSTALL_TYPE = "development";

/** The version a manifest's text declares, or null when the text is not a manifest with one. */
export function versionOnDisk(manifestText) {
  try {
    if (typeof manifestText !== "string" || manifestText.length > 1_000_000) return null;
    const version = JSON.parse(manifestText)?.version;
    return typeof version === "string" && /^(?:0|[1-9]\d{0,4})(?:\.(?:0|[1-9]\d{0,4})){0,3}$/.test(version) && version.split(".").every(part => Number(part) <= 65535) ? version : null;
  } catch {
    return null;
  }
}

/**
 * Whether the extension should reload itself now.
 *
 * Never while a save is in flight or the popup is open: a reload stops the worker, and
 * the browser kills the application's process with it, so the save would be lost. The
 * next check tries again.
 */
export function shouldReload({ installType, loadedVersion, manifestText, savesInFlight, popupIsOpen }) {
  if (installType !== DEVELOPMENT_INSTALL_TYPE) return false;
  if (savesInFlight > 0 || popupIsOpen) return false;
  const version = versionOnDisk(manifestText);
  return version !== null && version !== loadedVersion;
}
