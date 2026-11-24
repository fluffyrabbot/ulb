// Shared button banner rendered from the URL fragment when it carries a reaction set code.

import { MAXIMUM_REACTION_COUNT } from "../demonstrationStore.js";
import { applicationAddressOfReactionSet, reactionSetOfFragment, reactionStyle } from "../reactionSet.js";
import { h } from "./elements.js";

export function mountSharedSet({ doc, win }) {
  function render() {
    const set = reactionSetOfFragment(win.location.hash);
    if (!set) return;
    const style = reactionStyle(set);
    doc.getElementById("shared-set-heading").textContent = style.title;
    const cells = set.entries.slice(0, MAXIMUM_REACTION_COUNT).map((entry) =>
      h(doc, "li", {}, h(doc, "span", { class: "shared-set-symbol", "aria-hidden": "true" }, entry.emoji), h(doc, "span", { class: "shared-set-name" }, entry.title)),
    );
    if (set.customCount > 0) {
      cells.push(
        h(doc, "li", { class: "shared-set-more" }, h(doc, "span", { class: "shared-set-symbol" }, `+${set.customCount}`), h(doc, "span", { class: "shared-set-name" }, "by hand")),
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
  return { render };
}
