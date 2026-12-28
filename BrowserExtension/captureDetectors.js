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
    normalizeHost,
    parseURL,
    shortened,
    withoutQuery,
  } = globalThis.universalLikeButtonCommon;

  const {
    bestImageAddress, createElementMatcher, decodedFileName, dimensionsDetail, hostDetail, isSavableImageAddress,
    isVisibleElement, wordCountDetail,
  } = globalThis.universalLikeButtonCaptureDOM;
  const {
    LIVE_ARTICLE_IGNORED_SELECTOR, codeLanguageOf, extractLiveArticleText,
    firstEligibleElement, firstVisibleHeadingText, formatFencedCode, hasExcludedOrHiddenAncestor,
    visibleHeadingText,
  } = globalThis.universalLikeButtonCaptureText;
  const { productCandidatesAt = () => [] } = globalThis.universalLikeButtonCaptureProduct ?? {};
  const {
    readingSiteCandidatesAt = () => [],
    upgradeWikimediaImageAddress = () => null,
  } = globalThis.universalLikeButtonCaptureReading ?? {};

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

  const allFamilies = new Set(Object.keys(FAMILY_PRIORITY));

  const DOCUMENT_EXTENSIONS = new Set([
    "pdf", "epub", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv", "zip", "tar", "gz",
    "mp3", "m4a", "wav", "flac", "ogg", "aac", "opus",
  ]);

  const AUDIO_EXTENSIONS = new Set(["mp3", "m4a", "wav", "flac", "ogg", "aac", "opus"]);

  const ARTICLE_CARD_SELECTOR = "article, [itemscope][itemtype*='Article'], [itemscope][itemtype*='BlogPosting'], [itemscope][itemtype*='NewsArticle']";
  const EDITABLE_CONTAINER_SELECTOR = "[role='textbox'], [role='combobox'], .monaco-editor, .CodeMirror, .cm-editor, .ProseMirror";

  function area(box) {
    return box.width * box.height;
  }

  function contains(box, x, y) {
    return area(box) > 0 && x >= box.left && x <= box.right && y >= box.top && y <= box.bottom;
  }

  function createResolutionContext(x, y) {
    const rectangles = new WeakMap();
    const visibility = new WeakMap();
    let hitElements;
    function rectangle(element) {
      if (!rectangles.has(element)) rectangles.set(element, element.getBoundingClientRect?.() ?? null);
      return rectangles.get(element);
    }
    return {
      atPoint: () => (hitElements ??= document.elementsFromPoint(x, y)),
      rectangle,
      matchingElements: createElementMatcher(),
      isVisible(element) {
        if (!visibility.has(element)) visibility.set(element, isVisibleElement(element, rectangle));
        return visibility.get(element);
      },
    };
  }

  function smallestAt(elements, x, y, rectangle) {
    let best = null;
    let bestArea = Infinity;
    for (const element of Array.prototype.slice.call(elements, 0, 1024)) {
      const box = rectangle(element);
      if (contains(box, x, y) && area(box) < bestArea) {
        best = element;
        bestArea = area(box);
      }
    }
    return best;
  }

  function isEditablePath(path) {
    return path.some((element) => {
      if (!(element instanceof Element)) return false;
      if (element instanceof HTMLInputElement || element instanceof HTMLTextAreaElement) return true;
      if (element instanceof HTMLElement && element.isContentEditable) return true;
      return element.matches(EDITABLE_CONTAINER_SELECTOR);
    });
  }

  function describedMediaElement(element, rectangle) {
    if (element instanceof HTMLVideoElement) {
      const address = element.currentSrc || element.src || element.querySelector("source")?.src || "";
      if (!isWebAddress(address)) return null;
      return {
        family: "media",
        kind: "video",
        source: "generic",
        label: "Video",
        detail: dimensionsDetail(element, rectangle),
        address,
      };
    }
    if (element instanceof HTMLImageElement) {
      const address = bestImageAddress(element);
      if (!address) return null;
      return {
        family: "media",
        kind: "image",
        source: "generic",
        label: "Image",
        detail: dimensionsDetail(element, rectangle),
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
        source: "generic",
        label: "Audio",
        detail: fileName || hostDetail(address),
        address,
        title: collapsed(element.getAttribute("title")) || fileName || document.title || undefined,
      };
    }
    return null;
  }

  function backgroundImageCandidate(elements, rectangle) {
    for (const element of Array.prototype.slice.call(elements, 0, 1024)) {
      if (!(element instanceof Element)) continue;
      if (element === document.documentElement || element === document.body) continue;
      const box = rectangle(element);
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

  function canvasCandidate(path, rectangle) {
    const canvas = path.find((node) => node instanceof HTMLCanvasElement);
    if (canvas) {
      const box = rectangle(canvas);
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
  function mediaCandidateAt(x, y, path, context = createResolutionContext(x, y)) {
    const { atPoint, isVisible, matchingElements, rectangle } = context;
    const isMedia = (element) =>
      element instanceof HTMLImageElement || element instanceof HTMLVideoElement || element instanceof HTMLAudioElement;
    const direct = path.find(isMedia);
    if (direct) {
      const candidate = describedMediaElement(direct, rectangle);
      if (candidate) return candidate;
      if (direct instanceof HTMLVideoElement) return null;
    }
    const hits = atPoint();
    const topmost = hits.find(isMedia);
    if (topmost) {
      const candidate = describedMediaElement(topmost, rectangle);
      if (candidate) return candidate;
      if (topmost instanceof HTMLVideoElement) return null;
    }
    const tested = new Set();
    const collectUntestedVisible = (elements) => {
      const fresh = [];
      for (const element of elements) {
        if (tested.has(element)) continue;
        tested.add(element);
        if (isVisible(element)) fresh.push(element);
      }
      return fresh;
    };
    for (const node of path) {
      if (!(node instanceof Element) || node === document.body || node === document.documentElement) continue;
      const scoped = matchingElements(node, "img, video, audio");
      if (scoped.length > 0) {
        const hit = smallestAt(collectUntestedVisible(scoped), x, y, rectangle);
        if (hit) {
          const candidate = describedMediaElement(hit, rectangle);
          if (candidate) return candidate;
        }
      }
    }
    const visible = collectUntestedVisible(matchingElements(document, "img, video, audio"));
    const hit = smallestAt(visible, x, y, rectangle);
    if (hit) {
      const candidate = describedMediaElement(hit, rectangle);
      if (candidate) return candidate;
    }
    return backgroundImageCandidate([...path, ...hits], rectangle) ?? canvasCandidate(path, rectangle);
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

  /** Semantic unselected blocks: `<pre>` fenced code, `<blockquote>` with citations, `<iframe>`, `<article>` / Schema.org cards. */
  function blockCandidatesAt(path, hasSitePost, enabled = allFamilies) {
    const results = [];
    if (enabled.has("blocks")) {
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
    }

    if (!hasSitePost && enabled.has("posts-and-cards")) {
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

  function findScopeForSelector(selector, path, atPoint) {
    if (!selector) return null;
    for (const node of path) {
      if (node instanceof Element && node.matches(selector)) return node;
    }
    for (const node of atPoint()) {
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

  const YOUTUBE_NON_VIDEO_SELECTOR =
    "ytd-comments, ytd-comment-view-model, ytd-comment-thread-renderer, ytd-backstage-post-renderer, ytd-post-renderer";
  const SITES_WITH_POINTED_MEDIA = new Set(["bluesky", "reddit", "pinterest", "discord"]);

  function pointedPostImage(post, path, x, y, { atPoint, isVisible, matchingElements, rectangle }) {
    return (
      path.find((el) => el instanceof HTMLImageElement) ??
      atPoint().find((el) => el instanceof HTMLImageElement) ??
      smallestAt(matchingElements(post, "img").filter(isVisible), x, y, rectangle)
    );
  }

  function xSiteCandidatesAt(xDom, xExtractor, path, x, y, { media, posts }, { atPoint, matchingElements, rectangle }) {
    const candidates = [];
    if (media) {
      const { isXMediaImage, postIdentifier, videoDescriptor } = xDom;
      const isScope = (element) =>
        element instanceof Element && (element.localName === "article" || element.matches("[role='dialog']"));
      const scope = path.find(isScope) ?? atPoint().find(isScope) ?? null;
      const root = scope ?? document;
      const video = smallestAt(matchingElements(root, "video"), x, y, rectangle);
      if (video) {
        candidates.push({
          family: "media",
          kind: "video",
          source: "site",
          site: "x",
          label: "Video",
          detail: dimensionsDetail(video, rectangle) || "X",
          videoDescriptor: videoDescriptor(video, postIdentifier(video)),
        });
      } else {
        const images = matchingElements(root, "img").filter((image) => isXMediaImage(image.currentSrc || image.src));
        const image = smallestAt(images, x, y, rectangle);
        if (image) {
          candidates.push({
            family: "media",
            kind: "image",
            source: "site",
            site: "x",
            label: "Image",
            detail: dimensionsDetail(image, rectangle) || "X",
            address: image.currentSrc || image.src,
          });
        }
      }
    }
    if (posts && xExtractor) {
      const article = findScopeForSelector(xExtractor.postSelector, path, atPoint);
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

  const SITE_CANDIDATE_ADAPTERS = {
    bluesky({ post, extracted, path, x, y, media, posts, context }) {
      const out = [];
      const pointedImage = media && pointedPostImage(post, path, x, y, context);
      const pointedSrc = pointedImage?.currentSrc || pointedImage?.src || "";
      if (
        pointedSrc.startsWith("https://cdn.bsky.app/img/feed_thumbnail/") ||
        pointedSrc.startsWith("https://cdn.bsky.app/img/feed_fullsize/")
      ) {
        const fullSize = pointedSrc.startsWith("https://cdn.bsky.app/img/feed_thumbnail/")
          ? "https://cdn.bsky.app/img/feed_fullsize/" + pointedSrc.slice("https://cdn.bsky.app/img/feed_thumbnail/".length)
          : pointedSrc;
        out.push({
          family: "media",
          kind: "image",
          source: "site",
          site: "bluesky",
          label: "Image",
          detail: dimensionsDetail(pointedImage, context.rectangle) || "Bluesky",
          address: fullSize,
          title: extracted.title || undefined,
        });
      }
      if (posts) {
        const handle = /^https:\/\/bsky\.app\/profile\/([^/]+)\/post\//.exec(extracted.address)?.[1];
        out.push({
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
      }
      return out;
    },
    reddit({ post, extracted, path, x, y, media, posts, context }) {
      const out = [];
      if (media && Array.isArray(extracted.media) && extracted.media.length === 1 && extracted.media[0].kind === "image") {
        const pointedImage = pointedPostImage(post, path, x, y, context);
        if (pointedImage) {
          out.push({
            family: "media",
            kind: "image",
            source: "site",
            site: "reddit",
            label: "Image",
            detail: dimensionsDetail(pointedImage, context.rectangle) || "Reddit",
            address: extracted.media[0].address,
            title: extracted.title || undefined,
          });
        }
      }
      if (posts) {
        const subreddit = /\/r\/([^/]+)\//.exec(extracted.address)?.[1];
        out.push({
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
      }
      return out;
    },
    youtube({ extracted, posts }) {
      return posts
        ? [{
            family: "posts-and-cards",
            kind: "link",
            source: "site",
            site: "youtube",
            label: "Video",
            detail: "YouTube",
            address: extracted.address,
            title: extracted.title || undefined,
          }]
        : [];
    },
    github({ extracted, posts }) {
      if (!posts) return [];
      const repoName = extracted.address.replace(/^https:\/\/github\.com\//, "");
      return [{
        family: "posts-and-cards",
        kind: "link",
        source: "site",
        site: "github",
        label: "Repository",
        detail: shortened(repoName, 28),
        address: extracted.address,
        title: extracted.title || undefined,
      }];
    },
    pinterest({ extracted, media, posts }) {
      const out = [];
      if (media && Array.isArray(extracted.media) && extracted.media[0]?.kind === "image") {
        out.push({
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
      if (posts) {
        out.push({
          family: "posts-and-cards",
          kind: "link",
          source: "site",
          site: "pinterest",
          label: "Pin",
          detail: "Pinterest",
          address: extracted.address,
          title: extracted.title || undefined,
        });
      }
      return out;
    },
  };

  /** Tier 1: Site-specific candidates from `universalLikeButtonSiteExtractors` and `xDom`. */
  function siteCandidatesAt(event, path, x, y, enabled = allFamilies, context = createResolutionContext(x, y)) {
    const { atPoint, matchingElements, rectangle } = context;
    const media = enabled.has("media");
    const posts = enabled.has("posts-and-cards");
    const links = enabled.has("links");
    const extractors = globalThis.universalLikeButtonSiteExtractors ?? {};
    const xDom = globalThis.xDom ?? null;

    if (xDom) {
      return xSiteCandidatesAt(xDom, extractors.x, path, x, y, { media, posts }, context);
    }

    const candidates = [];
    for (const extractor of Object.values(extractors)) {
      if (!extractor || extractor.identifier === "x") continue;
      if (!posts && !(media && SITES_WITH_POINTED_MEDIA.has(extractor.identifier)) && !(links && extractor.identifier === "discord")) {
        continue;
      }
      if (typeof extractor.candidatesAt === "function") {
        const custom = extractor.candidatesAt(event, { path, x, y, enabled, atPoint, rectangle });
        if (Array.isArray(custom) && custom.length > 0) {
          candidates.push(...custom);
          break;
        }
        continue;
      }
      let post = findScopeForSelector(extractor.postSelector, path, atPoint);
      if (!post && extractor.identifier === "github") {
        post = document.body;
      } else if (!post && extractor.identifier === "youtube") {
        const inNonVideo = path.some(
          (node) => node instanceof Element && node.closest?.(YOUTUBE_NON_VIDEO_SELECTOR),
        );
        if (!inNonVideo) post = document.querySelector(extractor.postSelector);
      }
      if (!post) continue;
      const extracted = extractor.extractPost(post);
      if (!extracted?.address) continue;

      const adapt = SITE_CANDIDATE_ADAPTERS[extractor.identifier];
      if (adapt) {
        candidates.push(...adapt({ post, extracted, path, x, y, media, posts, context }));
        break;
      }
    }

    if (candidates.length === 0 && (media || posts || links)) {
      candidates.push(...readingSiteCandidatesAt(path, x, y, enabled, context));
    }
    if (candidates.length === 0 && posts) {
      candidates.push(...productCandidatesAt(path, matchingElements));
    }

    return candidates;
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

    const { clientX: x, clientY: y } = event;
    const enabled = new Set(config.enabledTargets);
    const selection = enabled.has("selection") ? selectionCandidateAt(x, y) : null;
    const candidates = candidatesAt(event, path, x, y, enabled, createResolutionContext(x, y));
    if (selection) candidates.unshift(selection);
    return rankCandidates(candidates, config);
  }

  function candidatesAt(event, path, x, y, enabled, context, { editable = false, pointedMedia = true } = {}) {
    const candidates = [];
    if (!editable) {
      if (enabled.has("media") || enabled.has("posts-and-cards") || enabled.has("links")) {
        candidates.push(...siteCandidatesAt(event, path, x, y, enabled, context));
      }
      if (enabled.has("media") && pointedMedia && !candidates.some((candidate) => candidate.family === "media")) {
        const media = mediaCandidateAt(x, y, path, context);
        if (media) candidates.push(media);
      }
      if (enabled.has("links")) {
        const link = linkCandidateAt(path);
        if (link) candidates.push(link);
      }
      if (enabled.has("blocks") || enabled.has("posts-and-cards")) {
        const hasSitePost = candidates.some((candidate) => candidate.family === "posts-and-cards");
        candidates.push(...blockCandidatesAt(path, hasSitePost, enabled));
      }
    }
    if (enabled.has("page")) {
      const page = pageCandidate();
      if (page) candidates.push(page);
    }
    return candidates;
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

    const event = { clientX: x, clientY: y };
    const context = createResolutionContext(x, y);
    const options = {
      editable,
      pointedMedia: anchorNode instanceof Element && anchorNode !== document.body && anchorNode !== document.documentElement,
    };
    const enabled = new Set(config.enabledTargets);
    const resolve = (targets) => [
      ...generic,
      ...candidatesAt(event, path, x, y, targets, context, options),
    ];
    let ranked = rankCandidates(resolve(enabled), config);
    if (ranked.length === 0) {
      ranked = rankCandidates(resolve(new Set(CAPTURE_BAR_DEFAULTS.enabledTargets)), CAPTURE_BAR_DEFAULTS);
    }
    return { candidates: ranked, x, y };
  }

  globalThis.universalLikeButtonCaptureDetectors = {
    bestImageAddress,
    blockCandidatesAt,
    extractLiveArticleText,
    productCandidatesAt,
    resolveCandidates,
    resolveKeyboardCandidates,
  };
})();
