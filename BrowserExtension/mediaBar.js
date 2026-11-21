// The reaction bar on X's pages. X covers each image with a link and plays each video
// from an address only its own page can read, so the browser's context menu offers no
// image or video to save there. On a right-click over one, this shows a bar of the
// application's reactions beside the pointer, to the left of where the browser opens
// its own menu, and a click on a reaction saves that image or video.
//
// It adds to the page and changes none of it: it neither cancels the right-click nor
// stops it, so the page and the browser handle it as they would without the extension.
//
// The browser runs this as a classic script, so it may not import; the two message
// types are those named in xMedia.js.

(() => {
  const api = globalThis.browser ?? globalThis.chrome;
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

  /**
   * The identifier of the post an element is in. A post links to its own address from
   * its time of posting. Where the page marks that time with a `time` element, the link
   * around it is the one. X's pages as seen on 20 November 2026 have no such element:
   * there the post a page is of is known by the page's address, when the post links to
   * it, and any other post by the first link to a post's own address in it, which is
   * the one in its heading. A page that shows one post alone names it in its address.
   */
  function postIdentifier(element) {
    const post = element.closest("article");
    const ofPage = /\/status\/(\d+)/.exec(location.pathname)?.[1] ?? null;
    const linked = [];
    for (const link of post?.querySelectorAll("a[href*='/status/']") ?? []) {
      const address = link.getAttribute("href") ?? "";
      if (link.querySelector("time")) {
        const match = /\/status\/(\d+)/.exec(address);
        if (match) return match[1];
      }
      // A post's own address, and not that of a part of it such as one of its pictures.
      const own = /^(?:https:\/\/(?:x|twitter)\.com)?\/[^/]+\/status\/(\d+)$/.exec(address);
      if (own) linked.push(own[1]);
    }
    if (ofPage && linked.includes(ofPage)) return ofPage;
    return linked[0] ?? ofPage;
  }

  /**
   * The image or video at a point, described for the service worker, or null. The page
   * lays other elements over its media, so this goes by where each one is drawn and not
   * by which element received the click. A video wins over an image under it, which is
   * its still image.
   */
  function mediaAt(x, y) {
    const video = smallestAt(document.querySelectorAll("video"), x, y);
    if (video) {
      return {
        kind: "video",
        source: video.currentSrc || video.src || video.querySelector("source")?.src || "",
        poster: video.poster || "",
        post: postIdentifier(video),
      };
    }
    const images = [...document.querySelectorAll("img")].filter((image) =>
      /^https:\/\/pbs\.twimg\.com\/media\//.test(image.currentSrc || image.src),
    );
    const image = smallestAt(images, x, y);
    return image ? { kind: "image", address: image.currentSrc || image.src } : null;
  }

  /**
   * Where the bar goes: its right edge just left of the pointer and its middle level
   * with it. Where that leaves too little room, it goes right of the pointer; it is
   * always kept inside the window.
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

  function open(media, x, y) {
    close();
    const host = document.createElement("universal-like-button-bar");
    // Open, so tests can reach the buttons; a click counts only when the person made it.
    const root = host.attachShadow({ mode: "open" });
    const style = document.createElement("style");
    style.textContent = STYLE;
    const bar = document.createElement("div");
    bar.className = "bar";
    bar.setAttribute("role", "dialog");
    bar.setAttribute("aria-label", media.kind === "video" ? "Save video with reaction" : "Save image with reaction");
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
    // Scrolling moves the media away from a bar fixed in the window.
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
      const reply = await ask({ type: SAVE_MESSAGE_TYPE, reaction: reaction.id, media });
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
      place(bar, x, y);
    };

    const cached = reactions;
    if (cached) fill(cached);
    else showMessage("Loading reactions…");
    ask({ type: REACTIONS_MESSAGE_TYPE }).then((reply) => {
      if (disposed) return;
      if (!reply.ok || !Array.isArray(reply.reactions) || reply.reactions.length === 0) {
        if (cached) return;
        showMessage(reply.error ?? "The reactions could not be loaded.", "error");
        closeLater(MESSAGE_DELAY);
        return;
      }
      const changed = !cached || reply.revision !== revision;
      reactions = reply.reactions;
      revision = reply.revision ?? null;
      if (!changed) return;
      // Nothing has been clicked yet unless the buttons are disabled by a save.
      if (cached && group.querySelector("button:disabled")) return;
      group.replaceChildren();
      showMessage("");
      fill(reactions);
    });
  }

  // Passive, and in the capture phase so a page that stops the event still lets it through.
  window.addEventListener(
    "contextmenu",
    (event) => {
      if (shown && event.composedPath().includes(shown.host)) return;
      const media = mediaAt(event.clientX, event.clientY);
      if (media) open(media, event.clientX, event.clientY);
      else close();
    },
    { capture: true, passive: true },
  );
})();
