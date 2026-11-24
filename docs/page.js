// The page's behaviour: a working copy of the reaction button, and the folder listing,
// history, browser menu and reactions editor that follow what is dropped on it.

import {
  DemonstrationStore,
  KINDS,
  MAXIMUM_REACTION_COUNT,
  SYMBOL_CHOICES,
  TINT_COLORS,
  captureFromTransfer,
  emptyNotice,
  folderName,
  kindsShown,
  originShownUnder,
  titleShownUnder,
} from "./demonstrationStore.js";
import { applicationAddressOfReactionSet, reactionSetOfFragment, reactionStyle } from "./reactionSet.js";
import { release } from "./release.js";
import { tablerIconPaths } from "./tablerIconPaths.js";

const SVG_NAMESPACE = "http://www.w3.org/2000/svg";
/** How long the button stays open after the last sign of a drag from outside the page. */
const DRAG_SILENCE_MILLISECONDS = 600;
const NOTICE_MILLISECONDS = 2600;

const store = new DemonstrationStore();
// Emoji are drawn by the visitor's system; only Apple's match the application's.
store.symbolStyle = /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent) ? "emoji" : "icons";

// MARK: Elements

function h(tag, attributes = {}, ...children) {
  const element = document.createElement(tag);
  for (const [name, value] of Object.entries(attributes)) {
    if (value === null || value === undefined || value === false) continue;
    element.setAttribute(name, value === true ? "" : String(value));
  }
  element.append(...children.filter((child) => child !== null && child !== undefined));
  return element;
}

function iconElement(name, color = "currentColor") {
  const svg = document.createElementNS(SVG_NAMESPACE, "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("aria-hidden", "true");
  svg.setAttribute("class", "icon");
  const path = document.createElementNS(SVG_NAMESPACE, "path");
  path.setAttribute("d", tablerIconPaths[name] ?? "");
  path.setAttribute("fill", color);
  svg.append(path);
  return svg;
}

/** A reaction's emoji or its tinted icon, as the chosen style has it. */
function symbolElement(reaction, style = store.symbolStyle) {
  const symbol = h("span", { class: "symbol", "data-symbol-style": style });
  if (style === "emoji" && reaction.emoji) symbol.textContent = reaction.emoji;
  else symbol.append(iconElement(reaction.icon.name, TINT_COLORS[reaction.icon.tint]));
  return symbol;
}

function countText(count) {
  return count === 1 ? "1 item" : `${count} items`;
}

function kindIcon(kind) {
  return KINDS.find((candidate) => candidate.id === kind)?.icon ?? "file";
}

function elementOf(target) {
  return target instanceof Element ? target : target?.parentElement ?? null;
}

// MARK: Notice

const noticeElement = document.getElementById("notice");
let noticeTimer = null;

function showNotice(text) {
  noticeElement.textContent = text;
  noticeElement.classList.add("is-shown");
  clearTimeout(noticeTimer);
  noticeTimer = setTimeout(() => noticeElement.classList.remove("is-shown"), NOTICE_MILLISECONDS);
}

function saveUnder(identifier, capture) {
  const item = store.save(identifier, capture);
  if (item) showNotice(`Saved under ${folderName(store.reaction(identifier))}`);
  return item;
}

// MARK: The reaction button

const buttonElement = document.getElementById("reaction-button");
/** The capture of the sample being dragged, while one is. */
let draggedCapture = null;
/** The sample chosen by a click or a key, waiting for a reaction. */
let chosenSample = null;
let outsideDragTimer = null;
let outsideDragIsActive = false;

function renderButton() {
  buttonElement.style.setProperty("--count", String(store.reactions.length));
  buttonElement.replaceChildren(
    ...store.reactions.map((reaction) =>
      h(
        "button",
        { type: "button", class: "reaction-cell", "data-reaction": reaction.id, "aria-label": reaction.title, title: reaction.title },
        symbolElement(reaction),
      ),
    ),
  );
}

function refreshButtonOpen() {
  const open = draggedCapture !== null || chosenSample !== null || outsideDragIsActive;
  buttonElement.classList.toggle("is-open", open);
  if (!open) for (const cell of buttonElement.querySelectorAll(".is-target")) cell.classList.remove("is-target");
}

function captureOf(sample) {
  return JSON.parse(sample.dataset.capture);
}

function chooseSample(sample) {
  if (chosenSample) chosenSample.classList.remove("is-chosen");
  chosenSample = sample;
  if (sample) {
    sample.classList.add("is-chosen");
    showNotice("Now choose a reaction on the button");
  }
  refreshButtonOpen();
}

function endDrag() {
  draggedCapture = null;
  outsideDragIsActive = false;
  clearTimeout(outsideDragTimer);
  refreshButtonOpen();
}

/** What a drop that did not start on one of the page's samples carries. */
function captureFromDrop(dataTransfer) {
  const files = [...dataTransfer.files];
  const capture = captureFromTransfer({
    files: files.map((file) => ({ name: file.name, type: file.type })),
    addresses: dataTransfer.getData("text/uri-list"),
    text: dataTransfer.getData("text/plain"),
  });
  if (capture?.kind === "images") capture.picture = URL.createObjectURL(files[0]);
  return capture;
}

for (const sample of document.querySelectorAll(".sample")) {
  sample.addEventListener("dragstart", (event) => {
    const capture = captureOf(sample);
    chooseSample(null);
    draggedCapture = capture;
    event.dataTransfer.effectAllowed = "copy";
    event.dataTransfer.setData("text/plain", capture.address ?? capture.text ?? capture.title ?? capture.fileName);
    refreshButtonOpen();
  });
  sample.addEventListener("dragend", endDrag);
  sample.addEventListener("click", () => chooseSample(chosenSample === sample ? null : sample));
  sample.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" && event.key !== " ") return;
    event.preventDefault();
    chooseSample(sample);
    buttonElement.querySelector(".reaction-cell")?.focus();
  });
}

// Every drag over the page is answered, so that a file dropped beside the button is
// refused and the browser does not open it in place of the page.
function answerDrag(event) {
  event.preventDefault();
  if (!elementOf(event.target)?.closest(".reaction-cell")) event.dataTransfer.dropEffect = "none";
  if (draggedCapture) return;
  // A drag from outside the page says when it arrives but not reliably when it leaves,
  // so the button closes once the drag has been silent for a moment.
  outsideDragIsActive = true;
  clearTimeout(outsideDragTimer);
  outsideDragTimer = setTimeout(endDrag, DRAG_SILENCE_MILLISECONDS);
  refreshButtonOpen();
}
document.addEventListener("dragenter", answerDrag);
document.addEventListener("dragover", answerDrag);
document.addEventListener("drop", (event) => {
  event.preventDefault();
  endDrag();
});

// A cell accepts the drag both as it enters and while it stays: a browser allows the
// drop when the last of these was answered.
function acceptDrag(event) {
  const cell = elementOf(event.target)?.closest(".reaction-cell");
  if (!cell) return;
  event.preventDefault();
  event.dataTransfer.dropEffect = "copy";
  for (const other of buttonElement.querySelectorAll(".is-target")) if (other !== cell) other.classList.remove("is-target");
  cell.classList.add("is-target");
}
buttonElement.addEventListener("dragenter", acceptDrag);
buttonElement.addEventListener("dragover", acceptDrag);
buttonElement.addEventListener("dragleave", (event) => {
  elementOf(event.target)?.closest(".reaction-cell")?.classList.remove("is-target");
});
buttonElement.addEventListener("drop", (event) => {
  const cell = elementOf(event.target)?.closest(".reaction-cell");
  if (!cell) return;
  event.preventDefault();
  const capture = draggedCapture ?? captureFromDrop(event.dataTransfer);
  endDrag();
  if (capture) saveUnder(cell.dataset.reaction, capture);
  else showNotice("That drop carries nothing the button can save");
});
buttonElement.addEventListener("click", (event) => {
  const cell = elementOf(event.target)?.closest(".reaction-cell");
  if (!cell) return;
  if (!chosenSample) {
    openHistoryAt(cell.dataset.reaction);
    return;
  }
  const sample = chosenSample;
  chooseSample(null);
  saveUnder(cell.dataset.reaction, captureOf(sample));
  sample.focus({ preventScroll: true });
});

// MARK: The folder listing

const listingElement = document.getElementById("listing");
const listingCountElement = document.getElementById("listing-count");

function renderListing(arrivedIdentifier = null) {
  listingCountElement.textContent = countText(store.items.length);
  listingElement.replaceChildren(
    ...store.reactions.flatMap((reaction) => {
      const items = store.itemsOf(reaction.id).sort((left, right) => left.fileName.localeCompare(right.fileName));
      return [
        h(
          "li",
          { class: "listing-folder", "data-folder": reaction.id },
          iconElement("folder"),
          h("span", {}, folderName(reaction)),
          h("span", { class: "listing-folder-count" }, String(items.length)),
        ),
        ...items.map((item) =>
          h(
            "li",
            { class: item.id === arrivedIdentifier ? "listing-file is-arrived" : "listing-file", "data-item": item.id },
            iconElement(kindIcon(item.kind)),
            h("span", { class: "listing-file-name" }, item.fileName),
          ),
        ),
      ];
    }),
  );
}

// MARK: The history

const historySidebarElement = document.getElementById("history-sidebar");
const historyItemsElement = document.getElementById("history-items");
const historyTitleElement = document.getElementById("history-title");
const historyCountElement = document.getElementById("history-count");
const historySearchElement = document.getElementById("history-search");
/** What the sidebar has chosen: one reaction, one kind, or neither for every item. */
let historyFilter = { reactionId: null, kind: null };

function filterButton(filter, title, count, leading) {
  const pressed = filter.reactionId === historyFilter.reactionId && filter.kind === historyFilter.kind;
  const button = h(
    "button",
    { type: "button", class: "history-filter", "aria-pressed": pressed ? "true" : "false" },
    leading,
    h("span", { class: "history-filter-title" }, title),
    h("span", { class: "history-filter-count" }, String(count)),
  );
  button.addEventListener("click", () => {
    historyFilter = filter;
    renderHistory();
  });
  return button;
}

function dayLabel(date, now = new Date()) {
  const startOfDay = (day) => new Date(day.getFullYear(), day.getMonth(), day.getDate()).getTime();
  const days = Math.round((startOfDay(now) - startOfDay(date)) / 86400000);
  if (days === 0) return "Today";
  if (days === 1) return "Yesterday";
  return date.toLocaleDateString(undefined, { year: "numeric", month: "long", day: "numeric" });
}

function thumbnailElement(item) {
  const extension = item.fileName.includes(".") ? item.fileName.split(".").pop().toUpperCase() : "";
  if (item.kind === "images" && item.picture) {
    return h("div", { class: "history-thumbnail is-picture" }, h("img", { src: item.picture, alt: "" }));
  }
  if (item.kind === "text") return h("div", { class: "history-thumbnail is-text" }, item.text ?? item.title);
  if (item.kind === "links") {
    let host = item.title;
    try {
      host = new URL(item.address).hostname;
    } catch {
      // The title stands in for an address that cannot be read.
    }
    return h("div", { class: "history-thumbnail" }, iconElement("link"), h("span", {}, host));
  }
  return h("div", { class: "history-thumbnail" }, iconElement(kindIcon(item.kind)), h("span", {}, extension));
}

function revokePicture(item) {
  if (item?.picture?.startsWith("blob:")) URL.revokeObjectURL(item.picture);
}

function historyItemElement(item) {
  const time = item.date.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
  const title = titleShownUnder(item);
  const remove = h("button", { type: "button", class: "history-remove", "aria-label": `Move ${item.title} to the Trash`, title: "Move to Trash" }, iconElement("trash"));
  remove.addEventListener("click", () => {
    revokePicture(item);
    store.remove(item.id);
    showNotice("Moved to the Trash");
  });
  return h(
    "article",
    { class: "history-item", "data-item": item.id },
    thumbnailElement(item),
    // Nothing is said twice: no name the preview gives, no site a link's preview names.
    title === null ? null : h("p", { class: "history-item-title", title }, title),
    h(
      "p",
      { class: "history-item-meta" },
      symbolElement(store.reaction(item.reactionId)),
      h("span", { class: "history-item-source" }, [originShownUnder(item), time].filter(Boolean).join(" · ")),
      remove,
    ),
  );
}

function renderHistory() {
  if (historyFilter.reactionId && !store.reaction(historyFilter.reactionId)) historyFilter = { reactionId: null, kind: null };

  historySidebarElement.replaceChildren(
    filterButton({ reactionId: null, kind: null }, "All Items", store.items.length, iconElement("layout-grid")),
    h("h3", {}, "Reactions"),
    ...store.reactions.map((reaction) =>
      filterButton({ reactionId: reaction.id, kind: null }, reaction.title, store.itemsOf(reaction.id).length, symbolElement(reaction)),
    ),
  );
  // No heading over no kinds: with nothing saved there is none to list.
  const kinds = kindsShown(store.items, historyFilter.kind);
  if (kinds.length > 0) {
    historySidebarElement.append(
      h("h3", {}, "Kinds"),
      ...kinds.map((kind) =>
        filterButton(
          { reactionId: null, kind: kind.id },
          kind.title,
          store.items.filter((item) => item.kind === kind.id).length,
          iconElement(kind.icon),
        ),
      ),
    );
  }

  const searchText = historySearchElement.value.trim();
  const items = store.itemsMatching({ ...historyFilter, text: searchText });
  historyTitleElement.textContent =
    store.reaction(historyFilter.reactionId)?.title ?? KINDS.find((kind) => kind.id === historyFilter.kind)?.title ?? "All Items";
  historyCountElement.textContent = countText(items.length);

  if (items.length === 0) {
    const notice = emptyNotice({ reaction: store.reaction(historyFilter.reactionId), kind: historyFilter.kind });
    historyItemsElement.replaceChildren(
      searchText
        ? h("div", { class: "history-empty" }, h("strong", {}, `No Results for “${searchText}”`), "Check the spelling or try a new search.")
        : h("div", { class: "history-empty" }, h("strong", {}, notice.title), notice.description),
    );
    return;
  }

  const days = new Map();
  for (const item of items) {
    const label = dayLabel(item.date);
    if (!days.has(label)) days.set(label, []);
    days.get(label).push(item);
  }
  historyItemsElement.replaceChildren(
    ...[...days].flatMap(([label, dayItems]) => [
      h("h3", { class: "history-day" }, label),
      h("div", { class: "history-grid" }, ...dayItems.map(historyItemElement)),
    ]),
  );
}

/** Shows the history at a reaction, as a click on the application's button does. */
function openHistoryAt(identifier) {
  historyFilter = { reactionId: identifier, kind: null };
  renderHistory();
  document.getElementById("history").scrollIntoView({ block: "start" });
}

historySearchElement.addEventListener("input", renderHistory);

// MARK: The browser's menu

const browserPageElement = document.querySelector(".browser-page");
const browserPictureElement = document.getElementById("browser-picture");
const menuButtonElement = document.getElementById("browser-menu-button");
const menuElement = document.getElementById("context-menu");
const BROWSER_CAPTURE = {
  kind: "images",
  title: "Sailing at noon",
  fileName: "sailboat.svg",
  source: "example.com",
  address: "https://example.com/sailing",
  picture: "samples/sailboat.svg",
};

function renderMenu() {
  const inert = (title) => h("div", { class: "menu-row is-inert", "aria-hidden": "true" }, title);
  const reactions = store.reactions.map((reaction) => {
    const row = h("button", { type: "button", class: "menu-row", role: "menuitem", "data-reaction": reaction.id }, symbolElement(reaction), reaction.title);
    row.addEventListener("click", () => {
      closeMenu();
      saveUnder(reaction.id, BROWSER_CAPTURE);
      menuButtonElement.focus({ preventScroll: true });
    });
    return row;
  });
  menuElement.replaceChildren(
    h(
      "div",
      { class: "menu-panel" },
      inert("Open image in new tab"),
      inert("Save image as…"),
      inert("Copy image"),
      h("div", { class: "menu-rule" }),
      h("div", { class: "menu-row is-open", "aria-hidden": "true" }, "Save with reaction", iconElement("chevron-right")),
    ),
    h(
      "div",
      { class: "menu-panel", role: "menu", "aria-label": "Save with reaction" },
      h("div", { class: "menu-row is-heading", role: "presentation" }, "Save image"),
      ...reactions,
    ),
  );
}

/** Opens the menu at a point of the browser's page, kept inside its width. */
function openMenu(left, top) {
  renderMenu();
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
  const next = rows.indexOf(document.activeElement) + (event.key === "ArrowDown" ? 1 : -1);
  rows[(next + rows.length) % rows.length]?.focus();
});
document.addEventListener("pointerdown", (event) => {
  const target = elementOf(event.target);
  if (!menuElement.hidden && !target?.closest("#context-menu, #browser-menu-button")) closeMenu();
});
document.addEventListener("keydown", (event) => {
  if (event.key !== "Escape") return;
  if (!menuElement.hidden) {
    closeMenu();
    menuButtonElement.focus({ preventScroll: true });
  }
  if (chosenSample) chooseSample(null);
});

// MARK: The reactions editor

const editorRowsElement = document.getElementById("editor-rows");
const editorCountElement = document.getElementById("editor-count");
const addReactionElement = document.getElementById("add-reaction");
const styleButtons = [...document.querySelectorAll(".editor-style button")];
/** The reaction whose symbol choices are shown, if any. */
let reactionChoosingSymbol = null;
/** What the rows were last built from; they are rebuilt only when it changes, so typing keeps its place. */
let editorSignature = null;

function editorRowElement(reaction, number) {
  const choosing = reactionChoosingSymbol === reaction.id;
  const choices = choosing
    ? h(
        "div",
        { class: "editor-choices", role: "group", "aria-label": `Symbols for reaction ${number}` },
        ...SYMBOL_CHOICES.map((choice, index) =>
          h("button", { type: "button", class: "editor-choice", "data-choice": index, "aria-label": choice.icon.name.replaceAll("-", " ") }, symbolElement(choice)),
        ),
      )
    : null;
  return h(
    "li",
    { class: "editor-row", "data-reaction": reaction.id },
    h("button", { type: "button", class: "editor-symbol", "aria-label": `Symbol of reaction ${number}`, "aria-expanded": choosing ? "true" : "false" }, symbolElement(reaction)),
    h("input", { class: "editor-title", type: "text", value: reaction.title, maxlength: 40, autocomplete: "off", "aria-label": `Name of reaction ${number}` }),
    h("span", { class: "editor-items" }),
    store.reactions.length > 1
      ? h("button", { type: "button", class: "editor-remove", "aria-label": `Remove reaction ${number}`, title: "Remove" }, iconElement("trash"))
      : h("span", {}),
    h("p", { class: "editor-problem", role: "alert" }),
    choices,
  );
}

function renderEditor() {
  for (const button of styleButtons) button.setAttribute("aria-pressed", button.dataset.style === store.symbolStyle ? "true" : "false");

  const signature = JSON.stringify([
    store.symbolStyle,
    reactionChoosingSymbol,
    store.reactions.map((reaction) => [reaction.id, reaction.emoji, reaction.icon.name, reaction.icon.tint]),
  ]);
  if (signature !== editorSignature) {
    editorSignature = signature;
    editorRowsElement.replaceChildren(...store.reactions.map((reaction, index) => editorRowElement(reaction, index + 1)));
  }
  for (const row of editorRowsElement.children) {
    row.querySelector(".editor-items").textContent = countText(store.itemsOf(row.dataset.reaction).length);
  }

  const full = store.reactions.length >= MAXIMUM_REACTION_COUNT;
  addReactionElement.hidden = full;
  editorCountElement.textContent = full
    ? `${store.reactions.length} of ${MAXIMUM_REACTION_COUNT}. The button holds at most ${MAXIMUM_REACTION_COUNT} reactions.`
    : `${store.reactions.length} of ${MAXIMUM_REACTION_COUNT}`;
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
    renderEditor();
    refocus(reactionChoosingSymbol ? ".editor-choice" : ".editor-symbol");
  } else if (target.closest(".editor-remove")) {
    const reaction = store.reaction(identifier);
    if (reactionChoosingSymbol === identifier) reactionChoosingSymbol = null;
    for (const item of store.itemsOf(identifier)) revokePicture(item);
    store.removeReaction(identifier);
    showNotice(`${folderName(reaction)} moved to the Trash`);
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
for (const button of styleButtons) button.addEventListener("click", () => store.setSymbolStyle(button.dataset.style));

// MARK: What can be downloaded

function renderRelease() {
  const system = release.minimumSystemVersion.replace(/\.0$/, "");
  const requirement = `Version ${release.version} needs macOS ${system} or later.`;
  const notes = {
    diskImageAddress: release.diskImageAddress
      ? `${requirement} Signed and notarized.`
      : `${requirement} The signed build is not published yet.`,
    extensionAddress: release.extensionAddress ? "From the Chrome Web Store." : "Not in the Chrome Web Store yet.",
  };
  for (const link of document.querySelectorAll("[data-release-link]")) {
    const address = release[link.dataset.releaseLink];
    if (address) {
      link.setAttribute("href", address);
      link.removeAttribute("aria-disabled");
      link.hidden = false;
    } else if (link.dataset.releaseLink === "sourceAddress") {
      link.hidden = true;
    } else {
      link.removeAttribute("href");
      link.setAttribute("role", "link");
      link.setAttribute("aria-disabled", "true");
    }
  }
  for (const note of document.querySelectorAll("[data-release-note]")) note.textContent = notes[note.dataset.releaseNote] ?? "";
  for (const text of document.querySelectorAll("[data-release-text=version]")) text.textContent = release.version;
}

// MARK: A shared button

/**
 * Draws the set of reactions the address tells after its hash, if it tells one. An
 * address that tells none leaves what is drawn as it is: the hash is also how the
 * page's own links move within it, and following one does not take the button away.
 */
function renderSharedSet() {
  const set = reactionSetOfFragment(location.hash);
  if (!set) return;
  const style = reactionStyle(set);
  document.getElementById("shared-set-heading").textContent = style.title;
  const cells = set.entries.slice(0, MAXIMUM_REACTION_COUNT).map((entry) =>
    h("li", {}, h("span", { class: "shared-set-symbol", "aria-hidden": "true" }, entry.emoji), h("span", { class: "shared-set-name" }, entry.title)),
  );
  if (set.customCount > 0) {
    cells.push(
      h("li", { class: "shared-set-more" }, h("span", { class: "shared-set-symbol" }, `+${set.customCount}`), h("span", { class: "shared-set-name" }, "by hand")),
    );
  }
  document.getElementById("shared-set-reactions").replaceChildren(...cells);
  document.getElementById("shared-set-lines").textContent = style.lines.join(" ");
  // The application offers only the registry's reactions, so a set with none has no link to it.
  const application = document.getElementById("shared-set-application");
  application.parentElement.hidden = set.entries.length === 0;
  if (set.entries.length > 0) application.href = applicationAddressOfReactionSet(set);
  else application.removeAttribute("href");
  document.getElementById("shared-set").hidden = false;
}
window.addEventListener("hashchange", renderSharedSet);

// MARK: Start

function renderAll(arrivedIdentifier = null) {
  renderButton();
  renderListing(arrivedIdentifier);
  renderHistory();
  if (!menuElement.hidden) renderMenu();
  renderEditor();
}

/** A few items saved a little while ago, so the folders and the history show what they hold. */
function saveExamples(now = new Date()) {
  const minutesAgo = (minutes) => new Date(now.getTime() - minutes * 60000);
  store.save("bookmark", { kind: "links", title: "Tabler Icons", address: "https://tabler.io/icons", source: "Safari" }, minutesAgo(47));
  store.save(
    "heart",
    { kind: "images", title: "Mountains at dawn", fileName: "mountains.svg", source: "Safari", picture: "samples/mountains.svg" },
    minutesAgo(21),
  );
  store.save("thumbs-up", { kind: "text", text: "Things to read on the train", source: "Notes" }, minutesAgo(6));
}

for (const placeholder of document.querySelectorAll("[data-icon]")) placeholder.append(iconElement(placeholder.dataset.icon));
saveExamples();
renderRelease();
renderSharedSet();
renderAll();

store.subscribe((change) => {
  renderAll(change.saved?.id ?? null);
  if (!change.saved) return;
  const cell = buttonElement.querySelector(`[data-reaction="${change.saved.reactionId}"]`);
  cell?.classList.add("is-saved");
});
document.documentElement.dataset.ready = "true";
