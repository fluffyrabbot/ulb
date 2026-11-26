// Populates download links, checkout status, system requirements, and version labels from docs/release.js.

import { release } from "../release.js";

export function renderRelease(doc, releaseData = release) {
  const system = releaseData.minimumSystemVersion.replace(/\.0$/, "");
  const requirement = `Version ${releaseData.version} needs macOS ${system} or later.`;
  const notes = {
    diskImageAddress: releaseData.diskImageAddress
      ? `${requirement} Signed and notarized.`
      : `${requirement} The signed build is not published yet.`,
    extensionAddress: releaseData.extensionAddress ? "From the Chrome Web Store." : "Not in the Chrome Web Store yet.",
    checkoutAddress: releaseData.checkoutAddress
      ? `One-time $19 purchase for v1.x (macOS ${system} or later). Sent as a personal key.`
      : `One-time $19 purchase for v1.x (macOS ${system} or later). Checkout is not open yet.`,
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
  for (const note of doc.querySelectorAll("[data-release-note]")) note.textContent = notes[note.dataset.releaseNote] ?? "";
  for (const text of doc.querySelectorAll("[data-release-text=version]")) text.textContent = releaseData.version;
}
