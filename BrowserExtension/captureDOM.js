// SPDX-License-Identifier: MIT
// Shared DOM and presentation helpers for the classic capture scripts.

(() => {
  const { collapsed, isInlineImageAddress, isWebAddress, parseURL } = globalThis.universalLikeButtonCommon;

  function isVisibleElement(element, rectangle = (node) => node.getBoundingClientRect()) {
    if (typeof element.checkVisibility === "function") {
      return element.checkVisibility({ opacityProperty: true, visibilityProperty: true });
    }
    const style = getComputedStyle(element);
    if (style.display === "none" || style.visibility === "hidden" || parseFloat(style.opacity) === 0) return false;
    const box = rectangle(element);
    return box.width > 0 && box.height > 0;
  }

  function isSavableImageAddress(address) {
    return isWebAddress(address) || isInlineImageAddress(address);
  }

  function decodedFileName(value) {
    try { return decodeURIComponent(value); } catch { return value; }
  }

  function wordCountDetail(text) {
    const words = collapsed(text).split(" ").filter(Boolean).length;
    return words === 1 ? "1 word" : `${words} words`;
  }

  function hostDetail(address) {
    const parsed = parseURL(address);
    return parsed ? parsed.hostname.replace(/^www\./, "") : "";
  }

  function dimensionsDetail(element, rectangle = (node) => node.getBoundingClientRect?.()) {
    if (element instanceof HTMLImageElement && element.naturalWidth > 0 && element.naturalHeight > 0) {
      return `${element.naturalWidth}×${element.naturalHeight}`;
    }
    if (element instanceof HTMLVideoElement && element.videoWidth > 0 && element.videoHeight > 0) {
      return `${element.videoWidth}×${element.videoHeight}`;
    }
    const box = rectangle(element);
    if (box && box.width >= 1 && box.height >= 1) {
      return `${Math.round(box.width)}×${Math.round(box.height)}`;
    }
    return "";
  }

  /** Picks the largest-resolution URL from `srcset` when present, falling back to `currentSrc || src`. */
  function bestImageAddress(image) {
    if (!image) return null;
    const srcset = image.getAttribute?.("srcset") ?? "";
    let bestAddress = image.currentSrc || image.src || "";
    if (typeof srcset === "string" && srcset.length <= 16384 && !srcset.toLowerCase().includes("data:") && srcset.trim()) {
      const widthCandidates = [];
      const densityCandidates = [];
      for (const candidate of srcset.split(",", 64)) {
        const [rawUrl, descriptor] = candidate.trim().split(/\s+/);
        if (!parseURL(rawUrl, document.baseURI)) continue;
        if (!descriptor) {
          densityCandidates.push({ address: rawUrl, size: 1 });
          continue;
        }
        const widthMatch = /^(\d+(?:\.\d+)?)w$/i.exec(descriptor);
        if (widthMatch) {
          widthCandidates.push({ address: rawUrl, size: Number.parseFloat(widthMatch[1]) });
          continue;
        }
        const densityMatch = /^(\d+(?:\.\d+)?)x$/i.exec(descriptor);
        if (densityMatch) {
          densityCandidates.push({ address: rawUrl, size: Number.parseFloat(densityMatch[1]) });
        }
      }
      const pool = widthCandidates.length > 0 ? widthCandidates : densityCandidates;
      let bestSize = 0;
      for (const entry of pool) {
        if (entry.size > bestSize) {
          bestAddress = entry.address;
          bestSize = entry.size;
        }
      }
    }
    if (!bestAddress) return null;
    if (isInlineImageAddress(bestAddress)) return bestAddress;
    const resolved = parseURL(bestAddress, document.baseURI)?.href ?? null;
    return isSavableImageAddress(resolved) ? resolved : null;
  }

  /**
   * Reuse visited prefixes and selector results across detectors, retaining each
   * search's traversal and match limits.
   */
  function createElementMatcher() {
    const traversals = new WeakMap();
    const selectors = new Map();

    function nextElement(traversal) {
      const { walker, reuse } = traversal;
      if (reuse) {
        const element = reuse.elements[reuse.index++];
        if (reuse.index === reuse.end) {
          walker.currentNode = element;
          traversal.reuse = null;
        }
        return element;
      }
      const element = walker.nextNode();
      const nested = element && traversals.get(element);
      // A broader scope meets the same preorder prefix already walked for a narrower scope.
      if (nested?.elements.length) {
        traversal.reuse = { elements: nested.elements, index: 0, end: nested.elements.length };
      }
      return element;
    }

    function matchingElements(root, selector, maximumVisited = 8192, maximumMatches = 1024) {
      if (!root) return [];
      let traversal = traversals.get(root);
      if (!traversal) {
        traversal = { walker: document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT), elements: [], done: false };
        traversals.set(root, traversal);
      }
      const isSelector = typeof selector === "string";
      let checked;
      if (isSelector) {
        checked = selectors.get(selector);
        if (!checked) {
          checked = new WeakMap();
          selectors.set(selector, checked);
        }
      }
      const matches = [];
      for (let index = 0; index < maximumVisited && matches.length < maximumMatches; index++) {
        if (index === traversal.elements.length) {
          if (traversal.done) break;
          const element = nextElement(traversal);
          if (!element) {
            traversal.done = true;
            break;
          }
          traversal.elements.push(element);
        }
        const element = traversal.elements[index];
        if (!isSelector) {
          if (selector(element)) matches.push(element);
        } else {
          if (!checked.has(element)) checked.set(element, element.matches(selector));
          if (checked.get(element)) matches.push(element);
        }
      }
      return matches;
    }
    return matchingElements;
  }

  globalThis.universalLikeButtonCaptureDOM = {
    bestImageAddress,
    createElementMatcher,
    decodedFileName,
    dimensionsDetail,
    hostDetail,
    isSavableImageAddress,
    isVisibleElement,
    wordCountDetail,
  };
})();
