// SPDX-License-Identifier: MIT
// Pinterest external-reaction adapter: watches quick-save buttons on grid pins (`pin` /
// `pinWrapper`) and closeup pin pages (`closeup-body`), extracting the highest-resolution
// `i.pinimg.com` image candidate from `srcset`.

(() => {
  const { matchingElements, MAXIMUM_TEXT_LENGTH, collapsed, parseURL, shortened } = globalThis.universalLikeButtonCommon;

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
    for (const candidate of (image.getAttribute("srcset") ?? "").slice(0, 16384).split(",", 64)) {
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

  (globalThis.universalLikeButtonSiteExtractors ??= {}).pinterest = {
    identifier: "pinterest",
    postSelector: POST,
    extractPost,
    gestures: Object.fromEntries(
      gestures.map((each) => [
        each.externalReaction,
        {
          controlIn: each.controlIn,
          isGivenIn(post) {
            const control = each.controlIn(post);
            return control ? each.isGiven(control) : null;
          },
        },
      ]),
    ),
  };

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
