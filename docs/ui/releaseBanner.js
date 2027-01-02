// Populates download links, checkout status, system requirements, and version labels from docs/release.js.

import { release } from "../release.js";
import { demoMessage } from "./i18n.js";

export function renderRelease(doc, releaseData = release) {
  const system = releaseData.minimumSystemVersion.replace(/\.0$/, "");
  const notes = {
    diskImageAddress: demoMessage(
      doc,
      releaseData.diskImageAddress ? "release.diskImagePublished" : "release.diskImageUnpublished",
      { version: releaseData.version, system },
    ),
    extensionAddress: demoMessage(
      doc,
      releaseData.extensionAddress ? "release.extensionPublished" : "release.extensionUnpublished",
    ),
    checkoutAddress: demoMessage(
      doc,
      releaseData.checkoutAddress ? "release.checkoutPublished" : "release.checkoutUnpublished",
      { system },
    ),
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
