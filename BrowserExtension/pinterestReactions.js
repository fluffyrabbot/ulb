// How a save is known on Pinterest's pages: given to a pin, whose picture is the point.
// reactionWatcher.js, loaded before this, does the watching.
//
// Pinterest shows no Save control to a browser not signed in, so the control was not
// seen. It is known as others' published code knows it, by the name
// `PinBetterSaveButton`, and its state by what it says, in English: "Save", and
// "Saved" once the pin is on a board. In another language nothing is reported. A pin
// saved by choosing a board from the list beside the control, and a pin taken off a
// board, which Pinterest does in a dialog, are not noticed.
//
// What was seen, on 20 November 2026: a pin's own page is at `/pin/number/`, and its
// picture is the image inside the element named `pin-closeup-image`, served from
// i.pinimg.com. The picture's address is sent with the report, and the application
// fetches it; without one, the record is a link.

(() => {
  const { collapsed, shortened } = globalThis.externalReactionText;

  const MAXIMUM_TITLE_LENGTH = 200;
  const NAMED = "[data-test-id='PinBetterSaveButton'], [data-test-id='closeup-save-button'], [data-test-id='SaveButton']";
  /** A pin in a list of pins. */
  const LISTED_PIN = "[data-test-id='pin'], [data-test-id='pinWrapper'], [data-grid-item='true']";
  const PIN_PATH = /^\/pin\/(?:[^/]*--)?([A-Za-z0-9_-]{1,64})\/?$/;

  /** The number of the pin a path names, or null. */
  function pinNumber(path) {
    return PIN_PATH.exec(path)?.[1] ?? null;
  }

  /** The address of an image at the largest size the page offers it in, when Pinterest's host for pictures serves it. */
  function pictureAddress(image) {
    if (!image) return null;
    let best = { address: image.currentSrc || image.src, size: 0 };
    for (const candidate of (image.getAttribute("srcset") ?? "").split(",")) {
      const [address, size] = candidate.trim().split(/\s+/);
      const number = Number.parseFloat(size ?? "");
      if (address && number > best.size) best = { address, size: number };
    }
    try {
      const address = new URL(best.address, location.href);
      return address.protocol === "https:" && address.hostname === "i.pinimg.com" ? address.href : null;
    } catch {
      return null;
    }
  }

  globalThis.watchExternalReactions({
    // The control changes over once Pinterest has answered.
    settleDelay: 2000,
    gestures: [
      {
        externalReaction: "pinterest-save",
        isControl: (element) => element.matches("button, [role='button']") && Boolean(element.closest(NAMED)),
        controlIn: (scope) => scope.querySelector(`${NAMED} button, button${NAMED}`) ?? scope.querySelector(NAMED),
        isGiven(control) {
          const says = collapsed(control.textContent);
          if (says === "Saved") return true;
          return says === "Save" ? false : null;
        },
      },
    ],
    subjectOf(control) {
      const listed = control.closest(LISTED_PIN);
      let number;
      let image;
      let title;
      if (listed) {
        const link = [...listed.querySelectorAll("a[href*='/pin/']")].find((each) => pinNumber(new URL(each.href).pathname));
        if (!link) return null;
        number = pinNumber(new URL(link.href).pathname);
        image = listed.querySelector("img");
        title = collapsed(link.getAttribute("aria-label")) || collapsed(image?.alt);
      } else {
        // Outside any list, the control is of the pin the page is of.
        number = pinNumber(location.pathname);
        if (!number) return null;
        image = document.querySelector("[data-test-id='pin-closeup-image'] img");
        title = collapsed(document.querySelector("[data-test-id='pinTitle']")?.textContent) || collapsed(document.title);
      }
      return {
        address: `https://www.pinterest.com/pin/${number}/`,
        title: title ? shortened(title, MAXIMUM_TITLE_LENGTH) : "Pin on Pinterest",
        scope: listed ?? document.body,
        imageAddress: pictureAddress(image),
      };
    },
  });
})();
