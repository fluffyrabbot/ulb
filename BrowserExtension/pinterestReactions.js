// How a save is known on Pinterest's pages: given to a pin, whose picture is the point.
// reactionWatcher.js, loaded before this, does the watching.
//
// As seen signed in on 20 November 2026, the Save control is a button inside an element
// named `quick-save-button`, on a pin in a list once the pointer is over it and beside
// the pin a page is of. It says "Save", and "Saved" once the pin is saved; among one's
// own pins it says "Save" again. In another language nothing is reported. The names
// others' published code knows the control by are read too. A pin saved by choosing a
// board from the list beside the control, and a pin taken off a board, which Pinterest
// does in a dialog, are not noticed. One pin saved from a list that day was recorded
// as its picture, at the size Pinterest calls the original.
//
// A pin in a list is the element named `pin`, which holds a link to the pin's own page
// at `/pin/number/` and its picture. The pin a page is of is laid out in the element
// named `closeup-body`, which is itself an item of the grid the pins under it are in
// and holds no link to itself; its picture is the image in `closeup-image-main`, and
// its title, when it has one, is in `pinTitle`. Pictures are served from i.pinimg.com.
// The picture's address is sent with the report as its one picture, and the
// application fetches it; without one, the record is a link.

(() => {
  const { MAXIMUM_TEXT_LENGTH, collapsed, parseURL, shortened } = globalThis.universalLikeButtonCommon;

  const NAMED = ":is([data-test-id='quick-save-button'], [data-test-id='PinBetterSaveButton'], [data-test-id='closeup-save-button'], [data-test-id='SaveButton'])";
  /** Where the pin a page is of is laid out. */
  const CLOSEUP = "[data-test-id='closeup-body']";
  const CLOSEUP_IMAGE = "[data-test-id='closeup-image-main'] img, [data-test-id='closeup-image'] img, [data-test-id='pin-closeup-image'] img";
  const PIN_LINK = "a[href*='/pin/']";
  const PIN_PATH = /^\/pin\/(?:[^/]*--)?([A-Za-z0-9_-]{1,64})\/?$/;

  /** The number of the pin a path names, or null. */
  function pinNumber(path) {
    return PIN_PATH.exec(path)?.[1] ?? null;
  }

  /** The address of an image at the largest size the page offers it in, when Pinterest's host for pictures serves it. */
  function pictureAddress(image) {
    if (!image) return null;
    const widthCandidates = [];
    const densityCandidates = [];
    for (const candidate of (image.getAttribute("srcset") ?? "").split(",")) {
      const [address, descriptor] = candidate.trim().split(/\s+/);
      if (!address) continue;
      if (!descriptor) {
        densityCandidates.push({ address, size: 1 });
        continue;
      }
      const widthMatch = /^(\d+(?:\.\d+)?)w$/i.exec(descriptor);
      if (widthMatch) {
        widthCandidates.push({ address, size: Number.parseFloat(widthMatch[1]) });
        continue;
      }
      const densityMatch = /^(\d+(?:\.\d+)?)x$/i.exec(descriptor);
      if (densityMatch) {
        densityCandidates.push({ address, size: Number.parseFloat(densityMatch[1]) });
      }
    }
    const pool = widthCandidates.length > 0 ? widthCandidates : densityCandidates;
    let bestAddress = image.currentSrc || image.src;
    let bestSize = 0;
    for (const entry of pool) {
      if (entry.size > bestSize) {
        bestAddress = entry.address;
        bestSize = entry.size;
      }
    }
    const address = parseURL(bestAddress, location.href);
    return address && address.protocol === "https:" && address.hostname === "i.pinimg.com" ? address.href : null;
  }

  /**
   * The pin in a list that a control is of, or null when the control is of the pin the
   * page is of. An item of the grid counts only when it links to a pin: the pin a page
   * is of is an item too.
   */
  function listedPin(control) {
    if (control.closest(CLOSEUP)) return null;
    const pin = control.closest("[data-test-id='pin']") ?? control.closest("[data-test-id='pinWrapper']");
    if (pin) return pin;
    const item = control.closest("[data-grid-item='true']");
    return item?.querySelector(PIN_LINK) ? item : null;
  }

  globalThis.watchExternalReactions({
    // The control changes over once Pinterest has answered.
    settleDelay: 2000,
    gestures: [
      {
        externalReaction: "pinterest-save",
        isControl: (element) => element.matches("button, [role='button']") && Boolean(element.closest(NAMED)),
        controlIn: (scope) => scope.querySelector(`${NAMED} button, ${NAMED} [role='button'], button${NAMED}, [role='button']${NAMED}`),
        isGiven(control) {
          const says = collapsed(control.textContent);
          if (says === "Saved") return true;
          return says === "Save" ? false : null;
        },
      },
    ],
    subjectOf(control) {
      const listed = listedPin(control);
      let number;
      let image;
      let title;
      let scope = listed;
      if (listed) {
        // Some pins in a list link to no page of their own, and are not recorded.
        const link = [...listed.querySelectorAll(PIN_LINK)].find((each) => {
          const url = parseURL(each.getAttribute("href"), location.href);
          return url && pinNumber(url.pathname);
        });
        if (!link) return null;
        const linkURL = parseURL(link.getAttribute("href"), location.href);
        number = linkURL ? pinNumber(linkURL.pathname) : null;
        if (!number) return null;
        image = listed.querySelector("img");
        // The link says the pin's title and that it leads to the pin's page.
        title = collapsed(link.getAttribute("aria-label")).replace(/ pin page$/i, "") || collapsed(image?.alt);
      } else {
        number = pinNumber(location.pathname);
        if (!number) return null;
        scope = control.closest(CLOSEUP) ?? document.body;
        image = scope.querySelector(CLOSEUP_IMAGE);
        // A pin without a title leaves the page's, after a count of what is new.
        title =
          collapsed(scope.querySelector("[data-test-id='pinTitle']")?.textContent) ||
          collapsed(document.title.replace(/^\(\d+\+?\)\s*/, ""));
      }
      return {
        address: `https://www.pinterest.com/pin/${number}/`,
        title: title ? shortened(title, MAXIMUM_TEXT_LENGTH) : "Pin on Pinterest",
        scope,
        media: [pictureAddress(image)].filter(Boolean).map((address) => ({ kind: "image", address })),
      };
    },
  });
})();
