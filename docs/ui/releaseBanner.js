// Populates download links, system requirements, and version labels from docs/release.js.

import { release } from "../release.js";

export function renderRelease(doc) {
  const system = release.minimumSystemVersion.replace(/\.0$/, "");
  const requirement = `Version ${release.version} needs macOS ${system} or later.`;
  const notes = {
    diskImageAddress: release.diskImageAddress
      ? `${requirement} Signed and notarized.`
      : `${requirement} The signed build is not published yet.`,
    extensionAddress: release.extensionAddress ? "From the Chrome Web Store." : "Not in the Chrome Web Store yet.",
  };
  for (const link of doc.querySelectorAll("[data-release-link]")) {
    const address = release[link.dataset.releaseLink];
    if (address) {
      link.setAttribute("href", address);
      link.removeAttribute("aria-disabled");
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
  for (const text of doc.querySelectorAll("[data-release-text=version]")) text.textContent = release.version;
}
