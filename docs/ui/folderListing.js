// Finder-style folder listing showing each reaction folder and its saved files.

import { folderName } from "../demonstrationStore.js";
import { countText, h, iconElement, kindIcon } from "./elements.js";

export function mountFolderListing({ doc, store }) {
  const listingElement = doc.getElementById("listing");
  const listingCountElement = doc.getElementById("listing-count");

  function render(arrivedIdentifier = null) {
    listingCountElement.textContent = countText(store.items.length);
    listingElement.replaceChildren(
      ...store.reactions.flatMap((reaction) => {
        const items = store.itemsOf(reaction.id).sort((left, right) => left.fileName.localeCompare(right.fileName));
        return [
          h(
            doc,
            "li",
            { class: "listing-folder", "data-folder": reaction.id },
            iconElement(doc, "folder"),
            h(doc, "span", {}, folderName(reaction)),
            h(doc, "span", { class: "listing-folder-count" }, String(items.length)),
          ),
          ...items.map((item) =>
            h(
              doc,
              "li",
              { class: item.id === arrivedIdentifier ? "listing-file is-arrived" : "listing-file", "data-item": item.id },
              iconElement(doc, kindIcon(item.kind)),
              h(doc, "span", { class: "listing-file-name" }, item.fileName),
            ),
          ),
        ];
      }),
    );
  }

  render();

  return {
    render,
    handleStoreChange(change) {
      if (change.type === "style-changed") return;
      render(change.saved?.id ?? null);
    },
  };
}
