// SPDX-License-Identifier: MIT
// The search the extension runs inside a page, once, after a reaction is chosen under
// "Save image behind link". The browser copies this function's text into the page, so it
// must stand alone: it may use nothing declared outside its own body.

/**
 * The address of the image behind the link with the given address, or null when there
 * is none. The browser does not say which element was clicked, so every link with that
 * address is considered, and one rule picks among their images:
 *
 * 1. A link's images are the image elements inside it. A link with none has the CSS
 *    background images of itself and the elements inside it. A link with none of those
 *    either is taken to be laid over its image, and has the image elements its box
 *    overlaps.
 * 2. Images on screen are preferred to images scrolled out of view.
 * 3. The largest wins: by its own area when inside the link, by the overlapped area
 *    otherwise. The first in document order wins a tie.
 */
export function imageBehindLink(linkAddress) {
  const normalized = (address) => {
    if (typeof address !== "string" || !address.trim() || address.length > 8192 || /[\\\x00-\x1f\x7f]/.test(address)) return null;
    if (/^[a-z][a-z0-9+.-]*:/i.test(address) && !/^https?:\/\/[^/\s]/i.test(address)) return null;
    try {
      const url = new URL(address, document.baseURI);
      return ["http:", "https:"].includes(url.protocol) && !url.username && !url.password ? url.href : null;
    } catch {
      return null;
    }
  };
  if (!(document.documentElement instanceof HTMLElement)) return null;
  const wanted = normalized(linkAddress);
  if (!wanted) return null;

  /** Every element under a root, in document order, including those in open shadow trees. */
  const elementsIn = (root) => {
    const elements = [];
    const stack = [root.firstElementChild];
    while (stack.length && elements.length < 4096) {
      const element = stack.pop();
      if (!element) continue;
      elements.push(element);
      stack.push(element.nextElementSibling, element.firstElementChild, element.shadowRoot?.firstElementChild);
    }
    return elements;
  };

  const overlap = (first, second) =>
    Math.max(0, Math.min(first.right, second.right) - Math.max(first.left, second.left)) *
    Math.max(0, Math.min(first.bottom, second.bottom) - Math.max(first.top, second.top));
  const viewport = { left: 0, top: 0, right: window.innerWidth, bottom: window.innerHeight };

  const isImageElement = (element) => element.localName === "img";
  const imageAddress = (element) => {
    if (isImageElement(element)) return normalized(element.currentSrc || element.src);
    const background = /url\((["']?)(.*?)\1\)/.exec(getComputedStyle(element).backgroundImage);
    return background ? normalized(background[2]) : null;
  };

  const everyElement = elementsIn(document);
  const allImages = everyElement.filter(isImageElement);
  let cachedImageBoxes = null;
  const imageBoxes = () => (cachedImageBoxes ??= allImages.map((element) => ({ element, box: element.getBoundingClientRect() })));
  const links = everyElement.filter(
    (element) => element.localName === "a" && typeof element.href === "string" && normalized(element.href) === wanted,
  );

  const candidates = [];
  const consider = (element, size, box) => {
    const address = size > 0 ? imageAddress(element) : null;
    if (address) candidates.push({ address, size, onScreen: overlap(box, viewport) > 0 });
  };
  const considerByOwnArea = (elements) => {
    for (const element of elements) {
      const box = element.getBoundingClientRect();
      consider(element, box.width * box.height, box);
    }
  };
  for (const link of links.slice(0, 32)) {
    const countBefore = candidates.length;
    const inside = elementsIn(link);
    considerByOwnArea(inside.filter(isImageElement));
    if (candidates.length > countBefore) continue;
    considerByOwnArea([link, ...inside]);
    if (candidates.length > countBefore) continue;
    const linkBox = link.getBoundingClientRect();
    for (const { element, box } of imageBoxes()) {
      consider(element, overlap(box, linkBox), box);
    }
  }

  const pool = candidates.some((candidate) => candidate.onScreen)
    ? candidates.filter((candidate) => candidate.onScreen)
    : candidates;
  let best = null;
  for (const candidate of pool) {
    if (!best || candidate.size > best.size) best = candidate;
  }
  return best ? best.address : null;
}
