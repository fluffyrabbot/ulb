// The reaction bar: on a right-click over an image, a video, a link or selected text,
// a bar of the application's reactions beside the pointer, to the left of where the
// browser opens its own menu; a click on a reaction saves what was under the pointer.
// It is a row, or a column where the person chose one in the application; every reply
// of the application says which.
//
// On X it runs with xDom.js on every page, since X covers each image with a link and
// plays each video from an address only its own page can read, so the browser's menu
// offers no image or video to save there; it finds X's media as X draws it. On every
// other site it runs once the person has let the extension read the sites they visit,
// and finds what the browser's own menu would.
//
// It adds to the page and changes none of it: it neither cancels the right-click nor
// stops it, so the page and the browser handle it as they would without the extension.
//
// The browser runs this as a classic script, so it may not import; the two message
// types are those named in xMedia.js.

(() => {
  const api = globalThis.browser ?? globalThis.chrome;
  /** Whether this copy of the script can still reach its extension, which a reload or removal ends. */
  const isLive = () => Boolean(api.runtime?.id);
  // A page given the script twice, by its site and by the grant of every site, keeps the first.
  if (globalThis.universalLikeButtonBar?.isLive()) return;
  globalThis.universalLikeButtonBar = { isLive };
  const xDom = globalThis.xDom ?? null;
  const REACTIONS_MESSAGE_TYPE = "media-bar-reactions";
  const SAVE_MESSAGE_TYPE = "media-bar-save";

  /** The side of one reaction's cell, as in the application's own bar. */
  const CELL_SIZE = 52;
  /** The distance kept between the bar and the pointer, and between the bar and the window's edges. */
  const MARGIN = 8;
  /** How long a saved reaction stays shown before the bar closes, in milliseconds. */
  const SAVED_DELAY = 700;
  /** How long a message stays shown before the bar closes, in milliseconds. */
  const MESSAGE_DELAY = 4000;
  /** The height kept free below a column for a message, so one shown does not push the bar out of the window. */
  const MESSAGE_ROOM = 40;

  const STYLE = `
    :host { all: initial; }
    .bar {
      position: fixed;
      z-index: 2147483647;
      box-sizing: border-box;
      display: flex;
      flex-direction: column;
      gap: 4px;
      font: 13px/1.4 system-ui, -apple-system, sans-serif;
      color: #1d1d1f;
    }
    .reactions {
      display: flex;
      flex-wrap: wrap;
      justify-content: center;
      padding: 0;
      border: 1px solid rgb(0 0 0 / 0.12);
      border-radius: ${CELL_SIZE / 2}px;
      background: rgb(246 246 246 / 0.96);
      box-shadow: 0 6px 20px rgb(0 0 0 / 0.25);
    }
    .reactions:empty { display: none; }
    /* A column: as many cells high as the window has room for, then another column. */
    .bar[data-orientation="vertical"] { align-items: center; }
    .bar[data-orientation="vertical"] .reactions:not(:empty) {
      display: grid;
      grid-auto-flow: column;
      grid-auto-columns: ${CELL_SIZE}px;
    }
    .bar[data-orientation="vertical"] .message { width: max-content; max-width: 220px; }
    button {
      all: unset;
      box-sizing: border-box;
      position: relative;
      width: ${CELL_SIZE}px;
      height: ${CELL_SIZE}px;
      display: grid;
      place-items: center;
      font-size: 24px;
      line-height: 1;
      cursor: pointer;
      transition: font-size 80ms ease-out;
    }
    button::before {
      content: "";
      position: absolute;
      inset: 5px;
      border-radius: 50%;
      background: transparent;
    }
    button:hover:not(:disabled)::before,
    button:focus-visible::before { background: rgb(10 132 255 / 0.35); }
    button:hover:not(:disabled), button:focus-visible { font-size: 30px; }
    button .picture { width: 28px; height: 28px; border-radius: 5px; transition: width 80ms ease-out, height 80ms ease-out; }
    button:hover:not(:disabled) .picture, button:focus-visible .picture { width: 34px; height: 34px; }
    button:disabled { cursor: default; opacity: 0.5; }
    button[data-saved] { opacity: 1; }
    button[data-saved]::before { background: rgb(52 199 89 / 0.45); }
    button > span { position: relative; }
    .message {
      align-self: center;
      max-width: 100%;
      box-sizing: border-box;
      padding: 6px 10px;
      border-radius: 10px;
      background: rgb(246 246 246 / 0.96);
      box-shadow: 0 4px 14px rgb(0 0 0 / 0.2);
      overflow-wrap: anywhere;
    }
    .message:empty { display: none; }
    .message[data-kind="error"] { color: #b3261e; }
    @media (prefers-color-scheme: dark) {
      .bar { color: #f5f5f7; }
      .reactions, .message { background: rgb(40 40 40 / 0.96); border-color: rgb(255 255 255 / 0.16); }
      .message[data-kind="error"] { color: #f2b8b5; }
    }
  `;

  /**
   * The application's reactions once they have been read, so a second bar opens at once,
   * and the revision they were read at. Each bar asks again; a bar opened from this copy
   * is filled again if the reactions turn out to have changed.
   */
  let reactions = null;
  let revision = null;
  /** How the application last said the bar is laid out: "horizontal", a row, or "vertical", a column. */
  let orientation = "horizontal";

  /** The orientation a reply says, or null when it says none, as an application from before the choice. */
  function orientationOf(reply) {
    const said = reply?.reactionBarOrientation;
    return said === "vertical" || said === "horizontal" ? said : null;
  }

  /**
   * Lays the reactions out as the orientation says. A column is as many cells high as
   * fit in the window with room for a message, and runs on into another beside it.
   */
  function arrange(bar, group) {
    bar.dataset.orientation = orientation;
    if (orientation !== "vertical") {
      group.style.gridTemplateRows = "";
      return;
    }
    const room = document.documentElement.clientHeight - 2 * MARGIN - MESSAGE_ROOM;
    const perColumn = Math.max(1, Math.floor(room / CELL_SIZE));
    const rows = Math.max(1, Math.min(group.childElementCount, perColumn));
    group.style.gridTemplateRows = `repeat(${rows}, ${CELL_SIZE}px)`;
  }

  /** The element drawing a reaction: the picture the application sent, or the emoji. */
  function face(reaction) {
    if (typeof reaction.picture === "string" && reaction.picture.startsWith("data:image/")) {
      const image = document.createElement("img");
      image.src = reaction.picture;
      image.alt = "";
      image.className = "picture";
      return image;
    }
    const symbol = document.createElement("span");
    symbol.textContent = reaction.symbol;
    return symbol;
  }
  /** The bar shown now: its host element and the means to close it, or null. */
  let shown = null;

  function area(box) {
    return box.width * box.height;
  }

  /** Whether a point lies in a box with an area. */
  function contains(box, x, y) {
    return area(box) > 0 && x >= box.left && x <= box.right && y >= box.top && y <= box.bottom;
  }

  /** Of the given elements, the smallest whose box holds the point: the one drawn innermost. */
  function smallestAt(elements, x, y) {
    let best = null;
    let bestArea = Infinity;
    for (const element of elements) {
      const box = element.getBoundingClientRect();
      if (contains(box, x, y) && area(box) < bestArea) {
        best = element;
        bestArea = area(box);
      }
    }
    return best;
  }

  /** Whether an address is one the application can fetch: http or https. */
  function isWebAddress(address) {
    return typeof address === "string" && /^https?:\/\/[^/]/i.test(address);
  }

  /**
   * The image or video at a point on X, described for the service worker, or null. X
   * lays other elements over its media, so this goes by where each one is drawn and
   * not by which element received the click. A video wins over an image under it,
   * which is its still image.
   */
  function xMediaAt(x, y, path = []) {
    const { isXMediaImage, postIdentifier, videoDescriptor } = xDom;
    const isScope = (element) =>
      element instanceof Element && (element.localName === "article" || element.matches("[role='dialog']"));
    const scope = path.find(isScope) ?? document.elementsFromPoint(x, y).find(isScope) ?? null;
    const root = scope ?? document;
    const video = smallestAt(root.querySelectorAll("video"), x, y);
    if (video) return videoDescriptor(video, postIdentifier(video));
    const images = [...root.querySelectorAll("img")].filter((image) => isXMediaImage(image.currentSrc || image.src));
    const image = smallestAt(images, x, y);
    return image ? { kind: "image", address: image.currentSrc || image.src } : null;
  }

  /** An image or video element described for the service worker, or null when its file has no web address. */
  function described(element) {
    const address = element.currentSrc || element.src;
    if (!isWebAddress(address)) return null;
    return { kind: element instanceof HTMLVideoElement ? "video" : "image", address };
  }

  /**
   * The image or video at a point on any other site, or null. The topmost one drawn
   * there is taken, under whatever the page lays over it; failing that, the smallest
   * visible one whose box holds the point, for a page that lets the pointer pass
   * through its pictures. A video played from an address only the page can read
   * offers nothing, and neither does the still image under it.
   */
  function mediaAt(x, y, path = []) {
    const direct = path.find((element) => element instanceof HTMLImageElement || element instanceof HTMLVideoElement);
    if (direct) return described(direct);
    const topmost = document.elementsFromPoint(x, y).find((element) => element instanceof HTMLImageElement || element instanceof HTMLVideoElement);
    if (topmost) return described(topmost);
    const isVisibleMedia = (element) => element.checkVisibility({ opacityProperty: true, visibilityProperty: true });
    for (const node of path) {
      if (!(node instanceof Element) || node === document.body || node === document.documentElement) continue;
      const scoped = [...node.querySelectorAll("img, video")];
      if (scoped.length > 0) {
        const hit = smallestAt(scoped.filter(isVisibleMedia), x, y);
        if (hit) return described(hit);
      }
    }
    const visible = [...document.querySelectorAll("img, video")].filter(isVisibleMedia);
    const element = smallestAt(visible, x, y);
    return element ? described(element) : null;
  }

  /** The selected text, when the point lies on it, or null. */
  function selectionAt(x, y) {
    const selection = document.getSelection();
    if (!selection || selection.isCollapsed || selection.rangeCount === 0) return null;
    const text = selection.toString().trim();
    if (!text) return null;
    for (let index = 0; index < selection.rangeCount; index += 1) {
      for (const box of selection.getRangeAt(index).getClientRects()) {
        if (contains(box, x, y)) return { kind: "text", text };
      }
    }
    return null;
  }

  /** Whether a right-click is on a field the person types in, where the browser's menu is for editing. */
  function isEditable(path) {
    return path.some(
      (element) =>
        element instanceof HTMLInputElement || element instanceof HTMLTextAreaElement || (element instanceof HTMLElement && element.isContentEditable),
    );
  }

  /** The link a right-click is on, described for the service worker, or null. */
  function linkOn(path) {
    const anchor = path.find((element) => element instanceof HTMLAnchorElement || element instanceof SVGAElement);
    const written = anchor?.href instanceof SVGAnimatedString ? anchor.href.animVal : anchor?.href;
    if (!written) return null;
    let address;
    try {
      address = new URL(written, document.baseURI).href;
    } catch {
      return null;
    }
    return isWebAddress(address) ? { kind: "link", address } : null;
  }

  /**
   * What a right-click is on, described for the service worker, or null: the selected
   * text under the pointer first, then an image or video, then a link, as the browser's
   * own menu names them. A field being typed in offers nothing.
   */
  function subjectAt(event) {
    const path = event.composedPath();
    if (isEditable(path)) return null;
    const { clientX: x, clientY: y } = event;
    return selectionAt(x, y) ?? (xDom ? xMediaAt(x, y, path) : mediaAt(x, y, path)) ?? linkOn(path);
  }

  /** What the bar is called, after what it saves. */
  const BAR_LABELS = {
    image: "Save image with reaction",
    video: "Save video with reaction",
    link: "Save link with reaction",
    text: "Save selected text with reaction",
  };

  /**
   * Where the bar goes: its right edge just left of the pointer and its first cell
   * level with it, so a row's middle is and a column runs down from it. Where that
   * leaves too little room, it goes right of the pointer; it is always kept inside the
   * window.
   */
  function place(bar, x, y) {
    // Measured at the left edge, where it has the whole window's width to lay out in.
    bar.style.left = "0px";
    bar.style.top = "0px";
    const { width, height } = bar.getBoundingClientRect();
    const right = document.documentElement.clientWidth;
    const bottom = document.documentElement.clientHeight;
    let left = x - MARGIN - width;
    if (left < MARGIN) left = x + MARGIN;
    left = Math.max(MARGIN, Math.min(left, right - MARGIN - width));
    const top = Math.max(MARGIN, Math.min(y - CELL_SIZE / 2, bottom - MARGIN - height));
    bar.style.left = `${left}px`;
    bar.style.top = `${top}px`;
  }

  function close() {
    if (!shown) return;
    shown.dispose();
    shown = null;
  }

  /** Asks the service worker for something, answering a failure if it cannot be reached. */
  async function ask(message) {
    try {
      return (await api.runtime.sendMessage(message)) ?? { ok: false, error: "The extension did not answer." };
    } catch (error) {
      // The extension was reloaded or removed since this page was opened.
      return { ok: false, error: "The extension was reloaded. Reload this page to save from it." };
    }
  }

  function open(subject, x, y) {
    close();
    const host = document.createElement("universal-like-button-bar");
    // Open, so tests can reach the buttons; a click counts only when the person made it.
    const root = host.attachShadow({ mode: "open" });
    const style = document.createElement("style");
    style.textContent = STYLE;
    const bar = document.createElement("div");
    bar.className = "bar";
    bar.setAttribute("role", "dialog");
    bar.setAttribute("aria-label", BAR_LABELS[subject.kind]);
    const group = document.createElement("div");
    group.className = "reactions";
    group.setAttribute("role", "group");
    const message = document.createElement("div");
    message.className = "message";
    message.setAttribute("role", "status");
    message.setAttribute("aria-live", "polite");
    bar.append(group, message);
    root.append(style, bar);
    // The bar may be no wider than the window, less a margin on each side.
    bar.style.maxWidth = `${document.documentElement.clientWidth - 2 * MARGIN}px`;
    document.documentElement.append(host);

    let closeTimer = null;
    const closeLater = (delay) => {
      clearTimeout(closeTimer);
      closeTimer = setTimeout(close, delay);
    };
    const showMessage = (text, kind = "information") => {
      message.textContent = text;
      message.dataset.kind = kind;
      place(bar, x, y);
    };

    const onPointerDown = (event) => {
      if (!event.composedPath().includes(host)) close();
    };
    const onKeyDown = (event) => {
      if (event.key === "Escape") close();
    };
    // Scrolling moves what was clicked away from a bar fixed in the window.
    const onScroll = (event) => {
      if (!event.composedPath().includes(host)) close();
    };
    window.addEventListener("pointerdown", onPointerDown, true);
    window.addEventListener("keydown", onKeyDown, true);
    window.addEventListener("scroll", onScroll, true);
    window.addEventListener("resize", close);

    let disposed = false;
    shown = {
      host,
      dispose() {
        disposed = true;
        clearTimeout(closeTimer);
        window.removeEventListener("pointerdown", onPointerDown, true);
        window.removeEventListener("keydown", onKeyDown, true);
        window.removeEventListener("scroll", onScroll, true);
        window.removeEventListener("resize", close);
        host.remove();
      },
    };

    const save = async (reaction, button) => {
      for (const each of group.querySelectorAll("button")) each.disabled = true;
      showMessage("Saving…");
      const reply = await ask({ type: SAVE_MESSAGE_TYPE, reaction: reaction.id, media: subject });
      if (disposed) return;
      if (!reply.ok) {
        showMessage(reply.error ?? "Nothing was saved.", "error");
        for (const each of group.querySelectorAll("button")) each.disabled = false;
        closeLater(MESSAGE_DELAY);
        return;
      }
      button.dataset.saved = "";
      if (reply.complete) {
        showMessage(`Saved under ${reaction.title}.`);
        closeLater(SAVED_DELAY);
      } else {
        showMessage(reply.title ?? "Saved.");
        closeLater(MESSAGE_DELAY);
      }
    };

    const fill = (list) => {
      for (const reaction of list) {
        const button = document.createElement("button");
        button.type = "button";
        button.title = reaction.title;
        button.setAttribute("aria-label", reaction.title);
        button.append(face(reaction));
        button.addEventListener("click", (event) => {
          // The page's own scripts can reach this root too; only a real click saves.
          if (event.isTrusted) save(reaction, button);
        });
        group.append(button);
      }
      arrange(bar, group);
      place(bar, x, y);
    };

    const cached = reactions;
    if (cached) fill(cached);
    else showMessage("Loading reactions…");
    ask({ type: REACTIONS_MESSAGE_TYPE }).then((reply) => {
      if (disposed) return;
      const said = orientationOf(reply);
      const turned = said !== null && said !== orientation;
      if (said !== null) orientation = said;
      if (!reply.ok || !Array.isArray(reply.reactions) || reply.reactions.length === 0) {
        if (cached) return;
        showMessage(reply.error ?? "The reactions could not be loaded.", "error");
        closeLater(MESSAGE_DELAY);
        return;
      }
      const changed = !cached || reply.revision !== revision;
      reactions = reply.reactions;
      revision = reply.revision ?? null;
      if (!changed) {
        // The same reactions, laid out the other way since this page last heard.
        if (turned) {
          arrange(bar, group);
          place(bar, x, y);
        }
        return;
      }
      // Nothing has been clicked yet unless the buttons are disabled by a save.
      if (cached && group.querySelector("button:disabled")) return;
      group.replaceChildren();
      showMessage("");
      fill(reactions);
    });
  }

  // Passive, and in the capture phase so a page that stops the event still lets it through.
  const onContextMenu = (event) => {
    // A copy left in the page by a reload of the extension gives way to the new one.
    if (!isLive()) {
      window.removeEventListener("contextmenu", onContextMenu, true);
      return;
    }
    if (shown && event.composedPath().includes(shown.host)) return;
    const subject = subjectAt(event);
    if (subject) open(subject, event.clientX, event.clientY);
    else close();
  };
  window.addEventListener("contextmenu", onContextMenu, { capture: true, passive: true });
})();
