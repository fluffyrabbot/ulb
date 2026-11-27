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
    "nav, aside, footer, form, button, script, style, noscript, svg, template, [role='navigation'], [role='complementary'], [aria-hidden='true'], .subscription-widget, .subscription-widget-wrap, .paywall, .comments-section, .post-ufi";
  const LIVE_ARTICLE_BLOCK_SELECTOR = "h1, h2, h3, h4, p, li, blockquote, pre";
  const MAXIMUM_LIVE_ARTICLE_LENGTH = 100_000;
  const MW_IGNORED = ".mw-editsection, .navbox, .vertical-navbox, .infobox, .sidebar, .toc, #toc, .hatnote, .mw-references-wrap, .reflist, .noprint, .mw-jump-link, .catlinks, table.ambox, table.mbox-small, .metadata";
  const MW_STRIP_INLINE = ".mw-editsection, sup.reference, .noprint";
  const TVT_IGNORED = ".folderlabel, .ad-unit, .proper-ad-unit, .article-buttons, .section-links, .sidebar, .watch-list, .acaptionright";
  const SE_IGNORED = ".js-voting-container, .votecell, .post-menu, .js-post-menu, .comments, .js-comments-container, .post-signature, .user-info, .js-add-link";
  const DISCOURSE_IGNORED = ".post-menu-area, .post-controls, .topic-map, .post-infos, .topic-meta-data, .lightbox-wrapper .meta, .cooked-selection-barrier";

  function blockText(element, stripInlineSelector) {
    if (!stripInlineSelector || !element.querySelector(stripInlineSelector)) {
      return element.innerText ?? element.textContent ?? "";
    }
    const clone = element.cloneNode(true);
    for (const descendant of matchingElements(clone, stripInlineSelector)) descendant.remove();
    return clone.textContent ?? "";
  }

  function* liveArticleBlocks(roots, ignoredSelector) {
    for (const root of roots) {
      if (!(root instanceof Element) || root.matches(ignoredSelector)) continue;
      const elements = matchingElements(root, LIVE_ARTICLE_BLOCK_SELECTOR);
      if (root.matches(LIVE_ARTICLE_BLOCK_SELECTOR)) elements.unshift(root);
      for (const element of elements) {
        if (root.contains(element.closest(ignoredSelector))) continue;
        if (element !== root && root.contains(element.parentElement?.closest("pre") ?? null)) continue;
        if (element.localName !== "pre" && element.querySelector(LIVE_ARTICLE_BLOCK_SELECTOR)) continue;
        if (isVisibleElement(element)) yield element;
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
  } = {}) {
    const blocks = [];
    const normalizedLeadingTitle = collapsed(leadingTitle).toLowerCase();
    const ignoredSelector = extraIgnoredSelector
      ? `${LIVE_ARTICLE_IGNORED_SELECTOR}, ${extraIgnoredSelector}`
      : LIVE_ARTICLE_IGNORED_SELECTOR;
    let totalLength = 0;

    for (const element of liveArticleBlocks(roots, ignoredSelector)) {
      const isCode = element.localName === "pre";
      const text = blockText(element, stripInlineSelector);
      const rawText = isCode ? text.trim() : collapsed(text);
      if (!rawText) continue;
      if (blocks.length === 0 && normalizedLeadingTitle && rawText.toLowerCase() === normalizedLeadingTitle) {
        continue;
      }

      let formatted = rawText;
      if (isCode && formatCode) formatted = formatFencedCode(rawText, codeLanguageOf(element));
      else if (element.localName === "blockquote") formatted = `> ${rawText}`;
      const separatorLength = blocks.length === 0 ? 0 : 2;
      if (totalLength + separatorLength >= maximumLength) break;
      const remaining = maximumLength - totalLength - separatorLength;
      const piece = formatted.length > remaining ? formatted.slice(0, remaining) : formatted;
      blocks.push(piece);
      totalLength += separatorLength + piece.length;
      if (totalLength >= maximumLength) break;
    }

    const joined = blocks.join("\n\n").trim();
    return joined.length >= minimumLength ? joined : null;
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
      if (article) {
        const cardLink = article.querySelector(
          "a[itemprop='url'][href], a[rel='bookmark'][href], h1 a[href], h2 a[href], h3 a[href], header a[href]",
        );
        const href = cardLink ? parseURL(cardLink.getAttribute("href"), document.baseURI)?.href : null;
        if (href && isWebAddress(href) && href !== location.href) {
          const headline =
            collapsed(article.querySelector("[itemprop='headline']")?.textContent) ||
            collapsed(cardLink.textContent) ||
            collapsed(article.querySelector("h1, h2, h3")?.textContent) ||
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
            collapsed(article.querySelector("[itemprop='headline']")?.textContent) ||
            collapsed(article.querySelector("h1, h2")?.textContent) ||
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

    return candidates;
  }

  function upgradeWikimediaImageAddress(address) {
    const url = parseURL(address);
    if (url?.protocol !== "https:" || url.hostname !== "upload.wikimedia.org") return null;
    const segments = url.pathname.split("/");
    const [, namespace, project, directory, hash1, hash2, fileName, thumbName] = segments;
    if (segments.length !== 8 || namespace !== "wikipedia" || directory !== "thumb" ||
        !/^[a-z0-9_-]{1,32}$/i.test(project) || !/^[0-9a-f]$/i.test(hash1) ||
        !/^[0-9a-f]{2}$/i.test(hash2) || !/\.(?:png|jpe?g|gif|webp)$/i.test(fileName) || !thumbName) {
      return null;
    }
    const original = `https://upload.wikimedia.org/wikipedia/${project}/${hash1}/${hash2}/${fileName}`;
    return isWebAddress(original) ? original : null;
  }

  function canonicalPageURL() {
    const href = document.querySelector("link[rel='canonical']")?.getAttribute("href");
    return parseURL(href, document.baseURI)?.href ?? location.href;
  }

  const MEDIAWIKI_SECTION_HEADING_SELECTOR = "h2, h3, h4";

  function mediaWikiSectionHeading(element) {
    if (element.matches(MEDIAWIKI_SECTION_HEADING_SELECTOR)) return element;
    return element.matches(".mw-heading") ? element.querySelector(MEDIAWIKI_SECTION_HEADING_SELECTOR) : null;
  }

  function* mediaWikiSectionSiblings(start, headingLevel) {
    for (let sibling = start.nextElementSibling; sibling; sibling = sibling.nextElementSibling) {
      const heading = mediaWikiSectionHeading(sibling);
      if (heading && Number(heading.localName[1]) <= headingLevel) break;
      yield sibling;
    }
  }

  function mediaWikiSectionAt(root, path, articleBaseURL, articleTitle, extractionOptions) {
    let sibling = path.find((node) => node instanceof Element && node !== root && root.contains(node));
    if (!sibling) return null;
    while (sibling.parentElement !== root) sibling = sibling.parentElement;
    for (; sibling; sibling = sibling.previousElementSibling) {
      const heading = mediaWikiSectionHeading(sibling);
      if (!heading) continue;
      const sectionId = heading.id || heading.querySelector(".mw-headline[id]")?.id;
      if (!sectionId) return null;
      const address = `${articleBaseURL}#${encodeURIComponent(sectionId.toWellFormed())}`;
      if (!isWebAddress(address)) return null;
      const sectionTitle = collapsed(blockText(heading, MW_STRIP_INLINE));
      const sectionText = extractLiveArticleBlocks(
        mediaWikiSectionSiblings(sibling, Number(heading.localName[1])),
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

      const postHeading = document.querySelector("h1.post-title, h1[class*='post-title']");
      if (/^\/p\/[^/]+/.test(location.pathname) || postHeading) {
        const canonical = parseURL(document.querySelector("link[rel='canonical']")?.getAttribute("href"), document.baseURI)?.href;
        const essayURL = canonical && isWebAddress(canonical) ? canonical : location.href;
        const essayTitle =
          collapsed(postHeading?.textContent) ||
          collapsed(document.querySelector("meta[property='og:title']")?.getAttribute("content")) ||
          collapsed(document.title);
        const bodyRoot = document.querySelector(".body.markup, .available-content");
        const subtitle = collapsed(document.querySelector("h3.subtitle, .subtitle")?.textContent);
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
      const pointedImage = path.find((node) => node instanceof HTMLImageElement) ??
        (typeof x === "number" && typeof y === "number"
          ? document.elementsFromPoint(x, y).find((node) => node instanceof HTMLImageElement)
          : null);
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
        const articleTitle = collapsed(document.querySelector("#firstHeading, h1.firstHeading, h1.page-header__title")?.textContent) ||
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
        const pageTitle = collapsed(document.querySelector("h1.entry-title, h1[itemprop='headline'], h1")?.textContent) ||
          collapsed(document.title.replace(/\s*-\s*TV Tropes$/i, ""));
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
      const questionTitle = collapsed(document.querySelector("#question-header h1, h1[itemprop='name']")?.textContent) ||
        collapsed(document.title);
      const siteLabel = collapsed(document.querySelector("meta[property='og:site_name']")?.getAttribute("content")) ||
        hostDetail(location.href);
      const extractionOptions = { minimumLength: 20, extraIgnoredSelector: SE_IGNORED, formatCode: true };
      const answer = path.find((node) => node instanceof Element && node.matches(".answer"));
      if (answer) {
        const datasetId = answer.dataset?.answerid ?? "";
        const answerId = /^\d+$/.test(datasetId) ? datasetId : /^answer-(\d+)$/.exec(answer.id)?.[1];
        const shareLink = answer.querySelector("a.js-share-link[href]")?.getAttribute("href");
        const answerURL = parseURL(shareLink, location.href)?.href ?? (answerId ? `${location.origin}/a/${answerId}` : null);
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
      const topicURL = parseURL(canonicalPageURL());
      if (!topicURL) return results;
      topicURL.pathname = topicURL.pathname.replace(/^(\/t\/[^/]+\/\d+)\/\d+$/, "$1");
      const canonicalTopicURL = topicURL.href;
      const extractionOptions = { minimumLength: 20, extraIgnoredSelector: DISCOURSE_IGNORED, formatCode: true };
      const post = path.find((node) => node instanceof Element && node.matches("article[data-post-id], .topic-post"));
      if (post) {
        const postArticle = post.matches("article[data-post-id]") ? post : post.querySelector("article[data-post-id]") ?? post;
        const postNumber = postArticle.getAttribute("data-post-number");
        const permalink = postArticle.querySelector("a.post-date[href], a.post-info[href], .post-infos a[href*='/t/']")?.getAttribute("href");
        let postURL = parseURL(permalink, location.href)?.href;
        if (!postURL) {
          const fallback = new URL(canonicalTopicURL);
          if (postNumber && /^\d+$/.test(postNumber) && postNumber !== "1") {
            fallback.pathname = `${fallback.pathname.replace(/\/$/, "")}/${postNumber}`;
          }
          postURL = fallback.href;
        }
        const author = collapsed(postArticle.querySelector(".names .username a, .names .first a")?.textContent);
        const postBody = extractLiveArticleText(postArticle.querySelector(".cooked"), extractionOptions);
        if (isWebAddress(postURL) && postBody) {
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
        const topicRoot = document.querySelector("article[data-post-number='1'] .cooked") ??
          document.querySelector(".topic-post:first-of-type .cooked");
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
      return `text:${collapsed(candidate.text).slice(0, 120)}`;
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
    rankCandidates,
    resolveCandidates,
    resolveKeyboardCandidates,
    normalizeHost,
  };
})();
