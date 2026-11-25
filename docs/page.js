// Entrypoint assembling the interactive demonstration page from modular views under `docs/ui/`.

import { DemonstrationStore, folderName } from "./demonstrationStore.js";
import { mountBrowserMenu } from "./ui/browserMenu.js";
import { saveExamples } from "./ui/demonstrationExamples.js";
import { createNotice, iconElement } from "./ui/elements.js";
import { mountFolderListing } from "./ui/folderListing.js";
import { mountHistoryView } from "./ui/historyView.js";
import { mountReactionButton } from "./ui/reactionButton.js";
import { mountReactionEditor } from "./ui/reactionEditor.js";
import { mountProfileSwitcher } from "./ui/profileSwitcher.js";
import { renderRelease } from "./ui/releaseBanner.js";
import { mountSharedSet } from "./ui/sharedSet.js";

function mountPage(doc = document, store = new DemonstrationStore(), win = window) {
  const platformHint = win.navigator?.platform || win.navigator?.userAgent || "";
  // Emoji are drawn by the visitor's system; only Apple's match the application's.
  const defaultSymbolStyle = /Mac|iPhone|iPad/.test(platformHint) ? "emoji" : "icons";
  store.symbolStyle = defaultSymbolStyle;

  for (const placeholder of doc.querySelectorAll("[data-icon]")) {
    placeholder.replaceChildren(iconElement(doc, placeholder.dataset.icon));
  }

  saveExamples(store);
  renderRelease(doc);
  mountSharedSet({ doc, win });

  const notice = createNotice(doc);
  const saveUnder = (identifier, capture) => {
    const item = store.save(identifier, capture);
    if (item) notice.show(`Saved under ${folderName(store.reaction(identifier))}`);
  };

  const history = mountHistoryView({ doc, store, notice });
  const listing = mountFolderListing({ doc, store });
  const browserMenu = mountBrowserMenu({ doc, store, saveUnder });
  const editor = mountReactionEditor({ doc, store, notice, win });
  const profileSwitcher = mountProfileSwitcher({ doc, store, notice, win, defaultSymbolStyle });
  const button = mountReactionButton({
    doc,
    store,
    notice,
    saveUnder,
    openHistoryAt: (reactionId) => history.openAt(reactionId),
  });

  doc.addEventListener("pointerdown", (event) => browserMenu.handlePointerDown(event));
  doc.addEventListener("keydown", (event) => {
    if (event.key !== "Escape") return;
    browserMenu.handleEscape();
    button.clearSelectionOnEscape();
  });

  store.subscribe((change) => {
    button.handleStoreChange(change);
    listing.handleStoreChange(change);
    history.handleStoreChange(change);
    browserMenu.handleStoreChange(change);
    editor.handleStoreChange(change);
    profileSwitcher.handleStoreChange(change);
  });

  profileSwitcher.applyFromHash();

  doc.documentElement.dataset.ready = "true";
}

if (typeof document !== "undefined" && document.getElementById("reaction-button")) {
  mountPage(document, new DemonstrationStore(), window);
}
