// SPDX-License-Identifier: MIT
// Site recognizers for articles, discussions, papers, and PDF documents.

(() => {
  const { collapsed, isWebAddress, matchingElements: matchElements, normalizeHost, parseURL, shortened } = globalThis.universalLikeButtonCommon;
  const { bestImageAddress, decodedFileName, dimensionsDetail, hostDetail, wordCountDetail } = globalThis.universalLikeButtonCaptureDOM;
  const {
    LIVE_ARTICLE_IGNORED_SELECTOR, MAXIMUM_LIVE_ARTICLE_LENGTH, extractLiveArticleBlocks,
    extractLiveArticleText, firstVisibleHeadingText, visibleHeadingText,
  } = globalThis.universalLikeButtonCaptureText;

  const STACK_EXCHANGE_HOSTS = new Set([
    "stackoverflow.com", "superuser.com", "serverfault.com", "askubuntu.com", "stackapps.com", "mathoverflow.net",
  ]);

  const MW_IGNORED = ".mw-editsection, .navbox, .vertical-navbox, .infobox, .sidebar, .toc, #toc, .hatnote, .mw-references-wrap, .reflist, .noprint, .mw-jump-link, .catlinks, table.ambox, table.mbox-small, .metadata";
  const MW_STRIP_INLINE = ".mw-editsection, sup.reference, .noprint";
  const TVT_IGNORED = ".folderlabel, .ad-unit, .proper-ad-unit, .article-buttons, .section-links, .sidebar, .watch-list, .acaptionright";
  const SE_IGNORED = ".js-voting-container, .votecell, .post-menu, .js-post-menu, .comments, .js-comments-container, .post-signature, .user-info, .js-add-link";
  const DISCOURSE_IGNORED = ".post-menu-area, .post-controls, .topic-map, .post-infos, .topic-meta-data, .lightbox-wrapper .meta, .cooked-selection-barrier";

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
  function readingSiteCandidatesAt(path, x = null, y = null, enabled = null, {
    atPoint = () => document.elementsFromPoint(x, y),
    matchingElements = matchElements,
    rectangle,
  } = {}) {
    const posts = !enabled || enabled.has("posts-and-cards");
    const links = !enabled || enabled.has("links");
    const media = !enabled || enabled.has("media");
    const host = normalizeHost(location.hostname) ?? "";
    const results = [];

    // 1. Hacker News (news.ycombinator.com)
    if (posts && host === "news.ycombinator.com") {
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
    if (posts || links) {
      const isArxiv = host === "arxiv.org" || host.endsWith(".arxiv.org");
      const arxivMatch = isArxiv
        ? /^\/(?:abs|pdf|html)\/((?:\d{4}\.\d{4,5}|[a-z-]+(?:\.[A-Z]{2})?\/\d{7})(?:v\d+)?)(?:\.pdf)?$/i.exec(location.pathname)
        : null;
      const arxivId = arxivMatch?.[1] ?? null;

      const citationTitle = collapsed(document.querySelector("meta[name='citation_title']")?.getAttribute("content"));
      const citationPdfRaw = document.querySelector("meta[name='citation_pdf_url']")?.getAttribute("content");
      const citationPdf = citationPdfRaw ? parseURL(citationPdfRaw, document.baseURI)?.href ?? null : null;
      const citation = citationTitle || (citationPdf && isWebAddress(citationPdf));
      const citationAuthors = posts && (arxivId || citation)
        ? matchingElements(document, "meta[name='citation_author']").map((meta) => collapsed(meta.getAttribute("content"))).filter(Boolean)
        : [];

      if (arxivId) {
        const canonicalAbs = `https://arxiv.org/abs/${arxivId}`;
        const pdfURL = citationPdf && isWebAddress(citationPdf) ? citationPdf : `https://arxiv.org/pdf/${arxivId}.pdf`;
        const headingTitle = collapsed(document.querySelector("h1.title")?.textContent).replace(/^Title:\s*/i, "");
        const paperTitle = citationTitle || headingTitle || collapsed(document.title) || `arXiv:${arxivId}`;
        const abstractText = posts ? collapsed(document.querySelector("blockquote.abstract")?.textContent).replace(/^Abstract:\s*/i, "") : "";
        const authorLine = citationAuthors.length > 0 ? `\n${citationAuthors.join(", ")}` : "";
        if (posts) results.push({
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
        if (links) results.push({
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

      if (citation) {
        const citationDate = collapsed(
          document.querySelector("meta[name='citation_date'], meta[name='citation_publication_date']")?.getAttribute("content"),
        );
        const citationYear = /\b(19|20)\d{2}\b/.exec(citationDate)?.[0] ?? "";

        const paperTitle =
          citationTitle ||
          collapsed(document.querySelector("meta[property='og:title']")?.getAttribute("content")) ||
          collapsed(document.title);
        const abstractText = posts ? collapsed(
          document.querySelector("meta[name='citation_abstract'], meta[name='dc.description']")?.getAttribute("content"),
        ) : "";
        const firstAuthor = citationAuthors[0] ?? "";
        const detail = firstAuthor
          ? shortened(citationYear ? `${firstAuthor}, ${citationYear}` : firstAuthor, 24)
          : hostDetail(location.href);
        const authorLine = citationAuthors.length > 0 ? `\n${citationAuthors.join(", ")}` : "";
        if (posts) results.push({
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
        if (links && citationPdf && isWebAddress(citationPdf) && citationPdf !== location.href) {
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
    }

    // 3. Direct PDF viewer pages
    const isPdfViewer =
      links && (document.contentType === "application/pdf" ||
      (/\.pdf$/i.test(location.pathname) && Boolean(document.querySelector("embed[type='application/pdf']"))));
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
    const isSubstack = posts && (
      host === "substack.com" ||
      host.endsWith(".substack.com") ||
      /substack/i.test(document.querySelector("meta[name='generator']")?.getAttribute("content") ?? "") ||
      Boolean(document.querySelector("link[href*='substackcdn.com']")));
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

    if (!posts && !media) return results;

    const generator = document.querySelector("meta[name='generator']")?.getAttribute("content") ?? "";

    // 5. MediaWiki
    const wikiRoot = document.querySelector("#mw-content-text .mw-parser-output");
    if (/mediawiki/i.test(generator) || wikiRoot) {
      if (media) {
        const directMedia = path.find(
          (node) => node instanceof HTMLImageElement || node instanceof HTMLVideoElement || node instanceof HTMLAudioElement,
        );
        let pointedImage = directMedia instanceof HTMLImageElement ? directMedia : null;
        if (!pointedImage && !directMedia && typeof x === "number" && typeof y === "number" &&
            !(path.length <= 2 && (path[0] === document.body || path[0] === document.documentElement))) {
          const topMedia = atPoint().find(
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
            detail: dimensionsDetail(pointedImage, rectangle) || "Wikimedia",
            address: upgraded,
            title: collapsed(pointedImage.alt).slice(0, 300) || undefined,
          });
        }
      }

      const articleBaseURL = canonicalPageURL().split("#")[0];
      if (posts && isWebAddress(articleBaseURL)) {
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

    if (!posts) return results;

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

  globalThis.universalLikeButtonCaptureReading = {
    readingSiteCandidatesAt,
    upgradeWikimediaImageAddress,
  };
})();
