// SPDX-License-Identifier: MIT
// Pinterest external-reaction adapter: watches quick-save buttons on grid pins (`pin` /
// `pinWrapper`) and closeup pin pages (`closeup-body`), extracting the highest-resolution
// `i.pinimg.com` image candidate from `srcset`.

(() => {
  const {
    bestSrcsetAddress,
    matchingElements,
    MAXIMUM_TEXT_LENGTH,
    collapsed,
    parseURL,
    registerSiteExtractor,
    shortened,
  } = globalThis.universalLikeButtonCommon;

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

  const isPinterestImageURL = (url) => url.protocol === "https:" && url.hostname === "i.pinimg.com";

  /** The address of an image at the largest size the page offers it in, when Pinterest's host for pictures serves it. */
  function pictureAddress(image) {
    if (!image) return null;
    const fromSrcset = bestSrcsetAddress(image, location.href, isPinterestImageURL);
    if (fromSrcset) return fromSrcset;
    const address = parseURL(image.currentSrc || image.src, location.href);
    return address && isPinterestImageURL(address) ? address.href : null;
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

  const POST = "[data-test-id='closeup-body'], [data-test-id='pin'], [data-test-id='pinWrapper'], [data-grid-item='true']";

  function isListedPinRoot(element) {
    if (!element || element.closest(CLOSEUP)) return false;
    if (element.matches("[data-test-id='pin'], [data-test-id='pinWrapper']")) return true;
    if (element.matches("[data-grid-item='true']")) return !element.querySelector(CLOSEUP);
    return false;
  }

  function pinIdentity(post) {
    if (isListedPinRoot(post)) {
      // Some grid pins have no permalink.
      for (const link of matchingElements(post, PIN_LINK)) {
        const number = pinNumber(parseURL(link.getAttribute("href"), location.href)?.pathname);
        if (number) return { address: `https://www.pinterest.com/pin/${number}/`, link, scope: post };
      }
      return null;
    }
    const number = pinNumber(location.pathname);
    const scope = post?.closest?.(CLOSEUP) ?? post ?? document.body;
    return number ? { address: `https://www.pinterest.com/pin/${number}/`, scope } : null;
  }

  function subjectRoot(control) {
    return listedPin(control) ?? control.closest(CLOSEUP) ?? document.body;
  }

  function extractPost(post) {
    const identity = pinIdentity(post);
    if (!identity) return null;
    const { address, link, scope } = identity;
    let image;
    let title;
    if (link) {
      image = scope.querySelector("img");
      // The link says the pin's title and that it leads to the pin's page.
      title = collapsed(link.getAttribute("aria-label")).replace(/ pin page$/i, "") || collapsed(image?.alt);
    } else {
      image = scope.querySelector(CLOSEUP_IMAGE);
      // A pin without a title leaves the page's, after a count of what is new.
      title =
        collapsed(scope.querySelector("[data-test-id='pinTitle']")?.textContent) ||
        collapsed(document.title.replace(/^\(\d+\+?\)\s*/, ""));
    }
    return {
      address,
      title: title ? shortened(title, MAXIMUM_TEXT_LENGTH) : "Pin on Pinterest",
      scope,
      media: [pictureAddress(image)].filter(Boolean).map((address) => ({ kind: "image", address })),
    };
  }

  const gestures = [
    {
      externalReaction: "pinterest-save",
      isControl: (element) => element.matches("button, [role='button']") && Boolean(element.closest(NAMED)),
      controlIn: (scope) =>
        scope?.querySelector(`${NAMED} button, ${NAMED} [role='button'], button${NAMED}, [role='button']${NAMED}`) ?? null,
      isGiven(control) {
        const says = collapsed(control.textContent);
        if (says === "Saved") return true;
        return says === "Save" ? false : null;
      },
    },
  ];

  registerSiteExtractor("pinterest", { postSelector: POST, extractPost, gestures });

  globalThis.watchExternalReactions({
    identifier: "pinterest",
    postSelector: POST,
    // The control changes over once Pinterest has answered.
    settleDelay: 2000,
    gestures,
    subjectIdentityOf: (control) => pinIdentity(subjectRoot(control)),
    subjectOf: (control) => extractPost(subjectRoot(control)),
  });
})();
