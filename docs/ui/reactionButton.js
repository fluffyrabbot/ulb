// Floating demonstration reaction button and draggable sample interactions.

import { captureFromTransfer } from "../demonstrationStore.js";
import { element, elementOf, symbolElement } from "./elements.js";

/** How long the button stays open after the last sign of a drag from outside the page. */
const DRAG_SILENCE_MILLISECONDS = 600;

export function mountReactionButton({ doc, store, notice, saveUnder, openHistoryAt }) {
  const buttonElement = doc.getElementById("reaction-button");
  let draggedCapture = null;
  let chosenSample = null;
  let outsideDragTimer = null;
  let outsideDragIsActive = false;

  function render() {
    buttonElement.style.setProperty("--count", String(store.reactions.length));
    buttonElement.classList.toggle("is-vertical", store.buttonOrientation === "vertical");
    buttonElement.replaceChildren(
      ...store.reactions.map((reaction) =>
        element(
          doc,
          "button",
          { type: "button", class: "reaction-cell", "data-reaction": reaction.id, "aria-label": reaction.title, title: reaction.title },
          symbolElement(doc, reaction, store.symbolStyle),
        ),
      ),
    );
  }

  function refreshOpen() {
    const open = draggedCapture !== null || chosenSample !== null || outsideDragIsActive;
    buttonElement.classList.toggle("is-open", open);
    if (!open) for (const cell of buttonElement.querySelectorAll(".is-target")) cell.classList.remove("is-target");
  }

  function captureOf(sample) {
    const capture = JSON.parse(sample.dataset.capture);
    if (capture.picture && !/^(?:https?:|data:|blob:|\/)/i.test(capture.picture)) {
      capture.picture = new URL(capture.picture, new URL("../", import.meta.url)).href;
    }
    return capture;
  }

  function chooseReactionNotice() {
    const lang = (doc?.documentElement?.lang || "en").toLowerCase();
    if (lang.startsWith("zh-hans")) return "现在请在按钮上选择一个反应";
    if (lang.startsWith("zh-hant")) return "現在請在按鈕上選擇一個反應";
    if (lang.startsWith("es")) return "Ahora elige una reacción en el botón";
    if (lang.startsWith("vi")) return "Bây giờ hãy chọn một phản ứng trên nút";
    return "Now choose a reaction on the button";
  }

  function chooseSample(sample) {
    if (chosenSample) chosenSample.classList.remove("is-chosen");
    chosenSample = sample;
    if (sample) {
      sample.classList.add("is-chosen");
      notice.show(chooseReactionNotice());
    }
    refreshOpen();
  }

  function endDrag() {
    draggedCapture = null;
    outsideDragIsActive = false;
    clearTimeout(outsideDragTimer);
    refreshOpen();
  }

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

  for (const sample of doc.querySelectorAll(".sample")) {
    sample.addEventListener("dragstart", (event) => {
      const capture = captureOf(sample);
      chooseSample(null);
      draggedCapture = capture;
      event.dataTransfer.effectAllowed = "copy";
      event.dataTransfer.setData("text/plain", capture.address ?? capture.text ?? capture.title ?? capture.fileName);
      refreshOpen();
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

  // Every drag over the page is answered so a file dropped beside the button is refused.
  function answerDrag(event) {
    event.preventDefault();
    if (!elementOf(event.target)?.closest(".reaction-cell")) event.dataTransfer.dropEffect = "none";
    if (draggedCapture) return;
    outsideDragIsActive = true;
    clearTimeout(outsideDragTimer);
    outsideDragTimer = setTimeout(endDrag, DRAG_SILENCE_MILLISECONDS);
    refreshOpen();
  }
  doc.addEventListener("dragenter", answerDrag);
  doc.addEventListener("dragover", answerDrag);
  doc.addEventListener("drop", (event) => {
    event.preventDefault();
    endDrag();
  });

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
    else notice.show("That drop carries nothing the button can save");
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

  render();

  return {
    clearSelectionOnEscape() {
      if (chosenSample) chooseSample(null);
    },
    handleStoreChange(change) {
      if (change.type === "item-removed") return;
      if (change.type === "item-saved") {
        // The cell is not drawn again, so the mark of a save is taken off and put
        // back: a mark left on from an earlier save would not play a second time.
        const cell = buttonElement.querySelector(`[data-reaction="${change.saved.reactionId}"]`);
        if (cell) {
          cell.classList.remove("is-saved");
          void cell.offsetWidth;
          cell.classList.add("is-saved");
        }
        return;
      }
      render();
    },
  };
}
