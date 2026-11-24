// Simulated browser context menu demonstration with delegated reaction selection.

import { BROWSER_CAPTURE } from "./demonstrationExamples.js";
import { element, elementOf, iconElement, symbolElement } from "./elements.js";

export function mountBrowserMenu({ doc, store, saveUnder }) {
  const browserPageElement = doc.querySelector(".browser-page");
  const browserPictureElement = doc.getElementById("browser-picture");
  const menuButtonElement = doc.getElementById("browser-menu-button");
  const menuElement = doc.getElementById("context-menu");

  function render() {
    const inert = (title) => element(doc, "div", { class: "menu-row is-inert", "aria-hidden": "true" }, title);
    const reactions = store.reactions.map((reaction) =>
      element(
        doc,
        "button",
        { type: "button", class: "menu-row", role: "menuitem", "data-reaction": reaction.id },
        symbolElement(doc, reaction, store.symbolStyle),
        reaction.title,
      ),
    );
    menuElement.replaceChildren(
      element(
        doc,
        "div",
        { class: "menu-panel" },
        inert("Open image in new tab"),
        inert("Save image as…"),
        inert("Copy image"),
        element(doc, "div", { class: "menu-rule" }),
        element(doc, "div", { class: "menu-row is-open", "aria-hidden": "true" }, "Save with reaction", iconElement(doc, "chevron-right")),
      ),
      element(
        doc,
        "div",
        { class: "menu-panel", role: "menu", "aria-label": "Save with reaction" },
        element(doc, "div", { class: "menu-row is-heading", role: "presentation" }, "Save image"),
        ...reactions,
      ),
    );
  }

  function openMenu(left, top) {
    render();
    menuElement.hidden = false;
    const room = browserPageElement.clientWidth - menuElement.offsetWidth - 8;
    menuElement.style.left = `${Math.max(8, Math.min(left, room))}px`;
    menuElement.style.top = `${Math.max(8, top)}px`;
    menuButtonElement.setAttribute("aria-expanded", "true");
    menuElement.querySelector("[role=menuitem]")?.focus({ preventScroll: true });
  }

  function closeMenu() {
    menuElement.hidden = true;
    menuButtonElement.setAttribute("aria-expanded", "false");
  }

  menuElement.addEventListener("click", (event) => {
    const row = elementOf(event.target)?.closest("[role=menuitem][data-reaction]");
    if (!row) return;
    closeMenu();
    saveUnder(row.dataset.reaction, BROWSER_CAPTURE);
    menuButtonElement.focus({ preventScroll: true });
  });

  browserPictureElement.addEventListener("contextmenu", (event) => {
    event.preventDefault();
    const bounds = browserPageElement.getBoundingClientRect();
    openMenu(event.clientX - bounds.left, event.clientY - bounds.top);
  });

  menuButtonElement.addEventListener("click", () => {
    if (!menuElement.hidden) closeMenu();
    else openMenu(browserPictureElement.offsetLeft + 24, browserPictureElement.offsetTop + 24);
  });

  menuElement.addEventListener("keydown", (event) => {
    if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
    event.preventDefault();
    const rows = [...menuElement.querySelectorAll("[role=menuitem]")];
    const next = rows.indexOf(doc.activeElement) + (event.key === "ArrowDown" ? 1 : -1);
    rows[(next + rows.length) % rows.length]?.focus();
  });

  return {
    handlePointerDown(event) {
      const target = elementOf(event.target);
      if (!menuElement.hidden && !target?.closest("#context-menu, #browser-menu-button")) closeMenu();
    },
    handleEscape() {
      if (!menuElement.hidden) {
        closeMenu();
        menuButtonElement.focus({ preventScroll: true });
      }
    },
    handleStoreChange(change) {
      if (menuElement.hidden) return;
      if (change.type === "item-saved" || change.type === "item-removed") return;
      render();
    },
  };
}
