// SPDX-License-Identifier: MIT
// Composed-tree traversal and rendered article prose used by web capture detectors.

(() => {
  const { collapsed } = globalThis.universalLikeButtonCommon;
  const { isVisibleElement } = globalThis.universalLikeButtonCaptureDOM;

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

  const LIVE_ARTICLE_IGNORED_SELECTOR =
    "nav, aside, footer, form, button, script, style, noscript, svg, template, [contenteditable]:not([contenteditable='false']), textarea, input, select, [role='navigation'], [role='complementary'], [aria-hidden='true'], .subscription-widget, .subscription-widget-wrap, .paywall, .comments-section, .post-ufi";
  const LIVE_ARTICLE_BLOCK_SELECTOR = "h1, h2, h3, h4, p, li, blockquote, pre";
  const MAXIMUM_LIVE_ARTICLE_LENGTH = 100_000;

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
    if (element.hidden || element.getAttribute("aria-hidden") === "true") return true;
    const style = getComputedStyle(element);
    return (
      style.display === "none" ||
      parseFloat(style.opacity) === 0 ||
      style.visibility === "hidden" ||
      style.visibility === "collapse"
    );
  }

  function isVisualParentHidden(frame) {
    if (frame.visualParentHidden !== undefined) return frame.visualParentHidden;
    frame.visualParentHidden =
      frame.visualParent instanceof Element ? isHiddenInlineElement(frame.visualParent) : false;
    return frame.visualParentHidden;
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
        if (isVisualParentHidden(frame)) continue;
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
            !isVisualParentHidden(frame) &&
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
        if (isVisualParentHidden(frame)) continue;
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

  globalThis.universalLikeButtonCaptureText = {
    LIVE_ARTICLE_IGNORED_SELECTOR,
    MAXIMUM_LIVE_ARTICLE_LENGTH,
    codeLanguageOf,
    extractLiveArticleBlocks,
    extractLiveArticleText,
    firstEligibleElement,
    firstVisibleHeadingText,
    formatFencedCode,
    hasExcludedOrHiddenAncestor,
    visibleHeadingText,
  };
})();
