// Entrypoint assembling the interactive demonstration page from modular views under `docs/ui/`.

import { DemonstrationStore, folderName } from "./demonstrationStore.js";
import { mountBrowserMenu } from "./ui/browserMenu.js";
import { saveExamples } from "./ui/demonstrationExamples.js";
import { createNotice, iconElement } from "./ui/elements.js";
import { mountFolderListing } from "./ui/folderListing.js";
import { mountHistoryView } from "./ui/historyView.js";
import { demoMessage } from "./ui/i18n.js";
import { hasLicenseFragment, mountLicenseActivation } from "./ui/licenseActivation.js";
import { mountReactionButton } from "./ui/reactionButton.js";
import { mountReactionEditor } from "./ui/reactionEditor.js";
import { mountProfileSwitcher } from "./ui/profileSwitcher.js";
import { renderRelease } from "./ui/releaseBanner.js";
import { mountSharedSet } from "./ui/sharedSet.js";
import { hydrateShortcuts, isApplePlatform } from "./ui/shortcuts.js";

function mountPage(doc = document, store = new DemonstrationStore(), win = window) {
  const platformHint = win.navigator?.platform || win.navigator?.userAgent || "";
  // Emoji are drawn by the visitor's system; only Apple's match the application's.
  const defaultSymbolStyle = isApplePlatform(win) ? "emoji" : "icons";
  store.symbolStyle = defaultSymbolStyle;

  for (const placeholder of doc.querySelectorAll("[data-icon]")) {
    placeholder.replaceChildren(iconElement(doc, placeholder.dataset.icon));
  }
  hydrateShortcuts(doc, win);

  saveExamples(store);
  renderRelease(doc);
  mountSharedSet({ doc, win });

  const notice = createNotice(doc);
  mountLicenseActivation({ doc, win, notice });
  const saveUnder = (identifier, capture) => {
    const item = store.save(identifier, capture);
    if (item) notice.show(demoMessage(doc, "saved.under", { name: folderName(store.reaction(identifier)) }));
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

  const sendLinkButton = doc.getElementById("mobile-send-link");
  sendLinkButton?.addEventListener("click", async () => {
    // Never pass an activation key to the system share sheet, regardless of banner visibility.
    const rawHash = typeof win.location?.hash === "string" ? win.location.hash : "";
    const shareURL = hasLicenseFragment(rawHash)
      ? win.location.origin + win.location.pathname
      : win.location.href;
    if (!shareURL) return;
    if (/iPhone|iPad|iPod/.test(platformHint) && typeof win?.navigator?.share === "function") {
      try {
        await win.navigator.share({ title: doc.title, url: shareURL });
        return;
      } catch (error) {
        if (error?.name === "AbortError") return;
      }
    }
    try {
      if (win?.navigator?.clipboard?.writeText) {
        await win.navigator.clipboard.writeText(shareURL);
        notice.show(demoMessage(doc, "link.copied"));
        return;
      }
    } catch {
      // Fall back to instructing the visitor to copy from the address bar.
    }
    notice.show(demoMessage(doc, "link.copyFallback"));
  });

  doc.documentElement.dataset.ready = "true";
}

if (typeof document !== "undefined" && document.getElementById("reaction-button")) {
  // Older Mac builds and shared sets still open the original Pages address.
  if (window.location.hostname === "fluffyrabbot.github.io") {
    window.location.replace("https://memorysynchub.com/universal-like-button/" + window.location.hash);
  } else {
    mountPage(document, new DemonstrationStore(), window);
  }
}
