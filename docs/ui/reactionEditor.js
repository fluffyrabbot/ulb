// Reactions editor with fine-grained updates that keep active text fields intact.

import { MAXIMUM_REACTION_COUNT, SYMBOL_CHOICES, folderName } from "../demonstrationStore.js";
import { codeOfReactionSet, reactionSetOfReactions } from "../reactionSet.js";
import { countText, element, elementOf, iconElement, revokePicture, symbolElement } from "./elements.js";
import { demoMessage } from "./i18n.js";

export function mountReactionEditor({ doc, store, notice, win = doc.defaultView ?? globalThis.window }) {
  const editorRowsElement = doc.getElementById("editor-rows");
  const editorCountElement = doc.getElementById("editor-count");
  const addReactionElement = doc.getElementById("add-reaction");
  const shareButtonElement = doc.getElementById("share-button");
  const styleButtons = [...doc.querySelectorAll(".editor-style button")];
  let reactionChoosingSymbol = null;

  function editorRowElement(reaction, number) {
    const choosing = reactionChoosingSymbol === reaction.id;
    const choices = choosing
      ? element(
          doc,
          "div",
          { class: "editor-choices", role: "group", "aria-label": demoMessage(doc, "editor.symbolsFor", { n: number }) },
          ...SYMBOL_CHOICES.map((choice, index) =>
            element(
              doc,
              "button",
              { type: "button", class: "editor-choice", "data-choice": index, "aria-label": choice.icon.name.replaceAll("-", " ") },
              symbolElement(doc, choice, store.symbolStyle),
            ),
          ),
        )
      : null;
    return element(
      doc,
      "li",
      { class: "editor-row", "data-reaction": reaction.id },
      element(
        doc,
        "button",
        { type: "button", class: "editor-symbol", "aria-label": demoMessage(doc, "editor.symbolOf", { n: number }), "aria-expanded": choosing ? "true" : "false" },
        symbolElement(doc, reaction, store.symbolStyle),
      ),
      element(doc, "input", {
        class: "editor-title",
        type: "text",
        value: reaction.title,
        maxlength: 40,
        autocomplete: "off",
        "aria-label": demoMessage(doc, "editor.nameOf", { n: number }),
      }),
      element(doc, "span", { class: "editor-items" }),
      store.reactions.length > 1
        ? element(doc, "button", { type: "button", class: "editor-remove", "aria-label": demoMessage(doc, "editor.removeReaction", { n: number }), title: demoMessage(doc, "editor.remove") }, iconElement(doc, "trash"))
        : element(doc, "span", {}),
      element(doc, "p", { class: "editor-problem", role: "alert" }),
      choices,
    );
  }

  function updateCounts() {
    for (const row of editorRowsElement.children) {
      row.querySelector(".editor-items").textContent = countText(store.itemsOf(row.dataset.reaction).length, doc);
    }
    const full = store.reactions.length >= MAXIMUM_REACTION_COUNT;
    addReactionElement.hidden = full;
    editorCountElement.textContent = full
      ? demoMessage(doc, "editor.countFull", { count: store.reactions.length, max: MAXIMUM_REACTION_COUNT })
      : demoMessage(doc, "editor.count", { count: store.reactions.length, max: MAXIMUM_REACTION_COUNT });
  }

  function renderStyleButtons() {
    for (const button of styleButtons) {
      button.setAttribute("aria-pressed", button.dataset.style === store.symbolStyle ? "true" : "false");
    }
  }

  function renderFull() {
    renderStyleButtons();
    editorRowsElement.replaceChildren(...store.reactions.map((reaction, index) => editorRowElement(reaction, index + 1)));
    updateCounts();
  }

  function editorRow(event) {
    return elementOf(event.target)?.closest(".editor-row") ?? null;
  }

  editorRowsElement.addEventListener("input", (event) => {
    const row = editorRow(event);
    if (!row || !event.target.classList.contains("editor-title")) return;
    const problem = store.renameReaction(row.dataset.reaction, event.target.value);
    event.target.setAttribute("aria-invalid", problem ? "true" : "false");
    row.querySelector(".editor-problem").textContent = problem ?? "";
  });

  editorRowsElement.addEventListener("focusout", (event) => {
    const row = editorRow(event);
    if (!row || !event.target.classList.contains("editor-title")) return;
    // A name that was refused is put back to the one the reaction still has.
    event.target.value = store.reaction(row.dataset.reaction)?.title ?? event.target.value;
    event.target.setAttribute("aria-invalid", "false");
    row.querySelector(".editor-problem").textContent = "";
  });

  editorRowsElement.addEventListener("click", (event) => {
    const row = editorRow(event);
    const target = elementOf(event.target);
    if (!row || !target) return;
    const identifier = row.dataset.reaction;
    const refocus = (selector) => editorRowsElement.querySelector(`[data-reaction="${identifier}"] ${selector}`)?.focus({ preventScroll: true });

    const choice = target.closest(".editor-choice");
    if (choice) {
      reactionChoosingSymbol = null;
      store.setSymbol(identifier, SYMBOL_CHOICES[Number(choice.dataset.choice)]);
      refocus(".editor-symbol");
    } else if (target.closest(".editor-symbol")) {
      reactionChoosingSymbol = reactionChoosingSymbol === identifier ? null : identifier;
      renderFull();
      refocus(reactionChoosingSymbol ? ".editor-choice" : ".editor-symbol");
    } else if (target.closest(".editor-remove")) {
      const reaction = store.reaction(identifier);
      if (reactionChoosingSymbol === identifier) reactionChoosingSymbol = null;
      for (const item of store.itemsOf(identifier)) revokePicture(item);
      store.removeReaction(identifier);
      notice.show(demoMessage(doc, "editor.removed", { folder: folderName(reaction) }));
      (addReactionElement.hidden ? editorRowsElement.querySelector(".editor-title") : addReactionElement)?.focus({ preventScroll: true });
    }
  });

  addReactionElement.addEventListener("click", () => {
    const reaction = store.addReaction();
    if (!reaction) return;
    const title = editorRowsElement.querySelector(`[data-reaction="${reaction.id}"] .editor-title`);
    title?.focus({ preventScroll: true });
    title?.select();
  });

  shareButtonElement?.addEventListener("click", async () => {
    const code = codeOfReactionSet(reactionSetOfReactions(store.reactions));
    const fragment = `#set=${code}`;
    if (win?.location) {
      win.location.hash = fragment;
    }
    const shareURL = win?.location?.href ?? fragment;
    try {
      if (win?.navigator?.clipboard?.writeText) {
        await win.navigator.clipboard.writeText(shareURL);
        notice.show(demoMessage(doc, "editor.shareCopied"));
        return;
      }
    } catch {
      // Fall back to the fragment in the address bar when clipboard access is refused.
    }
    notice.show(demoMessage(doc, "editor.shareReady"));
  });

  for (const button of styleButtons) {
    button.addEventListener("click", () => store.setSymbolStyle(button.dataset.style));
  }

  renderFull();

  return {
    handleStoreChange(change) {
      if (change.type === "item-saved" || change.type === "item-removed") {
        updateCounts();
        return;
      }
      if (change.type === "reaction-renamed") {
        // Leave row DOM intact so active typing keeps its cursor and selection.
        return;
      }
      renderFull();
    },
  };
}
