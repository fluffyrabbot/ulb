// Populates download links, checkout status, system requirements, and version labels from docs/release.js.

import { release } from "../release.js";

export function renderRelease(doc, releaseData = release) {
  const system = releaseData.minimumSystemVersion.replace(/\.0$/, "");
  const requirement = `Version ${releaseData.version} needs macOS ${system} or later.`;
  const notes = {
    diskImageAddress: releaseData.diskImageAddress
      ? `${requirement} Signed and notarized.`
      : `${requirement} The signed build is not published yet.`,
    extensionAddress: releaseData.extensionAddress ? "From the Chrome Web Store." : "Chrome Web Store listing coming soon.",
    checkoutAddress: releaseData.checkoutAddress
      ? `One-time $19 unlock (macOS ${system} or later). Delivered as an offline personal key.`
      : `Opening soon · One-time $19 unlock (macOS ${system} or later).`,
  };
  for (const link of doc.querySelectorAll("[data-release-link]")) {
    const address = releaseData[link.dataset.releaseLink];
    if (address) {
      link.setAttribute("href", address);
      link.removeAttribute("aria-disabled");
      link.removeAttribute("role");
      link.hidden = false;
    } else if (link.dataset.releaseLink === "sourceAddress") {
      link.hidden = true;
    } else {
      link.removeAttribute("href");
      link.setAttribute("role", "link");
      link.setAttribute("aria-disabled", "true");
    }
  }
  for (const note of doc.querySelectorAll("[data-release-note]")) {
    const key = note.dataset.releaseNote;
    note.textContent = notes[key] ?? "";
    note.dataset.releaseState = releaseData[key] ? "published" : "unpublished";
  }
  for (const text of doc.querySelectorAll("[data-release-text=version]")) text.textContent = releaseData.version;
}
