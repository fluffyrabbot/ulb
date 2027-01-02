// Interactive starting-setup switcher synchronized with `#profile=` URL fragments.

import { archiveProfiles } from "../archiveProfiles.js";
import { element, elementOf, symbolElement } from "./elements.js";
import { demoMessage } from "./i18n.js";

const PROFILE_FRAGMENT_PREFIX = "#profile=";

export function profileOfFragment(fragment) {
  if (typeof fragment !== "string" || !fragment.startsWith(PROFILE_FRAGMENT_PREFIX)) return null;
  const identifier = fragment.slice(PROFILE_FRAGMENT_PREFIX.length).trim().toLowerCase();
  return archiveProfiles.find((profile) => profile.id === identifier) ?? null;
}

export function mountProfileSwitcher({ doc, store, notice, win = doc.defaultView ?? globalThis.window, defaultSymbolStyle = store.symbolStyle }) {
  const gridElement = doc.getElementById("profile-grid");
  const detailElement = doc.getElementById("profile-detail");
  const detailTitleElement = doc.getElementById("profile-detail-title");
  const detailSummaryElement = doc.getElementById("profile-detail-summary");
  const detailNoteElement = doc.getElementById("profile-detail-note");
  const applyAppElement = doc.getElementById("profile-apply-app");
  const copyLinkElement = doc.getElementById("profile-copy-link");
  const resetElement = doc.getElementById("profile-reset");

  if (!gridElement || !detailElement) {
    return { handleStoreChange() {} };
  }

  function activeProfile() {
    return archiveProfiles.find((profile) => profile.id === store.activeProfileId) ?? null;
  }

  function render() {
    const active = activeProfile();
    gridElement.replaceChildren(
      ...archiveProfiles.map((profile) => {
        const selected = active?.id === profile.id;
        return element(
          doc,
          "button",
          {
            type: "button",
            class: "profile-card",
            "data-profile": profile.id,
            "aria-pressed": selected ? "true" : "false",
          },
          element(doc, "span", { class: "profile-card-title" }, profile.title),
          element(
            doc,
            "span",
            { class: "profile-card-reactions", "aria-hidden": "true" },
            ...profile.reactions.map((reaction) => symbolElement(doc, reaction, profile.symbolStyle)),
          ),
          element(doc, "span", { class: "profile-card-summary" }, profile.behaviorSummary),
        );
      }),
    );

    if (!active) {
      detailElement.hidden = true;
      return;
    }

    detailElement.hidden = false;
    detailTitleElement.textContent = active.title;
    detailSummaryElement.textContent = active.summary;
    if (active.showsFloatingButton) {
      detailNoteElement.hidden = true;
      detailNoteElement.textContent = "";
    } else {
      detailNoteElement.hidden = false;
      detailNoteElement.textContent = demoMessage(doc, "profile.hiddenNote");
    }
    applyAppElement.href = active.applicationAddress;
  }

  function applyFromHash() {
    const profile = profileOfFragment(win.location.hash);
    if (profile && store.activeProfileId !== profile.id) {
      store.applyProfile(profile);
    }
  }

  gridElement.addEventListener("click", (event) => {
    const card = elementOf(event.target)?.closest(".profile-card");
    if (!card) return;
    const profile = archiveProfiles.find((candidate) => candidate.id === card.dataset.profile);
    if (!profile) return;
    store.applyProfile(profile);
    notice.show(demoMessage(doc, "profile.previewing", { title: profile.title }));
  });

  copyLinkElement?.addEventListener("click", async () => {
    const active = activeProfile();
    if (!active) return;
    const fragment = `${PROFILE_FRAGMENT_PREFIX}${active.id}`;
    if (win?.location) {
      win.location.hash = fragment;
    }
    const shareURL = win?.location?.href ?? fragment;
    try {
      if (win?.navigator?.clipboard?.writeText) {
        await win.navigator.clipboard.writeText(shareURL);
        notice.show(demoMessage(doc, "profile.linkCopied", { title: active.title }));
        return;
      }
    } catch {
      // Fall back to updating the address bar fragment.
    }
    notice.show(demoMessage(doc, "profile.linkReady"));
  });

  resetElement?.addEventListener("click", () => {
    store.resetToDefault(defaultSymbolStyle);
    if (win?.location?.hash?.startsWith(PROFILE_FRAGMENT_PREFIX)) {
      if (win.history?.replaceState) {
        win.history.replaceState(null, "", win.location.pathname + win.location.search);
      } else {
        win.location.hash = "";
      }
    }
    notice.show(demoMessage(doc, "profile.resetDone"));
  });

  win.addEventListener("hashchange", applyFromHash);
  render();

  return {
    applyFromHash,
    handleStoreChange(change) {
      if (change.type === "profile-applied" || change.type === "profile-reset") {
        render();
      }
    },
  };
}
