// Simulated browser pointer capture bar + native context menu demonstration with
// multi-candidate switching (`Image` / `Link` / `Code` / `Paper` / `PDF` / `Page`)
// and hands-free keyboard invocation (`[` / `]` to switch targets, `1`–`9` to save).

import { BROWSER_SCENES } from "./demonstrationExamples.js";
import { element, elementOf, iconElement, symbolElement } from "./elements.js";
import { demoMessage } from "./i18n.js";
import { createKeyElement } from "./shortcuts.js";

export function mountBrowserMenu({ doc, store, saveUnder }) {
  const browserPageElement = doc.querySelector(".browser-page");
  const browserAddressElement = doc.getElementById("browser-address");
  const sceneTabsElement = doc.getElementById("browser-scenes");
  const scenePanels = new Map(
    [...doc.querySelectorAll("[data-browser-scene]")].map((panel) => [panel.dataset.browserScene, panel]),
  );
  const browserPictureElement = doc.getElementById("browser-picture");
  const menuButtonElement = doc.getElementById("browser-menu-button");
  const keyboardButtonElement = doc.getElementById("browser-keyboard-button");
  const menuElement = doc.getElementById("context-menu");

  let activeSceneId = BROWSER_SCENES[0].id;
  let activeCandidateIndex = 0;
  let openMode = "pointer"; // "pointer" | "keyboard"

  const currentScene = () => BROWSER_SCENES.find((scene) => scene.id === activeSceneId) ?? BROWSER_SCENES[0];
  const activeCandidate = () => {
    const scene = currentScene();
    return scene.candidates[activeCandidateIndex] ?? scene.candidates[0];
  };

  function renderScenes() {
    if (sceneTabsElement) {
      sceneTabsElement.replaceChildren(
        ...BROWSER_SCENES.map((scene) =>
          element(
            doc,
            "button",
            {
              type: "button",
              class: "browser-scene-tab",
              "data-scene-tab": scene.id,
              "aria-pressed": String(scene.id === activeSceneId),
            },
            scene.id ? demoMessage(doc, `browser.scene.${scene.id}`) : scene.label,
          ),
        ),
      );
    }
    const scene = currentScene();
    if (browserAddressElement) browserAddressElement.textContent = scene.address;
    for (const [id, panel] of scenePanels) {
      panel.hidden = id !== activeSceneId;
    }
  }

  function render() {
    const scene = currentScene();
    const candidate = activeCandidate();
    const isKeyboard = openMode === "keyboard";

    const chips = scene.candidates.map((entry, index) => {
      const active = index === activeCandidateIndex;
      const localizedLabel = entry.id ? demoMessage(doc, `browser.label.${entry.id}`) : entry.label;
      const children = [element(doc, "span", {}, localizedLabel)];
      if (active && entry.detail) {
        children.push(element(doc, "span", { class: "capture-chip-detail" }, `· ${entry.detail}`));
      }
      return element(
        doc,
        "button",
        {
          type: "button",
          class: "capture-chip",
          "data-candidate-index": String(index),
          "aria-pressed": String(active),
        },
        ...children,
      );
    });

    const stripChildren = [
      element(doc, "div", { class: "capture-chips", role: "group", "aria-label": demoMessage(doc, "browser.captureTarget") }, ...chips),
    ];
    if (isKeyboard) {
      const switchWord = demoMessage(doc, "browser.switchWord");
      const saveWord = demoMessage(doc, "browser.saveWord");
      const hintChildren = scene.candidates.length > 1
        ? [
            createKeyElement(doc, "[", { ariaHidden: false }),
            " / ",
            createKeyElement(doc, "]", { ariaHidden: false }),
            ` ${switchWord} · `,
            createKeyElement(doc, "1", { ariaHidden: false }),
            "–",
            createKeyElement(doc, "9", { ariaHidden: false }),
            ` ${saveWord}`,
          ]
        : [
            createKeyElement(doc, "1", { ariaHidden: false }),
            "–",
            createKeyElement(doc, "9", { ariaHidden: false }),
            ` ${saveWord}`,
          ];
      stripChildren.push(
        element(doc, "span", { class: "capture-kbd-hint", "aria-hidden": "true" }, ...hintChildren),
      );
    }

    const barReactions = store.reactions.map((reaction) =>
      element(
        doc,
        "button",
        {
          type: "button",
          class: "capture-bar-reaction",
          "data-bar-reaction": reaction.id,
          "aria-label": reaction.title,
          title: reaction.title,
        },
        symbolElement(doc, reaction, store.symbolStyle),
      ),
    );

    const candidateHeading = candidate.id ? demoMessage(doc, `browser.heading.${candidate.id}`) : candidate.heading;
    const captureBar = element(
      doc,
      "div",
      {
        class: "capture-bar-demo",
        role: "dialog",
        "aria-label": demoMessage(doc, "browser.withReaction", { heading: candidateHeading }),
      },
      element(doc, "div", { class: "capture-bar-strip" }, ...stripChildren),
      element(doc, "div", { class: "capture-bar-reactions", role: "group" }, ...barReactions),
    );

    if (isKeyboard) {
      menuElement.replaceChildren(captureBar);
      return;
    }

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
      captureBar,
      element(
        doc,
        "div",
        { class: "menu-cluster" },
        element(
          doc,
          "div",
          { class: "menu-panel" },
          inert(demoMessage(doc, scene.id === "picture" ? "browser.openImage" : "browser.copy")),
          inert(demoMessage(doc, scene.id === "picture" ? "browser.saveImageAs" : "browser.inspect")),
          element(doc, "div", { class: "menu-rule" }),
          element(doc, "div", { class: "menu-row is-open", "aria-hidden": "true" }, demoMessage(doc, "browser.saveWithReaction"), iconElement(doc, "chevron-right")),
        ),
        element(
          doc,
          "div",
          { class: "menu-panel", role: "menu", "aria-label": demoMessage(doc, "browser.saveWithReaction") },
          element(doc, "div", { class: "menu-row is-heading", role: "presentation" }, candidateHeading),
          ...reactions,
        ),
      ),
    );
  }

  function positionMenu(left, top) {
    const room = browserPageElement.clientWidth - menuElement.offsetWidth - 8;
    menuElement.style.left = `${Math.max(8, Math.min(left, room))}px`;
    menuElement.style.top = `${Math.max(8, top)}px`;
  }

  function openMenu(left, top, mode = "pointer") {
    openMode = mode;
    render();
    menuElement.hidden = false;
    positionMenu(left, top);
    menuButtonElement.setAttribute("aria-expanded", String(mode === "pointer"));
    keyboardButtonElement?.setAttribute("aria-expanded", String(mode === "keyboard"));
    if (mode === "keyboard") {
      menuElement.querySelector("[data-bar-reaction]")?.focus({ preventScroll: true });
    } else {
      menuElement.querySelector("[role=menuitem]")?.focus({ preventScroll: true });
    }
  }

  function closeMenu() {
    menuElement.hidden = true;
    menuButtonElement.setAttribute("aria-expanded", "false");
    keyboardButtonElement?.setAttribute("aria-expanded", "false");
  }

  function saveCurrentWith(reactionId) {
    const candidate = activeCandidate();
    const returnButton = openMode === "keyboard" ? keyboardButtonElement ?? menuButtonElement : menuButtonElement;
    closeMenu();
    saveUnder(reactionId, candidate.capture);
    returnButton.focus({ preventScroll: true });
  }

  function selectCandidate(nextIndex, focusChip = false) {
    const count = currentScene().candidates.length;
    activeCandidateIndex = (nextIndex + count) % count;
    render();
    if (focusChip) {
      menuElement.querySelectorAll("[data-candidate-index]")[activeCandidateIndex]?.focus({ preventScroll: true });
    } else if (openMode === "keyboard") {
      menuElement.querySelector("[data-bar-reaction]")?.focus({ preventScroll: true });
    } else {
      menuElement.querySelector("[role=menuitem]")?.focus({ preventScroll: true });
    }
  }

  sceneTabsElement?.addEventListener("click", (event) => {
    const tab = elementOf(event.target)?.closest("[data-scene-tab]");
    if (!tab) return;
    activeSceneId = tab.dataset.sceneTab;
    activeCandidateIndex = 0;
    closeMenu();
    renderScenes();
  });

  menuElement.addEventListener("click", (event) => {
    const chip = elementOf(event.target)?.closest("[data-candidate-index]");
    if (chip) {
      selectCandidate(Number(chip.dataset.candidateIndex), true);
      return;
    }
    const barReaction = elementOf(event.target)?.closest("[data-bar-reaction]");
    if (barReaction) {
      saveCurrentWith(barReaction.dataset.barReaction);
      return;
    }
    const row = elementOf(event.target)?.closest("[role=menuitem][data-reaction]");
    if (!row) return;
    saveCurrentWith(row.dataset.reaction);
  });

  for (const panel of scenePanels.values()) {
    panel.addEventListener("contextmenu", (event) => {
      event.preventDefault();
      activeCandidateIndex = 0;
      const bounds = browserPageElement.getBoundingClientRect();
      openMenu(event.clientX - bounds.left, event.clientY - bounds.top, "pointer");
    });
  }

  menuButtonElement.addEventListener("click", () => {
    if (!menuElement.hidden && openMode === "pointer") closeMenu();
    else {
      activeCandidateIndex = 0;
      const anchor = scenePanels.get(activeSceneId) ?? browserPictureElement;
      openMenu((anchor?.offsetLeft ?? 20) + 12, (anchor?.offsetTop ?? 20) + 20, "pointer");
    }
  });

  keyboardButtonElement?.addEventListener("click", () => {
    if (!menuElement.hidden && openMode === "keyboard") closeMenu();
    else {
      activeCandidateIndex = 0;
      const anchor = scenePanels.get(activeSceneId) ?? browserPictureElement;
      openMenu((anchor?.offsetLeft ?? 20) + 12, (anchor?.offsetTop ?? 20) + 20, "keyboard");
    }
  });

  menuElement.addEventListener("keydown", (event) => {
    const count = currentScene().candidates.length;
    if ((event.key === "[" || event.key === "]") && count > 1) {
      event.preventDefault();
      selectCandidate(event.key === "]" ? activeCandidateIndex + 1 : activeCandidateIndex - 1);
      return;
    }
    if (/^[1-9]$/.test(event.key)) {
      const reaction = store.reactions[Number(event.key) - 1];
      if (reaction) {
        event.preventDefault();
        saveCurrentWith(reaction.id);
        return;
      }
    }
    if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
    const rows = [...menuElement.querySelectorAll("[role=menuitem]")];
    if (rows.length === 0) return;
    event.preventDefault();
    const next = rows.indexOf(doc.activeElement) + (event.key === "ArrowDown" ? 1 : -1);
    rows[(next + rows.length) % rows.length]?.focus();
  });

  renderScenes();

  return {
    handlePointerDown(event) {
      const target = elementOf(event.target);
      if (!menuElement.hidden && !target?.closest("#context-menu, #browser-menu-button, #browser-keyboard-button")) {
        closeMenu();
      }
    },
    handleEscape() {
      if (!menuElement.hidden) {
        const returnButton = openMode === "keyboard" ? keyboardButtonElement ?? menuButtonElement : menuButtonElement;
        closeMenu();
        returnButton.focus({ preventScroll: true });
      }
    },
    handleStoreChange(change) {
      if (menuElement.hidden) return;
      if (change.type === "item-saved" || change.type === "item-removed") return;
      render();
    },
  };
}
