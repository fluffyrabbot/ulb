// SPDX-License-Identifier: MIT
// Pure candidate-detection pipeline for the pointer capture bar.
// Combines Tier 1 site adapters (`globalThis.universalLikeButtonSiteExtractors`) with
// Tier 2 generic web detectors (selection, media/canvas/CSS background, links/documents,
// semantic blocks, and bare page), then filters, deduplicates, and ranks up to 4 candidates.
//
// Runs as a classic content script before `captureBar.js` and exposes
// `globalThis.universalLikeButtonCaptureDetectors` for direct Playwright testing.

(() => {
  const {
    CAPTURE_BAR_MAXIMUM_CANDIDATES,
    MAXIMUM_COPY_COUNT,
    CAPTURE_BAR_DEFAULTS,
    collapsed,
    isCheckoutOrPaymentURL,
    isHostAllowedByCaptureBar,
    isInlineImageAddress,
    isModifierSatisfied,
    isWebAddress,
    normalizeCaptureBarConfiguration,
    matchingElements,
    normalizeHost,
    parseURL,
    shortened,
    withoutQuery,
  } = globalThis.universalLikeButtonCommon;

  const MINIMUM_BACKGROUND_SIDE = 32;
  const MINIMUM_GRAPHIC_SIDE = 48;
  const MAXIMUM_CANVAS_DATA_LENGTH = 4 * 1024 * 1024;

  const FAMILY_PRIORITY = {
    selection: 0,
    media: 1,
    "posts-and-cards": 2,
    links: 3,
    blocks: 4,
    page: 5,
  };

  const DOCUMENT_EXTENSIONS = new Set([
    "pdf", "epub", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv", "zip", "tar", "gz",
    "mp3", "m4a", "wav", "flac", "ogg", "aac", "opus",
  ]);

  const AUDIO_EXTENSIONS = new Set(["mp3", "m4a", "wav", "flac", "ogg", "aac", "opus"]);

  const STACK_EXCHANGE_HOSTS = new Set([
    "stackoverflow.com", "superuser.com", "serverfault.com", "askubuntu.com", "stackapps.com", "mathoverflow.net",
  ]);

  const UNIVERSAL_TRACKING_PARAMS = new Set([
    "fbclid", "gclid", "dclid", "msclkid", "mc_cid", "mc_eid", "srsltid",
  ]);
  const RETAIL_TRACKING_PARAMS = new Set([
    "ref", "ref_", "ref_src", "ref_url", "referrer",
    "_pos", "_sid", "_ss", "tag", "linkcode", "camp", "creative", "creativeasin",
    "psc", "qid", "sr", "sprefix", "crid", "dib", "dib_tag",
    "mkcid", "mkrid", "campid", "toolid", "customid", "click_key", "click_sum", "content-id",
  ]);
  const LEADING_CURRENCY_SYMBOL_PATTERN = /^(?:(?:CA|US|NZ|HK|NT|A|S)\$|CHF(?:\s|\d)|[$€£¥₩₹])/i;
  const STRIP_CURRENCY_PREFIX_PATTERN = /^(?:(?:CA|US|NZ|HK|NT|A|S)\$|CHF(?=\s|\d)|[$€£¥₩₹])\s*/i;

  const PRODUCT_CURRENCY_SYMBOLS = {
    USD: "$",
    EUR: "€",
    GBP: "£",
    JPY: "¥",
    CAD: "CA$",
    AUD: "A$",
    CHF: "CHF ",
    KRW: "₩",
    INR: "₹",
  };

  /** Canonicalizes Amazon, Etsy, eBay, Shopify, and tracking-laden store product URLs while keeping variant parameters. */
  function canonicalizeProductURL(rawURL, stripFragment = false) {
    const url = parseURL(rawURL, document.baseURI);
    if (!url) return null;
    const host = normalizeHost(url.hostname) ?? "";

    const amazonMatch = /^(?:www\.|m\.|smile\.)?amazon\.([a-z]{2,3}(?:\.[a-z]{2})?)$/.exec(host);
    if (amazonMatch) {
      const asinMatch = /(?:\/dp\/|\/gp\/product\/|\/gp\/aw\/d\/|\/d\/[^/]+\/)([A-Z0-9]{10})(?:\/|$)/i.exec(url.pathname);
      if (asinMatch) {
        return `https://www.amazon.${amazonMatch[1]}/dp/${asinMatch[1].toUpperCase()}`;
      }
    }

    if (/^(?:www\.|m\.)?etsy\.com$/.test(host)) {
      const etsyMatch = /^\/(?:[a-z]{2}(?:-[a-z]{2})?\/)?listing\/(\d+)(?:\/|$)/i.exec(url.pathname);
      if (etsyMatch) {
        return `https://www.etsy.com/listing/${etsyMatch[1]}`;
      }
    }

    const ebayMatch = /^(?:www\.|m\.)?ebay\.([a-z]{2,3}(?:\.[a-z]{2})?)$/.exec(host);
    if (ebayMatch) {
      const ebayItem = /^\/itm\/(?:[^/]+\/)?(\d+)(?:\/|$)/i.exec(url.pathname);
      if (ebayItem) {
        const canonical = new URL(`https://www.ebay.${ebayMatch[1]}/itm/${ebayItem[1]}`);
        for (const [key, rawVar] of url.searchParams.entries()) {
          if (key.toLowerCase() !== "var") continue;
          const trimmed = rawVar.trim();
          if (/^[A-Za-z0-9_-]{1,32}$/.test(trimmed)) {
            canonical.searchParams.append("var", trimmed);
          }
        }
        return canonical.href;
      }
    }

    const shopifyPattern = /^(\/(?:[a-z]{2}(?:-[a-z]{2})?\/)?)collections\/[^/]+\/(products\/[^/]+)\/?$/i;
    const isShopifyCollectionProduct = shopifyPattern.test(url.pathname);
    const isProductPath = isShopifyCollectionProduct
      || /^\/(?:[a-z]{2}(?:-[a-z]{2})?\/)?products\/[^/]+\/?$/i.test(url.pathname);
    if (isShopifyCollectionProduct) {
      url.pathname = url.pathname.replace(shopifyPattern, "$1$2");
    }
    for (const key of [...url.searchParams.keys()]) {
      const lower = key.toLowerCase();
      const isUniversal = UNIVERSAL_TRACKING_PARAMS.has(lower) || /^(?:utm_|ga_)/.test(lower);
      const isRetail = isProductPath && (RETAIL_TRACKING_PARAMS.has(lower) || /^(?:pd_rd_|pf_rd_|pr_)/.test(lower));
      if (isUniversal || isRetail) {
        url.searchParams.delete(key);
      }
    }
    const isHashRoute = url.hash.startsWith("#/") || url.hash.startsWith("#!/");
    if (!isHashRoute && (isShopifyCollectionProduct || stripFragment)) {
      url.hash = "";
    }
    return isWebAddress(url.href) ? url.href : null;
  }

  /** Formats a product price or price range with ISO 4217 symbol normalization. */
  function formatProductPrice(rawPrice, rawCurrency, rawHighPrice) {
    const code = typeof rawCurrency === "string" ? collapsed(rawCurrency).toUpperCase() : "";
    const formatOne = (value) => {
      if (value === null || value === undefined) return "";
      const raw = typeof value === "number"
        ? (Number.isFinite(value) ? String(value) : "")
        : (typeof value === "string" ? collapsed(value) : "");
      if (!raw) return "";
      const hasLeadingSymbol = LEADING_CURRENCY_SYMBOL_PATTERN.test(raw);
      if (hasLeadingSymbol) {
        if (!code) return raw;
        const expected = PRODUCT_CURRENCY_SYMBOLS[code];
        if (expected && raw.toUpperCase().startsWith(expected.trim().toUpperCase())) return raw;
      }
      const stripped = raw.replace(STRIP_CURRENCY_PREFIX_PATTERN, "").replace(/\s+/g, "");
      const amountMatch = /^(\d[\d,]*(?:\.\d+)?)$/.exec(stripped);
      if (!amountMatch) return raw;
      const amount = amountMatch[1];
      if (!code) return hasLeadingSymbol ? raw : amount;
      const symbol = PRODUCT_CURRENCY_SYMBOLS[code];
      if (symbol) return `${symbol}${amount}`;
      return /^[A-Z]{3}$/.test(code) ? `${amount} ${code}` : amount;
    };

    const low = formatOne(rawPrice);
    if (!low) return "";
    if (hasUsablePriceValue(rawHighPrice)) {
      const high = formatOne(rawHighPrice);
      if (high && high !== low) return `${low}–${high}`;
    }
    return low;
  }

  const EDITABLE_CONTAINER_SELECTOR = "[role='textbox'], [role='combobox'], .monaco-editor, .CodeMirror, .cm-editor, .ProseMirror";

  function area(box) {
    return box.width * box.height;
  }

  function contains(box, x, y) {
    return area(box) > 0 && x >= box.left && x <= box.right && y >= box.top && y <= box.bottom;
  }

  function smallestAt(elements, x, y) {
    let best = null;
    let bestArea = Infinity;
    for (const element of Array.prototype.slice.call(elements, 0, 1024)) {
      const box = element.getBoundingClientRect();
      if (contains(box, x, y) && area(box) < bestArea) {
        best = element;
        bestArea = area(box);
      }
    }
    return best;
  }

  function isVisibleElement(element) {
    if (typeof element.checkVisibility === "function") {
      return element.checkVisibility({ opacityProperty: true, visibilityProperty: true });
    }
    const style = getComputedStyle(element);
    if (style.display === "none" || style.visibility === "hidden" || parseFloat(style.opacity) === 0) return false;
    const box = element.getBoundingClientRect();
    return box.width > 0 && box.height > 0;
  }

  function isEditablePath(path) {
    return path.some((element) => {
      if (!(element instanceof Element)) return false;
      if (element instanceof HTMLInputElement || element instanceof HTMLTextAreaElement) return true;
      if (element instanceof HTMLElement && element.isContentEditable) return true;
      return element.matches(EDITABLE_CONTAINER_SELECTOR);
    });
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

  function dimensionsDetail(element) {
    if (element instanceof HTMLImageElement && element.naturalWidth > 0 && element.naturalHeight > 0) {
      return `${element.naturalWidth}×${element.naturalHeight}`;
    }
    if (element instanceof HTMLVideoElement && element.videoWidth > 0 && element.videoHeight > 0) {
      return `${element.videoWidth}×${element.videoHeight}`;
    }
    const box = element.getBoundingClientRect?.();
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

  function describedMediaElement(element, source = "generic") {
    if (element instanceof HTMLVideoElement) {
      const address = element.currentSrc || element.src || element.querySelector("source")?.src || "";
      if (!isWebAddress(address)) return null;
      return {
        family: "media",
        kind: "video",
        source,
        label: "Video",
        detail: dimensionsDetail(element),
        address,
      };
    }
    if (element instanceof HTMLImageElement) {
      const address = bestImageAddress(element);
      if (!address) return null;
      return {
        family: "media",
        kind: "image",
        source,
        label: "Image",
        detail: dimensionsDetail(element),
        address,
        title: collapsed(element.alt) || undefined,
      };
    }
    if (element instanceof HTMLAudioElement) {
      const address = element.currentSrc || element.src || element.querySelector("source")?.src || "";
      if (!isWebAddress(address)) return null;
      const fileName = decodedFileName(parseURL(address)?.pathname.split("/").pop() ?? "");
      return {
        family: "media",
        kind: "link",
        source,
        label: "Audio",
        detail: fileName || hostDetail(address),
        address,
        title: collapsed(element.getAttribute("title")) || fileName || document.title || undefined,
      };
    }
    return null;
  }

  function backgroundImageCandidate(elements) {
    for (const element of Array.prototype.slice.call(elements, 0, 1024)) {
      if (!(element instanceof Element)) continue;
      if (element === document.documentElement || element === document.body) continue;
      const box = element.getBoundingClientRect();
      if (box.width < MINIMUM_BACKGROUND_SIDE || box.height < MINIMUM_BACKGROUND_SIDE) continue;
      const backgroundImage = getComputedStyle(element).backgroundImage;
      if (!backgroundImage || backgroundImage === "none") continue;
      const match = /url\((["']?)(.*?)\1\)/.exec(backgroundImage);
      if (!match?.[2]) continue;
      const raw = match[2];
      const address = isInlineImageAddress(raw) ? raw : (parseURL(raw, document.baseURI)?.href ?? null);
      if (!isSavableImageAddress(address)) continue;
      return {
        family: "media",
        kind: "image",
        source: "generic",
        label: "Image",
        detail: `${Math.round(box.width)}×${Math.round(box.height)}`,
        address,
      };
    }
    return null;
  }

  function canvasCandidate(path) {
    const canvas = path.find((node) => node instanceof HTMLCanvasElement);
    if (canvas) {
      const box = canvas.getBoundingClientRect();
      if (box.width >= MINIMUM_GRAPHIC_SIDE && box.height >= MINIMUM_GRAPHIC_SIDE) {
        try {
          const dataURL = canvas.width * canvas.height <= 4_000_000 ? canvas.toDataURL("image/png") : "";
          if (dataURL.length <= MAXIMUM_CANVAS_DATA_LENGTH && isInlineImageAddress(dataURL)) {
            return {
              family: "media",
              kind: "image",
              source: "generic",
              label: "Canvas",
              detail: `${Math.round(box.width)}×${Math.round(box.height)}`,
              address: dataURL,
              title: collapsed(canvas.getAttribute("aria-label")) || undefined,
            };
          }
        } catch {
          // Cross-origin tainted canvases cannot be exported.
        }
      }
    }
    return null;
  }

  /** Generic media detection: direct/covered/passed img/video/audio, CSS background, canvas. */
  function mediaCandidateAt(x, y, path) {
    const isMedia = (element) =>
      element instanceof HTMLImageElement || element instanceof HTMLVideoElement || element instanceof HTMLAudioElement;
    const direct = path.find(isMedia);
    if (direct) {
      const candidate = describedMediaElement(direct);
      if (candidate) return candidate;
      if (direct instanceof HTMLVideoElement) return null;
    }
    const atPoint = document.elementsFromPoint(x, y);
    const topmost = atPoint.find(isMedia);
    if (topmost) {
      const candidate = describedMediaElement(topmost);
      if (candidate) return candidate;
      if (topmost instanceof HTMLVideoElement) return null;
    }
    for (const node of path) {
      if (!(node instanceof Element) || node === document.body || node === document.documentElement) continue;
      const scoped = matchingElements(node, "img, video, audio");
      if (scoped.length > 0) {
        const hit = smallestAt(scoped.filter(isVisibleElement), x, y);
        if (hit) {
          const candidate = describedMediaElement(hit);
          if (candidate) return candidate;
        }
      }
    }
    const visible = matchingElements(document, "img, video, audio").filter(isVisibleElement);
    const hit = smallestAt(visible, x, y);
    if (hit) {
      const candidate = describedMediaElement(hit);
      if (candidate) return candidate;
    }
    return backgroundImageCandidate([...path, ...atPoint]) ?? canvasCandidate(path);
  }

  /** Selected text under the pointer, or null. */
  function selectionCandidateAt(x, y) {
    const selection = document.getSelection();
    if (!selection || selection.isCollapsed || selection.rangeCount === 0) return null;
    const text = selection.toString().trim();
    if (!text) return null;
    for (let index = 0; index < selection.rangeCount; index += 1) {
      for (const box of selection.getRangeAt(index).getClientRects()) {
        if (contains(box, x, y)) {
          return {
            family: "selection",
            kind: "text",
            source: "generic",
            label: "Selection",
            detail: wordCountDetail(text),
            text,
          };
        }
      }
    }
    return null;
  }

  /** Enclosing link or downloadable document link, or null. */
  function linkCandidateAt(path) {
    const anchor = path.find((element) => element instanceof HTMLAnchorElement || element instanceof SVGAElement);
    if (!anchor) return null;
    const written = typeof anchor.href === "string" ? anchor.href : anchor.getAttribute("href");
    const parsed = parseURL(written, document.baseURI);
    if (!parsed || !isWebAddress(parsed.href)) return null;
    const fileName = decodedFileName(parsed.pathname.split("/").pop() ?? "");
    const extension = /\.([a-z0-9]{1,8})$/i.exec(fileName)?.[1]?.toLowerCase() ?? "";
    const isDocument = anchor.hasAttribute?.("download") || DOCUMENT_EXTENSIONS.has(extension);
    const isAudio = AUDIO_EXTENSIONS.has(extension);
    const rawTitle =
      collapsed(anchor.textContent) ||
      collapsed(anchor.getAttribute?.("aria-label")) ||
      collapsed(anchor.getAttribute?.("title"));
    return {
      family: "links",
      kind: "link",
      source: "generic",
      label: isAudio ? "Audio" : isDocument ? "Document" : "Link",
      detail: isDocument && fileName ? shortened(fileName, 24) : hostDetail(parsed.href),
      address: parsed.href,
      title: rawTitle ? shortened(rawTitle, 200) : undefined,
    };
  }

  function codeLanguageOf(pre) {
    const target = pre.querySelector("code") ?? pre;
    const classNames = `${target.getAttribute("class") ?? ""} ${pre.getAttribute("class") ?? ""}`;
    const match = /\b(?:language|lang)-([a-z0-9_+#-]+)\b/i.exec(classNames);
    if (match?.[1]) return match[1];
    const dataLang = pre.getAttribute("data-language") || target.getAttribute("data-language");
    return dataLang ? collapsed(dataLang) : "";
  }

  /** Wraps code in a Markdown fence longer than any backtick run inside `code`. */
  function formatFencedCode(code, language = "") {
    let longestRun = 0;
    for (const match of code.matchAll(/`+/g)) {
      if (match[0].length > longestRun) longestRun = match[0].length;
    }
    const fence = "`".repeat(Math.max(3, longestRun + 1));
    const info = collapsed(language);
    return `${fence}${info}\n${code}\n${fence}`;
  }

  /** Extracts quote text and optional citation from a `<blockquote>` and enclosing `<figure>`. */
  function extractBlockquote(blockquote) {
    const raw = (blockquote.innerText ?? blockquote.textContent ?? "").trim();
    if (!raw) return null;

    const citeAttr = blockquote.getAttribute("cite");
    const parsedCite = citeAttr ? parseURL(citeAttr, document.baseURI) : null;
    let citeURL = parsedCite && isWebAddress(parsedCite.href) ? parsedCite.href : null;

    const innerCite = blockquote.querySelector("footer, cite");
    const figureCite = !innerCite ? blockquote.closest("figure")?.querySelector("figcaption") : null;
    const citationElement = innerCite ?? figureCite ?? null;

    let body = raw;
    let citationLabel = "";
    if (citationElement) {
      const citationRaw = (citationElement.innerText ?? citationElement.textContent ?? "").trim();
      citationLabel = collapsed(citationRaw).replace(/^[\u2014\u2013-]+\s*/, "");
      if (innerCite && citationRaw && body.endsWith(citationRaw)) {
        const stripped = body.slice(0, body.length - citationRaw.length).trim();
        if (stripped) body = stripped;
      }
      if (!citeURL) {
        const link = citationElement.querySelector("a[href]");
        const linkURL = link ? parseURL(link.getAttribute("href"), document.baseURI) : null;
        if (linkURL && isWebAddress(linkURL.href)) citeURL = linkURL.href;
      }
    }

    let formatted = body;
    if (citationLabel && citeURL) formatted = `${body}\n— ${citationLabel} (${citeURL})`;
    else if (citationLabel) formatted = `${body}\n— ${citationLabel}`;
    else if (citeURL) formatted = `${body}\n— ${citeURL}`;

    return {
      text: formatted,
      detail: citationLabel ? shortened(citationLabel, 24) : wordCountDetail(body),
      title: citationLabel
        ? `Quote by ${shortened(citationLabel, 120)}`
        : (document.title ? `Quote — ${collapsed(document.title)}` : "Quote"),
    };
  }

  const ARTICLE_CARD_SELECTOR = "article, [itemscope][itemtype*='Article'], [itemscope][itemtype*='BlogPosting'], [itemscope][itemtype*='NewsArticle']";
  const LIVE_ARTICLE_IGNORED_SELECTOR =
    "nav, aside, footer, form, button, script, style, noscript, svg, template, [contenteditable]:not([contenteditable='false']), textarea, input, select, [role='navigation'], [role='complementary'], [aria-hidden='true'], .subscription-widget, .subscription-widget-wrap, .paywall, .comments-section, .post-ufi";
  const LIVE_ARTICLE_BLOCK_SELECTOR = "h1, h2, h3, h4, p, li, blockquote, pre";
  const MAXIMUM_LIVE_ARTICLE_LENGTH = 100_000;
  const MW_IGNORED = ".mw-editsection, .navbox, .vertical-navbox, .infobox, .sidebar, .toc, #toc, .hatnote, .mw-references-wrap, .reflist, .noprint, .mw-jump-link, .catlinks, table.ambox, table.mbox-small, .metadata";
  const MW_STRIP_INLINE = ".mw-editsection, sup.reference, .noprint";
  const TVT_IGNORED = ".folderlabel, .ad-unit, .proper-ad-unit, .article-buttons, .section-links, .sidebar, .watch-list, .acaptionright";
  const SE_IGNORED = ".js-voting-container, .votecell, .post-menu, .js-post-menu, .comments, .js-comments-container, .post-signature, .user-info, .js-add-link";
  const DISCOURSE_IGNORED = ".post-menu-area, .post-controls, .topic-map, .post-infos, .topic-meta-data, .lightbox-wrapper .meta, .cooked-selection-barrier";

  const NON_TEXT_TAGS = new Set(["script", "style", "noscript", "template", "svg"]);
  const BLOCK_BREAK_TAGS = new Set([
    "br",
    "div",
    "p",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "li",
    "blockquote",
    "pre",
    "tr",
    "dt",
    "dd",
    "figcaption",
  ]);
  const LEAF_ARTICLE_BLOCK_TAGS = new Set(["h1", "h2", "h3", "h4", "p", "pre"]);

  function isSubtreeHiddenElement(element) {
    if (element.hidden || element.getAttribute("aria-hidden") === "true") return true;
    const style = getComputedStyle(element);
    return style.display === "none" || parseFloat(style.opacity) === 0;
  }

  function isHiddenInlineElement(element) {
    if (isSubtreeHiddenElement(element)) return true;
    const style = getComputedStyle(element);
    return style.visibility === "hidden" || style.visibility === "collapse";
  }

  function isSubtreeExcludedOrHidden(element, excludeSelector) {
    if (!(element instanceof Element)) return true;
    return Boolean((excludeSelector && element.matches(excludeSelector)) || isSubtreeHiddenElement(element));
  }

  function isSlottedIntoExcludedOrHidden(node, excludeSelector) {
    if (node.assignedSlot instanceof Element) {
      return hasExcludedOrHiddenAncestor(node.assignedSlot, excludeSelector);
    }
    if (node.parentElement?.shadowRoot) {
      return true;
    }
    return false;
  }

  function isSlotElement(node) {
    return node instanceof Element && node.localName === "slot" && typeof node.assignedNodes === "function";
  }

  function escapeAttributeValue(value) {
    if (typeof CSS !== "undefined" && typeof CSS.escape === "function") {
      return CSS.escape(String(value));
    }
    return String(value).replace(/["\\]/g, "\\$&");
  }

  function makeFlatChildFrame({
    list = null,
    index = 0,
    cursor = null,
    tailCursor = null,
    probes = null,
    visualParent = null,
    isSlottedProjection = false,
    slotTarget = null,
    isManualSlot = false,
    matchedAssigned = false,
  }) {
    return {
      list,
      index,
      cursor,
      tailCursor,
      probes,
      probeIndex: 0,
      probedNodes: null,
      pickTail: false,
      visualParent,
      isSlottedProjection,
      slotTarget,
      isManualSlot,
      matchedAssigned,
      matchedNodes: null,
      matchedCount: 0,
      lastMatchedNode: null,
      skippedUnrelated: 0,
      totalSkippedUnrelated: 0,
    };
  }

  function buildMiddleSlotProbes(host) {
    const childNodes = host.childNodes;
    const childCount = childNodes && typeof childNodes.length === "number" ? childNodes.length : 0;
    if (childCount < 8) return null;
    const seenIndices = new Set([0, childCount - 1]);
    const probes = [];
    for (const idx of [
      childCount >> 1,
      childCount >> 2,
      (3 * childCount) >> 2,
      childCount >> 3,
      (3 * childCount) >> 3,
      (5 * childCount) >> 3,
      (7 * childCount) >> 3,
    ]) {
      if (!seenIndices.has(idx)) {
        seenIndices.add(idx);
        const candidateNode = childNodes[idx];
        if (candidateNode) probes.push(candidateNode);
      }
    }
    return probes.length > 0 ? probes : null;
  }

  function firstFlatChildFrame(element, { preserveOrder = true } = {}) {
    if (isSlotElement(element)) {
      const root = element.getRootNode?.();
      const host = root && root.host instanceof Element ? root.host : null;
      if (host) {
        const isManualSlot = root.slotAssignment === "manual";
        // Manual slot order (slot.assign(B, A)) is defined outside light-DOM sibling order, so
        // ordered text extraction must read assignedNodes() directly when the host has children.
        if (isManualSlot && preserveOrder) {
          if (host.firstChild) {
            const assigned = element.assignedNodes();
            if (assigned.length > 0) {
              return makeFlatChildFrame({
                list: assigned,
                visualParent: element,
                isSlottedProjection: true,
                isManualSlot: true,
                matchedAssigned: true,
              });
            }
          }
          return element.firstChild
            ? makeFlatChildFrame({ cursor: element.firstChild, visualParent: element, isManualSlot: true })
            : null;
        }
        if (isManualSlot) {
          if (host.firstChild) {
            return makeFlatChildFrame({
              cursor: host.firstChild,
              tailCursor: host.lastChild,
              probes: buildMiddleSlotProbes(host),
              visualParent: element,
              isSlottedProjection: true,
              slotTarget: element,
              isManualSlot: true,
            });
          }
          return element.firstChild
            ? makeFlatChildFrame({ cursor: element.firstChild, visualParent: element, isManualSlot: true })
            : null;
        }
        if (element.name && typeof host.querySelector === "function") {
          let namedFirst;
          try {
            namedFirst = host.querySelector(`:scope > [slot="${escapeAttributeValue(element.name)}"]`);
          } catch {
            namedFirst = undefined;
          }
          if (namedFirst === null) {
            return element.firstChild
              ? makeFlatChildFrame({ cursor: element.firstChild, visualParent: element })
              : null;
          }
          if (namedFirst instanceof Element) {
            return makeFlatChildFrame({
              cursor: namedFirst,
              visualParent: element,
              isSlottedProjection: true,
              slotTarget: element,
            });
          }
        }
        if (host.firstChild) {
          return makeFlatChildFrame({
            cursor: host.firstChild,
            visualParent: element,
            isSlottedProjection: true,
            slotTarget: element,
          });
        }
        return element.firstChild
          ? makeFlatChildFrame({ cursor: element.firstChild, visualParent: element })
          : null;
      }
      if (root !== document) {
        const assigned = element.assignedNodes();
        if (assigned.length > 0) {
          return makeFlatChildFrame({
            list: assigned,
            visualParent: element,
            isSlottedProjection: true,
            matchedAssigned: true,
          });
        }
      }
      return element.firstChild
        ? makeFlatChildFrame({ cursor: element.firstChild, visualParent: element })
        : null;
    }
    const first = element.shadowRoot ? element.shadowRoot.firstChild : element.firstChild;
    return first
      ? makeFlatChildFrame({ cursor: first, visualParent: element })
      : null;
  }

  function stepFrame(frame) {
    if (frame.list) {
      return frame.index < frame.list.length ? { node: frame.list[frame.index++], skipped: false } : null;
    }
    let current;
    let alreadySampled = false;
    if (frame.isManualSlot && frame.tailCursor !== null) {
      if (
        frame.probes &&
        frame.probeIndex < frame.probes.length &&
        frame.totalSkippedUnrelated + frame.matchedCount >= 2
      ) {
        current = frame.probes[frame.probeIndex++];
        if (!frame.probedNodes) frame.probedNodes = new Set();
        frame.probedNodes.add(current);
      } else {
        if (!frame.cursor) {
          current = null;
        } else if (frame.cursor === frame.tailCursor) {
          current = frame.cursor;
          frame.cursor = null;
          frame.tailCursor = null;
        } else if (!frame.pickTail) {
          current = frame.cursor;
          frame.cursor = frame.cursor.nextSibling;
          frame.pickTail = true;
          if (!frame.cursor) frame.tailCursor = null;
        } else {
          current = frame.tailCursor;
          frame.tailCursor = frame.tailCursor.previousSibling;
          frame.pickTail = false;
          if (!frame.tailCursor) frame.cursor = null;
        }
        if (current && frame.probedNodes?.has(current)) {
          alreadySampled = true;
        }
      }
    } else {
      current = frame.cursor;
      if (current) frame.cursor = current.nextSibling;
    }
    if (alreadySampled) {
      return { node: null, skipped: true };
    }
    if (!current) {
      if (frame.slotTarget && !frame.matchedAssigned && frame.slotTarget.firstChild) {
        const fallback = frame.slotTarget.firstChild;
        frame.cursor = fallback.nextSibling;
        frame.tailCursor = null;
        frame.slotTarget = null;
        frame.isSlottedProjection = false;
        return { node: fallback, skipped: false };
      }
      return null;
    }
    if (frame.slotTarget) {
      if (current.assignedSlot !== frame.slotTarget) {
        frame.skippedUnrelated += 1;
        frame.totalSkippedUnrelated += 1;
        const skipLimit = frame.isManualSlot ? 2048 : 256;
        if (
          frame.skippedUnrelated >= skipLimit ||
          (!frame.isManualSlot && frame.totalSkippedUnrelated >= 256 && frame.totalSkippedUnrelated >= frame.matchedCount * 2)
        ) {
          const assigned = frame.slotTarget.assignedNodes();
          if (assigned.length === 0) {
            if (!frame.matchedAssigned && frame.slotTarget.firstChild) {
              const fallback = frame.slotTarget.firstChild;
              frame.slotTarget = null;
              frame.isSlottedProjection = false;
              frame.cursor = fallback.nextSibling;
              frame.tailCursor = null;
              return { node: fallback, skipped: false };
            }
            frame.slotTarget = null;
            frame.cursor = null;
            frame.tailCursor = null;
            return null;
          }
          if (frame.isManualSlot) {
            const remaining = frame.matchedNodes ? assigned.filter((node) => !frame.matchedNodes.has(node)) : assigned;
            frame.slotTarget = null;
            frame.cursor = null;
            frame.tailCursor = null;
            if (remaining.length === 0) return null;
            frame.list = remaining;
            frame.index = 1;
            frame.matchedAssigned = true;
            return { node: remaining[0], skipped: false };
          }
          const lastIndex = frame.lastMatchedNode ? assigned.indexOf(frame.lastMatchedNode) : -1;
          if (frame.lastMatchedNode && lastIndex < 0) {
            frame.slotTarget = null;
            frame.cursor = null;
            return null;
          }
          const resumeIndex = lastIndex + 1;
          frame.slotTarget = null;
          frame.cursor = null;
          if (resumeIndex >= assigned.length) return null;
          frame.list = assigned;
          frame.index = resumeIndex + 1;
          frame.matchedAssigned = true;
          return { node: assigned[resumeIndex], skipped: false };
        }
        return { node: null, skipped: true };
      }
      frame.matchedAssigned = true;
      frame.matchedCount += 1;
      frame.skippedUnrelated = 0;
      frame.lastMatchedNode = current;
      if (frame.isManualSlot) {
        if (!frame.matchedNodes) frame.matchedNodes = new Set();
        frame.matchedNodes.add(current);
      }
    }
    return { node: current, skipped: false };
  }

  function visibleTextExcluding(element, stripInlineSelector, maximumLength = MAXIMUM_LIVE_ARTICLE_LENGTH) {
    const budget = Math.max(0, Math.min(maximumLength, MAXIMUM_LIVE_ARTICLE_LENGTH));
    if (budget === 0 || !(element instanceof Element)) return "";
    const parts = [];
    let inspected = 0;
    let skippedSteps = 0;
    let totalLength = 0;
    let endsWithNewline = false;
    let pendingBlockBreak = false;
    const rootFrame = firstFlatChildFrame(element, { preserveOrder: true });
    const frames = rootFrame ? [rootFrame] : [];

    while (frames.length > 0 && inspected < 4096 && skippedSteps < 8192) {
      const frame = frames[frames.length - 1];
      const step = stepFrame(frame);
      if (!step) {
        const popped = frames.pop();
        if (popped?.breaksOnExit && totalLength > 0 && !endsWithNewline) {
          pendingBlockBreak = true;
        }
        continue;
      }
      if (step.skipped) {
        skippedSteps += 1;
        continue;
      }
      inspected += 1;
      const node = step.node;
      let remainingLength = budget - totalLength;
      if (remainingLength <= 0) break;

      if (node.nodeType === Node.TEXT_NODE) {
        if (frame.visualParent instanceof Element && isHiddenInlineElement(frame.visualParent)) continue;
        if (!frame.isSlottedProjection && isSlottedIntoExcludedOrHidden(node, stripInlineSelector)) continue;
        const rawChunk = node.nodeValue ?? "";
        if (!rawChunk) continue;
        if (pendingBlockBreak && totalLength > 0 && !endsWithNewline) {
          parts.push("\n");
          totalLength += 1;
          endsWithNewline = true;
          pendingBlockBreak = false;
          remainingLength = budget - totalLength;
          if (remainingLength <= 0) break;
        } else {
          pendingBlockBreak = false;
        }
        const chunk = rawChunk.length > remainingLength ? rawChunk.slice(0, remainingLength) : rawChunk;
        parts.push(chunk);
        totalLength += chunk.length;
        endsWithNewline = chunk.endsWith("\n");
        if (totalLength >= budget) break;
        continue;
      }

      if (node.nodeType !== Node.ELEMENT_NODE) continue;
      if (
        NON_TEXT_TAGS.has(node.localName) ||
        isSubtreeExcludedOrHidden(node, stripInlineSelector) ||
        (!frame.isSlottedProjection && isSlottedIntoExcludedOrHidden(node, stripInlineSelector))
      ) {
        continue;
      }

      let breaksOnExit = false;
      if (node.localName === "br") {
        if (!isHiddenInlineElement(node)) {
          parts.push("\n");
          totalLength += 1;
          endsWithNewline = true;
          pendingBlockBreak = false;
          if (totalLength >= budget) break;
        }
      } else if (BLOCK_BREAK_TAGS.has(node.localName) && !isHiddenInlineElement(node)) {
        if (totalLength > 0 && !endsWithNewline) {
          pendingBlockBreak = true;
        }
        breaksOnExit = true;
      }

      const childFrame = firstFlatChildFrame(node, { preserveOrder: true });
      if (childFrame) {
        if (breaksOnExit) childFrame.breaksOnExit = true;
        frames.push(childFrame);
      }
    }
    return parts.join("");
  }

  function blockText(element, stripInlineSelector, maximumLength = MAXIMUM_LIVE_ARTICLE_LENGTH) {
    return visibleTextExcluding(element, stripInlineSelector, maximumLength);
  }

  function* liveArticleBlocks(roots, ignoredSelector, metrics = null) {
    const budget = { remainingVisited: 8192, remainingSkipped: 8192 };
    let remainingMatches = 1024;
    let rootCount = 0;
    const markBlockVisible = (entry) => {
      entry.visible = true;
      let parent = entry.parentEntry;
      while (parent && !(parent.hasNestedBlock && parent.visible)) {
        if (metrics) metrics.ancestorSteps = (metrics.ancestorSteps ?? 0) + 1;
        parent.hasNestedBlock = true;
        parent.visible = true;
        parent = parent.parentEntry;
      }
    };
    for (const root of roots) {
      if (rootCount++ >= 1024 || budget.remainingVisited <= 0 || budget.remainingSkipped <= 0 || remainingMatches <= 0) break;
      if (!(root instanceof Element) || hasExcludedOrHiddenAncestor(root, ignoredSelector)) continue;
      if (root.matches(LIVE_ARTICLE_BLOCK_SELECTOR) && LEAF_ARTICLE_BLOCK_TAGS.has(root.localName)) {
        if (isVisibleLeafOrContents(root, ignoredSelector, { ancestorsVerified: true, budget })) {
          remainingMatches -= 1;
          yield root;
        }
        continue;
      }
      const matched = [];
      const blockStack = [];
      if (root.matches(LIVE_ARTICLE_BLOCK_SELECTOR)) {
        if (isVisibleElement(root)) {
          const rootEntry = { element: root, hasNestedBlock: false, visible: true, parentEntry: null, depth: 0 };
          matched.push(rootEntry);
          blockStack.push(rootEntry);
        } else {
          const style = getComputedStyle(root);
          if (style.display === "contents" || style.visibility === "hidden" || style.visibility === "collapse") {
            const rootEntry = { element: root, hasNestedBlock: false, visible: false, parentEntry: null, depth: 0 };
            matched.push(rootEntry);
            blockStack.push(rootEntry);
          }
        }
      }
      const rootFrame = firstFlatChildFrame(root, { preserveOrder: true });
      const frames = rootFrame ? [rootFrame] : [];
      while (frames.length > 0 && budget.remainingVisited > 0 && budget.remainingSkipped > 0) {
        const frame = frames[frames.length - 1];
        const step = stepFrame(frame);
        if (!step) {
          frames.pop();
          while (blockStack.length > 0 && blockStack[blockStack.length - 1].depth >= frames.length) {
            blockStack.pop();
          }
          continue;
        }
        if (step.skipped) {
          budget.remainingSkipped -= 1;
          continue;
        }
        const node = step.node;
        budget.remainingVisited -= 1;
        if (node.nodeType === Node.TEXT_NODE) {
          if (
            blockStack.length > 0 &&
            !blockStack[blockStack.length - 1].visible &&
            node.nodeValue &&
            node.nodeValue.trim() &&
            !(frame.visualParent instanceof Element && isHiddenInlineElement(frame.visualParent)) &&
            !(!frame.isSlottedProjection && isSlottedIntoExcludedOrHidden(node, ignoredSelector))
          ) {
            markBlockVisible(blockStack[blockStack.length - 1]);
          }
          continue;
        }
        if (node.nodeType !== Node.ELEMENT_NODE) continue;
        if (
          NON_TEXT_TAGS.has(node.localName) ||
          isSubtreeExcludedOrHidden(node, ignoredSelector) ||
          (!frame.isSlottedProjection && isSlottedIntoExcludedOrHidden(node, ignoredSelector))
        ) {
          continue;
        }
        if (node.matches(LIVE_ARTICLE_BLOCK_SELECTOR)) {
          const parentEntry = blockStack.length > 0 ? blockStack[blockStack.length - 1] : null;
          if (LEAF_ARTICLE_BLOCK_TAGS.has(node.localName)) {
            if (isVisibleLeafOrContents(node, ignoredSelector, { ancestorsVerified: true, budget })) {
              const entry = { element: node, hasNestedBlock: false, visible: false, parentEntry, depth: frames.length };
              markBlockVisible(entry);
              matched.push(entry);
              continue;
            }
            if (node.localName === "pre") continue;
            const style = getComputedStyle(node);
            if (style.display === "contents" || style.visibility === "hidden" || style.visibility === "collapse") {
              continue;
            }
          } else {
            if (isVisibleElement(node)) {
              const entry = { element: node, hasNestedBlock: false, visible: false, parentEntry, depth: frames.length };
              markBlockVisible(entry);
              matched.push(entry);
              const childFrame = firstFlatChildFrame(node, { preserveOrder: true });
              if (childFrame) {
                blockStack.push(entry);
                frames.push(childFrame);
              }
              continue;
            }
            const style = getComputedStyle(node);
            if (style.display === "contents" || style.visibility === "hidden" || style.visibility === "collapse") {
              const entry = { element: node, hasNestedBlock: false, visible: false, parentEntry, depth: frames.length };
              matched.push(entry);
              const childFrame = firstFlatChildFrame(node, { preserveOrder: true });
              if (childFrame) {
                blockStack.push(entry);
                frames.push(childFrame);
              }
              continue;
            }
          }
        } else if (blockStack.length > 0 && !blockStack[blockStack.length - 1].visible && isVisibleElement(node)) {
          markBlockVisible(blockStack[blockStack.length - 1]);
        }
        const childFrame = firstFlatChildFrame(node, { preserveOrder: true });
        if (childFrame) frames.push(childFrame);
      }
      for (const entry of matched) {
        if (remainingMatches <= 0) break;
        if (entry.hasNestedBlock || !entry.visible) continue;
        remainingMatches -= 1;
        yield entry.element;
      }
    }
  }

  /**
   * Extracts clean readable prose from an already-rendered article or essay DOM container
   * without mutating the page or making network requests. Strips navigation, subscribe forms,
   * and hidden chrome, returning `null` when fewer than `minimumLength` characters remain.
   */
  function extractLiveArticleText(root, options) {
    return extractLiveArticleBlocks([root], options);
  }

  function extractLiveArticleBlocks(roots, {
    minimumLength = 200,
    maximumLength = MAXIMUM_LIVE_ARTICLE_LENGTH,
    leadingTitle = "",
    extraIgnoredSelector = "",
    stripInlineSelector = "",
    formatCode = false,
    metrics = null,
  } = {}) {
    const blocks = [];
    const normalizedLeadingTitle = collapsed(leadingTitle).toLowerCase();
    const ignoredSelector = extraIgnoredSelector
      ? `${LIVE_ARTICLE_IGNORED_SELECTOR}, ${extraIgnoredSelector}`
      : LIVE_ARTICLE_IGNORED_SELECTOR;
    const textExcludeSelector = stripInlineSelector
      ? `${ignoredSelector}, ${stripInlineSelector}`
      : ignoredSelector;
    let totalLength = 0;

    for (const element of liveArticleBlocks(roots, ignoredSelector, metrics)) {
      const separatorLength = blocks.length === 0 ? 0 : 2;
      if (totalLength + separatorLength >= maximumLength) break;
      const remaining = maximumLength - totalLength - separatorLength;
      const isCode = element.localName === "pre";
      const text = blockText(element, textExcludeSelector, remaining);
      const rawText = (isCode ? text.trim() : collapsed(text)).slice(0, remaining);
      if (!rawText) continue;
      if (blocks.length === 0 && normalizedLeadingTitle && rawText.toLowerCase() === normalizedLeadingTitle) {
        continue;
      }

      let formatted = rawText;
      if (isCode && formatCode) formatted = formatFencedCode(rawText, codeLanguageOf(element));
      else if (element.localName === "blockquote") formatted = `> ${rawText}`;
      const piece = formatted.length > remaining ? formatted.slice(0, remaining) : formatted;
      blocks.push(piece);
      totalLength += separatorLength + piece.length;
      if (totalLength >= maximumLength) break;
    }

    const joined = blocks.join("\n\n").trim();
    return joined.length >= minimumLength ? joined : null;
  }

  function parentElementOrHost(element) {
    if (!(element instanceof Element)) return null;
    if (element.assignedSlot instanceof Element) return element.assignedSlot;
    if (element.parentElement) return element.parentElement;
    const root = element.getRootNode?.();
    return root && root.host instanceof Element ? root.host : null;
  }

  function hasVisibleRenderedContent(element, excludeSelector = null, budget = null) {
    if (!(element instanceof Element)) return false;
    const activeBudget = budget ?? { remainingVisited: 8192, remainingSkipped: 8192 };
    const rootFrame = firstFlatChildFrame(element, { preserveOrder: false });
    const frames = rootFrame ? [rootFrame] : [];
    while (frames.length > 0 && activeBudget.remainingVisited > 0 && activeBudget.remainingSkipped > 0) {
      const frame = frames[frames.length - 1];
      const step = stepFrame(frame);
      if (!step) {
        frames.pop();
        continue;
      }
      if (step.skipped) {
        activeBudget.remainingSkipped -= 1;
        continue;
      }
      activeBudget.remainingVisited -= 1;
      const node = step.node;
      if (node.nodeType === Node.TEXT_NODE) {
        if (!node.nodeValue || !node.nodeValue.trim()) continue;
        if (frame.visualParent instanceof Element && isHiddenInlineElement(frame.visualParent)) continue;
        if (!frame.isSlottedProjection && isSlottedIntoExcludedOrHidden(node, excludeSelector)) continue;
        return true;
      }
      if (node.nodeType !== Node.ELEMENT_NODE) continue;
      if (
        NON_TEXT_TAGS.has(node.localName) ||
        isSubtreeExcludedOrHidden(node, excludeSelector) ||
        (!frame.isSlottedProjection && isSlottedIntoExcludedOrHidden(node, excludeSelector))
      ) {
        continue;
      }
      if (isVisibleElement(node)) return true;
      const childFrame = firstFlatChildFrame(node, { preserveOrder: false });
      if (childFrame) frames.push(childFrame);
    }
    return false;
  }

  function isVisibleLeafOrContents(element, excludeSelector = null, { ancestorsVerified = false, budget = null } = {}) {
    if (!(element instanceof Element) || isSubtreeExcludedOrHidden(element, excludeSelector)) return false;
    if (!ancestorsVerified && hasExcludedOrHiddenAncestor(element, excludeSelector)) return false;
    if (isVisibleElement(element)) return true;
    const style = getComputedStyle(element);
    if (style.display === "contents" || style.visibility === "hidden" || style.visibility === "collapse") {
      return hasVisibleRenderedContent(element, excludeSelector, budget);
    }
    return false;
  }

  function hasExcludedOrHiddenAncestor(element, excludeSelector) {
    if (!(element instanceof Element)) return true;
    let current = element;
    let hops = 0;
    while (current instanceof Element && hops < 4096) {
      if (isSubtreeExcludedOrHidden(current, excludeSelector)) return true;
      if (current.parentElement?.shadowRoot && !(current.assignedSlot instanceof Element)) return true;
      current = parentElementOrHost(current);
      hops += 1;
    }
    return current instanceof Element;
  }

  function* boundedMatchingElements(root, selector, excludeSelector = null, maximumVisited = 8192) {
    const start = root === document ? (document.body ?? document.documentElement) : root;
    if (!(start instanceof Element)) return;
    if (hasExcludedOrHiddenAncestor(start, excludeSelector)) return;
    let visited = 0;
    let exhausted = false;
    const walker = document.createTreeWalker(start, NodeFilter.SHOW_ELEMENT, {
      acceptNode(node) {
        if (++visited > maximumVisited) {
          exhausted = true;
          return NodeFilter.FILTER_ACCEPT;
        }
        if (
          isSubtreeExcludedOrHidden(node, excludeSelector) ||
          isSlottedIntoExcludedOrHidden(node, excludeSelector)
        ) {
          return NodeFilter.FILTER_REJECT;
        }
        return node.matches(selector) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
      },
    });
    while (visited <= maximumVisited && !exhausted) {
      const element = walker.nextNode();
      if (exhausted || !element) break;
      yield element;
    }
  }

  function firstEligibleElement(root, selector, excludeSelector = LIVE_ARTICLE_IGNORED_SELECTOR) {
    for (const element of boundedMatchingElements(root, selector, excludeSelector)) {
      if (isVisibleLeafOrContents(element, excludeSelector, { ancestorsVerified: true })) {
        return element;
      }
    }
    return null;
  }

  function visibleHeadingText(element, excludeSelector = LIVE_ARTICLE_IGNORED_SELECTOR) {
    if (
      !(element instanceof Element) ||
      hasExcludedOrHiddenAncestor(element, excludeSelector) ||
      !isVisibleLeafOrContents(element, excludeSelector, { ancestorsVerified: true })
    ) {
      return "";
    }
    return collapsed(blockText(element, excludeSelector, 300));
  }

  function firstVisibleHeadingText(root, selector, excludeSelector = LIVE_ARTICLE_IGNORED_SELECTOR) {
    for (const candidate of boundedMatchingElements(root, selector, excludeSelector)) {
      if (!candidate.firstChild) continue;
      const text = collapsed(blockText(candidate, excludeSelector, 300));
      if (!text) continue;
      if (!isVisibleLeafOrContents(candidate, excludeSelector, { ancestorsVerified: true })) continue;
      return text;
    }
    return "";
  }

  /** Semantic unselected blocks: `<pre>` fenced code, `<blockquote>` with citations, `<iframe>`, `<article>` / Schema.org cards. */
  function blockCandidatesAt(path, hasSitePost) {
    const results = [];
    const pre = path.find((node) => node instanceof Element && node.localName === "pre");
    if (pre) {
      const code = (pre.innerText ?? pre.textContent ?? "").trim();
      if (code) {
        const language = codeLanguageOf(pre);
        const lines = code.split(/\r?\n/).length;
        results.push({
          family: "blocks",
          kind: "text",
          source: "generic",
          label: "Code",
          detail: language || (lines === 1 ? "1 line" : `${lines} lines`),
          text: formatFencedCode(code, language),
          title: language
            ? `${language} snippet${document.title ? ` — ${collapsed(document.title)}` : ""}`
            : (document.title ? `Code — ${collapsed(document.title)}` : "Code snippet"),
        });
      }
    }

    const blockquote = path.find((node) => node instanceof Element && node.localName === "blockquote");
    if (blockquote) {
      const quote = extractBlockquote(blockquote);
      if (quote) {
        results.push({
          family: "blocks",
          kind: "text",
          source: "generic",
          label: "Quote",
          detail: quote.detail,
          text: quote.text,
          title: quote.title,
        });
      }
    }

    const iframe = path.find((node) => node instanceof HTMLIFrameElement);
    if (iframe && isWebAddress(iframe.src)) {
      results.push({
        family: "blocks",
        kind: "link",
        source: "generic",
        label: "Embed",
        detail: hostDetail(iframe.src),
        address: iframe.src,
        title: collapsed(iframe.title) || undefined,
      });
    }

    if (!hasSitePost) {
      const article = path.find((node) => node instanceof Element && node.matches(ARTICLE_CARD_SELECTOR));
      if (article && !hasExcludedOrHiddenAncestor(article, LIVE_ARTICLE_IGNORED_SELECTOR)) {
        const cardLink = firstEligibleElement(
          article,
          "a[itemprop='url'][href], a[rel='bookmark'][href], h1 a[href], h2 a[href], h3 a[href], header a[href]",
          LIVE_ARTICLE_IGNORED_SELECTOR,
        );
        const href = cardLink ? parseURL(cardLink.getAttribute("href"), document.baseURI)?.href : null;
        if (href && isWebAddress(href) && href !== location.href) {
          const headline =
            firstVisibleHeadingText(article, "[itemprop='headline']") ||
            visibleHeadingText(cardLink) ||
            firstVisibleHeadingText(article, "h1, h2, h3") ||
            collapsed(cardLink.getAttribute("aria-label"));
          results.push({
            family: "posts-and-cards",
            kind: "link",
            source: "generic",
            label: "Article",
            detail: hostDetail(href),
            address: href,
            title: headline ? shortened(headline, 200) : undefined,
          });
        } else if (isWebAddress(location.href)) {
          const headline =
            firstVisibleHeadingText(article, "[itemprop='headline']") ||
            firstVisibleHeadingText(article, "h1, h2") ||
            collapsed(document.querySelector("meta[property='og:title']")?.getAttribute("content")) ||
            collapsed(document.title);
          const bodyText = extractLiveArticleText(article, { minimumLength: 200, leadingTitle: headline });
          if (bodyText) {
            const canonical = parseURL(document.querySelector("link[rel='canonical']")?.getAttribute("href"), document.baseURI)?.href;
            const articleURL = canonical && isWebAddress(canonical) ? canonical : location.href;
            const fullText = headline ? `${headline}\n\n${bodyText}` : bodyText;
            results.push({
              family: "posts-and-cards",
              kind: "post",
              source: "generic",
              label: "Article",
              detail: wordCountDetail(fullText),
              address: articleURL,
              title: headline ? shortened(headline, 200) : undefined,
              text: fullText,
            });
          }
        }
      }
    }

    return results;
  }

  function pageCandidate() {
    if (!isWebAddress(location.href)) return null;
    const ogTitle =
      collapsed(document.querySelector("meta[property='og:title']")?.getAttribute("content")) ||
      collapsed(document.querySelector("meta[name='twitter:title']")?.getAttribute("content"));
    const title = ogTitle || collapsed(document.title) || undefined;
    return {
      family: "page",
      kind: "page",
      source: "generic",
      label: "Page",
      detail: hostDetail(location.href),
      address: location.href,
      title,
    };
  }

  function findScopeForSelector(selector, path, x, y) {
    if (!selector) return null;
    for (const node of path) {
      if (node instanceof Element && node.matches(selector)) return node;
    }
    for (const node of document.elementsFromPoint(x, y)) {
      if (node instanceof Element && node.matches(selector)) return node;
    }
    for (const node of path) {
      if (node instanceof Element) {
        const closest = node.closest(selector);
        if (closest) return closest;
      }
    }
    return null;
  }

  /** Tier 1: Site-specific candidates from `universalLikeButtonSiteExtractors` and `xDom`. */
  function siteCandidatesAt(event, path, x, y) {
    const candidates = [];
    const extractors = globalThis.universalLikeButtonSiteExtractors ?? {};
    const xDom = globalThis.xDom ?? null;

    if (xDom) {
      const { isXMediaImage, postIdentifier, videoDescriptor } = xDom;
      const isScope = (element) =>
        element instanceof Element && (element.localName === "article" || element.matches("[role='dialog']"));
      const scope = path.find(isScope) ?? document.elementsFromPoint(x, y).find(isScope) ?? null;
      const root = scope ?? document;
      const video = smallestAt(matchingElements(root, "video"), x, y);
      if (video) {
        candidates.push({
          family: "media",
          kind: "video",
          source: "site",
          site: "x",
          label: "Video",
          detail: dimensionsDetail(video) || "X",
          videoDescriptor: videoDescriptor(video, postIdentifier(video)),
        });
      } else {
        const images = matchingElements(root, "img").filter((image) => isXMediaImage(image.currentSrc || image.src));
        const image = smallestAt(images, x, y);
        if (image) {
          candidates.push({
            family: "media",
            kind: "image",
            source: "site",
            site: "x",
            label: "Image",
            detail: dimensionsDetail(image) || "X",
            address: image.currentSrc || image.src,
          });
        }
      }
      const xExtractor = extractors.x;
      if (xExtractor) {
        const article = findScopeForSelector(xExtractor.postSelector, path, x, y);
        const extracted = article ? xExtractor.extractPost(article) : null;
        if (extracted?.address) {
          const handle = /^https:\/\/x\.com\/([^/]+)\/status\//.exec(extracted.address)?.[1];
          candidates.push({
            family: "posts-and-cards",
            kind: "post",
            source: "site",
            site: "x",
            label: "Post",
            detail: handle ? `@${handle}` : "X",
            address: extracted.address,
            title: extracted.title || undefined,
            text: extracted.words || undefined,
            media: Array.isArray(extracted.media) ? extracted.media : [],
          });
        }
      }
      return candidates;
    }

    for (const extractor of Object.values(extractors)) {
      if (!extractor || extractor.identifier === "x") continue;
      if (typeof extractor.candidatesAt === "function") {
        const custom = extractor.candidatesAt(event, { path, x, y });
        if (Array.isArray(custom) && custom.length > 0) {
          candidates.push(...custom);
          break;
        }
      }
      let post = findScopeForSelector(extractor.postSelector, path, x, y);
      if (!post && extractor.identifier === "github") {
        post = document.body;
      } else if (!post && extractor.identifier === "youtube") {
        const inComments = path.some(
          (node) =>
            node instanceof Element &&
            node.closest?.("ytd-comments, ytd-comment-view-model, ytd-comment-thread-renderer"),
        );
        if (!inComments) {
          post = document.querySelector(extractor.postSelector);
        }
      }
      if (!post) continue;
      const extracted = extractor.extractPost(post);
      if (!extracted?.address) continue;

      if (extractor.identifier === "bluesky") {
        const pointedImage =
          path.find((el) => el instanceof HTMLImageElement) ??
          document.elementsFromPoint(x, y).find((el) => el instanceof HTMLImageElement) ??
          smallestAt(matchingElements(post, "img").filter(isVisibleElement), x, y);
        const pointedSrc = pointedImage?.currentSrc || pointedImage?.src || "";
        if (
          pointedSrc.startsWith("https://cdn.bsky.app/img/feed_thumbnail/") ||
          pointedSrc.startsWith("https://cdn.bsky.app/img/feed_fullsize/")
        ) {
          const fullSize = pointedSrc.startsWith("https://cdn.bsky.app/img/feed_thumbnail/")
            ? "https://cdn.bsky.app/img/feed_fullsize/" + pointedSrc.slice("https://cdn.bsky.app/img/feed_thumbnail/".length)
            : pointedSrc;
          candidates.push({
            family: "media",
            kind: "image",
            source: "site",
            site: "bluesky",
            label: "Image",
            detail: dimensionsDetail(pointedImage) || "Bluesky",
            address: fullSize,
            title: extracted.title || undefined,
          });
        }
        const handle = /^https:\/\/bsky\.app\/profile\/([^/]+)\/post\//.exec(extracted.address)?.[1];
        candidates.push({
          family: "posts-and-cards",
          kind: "post",
          source: "site",
          site: "bluesky",
          label: "Post",
          detail: handle ? `@${handle}` : "Bluesky",
          address: extracted.address,
          title: extracted.title || undefined,
          text: extracted.words || undefined,
          media: Array.isArray(extracted.media) ? extracted.media : [],
        });
        break;
      }

      if (extractor.identifier === "reddit") {
        if (Array.isArray(extracted.media) && extracted.media.length === 1 && extracted.media[0].kind === "image") {
          const pointedImage =
            path.find((el) => el instanceof HTMLImageElement) ??
            document.elementsFromPoint(x, y).find((el) => el instanceof HTMLImageElement) ??
            smallestAt(matchingElements(post, "img").filter(isVisibleElement), x, y);
          if (pointedImage) {
            candidates.push({
              family: "media",
              kind: "image",
              source: "site",
              site: "reddit",
              label: "Image",
              detail: dimensionsDetail(pointedImage) || "Reddit",
              address: extracted.media[0].address,
              title: extracted.title || undefined,
            });
          }
        }
        const subreddit = /\/r\/([^/]+)\//.exec(extracted.address)?.[1];
        candidates.push({
          family: "posts-and-cards",
          kind: "post",
          source: "site",
          site: "reddit",
          label: "Post",
          detail: subreddit ? `r/${subreddit}` : "Reddit",
          address: extracted.address,
          title: extracted.title || undefined,
          text: extracted.words || undefined,
          media: Array.isArray(extracted.media) ? extracted.media : [],
        });
        break;
      }

      if (extractor.identifier === "youtube") {
        candidates.push({
          family: "posts-and-cards",
          kind: "link",
          source: "site",
          site: "youtube",
          label: "Video",
          detail: "YouTube",
          address: extracted.address,
          title: extracted.title || undefined,
        });
        break;
      }

      if (extractor.identifier === "github") {
        const repoName = extracted.address.replace(/^https:\/\/github\.com\//, "");
        candidates.push({
          family: "posts-and-cards",
          kind: "link",
          source: "site",
          site: "github",
          label: "Repository",
          detail: shortened(repoName, 28),
          address: extracted.address,
          title: extracted.title || undefined,
        });
        break;
      }

      if (extractor.identifier === "pinterest") {
        if (Array.isArray(extracted.media) && extracted.media[0]?.kind === "image") {
          candidates.push({
            family: "media",
            kind: "image",
            source: "site",
            site: "pinterest",
            label: "Image",
            detail: "Pinterest",
            address: extracted.media[0].address,
            title: extracted.title || undefined,
          });
        }
        candidates.push({
          family: "posts-and-cards",
          kind: "link",
          source: "site",
          site: "pinterest",
          label: "Pin",
          detail: "Pinterest",
          address: extracted.address,
          title: extracted.title || undefined,
        });
        break;
      }
    }

    if (candidates.length === 0) {
      candidates.push(...readingSiteCandidatesAt(path, x, y));
    }
    if (candidates.length === 0) {
      candidates.push(...productCandidatesAt(path));
    }

    return candidates;
  }

  function isAllowedPageProductURL(candidateURL, pageURL) {
    const candidate = parseURL(candidateURL, document.baseURI);
    const page = parseURL(pageURL);
    if (!candidate || !page || !isWebAddress(candidate.href) || !isWebAddress(page.href)) return false;
    if (page.protocol === "https:" && candidate.protocol !== "https:") return false;
    return candidate.origin === page.origin;
  }

  function schemaTypeNames(rawType) {
    const list = Array.isArray(rawType) ? rawType : typeof rawType === "string" ? [rawType] : [];
    return list
      .filter((each) => typeof each === "string")
      .map((each) => collapsed(each).replace(/^https?:\/\/schema\.org\//i, ""));
  }

  const SCHEMA_PAGE_TYPES = new Set([
    "webpage",
    "aboutpage",
    "checkoutpage",
    "collectionpage",
    "contactpage",
    "faqpage",
    "imagegallery",
    "itempage",
    "mediagallery",
    "medicalwebpage",
    "profilepage",
    "qapage",
    "realestatelisting",
    "searchresultspage",
    "videogallery",
  ]);

  const SCHEMA_MAKES_OFFER_OWNER_TYPES = new Set([
    "accountingservice",
    "adultentertainment",
    "airline",
    "amusementpark",
    "animalshelter",
    "archiveorganization",
    "artgallery",
    "attorney",
    "audiology",
    "autobodyshop",
    "autodealer",
    "automatedteller",
    "automotivebusiness",
    "autopartsstore",
    "autorental",
    "autorepair",
    "autowash",
    "bakery",
    "bankorcreditunion",
    "barorpub",
    "beautysalon",
    "bedandbreakfast",
    "bikestore",
    "bookstore",
    "bowlingalley",
    "brewery",
    "cafeorcoffeeshop",
    "campground",
    "casino",
    "childcare",
    "clothingstore",
    "collegeoruniversity",
    "comedyclub",
    "communityhealth",
    "computerstore",
    "consortium",
    "conveniencestore",
    "cooperative",
    "corporation",
    "covidtestingfacility",
    "dancegroup",
    "dayspa",
    "dentist",
    "departmentstore",
    "dermatology",
    "diagnosticlab",
    "dietnutrition",
    "distillery",
    "drycleaningorlaundry",
    "educationalorganization",
    "electrician",
    "electronicsstore",
    "elementaryschool",
    "emergency",
    "emergencyservice",
    "employmentagency",
    "entertainmentbusiness",
    "exercisegym",
    "fastfoodrestaurant",
    "financialservice",
    "firestation",
    "florist",
    "foodestablishment",
    "fundingagency",
    "fundingscheme",
    "furniturestore",
    "gardenstore",
    "gasstation",
    "generalcontractor",
    "geriatric",
    "golfcourse",
    "governmentoffice",
    "governmentorganization",
    "grocerystore",
    "gynecologic",
    "hairsalon",
    "hardwarestore",
    "healthandbeautybusiness",
    "healthclub",
    "highschool",
    "hobbyshop",
    "homeandconstructionbusiness",
    "homegoodsstore",
    "hospital",
    "hostel",
    "hotel",
    "housepainter",
    "hvacbusiness",
    "icecreamshop",
    "individualphysician",
    "insuranceagency",
    "internetcafe",
    "jewelrystore",
    "legalservice",
    "library",
    "librarysystem",
    "liquorstore",
    "localbusiness",
    "locksmith",
    "lodgingbusiness",
    "medicalbusiness",
    "medicalclinic",
    "medicalorganization",
    "mensclothingstore",
    "middleschool",
    "midwifery",
    "mobilephonestore",
    "motel",
    "motorcycledealer",
    "motorcyclerepair",
    "movierentalstore",
    "movietheater",
    "movingcompany",
    "musicgroup",
    "musicstore",
    "nailsalon",
    "newsmediaorganization",
    "ngo",
    "nightclub",
    "notary",
    "nursing",
    "obstetric",
    "officeequipmentstore",
    "oncologic",
    "onlinebusiness",
    "onlinemarketplace",
    "onlinestore",
    "ophthalmology",
    "optician",
    "optometric",
    "organization",
    "otolaryngologic",
    "outletstore",
    "patient",
    "pawnshop",
    "pediatric",
    "performinggroup",
    "person",
    "petstore",
    "pharmacy",
    "physician",
    "physiciansoffice",
    "physiotherapy",
    "plasticsurgery",
    "plumber",
    "podiatric",
    "policestation",
    "politicalparty",
    "postoffice",
    "preschool",
    "primarycare",
    "professionalservice",
    "project",
    "psychiatric",
    "publichealth",
    "publicswimmingpool",
    "radiostation",
    "realestateagent",
    "recyclingcenter",
    "researchorganization",
    "researchproject",
    "resort",
    "restaurant",
    "roofingcontractor",
    "school",
    "searchrescueorganization",
    "selfstorage",
    "shoestore",
    "shoppingcenter",
    "skiresort",
    "sportinggoodsstore",
    "sportsactivitylocation",
    "sportsclub",
    "sportsorganization",
    "sportsteam",
    "stadiumorarena",
    "store",
    "tattooparlor",
    "televisionstation",
    "tenniscomplex",
    "theatergroup",
    "tireshop",
    "touristinformationcenter",
    "toystore",
    "travelagency",
    "vacationrental",
    "veterinarycare",
    "wholesalestore",
    "winery",
    "workersunion",
  ]);

  const SCHEMA_SERVICE_TYPES = new Set([
    "bankaccount",
    "broadcastservice",
    "brokerageaccount",
    "cableorsatelliteservice",
    "creditcard",
    "currencyconversionservice",
    "depositaccount",
    "financialproduct",
    "foodservice",
    "governmentservice",
    "investmentfund",
    "investmentordeposit",
    "loanorcredit",
    "mortgageloan",
    "paymentcard",
    "paymentservice",
    "radiobroadcastservice",
    "service",
    "taxi",
    "taxiservice",
    "webapi",
  ]);

  function parseDeclaredSchemaTypeNames(rawType) {
    if (rawType === undefined) {
      return { hasDeclaration: false, isMalformed: false, names: [] };
    }
    if (rawType === null) {
      return { hasDeclaration: true, isMalformed: true, names: [] };
    }
    const entries = Array.isArray(rawType) ? rawType : [rawType];
    if (entries.length === 0) {
      return { hasDeclaration: true, isMalformed: true, names: [] };
    }
    const names = [];
    for (const entry of entries) {
      if (typeof entry !== "string") {
        return { hasDeclaration: true, isMalformed: true, names: [] };
      }
      const cleaned = collapsed(entry).replace(/^https?:\/\/schema\.org\//i, "");
      if (!cleaned) {
        return { hasDeclaration: true, isMalformed: true, names: [] };
      }
      names.push(cleaned);
    }
    return { hasDeclaration: true, isMalformed: false, names };
  }

  function isProductSchemaType(rawType) {
    return schemaTypeNames(rawType).some((name) => /^(?:Individual)?Product(?:Group)?$/i.test(name));
  }

  function isProductLikeSchemaType(rawType) {
    return schemaTypeNames(rawType).some((name) => /^(?:Individual|Some)?Products?(?:Group|Model)?$/i.test(name));
  }

  function isItemListSchemaType(rawType) {
    return schemaTypeNames(rawType).some((name) => /^ItemList$/i.test(name));
  }

  function isPageSchemaType(rawType) {
    return schemaTypeNames(rawType).some((name) => SCHEMA_PAGE_TYPES.has(name.toLowerCase()));
  }

  function isOfferSchemaType(rawType) {
    return schemaTypeNames(rawType).some((name) => /^(?:Aggregate)?Offer$/i.test(name));
  }

  function isMakesOfferOwnerSchemaType(rawType) {
    return schemaTypeNames(rawType).some((name) => SCHEMA_MAKES_OFFER_OWNER_TYPES.has(name.toLowerCase()));
  }

  function isForbiddenServiceSchemaName(name) {
    const lower = name.toLowerCase();
    return SCHEMA_SERVICE_TYPES.has(lower) || (/service$/i.test(lower) && !SCHEMA_MAKES_OFFER_OWNER_TYPES.has(lower));
  }

  function isValidOfferNodeType(rawType) {
    const parsed = parseDeclaredSchemaTypeNames(rawType);
    if (!parsed.hasDeclaration) return true;
    if (parsed.isMalformed) return false;
    return isOfferSchemaType(parsed.names) && !parsed.names.some(isForbiddenServiceSchemaName);
  }

  function extractProductImageValue(value) {
    if (!value) return null;
    if (typeof value === "string") {
      const resolved = parseURL(value, document.baseURI)?.href ?? null;
      return resolved && isSavableImageAddress(resolved) ? resolved : null;
    }
    if (Array.isArray(value)) {
      for (const entry of value.slice(0, 8)) {
        const resolved = extractProductImageValue(entry);
        if (resolved) return resolved;
      }
      return null;
    }
    if (typeof value === "object") {
      return extractProductImageValue(value.url ?? value.contentUrl ?? value.thumbnailUrl ?? value["@id"]);
    }
    return null;
  }

  function extractBrandName(brand) {
    if (!brand) return "";
    if (typeof brand === "string") return collapsed(brand);
    if (Array.isArray(brand)) {
      for (const entry of brand) {
        const name = extractBrandName(entry);
        if (name) return name;
      }
      return "";
    }
    if (typeof brand === "object") {
      return collapsed(brand.name ?? brand.title ?? brand.legalName);
    }
    return "";
  }

  function availabilityTextOf(raw) {
    if (typeof raw === "string") return raw;
    if (raw && typeof raw === "object" && typeof raw["@id"] === "string") return raw["@id"];
    return "";
  }

  function humanizeAvailability(raw) {
    const text = collapsed(availabilityTextOf(raw)).replace(/^https?:\/\/schema\.org\//i, "");
    if (!text) return "";
    const mapped = {
      InStock: "In stock",
      OutOfStock: "Out of stock",
      PreOrder: "Pre-order",
      PreSale: "Pre-sale",
      LimitedAvailability: "Limited availability",
      BackOrder: "Backorder",
      SoldOut: "Sold out",
      OnlineOnly: "Online only",
      InStoreOnly: "In store only",
      Discontinued: "Discontinued",
    };
    return mapped[text] ?? text;
  }

  function cleanProductDescription(raw) {
    if (typeof raw !== "string") return "";
    return collapsed(raw.replace(/<[^>]{0,200}>/g, " "));
  }

  const VARIANT_QUERY_PARAMS = ["variant", "var"];
  const LISTING_IDENTITY_QUERY_PARAMS = new Set([
    "id",
    "item",
    "itemid",
    "item_id",
    "product",
    "productid",
    "product_id",
    "pid",
    "p",
    "sku",
    "asin",
    "slug",
    "listing",
    "listing_id",
    "listingid",
    "goods_id",
    "goodsid",
    "prod_id",
    "prodid",
    "article_id",
    "articleid",
  ]);

  function hashRouteOf(parsedURL) {
    const hash = parsedURL?.hash ?? "";
    return hash.startsWith("#/") || hash.startsWith("#!/") ? hash : "";
  }

  function variantEntriesOf(parsedURL) {
    const entries = [];
    if (!parsedURL) return entries;
    for (const [key, value] of parsedURL.searchParams.entries()) {
      const lower = key.toLowerCase();
      if (VARIANT_QUERY_PARAMS.includes(lower) && value) {
        entries.push([key, lower, value]);
      }
    }
    return entries;
  }

  function hasAnyVariantParam(parsedURL) {
    return variantEntriesOf(parsedURL).length > 0;
  }

  function paramValueMap(parsedURL, { onlyVariants = false, excludeVariants = false, sortValues = true, caseSensitiveKeys = false } = {}) {
    const map = new Map();
    if (!parsedURL) return map;
    for (const [key, value] of parsedURL.searchParams.entries()) {
      const lower = key.toLowerCase();
      const isVariant = VARIANT_QUERY_PARAMS.includes(lower);
      if ((onlyVariants && (!isVariant || !value)) || (excludeVariants && isVariant)) continue;
      const mapKey = caseSensitiveKeys ? key : lower;
      let values = map.get(mapKey);
      if (!values) {
        values = [];
        map.set(mapKey, values);
      }
      values.push(value);
    }
    if (sortValues) {
      for (const values of map.values()) {
        values.sort();
      }
    }
    return map;
  }

  function sameValueList(first, second) {
    if (!first || !second || first.length !== second.length) return false;
    for (let index = 0; index < first.length; index += 1) {
      if (first[index] !== second[index]) return false;
    }
    return true;
  }

  function classifyProductURLRelation(rawCandidateURL, referenceCanonicalURL) {
    if (typeof rawCandidateURL !== "string" || !referenceCanonicalURL) return null;
    const candidateCanonical = canonicalizeProductURL(rawCandidateURL);
    const candidateParsed = candidateCanonical ? parseURL(candidateCanonical) : parseURL(rawCandidateURL, document.baseURI);
    const referenceCanonical = canonicalizeProductURL(referenceCanonicalURL) ?? referenceCanonicalURL;
    const referenceParsed = parseURL(referenceCanonical);
    return classifyParsedProductURLRelation(candidateParsed, referenceParsed, candidateCanonical);
  }

  function classifyParsedProductURLRelation(candidateParsed, referenceParsed, candidateCanonical = null) {
    if (!candidateParsed || !referenceParsed) return null;

    const sameOrigin = candidateParsed.origin === referenceParsed.origin;
    const samePath = sameOrigin && candidateParsed.pathname === referenceParsed.pathname;

    const cHash = hashRouteOf(candidateParsed);
    const rHash = hashRouteOf(referenceParsed);
    let hashRelation = "same";
    if (cHash !== rHash) {
      if ((cHash && rHash) || (!rHash && cHash)) {
        hashRelation = "conflict";
      } else {
        hashRelation = (referenceParsed.pathname === "/" || referenceParsed.pathname === "")
          ? "candidate_omits_root_hash"
          : "candidate_omits_subpath_hash";
      }
    }

    const candidateNonVariants = paramValueMap(candidateParsed, { excludeVariants: true, sortValues: true });
    const referenceNonVariants = paramValueMap(referenceParsed, { excludeVariants: true, sortValues: true });
    const candidateOrderedNonVariants = paramValueMap(candidateParsed, { excludeVariants: true, sortValues: false });
    const referenceOrderedNonVariants = paramValueMap(referenceParsed, { excludeVariants: true, sortValues: false });
    const candidateExactNonVariants = paramValueMap(candidateParsed, { excludeVariants: true, sortValues: false, caseSensitiveKeys: true });
    const referenceExactNonVariants = paramValueMap(referenceParsed, { excludeVariants: true, sortValues: false, caseSensitiveKeys: true });
    let queryConflict = false;
    let identityKeyMismatch = false;
    for (const [key, values] of candidateNonVariants.entries()) {
      if (referenceNonVariants.has(key)) {
        if (!sameValueList(values, referenceNonVariants.get(key))) {
          queryConflict = true;
        }
      } else if (samePath && LISTING_IDENTITY_QUERY_PARAMS.has(key)) {
        identityKeyMismatch = true;
      }
    }
    if (!queryConflict) {
      for (const lowerKey of candidateNonVariants.keys()) {
        if (!LISTING_IDENTITY_QUERY_PARAMS.has(lowerKey) || !referenceNonVariants.has(lowerKey)) continue;
        let candidateExactCount = 0;
        let referenceExactCount = 0;
        let hasSharedExactKey = false;
        let exactKeysMatch = true;
        for (const [exactKey, exactValues] of candidateExactNonVariants.entries()) {
          if (exactKey.toLowerCase() !== lowerKey) continue;
          candidateExactCount += 1;
          if (referenceExactNonVariants.has(exactKey)) {
            hasSharedExactKey = true;
            if (!sameValueList(exactValues, referenceExactNonVariants.get(exactKey))) {
              exactKeysMatch = false;
            }
          } else {
            exactKeysMatch = false;
          }
        }
        for (const exactKey of referenceExactNonVariants.keys()) {
          if (exactKey.toLowerCase() !== lowerKey) continue;
          referenceExactCount += 1;
          if (!candidateExactNonVariants.has(exactKey)) {
            exactKeysMatch = false;
          }
        }
        if (!exactKeysMatch) {
          if (
            hasSharedExactKey ||
            candidateExactCount !== referenceExactCount ||
            !sameValueList(candidateOrderedNonVariants.get(lowerKey), referenceOrderedNonVariants.get(lowerKey))
          ) {
            queryConflict = true;
            break;
          }
        }
      }
    }
    if (samePath && !identityKeyMismatch) {
      for (const key of referenceNonVariants.keys()) {
        if (!candidateNonVariants.has(key) && LISTING_IDENTITY_QUERY_PARAMS.has(key)) {
          identityKeyMismatch = true;
          break;
        }
      }
    }

    const candidateVariants = paramValueMap(candidateParsed, { onlyVariants: true, sortValues: false });
    const referenceVariants = paramValueMap(referenceParsed, { onlyVariants: true, sortValues: false });
    let variantRelation = "unspecified";
    let hasMatchingVariant = false;
    for (const param of VARIANT_QUERY_PARAMS) {
      const cValues = candidateVariants.get(param);
      const rValues = referenceVariants.get(param);
      if (cValues && rValues) {
        if (!sameValueList(cValues, rValues)) {
          variantRelation = "conflict";
          break;
        }
        hasMatchingVariant = true;
      }
    }
    if (variantRelation !== "conflict" && hasMatchingVariant) {
      variantRelation = "match";
    }

    return {
      sameOrigin,
      samePath,
      hashRelation,
      queryConflict,
      identityKeyMismatch,
      variantRelation,
      candidateCanonical: candidateCanonical ?? candidateParsed.href,
    };
  }

  function sameParamMaps(first, second) {
    if (first.size !== second.size) return false;
    for (const [key, values] of first.entries()) {
      if (!sameValueList(values, second.get(key))) return false;
    }
    return true;
  }

  function areEquivalentProductURLs(firstParsed, secondParsed) {
    if (!firstParsed || !secondParsed) return false;
    if (firstParsed.origin !== secondParsed.origin || firstParsed.pathname !== secondParsed.pathname) return false;
    if (hashRouteOf(firstParsed) !== hashRouteOf(secondParsed)) return false;
    return (
      sameParamMaps(
        paramValueMap(firstParsed, { excludeVariants: true, sortValues: false, caseSensitiveKeys: true }),
        paramValueMap(secondParsed, { excludeVariants: true, sortValues: false, caseSensitiveKeys: true }),
      ) &&
      sameParamMaps(
        paramValueMap(firstParsed, { onlyVariants: true, sortValues: false, caseSensitiveKeys: false }),
        paramValueMap(secondParsed, { onlyVariants: true, sortValues: false, caseSensitiveKeys: false }),
      )
    );
  }

  function nonRouteFragmentOf(rawURL) {
    if (typeof rawURL !== "string" || !rawURL) return "";
    const parsed = parseURL(rawURL, document.baseURI);
    if (!parsed || !parsed.hash) return "";
    return hashRouteOf(parsed) ? "" : parsed.hash;
  }

  function semanticProductURLKey(rawURL) {
    if (typeof rawURL !== "string" || !rawURL) return null;
    const canonical = canonicalizeProductURL(rawURL);
    const parsed = canonical ? parseURL(canonical) : parseURL(rawURL, document.baseURI);
    if (!parsed) return null;
    const nonVariants = Array.from(
      paramValueMap(parsed, { excludeVariants: true, sortValues: false, caseSensitiveKeys: true }).entries(),
    ).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0));
    const variants = Array.from(
      paramValueMap(parsed, { onlyVariants: true, sortValues: false, caseSensitiveKeys: false }).entries(),
    ).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0));
    return JSON.stringify([parsed.origin, parsed.pathname, hashRouteOf(parsed), nonVariants, variants]);
  }

  function nonProductURLKey(rawRef) {
    if (typeof rawRef !== "string" || !rawRef) return null;
    const webURL = extractSchemaURL(rawRef);
    if (!webURL) return null;
    const semKey = semanticProductURLKey(webURL);
    if (!semKey) return null;
    return `${semKey}::${nonRouteFragmentOf(webURL)}`;
  }

  function applyBrowserVariantParams(aliasCanonical, currentCanonicalURL) {
    if (!aliasCanonical || !currentCanonicalURL) return aliasCanonical;
    const aliasParsed = parseURL(aliasCanonical);
    const currentParsed = parseURL(currentCanonicalURL);
    if (!aliasParsed || !currentParsed) return aliasCanonical;

    const keptEntries = [];
    let modified = false;
    for (const [key, value] of aliasParsed.searchParams.entries()) {
      const lower = key.toLowerCase();
      if (VARIANT_QUERY_PARAMS.includes(lower) && !value) {
        modified = true;
        continue;
      }
      keptEntries.push([key, value]);
    }

    const aliasNonEmptyKeys = new Set(variantEntriesOf(aliasParsed).map(([, lower]) => lower));
    for (const [key, lower, value] of variantEntriesOf(currentParsed)) {
      if (aliasNonEmptyKeys.has(lower)) continue;
      keptEntries.push([key, value]);
      modified = true;
    }

    if (!modified) return aliasCanonical;
    const withVariant = new URL(aliasCanonical);
    withVariant.search = "";
    for (const [key, value] of keptEntries) {
      withVariant.searchParams.append(key, value);
    }
    return canonicalizeProductURL(withVariant.href) ?? aliasCanonical;
  }

  function isConflictingSameOriginListing(relation) {
    return Boolean(
      relation &&
      relation.sameOrigin &&
      (relation.queryConflict || relation.identityKeyMismatch || relation.hashRelation === "conflict"),
    );
  }

  function isCanonicalPathAlias(rawCandidateURL, currentCanonicalURL) {
    if (!rawCandidateURL || !currentCanonicalURL || !isAllowedPageProductURL(rawCandidateURL, location.href)) {
      return false;
    }
    const relation = classifyProductURLRelation(rawCandidateURL, currentCanonicalURL);
    return Boolean(
      relation &&
      relation.sameOrigin &&
      !relation.samePath &&
      !isConflictingSameOriginListing(relation) &&
      relation.variantRelation !== "conflict",
    );
  }

  function addsMissingVariantParam(rawCandidateURL, currentCanonicalURL) {
    const candidateParsed = parseURL(rawCandidateURL, document.baseURI);
    const currentParsed = parseURL(currentCanonicalURL);
    if (!candidateParsed || !currentParsed) return false;
    const currentKeys = new Set(variantEntriesOf(currentParsed).map(([, lower]) => lower));
    return variantEntriesOf(candidateParsed).some(([, lower]) => !currentKeys.has(lower));
  }

  function isCanonicalReferenceURL(rawCandidateURL, currentCanonicalURL) {
    if (!rawCandidateURL || !currentCanonicalURL || !isAllowedPageProductURL(rawCandidateURL, location.href)) {
      return false;
    }
    const relation = classifyProductURLRelation(rawCandidateURL, currentCanonicalURL);
    if (
      !relation ||
      !relation.sameOrigin ||
      isConflictingSameOriginListing(relation) ||
      relation.variantRelation === "conflict" ||
      (relation.samePath && relation.hashRelation === "candidate_omits_root_hash")
    ) {
      return false;
    }
    return !relation.samePath || addsMissingVariantParam(rawCandidateURL, currentCanonicalURL);
  }

  function isEligibleOfferURLRelation(relation, { requireVariantMatch = false } = {}) {
    if (
      !relation ||
      !relation.sameOrigin ||
      !relation.samePath ||
      relation.hashRelation === "conflict" ||
      relation.hashRelation === "candidate_omits_root_hash" ||
      relation.queryConflict ||
      relation.identityKeyMismatch ||
      relation.variantRelation === "conflict"
    ) {
      return false;
    }
    return requireVariantMatch ? relation.variantRelation === "match" : true;
  }

  function isEligibleOfferURL(rawOfferURL, referenceCanonicalURL, { requireVariantMatch = false } = {}) {
    return isEligibleOfferURLRelation(classifyProductURLRelation(rawOfferURL, referenceCanonicalURL), { requireVariantMatch });
  }

  function hasConflictingVariantParam(rawCandidateURL, referenceCanonicalURL) {
    const relation = classifyProductURLRelation(rawCandidateURL, referenceCanonicalURL);
    return Boolean(relation && relation.sameOrigin && relation.variantRelation === "conflict");
  }

  function matchingVariantParam(rawCandidateURL, referenceCanonicalURL) {
    return isEligibleOfferURL(rawCandidateURL, referenceCanonicalURL, { requireVariantMatch: true });
  }

  function hasUsablePriceValue(value) {
    if (typeof value === "number") return Number.isFinite(value);
    return typeof value === "string" && collapsed(value).length > 0;
  }

  function firstUsablePriceValue(...values) {
    return values.find(hasUsablePriceValue);
  }

  function trimmedCurrency(raw) {
    if (typeof raw !== "string") return undefined;
    const cleaned = collapsed(raw);
    return cleaned || undefined;
  }

  function currenciesCompatible(first, second) {
    return !first || !second || first.toUpperCase() === second.toUpperCase();
  }

  function samePriceValue(first, second) {
    if (!hasUsablePriceValue(first) || !hasUsablePriceValue(second)) return false;
    const norm = (value) => (typeof value === "number" ? String(value) : (typeof value === "string" ? collapsed(value) : ""));
    const a = norm(first);
    const b = norm(second);
    if (a === b) return true;
    const stripSymbol = (text) => text.replace(STRIP_CURRENCY_PREFIX_PATTERN, "").replace(/,/g, "");
    const aNumText = stripSymbol(a);
    const bNumText = stripSymbol(b);
    return /^\d+(?:\.\d+)?$/.test(aNumText) && /^\d+(?:\.\d+)?$/.test(bNumText) && Number(aNumText) === Number(bNumText);
  }

  const DOLLAR_CURRENCY_CODES = new Set([
    "USD", "CAD", "AUD", "NZD", "HKD", "SGD", "TWD",
    "MXN", "ARS", "CLP", "COP", "UYU", "CUP", "DOP", "CUC",
    "BBD", "BMD", "BND", "BSD", "BZD", "FJD", "GYD", "JMD",
    "KYD", "LRD", "NAD", "SBD", "SRD", "TTD", "XCD", "ZWL",
    "CVE", "NIO", "SVC", "BRL",
  ]);

  function leadingCurrencyFamily(rawPrice) {
    if (typeof rawPrice !== "string") return null;
    const text = collapsed(rawPrice);
    if (!text) return null;
    if (/^CA\$/i.test(text)) return { exact: ["CAD"] };
    if (/^A\$/i.test(text)) return { exact: ["AUD"] };
    if (/^US\$/i.test(text)) return { exact: ["USD"] };
    if (/^NZ\$/i.test(text)) return { exact: ["NZD"] };
    if (/^HK\$/i.test(text)) return { exact: ["HKD"] };
    if (/^S\$/i.test(text)) return { exact: ["SGD"] };
    if (/^NT\$/i.test(text)) return { exact: ["TWD"] };
    if (/^CHF(?:\s|\d)/i.test(text)) return { exact: ["CHF"] };
    if (text.startsWith("$")) return { dollar: true };
    if (text.startsWith("€")) return { exact: ["EUR"] };
    if (text.startsWith("£")) return { exact: ["GBP"] };
    if (text.startsWith("¥")) return { exact: ["JPY", "CNY"] };
    if (text.startsWith("₩")) return { exact: ["KRW"] };
    if (text.startsWith("₹")) return { exact: ["INR"] };
    return null;
  }

  function currencySymbolMatchesPriceText(rawPrice, rawCurrency) {
    const family = leadingCurrencyFamily(rawPrice);
    if (!family) return true;
    const code = trimmedCurrency(rawCurrency)?.toUpperCase();
    if (!code) return true;
    if (family.dollar) return DOLLAR_CURRENCY_CODES.has(code);
    return family.exact.includes(code);
  }

  function priceSymbolsCompatible(firstPrice, secondPrice) {
    const firstFamily = leadingCurrencyFamily(firstPrice);
    const secondFamily = leadingCurrencyFamily(secondPrice);
    if (!firstFamily || !secondFamily) return true;
    if (firstFamily.dollar && secondFamily.dollar) return true;
    if (firstFamily.dollar) return secondFamily.exact.some((code) => DOLLAR_CURRENCY_CODES.has(code));
    if (secondFamily.dollar) return firstFamily.exact.some((code) => DOLLAR_CURRENCY_CODES.has(code));
    return firstFamily.exact.some((code) => secondFamily.exact.includes(code));
  }

  function findCorroboratingHighSpecCurrency(specList, directPrice, highPrice) {
    const spec = specList.find((entry) => {
      const entryCurrency = trimmedCurrency(entry.priceCurrency);
      if (!entryCurrency) return false;
      if (!currencySymbolMatchesPriceText(directPrice, entryCurrency) || !currencySymbolMatchesPriceText(highPrice, entryCurrency)) {
        return false;
      }
      if (!hasUsablePriceValue(entry.maxPrice) || !samePriceValue(entry.maxPrice, highPrice)) {
        return false;
      }
      const specPrice = firstUsablePriceValue(entry.price, entry.minPrice);
      return !hasUsablePriceValue(specPrice) || samePriceValue(specPrice, directPrice);
    }) ?? null;
    return trimmedCurrency(spec?.priceCurrency);
  }

  function extractOfferPriceFields(offer) {
    const specList = Array.isArray(offer.priceSpecification)
      ? offer.priceSpecification.filter((entry) => entry && typeof entry === "object")
      : (offer.priceSpecification && typeof offer.priceSpecification === "object" ? [offer.priceSpecification] : []);
    const directPrice = firstUsablePriceValue(offer.lowPrice, offer.price);
    const offerCurrency = trimmedCurrency(offer.priceCurrency);

    if (hasUsablePriceValue(directPrice)) {
      let priceCurrency = offerCurrency;
      if (!priceCurrency) {
        const matchedSpec = specList.find((entry) => {
          const entryCurrency = trimmedCurrency(entry.priceCurrency);
          if (!entryCurrency || !currencySymbolMatchesPriceText(directPrice, entryCurrency)) return false;
          const specPrice = firstUsablePriceValue(entry.price, entry.minPrice);
          return samePriceValue(specPrice, directPrice);
        }) ?? null;
        const currencyOnlySpec = matchedSpec ? null : (specList.find((entry) => {
          const entryCurrency = trimmedCurrency(entry.priceCurrency);
          if (!entryCurrency || !currencySymbolMatchesPriceText(directPrice, entryCurrency)) return false;
          return (
            !hasUsablePriceValue(entry.price) &&
            !hasUsablePriceValue(entry.minPrice) &&
            !hasUsablePriceValue(entry.maxPrice)
          );
        }) ?? null);
        priceCurrency = trimmedCurrency(matchedSpec?.priceCurrency) ?? trimmedCurrency(currencyOnlySpec?.priceCurrency);
      }

      let highPrice;
      let selectedHighSpec = null;
      if (hasUsablePriceValue(offer.highPrice)) {
        if (
          currencySymbolMatchesPriceText(offer.highPrice, priceCurrency) &&
          priceSymbolsCompatible(directPrice, offer.highPrice)
        ) {
          highPrice = offer.highPrice;
          if (!priceCurrency) {
            priceCurrency = findCorroboratingHighSpecCurrency(specList, directPrice, highPrice);
          }
        }
      } else {
        const isCompatibleHighSpec = (entry, requireMatchingPrice) => {
          if (!hasUsablePriceValue(entry.maxPrice)) return false;
          const entryCurrency = trimmedCurrency(entry.priceCurrency);
          if (!currenciesCompatible(priceCurrency, entryCurrency)) return false;
          if (!currencySymbolMatchesPriceText(directPrice, entryCurrency)) return false;
          if (!currencySymbolMatchesPriceText(entry.maxPrice, priceCurrency ?? entryCurrency)) return false;
          if (!priceSymbolsCompatible(directPrice, entry.maxPrice)) return false;
          if (requireMatchingPrice) {
            const specPrice = firstUsablePriceValue(entry.price, entry.minPrice);
            return samePriceValue(specPrice, directPrice);
          }
          return !hasUsablePriceValue(entry.price) && !hasUsablePriceValue(entry.minPrice);
        };
        selectedHighSpec = specList.find((entry) => isCompatibleHighSpec(entry, true))
          ?? specList.find((entry) => isCompatibleHighSpec(entry, false))
          ?? null;
        highPrice = selectedHighSpec?.maxPrice;
      }

      if (!priceCurrency && selectedHighSpec) {
        const inheritedCurrency = trimmedCurrency(selectedHighSpec.priceCurrency);
        if (inheritedCurrency && currencySymbolMatchesPriceText(directPrice, inheritedCurrency)) {
          priceCurrency = inheritedCurrency;
        }
      }
      return { price: directPrice, highPrice, priceCurrency };
    }

    const pricedSpec = specList.find((entry) => hasUsablePriceValue(entry.price) || hasUsablePriceValue(entry.minPrice)) ?? null;
    const price = pricedSpec ? firstUsablePriceValue(pricedSpec.price, pricedSpec.minPrice) : undefined;
    let priceCurrency = trimmedCurrency(pricedSpec?.priceCurrency) ?? offerCurrency;
    let highPrice;
    if (
      hasUsablePriceValue(offer.highPrice) &&
      currenciesCompatible(priceCurrency, offerCurrency) &&
      currencySymbolMatchesPriceText(offer.highPrice, priceCurrency ?? offerCurrency) &&
      priceSymbolsCompatible(price, offer.highPrice)
    ) {
      highPrice = offer.highPrice;
      if (!priceCurrency) {
        priceCurrency = findCorroboratingHighSpecCurrency(specList, price, highPrice);
      }
    } else if (
      hasUsablePriceValue(pricedSpec?.maxPrice) &&
      currencySymbolMatchesPriceText(pricedSpec.maxPrice, priceCurrency) &&
      priceSymbolsCompatible(price, pricedSpec.maxPrice)
    ) {
      highPrice = pricedSpec.maxPrice;
    } else {
      const maxSpec = specList.find((entry) => {
        if (!hasUsablePriceValue(entry.maxPrice)) return false;
        if (hasUsablePriceValue(entry.price) || hasUsablePriceValue(entry.minPrice)) return false;
        const entryCurrency = trimmedCurrency(entry.priceCurrency);
        return (
          currenciesCompatible(priceCurrency, entryCurrency) &&
          currencySymbolMatchesPriceText(price, entryCurrency) &&
          currencySymbolMatchesPriceText(entry.maxPrice, priceCurrency ?? entryCurrency) &&
          priceSymbolsCompatible(price, entry.maxPrice)
        );
      }) ?? null;
      highPrice = maxSpec?.maxPrice;
      if (!priceCurrency && maxSpec) {
        const inheritedCurrency = trimmedCurrency(maxSpec.priceCurrency);
        if (inheritedCurrency && currencySymbolMatchesPriceText(price, inheritedCurrency)) {
          priceCurrency = inheritedCurrency;
        }
      }
    }
    return { price, highPrice, priceCurrency };
  }

  function hasProductReferenceConflict(rawURL, references, currentCanonicalURL) {
    if (!rawURL) return false;
    return references.some((ref) => {
      const rel = classifyProductURLRelation(rawURL, ref);
      if (!rel || !rel.sameOrigin) return false;
      const refHasHash = Boolean(hashRouteOf(parseURL(ref)));
      const fatalHashConflict = rel.hashRelation === "conflict" && (ref === currentCanonicalURL || refHasHash);
      return Boolean(
        rel.queryConflict ||
        rel.identityKeyMismatch ||
        rel.variantRelation === "conflict" ||
        fatalHashConflict,
      );
    });
  }

  function extractOfferDetails(offers, referenceCanonicalURLs, currentCanonicalURL = null) {
    if (!offers) return {};
    const list = Array.isArray(offers) ? offers.filter((each) => each && typeof each === "object") : (typeof offers === "object" ? [offers] : []);
    if (list.length === 0) return {};

    const refs = (Array.isArray(referenceCanonicalURLs) ? referenceCanonicalURLs : [referenceCanonicalURLs]).filter(Boolean);
    const parsedRefs = refs.map((ref) => parseURL(ref));
    const activeBrowserURL = currentCanonicalURL ?? refs[refs.length - 1] ?? null;
    const activeBrowserParsed = activeBrowserURL ? parseURL(activeBrowserURL) : null;
    const activeBrowserHash = activeBrowserParsed ? hashRouteOf(activeBrowserParsed) : "";
    const candidateRefs = activeBrowserURL && !refs.includes(activeBrowserURL)
      ? [...refs, activeBrowserURL]
      : refs;

    const targetVariants = new Map();
    for (const refParsed of parsedRefs) {
      for (const [key, values] of paramValueMap(refParsed, { onlyVariants: true, sortValues: false }).entries()) {
        if (!targetVariants.has(key)) {
          targetVariants.set(key, values);
        }
      }
    }
    const browserNonVariants = activeBrowserParsed
      ? paramValueMap(activeBrowserParsed, { excludeVariants: true, sortValues: false, caseSensitiveKeys: true })
      : new Map();

    const compareScoredOffers = (a, b) => {
      if (a.hasPrice !== b.hasPrice) return a.hasPrice ? -1 : 1;
      if (a.tier !== b.tier) return b.tier - a.tier;
      if (a.matchedVariantKeys !== b.matchedVariantKeys) return b.matchedVariantKeys - a.matchedVariantKeys;
      if (a.matchedBrowserHash !== b.matchedBrowserHash) return a.matchedBrowserHash ? -1 : 1;
      if (a.matchedBrowserNonVariants !== b.matchedBrowserNonVariants) return b.matchedBrowserNonVariants - a.matchedBrowserNonVariants;
      if (a.inStock !== b.inStock) return a.inStock ? -1 : 1;
      if (a.refIndex !== b.refIndex) return a.refIndex - b.refIndex;
      return a.index - b.index;
    };

    const scoreOfferURL = (offer, rawOfferURL, hasPrice, inStock, index) => {
      const offerCanonical = canonicalizeProductURL(rawOfferURL);
      const offerParsed = offerCanonical ? parseURL(offerCanonical) : parseURL(rawOfferURL, document.baseURI);
      const offerVariants = paramValueMap(offerParsed, { onlyVariants: true, sortValues: false });
      let matchedVariantKeys = 0;
      for (const [key, targetValues] of targetVariants.entries()) {
        if (sameValueList(offerVariants.get(key), targetValues)) {
          matchedVariantKeys += 1;
        }
      }
      const matchesAllTargetVariants = targetVariants.size > 0 && matchedVariantKeys === targetVariants.size;

      const offerNonVariants = paramValueMap(offerParsed, { excludeVariants: true, sortValues: false, caseSensitiveKeys: true });
      let matchedBrowserNonVariants = 0;
      for (const [key, browserValues] of browserNonVariants.entries()) {
        if (sameValueList(offerNonVariants.get(key), browserValues)) {
          matchedBrowserNonVariants += 1;
        }
      }
      const matchedBrowserHash = Boolean(activeBrowserHash && offerParsed && hashRouteOf(offerParsed) === activeBrowserHash);

      let bestTier = 0;
      let bestRefIndex = refs.length;
      for (let refIndex = 0; refIndex < refs.length; refIndex += 1) {
        const ref = refs[refIndex];
        if (!isEligibleOfferURL(rawOfferURL, ref)) continue;
        const isExact = areEquivalentProductURLs(offerParsed, parsedRefs[refIndex]);
        let tier = 1;
        if (isExact && (targetVariants.size === 0 || matchesAllTargetVariants)) {
          tier = 5;
        } else if (matchesAllTargetVariants) {
          tier = 4;
        } else if (matchedVariantKeys > 0) {
          tier = 3;
        } else if (isExact) {
          tier = 2;
        }
        if (tier > bestTier || (tier === bestTier && refIndex < bestRefIndex)) {
          bestTier = tier;
          bestRefIndex = refIndex;
        }
      }

      if (bestTier === 0) return null;
      return {
        offer,
        rawOfferURL,
        hasPrice,
        tier: bestTier,
        matchedVariantKeys,
        matchedBrowserNonVariants,
        matchedBrowserHash,
        inStock,
        refIndex: bestRefIndex,
        index,
      };
    };

    const scored = [];
    for (let index = 0; index < list.length; index += 1) {
      const offer = list[index];
      if (!isValidOfferNodeType(offer["@type"])) continue;
      const hasPrice = hasUsablePriceValue(extractOfferPriceFields(offer).price);
      const inStock = /InStock/i.test(availabilityTextOf(offer.availability));
      const { urls: offerURLs, isUnlinked, hasInvalidOrTruncated } = readValidatedOfferURLs(offer);

      if (hasInvalidOrTruncated) continue;

      if (offerURLs.length === 0) {
        if (!isUnlinked) continue;
        scored.push({
          offer,
          rawOfferURL: null,
          hasPrice,
          tier: 1,
          matchedVariantKeys: 0,
          matchedBrowserNonVariants: 0,
          matchedBrowserHash: false,
          inStock,
          refIndex: refs.length,
          index,
        });
        continue;
      }

      if (offerURLs.some((entryURL) => hasProductReferenceConflict(entryURL, candidateRefs, activeBrowserURL))) continue;

      if (refs.length === 0) {
        scored.push({
          offer,
          rawOfferURL: offerURLs[0],
          hasPrice,
          tier: 1,
          matchedVariantKeys: 0,
          matchedBrowserNonVariants: 0,
          matchedBrowserHash: false,
          inStock,
          refIndex: 0,
          index,
        });
        continue;
      }

      if (!offerURLs.every((entryURL) => refs.some((ref) => isEligibleOfferURL(entryURL, ref)))) continue;

      let bestEntry = null;
      for (const rawOfferURL of offerURLs) {
        const entry = scoreOfferURL(offer, rawOfferURL, hasPrice, inStock, index);
        if (entry && (!bestEntry || compareScoredOffers(entry, bestEntry) < 0)) {
          bestEntry = entry;
        }
      }
      if (bestEntry) {
        scored.push(bestEntry);
      }
    }

    if (scored.length === 0) return {};
    scored.sort(compareScoredOffers);

    const chosen = scored[0].offer;
    const priceFields = extractOfferPriceFields(chosen);
    return {
      price: priceFields.price,
      highPrice: priceFields.highPrice,
      priceCurrency: priceFields.priceCurrency,
      availability: humanizeAvailability(chosen.availability),
      offerURL: scored[0].rawOfferURL,
    };
  }

  function hasDeclaredSchemaURL(value, depth = 0) {
    if (!value || depth > 2) return false;
    if (typeof value === "string") return collapsed(value).length > 0;
    if (Array.isArray(value)) return value.slice(0, 4).some((entry) => hasDeclaredSchemaURL(entry, depth + 1));
    if (typeof value === "object") return hasDeclaredSchemaURL(value.url ?? value["@id"], depth + 1);
    return false;
  }

  function extractSchemaURL(value, depth = 0) {
    if (!value || depth > 2) return null;
    if (typeof value === "string") {
      const parsed = parseURL(value, document.baseURI);
      return parsed && isWebAddress(parsed.href) ? parsed.href : null;
    }
    if (Array.isArray(value)) {
      for (const entry of value.slice(0, 4)) {
        const resolved = extractSchemaURL(entry, depth + 1);
        if (resolved) return resolved;
      }
      return null;
    }
    if (typeof value === "object") {
      return extractSchemaURL(value.url ?? value["@id"], depth + 1);
    }
    return null;
  }

  function extractAllSchemaURLs(
    value,
    {
      depth = 0,
      out = [],
      budget = null,
      onTruncate = null,
      onInvalid = null,
      allowUnaddressedPageObject = false,
      onUnaddressedPage = null,
    } = {},
  ) {
    if (value === null || value === undefined) {
      if (depth > 0) onInvalid?.(value);
      return out;
    }
    if (depth > 8 || (budget && budget.count >= budget.limit)) {
      onTruncate?.();
      return out;
    }
    if (typeof value === "string") {
      if (budget) budget.count += 1;
      if (/[\u0000-\u001F\u007F-\u009F]/.test(value)) {
        onInvalid?.(value);
        return out;
      }
      const trimmed = value.trim();
      if (!trimmed) {
        if (depth > 0) onInvalid?.(value);
        return out;
      }
      if (/[\u0000-\u001F\u007F-\u009F\s]/.test(trimmed) || /%(?![0-9A-Fa-f]{2})/.test(trimmed)) {
        onInvalid?.(value);
        return out;
      }
      const parsed = parseURL(trimmed, document.baseURI);
      if (parsed && isWebAddress(parsed.href)) {
        out.push(parsed.href);
      } else {
        onInvalid?.(trimmed);
      }
      return out;
    }
    if (Array.isArray(value)) {
      if (value.length === 0) {
        if (depth > 0) onInvalid?.(value);
        return out;
      }
      for (const entry of value) {
        if (budget && budget.count >= budget.limit) {
          onTruncate?.();
          break;
        }
        extractAllSchemaURLs(entry, {
          depth: depth + 1,
          out,
          budget,
          onTruncate,
          onInvalid,
          allowUnaddressedPageObject: false,
        });
      }
      return out;
    }
    if (typeof value === "object") {
      if (budget) budget.count += 1;
      const nextValue = value.url ?? value["@id"];
      if (nextValue === null || nextValue === undefined) {
        const parsedTypes = parseDeclaredSchemaTypeNames(value["@type"]);
        const isAllowedUnaddressedPage = Boolean(
          depth === 0 &&
          allowUnaddressedPageObject &&
          !("url" in value) &&
          !("@id" in value) &&
          parsedTypes.hasDeclaration &&
          !parsedTypes.isMalformed &&
          parsedTypes.names.every((name) => SCHEMA_PAGE_TYPES.has(name.toLowerCase())),
        );
        if (isAllowedUnaddressedPage) {
          onUnaddressedPage?.(value);
        } else {
          onInvalid?.(value);
        }
        return out;
      }
      return extractAllSchemaURLs(nextValue, {
        depth: depth + 1,
        out,
        budget,
        onTruncate,
        onInvalid,
        allowUnaddressedPageObject: false,
      });
    }
    if (budget) budget.count += 1;
    onInvalid?.(value);
    return out;
  }

  function readValidatedOfferURLs(offer) {
    const rawValue = offer?.url;
    const declared = hasDeclaredSchemaURL(rawValue);
    let truncated = false;
    let invalid = false;
    const urls = extractAllSchemaURLs(rawValue, {
      budget: { count: 0, limit: 64 },
      onTruncate: () => {
        truncated = true;
      },
      onInvalid: () => {
        invalid = true;
      },
    });
    const hasInvalidOrTruncated = truncated || invalid || (declared && urls.length === 0);
    return {
      urls,
      isUnlinked: !declared && !hasInvalidOrTruncated && urls.length === 0,
      hasInvalidOrTruncated,
    };
  }

  function validCanonicalLinkRawURL(currentCanonicalURL) {
    if (!currentCanonicalURL) return null;
    const raw = document.querySelector("link[rel='canonical']")?.getAttribute("href");
    if (!raw || !isAllowedPageProductURL(raw, location.href)) return null;
    const relation = classifyProductURLRelation(raw, currentCanonicalURL);
    if (
      !relation ||
      !relation.sameOrigin ||
      isConflictingSameOriginListing(relation) ||
      relation.variantRelation === "conflict" ||
      (relation.samePath && relation.hashRelation === "candidate_omits_root_hash")
    ) {
      return null;
    }
    return raw;
  }

  function pageCanonicalAliasURL(currentCanonicalURL) {
    if (!currentCanonicalURL) return null;
    const canonicalLinkRaw = validCanonicalLinkRawURL(currentCanonicalURL);
    if (!canonicalLinkRaw || !isCanonicalReferenceURL(canonicalLinkRaw, currentCanonicalURL)) {
      return null;
    }
    const canonical = canonicalizeProductURL(canonicalLinkRaw);
    return canonical ? applyBrowserVariantParams(canonical, currentCanonicalURL) : null;
  }

  function scoreCandidateURLAgainstRefs(
    candidateURL,
    refs,
    parsedRefs,
    targetVariants,
    browserNonVariants,
    activeBrowserHash,
    { maxTier = 4, candidateParsed: preParsedCandidate = null } = {},
  ) {
    const candidateParsed = preParsedCandidate ?? parseURL(candidateURL);
    if (!candidateParsed) return null;
    const candidateVariants = paramValueMap(candidateParsed, { onlyVariants: true, sortValues: false });
    let matchedVariantKeys = 0;
    for (const [key, targetValues] of targetVariants.entries()) {
      if (sameValueList(candidateVariants.get(key), targetValues)) {
        matchedVariantKeys += 1;
      }
    }
    const matchesAllTargetVariants = targetVariants.size > 0 && matchedVariantKeys === targetVariants.size;

    const candidateNonVariants = paramValueMap(candidateParsed, { excludeVariants: true, sortValues: false, caseSensitiveKeys: true });
    let matchedBrowserNonVariants = 0;
    for (const [key, browserValues] of browserNonVariants.entries()) {
      if (sameValueList(candidateNonVariants.get(key), browserValues)) {
        matchedBrowserNonVariants += 1;
      }
    }
    const matchedBrowserHash = Boolean(activeBrowserHash && hashRouteOf(candidateParsed) === activeBrowserHash);

    let bestTier = 0;
    let bestRefIndex = refs.length;
    for (let refIndex = 0; refIndex < refs.length; refIndex += 1) {
      const relation = parsedRefs?.[refIndex]
        ? classifyParsedProductURLRelation(candidateParsed, parsedRefs[refIndex], candidateURL)
        : classifyProductURLRelation(candidateURL, refs[refIndex]);
      if (!isEligibleOfferURLRelation(relation)) continue;
      const isExact = areEquivalentProductURLs(candidateParsed, parsedRefs[refIndex]);
      let tier = (maxTier === 5 || (targetVariants.size === 0 && candidateVariants.size === 0)) ? 1 : 0;
      if (isExact && (targetVariants.size === 0 || matchesAllTargetVariants)) {
        tier = maxTier;
      } else if (matchesAllTargetVariants) {
        tier = maxTier - 1;
      } else if (matchedVariantKeys > 0) {
        tier = maxTier - 2;
      } else if (isExact) {
        tier = maxTier === 5 ? 2 : 1;
      }
      if (tier > bestTier || (tier === bestTier && refIndex < bestRefIndex)) {
        bestTier = tier;
        bestRefIndex = refIndex;
      }
    }

    if (bestTier <= 0) return null;
    return {
      tier: bestTier,
      matchedVariantKeys,
      matchedBrowserNonVariants,
      matchedBrowserHash,
      refIndex: bestRefIndex,
    };
  }

  function compareURLMatchScores(a, b) {
    if ((a.hasMismatchedIdentity ?? false) !== (b.hasMismatchedIdentity ?? false)) {
      return a.hasMismatchedIdentity ? 1 : -1;
    }
    if (a.tier !== b.tier) return b.tier - a.tier;
    if (a.matchedVariantKeys !== b.matchedVariantKeys) return b.matchedVariantKeys - a.matchedVariantKeys;
    if (a.matchedBrowserHash !== b.matchedBrowserHash) return a.matchedBrowserHash ? -1 : 1;
    if (a.matchedBrowserNonVariants !== b.matchedBrowserNonVariants) return b.matchedBrowserNonVariants - a.matchedBrowserNonVariants;
    if ((a.isPrimaryMainEntity ?? false) !== (b.isPrimaryMainEntity ?? false)) return a.isPrimaryMainEntity ? -1 : 1;
    if ((a.sourceRank ?? 0) !== (b.sourceRank ?? 0)) return (a.sourceRank ?? 0) - (b.sourceRank ?? 0);
    if ((a.hasValidOffer ?? true) !== (b.hasValidOffer ?? true)) return (a.hasValidOffer ?? true) ? -1 : 1;
    if (a.refIndex !== b.refIndex) return a.refIndex - b.refIndex;
    return a.index - b.index;
  }

  const INLINE_PRODUCT_CONTENT_FIELDS = new Set([
    "name", "sku", "mpn", "gtin", "gtin8", "gtin12", "gtin13", "gtin14",
    "productID", "model", "url", "mainEntityOfPage", "offers", "brand",
    "manufacturer", "image", "description", "color", "size", "material",
    "pattern", "availability",
  ]);

  function isEmptySchemaValue(value) {
    if (value === undefined || value === null) return true;
    if (typeof value === "string") return collapsed(value).length === 0;
    if (Array.isArray(value)) return value.length === 0;
    return false;
  }

  function isSchemaStubObject(value) {
    if (!value || typeof value !== "object" || Array.isArray(value)) return false;
    return Object.entries(value).every(([key, val]) => key.startsWith("@") || isEmptySchemaValue(val));
  }

  const PRODUCT_IDENTIFIER_FIELDS = [
    "sku", "mpn", "gtin", "gtin8", "gtin12", "gtin13", "gtin14", "productID", "model",
  ];

  function normalizedSchemaIdValue(value) {
    if (typeof value === "number" && Number.isFinite(value)) return String(value);
    if (typeof value === "string") return collapsed(value);
    return "";
  }

  function hasOwnItemOfferedValue(offer) {
    return Boolean(
      offer &&
      typeof offer === "object" &&
      offer.itemOffered !== undefined &&
      offer.itemOffered !== null,
    );
  }

  function hasItemOfferedConstraint(offer) {
    return Boolean(
      offer &&
      typeof offer === "object" &&
      (offer.__itemOfferedConstraints || hasOwnItemOfferedValue(offer)),
    );
  }

  function inheritParentOfferFields(parent, child) {
    const inheritedRestrictions = [];
    if (parent.__itemOfferedConstraints) inheritedRestrictions.push(...parent.__itemOfferedConstraints);
    if (hasOwnItemOfferedValue(parent)) inheritedRestrictions.push(parent.itemOffered);
    const needsUrl = Boolean(parent.url && !child.url);
    const needsCurrency = Boolean(parent.priceCurrency && !child.priceCurrency);
    const needsAvailability = Boolean(parent.availability && !child.availability);
    const needsItemOffered = hasOwnItemOfferedValue(parent) && !hasOwnItemOfferedValue(child);
    const needsConstraints = inheritedRestrictions.length > 0 && hasOwnItemOfferedValue(child);
    if (!needsUrl && !needsCurrency && !needsAvailability && !needsItemOffered && !needsConstraints) {
      return child;
    }
    const next = { ...child };
    if (needsUrl) next.url = parent.url;
    if (needsCurrency) next.priceCurrency = parent.priceCurrency;
    if (needsAvailability) next.availability = parent.availability;
    if (needsItemOffered) next.itemOffered = parent.itemOffered;
    if (needsConstraints) {
      next.__itemOfferedConstraints = [
        ...(child.__itemOfferedConstraints ?? []),
        ...inheritedRestrictions,
      ];
    }
    return next;
  }

  function hasDeclaredOfferEntries(rawOffers) {
    if (rawOffers === undefined || rawOffers === null) return false;
    if (typeof rawOffers === "string") return collapsed(rawOffers).length > 0;
    if (Array.isArray(rawOffers)) return rawOffers.length > 0;
    return true;
  }

  function resolveOfferReferences(rawOffers, offerNodesById, depth = 0, seenIds = new Set()) {
    if (!rawOffers || depth > 2) return [];
    const entries = Array.isArray(rawOffers) ? rawOffers : [rawOffers];
    const resolved = [];
    for (const entry of entries) {
      if (!entry) continue;
      if (typeof entry === "string") {
        const refId = canonicalSchemaId(entry, document.baseURI);
        if (!refId || seenIds.has(refId)) continue;
        const referenced = offerNodesById?.get(refId) ?? null;
        if (!referenced || typeof referenced !== "object" || !isValidOfferNodeType(referenced["@type"])) continue;
        const nextSeen = new Set(seenIds);
        nextSeen.add(refId);
        const hasDirectPrice = hasUsablePriceValue(extractOfferPriceFields(referenced).price);
        if (!hasDirectPrice && hasDeclaredOfferEntries(referenced.offers)) {
          if (depth < 2) {
            const nested = resolveOfferReferences(referenced.offers, offerNodesById, depth + 1, nextSeen)
              .filter((child) => !isSchemaStubObject(child));
            if (nested.length > 0) {
              resolved.push(...nested.map((child) => inheritParentOfferFields(referenced, child)));
            }
          }
          continue;
        }
        resolved.push(referenced);
        continue;
      }
      if (typeof entry === "object") {
        if (!isValidOfferNodeType(entry["@type"])) continue;
        const refId = typeof entry["@id"] === "string" ? canonicalSchemaId(entry["@id"], document.baseURI) : null;
        let merged = entry;
        let nextSeen = seenIds;
        if (refId && !seenIds.has(refId)) {
          nextSeen = new Set(seenIds);
          nextSeen.add(refId);
          const referenced = offerNodesById?.get(refId) ?? null;
          if (referenced && typeof referenced === "object" && referenced !== entry) {
            merged = mergeSchemaNode(referenced, entry, {
              preferOverride: true,
              offerNodesById,
              depth: depth + 1,
              seenIds: nextSeen,
            });
          }
        }
        if (!isValidOfferNodeType(merged["@type"])) continue;
        const hasDirectPrice = hasUsablePriceValue(extractOfferPriceFields(merged).price);
        if (!hasDirectPrice && hasDeclaredOfferEntries(merged.offers)) {
          if (depth < 2) {
            const nested = resolveOfferReferences(merged.offers, offerNodesById, depth + 1, nextSeen)
              .filter((child) => !isSchemaStubObject(child));
            if (nested.length > 0) {
              resolved.push(...nested.map((child) => inheritParentOfferFields(merged, child)));
            }
          }
          continue;
        }
        resolved.push(merged);
      }
    }
    return resolved;
  }

  function offerCompletenessRank(offerValue, offerNodesById = null, depth = 0, seenIds = new Set()) {
    if (!offerValue || depth > 2) return 0;
    const entries = resolveOfferReferences(offerValue, offerNodesById, depth, seenIds);
    if (entries.length === 0) return 0;
    let bestRank = 0;
    for (const entry of entries) {
      if (!entry || typeof entry !== "object") continue;
      if (
        hasUsablePriceValue(extractOfferPriceFields(entry).price) ||
        trimmedCurrency(entry.priceCurrency) ||
        availabilityTextOf(entry.availability) ||
        extractSchemaURL(entry.url)
      ) {
        return 2;
      }
      if (entry.offers && depth < 2) {
        const nestedRank = offerCompletenessRank(entry.offers, offerNodesById, depth + 1, seenIds);
        if (nestedRank > bestRank) bestRank = nestedRank;
        if (bestRank === 2) return 2;
      }
      if (bestRank < 1 && !isSchemaStubObject(entry)) {
        bestRank = 1;
      }
    }
    return bestRank;
  }

  function hasSubstantiveProductField(key, val, offerNodesById = null) {
    if (!INLINE_PRODUCT_CONTENT_FIELDS.has(key) || isEmptySchemaValue(val)) return false;
    if (key === "offers") return offerCompletenessRank(val, offerNodesById) >= 1;
    if (key === "url" || key === "mainEntityOfPage") return Boolean(extractSchemaURL(val));
    if (Array.isArray(val)) return val.some((item) => hasSubstantiveProductField(key, item, offerNodesById));
    if (typeof val === "object") return !isSchemaStubObject(val);
    return true;
  }

  function combineSchemaPropertyValues(prev, val, limit = 4096) {
    const combined = [];
    const seen = new Set();
    const appendItems = (raw) => {
      const items = Array.isArray(raw) ? raw : [raw];
      for (const item of items) {
        if (combined.length >= limit) break;
        if (isEmptySchemaValue(item) || seen.has(item)) continue;
        seen.add(item);
        combined.push(item);
      }
    };
    appendItems(prev);
    appendItems(val);
    return combined;
  }

  function mergeSchemaNode(
    base,
    override,
    { preferOverride = true, combineCollections = false, offerNodesById = null, depth = 0, seenIds = new Set() } = {},
  ) {
    if (!base) return override;
    if (!override) return base;
    const merged = { ...base };
    for (const [key, val] of Object.entries(override)) {
      if (isEmptySchemaValue(val)) continue;
      const prev = merged[key];
      if (isEmptySchemaValue(prev)) {
        merged[key] = val;
        continue;
      }
      const prevIsStub = typeof prev === "object" && !Array.isArray(prev) && isSchemaStubObject(prev);
      const valIsStub = typeof val === "object" && !Array.isArray(val) && isSchemaStubObject(val);
      if (key === "offers") {
        const prevRank = offerCompletenessRank(prev, offerNodesById, depth + 1, seenIds);
        const valRank = offerCompletenessRank(val, offerNodesById, depth + 1, seenIds);
        if (combineCollections) {
          if (valRank > prevRank && (prevRank === 0 || prevIsStub)) {
            merged[key] = val;
            continue;
          }
          if (prevRank > valRank && (valRank === 0 || valIsStub)) {
            continue;
          }
          if (prevRank === valRank) {
            if (!prevIsStub && valIsStub) continue;
            if (prevIsStub && !valIsStub) {
              merged[key] = val;
              continue;
            }
          }
          merged[key] = combineSchemaPropertyValues(prev, val);
          continue;
        }
        if (valRank > prevRank) {
          merged[key] = val;
          continue;
        }
        if (prevRank > valRank) continue;
        if (prevIsStub && !valIsStub) {
          merged[key] = val;
          continue;
        }
        if (!prevIsStub && valIsStub) continue;
        if (preferOverride || (Array.isArray(val) && Array.isArray(prev) && val.length > prev.length)) {
          merged[key] = val;
        }
        continue;
      }
      if (!prevIsStub && valIsStub) continue;
      if (prevIsStub && !valIsStub) {
        merged[key] = val;
        continue;
      }
      if (combineCollections && (key === "hasVariant" || key === "url" || key === "mainEntityOfPage")) {
        merged[key] = combineSchemaPropertyValues(prev, val);
        continue;
      }
      if (preferOverride || (Array.isArray(val) && Array.isArray(prev) && val.length > prev.length)) {
        merged[key] = val;
      }
    }
    return merged;
  }

  function isRecordedNonProductURLForProfile(rawURL, nonProductTypesByURL, targetProfile) {
    if (!rawURL || !nonProductTypesByURL || !targetProfile) return false;
    const urlKey = nonProductURLKey(rawURL);
    if (!urlKey || targetProfile.targetProtectedURLKeys.has(urlKey) || targetProfile.groupProtectedURLKeys.has(urlKey)) {
      return false;
    }
    const recordedTypes = nonProductTypesByURL.get(urlKey);
    if (!recordedTypes || recordedTypes.size === 0) return false;
    for (const typeName of recordedTypes) {
      if (targetProfile.targetTypeNames.has(typeName)) return false;
    }
    return true;
  }

  function offerMatchesTargetEntity(
    offer,
    targetEntity,
    groupNode,
    checkRefs,
    currentCanonicalURL,
    groupIndex,
  ) {
    if (!hasItemOfferedConstraint(offer)) {
      return true;
    }
    const targetProfile = groupIndex.targetProfileOf(targetEntity);
    const {
      targetId,
      groupId,
      targetTypeNames,
      targetRawFragment,
      groupRawFragment,
      protectedTargetIds,
      targetOwnURLKeys,
      groupOwnURLKeys,
      targetBareURLKeys,
      groupBareURLKeys,
      targetOwnPageURLKeys,
      groupOwnPageURLKeys,
      targetBarePageURLKeys,
      groupBarePageURLKeys,
      targetProtectedURLKeys,
      groupProtectedURLKeys,
      targetProfileTruncated,
      groupProfileTruncated,
    } = targetProfile;
    const isCompatibleOfferedType = (rawType) => {
      const parsed = parseDeclaredSchemaTypeNames(rawType);
      if (!parsed.hasDeclaration) return true;
      if (parsed.isMalformed) return false;
      return isProductLikeSchemaType(parsed.names) || parsed.names.some((name) => targetTypeNames.has(name.toLowerCase()));
    };
    const hasIncompatibleType = (recordedTypes) => {
      if (!recordedTypes || recordedTypes.size === 0) return false;
      for (const typeName of recordedTypes) {
        if (targetTypeNames.has(typeName)) return false;
      }
      return true;
    };
    const isRecordedNonProductId = (rawId) => {
      if (!rawId || !groupIndex.nonProductTypesById) return false;
      const exactId = canonicalSchemaId(rawId, document.baseURI);
      if (!exactId || protectedTargetIds.has(exactId) || groupIndex.entityById.has(exactId)) {
        return false;
      }
      return hasIncompatibleType(groupIndex.nonProductTypesById.get(exactId));
    };
    const isRecordedNonProductURL = (rawURL) =>
      isRecordedNonProductURLForProfile(rawURL, groupIndex.nonProductTypesByURL, targetProfile);
    const groupURLMatchesCheckRefs = (rawGroupCandidateURL) => {
      const candidateCanonical = rawGroupCandidateURL ? canonicalizeProductURL(rawGroupCandidateURL) : null;
      return Boolean(
        candidateCanonical &&
        isAllowedPageProductURL(candidateCanonical, location.href) &&
        !hasProductReferenceConflict(candidateCanonical, checkRefs, currentCanonicalURL) &&
        (checkRefs.length === 0 || checkRefs.some((ref) => isEligibleOfferURL(candidateCanonical, ref) && !addsMissingVariantParam(candidateCanonical, ref))),
      );
    };
    const isMalformedItemObject = (candidate) => {
      if (!candidate || typeof candidate !== "object" || Array.isArray(candidate)) return true;
      if ("@set" in candidate || "@list" in candidate || "@graph" in candidate || "@value" in candidate) {
        return true;
      }
      if ("@id" in candidate && candidate["@id"] !== undefined) {
        if (!isValidSchemaId(candidate["@id"], document.baseURI)) {
          return true;
        }
      }
      return false;
    };
    const itemMatches = (rawItem) => {
      if (!rawItem || Array.isArray(rawItem)) return false;
      if (typeof rawItem === "string" && !isValidSchemaId(rawItem, document.baseURI)) return false;
      if (typeof rawItem === "object" && isMalformedItemObject(rawItem)) return false;
      const rawIdStr = typeof rawItem === "string"
        ? rawItem
        : (typeof rawItem === "object" && typeof rawItem["@id"] === "string" ? rawItem["@id"] : "");
      const rawItemId = rawIdStr ? canonicalSchemaId(rawIdStr, document.baseURI) : null;
      if (rawIdStr && isRecordedNonProductId(rawIdStr)) {
        return false;
      }
      if (rawItemId && groupIndex.rejectedProductIds?.has(rawItemId)) {
        return false;
      }
      if (
        rawItemId &&
        rawItemId !== targetId &&
        rawItemId !== groupId &&
        groupIndex.excludedProductIds?.has(rawItemId) &&
        !groupIndex.entityById.has(rawItemId)
      ) {
        return false;
      }
      const isHashRouteId = rawIdStr.startsWith("#/") || rawIdStr.startsWith("#!/");
      const rawIdWebURL = rawIdStr && (!rawIdStr.startsWith("#") || isHashRouteId) && !rawIdStr.startsWith("_:")
        ? extractSchemaURL(rawIdStr)
        : null;
      const rawIdURLKey = rawIdWebURL ? semanticProductURLKey(rawIdWebURL) : null;
      const rawIdFragment = nonRouteFragmentOf(rawIdWebURL);
      const rawIdFullURLKey = rawIdURLKey ? `${rawIdURLKey}::${rawIdFragment}` : null;
      const isKnownOtherEntityId = Boolean(
        rawItemId &&
        rawItemId !== targetId &&
        rawItemId !== groupId &&
        ((groupIndex.variantIdCounts.get(rawItemId) ?? 0) > 0 || groupIndex.entityById.has(rawItemId)),
      );
      const targetsGroupById = Boolean(rawItemId && groupId && rawItemId === groupId);
      if (rawIdWebURL && !targetsGroupById && (!targetId || rawItemId !== targetId) && isRecordedNonProductURL(rawIdWebURL)) {
        return false;
      }
      const targetsGroupByURL = Boolean(
        rawIdFullURLKey &&
        groupOwnURLKeys.has(rawIdFullURLKey) &&
        groupURLMatchesCheckRefs(rawIdWebURL) &&
        !isKnownOtherEntityId,
      );
      const targetsGroup = targetsGroupById || targetsGroupByURL;
      const targetsTargetByURL = Boolean(
        rawIdFullURLKey &&
        targetOwnURLKeys.has(rawIdFullURLKey) &&
        !isKnownOtherEntityId,
      );
      const targetsTargetPageByURL = Boolean(
        rawIdFullURLKey &&
        targetOwnPageURLKeys.has(rawIdFullURLKey) &&
        !isKnownOtherEntityId,
      );
      const rawIdParsed = rawIdWebURL ? parseURL(canonicalizeProductURL(rawIdWebURL) ?? rawIdWebURL) : null;
      const canConfirmGroupByURLUnderTruncation = Boolean(
        !groupId &&
        !targetProfileTruncated &&
        !groupProfileTruncated &&
        !targetsTargetByURL &&
        !targetsTargetPageByURL &&
        (!targetId || !hasAnyVariantParam(rawIdParsed)),
      );
      const isUniqueTargetId = Boolean(
        rawItemId &&
        targetId &&
        rawItemId === targetId &&
        (groupIndex.variantIdCounts.get(targetId) ?? 0) <= 1,
      );
      let item = null;
      if (typeof rawItem === "string") {
        if (
          targetsGroup &&
          (!groupIndex.nonProductScanTruncated || targetsGroupById || canConfirmGroupByURLUnderTruncation)
        ) {
          return true;
        }
        const referenced = !isUniqueTargetId && rawItemId ? (groupIndex.entityById.get(rawItemId) ?? null) : null;
        item = referenced || (rawItemId ? { "@id": rawItemId } : null);
      } else if (typeof rawItem === "object") {
        if (rawItem["@type"] !== undefined && !isCompatibleOfferedType(rawItem["@type"])) {
          return false;
        }
        if (
          targetsGroup &&
          (!groupIndex.nonProductScanTruncated || targetsGroupById || canConfirmGroupByURLUnderTruncation) &&
          isSchemaStubObject(rawItem)
        ) {
          return true;
        }
        const referenced = !targetsGroup && !isUniqueTargetId && rawItemId ? (groupIndex.entityById.get(rawItemId) ?? null) : null;
        item = referenced && referenced !== rawItem
          ? mergeSchemaNode(referenced, rawItem, { preferOverride: true })
          : rawItem;
      } else {
        return false;
      }
      if (isMalformedItemObject(item) || Object.keys(item).length === 0) return false;
      if (item["@type"] !== undefined && !isCompatibleOfferedType(item["@type"])) return false;
      const itemId = typeof item["@id"] === "string" ? canonicalSchemaId(item["@id"], document.baseURI) : null;
      if (itemId && groupIndex.rejectedProductIds?.has(itemId)) {
        return false;
      }
      if (itemId && !targetsGroup && !targetsTargetByURL) {
        if (targetId && itemId !== targetId) return false;
        const totalForId = groupIndex.variantIdCounts.get(itemId) ?? 0;
        const selfCount = targetId === itemId ? 1 : 0;
        if (totalForId > selfCount) return false;
        if (!targetId && rawIdFragment && rawIdFragment !== targetRawFragment && rawIdFragment !== groupRawFragment) {
          return false;
        }
      }
      let matchedTargetIdentifier = false;
      for (const field of PRODUCT_IDENTIFIER_FIELDS) {
        const itemVal = normalizedSchemaIdValue(item[field]);
        if (!itemVal) continue;
        if (targetsGroup && itemVal === normalizedSchemaIdValue(groupNode?.[field])) {
          matchedTargetIdentifier = true;
          continue;
        }
        const targetVal = normalizedSchemaIdValue(targetEntity?.[field]);
        if (targetVal) {
          if (itemVal !== targetVal) return false;
          matchedTargetIdentifier = true;
        } else if ((groupIndex.variantIdentifierCounts.get(field)?.get(itemVal) ?? 0) > 0) {
          return false;
        }
      }
      let itemURLTruncated = false;
      let itemURLInvalid = false;
      let hasAllowedUnaddressedPage = false;
      const itemURLBudget = { count: 0, limit: 4096 };
      const onItemURLTruncate = () => {
        itemURLTruncated = true;
      };
      const onItemURLInvalid = () => {
        itemURLInvalid = true;
      };
      const itemOwnURLs = extractAllSchemaURLs(item.url, {
        budget: itemURLBudget,
        onTruncate: onItemURLTruncate,
        onInvalid: onItemURLInvalid,
      });
      const itemPageURLs = extractAllSchemaURLs(item.mainEntityOfPage, {
        budget: itemURLBudget,
        onTruncate: onItemURLTruncate,
        onInvalid: onItemURLInvalid,
        allowUnaddressedPageObject: true,
        onUnaddressedPage: () => {
          hasAllowedUnaddressedPage = true;
        },
      });
      if (itemURLTruncated || itemURLInvalid) return false;
      const itemURLs = [];
      const seenItemURLs = new Set();
      const pushItemURL = (rawURL) => {
        if (!rawURL || seenItemURLs.has(rawURL)) return;
        seenItemURLs.add(rawURL);
        itemURLs.push(rawURL);
      };
      for (const rawDeclaredURL of itemOwnURLs) pushItemURL(rawDeclaredURL);
      for (const rawDeclaredURL of itemPageURLs) pushItemURL(rawDeclaredURL);
      if (
        rawIdStr &&
        (!rawIdStr.startsWith("#") || isHashRouteId) &&
        !rawIdStr.startsWith("_:") &&
        !targetsGroup &&
        (!targetId || itemId !== targetId)
      ) {
        pushItemURL(extractSchemaURL(rawIdStr));
      }
      for (const rawURL of itemURLs) {
        if (isRecordedNonProductURL(rawURL)) return false;
        if (!isAllowedPageProductURL(rawURL, location.href)) return false;
        if (hasProductReferenceConflict(rawURL, checkRefs, currentCanonicalURL)) return false;
        const itemURLKey = semanticProductURLKey(rawURL);
        const itemFullURLKey = itemURLKey ? `${itemURLKey}::${nonRouteFragmentOf(rawURL)}` : null;
        if (
          itemFullURLKey &&
          !groupOwnURLKeys.has(itemFullURLKey) &&
          !targetOwnURLKeys.has(itemFullURLKey) &&
          (
            (groupIndex.variantUrlCounts.get(itemFullURLKey) ?? 0) > 0 ||
            (
              !groupOwnPageURLKeys.has(itemFullURLKey) &&
              !targetOwnPageURLKeys.has(itemFullURLKey) &&
              (groupIndex.variantPageUrlCounts.get(itemFullURLKey) ?? 0) > 0
            )
          )
        ) {
          return false;
        }
        if (
          itemURLKey &&
          !groupBareURLKeys.has(itemURLKey) &&
          !targetBareURLKeys.has(itemURLKey) &&
          (
            (groupIndex.variantBareUrlCounts.get(itemURLKey) ?? 0) > 0 ||
            (
              !groupBarePageURLKeys.has(itemURLKey) &&
              !targetBarePageURLKeys.has(itemURLKey) &&
              (groupIndex.variantBarePageUrlCounts.get(itemURLKey) ?? 0) > 0
            )
          )
        ) {
          return false;
        }
        if (
          checkRefs.length > 0 &&
          !checkRefs.some((ref) => isEligibleOfferURL(rawURL, ref) && !addsMissingVariantParam(rawURL, ref))
        ) {
          return false;
        }
      }
      const hasCompatibleExplicitType = Boolean(
        item["@type"] !== undefined &&
        item["@type"] !== null &&
        isCompatibleOfferedType(item["@type"]),
      );
      if (
        !targetsGroup &&
        !itemId &&
        itemURLs.length === 0 &&
        !matchedTargetIdentifier &&
        !hasCompatibleExplicitType &&
        !hasAllowedUnaddressedPage
      ) {
        return false;
      }
      if (groupIndex.nonProductScanTruncated) {
        const isConfirmedTargetURL = (rawURL, includePageURLs = false) => {
          const urlKey = nonProductURLKey(rawURL);
          if (!urlKey) return false;
          if (
            targetOwnURLKeys.has(urlKey) ||
            groupOwnURLKeys.has(urlKey) ||
            (includePageURLs && (targetOwnPageURLKeys.has(urlKey) || groupOwnPageURLKeys.has(urlKey)))
          ) {
            return true;
          }
          const hasDeclaredURLKeys =
            targetOwnURLKeys.size > 0 ||
            groupOwnURLKeys.size > 0 ||
            (includePageURLs && (targetOwnPageURLKeys.size > 0 || groupOwnPageURLKeys.size > 0));
          if (hasDeclaredURLKeys) {
            return false;
          }
          if (nonRouteFragmentOf(rawURL)) return false;
          const rawParsed = parseURL(canonicalizeProductURL(rawURL) ?? rawURL);
          return Boolean(
            rawParsed &&
            checkRefs.some((ref) => {
              const refParsed = parseURL(ref);
              return refParsed && areEquivalentProductURLs(rawParsed, refParsed);
            }),
          );
        };
        const allOwnURLsConfirmed = itemOwnURLs.length > 0 && itemOwnURLs.every((rawURL) => isConfirmedTargetURL(rawURL, false));
        if (itemOwnURLs.length > 0 && !allOwnURLsConfirmed) return false;
        if (itemPageURLs.length > 0 && !itemPageURLs.every((rawURL) => isConfirmedTargetURL(rawURL, true))) return false;
        const confirmedByTargetId = Boolean(targetId && itemId === targetId);
        const confirmedByGroupId = Boolean(groupId && itemId === groupId);
        const confirmedByGroupURLId = Boolean(canConfirmGroupByURLUnderTruncation && targetsGroupByURL);
        const positivelyConfirmed = itemId
          ? Boolean(confirmedByTargetId || confirmedByGroupId || confirmedByGroupURLId)
          : Boolean(matchedTargetIdentifier || allOwnURLsConfirmed || hasCompatibleExplicitType);
        if (!positivelyConfirmed) return false;
      }
      return true;
    };
    const constraints = [
      ...(offer.__itemOfferedConstraints ?? []),
      ...(hasOwnItemOfferedValue(offer) ? [offer.itemOffered] : []),
    ];
    return constraints.every((constraint) => {
      const items = Array.isArray(constraint) ? constraint : [constraint];
      return items.some(itemMatches);
    });
  }

  function normalizeJsonLdProductNode(
    node,
    currentCanonicalURL,
    pageAliasURL = null,
    {
      inheritedPageURL = null,
      isPrimaryMainEntity = false,
      hasExplicitPageCanonical = false,
      productNodesById = null,
      offerNodesById = null,
      foreignEntityIds = null,
      rejectedProductIds = null,
      excludedProductIds = null,
      nonProductTypesById = null,
      nonProductTypesByURL = null,
      primaryEntityPageById = null,
      ownershipScanTruncated = false,
      nonProductScanTruncated = false,
    } = {},
  ) {
    if (!node || typeof node !== "object") return null;
    const selectEntityIdentityURL = (rawValue, refs, { allowUnaddressedPageObject = false } = {}) => {
      let hasInvalid = false;
      let hasTruncated = false;
      const extracted = extractAllSchemaURLs(rawValue, {
        budget: { count: 0, limit: 65536 },
        allowUnaddressedPageObject,
        onInvalid: () => {
          hasInvalid = true;
        },
        onTruncate: () => {
          hasTruncated = true;
        },
      });
      if (hasInvalid || hasTruncated) {
        return {
          urls: [],
          hasInvalid,
          hasTruncated,
          hasInvalidOrTruncated: true,
          hasDisallowedURL: false,
          hasConflictURL: false,
          hasListingConflictURL: false,
          hasVariantConflictURL: false,
          selectedRaw: null,
          selectedCanonical: null,
        };
      }
      const urls = [];
      const seenRaw = new Set();
      for (const raw of extracted) {
        if (!raw || seenRaw.has(raw)) continue;
        seenRaw.add(raw);
        urls.push(raw);
      }
      if (urls.length === 0) {
        return {
          urls: [],
          hasInvalid: false,
          hasTruncated: false,
          hasInvalidOrTruncated: false,
          hasDisallowedURL: false,
          hasConflictURL: false,
          hasListingConflictURL: false,
          hasVariantConflictURL: false,
          selectedRaw: null,
          selectedCanonical: null,
        };
      }
      const refList = (refs ?? []).filter(Boolean);
      const currentRefParsed = currentCanonicalURL ? parseURL(currentCanonicalURL) : null;
      const pageAliasRefParsed = pageAliasURL ? parseURL(pageAliasURL) : null;
      const refSpecs = refList.map((ref) => {
        const canonicalRef = canonicalizeProductURL(ref) ?? ref;
        const parsedRef = parseURL(canonicalRef);
        return {
          raw: ref,
          parsed: parsedRef,
          hasHash: Boolean(hashRouteOf(parsedRef)),
          isCurrentRef: Boolean(currentCanonicalURL && ref === currentCanonicalURL),
        };
      }).filter((spec) => spec.parsed);
      const validRefs = refSpecs.map((spec) => spec.raw);
      const parsedRefs = refSpecs.map((spec) => spec.parsed);
      const browserParsed = currentRefParsed;
      const activeBrowserHash = browserParsed ? hashRouteOf(browserParsed) : "";
      const targetVariants = new Map();
      for (const refParsed of parsedRefs) {
        for (const [key, values] of paramValueMap(refParsed, { onlyVariants: true, sortValues: false }).entries()) {
          if (!targetVariants.has(key)) targetVariants.set(key, values);
        }
      }
      const browserNonVariants = paramValueMap(browserParsed, { excludeVariants: true, sortValues: false, caseSensitiveKeys: true });
      const pageParsed = parseURL(location.href);
      const isAllowedParsed = (candidateParsed) => Boolean(
        candidateParsed &&
        pageParsed &&
        isWebAddress(candidateParsed.href) &&
        isWebAddress(pageParsed.href) &&
        (pageParsed.protocol !== "https:" || candidateParsed.protocol === "https:") &&
        candidateParsed.origin === pageParsed.origin,
      );

      let hasDisallowedURL = false;
      let hasConflictURL = false;
      let hasListingConflictURL = false;
      let hasVariantConflictURL = false;
      let firstAllowed = null;
      let bestChoice = null;
      const seenRouteKeys = new Set();

      for (let index = 0; index < urls.length; index += 1) {
        const raw = urls[index];
        const rawParsed = parseURL(raw, document.baseURI);
        if (!isAllowedParsed(rawParsed)) {
          hasDisallowedURL = true;
          continue;
        }
        const canonical = canonicalizeProductURL(raw);
        const candidateParsed = canonical === raw
          ? rawParsed
          : (canonical ? parseURL(canonical) : rawParsed);
        if (!candidateParsed) {
          hasDisallowedURL = true;
          continue;
        }
        const resolvedCanonical = canonical ?? candidateParsed.href;
        if (!firstAllowed) {
          firstAllowed = { raw, canonical: resolvedCanonical };
        }
        const routeKey = `${candidateParsed.origin}\0${candidateParsed.pathname}\0${candidateParsed.search}\0${hashRouteOf(candidateParsed)}`;
        if (seenRouteKeys.has(routeKey)) {
          continue;
        }
        seenRouteKeys.add(routeKey);

        let urlConflicts = false;
        let isEligible = false;
        if (refSpecs.length > 0) {
          for (const spec of refSpecs) {
            const rel = classifyParsedProductURLRelation(candidateParsed, spec.parsed, resolvedCanonical);
            if (!rel || !rel.sameOrigin) continue;
            const fatalHashConflict = rel.hashRelation === "conflict" && (spec.isCurrentRef || spec.hasHash);
            if (
              rel.queryConflict ||
              rel.identityKeyMismatch ||
              rel.variantRelation === "conflict" ||
              fatalHashConflict
            ) {
              urlConflicts = true;
              hasConflictURL = true;
            }
            if (isEligibleOfferURLRelation(rel)) {
              isEligible = true;
            }
          }
          if (currentRefParsed) {
            const curRel = classifyParsedProductURLRelation(candidateParsed, currentRefParsed, resolvedCanonical);
            if (curRel) {
              if (isConflictingSameOriginListing(curRel)) hasListingConflictURL = true;
              if (curRel.sameOrigin && curRel.variantRelation === "conflict") hasVariantConflictURL = true;
            }
          }
          if (pageAliasRefParsed && (!currentCanonicalURL || pageAliasURL !== currentCanonicalURL)) {
            const aliasRel = classifyParsedProductURLRelation(candidateParsed, pageAliasRefParsed, resolvedCanonical);
            if (aliasRel && aliasRel.sameOrigin && aliasRel.variantRelation === "conflict") {
              hasVariantConflictURL = true;
            }
          }
        }

        const alreadyOptimal = Boolean(
          bestChoice && bestChoice.eligibleRank === 0 && bestChoice.tier === 5 && bestChoice.refIndex === 0,
        );
        if (urlConflicts || refSpecs.length === 0 || alreadyOptimal) {
          continue;
        }

        const score = scoreCandidateURLAgainstRefs(
          resolvedCanonical,
          validRefs,
          parsedRefs,
          targetVariants,
          browserNonVariants,
          activeBrowserHash,
          { maxTier: 5, candidateParsed },
        );
        const entry = {
          raw,
          canonical: resolvedCanonical,
          eligibleRank: isEligible ? 0 : 1,
          tier: score?.tier ?? 0,
          matchedVariantKeys: score?.matchedVariantKeys ?? 0,
          matchedBrowserNonVariants: score?.matchedBrowserNonVariants ?? 0,
          matchedBrowserHash: score?.matchedBrowserHash ?? false,
          sourceRank: isEligible ? 0 : 1,
          refIndex: score?.refIndex ?? validRefs.length,
          index,
        };
        const isBetterChoice = !bestChoice || (
          entry.eligibleRank !== bestChoice.eligibleRank
            ? entry.eligibleRank < bestChoice.eligibleRank
            : (entry.tier > 0 && bestChoice.tier > 0
              ? compareURLMatchScores(entry, bestChoice) < 0
              : entry.tier > bestChoice.tier)
        );
        if (isBetterChoice) {
          bestChoice = entry;
        }
      }
      const chosen = bestChoice ?? firstAllowed ?? { raw: urls[0], canonical: canonicalizeProductURL(urls[0]) };
      return {
        urls,
        hasInvalid: false,
        hasTruncated: false,
        hasInvalidOrTruncated: false,
        hasDisallowedURL,
        hasConflictURL,
        hasListingConflictURL,
        hasVariantConflictURL,
        selectedRaw: chosen.raw,
        selectedCanonical: chosen.canonical,
      };
    };
    const groupIdentityRefs = [currentCanonicalURL, pageAliasURL].filter(Boolean);
    const groupExplicitMeta = selectEntityIdentityURL(node.url, groupIdentityRefs);
    const groupPageMeta = selectEntityIdentityURL(node.mainEntityOfPage, groupIdentityRefs, { allowUnaddressedPageObject: true });
    if (
      groupExplicitMeta.hasInvalidOrTruncated ||
      groupPageMeta.hasInvalidOrTruncated ||
      groupExplicitMeta.hasDisallowedURL ||
      groupPageMeta.hasDisallowedURL
    ) {
      return null;
    }
    const explicitGroupURL = groupExplicitMeta.selectedRaw;
    const groupPageURL = groupPageMeta.selectedRaw ?? inheritedPageURL;
    const explicitGroupRel = explicitGroupURL ? classifyProductURLRelation(explicitGroupURL, currentCanonicalURL) : null;
    const explicitGroupConflicts = Boolean(
      groupExplicitMeta.hasListingConflictURL ||
      groupExplicitMeta.hasVariantConflictURL ||
      (
        explicitGroupRel &&
        explicitGroupRel.sameOrigin &&
        (isConflictingSameOriginListing(explicitGroupRel) || explicitGroupRel.variantRelation === "conflict")
      ),
    );
    const groupPageRel = groupPageURL ? classifyProductURLRelation(groupPageURL, currentCanonicalURL) : null;
    const groupPageConflicts = Boolean(
      groupPageMeta.hasListingConflictURL ||
      groupPageMeta.hasVariantConflictURL ||
      (
        groupPageRel &&
        groupPageRel.sameOrigin &&
        (isConflictingSameOriginListing(groupPageRel) || groupPageRel.variantRelation === "conflict")
      ),
    );

    const rawVariants = Array.isArray(node.hasVariant)
      ? node.hasVariant
      : (node.hasVariant && typeof node.hasVariant === "object"
        ? [node.hasVariant]
        : (typeof node.hasVariant === "string" ? [node.hasVariant] : []));
    const selfNodeId = typeof node["@id"] === "string" ? canonicalSchemaId(node["@id"], document.baseURI) : null;
    const seenVariantIds = new Set(selfNodeId ? [selfNodeId] : []);
    const activeVariantIdRefs = pageAliasURL ? [currentCanonicalURL, pageAliasURL] : (currentCanonicalURL ? [currentCanonicalURL] : []);
    const isAllowedVariantById = (candidate, refId) => {
      if (!candidate || typeof candidate !== "object" || candidate === node) return false;
      const effectiveId = refId ?? (typeof candidate["@id"] === "string" ? canonicalSchemaId(candidate["@id"], document.baseURI) : null);
      const isPrimaryOwned = Boolean(effectiveId && primaryEntityPageById?.has(effectiveId));
      const mustVerifyOwnURL = Boolean(
        effectiveId &&
        !isPrimaryOwned &&
        (foreignEntityIds?.has(effectiveId) || ownershipScanTruncated || nonProductScanTruncated),
      );
      if (!mustVerifyOwnURL) return true;
      const ownExplicitMeta = selectEntityIdentityURL(candidate.url, activeVariantIdRefs);
      const ownMepMeta = selectEntityIdentityURL(candidate.mainEntityOfPage, activeVariantIdRefs, { allowUnaddressedPageObject: true });
      if (
        ownExplicitMeta.hasInvalidOrTruncated ||
        ownMepMeta.hasInvalidOrTruncated ||
        ownExplicitMeta.hasDisallowedURL ||
        ownMepMeta.hasDisallowedURL ||
        ownExplicitMeta.hasConflictURL ||
        ownMepMeta.hasConflictURL
      ) {
        return false;
      }
      const ownURLs = [ownExplicitMeta.selectedRaw, ownMepMeta.selectedRaw].filter(Boolean);
      if (ownURLs.length === 0 || activeVariantIdRefs.length === 0) return false;
      return ownURLs.every((ownRaw) =>
        isAllowedPageProductURL(ownRaw, location.href) &&
        !hasProductReferenceConflict(ownRaw, activeVariantIdRefs, currentCanonicalURL) &&
        activeVariantIdRefs.some((ref) => {
          const refParsed = parseURL(ref);
          return isEligibleOfferURL(ownRaw, ref) && (!hasAnyVariantParam(refParsed) || matchingVariantParam(ownRaw, ref));
        }),
      );
    };
    const isCompatibleVariantType = (rawType) => {
      const parsed = parseDeclaredSchemaTypeNames(rawType);
      if (!parsed.hasDeclaration) return true;
      if (parsed.isMalformed) return false;
      return isProductLikeSchemaType(parsed.names);
    };
    const isRecordedNonProductVariantId = (refId) => {
      if (!refId || !nonProductTypesById || productNodesById?.has(refId)) return false;
      const recordedTypes = nonProductTypesById.get(refId);
      return Boolean(recordedTypes && recordedTypes.size > 0);
    };
    const variants = [];
    const validateIntermediateGroupIdentity = (container) => {
      const explicitMeta = selectEntityIdentityURL(container.url, activeVariantIdRefs);
      const mepMeta = selectEntityIdentityURL(container.mainEntityOfPage, activeVariantIdRefs, { allowUnaddressedPageObject: true });
      if (
        explicitMeta.hasInvalidOrTruncated ||
        mepMeta.hasInvalidOrTruncated ||
        explicitMeta.hasDisallowedURL ||
        mepMeta.hasDisallowedURL ||
        explicitMeta.hasConflictURL ||
        mepMeta.hasConflictURL
      ) {
        return false;
      }
      if (
        mepMeta.urls.length > 0 &&
        (!mepMeta.selectedRaw || !activeVariantIdRefs.some((ref) => isEligibleOfferURL(mepMeta.selectedRaw, ref)))
      ) {
        return false;
      }
      if (
        explicitMeta.urls.length > 0 &&
        activeVariantIdRefs.length > 0 &&
        (!explicitMeta.selectedRaw || !activeVariantIdRefs.some((ref) => isEligibleOfferURL(explicitMeta.selectedRaw, ref)))
      ) {
        return false;
      }
      return true;
    };
    const buildInheritedVariantMeta = (container, parentMeta) => {
      const nextBrand = container.brand ?? parentMeta?.brand;
      const nextManufacturer = container.manufacturer ?? parentMeta?.manufacturer;
      const nextImage = container.image ?? parentMeta?.image;
      const nextDescription = container.description ?? parentMeta?.description;
      const nextOffers = hasDeclaredOfferEntries(container.offers) ? container.offers : parentMeta?.offers;
      if (
        nextBrand === undefined &&
        nextManufacturer === undefined &&
        nextImage === undefined &&
        nextDescription === undefined &&
        nextOffers === undefined
      ) {
        return null;
      }
      return {
        brand: nextBrand,
        manufacturer: nextManufacturer,
        image: nextImage,
        description: nextDescription,
        offers: nextOffers,
      };
    };
    const applyInheritedVariantMeta = (leaf, inheritedMeta) => {
      if (!inheritedMeta) return leaf;
      const needBrand = leaf.brand === undefined && inheritedMeta.brand !== undefined;
      const needManufacturer = leaf.manufacturer === undefined && inheritedMeta.manufacturer !== undefined;
      const needImage = leaf.image === undefined && inheritedMeta.image !== undefined;
      const needDescription = leaf.description === undefined && inheritedMeta.description !== undefined;
      const needOffers = !hasDeclaredOfferEntries(leaf.offers) && inheritedMeta.offers !== undefined;
      if (!needBrand && !needManufacturer && !needImage && !needDescription && !needOffers) {
        return leaf;
      }
      const next = { ...leaf };
      if (needBrand) next.brand = inheritedMeta.brand;
      if (needManufacturer) next.manufacturer = inheritedMeta.manufacturer;
      if (needImage) next.image = inheritedMeta.image;
      if (needDescription) next.description = inheritedMeta.description;
      if (needOffers) next.offers = inheritedMeta.offers;
      return next;
    };
    const collectNormalizedVariants = (rawList, depth = 0, seenContainers = new Set(), inheritedMeta = null) => {
      if (!rawList || depth > 8 || variants.length >= 4096) return;
      const entries = Array.isArray(rawList) ? rawList : [rawList];
      for (const rawEach of entries) {
        if (variants.length >= 4096) return;
        if (Array.isArray(rawEach)) {
          collectNormalizedVariants(rawEach, depth + 1, seenContainers, inheritedMeta);
          continue;
        }
        let resolved = null;
        let effectiveRefId = null;
        if (typeof rawEach === "string") {
          const refId = canonicalSchemaId(rawEach, document.baseURI);
          effectiveRefId = refId;
          if (refId && !seenVariantIds.has(refId)) {
            seenVariantIds.add(refId);
            if (!rejectedProductIds?.has(refId)) {
              resolved = productNodesById?.get(refId) ?? null;
            }
          }
        } else if (rawEach && typeof rawEach === "object") {
          const rawTypeParsed = parseDeclaredSchemaTypeNames(rawEach["@type"]);
          if (rawTypeParsed.hasDeclaration && !isCompatibleVariantType(rawEach["@type"])) {
            continue;
          }
          const hasInlineFields = Object.entries(rawEach).some(
            ([key, val]) => hasSubstantiveProductField(key, val, offerNodesById),
          );
          const hasNestedVariants = Boolean(
            rawEach.hasVariant &&
            (typeof rawEach.hasVariant === "object" || typeof rawEach.hasVariant === "string"),
          );
          const refId = typeof rawEach["@id"] === "string" ? canonicalSchemaId(rawEach["@id"], document.baseURI) : null;
          if (refId && rejectedProductIds?.has(refId)) {
            seenVariantIds.add(refId);
            continue;
          }
          if (refId && rawTypeParsed.names.length === 0 && isRecordedNonProductVariantId(refId)) {
            continue;
          }
          effectiveRefId = refId;
          const referenced = refId && !seenVariantIds.has(refId)
            ? (productNodesById?.get(refId) ?? null)
            : null;
          if (refId) seenVariantIds.add(refId);
          if (referenced && referenced !== node) {
            resolved = hasInlineFields || hasNestedVariants
              ? mergeSchemaNode(referenced, rawEach, { preferOverride: true, offerNodesById })
              : referenced;
          } else if (hasInlineFields || hasNestedVariants) {
            resolved = rawEach;
          }
        }
        if (
          resolved &&
          !(effectiveRefId && rejectedProductIds?.has(effectiveRefId)) &&
          isCompatibleVariantType(resolved["@type"]) &&
          !(parseDeclaredSchemaTypeNames(resolved["@type"]).names.length === 0 && isRecordedNonProductVariantId(effectiveRefId)) &&
          isAllowedVariantById(resolved, effectiveRefId)
        ) {
          const resolvedHasNestedVariants = Boolean(
            resolved.hasVariant &&
            (typeof resolved.hasVariant === "object" || typeof resolved.hasVariant === "string"),
          );
          if (resolvedHasNestedVariants) {
            if (!seenContainers.has(resolved) && validateIntermediateGroupIdentity(resolved)) {
              seenContainers.add(resolved);
              collectNormalizedVariants(
                resolved.hasVariant,
                depth + 1,
                seenContainers,
                buildInheritedVariantMeta(resolved, inheritedMeta),
              );
            }
          } else {
            variants.push(applyInheritedVariantMeta(resolved, inheritedMeta));
          }
        }
      }
    };
    collectNormalizedVariants(rawVariants);
    let cachedGroupOfferIndex = null;
    const getGroupOfferIndex = () => {
      if (cachedGroupOfferIndex) return cachedGroupOfferIndex;
      const entityById = new Map(productNodesById ?? []);
      const variantIdCounts = new Map();
      const variantUrlCounts = new Map();
      const variantPageUrlCounts = new Map();
      const variantIdentifierCounts = new Map();
      const idByObject = new WeakMap();
      if (selfNodeId) {
        idByObject.set(node, selfNodeId);
        entityById.set(
          selfNodeId,
          mergeSchemaNode(entityById.get(selfNodeId), node, { preferOverride: true, offerNodesById }),
        );
      }
      const variantBareUrlCounts = new Map();
      const variantBarePageUrlCounts = new Map();
      const variantIndexBudget = { count: 0, limit: 16384 };
      let variantIndexTruncated = false;
      const onVariantIndexTruncate = () => {
        variantIndexTruncated = true;
      };
      const groupProfileBudget = { count: 0, limit: 16384 };
      let groupProfileTruncated = false;
      const onGroupProfileTruncate = () => {
        groupProfileTruncated = true;
      };
      let anyTargetProfileTruncated = false;
      for (const each of variants) {
        if (typeof each["@id"] === "string") {
          const eachId = canonicalSchemaId(each["@id"], document.baseURI);
          if (eachId) {
            idByObject.set(each, eachId);
            variantIdCounts.set(eachId, (variantIdCounts.get(eachId) ?? 0) + 1);
            entityById.set(
              eachId,
              mergeSchemaNode(entityById.get(eachId), each, { preferOverride: true, offerNodesById }),
            );
          }
        }
        const seenFullOwnURLKeys = new Set();
        const seenBareOwnURLKeys = new Set();
        for (const eachRawURL of extractAllSchemaURLs(each.url, { budget: variantIndexBudget, onTruncate: onVariantIndexTruncate })) {
          const eachURLKey = semanticProductURLKey(eachRawURL);
          if (!eachURLKey) continue;
          const fullKey = `${eachURLKey}::${nonRouteFragmentOf(eachRawURL)}`;
          if (!seenFullOwnURLKeys.has(fullKey)) {
            seenFullOwnURLKeys.add(fullKey);
            variantUrlCounts.set(fullKey, (variantUrlCounts.get(fullKey) ?? 0) + 1);
          }
          if (!seenBareOwnURLKeys.has(eachURLKey)) {
            seenBareOwnURLKeys.add(eachURLKey);
            variantBareUrlCounts.set(eachURLKey, (variantBareUrlCounts.get(eachURLKey) ?? 0) + 1);
          }
        }
        const seenFullPageURLKeys = new Set();
        const seenBarePageURLKeys = new Set();
        for (const eachRawPageURL of extractAllSchemaURLs(each.mainEntityOfPage, { budget: variantIndexBudget, onTruncate: onVariantIndexTruncate })) {
          const eachPageURLKey = semanticProductURLKey(eachRawPageURL);
          if (!eachPageURLKey) continue;
          const fullPageKey = `${eachPageURLKey}::${nonRouteFragmentOf(eachRawPageURL)}`;
          if (!seenFullPageURLKeys.has(fullPageKey)) {
            seenFullPageURLKeys.add(fullPageKey);
            variantPageUrlCounts.set(fullPageKey, (variantPageUrlCounts.get(fullPageKey) ?? 0) + 1);
          }
          if (!seenBarePageURLKeys.has(eachPageURLKey)) {
            seenBarePageURLKeys.add(eachPageURLKey);
            variantBarePageUrlCounts.set(eachPageURLKey, (variantBarePageUrlCounts.get(eachPageURLKey) ?? 0) + 1);
          }
        }
        for (const field of PRODUCT_IDENTIFIER_FIELDS) {
          const val = normalizedSchemaIdValue(each[field]);
          if (!val) continue;
          let fieldCounts = variantIdentifierCounts.get(field);
          if (!fieldCounts) {
            fieldCounts = new Map();
            variantIdentifierCounts.set(field, fieldCounts);
          }
          fieldCounts.set(val, (fieldCounts.get(val) ?? 0) + 1);
        }
      }
      const idOf = (obj) => {
        if (!obj || typeof obj !== "object") return null;
        if (idByObject.has(obj)) return idByObject.get(obj);
        const id = typeof obj["@id"] === "string" ? canonicalSchemaId(obj["@id"], document.baseURI) : null;
        idByObject.set(obj, id);
        return id;
      };
      const emptyKeySet = new Set();
      const collectEntityURLKeys = (rawValue, fullSet, bareSet, protectedSet, budget, onTruncate) => {
        for (const resolvedURL of extractAllSchemaURLs(rawValue, { budget, onTruncate })) {
          const semKey = semanticProductURLKey(resolvedURL);
          if (!semKey) continue;
          const fullKey = `${semKey}::${nonRouteFragmentOf(resolvedURL)}`;
          fullSet.add(fullKey);
          bareSet.add(semKey);
          protectedSet.add(fullKey);
        }
      };
      const groupNodeId = idOf(node);
      const groupNodeTypeNames = schemaTypeNames(node?.["@type"]).map((name) => name.toLowerCase());
      const groupNodeRawFragment = nonRouteFragmentOf(extractSchemaURL(node?.url));
      const groupNodeOwnURLKeys = new Set();
      const groupNodeBareURLKeys = new Set();
      const groupNodeOwnPageURLKeys = new Set();
      const groupNodeBarePageURLKeys = new Set();
      const groupNodeProtectedURLKeys = new Set();
      if (node) {
        collectEntityURLKeys(node.url, groupNodeOwnURLKeys, groupNodeBareURLKeys, groupNodeProtectedURLKeys, groupProfileBudget, onGroupProfileTruncate);
        collectEntityURLKeys(node.mainEntityOfPage, groupNodeOwnPageURLKeys, groupNodeBarePageURLKeys, groupNodeProtectedURLKeys, groupProfileBudget, onGroupProfileTruncate);
      }
      const targetProfileByEntity = new WeakMap();
      const targetProfileOf = (targetEntity) => {
        if (targetEntity && typeof targetEntity === "object" && targetProfileByEntity.has(targetEntity)) {
          return targetProfileByEntity.get(targetEntity);
        }
        const isGroupSelf = !node || !targetEntity || targetEntity === node;
        const targetId = isGroupSelf ? groupNodeId : idOf(targetEntity);
        const groupId = isGroupSelf ? null : groupNodeId;
        const targetTypeNames = new Set([
          ...schemaTypeNames(targetEntity?.["@type"]),
          ...groupNodeTypeNames,
        ].map((name) => name.toLowerCase()));
        const targetRawFragment = isGroupSelf ? groupNodeRawFragment : nonRouteFragmentOf(extractSchemaURL(targetEntity?.url));
        const groupRawFragment = isGroupSelf ? "" : groupNodeRawFragment;
        const protectedTargetIds = new Set();
        if (targetId) protectedTargetIds.add(targetId);
        if (groupId) protectedTargetIds.add(groupId);
        let targetOwnURLKeys = groupNodeOwnURLKeys;
        let targetBareURLKeys = groupNodeBareURLKeys;
        let targetOwnPageURLKeys = groupNodeOwnPageURLKeys;
        let targetBarePageURLKeys = groupNodeBarePageURLKeys;
        let targetProtectedURLKeys = groupNodeProtectedURLKeys;
        let groupOwnURLKeys = emptyKeySet;
        let groupBareURLKeys = emptyKeySet;
        let groupOwnPageURLKeys = emptyKeySet;
        let groupBarePageURLKeys = emptyKeySet;
        let groupProtectedURLKeys = emptyKeySet;
        let targetProfileTruncated = groupProfileTruncated;
        if (!isGroupSelf) {
          targetOwnURLKeys = new Set();
          targetBareURLKeys = new Set();
          targetOwnPageURLKeys = new Set();
          targetBarePageURLKeys = new Set();
          targetProtectedURLKeys = new Set();
          targetProfileTruncated = false;
          const targetProfileBudget = { count: 0, limit: 16384 };
          const onTargetProfileTruncate = () => {
            targetProfileTruncated = true;
            anyTargetProfileTruncated = true;
          };
          collectEntityURLKeys(targetEntity.url, targetOwnURLKeys, targetBareURLKeys, targetProtectedURLKeys, targetProfileBudget, onTargetProfileTruncate);
          collectEntityURLKeys(targetEntity.mainEntityOfPage, targetOwnPageURLKeys, targetBarePageURLKeys, targetProtectedURLKeys, targetProfileBudget, onTargetProfileTruncate);
          groupOwnURLKeys = groupNodeOwnURLKeys;
          groupBareURLKeys = groupNodeBareURLKeys;
          groupOwnPageURLKeys = groupNodeOwnPageURLKeys;
          groupBarePageURLKeys = groupNodeBarePageURLKeys;
          groupProtectedURLKeys = groupNodeProtectedURLKeys;
        }
        const profile = {
          targetId,
          groupId,
          targetTypeNames,
          targetRawFragment,
          groupRawFragment,
          protectedTargetIds,
          targetOwnURLKeys,
          groupOwnURLKeys,
          targetBareURLKeys,
          groupBareURLKeys,
          targetOwnPageURLKeys,
          groupOwnPageURLKeys,
          targetBarePageURLKeys,
          groupBarePageURLKeys,
          targetProtectedURLKeys,
          groupProtectedURLKeys,
          targetProfileTruncated,
          groupProfileTruncated,
        };
        if (targetEntity && typeof targetEntity === "object") {
          targetProfileByEntity.set(targetEntity, profile);
        }
        return profile;
      };
      cachedGroupOfferIndex = {
        entityById,
        variantIdCounts,
        variantUrlCounts,
        variantBareUrlCounts,
        variantPageUrlCounts,
        variantBarePageUrlCounts,
        variantIdentifierCounts,
        rejectedProductIds,
        excludedProductIds,
        nonProductTypesById,
        nonProductTypesByURL,
        get urlIndexTruncated() {
          return variantIndexTruncated || groupProfileTruncated || anyTargetProfileTruncated;
        },
        get nonProductScanTruncated() {
          return nonProductScanTruncated || variantIndexTruncated || groupProfileTruncated || anyTargetProfileTruncated;
        },
        idOf,
        targetProfileOf,
      };
      return cachedGroupOfferIndex;
    };
    const isOfferOwnedByCandidateEntity = (
      rawOfferURLs,
      candidateEntity,
      { checkSiblingOwnership = variants.length > 1 } = {},
    ) => {
      if (!rawOfferURLs || rawOfferURLs.length === 0 || !candidateEntity) {
        return true;
      }
      const needsNonProductCheck = Boolean(nonProductTypesByURL && nonProductTypesByURL.size > 0) || Boolean(nonProductScanTruncated);
      if (!checkSiblingOwnership && !needsNonProductCheck) {
        return true;
      }
      const groupIndex = getGroupOfferIndex();
      const targetProfile = groupIndex.targetProfileOf(candidateEntity);
      for (const rawOfferURL of rawOfferURLs) {
        if (isRecordedNonProductURLForProfile(rawOfferURL, groupIndex.nonProductTypesByURL, targetProfile)) {
          return false;
        }
        const offerURLKey = semanticProductURLKey(rawOfferURL);
        const offerFullURLKey = offerURLKey ? `${offerURLKey}::${nonRouteFragmentOf(rawOfferURL)}` : null;
        if (
          groupIndex.nonProductScanTruncated &&
          nonRouteFragmentOf(rawOfferURL) &&
          (!offerFullURLKey ||
            (!targetProfile.targetProtectedURLKeys.has(offerFullURLKey) &&
              !targetProfile.groupProtectedURLKeys.has(offerFullURLKey)))
        ) {
          return false;
        }
        if (!checkSiblingOwnership) {
          continue;
        }
        if (
          groupIndex.urlIndexTruncated &&
          (!offerFullURLKey ||
            (!targetProfile.targetProtectedURLKeys.has(offerFullURLKey) &&
              !targetProfile.groupProtectedURLKeys.has(offerFullURLKey)))
        ) {
          return false;
        }
        if (
          offerFullURLKey &&
          !targetProfile.targetOwnURLKeys.has(offerFullURLKey) &&
          !targetProfile.groupOwnURLKeys.has(offerFullURLKey) &&
          (
            (groupIndex.variantUrlCounts.get(offerFullURLKey) ?? 0) > 0 ||
            (
              !targetProfile.targetOwnPageURLKeys.has(offerFullURLKey) &&
              !targetProfile.groupOwnPageURLKeys.has(offerFullURLKey) &&
              (groupIndex.variantPageUrlCounts.get(offerFullURLKey) ?? 0) > 0
            )
          )
        ) {
          return false;
        }
        if (
          offerURLKey &&
          !targetProfile.targetBareURLKeys.has(offerURLKey) &&
          !targetProfile.groupBareURLKeys.has(offerURLKey) &&
          (
            (groupIndex.variantBareUrlCounts.get(offerURLKey) ?? 0) > 0 ||
            (
              !targetProfile.targetBarePageURLKeys.has(offerURLKey) &&
              !targetProfile.groupBarePageURLKeys.has(offerURLKey) &&
              (groupIndex.variantBarePageUrlCounts.get(offerURLKey) ?? 0) > 0
            )
          )
        ) {
          return false;
        }
      }
      return true;
    };
    let variant = null;
    if (variants.length > 0) {
      const currentParsed = currentCanonicalURL ? parseURL(currentCanonicalURL) : null;
      let hasTargetVariantParam = hasAnyVariantParam(currentParsed);
      const variantRefs = currentCanonicalURL ? [currentCanonicalURL] : [];
      if (currentCanonicalURL) {
        for (const rawAlias of [
          pageAliasURL,
          explicitGroupConflicts ? null : explicitGroupURL,
          groupPageConflicts ? null : groupPageURL,
        ]) {
          if (!rawAlias || !isCanonicalReferenceURL(rawAlias, currentCanonicalURL)) continue;
          if (pageAliasURL && rawAlias !== pageAliasURL && hasProductReferenceConflict(rawAlias, [pageAliasURL], currentCanonicalURL)) {
            continue;
          }
          const resolvedAliasRef = applyBrowserVariantParams(canonicalizeProductURL(rawAlias), currentCanonicalURL);
          if (resolvedAliasRef && !variantRefs.includes(resolvedAliasRef)) {
            variantRefs.push(resolvedAliasRef);
          }
        }
      }
      const variantIdentityCache = new WeakMap();
      const getVariantIdentity = (each) => {
        if (variantIdentityCache.has(each)) return variantIdentityCache.get(each);
        const state = {
          explicitMeta: selectEntityIdentityURL(each.url, variantRefs),
          pageMeta: selectEntityIdentityURL(each.mainEntityOfPage, variantRefs, { allowUnaddressedPageObject: true }),
        };
        variantIdentityCache.set(each, state);
        return state;
      };
      const hasUsableVariantIdentity = (explicitMeta, pageMeta) => !(
        explicitMeta.hasInvalidOrTruncated ||
        pageMeta.hasInvalidOrTruncated ||
        explicitMeta.hasDisallowedURL ||
        pageMeta.hasDisallowedURL ||
        explicitMeta.hasConflictURL ||
        pageMeta.hasConflictURL
      );
      const resolveCandidateOffers = (each, explicitURL, pageIdentityURL) => {
        const hasDeclaredOffers = hasDeclaredOfferEntries(each.offers);
        const rawOfferList = resolveOfferReferences(each.offers, offerNodesById).filter((entry) => !isSchemaStubObject(entry));
        if (!rawOfferList.some(hasItemOfferedConstraint)) {
          return { hasDeclaredOffers, offers: rawOfferList };
        }
        const eachCheckRefs = Array.from(new Set([explicitURL, pageIdentityURL, ...variantRefs].filter(Boolean)));
        const groupIndex = getGroupOfferIndex();
        return {
          hasDeclaredOffers,
          offers: rawOfferList.filter((entry) =>
            offerMatchesTargetEntity(entry, each, node, eachCheckRefs, currentCanonicalURL, groupIndex),
          ),
        };
      };
      const isOfferAllowedForVariantRefs = (info) =>
        info.isUnlinked ||
        (!info.hasInvalidOrTruncated &&
          info.urls.length > 0 &&
          info.urls.every(
            (entryURL) =>
              isAllowedPageProductURL(entryURL, location.href) &&
              !hasProductReferenceConflict(entryURL, variantRefs, currentCanonicalURL),
          ));
      let bestScoredVariant = null;
      if (currentCanonicalURL) {
        const parsedVariantRefs = variantRefs.map((ref) => parseURL(ref));
        const activeBrowserHash = currentParsed ? hashRouteOf(currentParsed) : "";
        const targetVariants = new Map();
        for (const refParsed of parsedVariantRefs) {
          for (const [key, values] of paramValueMap(refParsed, { onlyVariants: true, sortValues: false }).entries()) {
            if (!targetVariants.has(key)) targetVariants.set(key, values);
          }
        }
        hasTargetVariantParam = hasTargetVariantParam || targetVariants.size > 0;
        const browserNonVariants = paramValueMap(currentParsed, { excludeVariants: true, sortValues: false, caseSensitiveKeys: true });
        const pageIdentityCounts = new Map();
        for (const each of variants) {
          const { explicitMeta, pageMeta } = getVariantIdentity(each);
          if (!hasUsableVariantIdentity(explicitMeta, pageMeta)) continue;
          const seenCanonicals = new Set();
          for (const identityRaw of pageMeta.urls) {
            const identityCanonical = canonicalizeProductURL(identityRaw);
            if (identityCanonical && !seenCanonicals.has(identityCanonical)) {
              seenCanonicals.add(identityCanonical);
              pageIdentityCounts.set(identityCanonical, (pageIdentityCounts.get(identityCanonical) ?? 0) + 1);
            }
          }
        }
        const scoreMatchesTarget = (score) => Boolean(
          score && (targetVariants.size > 0 ? score.tier >= 3 : score.tier === 4),
        );
        const scoredVariants = [];
        for (let index = 0; index < variants.length; index += 1) {
          const each = variants[index];
          const { explicitMeta, pageMeta } = getVariantIdentity(each);
          if (!hasUsableVariantIdentity(explicitMeta, pageMeta)) {
            continue;
          }
          const explicitURL = explicitMeta.selectedCanonical;
          const pageIdentityURL = pageMeta.selectedCanonical;
          const { hasDeclaredOffers, offers: offerList } = resolveCandidateOffers(each, explicitURL, pageIdentityURL);
          const offerURLInfos = offerList.map(readValidatedOfferURLs);
          const isCandidateOfferEligible = (info) =>
            isOfferAllowedForVariantRefs(info) && isOfferOwnedByCandidateEntity(info.urls, each);
          const usableOfferList = offerList.filter((_, offerIndex) =>
            isCandidateOfferEligible(offerURLInfos[offerIndex]),
          );
          const allOffersConflict = hasDeclaredOffers && usableOfferList.length === 0;
          const hasUsableLinkedOffer = offerURLInfos.some(
            (info) => !info.isUnlinked && isCandidateOfferEligible(info),
          );
          const explicitScore = explicitURL && !hasProductReferenceConflict(explicitURL, [currentCanonicalURL], currentCanonicalURL)
            ? scoreCandidateURLAgainstRefs(
              explicitURL,
              variantRefs,
              parsedVariantRefs,
              targetVariants,
              browserNonVariants,
              activeBrowserHash,
              { maxTier: 4 },
            )
            : null;
          const pageIdentityScore =
            pageIdentityURL && !hasProductReferenceConflict(pageIdentityURL, [currentCanonicalURL], currentCanonicalURL)
              ? scoreCandidateURLAgainstRefs(
                pageIdentityURL,
                variantRefs,
                parsedVariantRefs,
                targetVariants,
                browserNonVariants,
                activeBrowserHash,
                { maxTier: 4 },
              )
              : null;
          const identityMatchesTarget =
            scoreMatchesTarget(explicitScore) ||
            Boolean(pageIdentityURL && pageIdentityCounts.get(pageIdentityURL) === 1 && scoreMatchesTarget(pageIdentityScore));
          if (allOffersConflict && !identityMatchesTarget) {
            continue;
          }
          const bestOfferRaw = hasUsableLinkedOffer
            ? extractOfferDetails(usableOfferList, variantRefs, currentCanonicalURL).offerURL
            : null;
          const bestOfferURL = bestOfferRaw ? canonicalizeProductURL(bestOfferRaw) : null;
          const hasOwnMismatchedExplicitURL = Boolean(
            explicitURL &&
            !variantRefs.some((ref) => isEligibleOfferURL(explicitURL, ref)),
          );
          const hasOwnMismatchedPageIdentityURL = Boolean(
            pageIdentityURL &&
            !variantRefs.some((ref) => isEligibleOfferURL(pageIdentityURL, ref)),
          );
          const hasMismatchedOwnIdentity = hasOwnMismatchedExplicitURL || hasOwnMismatchedPageIdentityURL;
          const candidateSpecs = [];
          if (explicitURL) candidateSpecs.push({ candidateURL: explicitURL, sourceRank: hasOwnMismatchedPageIdentityURL ? 3 : 0 });
          if (bestOfferURL) candidateSpecs.push({ candidateURL: bestOfferURL, sourceRank: hasMismatchedOwnIdentity ? 4 : 1 });
          if (pageIdentityURL) candidateSpecs.push({ candidateURL: pageIdentityURL, sourceRank: hasOwnMismatchedExplicitURL ? 5 : 2 });
          if (candidateSpecs.length === 0) continue;

          let bestVariantScore = null;
          for (const { candidateURL, sourceRank } of candidateSpecs) {
            if (hasProductReferenceConflict(candidateURL, [currentCanonicalURL], currentCanonicalURL)) continue;
            const score = scoreCandidateURLAgainstRefs(
              candidateURL,
              variantRefs,
              parsedVariantRefs,
              targetVariants,
              browserNonVariants,
              activeBrowserHash,
              { maxTier: 4 },
            );
            if (!score) continue;
            const entryScore = {
              each,
              ...score,
              hasMismatchedIdentity: hasMismatchedOwnIdentity,
              hasValidOffer: !allOffersConflict,
              sourceRank,
              index,
            };
            if (!bestVariantScore || compareURLMatchScores(entryScore, bestVariantScore) < 0) {
              bestVariantScore = entryScore;
            }
          }
          if (bestVariantScore) {
            scoredVariants.push(bestVariantScore);
          }
        }
        scoredVariants.sort(compareURLMatchScores);
        bestScoredVariant = scoredVariants[0] ?? null;
        variant = (bestScoredVariant && !bestScoredVariant.hasMismatchedIdentity) ? bestScoredVariant.each : null;
      }
      if (!variant && !hasTargetVariantParam) {
        const matchesVariantRefsPath = (raw) => variantRefs.some((ref) => {
          const rel = classifyProductURLRelation(raw, ref);
          return Boolean(
            rel &&
            rel.sameOrigin &&
            rel.samePath &&
            !isConflictingSameOriginListing(rel) &&
            rel.hashRelation !== "candidate_omits_root_hash",
          );
        });
        const hasAnchoredGroupPath = Boolean(
          pageAliasURL ||
          hasExplicitPageCanonical ||
          (explicitGroupURL && matchesVariantRefsPath(explicitGroupURL)) ||
          (groupPageURL && matchesVariantRefsPath(groupPageURL)),
        );
        const fallbackCandidateStateByVariant = new WeakMap();
        const getFallbackState = (each) => {
          if (fallbackCandidateStateByVariant.has(each)) return fallbackCandidateStateByVariant.get(each);
          const { explicitMeta, pageMeta } = getVariantIdentity(each);
          const usable = hasUsableVariantIdentity(explicitMeta, pageMeta);
          const { hasDeclaredOffers, offers } = usable
            ? resolveCandidateOffers(each, explicitMeta.selectedCanonical, pageMeta.selectedCanonical)
            : { hasDeclaredOffers: true, offers: [] };
          const state = {
            explicitMeta,
            pageMeta,
            usable,
            hasDeclaredOffers,
            infos: offers.map(readValidatedOfferURLs),
          };
          fallbackCandidateStateByVariant.set(each, state);
          return state;
        };
        const fallbackCandidates = variants.filter((each) => {
          const { usable, hasDeclaredOffers, infos } = getFallbackState(each);
          if (!usable) {
            return false;
          }
          if (
            hasDeclaredOffers &&
            (infos.length === 0 ||
              !infos.some((info) => isOfferAllowedForVariantRefs(info) && isOfferOwnedByCandidateEntity(info.urls, each)))
          ) {
            return false;
          }
          return true;
        });
        const isOfferLocalToVariantRefs = (info) =>
          info.isUnlinked ||
          (!info.hasInvalidOrTruncated && info.urls.length > 0 && info.urls.every(matchesVariantRefsPath));
        const hasForeignOfferOnly = (each) => {
          const { hasDeclaredOffers, infos } = getFallbackState(each);
          return (
            hasDeclaredOffers &&
            (infos.length === 0 ||
              !infos.some((info) => isOfferLocalToVariantRefs(info) && isOfferOwnedByCandidateEntity(info.urls, each)))
          );
        };
        const hasForeignPath = (each) => {
          const { explicitMeta, pageMeta } = getFallbackState(each);
          return Boolean(
            (explicitMeta.urls.length > 0 && !explicitMeta.urls.some(matchesVariantRefsPath)) ||
            (pageMeta.urls.length > 0 && !pageMeta.urls.some(matchesVariantRefsPath)) ||
            hasForeignOfferOnly(each),
          );
        };
        variant = fallbackCandidates.find((each) => !hasForeignPath(each)) ?? null;
        if (!variant && !hasAnchoredGroupPath) {
          variant = fallbackCandidates.find((each) => {
            const { explicitMeta, pageMeta } = getFallbackState(each);
            return Boolean(explicitMeta.urls.length > 0 && (pageMeta.urls.length === 0 || pageMeta.urls.some(matchesVariantRefsPath)));
          }) ?? null;
        }
      }
      if (!variant && bestScoredVariant) {
        variant = bestScoredVariant.each;
      }
    }

    const entityIdentityRefs = Array.from(
      new Set([
        currentCanonicalURL,
        pageAliasURL,
        explicitGroupConflicts ? null : explicitGroupURL,
        groupPageConflicts ? null : groupPageURL,
      ].filter(Boolean)),
    );
    const variantExplicitMeta = variant ? selectEntityIdentityURL(variant.url, entityIdentityRefs) : null;
    const variantPageMeta = variant
      ? selectEntityIdentityURL(variant.mainEntityOfPage, entityIdentityRefs, { allowUnaddressedPageObject: true })
      : null;
    if (
      variant &&
      (
        variantExplicitMeta.hasInvalidOrTruncated ||
        variantPageMeta.hasInvalidOrTruncated ||
        variantExplicitMeta.hasDisallowedURL ||
        variantPageMeta.hasDisallowedURL
      )
    ) {
      return null;
    }
    const explicitEntityURL = variant ? variantExplicitMeta.selectedRaw : explicitGroupURL;
    const entityPageURL = variant ? (variantPageMeta.selectedRaw ?? groupPageURL) : groupPageURL;
    const explicitEntityRel = explicitEntityURL ? classifyProductURLRelation(explicitEntityURL, currentCanonicalURL) : null;
    const explicitEntityConflicts = Boolean(
      explicitEntityRel &&
      explicitEntityRel.sameOrigin &&
      (isConflictingSameOriginListing(explicitEntityRel) || explicitEntityRel.variantRelation === "conflict"),
    );
    const offerReferenceURLs = [];
    for (const rawAlias of [
      pageAliasURL,
      explicitEntityConflicts ? null : explicitEntityURL,
      explicitGroupConflicts ? null : explicitGroupURL,
      entityPageURL,
    ]) {
      if (!rawAlias || !isCanonicalReferenceURL(rawAlias, currentCanonicalURL)) continue;
      if (pageAliasURL && rawAlias !== pageAliasURL && hasProductReferenceConflict(rawAlias, [pageAliasURL], currentCanonicalURL)) {
        continue;
      }
      const rawAliasRef = canonicalizeProductURL(rawAlias);
      const aliasRef = applyBrowserVariantParams(rawAliasRef, currentCanonicalURL);
      if (aliasRef && !offerReferenceURLs.includes(aliasRef)) {
        offerReferenceURLs.push(aliasRef);
      }
    }
    if (currentCanonicalURL && !offerReferenceURLs.includes(currentCanonicalURL)) {
      offerReferenceURLs.push(currentCanonicalURL);
    }
    const targetEntity = variant ?? node;
    const variantResolvedOffers = variant ? resolveOfferReferences(variant.offers, offerNodesById) : [];
    const nodeResolvedOffers = resolveOfferReferences(node.offers, offerNodesById);
    const isOfferURLEligible = (entry) => {
      const { urls: rawOfferURLs, isUnlinked, hasInvalidOrTruncated } = readValidatedOfferURLs(entry);
      if (hasInvalidOrTruncated) return false;
      if (rawOfferURLs.length === 0) return isUnlinked;
      const activeBrowserURL = currentCanonicalURL ?? offerReferenceURLs[offerReferenceURLs.length - 1] ?? null;
      const candidateRefs = activeBrowserURL && !offerReferenceURLs.includes(activeBrowserURL)
        ? [...offerReferenceURLs, activeBrowserURL]
        : offerReferenceURLs;
      for (const rawOfferURL of rawOfferURLs) {
        if (hasProductReferenceConflict(rawOfferURL, candidateRefs, activeBrowserURL)) return false;
        if (offerReferenceURLs.length > 0 && !offerReferenceURLs.some((ref) => isEligibleOfferURL(rawOfferURL, ref))) {
          return false;
        }
      }
      if (!isOfferOwnedByCandidateEntity(rawOfferURLs, targetEntity, { checkSiblingOwnership: Boolean(variant && variants.length > 1) })) return false;
      return true;
    };
    const filterTargetOffers = (offerList) => {
      const urlEligible = offerList.filter(isOfferURLEligible);
      if (!urlEligible.some(hasItemOfferedConstraint)) {
        return urlEligible;
      }
      const entityCheckRefs = Array.from(new Set(
        [explicitEntityURL, entityPageURL, ...offerReferenceURLs]
          .filter((raw) => raw && isAllowedPageProductURL(raw, location.href))
          .map((raw) => canonicalizeProductURL(raw))
          .filter(Boolean),
      ));
      const groupIndex = getGroupOfferIndex();
      return urlEligible.filter((entry) =>
        offerMatchesTargetEntity(entry, targetEntity, node, entityCheckRefs, currentCanonicalURL, groupIndex),
      );
    };
    const filteredVariantOffers = variant ? filterTargetOffers(variantResolvedOffers) : [];
    const variantHasOwnOffer = Boolean(
      variant &&
      variant.offers !== undefined &&
      variant.offers !== null &&
      filteredVariantOffers.length > 0 &&
      filteredVariantOffers.some((entry) => !isSchemaStubObject(entry)),
    );
    const activeOffers = variant
      ? (variantHasOwnOffer ? filteredVariantOffers : filterTargetOffers(nodeResolvedOffers))
      : filterTargetOffers(nodeResolvedOffers);
    const offer = extractOfferDetails(activeOffers, offerReferenceURLs, currentCanonicalURL);
    const hasCurrentPageOfferURL = activeOffers.some((entry) =>
      readValidatedOfferURLs(entry).urls.some((rawOfferURL) => {
        if (!isAllowedPageProductURL(rawOfferURL, location.href)) return false;
        const rel = classifyProductURLRelation(rawOfferURL, currentCanonicalURL);
        return Boolean(
          rel &&
          rel.sameOrigin &&
          rel.samePath &&
          !isConflictingSameOriginListing(rel) &&
          rel.variantRelation !== "conflict" &&
          rel.hashRelation === "same" &&
          !addsMissingVariantParam(rawOfferURL, currentCanonicalURL),
        );
      }),
    );
    const inheritedGroupURL = variant && !explicitEntityURL && !explicitGroupConflicts ? explicitGroupURL : null;
    const rawURL = explicitEntityURL ?? offer.offerURL ?? inheritedGroupURL ?? null;
    const ownEntityPageURL = variant ? variantPageMeta.selectedRaw : groupPageURL;
    const conflictCheckURLs = [
      explicitEntityURL,
      explicitEntityURL ? ownEntityPageURL : entityPageURL,
    ].filter(Boolean);
    const entityListingConflict = Boolean(
      (!variant && (groupExplicitMeta.hasListingConflictURL || groupPageMeta.hasListingConflictURL)) ||
      (variant && (variantExplicitMeta.hasListingConflictURL || variantPageMeta.hasListingConflictURL)) ||
      conflictCheckURLs.some((checkURL) => {
        if (!isAllowedPageProductURL(checkURL, location.href)) return false;
        const rel = classifyProductURLRelation(checkURL, currentCanonicalURL);
        return isConflictingSameOriginListing(rel);
      }),
    );
    const entityVariantConflict = Boolean(
      (!variant && (groupExplicitMeta.hasVariantConflictURL || groupPageMeta.hasVariantConflictURL)) ||
      (variant && (variantExplicitMeta.hasVariantConflictURL || variantPageMeta.hasVariantConflictURL)) ||
      conflictCheckURLs.some((checkURL) => {
        const rel = classifyProductURLRelation(checkURL, currentCanonicalURL);
        return Boolean(
          (rel && rel.sameOrigin && rel.variantRelation === "conflict") ||
          (pageAliasURL && hasConflictingVariantParam(checkURL, pageAliasURL)),
        );
      }),
    );
    const offerVariantConflict = Boolean(
      offer.offerURL && offerReferenceURLs.some((ref) => hasConflictingVariantParam(offer.offerURL, ref)),
    );
    const rawName = collapsed(variant?.name) || collapsed(node.name);
    const heroImage = extractProductImageValue(variant?.image) ?? extractProductImageValue(node.image);
    const brand = extractBrandName(variant?.brand ?? node.brand ?? node.manufacturer);
    const sku = collapsed(variant?.sku ?? node.sku ?? variant?.mpn ?? node.mpn ?? variant?.gtin13 ?? node.gtin13 ?? variant?.gtin ?? node.gtin);
    const description = cleanProductDescription(variant?.description ?? node.description);

    return {
      name: rawName,
      brand,
      price: offer.price,
      highPrice: offer.highPrice,
      priceCurrency: offer.priceCurrency,
      availability: offer.availability,
      sku,
      heroImage,
      description,
      url: typeof rawURL === "string" ? rawURL : null,
      explicitURL: typeof explicitEntityURL === "string" ? explicitEntityURL : null,
      groupExplicitURL: typeof inheritedGroupURL === "string" ? inheritedGroupURL : null,
      pageIdentityURL: typeof entityPageURL === "string" ? entityPageURL : null,
      offerURL: offer.offerURL ?? null,
      hasCurrentPageOfferURL,
      isPrimaryMainEntity: Boolean(isPrimaryMainEntity),
      hasVariantConflict: entityVariantConflict || offerVariantConflict,
      hasListingConflict: entityListingConflict,
    };
  }

  function restoreIPvFutureAuthority(href, ipvFutureLiteral) {
    const schemeEnd = href.indexOf("://");
    if (schemeEnd === -1) return href;
    const authStart = schemeEnd + 3;
    const tailOffset = href.slice(authStart).search(/[/?#]/);
    const authEnd = tailOffset === -1 ? href.length : authStart + tailOffset;
    const authority = href.slice(authStart, authEnd);
    return href.slice(0, authStart) + authority.replace("[::1]", ipvFutureLiteral) + href.slice(authEnd);
  }

  function parseSchemaIdWithIPvFuture(rawId, baseURI = document.baseURI) {
    if (typeof rawId !== "string") return null;
    if (!rawId || rawId.length > 8192) return null;
    const isWellFormed = typeof rawId.isWellFormed === "function"
      ? rawId.isWellFormed()
      : !(/[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(rawId));
    if (
      !isWellFormed ||
      /[\u0000-\u0020\u007F-\u009F<>"`{}|\\^\uFDD0-\uFDEF\uFFF0-\uFFFF]/.test(rawId) ||
      /%(?![0-9A-Fa-f]{2})/.test(rawId)
    ) {
      return null;
    }
    const firstHash = rawId.indexOf("#");
    if (firstHash !== -1 && rawId.indexOf("#", firstHash + 1) !== -1) {
      return null;
    }
    if (/[^\x00-\x7F]/.test(rawId)) {
      const firstQuery = !rawId.startsWith("_:") ? rawId.indexOf("?") : -1;
      const queryStart = firstQuery !== -1 && (firstHash === -1 || firstQuery < firstHash) ? firstQuery + 1 : -1;
      const queryEnd = queryStart !== -1 ? (firstHash === -1 ? rawId.length : firstHash) : -1;
      for (let i = 0; i < rawId.length; ) {
        const cp = rawId.codePointAt(i);
        const step = cp > 0xFFFF ? 2 : 1;
        if (cp > 0x7F) {
          const low16 = cp & 0xFFFF;
          const isUcsChar =
            (cp >= 0xA0 && cp <= 0xD7FF) ||
            (cp >= 0xF900 && cp <= 0xFDCF) ||
            (cp >= 0xFDF0 && cp <= 0xFFEF) ||
            (cp >= 0x10000 && cp <= 0xDFFFD && low16 <= 0xFFFD) ||
            (cp >= 0xE1000 && cp <= 0xEFFFD);
          if (!isUcsChar) {
            const inQuery = queryStart !== -1 && i >= queryStart && i < queryEnd;
            const isIPrivate =
              (cp >= 0xE000 && cp <= 0xF8FF) ||
              (cp >= 0xF0000 && cp <= 0xFFFFD) ||
              (cp >= 0x100000 && cp <= 0x10FFFD);
            if (!inQuery || !isIPrivate) {
              return null;
            }
          }
        }
        i += step;
      }
    }
    if (rawId.startsWith("_:")) {
      return rawId.length > 2 && !/[\[\]]/.test(rawId) ? { isBlankNode: true, parsed: null, ipvFutureLiteral: null } : null;
    }
    const firstDelim = rawId.search(/[/?#]/);
    const beforeDelim = firstDelim === -1 ? rawId : rawId.slice(0, firstDelim);
    const colonIdx = beforeDelim.indexOf(":");
    if (colonIdx !== -1) {
      if (!/^[a-z][a-z\d+.-]*$/i.test(beforeDelim.slice(0, colonIdx)) || colonIdx >= rawId.length - 1) {
        return null;
      }
    }
    const afterScheme = colonIdx !== -1 ? rawId.slice(colonIdx + 1) : rawId;
    let urlToParse = rawId;
    let hasBracketHost = false;
    let ipvFutureLiteral = null;
    if (afterScheme.startsWith("//")) {
      const restAfterSlashes = afterScheme.slice(2);
      const authEnd = restAfterSlashes.search(/[/?#]/);
      const rawAuthority = authEnd === -1 ? restAfterSlashes : restAfterSlashes.slice(0, authEnd);
      const rawTail = authEnd === -1 ? "" : restAfterSlashes.slice(authEnd);
      if (/[\[\]]/.test(rawTail)) return null;
      const firstAt = rawAuthority.indexOf("@");
      const lastAt = rawAuthority.lastIndexOf("@");
      if (firstAt !== lastAt) return null;
      const rawUserinfo = lastAt === -1 ? "" : rawAuthority.slice(0, lastAt);
      const rawHostPort = lastAt === -1 ? rawAuthority : rawAuthority.slice(lastAt + 1);
      if (/[\[\]]/.test(rawUserinfo)) return null;
      if (/[\[\]]/.test(rawHostPort)) {
        hasBracketHost = true;
        const ipvFutureMatch = /^\[[vV]([0-9A-Fa-f]+)\.([A-Za-z0-9._~!$&'()*+,;=:-]+)\](?::(\d*))?$/.exec(rawHostPort);
        if (ipvFutureMatch) {
          ipvFutureLiteral = `[v${ipvFutureMatch[1].toLowerCase()}.${ipvFutureMatch[2]}]`;
          const prefixLen = (colonIdx !== -1 ? colonIdx + 1 : 0) + 2 + (lastAt === -1 ? 0 : lastAt + 1);
          const substitutedHostPort = ipvFutureMatch[3] !== undefined ? `[::1]:${ipvFutureMatch[3]}` : "[::1]";
          urlToParse = rawId.slice(0, prefixLen) + substitutedHostPort + rawTail;
        } else if (!/^\[[^\[\]]+\](?::\d*)?$/.test(rawHostPort)) {
          return null;
        }
      } else if (rawHostPort.includes(":")) {
        const portPart = rawHostPort.slice(rawHostPort.indexOf(":") + 1);
        if (!/^\d*$/.test(portPart)) return null;
      }
    } else if (/[\[\]]/.test(rawId)) {
      return null;
    }
    let parsed = null;
    if (/^https?:/i.test(urlToParse)) {
      parsed = parseURL(urlToParse, baseURI);
      if (!parsed) return null;
    } else {
      try {
        parsed = new URL(urlToParse, baseURI);
      } catch {
        return null;
      }
      if (/^(?:javascript|data|vbscript):$/i.test(parsed.protocol)) {
        return null;
      }
    }
    if (hasBracketHost && !ipvFutureLiteral && (!parsed.hostname.startsWith("[") || !parsed.hostname.endsWith("]"))) {
      return null;
    }
    return { isBlankNode: false, parsed, ipvFutureLiteral };
  }

  function isValidSchemaId(rawId, baseURI = document.baseURI) {
    return Boolean(parseSchemaIdWithIPvFuture(rawId, baseURI));
  }

  function canonicalSchemaId(rawId, baseURI = document.baseURI) {
    const info = parseSchemaIdWithIPvFuture(rawId, baseURI);
    if (!info) return null;
    if (info.isBlankNode) return rawId;
    if (info.parsed.protocol === "http:" || info.parsed.protocol === "https:") {
      const fragment = info.parsed.hash;
      const cleaned = new URL(info.parsed.href);
      for (const key of [...cleaned.searchParams.keys()]) {
        const lower = key.toLowerCase();
        if (UNIVERSAL_TRACKING_PARAMS.has(lower) || /^(?:utm_|ga_)/.test(lower)) {
          cleaned.searchParams.delete(key);
        }
      }
      cleaned.hash = fragment;
      if (info.ipvFutureLiteral) {
        return restoreIPvFutureAuthority(cleaned.href, info.ipvFutureLiteral);
      }
      return isWebAddress(cleaned.href) ? cleaned.href : rawId;
    }
    if (info.ipvFutureLiteral) {
      return restoreIPvFutureAuthority(info.parsed.href, info.ipvFutureLiteral);
    }
    return rawId;
  }

  function extractJsonLdProduct(currentCanonicalURL) {
    let ownershipScanTruncated = false;
    const allScripts = document.getElementsByTagName("script");
    const scripts = [];
    for (let index = 0; index < allScripts.length; index += 1) {
      if (index >= 512) {
        ownershipScanTruncated = true;
        break;
      }
      const script = allScripts.item(index);
      if (!script) break;
      if (script.type?.trim().toLowerCase() === "application/ld+json") {
        const text = script.textContent ?? "";
        if (!text.trim()) continue;
        if (scripts.length >= 16) {
          ownershipScanTruncated = true;
          break;
        }
        scripts.push(text);
      }
    }
    const utf8Encoder = typeof TextEncoder === "function" ? new TextEncoder() : null;
    const exceedsScriptByteLimit = (text) =>
      text.length > 262_144 ||
      Boolean(utf8Encoder && text.length > 87_381 && utf8Encoder.encode(text).length > 262_144);
    const parsedBlocks = [];
    for (const raw of scripts) {
      if (exceedsScriptByteLimit(raw)) {
        ownershipScanTruncated = true;
        continue;
      }
      try {
        parsedBlocks.push(JSON.parse(raw));
      } catch {
        // Ignore malformed JSON-LD blocks.
      }
    }

    const canonicalLinkRaw = validCanonicalLinkRawURL(currentCanonicalURL);
    const pageAliasURL = pageCanonicalAliasURL(currentCanonicalURL);
    const matchRefs = [currentCanonicalURL];
    if (pageAliasURL && !matchRefs.includes(pageAliasURL)) {
      matchRefs.push(pageAliasURL);
    }
    const declaredPageRefs = [canonicalLinkRaw]
      .map((raw) => {
        if (!raw || !isAllowedPageProductURL(raw, location.href)) return null;
        const relation = classifyProductURLRelation(raw, currentCanonicalURL);
        if (
          !relation ||
          !relation.sameOrigin ||
          isConflictingSameOriginListing(relation) ||
          relation.variantRelation === "conflict" ||
          (relation.samePath && relation.hashRelation === "candidate_omits_root_hash")
        ) {
          return null;
        }
        const canonical = canonicalizeProductURL(raw);
        return canonical ? applyBrowserVariantParams(canonical, currentCanonicalURL) : null;
      })
      .filter(Boolean);
    const hasExplicitPageCanonical = declaredPageRefs.length > 0;
    const ogURLRaw = document.querySelector("meta[property='og:url'], meta[name='og:url']")?.getAttribute("content")?.trim() ?? "";
    const hasSamePathOgURL = Boolean((() => {
      if (!ogURLRaw || !isAllowedPageProductURL(ogURLRaw, location.href)) return false;
      const relation = classifyProductURLRelation(ogURLRaw, currentCanonicalURL);
      return Boolean(
        relation &&
        relation.sameOrigin &&
        relation.samePath &&
        !isConflictingSameOriginListing(relation) &&
        relation.variantRelation !== "conflict" &&
        relation.hashRelation !== "candidate_omits_root_hash",
      );
    })());
    const acceptedPageRefs = Array.from(new Set([...matchRefs, ...declaredPageRefs]));
    const parsedURLCache = new Map();
    const parseIndexedURL = (rawURL) => {
      if (typeof rawURL !== "string" || !rawURL) return null;
      if (parsedURLCache.has(rawURL)) return parsedURLCache.get(rawURL);
      const parsed = parseURL(rawURL, document.baseURI);
      parsedURLCache.set(rawURL, parsed);
      return parsed;
    };
    const parsedAcceptedPageRefs = acceptedPageRefs
      .map((ref) => ({ raw: ref, parsed: parseIndexedURL(canonicalizeProductURL(ref) ?? ref) }))
      .filter((spec) => spec.parsed);
    const currentRefParsedForIndexing = currentCanonicalURL ? parseIndexedURL(currentCanonicalURL) : null;
    const pageAliasRefParsedForIndexing = pageAliasURL && pageAliasURL !== currentCanonicalURL
      ? parseIndexedURL(pageAliasURL)
      : null;
    const isActivePageWebPageURL = (pageURL) => {
      if (!pageURL) return true;
      if (!isAllowedPageProductURL(pageURL, location.href)) return false;
      if (hasProductReferenceConflict(pageURL, matchRefs, currentCanonicalURL)) return false;
      return matchRefs.some(
        (ref) => isEligibleOfferURL(pageURL, ref) && classifyProductURLRelation(pageURL, ref)?.hashRelation === "same",
      );
    };

    const primaryEntityPageById = new Map();
    const foreignEntityIds = new Set();
    const rejectedProductIds = new Set();
    const excludedProductIds = new Set();
    const acceptedProductIds = new Set();
    const allDeclaredTypesById = new Map();
    const nonProductTypesById = new Map();
    const nonProductTypesByURL = new Map();
    const productNodesById = new Map();
    const offerNodesById = new Map();
    const offerCollectBudget = { count: 0, limit: 16384 };
    const nonProductCollectBudget = { count: 0, limit: 16384 };
    let nonProductScanTruncated = false;
    const addNonProductTypes = (map, key, names) => {
      if (!key) return;
      let typeSet = map.get(key);
      if (!typeSet) {
        typeSet = new Set();
        map.set(key, typeSet);
      }
      for (const name of names) typeSet.add(name);
    };
    const recordDeclaredTypesForId = (id, value) => {
      if (!id || !value || typeof value !== "object" || !value["@type"]) return;
      const parsed = parseDeclaredSchemaTypeNames(value["@type"]);
      if (parsed.isMalformed || parsed.names.length === 0) return;
      addNonProductTypes(allDeclaredTypesById, id, parsed.names.map((name) => name.toLowerCase()));
    };
    const recordDeclaredTypesById = (value) => {
      if (!value || typeof value !== "object" || !value["@type"] || typeof value["@id"] !== "string") return;
      const parsed = parseDeclaredSchemaTypeNames(value["@type"]);
      if (parsed.isMalformed || parsed.names.length === 0) return;
      const id = canonicalSchemaId(value["@id"], document.baseURI);
      if (id) {
        addNonProductTypes(allDeclaredTypesById, id, parsed.names.map((name) => name.toLowerCase()));
      }
    };
    const recordNonProductNode = (value) => {
      if (!value || typeof value !== "object" || !value["@type"]) {
        return;
      }
      if (typeof value["@id"] === "string") {
        recordDeclaredTypesById(value);
      }
      if (
        isProductLikeSchemaType(value["@type"]) ||
        isPageSchemaType(value["@type"]) ||
        isOfferSchemaType(value["@type"])
      ) {
        return;
      }
      const names = schemaTypeNames(value["@type"]).map((name) => name.toLowerCase());
      if (names.length === 0) return;
      if (typeof value["@id"] === "string") {
        addNonProductTypes(nonProductTypesById, canonicalSchemaId(value["@id"], document.baseURI), names);
        addNonProductTypes(nonProductTypesByURL, nonProductURLKey(value["@id"]), names);
      }
      for (const rawURL of extractAllSchemaURLs(value.url, {
        budget: nonProductCollectBudget,
        onTruncate: () => {
          nonProductScanTruncated = true;
        },
      })) {
        addNonProductTypes(nonProductTypesByURL, nonProductURLKey(rawURL), names);
      }
      for (const rawURL of extractAllSchemaURLs(value.mainEntityOfPage, {
        budget: nonProductCollectBudget,
        onTruncate: () => {
          nonProductScanTruncated = true;
        },
      })) {
        if (nonRouteFragmentOf(rawURL)) {
          addNonProductTypes(nonProductTypesByURL, nonProductURLKey(rawURL), names);
        }
      }
    };
    const primaryCollectBudget = { count: 0, limit: 65536 };
    const deferredItemLists = [];
    const pendingProductNodes = [];
    const pendingEntityOffers = [];
    const entityStateByKey = new Map();
    const acceptedPageOwnerKeys = new Set();
    const parentEntityKeysByChildKey = new Map();
    const childKeysByParentKey = new Map();
    const rejectedParentKeys = new Set();
    const activePageParsedForIndexing = parseURL(location.href);
    const isAllowedParsedForIndexing = (candidate) => Boolean(
      activePageParsedForIndexing &&
      candidate &&
      isWebAddress(candidate.href) &&
      isWebAddress(activePageParsedForIndexing.href) &&
      (activePageParsedForIndexing.protocol !== "https:" || candidate.protocol === "https:") &&
      candidate.origin === activePageParsedForIndexing.origin,
    );
    const isAllowedIndexedURL = (rawURL) => isAllowedParsedForIndexing(parseIndexedURL(rawURL));
    const linkChildKeyToParent = (childKey, parentKey) => {
      if (!childKey || !parentKey || childKey === parentKey) return;
      let parents = parentEntityKeysByChildKey.get(childKey);
      if (!parents) {
        parents = new Set();
        parentEntityKeysByChildKey.set(childKey, parents);
      }
      parents.add(parentKey);
      let children = childKeysByParentKey.get(parentKey);
      if (!children) {
        children = new Set();
        childKeysByParentKey.set(parentKey, children);
      }
      children.add(childKey);
    };
    const isAcceptedOfferHref = (raw) => {
      if (typeof raw !== "string" || !raw) return false;
      const parsed = parseIndexedURL(raw);
      if (!isAllowedParsedForIndexing(parsed)) return false;
      for (const spec of parsedAcceptedPageRefs) {
        const rel = classifyParsedProductURLRelation(parsed, spec.parsed);
        if (!rel || !rel.sameOrigin || !rel.samePath) continue;
        if (
          !isConflictingSameOriginListing(rel) &&
          rel.hashRelation === "same" &&
          !addsMissingVariantParam(raw, spec.raw)
        ) {
          return true;
        }
      }
      return false;
    };
    const isValidEligibleOfferParsed = (parsed) => {
      if (!isAllowedParsedForIndexing(parsed)) return false;
      if (currentRefParsedForIndexing) {
        const curRel = classifyParsedProductURLRelation(parsed, currentRefParsedForIndexing);
        if (curRel && curRel.sameOrigin && (isConflictingSameOriginListing(curRel) || curRel.variantRelation === "conflict")) {
          return false;
        }
      }
      if (pageAliasRefParsedForIndexing) {
        const aliasRel = classifyParsedProductURLRelation(parsed, pageAliasRefParsedForIndexing);
        if (aliasRel && aliasRel.sameOrigin && (isConflictingSameOriginListing(aliasRel) || aliasRel.variantRelation === "conflict")) {
          return false;
        }
      }
      return parsedAcceptedPageRefs.some((spec) =>
        isEligibleOfferURLRelation(classifyParsedProductURLRelation(parsed, spec.parsed)),
      );
    };
    const hasDirectAcceptedOfferURL = (rawOffers, depth = 0, seen = new Set()) => {
      if (!rawOffers || typeof rawOffers !== "object" || depth > 4) return false;
      if (Array.isArray(rawOffers)) {
        const limit = Math.min(rawOffers.length, 64);
        for (let i = 0; i < limit; i += 1) {
          if (hasDirectAcceptedOfferURL(rawOffers[i], depth + 1, seen)) return true;
        }
        return false;
      }
      if (seen.has(rawOffers)) return false;
      seen.add(rawOffers);
      if (!isValidOfferNodeType(rawOffers["@type"])) {
        return false;
      }
      const { urls: directURLs, hasInvalidOrTruncated } = readValidatedOfferURLs(rawOffers);
      if (hasInvalidOrTruncated) return false;
      if (directURLs.length > 0) {
        for (const rawURL of directURLs) {
          if (!isValidEligibleOfferParsed(parseIndexedURL(rawURL))) {
            return false;
          }
        }
        if (directURLs.some(isAcceptedOfferHref)) return true;
      }
      if (rawOffers.offers && typeof rawOffers.offers === "object") {
        return hasDirectAcceptedOfferURL(rawOffers.offers, depth + 1, seen);
      }
      return false;
    };
    const evaluateIndexedParsedURLs = (parsedList, { checkVariantConflict = false } = {}) => {
      let hasListingConflict = false;
      let hasAllVariantConflict = checkVariantConflict && parsedList.length > 0;
      let matchesAccepted = false;
      let matchesSamePathShell = false;
      for (const parsed of parsedList) {
        let entryVariantConflict = false;
        if (currentRefParsedForIndexing) {
          const curRel = classifyParsedProductURLRelation(parsed, currentRefParsedForIndexing);
          if (curRel) {
            if (isConflictingSameOriginListing(curRel)) hasListingConflict = true;
            if (curRel.sameOrigin && curRel.variantRelation === "conflict") entryVariantConflict = true;
          }
        }
        if (pageAliasRefParsedForIndexing) {
          const aliasRel = classifyParsedProductURLRelation(parsed, pageAliasRefParsedForIndexing);
          if (aliasRel) {
            if (isConflictingSameOriginListing(aliasRel)) hasListingConflict = true;
            if (aliasRel.sameOrigin && aliasRel.variantRelation === "conflict") entryVariantConflict = true;
          }
        }
        if (!entryVariantConflict) {
          hasAllVariantConflict = false;
        }
        if (!matchesAccepted || !matchesSamePathShell) {
          for (const spec of parsedAcceptedPageRefs) {
            const rel = classifyParsedProductURLRelation(parsed, spec.parsed);
            if (!rel || !rel.sameOrigin || !rel.samePath || isConflictingSameOriginListing(rel)) continue;
            if (rel.variantRelation !== "conflict") {
              matchesSamePathShell = true;
            }
            if (rel.hashRelation === "same") {
              matchesAccepted = true;
            }
          }
        }
      }
      return {
        hasConflict: hasListingConflict || hasAllVariantConflict,
        matchesAccepted,
        matchesSamePathShell,
      };
    };
    const classifyIndexedProductIdentity = (entity, { checkVariantConflictOnOwn = false } = {}) => {
      if (!entity || typeof entity !== "object") {
        return {
          isValidAllowed: false,
          urls: [],
          ownURLs: [],
          mepURLs: [],
          ownParsed: [],
          mepParsed: [],
          ownHasConflict: false,
          ownMatchesAccepted: false,
          ownMatchesSamePathShell: false,
          mepHasConflict: false,
          mepMatchesAccepted: false,
        };
      }
      let bad = false;
      const onProblem = () => {
        bad = true;
      };
      const ownURLs = entity.url !== undefined && entity.url !== null
        ? extractAllSchemaURLs(entity.url, { budget: { count: 0, limit: 65536 }, onInvalid: onProblem, onTruncate: onProblem })
        : [];
      const mepURLs = entity.mainEntityOfPage !== undefined && entity.mainEntityOfPage !== null
        ? extractAllSchemaURLs(entity.mainEntityOfPage, {
          budget: { count: 0, limit: 65536 },
          allowUnaddressedPageObject: true,
          onInvalid: onProblem,
          onTruncate: onProblem,
        })
        : [];
      if (bad) {
        return {
          isValidAllowed: false,
          urls: [],
          ownURLs: [],
          mepURLs: [],
          ownParsed: [],
          mepParsed: [],
          ownHasConflict: false,
          ownMatchesAccepted: false,
          ownMatchesSamePathShell: false,
          mepHasConflict: false,
          mepMatchesAccepted: false,
        };
      }
      const ownParsed = [];
      const seenOwn = new Set();
      for (const rawURL of ownURLs) {
        if (seenOwn.has(rawURL)) continue;
        seenOwn.add(rawURL);
        const parsed = parseIndexedURL(rawURL);
        if (!isAllowedParsedForIndexing(parsed)) {
          return {
            isValidAllowed: false,
            urls: [],
            ownURLs: [],
            mepURLs: [],
            ownParsed: [],
            mepParsed: [],
            ownHasConflict: false,
            ownMatchesAccepted: false,
            ownMatchesSamePathShell: false,
            mepHasConflict: false,
            mepMatchesAccepted: false,
          };
        }
        ownParsed.push(parsed);
      }
      const mepParsed = [];
      const seenMep = new Set();
      for (const rawURL of mepURLs) {
        if (seenMep.has(rawURL)) continue;
        seenMep.add(rawURL);
        const parsed = parseIndexedURL(rawURL);
        if (!isAllowedParsedForIndexing(parsed)) {
          return {
            isValidAllowed: false,
            urls: [],
            ownURLs: [],
            mepURLs: [],
            ownParsed: [],
            mepParsed: [],
            ownHasConflict: false,
            ownMatchesAccepted: false,
            ownMatchesSamePathShell: false,
            mepHasConflict: false,
            mepMatchesAccepted: false,
          };
        }
        mepParsed.push(parsed);
      }
      const ownEval = evaluateIndexedParsedURLs(ownParsed, { checkVariantConflict: checkVariantConflictOnOwn });
      const mepEval = evaluateIndexedParsedURLs(mepParsed, { checkVariantConflict: checkVariantConflictOnOwn });
      return {
        isValidAllowed: true,
        urls: [...ownURLs, ...mepURLs],
        ownURLs,
        mepURLs,
        ownParsed,
        mepParsed,
        ownHasConflict: ownEval.hasConflict,
        ownMatchesAccepted: ownEval.matchesAccepted,
        ownMatchesSamePathShell: ownEval.matchesSamePathShell,
        mepHasConflict: mepEval.hasConflict,
        mepMatchesAccepted: mepEval.matchesAccepted,
      };
    };
    const extractEntityIdentityForIndexing = (entity) => {
      let bad = false;
      const onProblem = () => {
        bad = true;
      };
      const ownURLs = entity.url !== undefined && entity.url !== null
        ? extractAllSchemaURLs(entity.url, { budget: { count: 0, limit: 65536 }, onInvalid: onProblem, onTruncate: onProblem })
        : [];
      const mepURLs = entity.mainEntityOfPage !== undefined && entity.mainEntityOfPage !== null
        ? extractAllSchemaURLs(entity.mainEntityOfPage, {
          budget: { count: 0, limit: 65536 },
          allowUnaddressedPageObject: true,
          onInvalid: onProblem,
          onTruncate: onProblem,
        })
        : [];
      return { bad, combined: [...ownURLs, ...mepURLs] };
    };
    const shouldIndexVariantOffers = (variantEntry, { requireExplicitURL = false, precomputedIdentity = null } = {}) => {
      if (precomputedIdentity) {
        if (!precomputedIdentity.isValidAllowed) return false;
        if (precomputedIdentity.urls.length === 0) return !requireExplicitURL;
        return precomputedIdentity.urls.some(isActivePageWebPageURL);
      }
      const { bad, combined } = extractEntityIdentityForIndexing(variantEntry);
      if (bad || combined.some((rawURL) => !isAllowedIndexedURL(rawURL))) {
        return false;
      }
      if (combined.length === 0) return !requireExplicitURL;
      return combined.some(isActivePageWebPageURL);
    };
    function recordNonProductEntityIds(value, depth, budget = nonProductCollectBudget, inHasVariant = false) {
      if (!value || typeof value !== "object") return;
      if (depth > 32 || budget.count >= budget.limit) {
        nonProductScanTruncated = true;
        return;
      }
      budget.count += 1;
      if (Array.isArray(value)) {
        for (const item of value) recordNonProductEntityIds(item, depth + 1, budget, inHasVariant);
        return;
      }
      recordNonProductNode(value);
      if ((isProductLikeSchemaType(value["@type"]) || (inHasVariant && !value["@type"])) && typeof value["@id"] === "string") {
        const harvestedId = canonicalSchemaId(value["@id"], document.baseURI);
        if (harvestedId && !classifyIndexedProductIdentity(value, { checkVariantConflictOnOwn: false }).isValidAllowed) {
          rejectedProductIds.add(harvestedId);
        }
      }
      for (const [childKey, child] of Object.entries(value)) {
        if (child && typeof child === "object") {
          recordNonProductEntityIds(child, depth + 1, budget, childKey === "hasVariant");
        }
      }
    }
    function collectOfferNodes(value, depth, budget = offerCollectBudget) {
      if (!value || typeof value !== "object") return;
      if (depth > 32 || budget.count >= budget.limit) {
        nonProductScanTruncated = true;
        return;
      }
      budget.count += 1;
      if (Array.isArray(value)) {
        for (const item of value) collectOfferNodes(item, depth + 1, budget);
        return;
      }
      const offerId = typeof value["@id"] === "string" ? canonicalSchemaId(value["@id"], document.baseURI) : null;
      if (offerId) {
        recordDeclaredTypesForId(offerId, value);
        if (isOfferSchemaType(value["@type"]) && isValidOfferNodeType(value["@type"])) {
          offerNodesById.set(
            offerId,
            mergeSchemaNode(offerNodesById.get(offerId), value, { preferOverride: false, combineCollections: true, offerNodesById }),
          );
        }
      }
      for (const [key, child] of Object.entries(value)) {
        if (!child || typeof child !== "object") continue;
        if (key === "offers") {
          collectOfferNodes(child, depth + 1, budget);
        } else {
          recordNonProductEntityIds(child, depth + 1, nonProductCollectBudget);
        }
      }
    }
    const getOrCreateEntityState = (entityKey, productId) => {
      let state = entityStateByKey.get(entityKey);
      if (!state) {
        state = {
          entityId: productId,
          ownParsed: [],
          mepParsed: [],
          ownHrefSet: null,
          mepHrefSet: null,
          hasVariant: false,
          inActiveMainEntity: false,
          hasVariantAcceptedPageMatch: false,
          directOfferValues: [],
          ownEval: null,
          mepEval: null,
          ownMatchesAccepted: false,
          mepMatchesAccepted: false,
          isPrimaryEntity: false,
          hasForeignMep: false,
          hasConflictingOwnURL: false,
          isCanonicalForeignOwnURL: false,
          hasForeignAncestor: false,
          staticallyIneligible: false,
          offerIneligible: false,
          hasValidDirectAcceptedOffer: false,
        };
        entityStateByKey.set(entityKey, state);
      }
      return state;
    };
    const appendUniqueParsedURLs = (state, field, rawList, parsedList) => {
      if (parsedList.length === 0) return;
      const target = field === "own" ? state.ownParsed : state.mepParsed;
      const setKey = field === "own" ? "ownHrefSet" : "mepHrefSet";
      if (target.length === 0) {
        for (let i = 0; i < parsedList.length; i += 1) {
          target.push(parsedList[i]);
        }
        return;
      }
      let hrefSet = state[setKey];
      if (!hrefSet) {
        hrefSet = new Set(target.map((p) => p.href));
        state[setKey] = hrefSet;
      }
      for (let i = 0; i < parsedList.length; i += 1) {
        const parsed = parsedList[i];
        if (!hrefSet.has(parsed.href)) {
          hrefSet.add(parsed.href);
          target.push(parsed);
        }
      }
    };
    const recordRejectedGroupChildLinks = (rawGroup, parentKey, depth = 0, seen = new Set()) => {
      if (!rawGroup || typeof rawGroup !== "object" || seen.has(rawGroup)) return;
      if (depth > 32) {
        ownershipScanTruncated = true;
        return;
      }
      seen.add(rawGroup);
      if (depth === 0 || typeof parentKey !== "string") {
        rejectedParentKeys.add(parentKey);
      }
      const rawVariants = rawGroup.hasVariant;
      if (!rawVariants || (typeof rawVariants !== "object" && typeof rawVariants !== "string")) return;
      const walkVariants = (entry, arrayDepth) => {
        if (arrayDepth > 32) {
          ownershipScanTruncated = true;
          return;
        }
        if (Array.isArray(entry)) {
          for (const item of entry) walkVariants(item, arrayDepth + 1);
          return;
        }
        if (typeof entry === "string") {
          const cid = canonicalSchemaId(entry, document.baseURI);
          if (cid) linkChildKeyToParent(`id:${cid}`, parentKey);
          return;
        }
        if (!entry || typeof entry !== "object") return;
        const cid = typeof entry["@id"] === "string" ? canonicalSchemaId(entry["@id"], document.baseURI) : null;
        const childKey = cid ? `id:${cid}` : entry;
        linkChildKeyToParent(childKey, parentKey);
        if (cid) {
          getOrCreateEntityState(childKey, cid);
        }
        recordRejectedGroupChildLinks(entry, childKey, arrayDepth + 1, seen);
      };
      walkVariants(rawVariants, depth);
    };
    const collectIsVariantOfParents = (
      childKey,
      rawIsVariantOf,
      depth,
      budget,
      seenParents = new Set(),
    ) => {
      if (!childKey || !rawIsVariantOf || (typeof rawIsVariantOf !== "object" && typeof rawIsVariantOf !== "string")) return;
      if (depth > 32 || budget.count >= budget.limit) {
        ownershipScanTruncated = true;
        return;
      }
      const parentRefs = Array.isArray(rawIsVariantOf) ? rawIsVariantOf : [rawIsVariantOf];
      for (const pRef of parentRefs) {
        if (budget.count >= budget.limit) {
          ownershipScanTruncated = true;
          return;
        }
        budget.count += 1;
        if (Array.isArray(pRef)) {
          collectIsVariantOfParents(childKey, pRef, depth + 1, budget, seenParents);
          continue;
        }
        if (typeof pRef === "string") {
          const pId = canonicalSchemaId(pRef, document.baseURI);
          if (pId) {
            linkChildKeyToParent(childKey, `id:${pId}`);
          }
          continue;
        }
        if (!pRef || typeof pRef !== "object" || seenParents.has(pRef)) continue;
        seenParents.add(pRef);
        const pId = typeof pRef["@id"] === "string" ? canonicalSchemaId(pRef["@id"], document.baseURI) : null;
        if (pId) {
          recordDeclaredTypesForId(pId, pRef);
        }
        const pTypeParsed = parseDeclaredSchemaTypeNames(pRef["@type"]);
        const parentKey = pId ? `id:${pId}` : pRef;
        if (pTypeParsed.hasDeclaration && (pTypeParsed.isMalformed || !isProductLikeSchemaType(pTypeParsed.names))) {
          rejectedParentKeys.add(parentKey);
          linkChildKeyToParent(childKey, parentKey);
          recordNonProductEntityIds(pRef, depth + 1, nonProductCollectBudget, false);
          continue;
        }
        if (isSchemaStubObject(pRef)) {
          if (pId) {
            linkChildKeyToParent(childKey, `id:${pId}`);
          }
          continue;
        }
        const pIdentity = classifyIndexedProductIdentity(pRef, { checkVariantConflictOnOwn: false });
        if (!pIdentity.isValidAllowed) {
          if (pId) {
            rejectedProductIds.add(pId);
          }
          rejectedParentKeys.add(parentKey);
          linkChildKeyToParent(childKey, parentKey);
          recordNonProductEntityIds(pRef, depth + 1, nonProductCollectBudget, false);
          continue;
        }
        const parentState = getOrCreateEntityState(parentKey, pId);
        appendUniqueParsedURLs(parentState, "own", pIdentity.ownURLs, pIdentity.ownParsed);
        appendUniqueParsedURLs(parentState, "mep", pIdentity.mepURLs, pIdentity.mepParsed);
        parentState.hasVariant = true;
        if (pRef.offers && typeof pRef.offers === "object") {
          parentState.directOfferValues.push(pRef.offers);
        }
        linkChildKeyToParent(childKey, parentKey);
        if (pRef.isVariantOf && (typeof pRef.isVariantOf === "object" || typeof pRef.isVariantOf === "string")) {
          collectIsVariantOfParents(parentKey, pRef.isVariantOf, depth + 1, budget, seenParents);
        }
        if (pRef.hasVariant && (typeof pRef.hasVariant === "object" || typeof pRef.hasVariant === "string")) {
          collectInlineVariantEntries(parentKey, pId, pRef.hasVariant, depth + 1, budget);
        }
        for (const [key, child] of Object.entries(pRef)) {
          if (key !== "isVariantOf" && key !== "hasVariant" && key !== "offers" && child && typeof child === "object") {
            recordNonProductEntityIds(child, depth + 1, nonProductCollectBudget, false);
          }
        }
      }
    };
    const collectInlineVariantEntries = (
      parentEntityKey,
      parentProductId,
      rawHasVariant,
      depth,
      budget,
      seenVariants = new Set(),
    ) => {
      if (!rawHasVariant || (typeof rawHasVariant !== "object" && typeof rawHasVariant !== "string")) return;
      if (depth > 32 || budget.count >= budget.limit) {
        ownershipScanTruncated = true;
        return;
      }
      const variantEntries = Array.isArray(rawHasVariant) ? rawHasVariant : [rawHasVariant];
      for (const variantEntry of variantEntries) {
        if (budget.count >= budget.limit) {
          ownershipScanTruncated = true;
          return;
        }
        budget.count += 1;
        if (Array.isArray(variantEntry)) {
          collectInlineVariantEntries(parentEntityKey, parentProductId, variantEntry, depth + 1, budget, seenVariants);
          continue;
        }
        if (typeof variantEntry === "string") {
          const childId = canonicalSchemaId(variantEntry, document.baseURI);
          if (childId) {
            linkChildKeyToParent(`id:${childId}`, parentEntityKey);
          }
          continue;
        }
        if (!variantEntry || typeof variantEntry !== "object" || seenVariants.has(variantEntry)) continue;
        seenVariants.add(variantEntry);
        const variantTypeParsed = parseDeclaredSchemaTypeNames(variantEntry["@type"]);
        const variantId = typeof variantEntry["@id"] === "string"
          ? canonicalSchemaId(variantEntry["@id"], document.baseURI)
          : null;
        if (variantId) {
          recordDeclaredTypesForId(variantId, variantEntry);
        }
        if (variantTypeParsed.hasDeclaration && (variantTypeParsed.isMalformed || !isProductLikeSchemaType(variantTypeParsed.names))) {
          if (variantId) {
            linkChildKeyToParent(`id:${variantId}`, parentEntityKey);
          }
          recordNonProductEntityIds(variantEntry, depth + 1, nonProductCollectBudget, false);
          continue;
        }
        const variantIdentity = classifyIndexedProductIdentity(variantEntry, { checkVariantConflictOnOwn: false });
        if (!variantIdentity.isValidAllowed) {
          if (variantId) {
            rejectedProductIds.add(variantId);
          }
          recordRejectedGroupChildLinks(variantEntry, variantId ? `id:${variantId}` : variantEntry, 0);
          recordNonProductEntityIds(variantEntry, depth + 1, nonProductCollectBudget, true);
          continue;
        }
        const variantHasNestedVariants = Boolean(
          variantEntry.hasVariant &&
          (typeof variantEntry.hasVariant === "object" || typeof variantEntry.hasVariant === "string"),
        );
        const variantHasIsVariantOf = Boolean(
          variantEntry.isVariantOf &&
          (typeof variantEntry.isVariantOf === "object" || typeof variantEntry.isVariantOf === "string"),
        );
        const needsEntityState = Boolean(variantId || variantHasNestedVariants || variantHasIsVariantOf);
        const variantKey = variantId ? `id:${variantId}` : variantEntry;
        if (needsEntityState) {
          const variantState = getOrCreateEntityState(variantKey, variantId);
          appendUniqueParsedURLs(variantState, "own", variantIdentity.ownURLs, variantIdentity.ownParsed);
          appendUniqueParsedURLs(variantState, "mep", variantIdentity.mepURLs, variantIdentity.mepParsed);
          if (variantHasNestedVariants) {
            variantState.hasVariant = true;
          }
          if (variantEntry.offers && typeof variantEntry.offers === "object") {
            variantState.directOfferValues.push(variantEntry.offers);
          }
          linkChildKeyToParent(variantKey, parentEntityKey);
          if (variantHasIsVariantOf) {
            collectIsVariantOfParents(variantKey, variantEntry.isVariantOf, depth + 1, budget);
          }
        }
        if (
          !needsEntityState &&
          !variantIdentity.ownHasConflict &&
          !variantIdentity.mepHasConflict &&
          (variantIdentity.mepParsed.length === 0 || variantIdentity.mepMatchesAccepted) &&
          (variantIdentity.ownMatchesAccepted || variantIdentity.mepMatchesAccepted)
        ) {
          const parentState = entityStateByKey.get(parentEntityKey);
          if (parentState) {
            parentState.hasVariantAcceptedPageMatch = true;
          }
        }
        if (variantEntry.offers && typeof variantEntry.offers === "object") {
          pendingEntityOffers.push({
            entityId: variantId,
            ownerEntityKey: needsEntityState ? variantKey : null,
            parentEntityKey,
            parentEntityId: parentProductId,
            offersValue: variantEntry.offers,
            ownerEntry: variantEntry,
            ownerIdentity: variantIdentity,
            isUntyped: !variantTypeParsed.hasDeclaration,
            requireVariantCheck: true,
            depth,
          });
        }
        if (variantHasNestedVariants) {
          collectInlineVariantEntries(variantKey, variantId, variantEntry.hasVariant, depth + 1, budget, seenVariants);
        }
        for (const [variantKeyName, variantChild] of Object.entries(variantEntry)) {
          if (
            variantKeyName !== "offers" &&
            variantKeyName !== "hasVariant" &&
            variantKeyName !== "isVariantOf" &&
            variantChild &&
            typeof variantChild === "object"
          ) {
            recordNonProductEntityIds(variantChild, depth + 1, nonProductCollectBudget, false);
          }
        }
      }
    };
    function collectMainEntityIds(
      value,
      depth,
      inForeignPage = false,
      inPageNode = false,
      inItemList = false,
      budget = primaryCollectBudget,
      inActiveMainEntity = false,
    ) {
      if (!value || typeof value !== "object") return;
      if (depth > 32 || budget.count >= budget.limit) {
        ownershipScanTruncated = true;
        return;
      }
      budget.count += 1;
      if (Array.isArray(value)) {
        for (const item of value) {
          collectMainEntityIds(item, depth + 1, inForeignPage, inPageNode, inItemList, budget, inActiveMainEntity);
        }
        return;
      }
      if (!inItemList && isItemListSchemaType(value["@type"])) {
        recordNonProductNode(value);
        deferredItemLists.push({ value, depth, inForeignPage, inPageNode });
        return;
      }
      const nextInItemList = inItemList || isItemListSchemaType(value["@type"]);
      if (isOfferSchemaType(value["@type"])) {
        if (typeof value["@id"] === "string") {
          recordDeclaredTypesById(value);
        }
        if (!inForeignPage && !nextInItemList) {
          if (typeof value["@id"] === "string") {
            const offerId = canonicalSchemaId(value["@id"], document.baseURI);
            if (offerId && isValidOfferNodeType(value["@type"])) {
              offerNodesById.set(
                offerId,
                mergeSchemaNode(offerNodesById.get(offerId), value, { preferOverride: false, combineCollections: true, offerNodesById }),
              );
            }
          }
          for (const [key, child] of Object.entries(value)) {
            if (!child || typeof child !== "object") continue;
            if (key === "offers") {
              collectOfferNodes(child, depth + 1, offerCollectBudget);
            } else {
              recordNonProductEntityIds(child, depth + 1, nonProductCollectBudget);
            }
          }
        } else {
          for (const child of Object.values(value)) {
            if (child && typeof child === "object") {
              recordNonProductEntityIds(child, depth + 1, nonProductCollectBudget);
            }
          }
        }
        return;
      }
      recordNonProductNode(value);
      if (isProductLikeSchemaType(value["@type"])) {
        const productId = typeof value["@id"] === "string" ? canonicalSchemaId(value["@id"], document.baseURI) : null;
        if (inForeignPage || nextInItemList) {
          const foreignIdentity = classifyIndexedProductIdentity(value, { checkVariantConflictOnOwn: false });
          if (productId) {
            if (!foreignIdentity.isValidAllowed) {
              rejectedProductIds.add(productId);
            } else {
              excludedProductIds.add(productId);
            }
          }
          recordRejectedGroupChildLinks(value, value);
          for (const [childKey, child] of Object.entries(value)) {
            if (child && typeof child === "object") {
              recordNonProductEntityIds(child, depth + 1, nonProductCollectBudget, childKey === "hasVariant");
            }
          }
          return;
        }
        const identity = classifyIndexedProductIdentity(value, { checkVariantConflictOnOwn: false });
        if (!identity.isValidAllowed) {
          if (productId) {
            rejectedProductIds.add(productId);
          }
          recordRejectedGroupChildLinks(value, productId ? `id:${productId}` : value);
          for (const [childKey, child] of Object.entries(value)) {
            if (child && typeof child === "object") {
              recordNonProductEntityIds(child, depth + 1, nonProductCollectBudget, childKey === "hasVariant");
            }
          }
          return;
        }
        const entityKey = productId ? `id:${productId}` : value;
        const entityState = getOrCreateEntityState(entityKey, productId);
        appendUniqueParsedURLs(entityState, "own", identity.ownURLs, identity.ownParsed);
        appendUniqueParsedURLs(entityState, "mep", identity.mepURLs, identity.mepParsed);
        if (value.hasVariant && (typeof value.hasVariant === "object" || typeof value.hasVariant === "string")) {
          entityState.hasVariant = true;
        }
        if (inActiveMainEntity) {
          entityState.inActiveMainEntity = true;
        }
        if (value.isVariantOf && (typeof value.isVariantOf === "object" || typeof value.isVariantOf === "string")) {
          collectIsVariantOfParents(entityKey, value.isVariantOf, depth + 1, budget);
        }
        pendingProductNodes.push({ productId, value });
        if (productId) {
          acceptedProductIds.add(productId);
        }
        if (value.offers && typeof value.offers === "object") {
          entityState.directOfferValues.push(value.offers);
          pendingEntityOffers.push({
            entityKey,
            entityId: productId,
            offersValue: value.offers,
            isEntityOffer: true,
            depth,
          });
        }
        if (value.hasVariant && (typeof value.hasVariant === "object" || typeof value.hasVariant === "string")) {
          collectInlineVariantEntries(entityKey, productId, value.hasVariant, depth + 1, primaryCollectBudget);
        }
        for (const [key, child] of Object.entries(value)) {
          if (key !== "offers" && key !== "hasVariant" && key !== "isVariantOf" && child && typeof child === "object") {
            recordNonProductEntityIds(child, depth + 1, nonProductCollectBudget, false);
          }
        }
        return;
      }
      if (isPageSchemaType(value["@type"])) {
        const pageURL = extractSchemaURL(value.url ?? value["@id"]);
        const urlActive = isActivePageWebPageURL(pageURL);
        const pageIsForeign = inForeignPage || !urlActive;
        const canPromotePrimary = !pageIsForeign && !nextInItemList && (!inPageNode || Boolean(pageURL));
        const refs = Array.isArray(value.mainEntity) ? value.mainEntity : (value.mainEntity ? [value.mainEntity] : []);
        for (const ref of refs) {
          const rawRefId = typeof ref === "string"
            ? ref
            : (ref && typeof ref === "object" && typeof ref["@id"] === "string" ? ref["@id"] : null);
          if (!rawRefId) continue;
          const keyId = canonicalSchemaId(rawRefId, document.baseURI);
          if (!keyId) continue;
          if (pageIsForeign) {
            foreignEntityIds.add(keyId);
          } else if (canPromotePrimary && !primaryEntityPageById.has(keyId)) {
            primaryEntityPageById.set(keyId, pageURL ?? null);
          }
        }
        for (const [key, child] of Object.entries(value)) {
          if (key === "mainEntity") {
            const items = Array.isArray(child) ? child : [child];
            for (const item of items) recordNonProductNode(item);
            const hasNonStub = items.some(
              (item) => item && typeof item === "object" && (
                isProductLikeSchemaType(item["@type"]) ||
                isPageSchemaType(item["@type"]) ||
                Object.keys(item).some((prop) => prop !== "@id" && typeof item[prop] === "object" && item[prop] !== null)
              ),
            );
            if (!hasNonStub) continue;
          }
          if (key === "makesOffer" && child && typeof child === "object") {
            recordNonProductEntityIds(child, depth + 1, nonProductCollectBudget);
            continue;
          }
          if (!nextInItemList && key === "itemListElement" && child && typeof child === "object") {
            deferredItemLists.push({ value: child, depth: depth + 1, inForeignPage: pageIsForeign, inPageNode: true });
            continue;
          }
          if (child && typeof child === "object") {
            collectMainEntityIds(
              child,
              depth + 1,
              pageIsForeign,
              true,
              nextInItemList || key === "itemListElement",
              budget,
              canPromotePrimary && key === "mainEntity",
            );
          }
        }
        return;
      }
      const genericTypeParsed = parseDeclaredSchemaTypeNames(value["@type"]);
      const isGenericExplicitNonProduct = Boolean(
        genericTypeParsed.hasDeclaration &&
        (
          genericTypeParsed.isMalformed ||
          (!isProductLikeSchemaType(genericTypeParsed.names) &&
            !isPageSchemaType(genericTypeParsed.names) &&
            !isOfferSchemaType(genericTypeParsed.names))
        ),
      );
      const isValidDeclaredMakesOfferOwner = Boolean(
        genericTypeParsed.hasDeclaration &&
        !genericTypeParsed.isMalformed &&
        isMakesOfferOwnerSchemaType(genericTypeParsed.names) &&
        !genericTypeParsed.names.some(isForbiddenServiceSchemaName),
      );
      for (const [key, child] of Object.entries(value)) {
        if (key === "offers" && child && typeof child === "object") {
          if (isGenericExplicitNonProduct || inForeignPage || nextInItemList) {
            recordNonProductEntityIds(child, depth + 1, nonProductCollectBudget);
            continue;
          }
          if (!genericTypeParsed.hasDeclaration && typeof value["@id"] === "string") {
            pendingEntityOffers.push({
              entityId: canonicalSchemaId(value["@id"], document.baseURI),
              offersValue: child,
              ownerEntry: value,
              isUntyped: true,
              requireVariantCheck: true,
              depth,
            });
            continue;
          }
        }
        if (key === "makesOffer" && child && typeof child === "object") {
          if (inForeignPage || nextInItemList) {
            recordNonProductEntityIds(child, depth + 1, nonProductCollectBudget);
            continue;
          }
          if (genericTypeParsed.hasDeclaration) {
            if (isValidDeclaredMakesOfferOwner) {
              if (typeof value["@id"] === "string") {
                pendingEntityOffers.push({
                  entityId: canonicalSchemaId(value["@id"], document.baseURI),
                  offersValue: child,
                  ownerEntry: value,
                  isMakesOffer: true,
                  isExplicitMakesOfferOwner: true,
                  depth,
                });
              } else {
                collectOfferNodes(child, depth + 1, offerCollectBudget);
              }
            } else {
              recordNonProductEntityIds(child, depth + 1, nonProductCollectBudget);
            }
            continue;
          }
          if (typeof value["@id"] === "string") {
            pendingEntityOffers.push({
              entityId: canonicalSchemaId(value["@id"], document.baseURI),
              offersValue: child,
              ownerEntry: value,
              isMakesOffer: true,
              isExplicitMakesOfferOwner: false,
              depth,
            });
          } else {
            recordNonProductEntityIds(child, depth + 1, nonProductCollectBudget);
          }
          continue;
        }
        if (!nextInItemList && key === "itemListElement" && child && typeof child === "object") {
          deferredItemLists.push({ value: child, depth: depth + 1, inForeignPage, inPageNode });
          continue;
        }
        if (child && typeof child === "object") {
          collectMainEntityIds(
            child,
            depth + 1,
            inForeignPage,
            inPageNode,
            nextInItemList || key === "itemListElement",
            budget,
          );
        }
      }
    }
    for (const block of parsedBlocks) {
      try {
        collectMainEntityIds(block, 0, false, false, false, primaryCollectBudget, false);
      } catch {
        // Ignore malformed JSON-LD structures in unrelated script blocks.
      }
    }
    const itemListCollectBudget = { count: 0, limit: 65536 };
    for (const entry of deferredItemLists) {
      try {
        collectMainEntityIds(entry.value, entry.depth, entry.inForeignPage, entry.inPageNode, true, itemListCollectBudget, false);
      } catch {
        // Ignore malformed deferred ItemList structures.
      }
    }
    for (const badId of rejectedProductIds) {
      acceptedProductIds.delete(badId);
    }
    for (const [, state] of entityStateByKey.entries()) {
      if (state.entityId && rejectedProductIds.has(state.entityId)) {
        state.hasForeignMep = true;
        state.staticallyIneligible = true;
        state.offerIneligible = true;
        state.hasVariantAcceptedPageMatch = false;
        continue;
      }
      state.ownEval = evaluateIndexedParsedURLs(state.ownParsed, { checkVariantConflict: !state.hasVariant });
      state.mepEval = evaluateIndexedParsedURLs(state.mepParsed, { checkVariantConflict: !state.hasVariant });
      state.ownMatchesAccepted = state.ownEval.matchesAccepted;
      state.mepMatchesAccepted = state.mepEval.matchesAccepted;
      state.hasForeignMep = state.mepParsed.length > 0 && (state.mepEval.hasConflict || !state.mepMatchesAccepted);
      state.hasConflictingOwnURL = state.ownParsed.length > 0 && state.ownEval.hasConflict;
      state.isPrimaryEntity = state.inActiveMainEntity || Boolean(state.entityId && primaryEntityPageById.has(state.entityId));
      if (state.hasForeignMep || state.hasConflictingOwnURL) {
        state.hasVariantAcceptedPageMatch = false;
      }
    }
    const canBridgeVariantPromotionUpward = (state) => Boolean(
      state &&
      !state.staticallyIneligible &&
      !state.hasForeignMep &&
      !state.hasConflictingOwnURL &&
      !(state.entityId && rejectedProductIds.has(state.entityId)) &&
      !(state.ownParsed.length > 0 && !state.ownMatchesAccepted && !state.ownEval.matchesSamePathShell),
    );
    const upwardQueue = [];
    for (const [key, state] of entityStateByKey.entries()) {
      if (!canBridgeVariantPromotionUpward(state)) continue;
      if (state.hasVariantAcceptedPageMatch || state.ownMatchesAccepted || state.mepMatchesAccepted) {
        upwardQueue.push(key);
      }
    }
    for (let head = 0; head < upwardQueue.length; head += 1) {
      const childKey = upwardQueue[head];
      const parentKeys = parentEntityKeysByChildKey.get(childKey);
      if (!parentKeys) continue;
      for (const parentKey of parentKeys) {
        const parentState = entityStateByKey.get(parentKey);
        if (
          !parentState ||
          parentState.staticallyIneligible ||
          parentState.hasForeignMep ||
          parentState.hasConflictingOwnURL ||
          parentState.hasVariantAcceptedPageMatch ||
          (parentState.entityId && rejectedProductIds.has(parentState.entityId))
        ) {
          continue;
        }
        parentState.hasVariantAcceptedPageMatch = true;
        if (canBridgeVariantPromotionUpward(parentState)) {
          upwardQueue.push(parentKey);
        }
      }
    }
    for (const [key, state] of entityStateByKey.entries()) {
      if (state.entityId && rejectedProductIds.has(state.entityId)) {
        continue;
      }
      const hasValidDirectAcceptedOffer =
        state.ownParsed.length > 0 &&
        !state.ownMatchesAccepted &&
        state.directOfferValues.some((rawOfferValue) => hasDirectAcceptedOfferURL(rawOfferValue));
      state.hasForeignMep = state.mepParsed.length > 0 && (state.mepEval.hasConflict || !state.mepMatchesAccepted);
      state.hasConflictingOwnURL = state.ownParsed.length > 0 && state.ownEval.hasConflict;
      state.isCanonicalForeignOwnURL = Boolean(
        hasExplicitPageCanonical &&
        state.ownParsed.length > 0 &&
        !state.ownMatchesAccepted &&
        !state.hasVariantAcceptedPageMatch &&
        !(state.ownEval.matchesSamePathShell && (state.mepMatchesAccepted || hasValidDirectAcceptedOffer)),
      );
      state.staticallyIneligible = state.hasForeignMep || state.hasConflictingOwnURL || state.isCanonicalForeignOwnURL;
      state.offerIneligible = state.staticallyIneligible;
      state.hasValidDirectAcceptedOffer = hasValidDirectAcceptedOffer;
      if (
        !state.staticallyIneligible &&
        (state.ownMatchesAccepted || state.mepMatchesAccepted || state.hasVariantAcceptedPageMatch || state.isPrimaryEntity)
      ) {
        acceptedPageOwnerKeys.add(key);
      }
    }
    for (const [key, state] of entityStateByKey.entries()) {
      if (
        state.staticallyIneligible ||
        hasExplicitPageCanonical ||
        state.ownParsed.length === 0 ||
        state.ownMatchesAccepted ||
        state.isPrimaryEntity ||
        state.mepMatchesAccepted ||
        state.hasVariantAcceptedPageMatch
      ) {
        continue;
      }
      const hasActiveOtherOwner = acceptedPageOwnerKeys.size > 0 && !acceptedPageOwnerKeys.has(key);
      const rejectedByOgURL = hasSamePathOgURL && !state.hasValidDirectAcceptedOffer;
      if (hasActiveOtherOwner || rejectedByOgURL) {
        state.offerIneligible = true;
      }
    }
    if (ownershipScanTruncated || nonProductScanTruncated) {
      for (const [, state] of entityStateByKey.entries()) {
        if (
          !state.offerIneligible &&
          state.entityId &&
          !state.isPrimaryEntity &&
          !state.ownMatchesAccepted &&
          !state.mepMatchesAccepted &&
          !state.hasVariantAcceptedPageMatch
        ) {
          state.offerIneligible = true;
        }
      }
    }
    const eligibleOfferOwnerKeys = new Set();
    const eligibleQueue = [];
    for (const [key, state] of entityStateByKey.entries()) {
      if (
        state.offerIneligible ||
        rejectedParentKeys.has(key) ||
        (state.entityId && rejectedProductIds.has(state.entityId))
      ) {
        continue;
      }
      const parentKeys = parentEntityKeysByChildKey.get(key);
      const hasParents = Boolean(parentKeys && parentKeys.size > 0);
      if (
        state.ownParsed.length > 0 ||
        state.mepParsed.length > 0 ||
        state.isPrimaryEntity ||
        state.hasVariantAcceptedPageMatch ||
        !hasParents
      ) {
        eligibleOfferOwnerKeys.add(key);
        eligibleQueue.push(key);
      }
    }
    for (let head = 0; head < eligibleQueue.length; head += 1) {
      const parentKey = eligibleQueue[head];
      const childKeys = childKeysByParentKey.get(parentKey);
      if (!childKeys) continue;
      for (const childKey of childKeys) {
        const childState = entityStateByKey.get(childKey);
        if (
          !childState ||
          childState.offerIneligible ||
          rejectedParentKeys.has(childKey) ||
          (childState.entityId && rejectedProductIds.has(childState.entityId)) ||
          eligibleOfferOwnerKeys.has(childKey)
        ) {
          continue;
        }
        eligibleOfferOwnerKeys.add(childKey);
        eligibleQueue.push(childKey);
      }
    }
    for (const [key, state] of entityStateByKey.entries()) {
      if (!state.offerIneligible && !eligibleOfferOwnerKeys.has(key)) {
        state.offerIneligible = true;
      }
    }

    const nonForeignKeys = new Set();
    const nonForeignQueue = [];
    for (const [key, state] of entityStateByKey.entries()) {
      if (
        state.hasForeignMep ||
        state.hasConflictingOwnURL ||
        rejectedParentKeys.has(key) ||
        (state.entityId && rejectedProductIds.has(state.entityId))
      ) {
        continue;
      }
      const parentKeys = parentEntityKeysByChildKey.get(key);
      const hasParents = Boolean(parentKeys && parentKeys.size > 0);
      if (
        state.ownParsed.length > 0 ||
        state.mepParsed.length > 0 ||
        state.isPrimaryEntity ||
        state.hasVariantAcceptedPageMatch ||
        !hasParents
      ) {
        nonForeignKeys.add(key);
        nonForeignQueue.push(key);
      }
    }
    for (let head = 0; head < nonForeignQueue.length; head += 1) {
      const parentKey = nonForeignQueue[head];
      const childKeys = childKeysByParentKey.get(parentKey);
      if (!childKeys) continue;
      for (const childKey of childKeys) {
        const childState = entityStateByKey.get(childKey);
        if (
          !childState ||
          childState.hasForeignMep ||
          childState.hasConflictingOwnURL ||
          rejectedParentKeys.has(childKey) ||
          (childState.entityId && rejectedProductIds.has(childState.entityId)) ||
          nonForeignKeys.has(childKey)
        ) {
          continue;
        }
        nonForeignKeys.add(childKey);
        nonForeignQueue.push(childKey);
      }
    }
    for (const [key, state] of entityStateByKey.entries()) {
      const parentKeys = parentEntityKeysByChildKey.get(key);
      if (parentKeys && parentKeys.size > 0 && !nonForeignKeys.has(key)) {
        state.hasForeignAncestor = true;
      }
    }
    for (const [declaredId, declaredTypes] of allDeclaredTypesById.entries()) {
      if (Array.from(declaredTypes).some(isForbiddenServiceSchemaName)) {
        offerNodesById.delete(declaredId);
      }
    }
    if (pendingEntityOffers.some((entry) => entry.isUntyped || entry.isMakesOffer)) {
      for (const entry of pendingEntityOffers) {
        try {
          recordNonProductEntityIds(entry.offersValue, entry.depth + 1, nonProductCollectBudget);
        } catch {
          // Ignore malformed deferred offer structures.
        }
      }
    }
    for (const entry of pendingEntityOffers) {
      try {
        if (entry.entityId && rejectedProductIds.has(entry.entityId)) {
          continue;
        }
        if (entry.isMakesOffer) {
          if (entry.entityId && (nonProductScanTruncated || ownershipScanTruncated)) continue;
          const declaredTypes = entry.entityId ? allDeclaredTypesById.get(entry.entityId) : null;
          if (declaredTypes && Array.from(declaredTypes).some(isForbiddenServiceSchemaName)) continue;
          const isAllowedOwner = entry.isExplicitMakesOfferOwner || Boolean(
            declaredTypes &&
            !nonProductScanTruncated &&
            !ownershipScanTruncated &&
            Array.from(declaredTypes).some((name) => SCHEMA_MAKES_OFFER_OWNER_TYPES.has(name)),
          );
          if (!isAllowedOwner) continue;
          collectOfferNodes(entry.offersValue, entry.depth + 1, offerCollectBudget);
          continue;
        }
        if (entry.isEntityOffer) {
          const ownerState = entityStateByKey.get(entry.entityKey);
          if (ownerState?.offerIneligible) {
            continue;
          }
          collectOfferNodes(entry.offersValue, entry.depth + 1, offerCollectBudget);
          continue;
        }
        if (entry.requireVariantCheck) {
          const childState = entry.ownerEntityKey
            ? entityStateByKey.get(entry.ownerEntityKey)
            : (entry.entityId ? entityStateByKey.get(`id:${entry.entityId}`) : null);
          if (childState?.offerIneligible) {
            continue;
          }
          if (entry.isUntyped) {
            const declaredTypes = entry.entityId ? allDeclaredTypesById.get(entry.entityId) : null;
            if (declaredTypes && Array.from(declaredTypes).some(isForbiddenServiceSchemaName)) {
              continue;
            }
            if (
              entry.entityId &&
              !acceptedProductIds.has(entry.entityId) &&
              (nonProductTypesById.has(entry.entityId) || nonProductScanTruncated || ownershipScanTruncated)
            ) {
              continue;
            }
          }
          const parentState = entry.parentEntityKey ? entityStateByKey.get(entry.parentEntityKey) : null;
          if (parentState && (parentState.hasForeignMep || parentState.hasConflictingOwnURL || parentState.hasForeignAncestor)) {
            continue;
          }
          const requireExplicitURL = Boolean(
            parentState?.offerIneligible ||
            (entry.parentEntityId && rejectedProductIds.has(entry.parentEntityId)) ||
            ((ownershipScanTruncated || nonProductScanTruncated) && Boolean(entry.entityId) && !primaryEntityPageById.has(entry.entityId)),
          );
          if (!shouldIndexVariantOffers(entry.ownerEntry, { requireExplicitURL, precomputedIdentity: entry.ownerIdentity })) {
            continue;
          }
          collectOfferNodes(entry.offersValue, entry.depth + 1, offerCollectBudget);
        }
      } catch {
        // Ignore malformed deferred offer structures.
      }
    }
    for (const entry of pendingProductNodes) {
      try {
        if (!entry.productId || rejectedProductIds.has(entry.productId)) continue;
        productNodesById.set(
          entry.productId,
          mergeSchemaNode(productNodesById.get(entry.productId), entry.value, {
            preferOverride: false,
            combineCollections: true,
            offerNodesById,
          }),
        );
      } catch {
        // Ignore malformed product node entries.
      }
    }

    const emittedMergedProductIds = new Set();
    const deferredNamelessMergedNodes = new Map();
    const found = [];
    let sawItemList = false;
    let visited = 0;

    const emitProductCandidate = (
      resolvedProductNode,
      { inheritedPageURL, isMainEntity, hasPrimaryIdRef, requiresOwnPageMatch, useMergedNode, nodeId },
    ) => {
      let normalized = null;
      try {
        normalized = normalizeJsonLdProductNode(resolvedProductNode, currentCanonicalURL, pageAliasURL, {
          inheritedPageURL: inheritedPageURL ?? (hasPrimaryIdRef ? primaryEntityPageById.get(nodeId) : null),
          isPrimaryMainEntity: isMainEntity || hasPrimaryIdRef,
          hasExplicitPageCanonical,
          productNodesById,
          offerNodesById,
          foreignEntityIds,
          rejectedProductIds,
          excludedProductIds,
          nonProductTypesById,
          nonProductTypesByURL,
          primaryEntityPageById,
          ownershipScanTruncated,
          nonProductScanTruncated: nonProductScanTruncated || ownershipScanTruncated,
        });
      } catch {
        normalized = null;
      }
      if (requiresOwnPageMatch) {
        const declaredExplicitURL = normalized?.explicitURL ?? normalized?.groupExplicitURL;
        const ownOverrideURLs = declaredExplicitURL
          ? [declaredExplicitURL]
          : [normalized?.offerURL, normalized?.pageIdentityURL].filter(Boolean);
        const hasDirectOwnPageMatch = Boolean(
          normalized &&
          !normalized.hasListingConflict &&
          !normalized.hasVariantConflict &&
          ownOverrideURLs.some((raw) =>
            isAllowedPageProductURL(raw, location.href) &&
            !hasProductReferenceConflict(raw, matchRefs, currentCanonicalURL) &&
            matchRefs.some((ref) => {
              const refParsed = parseURL(ref);
              return isEligibleOfferURL(raw, ref) && (!hasAnyVariantParam(refParsed) || matchingVariantParam(raw, ref));
            }),
          ),
        );
        if (!hasDirectOwnPageMatch) return;
      }
      if (useMergedNode) {
        emittedMergedProductIds.add(nodeId);
      }
      if (normalized?.name) found.push(normalized);
    };

    function visit(value, depth, inheritedPageURL = null, isMainEntity = false, inPageNode = false) {
      if (!value || depth > 8 || visited >= 512) return;
      visited += 1;
      if (Array.isArray(value)) {
        for (const item of value) visit(item, depth + 1, inheritedPageURL, isMainEntity, inPageNode);
        return;
      }
      if (typeof value !== "object") return;
      if (isItemListSchemaType(value["@type"])) {
        sawItemList = true;
        return;
      }
      if (isProductSchemaType(value["@type"])) {
        const rawNodeId = typeof value["@id"] === "string" ? value["@id"] : null;
        const nodeId = rawNodeId ? canonicalSchemaId(rawNodeId, document.baseURI) : null;
        if (nodeId && rejectedProductIds.has(nodeId)) {
          return;
        }
        const hasPrimaryIdRef = Boolean(nodeId && primaryEntityPageById.has(nodeId)) && isActivePageWebPageURL(inheritedPageURL);
        const isForeignIdReferenced = !isMainEntity && !hasPrimaryIdRef && Boolean(nodeId && foreignEntityIds.has(nodeId));
        const requiresOwnPageMatch =
          isForeignIdReferenced ||
          ((ownershipScanTruncated || nonProductScanTruncated) && !isMainEntity && !hasPrimaryIdRef && Boolean(nodeId));
        const useMergedNode = Boolean(nodeId && !isForeignIdReferenced && productNodesById.has(nodeId));
        if (useMergedNode) {
          if (emittedMergedProductIds.has(nodeId)) {
            return;
          }
          const mergedNode = productNodesById.get(nodeId);
          if (!collapsed(value.name) && Boolean(collapsed(mergedNode?.name))) {
            const existingDeferred = deferredNamelessMergedNodes.get(nodeId);
            if (!existingDeferred || (isMainEntity && !existingDeferred.isMainEntity)) {
              deferredNamelessMergedNodes.set(nodeId, {
                inheritedPageURL,
                isMainEntity,
                hasPrimaryIdRef,
                requiresOwnPageMatch,
              });
            }
            return;
          }
          emitProductCandidate(mergedNode, {
            inheritedPageURL,
            isMainEntity,
            hasPrimaryIdRef,
            requiresOwnPageMatch,
            useMergedNode: true,
            nodeId,
          });
          return;
        }
        emitProductCandidate(value, {
          inheritedPageURL,
          isMainEntity,
          hasPrimaryIdRef,
          requiresOwnPageMatch,
          useMergedNode: false,
          nodeId,
        });
        return;
      }
      const isPageNode = isPageSchemaType(value["@type"]);
      const ownPageURL = isPageNode ? extractSchemaURL(value.url ?? value["@id"]) : null;
      const mainEntityPageURL = isPageNode ? (ownPageURL ?? inheritedPageURL) : null;
      if (isPageNode && !isActivePageWebPageURL(mainEntityPageURL)) {
        return;
      }
      const canPromoteMainEntity = !inPageNode || Boolean(ownPageURL);
      for (const [key, child] of Object.entries(value)) {
        if (key === "itemListElement") {
          sawItemList = true;
          continue;
        }
        if (child && typeof child === "object") {
          const isMainEntityProp = isPageNode && canPromoteMainEntity && key === "mainEntity";
          visit(child, depth + 1, isMainEntityProp ? mainEntityPageURL : null, isMainEntityProp, inPageNode || isPageNode);
        }
      }
    }

    for (const block of parsedBlocks) {
      try {
        visit(block, 0, null, false, false);
      } catch {
        // Ignore malformed JSON-LD structures so later valid blocks still resolve.
      }
    }
    for (const [nodeId, ctx] of deferredNamelessMergedNodes.entries()) {
      if (emittedMergedProductIds.has(nodeId)) continue;
      const mergedNode = productNodesById.get(nodeId);
      if (!mergedNode) continue;
      try {
        emitProductCandidate(mergedNode, {
          ...ctx,
          useMergedNode: true,
          nodeId,
        });
      } catch {
        // Ignore malformed deferred product structures.
      }
    }
    for (const [primaryId, primaryPageURL] of primaryEntityPageById.entries()) {
      if (emittedMergedProductIds.has(primaryId) || rejectedProductIds.has(primaryId)) continue;
      const primaryNode = productNodesById.get(primaryId);
      if (!primaryNode || !isProductSchemaType(primaryNode["@type"])) continue;
      try {
        emitProductCandidate(primaryNode, {
          inheritedPageURL: primaryPageURL,
          isMainEntity: true,
          hasPrimaryIdRef: true,
          requiresOwnPageMatch: false,
          useMergedNode: true,
          nodeId: primaryId,
        });
      } catch {
        // Ignore malformed primary product structures.
      }
    }

    const matchesAcceptedPage = (raw) => acceptedPageRefs.some((ref) => {
      const rel = classifyProductURLRelation(raw, ref);
      return Boolean(
        rel &&
        rel.sameOrigin &&
        rel.samePath &&
        !isConflictingSameOriginListing(rel) &&
        rel.hashRelation === "same",
      );
    });
    const isForeignProductEntry = (entry) => {
      const declaredExplicitURL = entry.explicitURL ?? entry.groupExplicitURL;
      if (declaredExplicitURL && !isAllowedPageProductURL(declaredExplicitURL, location.href)) {
        return true;
      }
      if (entry.pageIdentityURL && !isAllowedPageProductURL(entry.pageIdentityURL, location.href)) {
        return true;
      }
      if (entry.pageIdentityURL && !matchesAcceptedPage(entry.pageIdentityURL)) {
        return true;
      }
      const explicitURLMatchesSamePathShell = Boolean(
        declaredExplicitURL &&
        acceptedPageRefs.some((ref) => {
          const rel = classifyProductURLRelation(declaredExplicitURL, ref);
          return Boolean(
            rel &&
            rel.sameOrigin &&
            rel.samePath &&
            !isConflictingSameOriginListing(rel) &&
            rel.variantRelation !== "conflict",
          );
        }),
      );
      const offerMatchesCurrentPageForReverseAlias = Boolean(
        entry.offerURL &&
        matchesAcceptedPage(entry.offerURL) &&
        classifyProductURLRelation(entry.offerURL, currentCanonicalURL)?.hashRelation === "same" &&
        !addsMissingVariantParam(entry.offerURL, currentCanonicalURL),
      );
      const isAnchoredToAcceptedPage = Boolean(
        (
          (entry.pageIdentityURL && matchesAcceptedPage(entry.pageIdentityURL)) ||
          entry.hasCurrentPageOfferURL ||
          offerMatchesCurrentPageForReverseAlias
        ) &&
        !entry.hasListingConflict &&
        !entry.hasVariantConflict,
      );
      if (
        hasExplicitPageCanonical &&
        declaredExplicitURL &&
        !matchesAcceptedPage(declaredExplicitURL) &&
        !(isAnchoredToAcceptedPage && explicitURLMatchesSamePathShell)
      ) {
        return true;
      }
      if (
        !hasExplicitPageCanonical &&
        hasSamePathOgURL &&
        declaredExplicitURL &&
        !matchesAcceptedPage(declaredExplicitURL) &&
        !entry.isPrimaryMainEntity &&
        !entry.pageIdentityURL &&
        !entry.hasCurrentPageOfferURL &&
        !offerMatchesCurrentPageForReverseAlias
      ) {
        return true;
      }
      return false;
    };
    const eligibleFound = found.filter((entry) => !isForeignProductEntry(entry));
    if (eligibleFound.length === 0) return { product: null, sawItemList };
    if (eligibleFound.length === 1) return { product: eligibleFound[0], sawItemList };

    const entryIdentityMismatched = (entry) => {
      const ownExplicitURL = entry.explicitURL ?? entry.groupExplicitURL;
      const hasOwnMismatchedExplicitURL = Boolean(
        ownExplicitURL &&
        !matchRefs.some((ref) => isEligibleOfferURL(ownExplicitURL, ref)),
      );
      const hasOwnMismatchedPageIdentityURL = Boolean(
        entry.pageIdentityURL &&
        !matchRefs.some((ref) => isEligibleOfferURL(entry.pageIdentityURL, ref)),
      );
      return hasOwnMismatchedExplicitURL || hasOwnMismatchedPageIdentityURL;
    };
    const entryCandidates = (entry) => {
      const ownExplicitURL = entry.explicitURL ?? entry.groupExplicitURL;
      const hasOwnMismatchedExplicitURL = Boolean(
        ownExplicitURL &&
        !matchRefs.some((ref) => isEligibleOfferURL(ownExplicitURL, ref)),
      );
      const hasOwnMismatchedPageIdentityURL = Boolean(
        entry.pageIdentityURL &&
        !matchRefs.some((ref) => isEligibleOfferURL(entry.pageIdentityURL, ref)),
      );
      const hasMismatchedOwnIdentity = hasOwnMismatchedExplicitURL || hasOwnMismatchedPageIdentityURL;
      const specs = [
        [entry.explicitURL, hasOwnMismatchedPageIdentityURL ? 4 : 0],
        [entry.groupExplicitURL, hasOwnMismatchedPageIdentityURL ? 5 : 1],
        [entry.offerURL, hasMismatchedOwnIdentity ? 6 : 2],
        [entry.pageIdentityURL, hasOwnMismatchedExplicitURL ? 7 : 3],
      ];
      const byCanonical = new Map();
      for (const [raw, sourceRank] of specs) {
        if (!raw || !isAllowedPageProductURL(raw, location.href)) continue;
        const canonical = canonicalizeProductURL(raw);
        if (!canonical) continue;
        const existingRank = byCanonical.get(canonical);
        if (existingRank === undefined || sourceRank < existingRank) {
          byCanonical.set(canonical, sourceRank);
        }
      }
      return Array.from(byCanonical.entries(), ([url, sourceRank]) => ({ url, sourceRank }));
    };
    const entryCandidateURLs = (entry) => entryCandidates(entry).map((item) => item.url);
    const entryIdentityRaw = (entry) => entry.url ?? entry.offerURL ?? entry.pageIdentityURL ?? null;
    const parsedMatchRefs = matchRefs.map((ref) => parseURL(ref));
    const targetVariants = new Map();
    for (const refParsed of parsedMatchRefs) {
      for (const [key, values] of paramValueMap(refParsed, { onlyVariants: true, sortValues: false }).entries()) {
        if (!targetVariants.has(key)) targetVariants.set(key, values);
      }
    }
    const currentParsed = currentCanonicalURL ? parseURL(currentCanonicalURL) : null;
    const browserNonVariants = paramValueMap(currentParsed, { excludeVariants: true, sortValues: false, caseSensitiveKeys: true });
    const activeBrowserHash = currentParsed ? hashRouteOf(currentParsed) : "";

    const validPrimaryMainEntities = eligibleFound.filter((entry) => {
      if (!entry.isPrimaryMainEntity || entry.hasListingConflict || entry.hasVariantConflict) return false;
      return !entryCandidateURLs(entry).some((candidate) => hasProductReferenceConflict(candidate, matchRefs, currentCanonicalURL));
    });
    const uniquePrimaryMainEntity = validPrimaryMainEntities.length === 1 ? validPrimaryMainEntities[0] : null;

    const scoredEntries = [];
    for (let index = 0; index < eligibleFound.length; index += 1) {
      const entry = eligibleFound[index];
      if (entry.hasListingConflict || entry.hasVariantConflict) continue;
      const candidates = entryCandidates(entry);
      if (candidates.some(({ url }) => hasProductReferenceConflict(url, matchRefs, currentCanonicalURL))) {
        continue;
      }

      const hasMismatchedIdentity = entryIdentityMismatched(entry);
      let bestEntryScore = null;
      for (const { url: candidate, sourceRank } of candidates) {
        const score = scoreCandidateURLAgainstRefs(
          candidate,
          matchRefs,
          parsedMatchRefs,
          targetVariants,
          browserNonVariants,
          activeBrowserHash,
          { maxTier: 5 },
        );
        if (!score) continue;
        const entryScore = {
          entry,
          ...score,
          hasMismatchedIdentity,
          isPrimaryMainEntity: entry.isPrimaryMainEntity,
          sourceRank,
          index,
        };
        if (!bestEntryScore || compareURLMatchScores(entryScore, bestEntryScore) < 0) {
          bestEntryScore = entryScore;
        }
      }
      if (bestEntryScore) {
        if (
          entry === uniquePrimaryMainEntity &&
          targetVariants.size === 0 &&
          (!activeBrowserHash || bestEntryScore.matchedBrowserHash) &&
          bestEntryScore.tier < 5
        ) {
          bestEntryScore.tier = 5;
          bestEntryScore.matchedBrowserNonVariants = browserNonVariants.size;
        }
        scoredEntries.push(bestEntryScore);
        continue;
      }

      const rawIdentity = entryIdentityRaw(entry);
      if (
        entry === uniquePrimaryMainEntity &&
        (candidates.length === 0 || isCanonicalPathAlias(rawIdentity, currentCanonicalURL))
      ) {
        const primaryHasBrowserHash = Boolean(
          activeBrowserHash &&
          entry.pageIdentityURL &&
          hashRouteOf(parseURL(entry.pageIdentityURL)) === activeBrowserHash,
        );
        const exactWhenBare = targetVariants.size === 0 && (!activeBrowserHash || primaryHasBrowserHash);
        scoredEntries.push({
          entry,
          tier: exactWhenBare ? 5 : (targetVariants.size === 0 && activeBrowserHash ? 1 : 2),
          matchedVariantKeys: 0,
          matchedBrowserNonVariants: exactWhenBare ? browserNonVariants.size : 0,
          matchedBrowserHash: primaryHasBrowserHash,
          isPrimaryMainEntity: true,
          sourceRank: 0,
          refIndex: exactWhenBare ? 0 : matchRefs.length,
          index,
        });
      }
    }

    if (scoredEntries.length > 0) {
      scoredEntries.sort(compareURLMatchScores);
      return { product: scoredEntries[0].entry, sawItemList };
    }

    if (uniquePrimaryMainEntity) {
      const primaryURLs = entryCandidateURLs(uniquePrimaryMainEntity);
      if (primaryURLs.length === 0 || isCanonicalPathAlias(entryIdentityRaw(uniquePrimaryMainEntity), currentCanonicalURL)) {
        return { product: uniquePrimaryMainEntity, sawItemList };
      }
    }

    const explicitURLs = eligibleFound.map((entry) => entryCandidateURLs(entry)[0] ?? null);
    const nonNullDistinct = new Set(explicitURLs.filter(Boolean));
    if (nonNullDistinct.size === 0 || (nonNullDistinct.size === 1 && explicitURLs.every(Boolean))) {
      const nonConflicting = eligibleFound.find((entry) => !entry.hasListingConflict && !entry.hasVariantConflict) ?? eligibleFound[0];
      return { product: nonConflicting, sawItemList };
    }
    return { product: null, sawItemList };
  }

  function isProductMicrodataElement(element) {
    return element instanceof Element &&
      element.hasAttribute("itemscope") &&
      /schema\.org\/(?:Individual)?Product(?:Group)?(?:\/|$)/i.test(element.getAttribute("itemtype") ?? "");
  }

  function readMicrodataPropValue(element) {
    if (!element) return "";
    if (element.localName === "meta") return collapsed(element.getAttribute("content"));
    if (element.localName === "link" || element.localName === "a") {
      return collapsed(element.getAttribute("href")) || collapsed(element.textContent);
    }
    if (element.localName === "img") return bestImageAddress(element) ?? "";
    if (element.localName === "data") return collapsed(element.getAttribute("value")) || collapsed(element.textContent);
    return collapsed(element.getAttribute("content")) || collapsed(element.textContent);
  }

  function extractMicrodataProduct(root, { isCard = false } = {}) {
    if (!root) return null;
    const propElement = (name, allowedScopeSelector = null) => {
      for (const candidate of matchingElements(root, `[itemprop~='${name}']`)) {
        const owner = candidate.parentElement?.closest("[itemscope]");
        if (!owner || owner === root || (allowedScopeSelector && owner.matches(allowedScopeSelector))) {
          return candidate;
        }
      }
      return null;
    };

    const nameElement = propElement("name");
    const name =
      readMicrodataPropValue(nameElement) ||
      (isCard ? collapsed(root.querySelector("h1, h2, h3, a[href]")?.textContent) : "");
    const brandElement = propElement("brand") ?? propElement("manufacturer");
    const brand = extractBrandName(
      brandElement?.hasAttribute("itemscope")
        ? (collapsed(brandElement.querySelector("[itemprop~='name']")?.textContent) || readMicrodataPropValue(brandElement))
        : readMicrodataPropValue(brandElement),
    );
    const offerScopeSelector = "[itemprop~='offers'], [itemprop~='priceSpecification']";
    const price = readMicrodataPropValue(propElement("price", offerScopeSelector)) ||
      readMicrodataPropValue(propElement("lowPrice", offerScopeSelector));
    const priceCurrency = readMicrodataPropValue(propElement("priceCurrency", offerScopeSelector)).toUpperCase();
    const availability = humanizeAvailability(readMicrodataPropValue(propElement("availability", offerScopeSelector)));
    const sku = readMicrodataPropValue(propElement("sku")) || readMicrodataPropValue(propElement("mpn"));
    const description = cleanProductDescription(readMicrodataPropValue(propElement("description")));
    const imageEl = propElement("image") ?? root.querySelector("img");
    const heroImage = imageEl instanceof HTMLImageElement
      ? bestImageAddress(imageEl)
      : extractProductImageValue(readMicrodataPropValue(imageEl));

    const nameLinkElement = nameElement
      ? (nameElement.closest("a[href]") ?? nameElement.querySelector("a[href]"))
      : null;
    const urlElement = propElement("url") ?? nameLinkElement ?? (isCard ? (root.querySelector("a[href]") ?? root.closest("a[href]")) : null);
    const rawURL = urlElement
      ? (urlElement.getAttribute("href") ?? urlElement.getAttribute("content") ?? null)
      : null;

    if (!name && !price && !heroImage) return null;
    return { name, brand, price, priceCurrency, availability, sku, heroImage, description, url: rawURL };
  }

  function extractOpenGraphProduct() {
    const meta = (property) => collapsed(document.querySelector(`meta[property='${property}']`)?.getAttribute("content"));
    const ogType = meta("og:type").toLowerCase();
    const price = meta("product:price:amount") || meta("og:price:amount");
    const priceCurrency = (meta("product:price:currency") || meta("og:price:currency")).toUpperCase();
    const brand = meta("product:brand") || meta("og:brand");
    const title = meta("og:title");
    const rawImage = document.querySelector("meta[property='og:image:secure_url'], meta[property='og:image']")?.getAttribute("content");
    const heroImage = extractProductImageValue(rawImage);
    const merchant = meta("og:site_name");
    const description = cleanProductDescription(
      meta("og:description") || collapsed(document.querySelector("meta[name='description']")?.getAttribute("content")),
    );
    const url = meta("og:url") || null;
    const hasSignal = /^product(?:\.item)?$|^og:product$/i.test(ogType) || Boolean(price);
    return { hasSignal, name: title, brand, price, priceCurrency, heroImage, merchant, description, url };
  }

  function extractAmazonDomProduct(currentCanonicalURL) {
    if (!/^https:\/\/www\.amazon\.[^/]+\/dp\/[A-Z0-9]{10}$/.test(currentCanonicalURL ?? "")) return null;
    const name = collapsed(document.querySelector("#productTitle, #title")?.textContent);
    const price = collapsed(
      document.querySelector(
        "#corePrice_feature_div .a-price .a-offscreen, #corePriceDisplay_desktop_feature_div .a-price .a-offscreen, #apex_desktop .a-price .a-offscreen, #priceblock_ourprice, #priceblock_dealprice, .a-price .a-offscreen",
      )?.textContent,
    );
    const byline = collapsed(document.querySelector("#bylineInfo")?.textContent);
    const brand = byline
      .replace(/^Visit the\s+(.+?)\s+Store$/i, "$1")
      .replace(/^Brand:\s*/i, "")
      .trim();
    const imageEl = document.querySelector("#landingImage, #imgBlkFront");
    const hiResRaw = imageEl?.getAttribute("data-old-hires");
    const heroImage = (hiResRaw ? extractProductImageValue(hiResRaw) : null) ?? bestImageAddress(imageEl);
    const availability = collapsed(document.querySelector("#availability")?.textContent);
    if (!name) return null;
    return { name, brand, price, heroImage, availability, merchant: hostDetail(currentCanonicalURL), url: currentCanonicalURL };
  }

  function buildProductCandidate(product, address) {
    const name = collapsed(product?.name);
    if (!name || !address || !isWebAddress(address)) return null;
    const merchant = collapsed(product.merchant) || hostDetail(address);
    const formattedPrice = formatProductPrice(product.price, product.priceCurrency, product.highPrice);
    const hasStructured = Boolean(formattedPrice || product.brand || product.availability || product.sku || product.description);
    const kind = (product.heroImage || hasStructured) ? "post" : "link";
    const detail = shortened([formattedPrice, product.brand || merchant].filter(Boolean).join(" · ") || hostDetail(address), 28);
    const title = (formattedPrice && !name.includes(formattedPrice) ? `${name} — ${formattedPrice}` : name).slice(0, 300);

    const summaryLines = [name];
    if (product.brand) summaryLines.push(`Brand: ${product.brand}`);
    if (formattedPrice) summaryLines.push(`Price: ${formattedPrice}`);
    if (product.availability) summaryLines.push(`Availability: ${product.availability}`);
    if (merchant) summaryLines.push(`Store: ${merchant}`);
    if (product.sku) summaryLines.push(`SKU: ${product.sku}`);
    if (product.description) {
      summaryLines.push("");
      summaryLines.push(product.description.slice(0, 2000));
    }
    const text = summaryLines.join("\n").slice(0, MAXIMUM_LIVE_ARTICLE_LENGTH);

    const currency = collapsed(product.priceCurrency)?.toUpperCase().slice(0, 16) || "";
    const rawSnapshot = {
      price: formattedPrice || collapsed(product.price),
      currency,
      brand: collapsed(product.brand),
      merchant,
      sku: collapsed(product.sku),
      availability: collapsed(product.availability),
    };
    const structuredProduct = {};
    for (const [key, limit] of [
      ["price", 200],
      ["currency", 16],
      ["brand", 200],
      ["merchant", 200],
      ["sku", 200],
      ["availability", 200],
    ]) {
      const value = rawSnapshot[key];
      if (value) structuredProduct[key] = value.slice(0, limit);
    }

    return {
      family: "posts-and-cards",
      kind,
      source: "site",
      site: "product",
      label: "Product",
      detail,
      address,
      title,
      media: isWebAddress(product.heroImage) ? [{ kind: "image", address: product.heroImage }] : [],
      text,
      ...(Object.keys(structuredProduct).length > 0 ? { product: structuredProduct } : {}),
    };
  }

  function collectMicrodataProductScopes(limit = 32) {
    const root = document.body ?? document.documentElement;
    if (!root) return [];
    const scopes = [];
    let inspected = 0;
    let stopped = false;
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT, {
      acceptNode(node) {
        if (++inspected > 32_768 || scopes.length >= limit) {
          stopped = true;
          return NodeFilter.FILTER_ACCEPT;
        }
        return isProductMicrodataElement(node) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
      },
    });
    while (scopes.length < limit) {
      const element = walker.nextNode();
      if (stopped || !element) break;
      scopes.push(element);
    }
    return scopes;
  }

  /** Recognizes products from hovered Microdata cards, JSON-LD, OpenGraph, and Amazon DOM with zero host permissions. */
  function productCandidatesAt(path) {
    const currentCanonical = canonicalizeProductURL(location.href);
    if (!currentCanonical) return [];

    // 1. Hovered Microdata product card linking to another product page.
    const hoveredCard = path.find((node) => isProductMicrodataElement(node));
    let cachedScopes = null;
    const getMicrodataScopes = () => {
      if (!cachedScopes) cachedScopes = collectMicrodataProductScopes(32);
      return cachedScopes;
    };
    if (hoveredCard) {
      const cardData = extractMicrodataProduct(hoveredCard, { isCard: true });
      const cardURL = cardData?.url ? canonicalizeProductURL(cardData.url) : null;
      if (cardURL && (cardURL !== currentCanonical || getMicrodataScopes().length > 1)) {
        const candidate = buildProductCandidate(cardData, cardURL);
        if (candidate) return [candidate];
      }
    }

    // 2. Page-level JSON-LD, Microdata, OpenGraph, and Amazon DOM signals.
    const { product: jsonLd, sawItemList } = extractJsonLdProduct(currentCanonical);
    let microdata = null;
    if (!jsonLd) {
      const microdataScopes = getMicrodataScopes();
      for (const scope of microdataScopes) {
        const parsed = extractMicrodataProduct(scope);
        const scopedURL = parsed?.url ? canonicalizeProductURL(parsed.url) : null;
        if (!scopedURL) {
          if (microdataScopes.length === 1 && !sawItemList) microdata = parsed;
          break;
        }
        if (scopedURL === currentCanonical) {
          microdata = parsed;
          break;
        }
      }
    }
    const og = extractOpenGraphProduct();
    const amazon = (!jsonLd && !microdata) ? extractAmazonDomProduct(currentCanonical) : null;

    if (!jsonLd && !microdata && !og.hasSignal && !amazon) return [];

    const primary = jsonLd ?? microdata ?? amazon ?? {};
    const validCanonicalLinkRaw = validCanonicalLinkRawURL(currentCanonical);
    const canonicalLinkHref = document.querySelector("link[rel='canonical']")?.getAttribute("href");
    const canonicalLinkRef = validCanonicalLinkRaw ? canonicalizeProductURL(validCanonicalLinkRaw) : null;
    const primaryListingConflict = Boolean(
      primary.hasListingConflict ||
      (primary.url && (
        !isAllowedPageProductURL(primary.url, location.href) ||
        isConflictingSameOriginListing(classifyProductURLRelation(primary.url, currentCanonical))
      )),
    );
    const primaryListing = primaryListingConflict ? {} : primary;
    const primaryRefs = Array.from(new Set(
      [primaryListing.url, primaryListing.pageIdentityURL, primaryListing.offerURL]
        .filter((raw) => raw && isAllowedPageProductURL(raw, location.href))
        .map((raw) => canonicalizeProductURL(raw))
        .filter(Boolean),
    ));
    const ogHasAnchoredPage = Boolean(canonicalLinkRef || primaryRefs.length > 0);
    const ogAllowedRefs = [currentCanonical, canonicalLinkRef, ...primaryRefs].filter(Boolean);
    const ogPathMismatch = Boolean(
      og.url &&
      ogHasAnchoredPage &&
      isAllowedPageProductURL(og.url, location.href) &&
      !ogAllowedRefs.some((ref) => {
        const rel = classifyProductURLRelation(og.url, ref);
        return Boolean(rel && rel.sameOrigin && rel.samePath && !isConflictingSameOriginListing(rel));
      }),
    );
    const ogListingConflict = Boolean(
      og.url && (
        !isAllowedPageProductURL(og.url, location.href) ||
        isConflictingSameOriginListing(classifyProductURLRelation(og.url, currentCanonical)) ||
        ogPathMismatch
      ),
    );
    const pageCanonical = (() => {
      if (validCanonicalLinkRaw && isCanonicalReferenceURL(validCanonicalLinkRaw, currentCanonical)) {
        const canonical = canonicalizeProductURL(validCanonicalLinkRaw);
        return canonical ? applyBrowserVariantParams(canonical, currentCanonical) : null;
      }
      return null;
    })();
    const primaryVariantConflict = Boolean(
      primary.hasVariantConflict ||
      (primary.url && hasConflictingVariantParam(primary.url, currentCanonical)) ||
      (primary.url && pageCanonical && hasConflictingVariantParam(primary.url, pageCanonical)) ||
      (!primary.explicitURL && primary.pageIdentityURL && hasConflictingVariantParam(primary.pageIdentityURL, currentCanonical)) ||
      (!primary.explicitURL && primary.pageIdentityURL && pageCanonical && hasConflictingVariantParam(primary.pageIdentityURL, pageCanonical)),
    );
    const primarySource = (primaryListingConflict || primaryVariantConflict) ? {} : primary;
    const ogVariantCheckRefs = [
      currentCanonical,
      pageCanonical,
      primarySource.url,
      primarySource.pageIdentityURL,
      primarySource.offerURL,
    ].filter((raw) => raw && isAllowedPageProductURL(raw, location.href));
    const ogVariantConflict = Boolean(
      og.url && ogVariantCheckRefs.some((ref) => hasConflictingVariantParam(og.url, ref)),
    );
    const ogListing = ogListingConflict ? {} : og;
    const ogSource = (ogListingConflict || ogVariantConflict) ? {} : og;
    const hasPrimaryPrice = hasUsablePriceValue(primarySource.price);
    const canBorrowOgCurrency = Boolean(
      hasPrimaryPrice &&
      !primarySource.priceCurrency &&
      ogSource.priceCurrency &&
      currencySymbolMatchesPriceText(primarySource.price, ogSource.priceCurrency) &&
      (!hasUsablePriceValue(primarySource.highPrice) || currencySymbolMatchesPriceText(primarySource.highPrice, ogSource.priceCurrency)) &&
      (!hasUsablePriceValue(ogSource.price) || samePriceValue(ogSource.price, primarySource.price)),
    );
    const mergedPrice = hasPrimaryPrice ? primarySource.price : ((ogSource.price || undefined) ?? amazon?.price);
    const mergedHighPrice = hasPrimaryPrice ? primarySource.highPrice : undefined;
    const mergedPriceCurrency = hasPrimaryPrice
      ? (primarySource.priceCurrency || (canBorrowOgCurrency ? ogSource.priceCurrency : ""))
      : (hasUsablePriceValue(ogSource.price) ? (ogSource.priceCurrency || "") : "");
    const merged = {
      name: primarySource.name || ogSource.name || primaryListing.name || ogListing.name || collapsed(document.title),
      brand: primarySource.brand || ogSource.brand || primaryListing.brand || ogListing.brand || amazon?.brand || "",
      price: mergedPrice,
      highPrice: mergedHighPrice,
      priceCurrency: mergedPriceCurrency,
      availability: primarySource.availability || amazon?.availability || "",
      sku: primarySource.sku || "",
      heroImage: primarySource.heroImage || ogSource.heroImage || amazon?.heroImage || null,
      description: primarySource.description || ogSource.description || primaryListing.description || ogListing.description || "",
      merchant: ogListing.merchant || amazon?.merchant || "",
    };

    const canonicalHref = canonicalLinkHref;
    const shouldPreferCanonicalOverPrimaryURL = (() => {
      if (!primaryListing.url || !canonicalHref) return false;
      if (!isAllowedPageProductURL(primaryListing.url, location.href) || !isAllowedPageProductURL(canonicalHref, location.href)) {
        return false;
      }
      const primaryRel = classifyProductURLRelation(primaryListing.url, currentCanonical);
      if (!primaryRel || !primaryRel.sameOrigin || !primaryRel.samePath || isConflictingSameOriginListing(primaryRel)) {
        return false;
      }
      const canonicalRel = classifyProductURLRelation(canonicalHref, currentCanonical);
      if (
        !canonicalRel ||
        !canonicalRel.sameOrigin ||
        canonicalRel.samePath ||
        isConflictingSameOriginListing(canonicalRel) ||
        canonicalRel.variantRelation === "conflict"
      ) {
        return false;
      }
      const canonicalVsPrimaryRel = classifyProductURLRelation(canonicalHref, primaryListing.url);
      if (
        !canonicalVsPrimaryRel ||
        isConflictingSameOriginListing(canonicalVsPrimaryRel) ||
        canonicalVsPrimaryRel.variantRelation === "conflict"
      ) {
        return false;
      }
      if (!addsMissingVariantParam(canonicalHref, primaryListing.url)) return false;
      const primaryParsed = parseURL(canonicalizeProductURL(primaryListing.url) ?? primaryListing.url, document.baseURI);
      const canonicalParsed = parseURL(canonicalizeProductURL(canonicalHref) ?? canonicalHref, document.baseURI);
      if (!primaryParsed || !canonicalParsed) return false;
      const primaryHash = hashRouteOf(primaryParsed);
      if (primaryHash && hashRouteOf(canonicalParsed) !== primaryHash) return false;
      const canonicalNonVariants = paramValueMap(canonicalParsed, { excludeVariants: true, sortValues: true });
      for (const key of paramValueMap(primaryParsed, { excludeVariants: true, sortValues: true }).keys()) {
        if (!canonicalNonVariants.has(key)) return false;
      }
      return true;
    })();
    const candidateRawURL = [
      shouldPreferCanonicalOverPrimaryURL ? canonicalHref : primaryListing.url,
      shouldPreferCanonicalOverPrimaryURL ? primaryListing.url : canonicalHref,
      primaryListing.pageIdentityURL && isCanonicalPathAlias(primaryListing.pageIdentityURL, currentCanonical)
        ? primaryListing.pageIdentityURL
        : null,
      ogSource.url,
      primaryListing.pageIdentityURL,
    ].find((raw) => {
      if (!raw || !isAllowedPageProductURL(raw, location.href)) return false;
      const rel = classifyProductURLRelation(raw, currentCanonical);
      if (!rel || isConflictingSameOriginListing(rel)) return false;
      if (!rel.samePath && rel.variantRelation === "conflict") return false;
      if (pageCanonical && hasConflictingVariantParam(raw, pageCanonical)) return false;
      return true;
    });
    let address = (candidateRawURL ? canonicalizeProductURL(candidateRawURL) : null) ?? currentCanonical;
    const currentParsed = parseURL(currentCanonical);
    const addressParsed = parseURL(address);
    const addressRelation = candidateRawURL ? classifyProductURLRelation(address, currentCanonical) : null;
    if (
      candidateRawURL &&
      addressParsed &&
      currentParsed &&
      addressRelation &&
      addressRelation.sameOrigin &&
      addressRelation.samePath &&
      !isConflictingSameOriginListing(addressRelation)
    ) {
      const rebuilt = new URL(`${addressParsed.origin}${addressParsed.pathname}`);
      const incrementPairCount = (map, key, value) => {
        let valueCounts = map.get(key);
        if (!valueCounts) {
          valueCounts = new Map();
          map.set(key, valueCounts);
        }
        valueCounts.set(value, (valueCounts.get(value) ?? 0) + 1);
      };
      const consumePairCount = (map, key, value) => {
        const valueCounts = map.get(key);
        if (!valueCounts) return false;
        const available = valueCounts.get(value) ?? 0;
        if (available <= 0) return false;
        valueCounts.set(value, available - 1);
        return true;
      };
      const remainingCurrentCounts = new Map();
      for (const [key, value] of currentParsed.searchParams.entries()) {
        if (VARIANT_QUERY_PARAMS.includes(key.toLowerCase())) continue;
        incrementPairCount(remainingCurrentCounts, key, value);
      }
      const confirmedCounts = new Map();
      const confirmParamsFrom = (sourceParsed) => {
        if (!sourceParsed) return;
        const unmatchedPairs = [];
        for (const [key, value] of sourceParsed.searchParams.entries()) {
          if (VARIANT_QUERY_PARAMS.includes(key.toLowerCase())) continue;
          if (consumePairCount(remainingCurrentCounts, key, value)) {
            incrementPairCount(confirmedCounts, key, value);
          } else {
            unmatchedPairs.push([key, value]);
          }
        }
        for (const [key, value] of unmatchedPairs) {
          const lowerKey = key.toLowerCase();
          for (const currentKey of remainingCurrentCounts.keys()) {
            if (currentKey.toLowerCase() !== lowerKey) continue;
            if (consumePairCount(remainingCurrentCounts, currentKey, value)) {
              incrementPairCount(confirmedCounts, currentKey, value);
              break;
            }
          }
        }
      };
      confirmParamsFrom(addressParsed);
      if (primarySource.offerURL && isAllowedPageProductURL(primarySource.offerURL, location.href)) {
        const offerCanonical = canonicalizeProductURL(primarySource.offerURL);
        const offerParsed = offerCanonical ? parseURL(offerCanonical) : null;
        const offerRelation = offerCanonical ? classifyProductURLRelation(offerCanonical, currentCanonical) : null;
        if (
          offerParsed &&
          offerRelation &&
          offerRelation.sameOrigin &&
          offerRelation.samePath &&
          !isConflictingSameOriginListing(offerRelation)
        ) {
          confirmParamsFrom(offerParsed);
        }
      }
      for (const rawConfirmRef of [canonicalLinkRef, pageCanonical, primarySource.url, primarySource.pageIdentityURL]) {
        if (!rawConfirmRef || !isAllowedPageProductURL(rawConfirmRef, location.href)) continue;
        const confirmCanonical = canonicalizeProductURL(rawConfirmRef);
        const confirmParsed = confirmCanonical ? parseURL(confirmCanonical) : null;
        const confirmRelation = confirmCanonical ? classifyProductURLRelation(confirmCanonical, currentCanonical) : null;
        const confirmAddressRelation = confirmCanonical ? classifyProductURLRelation(confirmCanonical, address) : null;
        if (
          confirmParsed &&
          confirmRelation &&
          confirmRelation.sameOrigin &&
          confirmRelation.samePath &&
          !isConflictingSameOriginListing(confirmRelation) &&
          confirmRelation.variantRelation !== "conflict" &&
          confirmAddressRelation &&
          confirmAddressRelation.sameOrigin &&
          !isConflictingSameOriginListing(confirmAddressRelation) &&
          confirmAddressRelation.variantRelation !== "conflict"
        ) {
          confirmParamsFrom(confirmParsed);
        }
      }
      for (const [key, value] of currentParsed.searchParams.entries()) {
        if (VARIANT_QUERY_PARAMS.includes(key.toLowerCase())) continue;
        if (consumePairCount(confirmedCounts, key, value)) {
          rebuilt.searchParams.append(key, value);
        }
      }
      const currentVariantEntries = variantEntriesOf(currentParsed);
      const emittedVariantKeys = new Set(currentVariantEntries.map(([, lower]) => lower));
      for (const [key, , currentValue] of currentVariantEntries) {
        rebuilt.searchParams.append(key, currentValue);
      }
      const appendMissingVariantEntries = (sourceParsed) => {
        if (!sourceParsed) return;
        const addedKeys = [];
        for (const [key, lower, value] of variantEntriesOf(sourceParsed)) {
          if (emittedVariantKeys.has(lower)) continue;
          rebuilt.searchParams.append(key, value);
          addedKeys.push(lower);
        }
        for (const lower of addedKeys) {
          emittedVariantKeys.add(lower);
        }
      };
      if (addressRelation.variantRelation !== "conflict") {
        appendMissingVariantEntries(addressParsed);
      }
      for (const primarySourceVariantURL of [primarySource.url, primarySource.pageIdentityURL]) {
        if (!primarySourceVariantURL || !isAllowedPageProductURL(primarySourceVariantURL, location.href)) continue;
        const primarySourceCanonical = canonicalizeProductURL(primarySourceVariantURL);
        const primarySourceParsed = primarySourceCanonical ? parseURL(primarySourceCanonical) : null;
        const primarySourceAddressRel = primarySourceCanonical
          ? classifyProductURLRelation(primarySourceCanonical, address)
          : null;
        if (
          primarySourceParsed &&
          primarySourceAddressRel &&
          primarySourceAddressRel.sameOrigin &&
          !isConflictingSameOriginListing(primarySourceAddressRel) &&
          primarySourceAddressRel.variantRelation !== "conflict"
        ) {
          appendMissingVariantEntries(primarySourceParsed);
        }
      }
      if (pageCanonical) {
        const pageCanonicalParsed = parseURL(pageCanonical);
        const pageCanonicalAddressRel = classifyProductURLRelation(pageCanonical, address);
        if (
          pageCanonicalParsed &&
          pageCanonicalAddressRel &&
          pageCanonicalAddressRel.sameOrigin &&
          !isConflictingSameOriginListing(pageCanonicalAddressRel) &&
          pageCanonicalAddressRel.variantRelation !== "conflict"
        ) {
          appendMissingVariantEntries(pageCanonicalParsed);
        }
      }
      if (currentParsed.hash.startsWith("#/") || currentParsed.hash.startsWith("#!/")) {
        rebuilt.hash = currentParsed.hash;
      }
      address = canonicalizeProductURL(rebuilt.href, true) ?? currentCanonical;
    } else if (
      candidateRawURL &&
      addressRelation &&
      addressRelation.sameOrigin &&
      !addressRelation.samePath &&
      !isConflictingSameOriginListing(addressRelation) &&
      addressRelation.variantRelation !== "conflict"
    ) {
      address = applyBrowserVariantParams(address, currentCanonical);
      if (pageCanonical) {
        const pageCanonicalAddressRel = classifyProductURLRelation(pageCanonical, address);
        if (
          pageCanonicalAddressRel &&
          pageCanonicalAddressRel.sameOrigin &&
          !isConflictingSameOriginListing(pageCanonicalAddressRel) &&
          pageCanonicalAddressRel.variantRelation !== "conflict"
        ) {
          address = applyBrowserVariantParams(address, pageCanonical);
        }
      }
      for (const primarySourceVariantURL of [primarySource.url, primarySource.pageIdentityURL]) {
        if (!primarySourceVariantURL || !isAllowedPageProductURL(primarySourceVariantURL, location.href)) continue;
        const primarySourceCanonical = canonicalizeProductURL(primarySourceVariantURL);
        const primarySourceAddressRel = primarySourceCanonical
          ? classifyProductURLRelation(primarySourceCanonical, address)
          : null;
        if (
          primarySourceCanonical &&
          primarySourceAddressRel &&
          primarySourceAddressRel.sameOrigin &&
          !isConflictingSameOriginListing(primarySourceAddressRel) &&
          primarySourceAddressRel.variantRelation !== "conflict"
        ) {
          address = applyBrowserVariantParams(address, primarySourceCanonical);
        }
      }
    }

    const candidate = buildProductCandidate(merged, address);
    return candidate ? [candidate] : [];
  }

  function upgradeWikimediaImageAddress(address) {
    const url = parseURL(address);
    if (url?.origin !== "https://upload.wikimedia.org") return null;
    const segments = url.pathname.split("/");
    const [, namespace, project, directory, hash1, hash2, fileName, thumbName] = segments;
    if (segments.length !== 8 || namespace !== "wikipedia" || directory !== "thumb" ||
        !/^[a-z0-9_-]{1,32}$/i.test(project) || !/^[0-9a-f]$/i.test(hash1) ||
        !/^[0-9a-f]{2}$/i.test(hash2) || !hash2.toLowerCase().startsWith(hash1.toLowerCase()) ||
        !/\.(?:png|jpe?g|gif|webp)$/i.test(fileName) || !/\.(?:png|jpe?g|gif|webp)$/i.test(thumbName)) {
      return null;
    }
    const original = `https://upload.wikimedia.org/wikipedia/${project}/${hash1}/${hash2}/${fileName}`;
    return isWebAddress(original) ? original : null;
  }

  function canonicalPageURL() {
    const href = document.querySelector("link[rel='canonical']")?.getAttribute("href");
    const parsed = parseURL(href, location.href);
    return parsed && parsed.origin === location.origin ? parsed.href : location.href;
  }

  const MEDIAWIKI_SECTION_HEADING_SELECTOR = "h2, h3, h4";

  function mediaWikiSectionHeading(element) {
    if (element.matches(MEDIAWIKI_SECTION_HEADING_SELECTOR)) return element;
    if (element.matches(".mw-heading")) return element.querySelector(MEDIAWIKI_SECTION_HEADING_SELECTOR);
    if (element.localName === "section" && element.firstElementChild) {
      const child = element.firstElementChild;
      if (child.matches(MEDIAWIKI_SECTION_HEADING_SELECTOR)) return child;
      if (child.matches(".mw-heading")) return child.querySelector(MEDIAWIKI_SECTION_HEADING_SELECTOR);
    }
    return null;
  }

  function* mediaWikiSectionSiblings(start, headingLevel) {
    for (let sibling = start.nextElementSibling, count = 0; sibling && count < 1024; sibling = sibling.nextElementSibling, count++) {
      const heading = mediaWikiSectionHeading(sibling);
      if (heading && Number(heading.localName[1]) <= headingLevel) break;
      yield sibling;
    }
  }

  function buildMediaWikiSection(start, heading, articleBaseURL, articleTitle, extractionOptions) {
    const sectionId = heading.id || heading.querySelector(".mw-headline[id]")?.id;
    if (!sectionId) return null;
    const address = `${articleBaseURL}#${encodeURIComponent(sectionId.toWellFormed())}`;
    if (!isWebAddress(address)) return null;
    const sectionTitle = visibleHeadingText(heading, `${LIVE_ARTICLE_IGNORED_SELECTOR}, ${MW_IGNORED}, ${MW_STRIP_INLINE}`);
    if (!sectionTitle) return null;
    const sectionText = extractLiveArticleBlocks(
      mediaWikiSectionSiblings(start, Number(heading.localName[1])),
      { ...extractionOptions, minimumLength: 40 },
    );
    if (!sectionText) return null;
    return {
      family: "posts-and-cards",
      kind: "post",
      source: "site",
      site: "mediawiki",
      label: "Section",
      detail: shortened(sectionTitle, 24),
      address,
      title: (articleTitle ? `${articleTitle} — ${sectionTitle}` : sectionTitle).slice(0, 300),
      text: `${sectionTitle}\n\n${sectionText}`.slice(0, MAXIMUM_LIVE_ARTICLE_LENGTH),
    };
  }

  function mediaWikiSectionAt(root, path, articleBaseURL, articleTitle, extractionOptions) {
    const clicked = path.find((node) => node instanceof Element && node !== root && root.contains(node));
    if (!clicked) return null;
    const wrappedSection = path.find(
      (node) => node instanceof Element && node !== root && root.contains(node) && node.localName === "section",
    );
    if (wrappedSection?.firstElementChild) {
      const heading = mediaWikiSectionHeading(wrappedSection.firstElementChild);
      if (heading) {
        return buildMediaWikiSection(wrappedSection.firstElementChild, heading, articleBaseURL, articleTitle, extractionOptions);
      }
    }
    let sibling = clicked;
    while (sibling.parentElement !== root) sibling = sibling.parentElement;
    for (let steps = 0; sibling && steps < 1024; sibling = sibling.previousElementSibling, steps++) {
      const heading = mediaWikiSectionHeading(sibling);
      if (!heading) continue;
      return buildMediaWikiSection(sibling, heading, articleBaseURL, articleTitle, extractionOptions);
    }
    return null;
  }

  /** Built-in zero-permission recognizers for reading and research sites. */
  function readingSiteCandidatesAt(path, x = null, y = null) {
    const host = normalizeHost(location.hostname) ?? "";
    const results = [];

    // 1. Hacker News (news.ycombinator.com)
    if (host === "news.ycombinator.com") {
      const commentRow = path.find((node) => node instanceof Element && node.matches("tr.athing.comtr"));
      if (commentRow && /^\d+$/.test(commentRow.id)) {
        const author = collapsed(commentRow.querySelector(".hnuser")?.textContent);
        const bodyEl = commentRow.querySelector(".commtext");
        const text = (bodyEl?.innerText ?? bodyEl?.textContent ?? "").trim();
        if (text) {
          results.push({
            family: "posts-and-cards",
            kind: "post",
            source: "site",
            site: "hackernews",
            label: "Comment",
            detail: author ? `${author} · HN` : "HN",
            address: `https://news.ycombinator.com/item?id=${commentRow.id}`,
            title: author ? `${author} on Hacker News` : "Comment on Hacker News",
            text,
          });
        }
      }

      let storyRow = path.find((node) => node instanceof Element && node.matches("tr.athing:not(.comtr)"));
      if (!storyRow) {
        const enclosingTr = path.find((node) => node instanceof Element && node.localName === "tr");
        if (enclosingTr?.previousElementSibling?.matches?.("tr.athing:not(.comtr)")) {
          storyRow = enclosingTr.previousElementSibling;
        }
      }
      if (!storyRow && location.pathname === "/item") {
        storyRow = document.querySelector(".fatitem tr.athing:not(.comtr)");
      }
      if (storyRow) {
        const storyId = /^\d+$/.test(storyRow.id) ? storyRow.id : null;
        const titleLink = storyRow.querySelector(".titleline > a[href], a.titlelink[href]");
        const storyTitle = collapsed(titleLink?.textContent);
        const storyHref = titleLink ? parseURL(titleLink.getAttribute("href"), location.href)?.href : null;
        const isInternalItem = Boolean(storyHref && /^https:\/\/news\.ycombinator\.com\/item\?id=\d+/i.test(storyHref));

        const subtextRow = storyRow.nextElementSibling;
        const commentLinkText = subtextRow
          ? matchingElements(subtextRow, "a[href^='item?id=']")
              .map((a) => collapsed(a.textContent))
              .find((label) => /\d+\s+comments?|discuss/i.test(label)) ?? ""
          : "";

        if (storyHref && isWebAddress(storyHref) && !isInternalItem) {
          results.push({
            family: "posts-and-cards",
            kind: "link",
            source: "site",
            site: "hackernews",
            label: "Article",
            detail: hostDetail(storyHref),
            address: storyHref,
            title: storyTitle || undefined,
          });
        }
        if (storyId) {
          results.push({
            family: "posts-and-cards",
            kind: "link",
            source: "site",
            site: "hackernews",
            label: "Discussion",
            detail: commentLinkText ? `HN · ${commentLinkText}` : "HN",
            address: `https://news.ycombinator.com/item?id=${storyId}`,
            title: storyTitle ? `${storyTitle} — Hacker News` : "Hacker News discussion",
          });
        }
      }
      return results;
    }

    // 2. arXiv & Highwire Press scholarly papers (citation_title / citation_pdf_url)
    const isArxiv = host === "arxiv.org" || host.endsWith(".arxiv.org");
    const arxivMatch = isArxiv
      ? /^\/(?:abs|pdf|html)\/((?:\d{4}\.\d{4,5}|[a-z-]+(?:\.[A-Z]{2})?\/\d{7})(?:v\d+)?)(?:\.pdf)?$/i.exec(location.pathname)
      : null;
    const arxivId = arxivMatch?.[1] ?? null;

    const citationTitle = collapsed(document.querySelector("meta[name='citation_title']")?.getAttribute("content"));
    const citationAuthors = matchingElements(document, "meta[name='citation_author']")
      .map((meta) => collapsed(meta.getAttribute("content")))
      .filter(Boolean);
    const citationPdfRaw = document.querySelector("meta[name='citation_pdf_url']")?.getAttribute("content");
    const citationPdf = citationPdfRaw ? parseURL(citationPdfRaw, document.baseURI)?.href ?? null : null;
    const citationDate = collapsed(
      document.querySelector("meta[name='citation_date'], meta[name='citation_publication_date']")?.getAttribute("content"),
    );
    const citationYear = /\b(19|20)\d{2}\b/.exec(citationDate)?.[0] ?? "";

    if (arxivId) {
      const canonicalAbs = `https://arxiv.org/abs/${arxivId}`;
      const pdfURL = citationPdf && isWebAddress(citationPdf) ? citationPdf : `https://arxiv.org/pdf/${arxivId}.pdf`;
      const headingTitle = collapsed(document.querySelector("h1.title")?.textContent).replace(/^Title:\s*/i, "");
      const paperTitle = citationTitle || headingTitle || collapsed(document.title) || `arXiv:${arxivId}`;
      const abstractText = collapsed(document.querySelector("blockquote.abstract")?.textContent).replace(/^Abstract:\s*/i, "");
      const authorLine = citationAuthors.length > 0 ? `\n${citationAuthors.join(", ")}` : "";
      results.push({
        family: "posts-and-cards",
        kind: abstractText ? "post" : "link",
        source: "site",
        site: "arxiv",
        label: "Paper",
        detail: `arXiv:${arxivId}`,
        address: canonicalAbs,
        title: paperTitle,
        ...(abstractText ? { text: `${paperTitle}${authorLine}\n\n${abstractText}` } : {}),
      });
      results.push({
        family: "links",
        kind: "link",
        source: "site",
        site: "arxiv",
        label: "PDF",
        detail: `${arxivId}.pdf`,
        address: pdfURL,
        title: `${paperTitle} (PDF)`,
      });
      return results;
    }

    if (citationTitle || (citationPdf && isWebAddress(citationPdf))) {
      const paperTitle =
        citationTitle ||
        collapsed(document.querySelector("meta[property='og:title']")?.getAttribute("content")) ||
        collapsed(document.title);
      const abstractText = collapsed(
        document.querySelector("meta[name='citation_abstract'], meta[name='dc.description']")?.getAttribute("content"),
      );
      const firstAuthor = citationAuthors[0] ?? "";
      const detail = firstAuthor
        ? shortened(citationYear ? `${firstAuthor}, ${citationYear}` : firstAuthor, 24)
        : hostDetail(location.href);
      const authorLine = citationAuthors.length > 0 ? `\n${citationAuthors.join(", ")}` : "";
      results.push({
        family: "posts-and-cards",
        kind: abstractText ? "post" : "link",
        source: "site",
        site: "scholarly",
        label: "Paper",
        detail,
        address: location.href,
        title: paperTitle || undefined,
        ...(abstractText ? { text: `${paperTitle}${authorLine}\n\n${abstractText}` } : {}),
      });
      if (citationPdf && isWebAddress(citationPdf) && citationPdf !== location.href) {
        results.push({
          family: "links",
          kind: "link",
          source: "site",
          site: "scholarly",
          label: "PDF",
          detail: "PDF",
          address: citationPdf,
          title: paperTitle ? `${paperTitle} (PDF)` : undefined,
        });
      }
      return results;
    }

    // 3. Direct PDF viewer pages
    const isPdfViewer =
      document.contentType === "application/pdf" ||
      (/\.pdf$/i.test(location.pathname) && Boolean(document.querySelector("embed[type='application/pdf']")));
    if (isPdfViewer && isWebAddress(location.href)) {
      const fileName = decodedFileName(location.pathname.split("/").pop() ?? "");
      const cleanTitle = collapsed(document.title) || fileName || "PDF document";
      results.push({
        family: "links",
        kind: "link",
        source: "site",
        site: "pdf",
        label: "PDF",
        detail: shortened(fileName || hostDetail(location.href), 24),
        address: location.href,
        title: cleanTitle,
      });
      return results;
    }

    // 4. Substack (substack.com and custom-domain Substack publications)
    const isSubstack =
      host === "substack.com" ||
      host.endsWith(".substack.com") ||
      /substack/i.test(document.querySelector("meta[name='generator']")?.getAttribute("content") ?? "") ||
      Boolean(document.querySelector("link[href*='substackcdn.com']"));
    if (isSubstack) {
      const publication =
        collapsed(document.querySelector("meta[property='og:site_name']")?.getAttribute("content")) ||
        hostDetail(location.href);

      const previewCard = path.find(
        (node) => node instanceof Element && node.matches(".post-preview, .portable-archive-post, [data-testid='post-preview']"),
      );
      if (previewCard) {
        const cardLink = previewCard.querySelector("a[href*='/p/']");
        const cardURL = cardLink ? parseURL(cardLink.getAttribute("href"), document.baseURI)?.href : null;
        if (cardURL && isWebAddress(cardURL)) {
          const cardTitle =
            collapsed(previewCard.querySelector(".post-preview-title, h1, h2, h3")?.textContent) ||
            collapsed(cardLink.textContent);
          results.push({
            family: "posts-and-cards",
            kind: "link",
            source: "site",
            site: "substack",
            label: "Essay",
            detail: shortened(publication, 24),
            address: cardURL,
            title: cardTitle ? shortened(cardTitle, 200) : undefined,
          });
          return results;
        }
      }

      const noteCard = path.find(
        (node) => node instanceof Element && node.matches("[data-testid='note'], .feed-item-body"),
      );
      if (noteCard) {
        const noteLink = noteCard.querySelector("a[href*='/note/']");
        const noteURL = noteLink ? parseURL(noteLink.getAttribute("href"), document.baseURI)?.href : location.href;
        const noteAuthor = collapsed(noteCard.querySelector("[data-testid='author-name'], .author-name")?.textContent);
        const noteBody = (noteCard.querySelector(".feed-comment-body, .body, p")?.innerText ?? noteCard.innerText ?? "").trim();
        if (noteURL && isWebAddress(noteURL) && noteBody) {
          results.push({
            family: "posts-and-cards",
            kind: "post",
            source: "site",
            site: "substack",
            label: "Note",
            detail: noteAuthor ? shortened(noteAuthor, 24) : "Substack",
            address: noteURL,
            title: noteAuthor ? `${noteAuthor} on Substack` : "Substack Note",
            text: noteBody,
          });
          return results;
        }
      }

      const visiblePostHeading = firstVisibleHeadingText(document, "h1.post-title, h1[class*='post-title']");
      if (/^\/p\/[^/]+/.test(location.pathname) || visiblePostHeading) {
        const canonical = parseURL(document.querySelector("link[rel='canonical']")?.getAttribute("href"), document.baseURI)?.href;
        const essayURL = canonical && isWebAddress(canonical) ? canonical : location.href;
        const essayTitle =
          visiblePostHeading ||
          collapsed(document.querySelector("meta[property='og:title']")?.getAttribute("content")) ||
          collapsed(document.title);
        const bodyRoot = document.querySelector(".body.markup, .available-content");
        const subtitle = firstVisibleHeadingText(document, "h3.subtitle, .subtitle");
        const bodyText = bodyRoot
          ? extractLiveArticleText(bodyRoot, { minimumLength: 140, leadingTitle: essayTitle })
          : null;
        const headerLines = [essayTitle, subtitle].filter(Boolean).join("\n");
        const fullText = bodyText ? (headerLines ? `${headerLines}\n\n${bodyText}` : bodyText) : null;
        results.push({
          family: "posts-and-cards",
          kind: fullText ? "post" : "link",
          source: "site",
          site: "substack",
          label: "Essay",
          detail: fullText ? wordCountDetail(fullText) : shortened(publication, 24),
          address: essayURL,
          title: essayTitle || undefined,
          ...(fullText ? { text: fullText } : {}),
        });
      }
    }

    const generator = document.querySelector("meta[name='generator']")?.getAttribute("content") ?? "";

    // 5. MediaWiki
    const wikiRoot = document.querySelector("#mw-content-text .mw-parser-output");
    if (/mediawiki/i.test(generator) || wikiRoot) {
      const directMedia = path.find(
        (node) => node instanceof HTMLImageElement || node instanceof HTMLVideoElement || node instanceof HTMLAudioElement,
      );
      let pointedImage = directMedia instanceof HTMLImageElement ? directMedia : null;
      if (!pointedImage && !directMedia && typeof x === "number" && typeof y === "number" &&
          !(path.length <= 2 && (path[0] === document.body || path[0] === document.documentElement))) {
        const topMedia = document.elementsFromPoint(x, y).find(
          (node) => node instanceof HTMLImageElement || node instanceof HTMLVideoElement || node instanceof HTMLAudioElement,
        );
        if (topMedia instanceof HTMLImageElement) pointedImage = topMedia;
      }
      const upgraded = upgradeWikimediaImageAddress(bestImageAddress(pointedImage) || pointedImage?.currentSrc || pointedImage?.src);
      if (upgraded) {
        results.push({
          family: "media",
          kind: "image",
          source: "site",
          site: "mediawiki",
          label: "Image",
          detail: dimensionsDetail(pointedImage) || "Wikimedia",
          address: upgraded,
          title: collapsed(pointedImage.alt).slice(0, 300) || undefined,
        });
      }

      const articleBaseURL = canonicalPageURL().split("#")[0];
      if (isWebAddress(articleBaseURL)) {
        const articleTitle =
          firstVisibleHeadingText(
            document,
            "#firstHeading, h1.firstHeading, h1.page-header__title",
            `${LIVE_ARTICLE_IGNORED_SELECTOR}, ${MW_IGNORED}, ${MW_STRIP_INLINE}`,
          ) ||
          collapsed(document.querySelector("meta[property='og:title']")?.getAttribute("content")) ||
          collapsed(document.title);
        const wikiName = collapsed(document.querySelector("meta[property='og:site_name']")?.getAttribute("content")) ||
          hostDetail(location.href);
        const extractionOptions = { extraIgnoredSelector: MW_IGNORED, stripInlineSelector: MW_STRIP_INLINE, formatCode: true };
        const section = wikiRoot && mediaWikiSectionAt(wikiRoot, path, articleBaseURL, articleTitle, extractionOptions);
        if (section) results.push(section);
        const fullText = extractLiveArticleText(wikiRoot, { ...extractionOptions, minimumLength: 140, leadingTitle: articleTitle });
        results.push({
          family: "posts-and-cards",
          kind: fullText ? "post" : "link",
          source: "site",
          site: "mediawiki",
          label: "Article",
          detail: fullText ? wordCountDetail(fullText) : shortened(wikiName, 24),
          address: articleBaseURL,
          title: articleTitle.slice(0, 300) || undefined,
          ...(fullText ? { text: fullText } : {}),
        });
      }
      return results;
    }

    // 6. TV Tropes
    if (host === "tvtropes.org" || host.endsWith(".tvtropes.org")) {
      const article = document.querySelector("#main-article");
      if (article) {
        const canonicalURL = canonicalPageURL();
        const pageTitle =
          firstVisibleHeadingText(
            document,
            "h1.entry-title, h1[itemprop='headline'], h1",
            `${LIVE_ARTICLE_IGNORED_SELECTOR}, ${TVT_IGNORED}`,
          ) ||
          collapsed(document.title).replace(/ - TV Tropes$/i, "");
        const isMainTrope = /\/pmwiki\/pmwiki\.php\/Main\//i.test(location.pathname);
        const folder = path.find((node) => node instanceof Element && node.matches(".folder") && article.contains(node));
        const folderText = extractLiveArticleText(folder, { minimumLength: 40, extraIgnoredSelector: TVT_IGNORED });
        if (folderText) {
          const labelElement = folder.previousElementSibling;
          const folderLabel = labelElement?.matches(".folderlabel") ? collapsed(labelElement.textContent) : "";
          results.push({
            family: "posts-and-cards",
            kind: "text",
            source: "site",
            site: "tvtropes",
            label: "Folder",
            detail: folderLabel ? shortened(folderLabel, 24) : wordCountDetail(folderText),
            title: (pageTitle && folderLabel ? `${pageTitle} — ${folderLabel}` : (folderLabel || pageTitle || "TV Tropes folder")).slice(0, 300),
            text: (folderLabel ? `${folderLabel}\n\n${folderText}` : folderText).slice(0, MAXIMUM_LIVE_ARTICLE_LENGTH),
          });
        }

        if (isWebAddress(canonicalURL)) {
          const fullText = extractLiveArticleText(article, { minimumLength: 140, leadingTitle: pageTitle, extraIgnoredSelector: TVT_IGNORED });
          results.push({
            family: "posts-and-cards",
            kind: fullText ? "post" : "link",
            source: "site",
            site: "tvtropes",
            label: isMainTrope ? "Trope" : "Article",
            detail: fullText ? wordCountDetail(fullText) : "TV Tropes",
            address: canonicalURL,
            title: pageTitle.slice(0, 300) || undefined,
            ...(fullText ? { text: fullText } : {}),
          });
        }
        return results;
      }
    }

    // 7. Stack Exchange
    if ((STACK_EXCHANGE_HOSTS.has(host) || host.endsWith(".stackexchange.com")) && document.querySelector("#question, .answer")) {
      const canonicalURL = canonicalPageURL();
      const questionTitle =
        firstVisibleHeadingText(
          document,
          "#question-header h1, h1[itemprop='name']",
          `${LIVE_ARTICLE_IGNORED_SELECTOR}, ${SE_IGNORED}`,
        ) ||
        collapsed(document.title);
      const siteLabel = collapsed(document.querySelector("meta[property='og:site_name']")?.getAttribute("content")) ||
        hostDetail(location.href);
      const extractionOptions = { minimumLength: 20, extraIgnoredSelector: SE_IGNORED, formatCode: true };
      const answer = path.find((node) => node instanceof Element && node.matches(".answer"));
      if (answer) {
        const datasetId = answer.dataset?.answerid ?? "";
        const answerId = /^\d+$/.test(datasetId) ? datasetId : /^answer-(\d+)$/.exec(answer.id)?.[1];
        const shareLink = answer.querySelector(".js-post-menu a.js-share-link[href], a.js-share-link[href]")?.getAttribute("href");
        const parsedShare = parseURL(shareLink, location.href);
        const validShare = parsedShare && parsedShare.origin === location.origin &&
          /^\/(?:a\/\d+|questions\/\d+\/[^/]+\/\d+)/.test(parsedShare.pathname)
          ? parsedShare.href
          : null;
        const answerURL = validShare ?? (answerId ? `${location.origin}/a/${answerId}` : null);
        const answerBody = extractLiveArticleText(answer.querySelector(".s-prose, .js-post-body"), extractionOptions);
        const author = collapsed((answer.querySelector(".post-signature:last-of-type .user-details a") ??
          answer.querySelector(".user-details a"))?.textContent);
        if (isWebAddress(answerURL) && answerBody) {
          const text = `${questionTitle ? `${questionTitle}\n` : ""}${author ? `Answer by ${author}\n\n` : ""}${answerBody}`;
          results.push({
            family: "posts-and-cards",
            kind: "post",
            source: "site",
            site: "stackexchange",
            label: "Answer",
            detail: shortened(author ? `${author} · ${siteLabel}` : siteLabel, 24),
            address: answerURL,
            title: (questionTitle ? `Answer to ${questionTitle}` : "Stack Exchange answer").slice(0, 300),
            text: text.slice(0, MAXIMUM_LIVE_ARTICLE_LENGTH),
          });
        }
      }

      if (isWebAddress(canonicalURL)) {
        const questionBody = extractLiveArticleText(document.querySelector("#question .s-prose, #question .js-post-body"), extractionOptions);
        const fullQuestionText = questionBody && (questionTitle ? `${questionTitle}\n\n${questionBody}` : questionBody)
          .slice(0, MAXIMUM_LIVE_ARTICLE_LENGTH);
        results.push({
          family: "posts-and-cards",
          kind: questionBody ? "post" : "link",
          source: "site",
          site: "stackexchange",
          label: "Question",
          detail: fullQuestionText ? wordCountDetail(fullQuestionText) : shortened(siteLabel, 24),
          address: canonicalURL,
          title: questionTitle.slice(0, 300) || undefined,
          ...(fullQuestionText ? { text: fullQuestionText } : {}),
        });
      }
      return results;
    }

    // 8. Discourse
    if (/discourse/i.test(generator) || document.querySelector("meta[name='discourse_theme_id'], #main-outlet .topic-post article[data-post-id]")) {
      const topicTitle = collapsed(document.querySelector("h1 a.fancy-title, .fancy-title, h1.topic-title")?.textContent) ||
        collapsed(document.querySelector("meta[property='og:title']")?.getAttribute("content")) ||
        collapsed(document.title);
      const topicURL = parseURL(canonicalPageURL(), location.href);
      if (!topicURL || topicURL.origin !== location.origin) return results;
      topicURL.pathname = topicURL.pathname.replace(/^(\/t\/[^/]+\/\d+)\/\d+$/, "$1");
      const canonicalTopicURL = topicURL.href;
      const extractionOptions = { minimumLength: 20, extraIgnoredSelector: DISCOURSE_IGNORED, formatCode: true };
      const post = path.find((node) => node instanceof Element && node.matches("article[data-post-id], .topic-post"));
      if (post) {
        const postArticle = post.matches("article[data-post-id]") ? post : post.querySelector("article[data-post-id]") ?? post;
        const postNumber = postArticle.getAttribute("data-post-number");
        const permalinkEl = postArticle.querySelector(".post-infos a.post-date[href], .topic-meta-data a.post-date[href], a.post-date[href], a.post-info[href]");
        const permalink = permalinkEl && !permalinkEl.closest(".cooked") ? permalinkEl.getAttribute("href") : null;
        const parsedPermalink = parseURL(permalink, location.href);
        let postURL = parsedPermalink && parsedPermalink.origin === location.origin && /^\/t\/(?:[^/]+\/)?\d+\/\d+/.test(parsedPermalink.pathname)
          ? parsedPermalink.href
          : null;
        if (!postURL && postNumber && /^\d+$/.test(postNumber) && postNumber !== "1") {
          const fallback = new URL(canonicalTopicURL);
          fallback.pathname = `${fallback.pathname.replace(/\/$/, "")}/${postNumber}`;
          postURL = fallback.href;
        }
        const author = collapsed(postArticle.querySelector(".names .username a, .names .first a")?.textContent);
        const postBody = extractLiveArticleText(postArticle.querySelector(".cooked"), extractionOptions);
        if (postURL && postURL !== canonicalTopicURL && isWebAddress(postURL) && postBody) {
          const text = topicTitle ? `${topicTitle}${author ? ` — @${author}` : ""}\n\n${postBody}` : postBody;
          results.push({
            family: "posts-and-cards",
            kind: "post",
            source: "site",
            site: "discourse",
            label: "Post",
            detail: author ? shortened(`@${author}`, 24) : shortened(hostDetail(postURL), 80),
            address: postURL,
            title: (author && topicTitle ? `${author} on ${topicTitle}` : (topicTitle || "Forum post")).slice(0, 300),
            text: text.slice(0, MAXIMUM_LIVE_ARTICLE_LENGTH),
          });
        }
      }

      if (isWebAddress(canonicalTopicURL)) {
        const topicRoot = document.querySelector("article[data-post-number='1'] .cooked, .topic-post[data-post-number='1'] .cooked");
        const topicBody = extractLiveArticleText(topicRoot, { ...extractionOptions, minimumLength: 40 });
        const fullTopicText = topicBody && (topicTitle ? `${topicTitle}\n\n${topicBody}` : topicBody)
          .slice(0, MAXIMUM_LIVE_ARTICLE_LENGTH);
        results.push({
          family: "posts-and-cards",
          kind: topicBody ? "post" : "link",
          source: "site",
          site: "discourse",
          label: "Topic",
          detail: fullTopicText ? wordCountDetail(fullTopicText) : shortened(hostDetail(canonicalTopicURL), 80),
          address: canonicalTopicURL,
          title: topicTitle.slice(0, 300) || undefined,
          ...(fullTopicText ? { text: fullTopicText } : {}),
        });
      }
      return results;
    }

    return results;
  }

  function mediaIdentity(address) {
    if (!address) return "";
    if (address.startsWith("https://cdn.bsky.app/img/feed_thumbnail/")) {
      return "bsky:" + address.slice("https://cdn.bsky.app/img/feed_thumbnail/".length);
    }
    if (address.startsWith("https://cdn.bsky.app/img/feed_fullsize/")) {
      return "bsky:" + address.slice("https://cdn.bsky.app/img/feed_fullsize/".length);
    }
    return upgradeWikimediaImageAddress(address) ?? withoutQuery(address) ?? address;
  }

  function candidateDeduplicationKey(candidate) {
    if (candidate.kind === "video" && candidate.videoDescriptor) {
      return `video:${candidate.videoDescriptor.post || candidate.videoDescriptor.source || candidate.videoDescriptor.poster || ""}`;
    }
    if (candidate.kind === "image" || candidate.kind === "video") {
      return `${candidate.kind}:${mediaIdentity(candidate.address)}`;
    }
    if (candidate.kind === "text") {
      return `text:${collapsed(candidate.text)}`;
    }
    return `url:${candidate.address ?? ""}`;
  }

  /**
   * Filters, deduplicates (preferring site-adapter candidates over generic), and ranks
   * candidates up to `CAPTURE_BAR_MAXIMUM_CANDIDATES`.
   */
  function rankCandidates(rawCandidates, rawConfig) {
    const config = normalizeCaptureBarConfiguration(rawConfig ?? CAPTURE_BAR_DEFAULTS);
    const enabled = new Set(config.enabledTargets);
    const filtered = rawCandidates.filter((candidate) => candidate && enabled.has(candidate.family) &&
      (candidate.address === undefined || isWebAddress(candidate.address) ||
        (candidate.kind === "image" && isInlineImageAddress(candidate.address))));

    // Sort by (family priority, site before generic) so deduplication keeps the richest winner.
    const sorted = [...filtered].sort((left, right) => {
      const priorityDiff = (FAMILY_PRIORITY[left.family] ?? 99) - (FAMILY_PRIORITY[right.family] ?? 99);
      if (priorityDiff !== 0) return priorityDiff;
      if (left.source !== right.source) return left.source === "site" ? -1 : 1;
      return 0;
    });

    const seenKeys = new Set();
    const seenUrls = new Set();
    const unique = [];
    for (const candidate of sorted) {
      const key = candidateDeduplicationKey(candidate);
      if (seenKeys.has(key)) continue;
      // Avoid offering a redundant generic Link/Page when a site Post/Pin/Video already targets that exact URL.
      if (
        (candidate.kind === "link" || candidate.kind === "page") &&
        candidate.address &&
        seenUrls.has(candidate.address)
      ) {
        continue;
      }
      seenKeys.add(key);
      if (candidate.address && (candidate.kind === "post" || candidate.kind === "link" || candidate.kind === "page")) {
        seenUrls.add(candidate.address);
      }
      unique.push({
        ...candidate,
        ...(candidate.text ? { text: candidate.text.slice(0, 100_000) } : {}),
        ...(candidate.title ? { title: candidate.title.slice(0, 300) } : {}),
        ...(candidate.media ? { media: candidate.media.slice(0, MAXIMUM_COPY_COUNT) } : {}),
        id: key.slice(0, 256),
      });
      if (unique.length >= CAPTURE_BAR_MAXIMUM_CANDIDATES) break;
    }
    return unique;
  }

  /** Resolves all saveable candidates under a `contextmenu` event according to `rawConfig`. */
  function resolveCandidates(event, rawConfig) {
    if (!event || !(document.documentElement instanceof HTMLElement)) return [];
    if (isCheckoutOrPaymentURL(location.href)) return [];
    const config = normalizeCaptureBarConfiguration(rawConfig ?? CAPTURE_BAR_DEFAULTS);
    if (config.siteScope === "disabled") return [];
    if (!isHostAllowedByCaptureBar(config, location.hostname)) return [];
    if (!isModifierSatisfied(config, event.altKey)) return [];

    const path = typeof event.composedPath === "function" ? event.composedPath().slice(0, 64) : [];
    if (isEditablePath(path)) return [];

    const x = event.clientX;
    const y = event.clientY;
    const siteCandidates = siteCandidatesAt(event, path, x, y);
    const hasSiteMedia = siteCandidates.some((candidate) => candidate.family === "media");
    const hasSitePost = siteCandidates.some((candidate) => candidate.family === "posts-and-cards");

    const generic = [];
    const selection = selectionCandidateAt(x, y);
    if (selection) generic.push(selection);
    if (!hasSiteMedia) {
      const media = mediaCandidateAt(x, y, path);
      if (media) generic.push(media);
    }
    const link = linkCandidateAt(path);
    if (link) generic.push(link);
    generic.push(...blockCandidatesAt(path, hasSitePost));
    const page = pageCandidate();
    if (page) generic.push(page);

    return rankCandidates([...siteCandidates, ...generic], config);
  }

  function ancestorPathOf(node) {
    const path = [];
    let current = node instanceof Element ? node : node?.parentElement ?? null;
    while (current && path.length < 64) {
      path.push(current);
      current = current.parentElement ?? current.getRootNode?.()?.host ?? null;
    }
    return path;
  }

  function clampedAnchor(box) {
    const width = document.documentElement.clientWidth || window.innerWidth || 1024;
    const height = document.documentElement.clientHeight || window.innerHeight || 768;
    if (box && area(box) > 0 && box.bottom >= 0 && box.top <= height && box.right >= 0 && box.left <= width) {
      return {
        x: Math.round(Math.max(24, Math.min(box.left + box.width / 2, width - 24))),
        y: Math.round(Math.max(24, Math.min(box.top + box.height / 2, height - 24))),
      };
    }
    return { x: Math.round(width / 2), y: Math.round(height / 2) };
  }

  /**
   * Resolves candidates and an anchor point for an explicit keyboard shortcut invocation.
   * Targets the active selection first, then the focused element (including links, media,
   * semantic blocks, and site posts), and always falls back to the current page.
   */
  function resolveKeyboardCandidates(rawConfig) {
    if (!(document.documentElement instanceof HTMLElement)) return { candidates: [], x: 0, y: 0 };
    if (isCheckoutOrPaymentURL(location.href)) return { candidates: [], x: 0, y: 0 };
    const config = normalizeCaptureBarConfiguration(rawConfig ?? CAPTURE_BAR_DEFAULTS);
    const selection = document.getSelection();
    const selectedText = selection && !selection.isCollapsed ? selection.toString().trim() : "";

    let anchorNode = null;
    let anchorRect = null;
    const generic = [];

    if (selectedText) {
      generic.push({
        family: "selection",
        kind: "text",
        source: "generic",
        label: "Selection",
        detail: wordCountDetail(selectedText),
        text: selectedText,
      });
      if (selection.rangeCount > 0) {
        anchorRect = selection.getRangeAt(0).getBoundingClientRect();
      }
      anchorNode = selection.anchorNode;
    } else if (
      document.activeElement &&
      document.activeElement !== document.body &&
      document.activeElement !== document.documentElement
    ) {
      anchorNode = document.activeElement;
      anchorRect = anchorNode.getBoundingClientRect?.() ?? null;
    } else {
      anchorNode = document.body ?? document.documentElement;
    }

    const { x, y } = clampedAnchor(anchorRect);
    const path = ancestorPathOf(anchorNode);
    const editable = !selectedText && isEditablePath(path);

    const siteCandidates = editable ? [] : siteCandidatesAt({ clientX: x, clientY: y }, path, x, y);
    const hasSiteMedia = siteCandidates.some((candidate) => candidate.family === "media");
    const hasSitePost = siteCandidates.some((candidate) => candidate.family === "posts-and-cards");

    if (!editable) {
      if (!hasSiteMedia && anchorNode instanceof Element && anchorNode !== document.body && anchorNode !== document.documentElement) {
        const media = mediaCandidateAt(x, y, path);
        if (media) generic.push(media);
      }
      const link = linkCandidateAt(path);
      if (link) generic.push(link);
      generic.push(...blockCandidatesAt(path, hasSitePost));
    }

    const page = pageCandidate();
    if (page) generic.push(page);

    const combined = [...siteCandidates, ...generic];
    let ranked = rankCandidates(combined, config);
    if (ranked.length === 0) {
      ranked = rankCandidates(combined, CAPTURE_BAR_DEFAULTS);
    }
    return { candidates: ranked, x, y };
  }

  globalThis.universalLikeButtonCaptureDetectors = {
    isEditablePath,
    isCheckoutOrPaymentURL,
    canonicalizeProductURL,
    formatProductPrice,
    bestImageAddress,
    upgradeWikimediaImageAddress,
    formatFencedCode,
    extractBlockquote,
    extractLiveArticleText,
    selectionCandidateAt,
    mediaCandidateAt,
    linkCandidateAt,
    blockCandidatesAt,
    pageCandidate,
    siteCandidatesAt,
    readingSiteCandidatesAt,
    productCandidatesAt,
    rankCandidates,
    resolveCandidates,
    resolveKeyboardCandidates,
    normalizeHost,
  };
})();
