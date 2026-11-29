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
  const EBAY_HOST_PATTERN = /^(?:www\.|m\.)?ebay\.([a-z]{2,3}(?:\.[a-z]{2})?)$/;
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

    const ebayMatch = EBAY_HOST_PATTERN.exec(host);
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

  const SCHEMA_PAGE_TYPES = new Set(["webpage", "itempage"]);
  const SCHEMA_PRODUCT_TYPES = new Set(["product", "individualproduct", "productmodel"]);

  function normalizedSchemaTypes(rawType) {
    if (rawType === undefined) return { names: [], malformed: false };
    const list = Array.isArray(rawType) ? rawType : [rawType];
    const names = [];
    for (const entry of list) {
      if (typeof entry !== "string") return { names: [], malformed: true };
      const cleaned = collapsed(entry).replace(/^https?:\/\/schema\.org\//i, "").toLowerCase();
      if (!cleaned) return { names: [], malformed: true };
      names.push(cleaned);
    }
    return { names, malformed: names.length === 0 };
  }

  function isForbiddenServiceType(names) {
    return names.some((name) => name === "service" || name.endsWith("service"));
  }

  function isProductSchemaType(rawType) {
    const { names, malformed } = normalizedSchemaTypes(rawType);
    if (malformed || names.length === 0 || isForbiddenServiceType(names)) return false;
    return names.some((name) => SCHEMA_PRODUCT_TYPES.has(name));
  }

  function isProductGroupSchemaType(rawType) {
    const { names, malformed } = normalizedSchemaTypes(rawType);
    if (malformed || names.length === 0 || isForbiddenServiceType(names)) return false;
    return names.includes("productgroup");
  }

  function isValidOfferNodeType(rawType) {
    if (rawType === undefined) return true;
    const { names, malformed } = normalizedSchemaTypes(rawType);
    if (malformed || names.length === 0 || isForbiddenServiceType(names)) return false;
    return names.some((name) => name === "offer" || name === "aggregateoffer");
  }

  function isPageSchemaType(rawType) {
    const { names, malformed } = normalizedSchemaTypes(rawType);
    if (malformed || names.length === 0) return false;
    return names.some((name) => SCHEMA_PAGE_TYPES.has(name));
  }

  function isItemListSchemaType(rawType) {
    const { names, malformed } = normalizedSchemaTypes(rawType);
    if (malformed || names.length === 0) return false;
    return names.includes("itemlist");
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

  function storefrontPrice(rawPrice, address) {
    const price = collapsed(rawPrice).replace(/^(US|CA|C|AU|A|NZ|HK|NT|S)\s*\$/i, (_, prefix) => {
      const code = prefix.toUpperCase();
      return `${code === "C" ? "CA" : code === "AU" ? "A" : code}$`;
    });
    if (!/\d/.test(price)) return {};
    const family = leadingCurrencyFamily(price) ?? leadingCurrencyFamily(price.at(-1));
    if (family?.exact?.length === 1) return { price, priceCurrency: family.exact[0] };
    // Resolve a bare dollar or yen symbol using the storefront's country.
    const territory = new URL(address).hostname.split(".").at(-1);
    const localCurrency = { com: "USD", ca: "CAD", au: "AUD", nz: "NZD", hk: "HKD", sg: "SGD", mx: "MXN", jp: "JPY", cn: "CNY" }[territory];
    const usesLocalCurrency = (family?.dollar && DOLLAR_CURRENCY_CODES.has(localCurrency))
      || family?.exact?.includes(localCurrency);
    return { price, priceCurrency: usesLocalCurrency ? localCurrency : undefined };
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

  function readValidatedOfferURLs(offer) {
    const raw = offer?.url;
    if (raw === undefined || raw === null) {
      return { urls: [], isUnlinked: true, hasInvalidOrTruncated: false };
    }
    const items = Array.isArray(raw) ? raw : [raw];
    if (items.length === 0 || items.length > 16) {
      return { urls: [], isUnlinked: false, hasInvalidOrTruncated: true };
    }
    const urls = [];
    for (const entry of items) {
      if (typeof entry !== "string" || !collapsed(entry)) {
        return { urls: [], isUnlinked: false, hasInvalidOrTruncated: true };
      }
      const resolved = extractSchemaURL(entry);
      if (!resolved) {
        return { urls: [], isUnlinked: false, hasInvalidOrTruncated: true };
      }
      urls.push(resolved);
    }
    return { urls, isUnlinked: false, hasInvalidOrTruncated: false };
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


  function extractPageIdentityURL(rawMainEntityOfPage) {
    if (!rawMainEntityOfPage) return null;
    if (typeof rawMainEntityOfPage === "string") return extractSchemaURL(rawMainEntityOfPage);
    if (Array.isArray(rawMainEntityOfPage)) {
      for (const entry of rawMainEntityOfPage.slice(0, 4)) {
        const resolved = extractPageIdentityURL(entry);
        if (resolved) return resolved;
      }
      return null;
    }
    if (typeof rawMainEntityOfPage === "object") {
      if (rawMainEntityOfPage["@type"] !== undefined && !isPageSchemaType(rawMainEntityOfPage["@type"])) {
        return null;
      }
      return extractSchemaURL(rawMainEntityOfPage.url ?? rawMainEntityOfPage["@id"]);
    }
    return null;
  }

  function flattenInlineOffers(rawOffers, depth = 0, out = []) {
    if (!rawOffers || depth > 2 || out.length >= 64) return out;
    const list = Array.isArray(rawOffers) ? rawOffers : [rawOffers];
    for (const item of list) {
      if (out.length >= 64) break;
      if (!item || typeof item !== "object" || Array.isArray(item)) continue;
      if (!isValidOfferNodeType(item["@type"])) continue;
      if (item.offers) {
        const children = [];
        flattenInlineOffers(item.offers, depth + 1, children);
        for (const child of children) {
          if (out.length >= 64) break;
          const inherited = (
            (item.url && !child.url) ||
            (item.priceCurrency && !child.priceCurrency) ||
            (item.availability && !child.availability)
          )
            ? {
                ...child,
                ...(item.url && !child.url ? { url: item.url } : {}),
                ...(item.priceCurrency && !child.priceCurrency ? { priceCurrency: item.priceCurrency } : {}),
                ...(item.availability && !child.availability ? { availability: item.availability } : {}),
              }
            : child;
          out.push(inherited);
        }
        if (hasUsablePriceValue(firstUsablePriceValue(item.lowPrice, item.price)) && out.length < 64) {
          out.push(item);
        }
      } else {
        out.push(item);
      }
    }
    return out;
  }

  function extractJsonLdProduct(currentCanonicalURL) {
    const scripts = Array.from(document.querySelectorAll("script[type='application/ld+json']")).slice(0, 16);
    if (scripts.length === 0) return { product: null, sawItemList: false };

    const pageCanonical = pageCanonicalAliasURL(currentCanonicalURL);
    const matchRefs = [currentCanonicalURL, pageCanonical].filter(Boolean);
    const parsedMatchRefs = matchRefs.map((ref) => parseURL(ref));
    const currentParsed = parseURL(currentCanonicalURL);
    const activeBrowserHash = currentParsed ? hashRouteOf(currentParsed) : "";
    const browserNonVariants = currentParsed
      ? paramValueMap(currentParsed, { excludeVariants: true, sortValues: false, caseSensitiveKeys: true })
      : new Map();
    const targetVariants = new Map();
    for (const refParsed of parsedMatchRefs) {
      for (const [key, values] of paramValueMap(refParsed, { onlyVariants: true, sortValues: false }).entries()) {
        if (!targetVariants.has(key)) targetVariants.set(key, values);
      }
    }

    let sawItemList = false;
    const rawProducts = [];
    let visitedNodes = 0;

    const pageNodeMatchesCurrentPage = (pageNode) => {
      const pageURL = extractSchemaURL(pageNode.url ?? pageNode["@id"]);
      if (!pageURL) return true;
      if (!isAllowedPageProductURL(pageURL, location.href)) return false;
      const rel = classifyProductURLRelation(pageURL, currentCanonicalURL);
      if (!rel || isConflictingSameOriginListing(rel) || rel.variantRelation === "conflict") return false;
      return Boolean(rel.samePath || isCanonicalPathAlias(pageURL, currentCanonicalURL));
    };

    const collectNodes = (value, { depth = 0, isPrimaryMainEntity = false } = {}) => {
      if (!value || typeof value !== "object" || depth > 6 || visitedNodes >= 512) return;
      if (Array.isArray(value)) {
        for (const item of value) {
          if (visitedNodes >= 512) break;
          collectNodes(item, { depth: depth + 1, isPrimaryMainEntity });
        }
        return;
      }
      visitedNodes += 1;
      if (Array.isArray(value["@graph"])) {
        collectNodes(value["@graph"], { depth: depth + 1, isPrimaryMainEntity });
      }
      if (isItemListSchemaType(value["@type"])) {
        sawItemList = true;
        return;
      }
      if (isProductGroupSchemaType(value["@type"]) || isProductSchemaType(value["@type"])) {
        rawProducts.push({ node: value, isPrimaryMainEntity });
        return;
      }
      if (isPageSchemaType(value["@type"]) && value.mainEntity) {
        if (pageNodeMatchesCurrentPage(value)) {
          collectNodes(value.mainEntity, { depth: depth + 1, isPrimaryMainEntity: true });
        }
      }
    };

    for (const script of scripts) {
      const text = script.textContent;
      if (!text || text.length > 262_144) continue;
      let parsed;
      try {
        parsed = JSON.parse(text);
      } catch {
        continue;
      }
      collectNodes(parsed);
    }

    if (rawProducts.length === 0) return { product: null, sawItemList };

    const buildEntry = (node, inherited = {}, { isPrimaryMainEntity = false, fallbackOffers = [] } = {}) => {
      const ownURL = extractSchemaURL(node.url);
      const rawURL = ownURL ?? inherited.url ?? null;
      const pageIdentityURL = extractPageIdentityURL(node.mainEntityOfPage) ?? inherited.pageIdentityURL ?? null;
      const canonicalEntityURL = rawURL ? canonicalizeProductURL(rawURL) : null;
      const canonicalPageIdentityURL = pageIdentityURL ? canonicalizeProductURL(pageIdentityURL) : null;

      const checkConflict = (raw) => {
        if (!raw) return { listing: false, variant: false };
        if (!isAllowedPageProductURL(raw, location.href)) return { listing: true, variant: false };
        const rel = classifyProductURLRelation(raw, currentCanonicalURL);
        const listing = Boolean(!rel || isConflictingSameOriginListing(rel));
        const variant = Boolean(
          hasConflictingVariantParam(raw, currentCanonicalURL) ||
          (pageCanonical && hasConflictingVariantParam(raw, pageCanonical)),
        );
        return { listing, variant };
      };

      const urlConflict = checkConflict(rawURL);
      const pageIdConflict = !ownURL ? checkConflict(pageIdentityURL) : { listing: false, variant: false };
      const hasListingConflict = urlConflict.listing || pageIdConflict.listing;
      const hasVariantConflict = urlConflict.variant || pageIdConflict.variant;

      const offerRefs = [];
      const addOfferRef = (ref) => {
        if (ref && !offerRefs.includes(ref)) offerRefs.push(ref);
      };
      if (canonicalEntityURL && !urlConflict.listing && !urlConflict.variant) {
        addOfferRef(canonicalEntityURL);
      }
      if (currentCanonicalURL) addOfferRef(currentCanonicalURL);
      if (pageCanonical) addOfferRef(pageCanonical);
      if (canonicalPageIdentityURL && !pageIdConflict.listing && !pageIdConflict.variant) {
        addOfferRef(canonicalPageIdentityURL);
      }

      let offerDetails = {};
      if (!hasListingConflict && !hasVariantConflict) {
        const ownOffers = flattenInlineOffers(node.offers);
        offerDetails = ownOffers.length > 0
          ? extractOfferDetails(ownOffers, offerRefs, currentCanonicalURL)
          : {};
        if (!hasUsablePriceValue(offerDetails.price) && fallbackOffers.length > 0) {
          const fallbackDetails = extractOfferDetails(fallbackOffers, offerRefs, currentCanonicalURL);
          if (hasUsablePriceValue(fallbackDetails.price) || !offerDetails.availability) {
            offerDetails = { ...offerDetails, ...fallbackDetails };
          }
        }
      }

      const name = collapsed(node.name) || inherited.name || "";
      const brand = extractBrandName(node.brand ?? node.manufacturer) || inherited.brand || "";
      const sku = collapsed(typeof node.sku === "string" || typeof node.sku === "number" ? String(node.sku) : "") ||
        collapsed(typeof node.mpn === "string" || typeof node.mpn === "number" ? String(node.mpn) : "") ||
        "";
      const heroImage = extractProductImageValue(node.image) ?? inherited.heroImage ?? null;
      const description = cleanProductDescription(node.description) || inherited.description || "";

      return {
        name,
        brand,
        sku,
        heroImage,
        description,
        url: rawURL,
        explicitURL: Boolean(ownURL),
        pageIdentityURL,
        offerURL: offerDetails.offerURL ?? null,
        price: offerDetails.price,
        highPrice: offerDetails.highPrice,
        priceCurrency: offerDetails.priceCurrency ?? "",
        availability: offerDetails.availability ?? "",
        hasListingConflict,
        hasVariantConflict,
        isPrimaryMainEntity,
      };
    };

    const scoreEntry = (entry, index, extraRefs = []) => {
      const refs = extraRefs.length > 0 ? [...matchRefs, ...extraRefs] : matchRefs;
      const parsedRefs = extraRefs.length > 0 ? refs.map((ref) => parseURL(ref)) : parsedMatchRefs;
      const candidates = [
        entry.url && isAllowedPageProductURL(entry.url, location.href) ? { raw: entry.url, sourceRank: 0, maxTier: 5 } : null,
        entry.offerURL && isAllowedPageProductURL(entry.offerURL, location.href) ? { raw: entry.offerURL, sourceRank: 1, maxTier: 5 } : null,
        entry.pageIdentityURL && isAllowedPageProductURL(entry.pageIdentityURL, location.href)
          ? { raw: entry.pageIdentityURL, sourceRank: 2, maxTier: 5 }
          : null,
      ].filter(Boolean);

      let best = null;
      for (const candidate of candidates) {
        const canonical = canonicalizeProductURL(candidate.raw);
        if (!canonical) continue;
        const score = scoreCandidateURLAgainstRefs(
          canonical,
          refs,
          parsedRefs,
          targetVariants,
          browserNonVariants,
          activeBrowserHash,
          { maxTier: candidate.maxTier },
        );
        if (!score) continue;
        const shaped = {
          entry,
          tier: score.tier,
          matchedVariantKeys: score.matchedVariantKeys,
          matchedBrowserNonVariants: score.matchedBrowserNonVariants,
          matchedBrowserHash: score.matchedBrowserHash,
          isPrimaryMainEntity: entry.isPrimaryMainEntity,
          sourceRank: candidate.sourceRank,
          hasValidOffer: hasUsablePriceValue(entry.price),
          hasMismatchedIdentity: entry.hasListingConflict || entry.hasVariantConflict,
          refIndex: score.refIndex,
          index,
        };
        if (!best || compareURLMatchScores(shaped, best) < 0) {
          best = shaped;
        }
      }
      return best;
    };

    const expandedEntries = [];
    for (const { node, isPrimaryMainEntity } of rawProducts) {
      const groupOffers = flattenInlineOffers(node.offers);
      const rawVariants = Array.isArray(node.hasVariant)
        ? node.hasVariant
        : (node.hasVariant && typeof node.hasVariant === "object" ? [node.hasVariant] : []);
      const inlineVariants = rawVariants
        .filter((variant) => variant && typeof variant === "object" && !Array.isArray(variant) && isProductSchemaType(variant["@type"]))
        .slice(0, 1500);

      if (isProductGroupSchemaType(node["@type"]) && inlineVariants.length > 0) {
        const inherited = {
          name: collapsed(node.name),
          brand: extractBrandName(node.brand ?? node.manufacturer),
          heroImage: extractProductImageValue(node.image),
          description: cleanProductDescription(node.description),
          url: extractSchemaURL(node.url),
          pageIdentityURL: extractPageIdentityURL(node.mainEntityOfPage),
        };
        const variantEntries = inlineVariants.map((variant) =>
          buildEntry(variant, inherited, { isPrimaryMainEntity, fallbackOffers: groupOffers }),
        );
        const groupAliasRef = inherited.url && isCanonicalPathAlias(inherited.url, currentCanonicalURL)
          ? applyBrowserVariantParams(canonicalizeProductURL(inherited.url), currentCanonicalURL)
          : null;
        const variantExtraRefs = groupAliasRef && !matchRefs.includes(groupAliasRef) ? [groupAliasRef] : [];
        const scoredVariants = [];
        for (let i = 0; i < variantEntries.length; i += 1) {
          const scored = scoreEntry(variantEntries[i], i, variantExtraRefs);
          if (scored) scoredVariants.push(scored);
        }
        if (scoredVariants.length > 0) {
          scoredVariants.sort(compareURLMatchScores);
          expandedEntries.push(scoredVariants[0].entry);
        } else if (targetVariants.size === 0) {
          const nonConflicting = variantEntries.find((entry) => !entry.hasListingConflict && !entry.hasVariantConflict && hasUsablePriceValue(entry.price))
            ?? variantEntries.find((entry) => !entry.hasListingConflict && !entry.hasVariantConflict)
            ?? variantEntries[0];
          if (nonConflicting) expandedEntries.push(nonConflicting);
        } else {
          expandedEntries.push(buildEntry(node, {}, { isPrimaryMainEntity }));
        }
      } else {
        expandedEntries.push(buildEntry(node, {}, { isPrimaryMainEntity }));
      }
    }

    const eligible = expandedEntries.filter((entry) => {
      if (entry.url && !isAllowedPageProductURL(entry.url, location.href)) return false;
      return Boolean(entry.name || hasUsablePriceValue(entry.price) || entry.heroImage);
    });
    if (eligible.length === 0) return { product: null, sawItemList };

    const scoredEntries = [];
    for (let i = 0; i < eligible.length; i += 1) {
      const scored = scoreEntry(eligible[i], i);
      if (scored) scoredEntries.push(scored);
    }

    if (scoredEntries.length > 0) {
      scoredEntries.sort(compareURLMatchScores);
      return { product: scoredEntries[0].entry, sawItemList };
    }

    if (sawItemList) return { product: null, sawItemList };

    const primaryMainEntities = eligible.filter((entry) => entry.isPrimaryMainEntity);
    if (primaryMainEntities.length === 1 && !primaryMainEntities[0].hasListingConflict) {
      return { product: primaryMainEntities[0], sawItemList };
    }

    const nonConflicting = eligible.filter((entry) => !entry.hasListingConflict);
    if (nonConflicting.length === 1) {
      return { product: nonConflicting[0], sawItemList };
    }

    const distinctURLs = new Set(eligible.map((entry) => entry.url).filter(Boolean));
    if (distinctURLs.size <= 1 && eligible.length === 1) {
      return { product: eligible[0], sawItemList };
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


  function visibleElementText(element) {
    if (!element) return "";
    const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        const parent = node.parentElement;
        if (!parent) return NodeFilter.FILTER_REJECT;
        if (parent.closest("script, style, noscript, template")) return NodeFilter.FILTER_REJECT;
        return NodeFilter.FILTER_ACCEPT;
      },
    });
    const parts = [];
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      parts.push(node.nodeValue ?? "");
    }
    return collapsed(parts.join(" "));
  }

  function amazonPriceAt(elements, address) {
    for (const element of elements) {
      if (!isVisibleElement(element) || element.closest("[data-a-strike='true'], .apex-basisprice-value, del, s")) continue;
      const displayedAmounts = [
        element.querySelector(".a-offscreen")?.textContent,
        element.querySelector(":scope > [aria-hidden='true']")?.textContent,
        visibleElementText(element),
      ];
      const amount = displayedAmounts.map(collapsed).find((text) => (
        /^(?:[A-Z]{1,3}\s*)?(?:\p{Sc}\s*)?\d[\d., ]*(?:\s*(?:\p{Sc}|[A-Z]{3}))?$/u.test(text)
      ));
      if (amount) return storefrontPrice(amount, address);
    }
    return null;
  }

  function amazonPhysicalOffer(address, asin, name) {
    const primaryPrices = document.querySelectorAll(
      "#corePriceDisplay_desktop_feature_div .a-price, #corePrice_feature_div .a-price, #apex_desktop .a-price, #buybox .a-price, #price_inside_buybox, #priceblock_ourprice, #priceblock_dealprice",
    );
    const primary = amazonPriceAt(Array.from(primaryPrices).filter((element) => (
      !element.closest("#twister_feature_div, #aod-container, #usedBuyBox, #usedBuySection")
    )), address);
    if (primary) return primary;

    const selectedSwatch = document.querySelectorAll(`#twister_feature_div [data-asin='${asin}'] .apex-pricetopay-value`);
    const selected = amazonPriceAt(selectedSwatch, address);
    if (selected) return selected;

    // The drawer may quote used and business prices for the same ASIN.
    const drawer = document.querySelector("#aod-container");
    const title = visibleElementText(drawer?.querySelector("#aod-asin-title-text"));
    if (!drawer || !isVisibleElement(drawer) || (title !== name && !title.startsWith(`${name} |`))) return {};
    const offers = drawer.querySelectorAll("#aod-pinned-offer, #aod-offer-list [id='aod-offer']");
    for (const offer of offers) {
      const condition = visibleElementText(offer.querySelector("#aod-offer-heading, #aod-pinned-offer-heading"));
      if (!/^New$/i.test(condition) || !isVisibleElement(offer)) continue;
      const price = amazonPriceAt(offer.querySelectorAll("#aod-offer-price .a-price, #aod-price-0 .a-price"), address);
      if (price) return price;
    }
    return {};
  }

  function extractAmazonDomProduct(currentCanonicalURL) {
    const asin = /^https:\/\/www\.amazon\.[^/]+\/dp\/([A-Z0-9]{10})$/.exec(currentCanonicalURL)?.[1];
    if (!asin) return null;
    const name = collapsed(document.querySelector("#productTitle, #title")?.textContent);
    if (!name) return null;
    const byline = document.querySelector("#bylineInfo");
    const bylineText = visibleElementText(byline);
    const selectedFormat = document.querySelector("#tmmSwatches .swatchElement.selected");
    const kindleOffer = document.querySelector("#kindle-price");
    const isKindle = selectedFormat
      ? selectedFormat.id === "tmm-grid-swatch-KINDLE"
      : Boolean(kindleOffer || /\bFormat:\s*Kindle Edition\b/i.test(bylineText));
    const imageEl = document.querySelector("#landingImage, #imgBlkFront");
    const hiResRaw = imageEl?.getAttribute("data-old-hires");
    const heroImage = (hiResRaw ? extractProductImageValue(hiResRaw) : null) ?? bestImageAddress(imageEl);
    const availability = visibleElementText(document.querySelector("#availability"));
    const product = { name, heroImage, availability, merchant: hostDetail(currentCanonicalURL), url: currentCanonicalURL };
    if (isKindle) {
      // Other formats and recommendations also expose .a-price, even before the ebook offer.
      const buyBox = storefrontPrice(visibleElementText(kindleOffer), currentCanonicalURL);
      const offer = buyBox.price ? buyBox : storefrontPrice(
        visibleElementText(selectedFormat?.querySelector(".ebook-price-value")), currentCanonicalURL,
      );
      const authors = Array.from(byline?.querySelectorAll(".author > a") ?? [], visibleElementText).filter(Boolean);
      return { ...product, ...offer, isKindle, author: [...new Set(authors)].join(", "), format: "Kindle Edition" };
    }
    const storeLink = document.querySelector("a#visitStoreDesktopUrl[href]");
    const storeURL = parseURL(storeLink?.href);
    const storeBrand = storeURL?.origin === location.origin && /^\/stores\//i.test(storeURL.pathname)
      ? /^Visit the\s+(.+?)\s+Store$/i.exec(visibleElementText(storeLink))?.[1]
      : undefined;
    const bylineBrand = bylineText
      .replace(/^Visit the\s+(.+?)\s+Store$/i, "$1")
      .replace(/^Brand:\s*/i, "").trim();
    const overviewBrandCandidates = document.querySelectorAll(
      "#productOverview_feature_div .po-brand .po-break-word, #productOverview_feature_div tr.po-brand td:last-child, .po-brand .po-break-word, tr.po-brand td:last-child",
    );
    const overviewBrand = Array.from(overviewBrandCandidates)
      .filter(isVisibleElement)
      .map(visibleElementText)
      .find(Boolean);
    const brand = byline?.querySelector(".author") ? undefined : bylineBrand || storeBrand || overviewBrand || undefined;
    return { ...product, brand, ...amazonPhysicalOffer(currentCanonicalURL, asin, name) };
  }

  function bellroyProductCandidate(currentCanonicalURL) {
    const address = canonicalizeProductURL(currentCanonicalURL, true);
    if (!/^https:\/\/(?:www\.)?bellroy\.com\/(?:[a-z]{2}(?:-[a-z]{2})?\/)?products\/[^/?#]+\/?(?:\?|$)/i.test(address)) return null;
    const title = document.querySelector("article h1");
    const article = title?.closest("article");
    if (!article) return null;
    const offers = Array.from(article.querySelectorAll("bellroy-price-product-viewed[data-id]")).filter(isVisibleElement);
    if (offers.length !== 1) return null;
    const [offer] = offers;
    const sku = offer.getAttribute("data-id");
    const priceGroup = offer.closest("[data-sku-code]");
    if (!/^[A-Z0-9-]{1,64}$/i.test(sku) || priceGroup?.getAttribute("data-sku-code") !== sku) return null;

    const images = article.querySelectorAll("bellroy-slider [data-component='target-feature-slider'] [data-component='slide'][id='slide-0'] img");
    const hero = Array.from(images).find((image) => (
      image.closest("[data-sku-code]")?.getAttribute("data-sku-code") === sku && isVisibleElement(image)
    ));
    const heroImage = bestImageAddress(hero);
    if (!heroImage) return null;

    const currencyAmount = "bellroy-number-format[format='currency']";
    const discount = Array.from(priceGroup.querySelectorAll(`.HypotheticalDiscount ${currencyAmount}`)).find(isVisibleElement);
    const amount = discount ?? offer.querySelector(currencyAmount);
    const priceCurrency = amount?.getAttribute("currency")?.toUpperCase();
    const { price } = storefrontPrice(visibleElementText(amount), address);
    if (!price || !/^[A-Z]{3}$/.test(priceCurrency)) return null;

    const purchase = article.querySelector("button.HtmlProductAddToCart");
    const availability = purchase && !purchase.disabled && isVisibleElement(purchase) ? "In stock" : undefined;
    const og = extractOpenGraphProduct();
    const description = og.url && withoutQuery(og.url) === withoutQuery(address) ? og.description : undefined;
    return buildProductCandidate({
      name: visibleElementText(title), price, priceCurrency, brand: "Bellroy", merchant: hostDetail(address),
      sku, availability, heroImage, description,
    }, address);
  }

  function ebaySearchCardCandidate(path) {
    const territory = EBAY_HOST_PATTERN.exec(location.hostname)?.[1];
    if (!territory || /^\/itm\//i.test(location.pathname)) return null;
    const card = path.find((node) => node instanceof Element && node.matches("li.s-card[data-listingid]"));
    if (!card) return null;
    const listingId = card.getAttribute("data-listingid");
    if (!/^\d+$/.test(listingId)) return null;
    const title = card.querySelector(".s-card__title");
    const link = title?.closest("a[href]");
    const address = link && canonicalizeProductURL(link.href);
    // eBay renders placeholder cards with a dummy link and a different listing ID.
    if (!address || withoutQuery(address) !== `https://www.ebay.${territory}/itm/${listingId}`) return null;

    const name = Array.from(title.childNodes, (node) => (
      node instanceof Element && node.classList.contains("clipped") ? "" : node.textContent
    )).join("");
    const subtitle = card.querySelector(".s-card__subtitle")?.firstElementChild;
    const brand = /^(.*?)\s*·$/.exec(collapsed(subtitle?.textContent))?.[1];
    const offer = storefrontPrice(visibleElementText(card.querySelector(".s-card__price")), address);
    const heroImage = bestImageAddress(card.querySelector("img.s-card__image"));
    return buildProductCandidate({ name, brand, ...offer, heroImage, merchant: "eBay" }, address);
  }

  // The visible listbox can change while eBay's URL, purchase links, and JSON-LD
  // still describe the initial variation. Its inline model maps option names to IDs.
  function ebayVariationModel() {
    const marker = /"MSKU"\s*:\s*(?=\{\s*"_type"\s*:\s*"VariationViewModel")/;
    for (const script of document.scripts) {
      if (script.hasAttribute("src")) continue;
      const source = script.textContent;
      if (source.length > 2_000_000) continue;
      const match = marker.exec(source);
      if (!match) continue;
      const start = match.index + match[0].length;
      const tokens = /"(?:[^"\\]|\\[\s\S])*"|[{}]/g;
      tokens.lastIndex = start;
      let depth = 0;
      for (let token; (token = tokens.exec(source));) {
        if (token[0] === "{") depth += 1;
        if (token[0] === "}") depth -= 1;
        if (depth !== 0) continue;
        try {
          return JSON.parse(source.slice(start, tokens.lastIndex));
        } catch {
          break;
        }
      }
    }
    return null;
  }

  function selectedEbayVariation(controls, model) {
    if (!Array.isArray(model?.selectMenus) || controls.length !== model.selectMenus.length) return null;
    let matchingIds = null;
    const pictureIndices = new Set();
    for (const [index, control] of controls.entries()) {
      const menu = model.selectMenus[index];
      const label = collapsed(control.querySelector(".btn__label")?.textContent).replace(/\s*:\s*$/, "");
      if (!label || label !== menu?.displayLabel || !Array.isArray(menu.menuItemValueIds)) return null;
      const listbox = document.getElementById(control.getAttribute("aria-controls"));
      const selected = listbox?.querySelectorAll("[role='option'][aria-selected='true'][data-sku-value-name]");
      if (listbox?.getAttribute("role") !== "listbox" || selected?.length !== 1) return null;
      const value = selected[0].getAttribute("data-sku-value-name");
      const optionIds = menu.menuItemValueIds.filter((id) => model.menuItemMap?.[id]?.valueName === value);
      if (optionIds.length !== 1) return null;
      const optionId = optionIds[0];
      const ids = model.menuItemMap[optionId].matchingVariationIds;
      if (!Array.isArray(ids)) return null;
      const variationIds = ids.map(String).filter((id) => /^\d{1,15}$/.test(id));
      matchingIds = new Set(variationIds.filter((id) => !matchingIds || matchingIds.has(id)));
      const pictureIndex = model.menuItemPictureIndexMap?.[optionId]?.[0];
      if (Number.isSafeInteger(pictureIndex) && pictureIndex >= 0) pictureIndices.add(pictureIndex);
    }
    if (matchingIds?.size !== 1) return null;
    const [id] = matchingIds;
    const [pictureIndex] = pictureIndices.size === 1 ? pictureIndices : [];
    return { id, pictureIndex };
  }

  function ebayVariationCandidates(canonicalURL) {
    const address = new URL(canonicalURL);
    if (!EBAY_HOST_PATTERN.test(address.hostname) || !/^\/itm\/\d+$/.test(address.pathname)) return null;
    const controls = document.querySelectorAll(".x-sku button.listbox-button__control[aria-controls]");
    if (!controls.length) return null;

    const model = ebayVariationModel();
    const selection = selectedEbayVariation(controls, model);
    const browserIds = address.searchParams.getAll("var");
    if (selection?.id === String(model?.selectedVariationId) && browserIds.length === 1 && browserIds[0] === selection.id) {
      return null;
    }

    // An unresolved selection can still save the listing, with no variant fields.
    address.searchParams.delete("var");
    const product = { name: document.querySelector("h1")?.textContent, merchant: "eBay" };
    if (selection) {
      address.searchParams.set("var", selection.id);
      const variation = model.variationsMap?.[selection.id];
      const price = variation?.binModel?.price?.value;
      if (Number.isFinite(price?.value) && price.value >= 0 && /^[A-Z]{3}$/.test(price.currency)) {
        product.price = price.value;
        product.priceCurrency = price.currency;
      }
      const outOfStock = variation?.quantity?.outOfStock;
      if (typeof outOfStock === "boolean") product.availability = outOfStock ? "Out of stock" : "In stock";
      if (selection.pictureIndex !== undefined) {
        const images = document.querySelectorAll(".x-photos-min-view .ux-image-carousel .ux-image-carousel-item.image img");
        product.heroImage = extractProductImageValue(images[selection.pictureIndex]?.getAttribute("data-zoom-src"));
      }
    }
    const candidate = buildProductCandidate(product, address.href);
    return candidate ? [candidate] : [];
  }

  function buildProductCandidate(product, address) {
    const name = collapsed(product?.name);
    if (!name || !address || !isWebAddress(address)) return null;
    const merchant = collapsed(product.merchant) || hostDetail(address);
    const formattedPrice = formatProductPrice(product.price, product.priceCurrency, product.highPrice);
    const hasStructured = Boolean(formattedPrice || product.brand || product.author || product.format || product.availability || product.sku || product.description);
    const kind = (product.heroImage || hasStructured) ? "post" : "link";
    const detail = shortened([formattedPrice, product.brand || merchant].filter(Boolean).join(" · ") || hostDetail(address), 28);
    const title = (formattedPrice && !name.includes(formattedPrice) ? `${name} — ${formattedPrice}` : name).slice(0, 300);

    const summaryLines = [name];
    if (product.brand) summaryLines.push(`Brand: ${product.brand}`);
    if (product.author) summaryLines.push(`Author: ${product.author}`);
    if (product.format) summaryLines.push(`Format: ${product.format}`);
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

  /** Recognizes products from hovered cards, storefront metadata, and retail DOM with zero host permissions. */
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

    const ebayCard = ebaySearchCardCandidate(path);
    if (ebayCard) return [ebayCard];
    const ebay = ebayVariationCandidates(currentCanonical);
    if (ebay) return ebay;
    const bellroy = bellroyProductCandidate(currentCanonical);
    if (bellroy) return [bellroy];
    const amazonDom = extractAmazonDomProduct(currentCanonical);
    if (amazonDom?.isKindle) {
      const kindle = buildProductCandidate(amazonDom, currentCanonical);
      return kindle ? [kindle] : [];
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
    const amazon = (!jsonLd && !microdata) ? amazonDom : null;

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
