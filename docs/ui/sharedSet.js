// Shared button banner rendered from the URL fragment when it carries a reaction set code.

import { MAXIMUM_REACTION_COUNT } from "../demonstrationStore.js";
import { applicationAddressOfReactionSet, reactionSetOfFragment, reactionStyle } from "../reactionSet.js";
import { element } from "./elements.js";
import { demoMessage } from "./i18n.js";

export function mountSharedSet({ doc, win }) {
  function render() {
    const hash = win.location.hash;
    if (typeof hash === "string" && (hash.startsWith("#profile=") || hash.startsWith("#license=") || hash.includes("&license="))) {
      doc.getElementById("shared-set").hidden = true;
      return;
    }
    const set = reactionSetOfFragment(hash);
    if (!set) return;
    const style = reactionStyle(set);
    doc.getElementById("shared-set-heading").textContent = style.title;
    const cells = set.entries.slice(0, MAXIMUM_REACTION_COUNT).map((entry) =>
      element(doc, "li", {}, element(doc, "span", { class: "shared-set-symbol", "aria-hidden": "true" }, entry.emoji), element(doc, "span", { class: "shared-set-name" }, entry.title)),
    );
    if (set.customCount > 0) {
      cells.push(
        element(doc, "li", { class: "shared-set-more" }, element(doc, "span", { class: "shared-set-symbol" }, `+${set.customCount}`), element(doc, "span", { class: "shared-set-name" }, demoMessage(doc, "shared.byHand"))),
      );
    }
    doc.getElementById("shared-set-reactions").replaceChildren(...cells);
    doc.getElementById("shared-set-lines").textContent = style.lines.join(" ");
    const application = doc.getElementById("shared-set-application");
    application.parentElement.hidden = set.entries.length === 0;
    if (set.entries.length > 0) application.href = applicationAddressOfReactionSet(set);
    else application.removeAttribute("href");
    doc.getElementById("shared-set").hidden = false;
  }

  win.addEventListener("hashchange", render);
  render();
}
