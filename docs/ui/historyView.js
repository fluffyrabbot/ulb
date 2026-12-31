// Demonstration history window with sidebar filtering, search, day grouping, and delegated actions.

import { KINDS, emptyNotice, kindsShown, originShownUnder, titleShownUnder } from "../demonstrationStore.js";
import { countText, element, elementOf, iconElement, kindIcon, revokePicture, symbolElement } from "./elements.js";

function uiLabelsForLang(langAttr) {
  const lang = (langAttr || "en").toLowerCase();
  if (lang.startsWith("zh-hans")) {
    return { reactions: "反应", kinds: "类型", today: "今天", yesterday: "昨天" };
  }
  if (lang.startsWith("zh-hant")) {
    return { reactions: "反應", kinds: "類型", today: "今天", yesterday: "昨天" };
  }
  if (lang.startsWith("es")) {
    return { reactions: "Reacciones", kinds: "Tipos", today: "Hoy", yesterday: "Ayer" };
  }
  if (lang.startsWith("vi")) {
    return { reactions: "Phản ứng", kinds: "Loại", today: "Hôm nay", yesterday: "Hôm qua" };
  }
  return { reactions: "Reactions", kinds: "Kinds", today: "Today", yesterday: "Yesterday" };
}

function dayLabel(date, labels, now = new Date()) {
  const startOfDay = (day) => new Date(day.getFullYear(), day.getMonth(), day.getDate()).getTime();
  const days = Math.round((startOfDay(now) - startOfDay(date)) / 86400000);
  if (days === 0) return labels.today;
  if (days === 1) return labels.yesterday;
  return date.toLocaleDateString(undefined, { year: "numeric", month: "long", day: "numeric" });
}

export function mountHistoryView({ doc, store, notice }) {
  const historySidebarElement = doc.getElementById("history-sidebar");
  const historyItemsElement = doc.getElementById("history-items");
  const historyTitleElement = doc.getElementById("history-title");
  const allItemsLabel = historyTitleElement?.textContent?.trim() || "All Items";
  const uiLabels = uiLabelsForLang(doc?.documentElement?.lang);
  const historyCountElement = doc.getElementById("history-count");
  const historySearchElement = doc.getElementById("history-search");
  let historyFilter = { reactionId: null, kind: null };

  function filterButton(filter, title, count, leading) {
    const pressed = filter.reactionId === historyFilter.reactionId && filter.kind === historyFilter.kind;
    return element(
      doc,
      "button",
      {
        type: "button",
        class: "history-filter",
        "aria-pressed": pressed ? "true" : "false",
        "data-filter-reaction": filter.reactionId ?? "",
        "data-filter-kind": filter.kind ?? "",
      },
      leading,
      element(doc, "span", { class: "history-filter-title" }, title),
      element(doc, "span", { class: "history-filter-count" }, String(count)),
    );
  }

  function thumbnailElement(item) {
    const extension = item.fileName.includes(".") ? item.fileName.split(".").pop().toUpperCase() : "";
    if (item.kind === "images" && item.picture) {
      return element(doc, "div", { class: "history-thumbnail is-picture" }, element(doc, "img", { src: item.picture, alt: "" }));
    }
    if (item.kind === "text") return element(doc, "div", { class: "history-thumbnail is-text" }, item.text ?? item.title);
    if (item.kind === "links") {
      let host = item.title;
      try {
        host = new URL(item.address).hostname;
      } catch {
        // The title stands in for an address that cannot be read.
      }
      return element(doc, "div", { class: "history-thumbnail" }, iconElement(doc, "link"), element(doc, "span", {}, host));
    }
    return element(doc, "div", { class: "history-thumbnail" }, iconElement(doc, kindIcon(item.kind)), element(doc, "span", {}, extension));
  }

  function historyItemElement(item) {
    const time = item.date.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
    const title = titleShownUnder(item);
    const remove = element(
      doc,
      "button",
      { type: "button", class: "history-remove", "aria-label": `Move ${item.title} to the Trash`, title: "Move to Trash" },
      iconElement(doc, "trash"),
    );
    return element(
      doc,
      "article",
      { class: "history-item", "data-item": item.id },
      thumbnailElement(item),
      // Nothing is said twice: no name the preview gives, no site a link's preview names.
      title === null ? null : element(doc, "p", { class: "history-item-title", title }, title),
      element(
        doc,
        "p",
        { class: "history-item-meta" },
        symbolElement(doc, store.reaction(item.reactionId), store.symbolStyle),
        element(doc, "span", { class: "history-item-source" }, [originShownUnder(item), time].filter(Boolean).join(" · ")),
        remove,
      ),
    );
  }

  function historyListRowElement(item) {
    const time = item.date.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
    const remove = element(
      doc,
      "button",
      { type: "button", class: "history-remove", "aria-label": `Move ${item.title} to the Trash`, title: "Move to Trash" },
      iconElement(doc, "trash"),
    );
    return element(
      doc,
      "article",
      { class: "history-list-row", "data-item": item.id },
      symbolElement(doc, store.reaction(item.reactionId), store.symbolStyle),
      element(doc, "span", { class: "history-list-title", title: item.title }, item.title),
      element(doc, "span", { class: "history-list-meta" }, [originShownUnder(item), time].filter(Boolean).join(" · ")),
      remove,
    );
  }

  function render() {
    if (historyFilter.reactionId && !store.reaction(historyFilter.reactionId)) historyFilter = { reactionId: null, kind: null };

    historySidebarElement.replaceChildren(
      filterButton({ reactionId: null, kind: null }, allItemsLabel, store.items.length, iconElement(doc, "layout-grid")),
      element(doc, "h3", {}, uiLabels.reactions),
      ...store.reactions.map((reaction) =>
        filterButton(
          { reactionId: reaction.id, kind: null },
          reaction.title,
          store.itemsOf(reaction.id).length,
          symbolElement(doc, reaction, store.symbolStyle),
        ),
      ),
    );
    const kinds = kindsShown(store.items, historyFilter.kind);
    if (kinds.length > 0) {
      historySidebarElement.append(
        element(doc, "h3", {}, uiLabels.kinds),
        ...kinds.map((kind) =>
          filterButton(
            { reactionId: null, kind: kind.id },
            kind.title,
            store.items.filter((item) => item.kind === kind.id).length,
            iconElement(doc, kind.icon),
          ),
        ),
      );
    }

    const searchText = historySearchElement.value.trim();
    const items = store.itemsMatching({ ...historyFilter, text: searchText });
    historyTitleElement.textContent =
      store.reaction(historyFilter.reactionId)?.title ?? KINDS.find((kind) => kind.id === historyFilter.kind)?.title ?? allItemsLabel;
    historyCountElement.textContent = countText(items.length);

    if (items.length === 0) {
      const noticeInfo = emptyNotice({ reaction: store.reaction(historyFilter.reactionId), kind: historyFilter.kind });
      historyItemsElement.replaceChildren(
        searchText
          ? element(doc, "div", { class: "history-empty" }, element(doc, "strong", {}, `No Results for “${searchText}”`), "Check the spelling or try a new search.")
          : element(doc, "div", { class: "history-empty" }, element(doc, "strong", {}, noticeInfo.title), noticeInfo.description),
      );
      return;
    }

    if (store.historyLayout === "list") {
      historyItemsElement.replaceChildren(
        element(doc, "div", { class: "history-list" }, ...items.map(historyListRowElement)),
      );
      return;
    }

    const days = new Map();
    for (const item of items) {
      const label = dayLabel(item.date, uiLabels);
      if (!days.has(label)) days.set(label, []);
      days.get(label).push(item);
    }
    const gridClass = store.historyDensity === "compact" ? "history-grid is-compact" : "history-grid";
    historyItemsElement.replaceChildren(
      ...[...days].flatMap(([label, dayItems]) => [
        element(doc, "h3", { class: "history-day" }, label),
        element(doc, "div", { class: gridClass }, ...dayItems.map(historyItemElement)),
      ]),
    );
  }

  historySidebarElement.addEventListener("click", (event) => {
    const button = elementOf(event.target)?.closest(".history-filter");
    if (!button) return;
    historyFilter = {
      reactionId: button.dataset.filterReaction || null,
      kind: button.dataset.filterKind || null,
    };
    render();
  });

  historyItemsElement.addEventListener("click", (event) => {
    const removeButton = elementOf(event.target)?.closest(".history-remove");
    if (!removeButton) return;
    const itemElement = removeButton.closest("[data-item]");
    const itemId = itemElement?.dataset.item;
    if (!itemId) return;
    const item = store.items.find((each) => each.id === itemId);
    if (item) revokePicture(item);
    store.remove(itemId);
    notice.show("Moved to the Trash");
  });

  historySearchElement.addEventListener("input", render);

  render();

  return {
    openAt(identifier) {
      historyFilter = { reactionId: identifier, kind: null };
      render();
      doc.getElementById("history")?.scrollIntoView({ block: "start" });
    },
    handleStoreChange() {
      render();
    },
  };
}
