// SPDX-License-Identifier: MIT
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import vm from "node:vm";

import { BUNDLED_CAPTURE_BAR_SCRIPTS, CAPTURE_BAR_SCRIPTS } from "../BrowserExtension/protocol.js";

const sources = await Promise.all(CAPTURE_BAR_SCRIPTS.slice(0, -1).map((file) =>
  readFile(new URL(`../BrowserExtension/${file}`, import.meta.url), "utf8")));
const bundledSources = await Promise.all(BUNDLED_CAPTURE_BAR_SCRIPTS.slice(0, -1).map((file) =>
  readFile(new URL(`../BrowserExtension/${file}`, import.meta.url), "utf8")));

async function captureFixture(address, scriptSources = sources) {
  const reads = { selectors: [], hits: 0, nodes: 0, rectangles: 0, selection: 0, walks: 0 };
  class Element {
    constructor(localName, attributes = {}) {
      this.localName = localName;
      this.nodeType = 1;
      this.attributes = attributes;
    }

    matches(selector) {
      return selector.split(", ").includes(this.localName);
    }

    getAttribute(name) {
      return this.attributes[name] ?? null;
    }

    querySelector() {
      return null;
    }

    getBoundingClientRect() {
      reads.rectangles++;
      return { width: 100, height: 60, left: 0, top: 0, right: 100, bottom: 60 };
    }
  }
  class Image extends Element {
    checkVisibility() { return true; }
  }
  class Anchor extends Element {}
  const selectors = new Map();
  const lists = new Map();
  const hits = [];
  const location = new URL(address);
  const document = {
    title: "Fixture page",
    baseURI: address,
    body: new Element("body"),
    documentElement: new Element("html"),
    querySelector(selector) {
      reads.selectors.push(selector);
      return selectors.get(selector) ?? null;
    },
    querySelectorAll(selector) {
      reads.selectors.push(selector);
      return lists.get(selector) ?? [];
    },
    elementsFromPoint() {
      reads.hits++;
      return hits;
    },
    createTreeWalker(root) {
      reads.walks++;
      const nodes = root.descendants ?? [];
      let index = 0;
      return {
        nextNode() {
          const node = nodes[index++] ?? null;
          if (node) reads.nodes++;
          return node;
        },
        set currentNode(node) {
          index = nodes.indexOf(node) + 1;
        },
      };
    },
    getSelection() {
      reads.selection++;
      return null;
    },
  };
  const context = vm.createContext({
    URL, location, document, Element, HTMLElement: Element, HTMLImageElement: Image, HTMLAnchorElement: Anchor,
    HTMLInputElement: class {}, HTMLTextAreaElement: class {}, HTMLIFrameElement: class {},
    HTMLVideoElement: class {}, HTMLAudioElement: class {}, HTMLCanvasElement: class {}, SVGAElement: class {},
    NodeFilter: { SHOW_ELEMENT: 1 }, Node: { ELEMENT_NODE: 1, TEXT_NODE: 3 },
    getComputedStyle: () => ({ display: "block", opacity: "1", visibility: "visible" }),
  });
  for (const source of scriptSources) vm.runInContext(source, context);
  const detectors = context.universalLikeButtonCaptureDetectors;
  const resolve = (path, enabledTargets) => detectors.resolveCandidates({
    clientX: 15, clientY: 15, composedPath: () => path,
  }, { enabledTargets });
  return { Anchor, Element, Image, context, detectors, document, hits, lists, reads, resolve, selectors };
}

test("page-only capture reads page metadata without site, product, media, or article traversal", async () => {
  const { Element, context, document, reads, resolve, selectors } = await captureFixture("https://shop.example/products/coat");
  const article = new Element("article");
  document.body.descendants = Array.from({ length: 32_768 }, () => new Element("div"));
  Object.defineProperty(context, "universalLikeButtonSiteExtractors", {
    get: () => assert.fail("page-only resolution should never consult the site adapters"),
  });
  selectors.set("meta[property='og:title']", new Element("meta", { content: " Page metadata " }));

  assert.deepEqual(structuredClone(resolve([article, document.body], ["page"])), [{
    family: "page", kind: "page", source: "generic", label: "Page", detail: "shop.example",
    address: "https://shop.example/products/coat", title: "Page metadata", id: "url:https://shop.example/products/coat",
  }]);
  assert.deepEqual(reads, {
    selectors: ["meta[property='og:title']"], hits: 0, nodes: 0, rectangles: 0, selection: 0, walks: 0,
  });
});

test("full capture keeps site precedence, generic ranking, and the four-candidate limit", async () => {
  const { Anchor, Element, Image, context, document, hits, reads, resolve } = await captureFixture("https://x.com/reader/status/42");
  const scope = new Element("article");
  const code = new Element("pre", { "data-language": "js" });
  code.textContent = "const value = 42;";
  const link = new Anchor("a", { href: "/reference.pdf" });
  const image = new Image("img", { alt: "Illustration" });
  image.src = "https://pbs.twimg.com/media/photo.jpg";
  scope.descendants = [image];
  hits.push(scope);
  context.xDom = { isXMediaImage: () => true };
  context.universalLikeButtonSiteExtractors = {
    x: {
      postSelector: "article",
      extractPost: () => ({ address: "https://x.com/reader/status/42", title: "Post title", words: "Post text", media: [] }),
    },
  };
  document.getSelection = () => ({
    rangeCount: 1,
    toString: () => "selected phrase",
    getRangeAt: () => ({ getClientRects: () => [{ width: 40, height: 40, left: 0, top: 0, right: 40, bottom: 40 }] }),
  });

  const candidates = Array.from(resolve([code, link, document.body]), (candidate) => [
    candidate.family, candidate.source, candidate.label, candidate.address ?? candidate.text,
  ]);
  assert.deepEqual(candidates, [
    ["selection", "generic", "Selection", "selected phrase"],
    ["media", "site", "Image", image.src],
    ["posts-and-cards", "site", "Post", "https://x.com/reader/status/42"],
    ["links", "generic", "Document", "https://x.com/reference.pdf"],
  ]);
  assert.equal(reads.hits, 1, "site scope and post lookup share a hit test");
  assert.equal(reads.rectangles, 1, "media ranking and labeling share geometry");
  assert.equal(reads.walks, 1, "video and image selectors share the scoped traversal");
  assert.equal(reads.nodes, 1);
});

test("overlapping media scopes reuse the narrower traversal without dropping later siblings", async () => {
  const { Element, Image, reads, resolve } = await captureFixture("https://example.org/gallery");
  const inner = new Element("div");
  const outer = new Element("div");
  const image = new Image("img");
  image.src = "https://example.org/photo.jpg";
  inner.descendants = Array.from({ length: 1000 }, () => new Element("span"));
  outer.descendants = [inner, ...inner.descendants, image];

  const [candidate] = resolve([inner, outer], ["media"]);
  assert.equal(candidate.address, image.src);
  assert.equal(reads.nodes, 1002);
  assert.equal(reads.rectangles, 1);
});

test("the links-only configuration still recognizes an arXiv PDF without reading the paper body", async () => {
  const { reads, resolve } = await captureFixture("https://arxiv.org/abs/2401.00001");
  const candidates = structuredClone(resolve([], ["links"]));
  assert.equal(candidates[0].address, "https://arxiv.org/pdf/2401.00001.pdf");
  assert.equal(candidates[0].site, "arxiv");
  assert.equal(candidates.length, 1);
  assert.equal(reads.walks, 0);
  assert.equal(reads.selectors.includes("blockquote.abstract"), false);
});

test("rendered prose follows manual slot assignment order", async () => {
  const { Element, context } = await captureFixture("https://example.org/essay");
  const paragraph = new Element("p");
  const slot = new Element("slot");
  const first = { nodeType: 3, nodeValue: "Second in the composed tree." };
  const second = { nodeType: 3, nodeValue: "First in the composed tree. " };
  paragraph.firstChild = first;
  first.nextSibling = second;
  paragraph.shadowRoot = { host: paragraph, firstChild: slot, slotAssignment: "manual" };
  slot.getRootNode = () => paragraph.shadowRoot;
  slot.assignedNodes = () => [second, first];

  const text = context.universalLikeButtonCaptureText.extractLiveArticleText(paragraph, { minimumLength: 1 });
  assert.equal(text, "First in the composed tree. Second in the composed tree.");
});

test("product resolution reads the live variant URL on every invocation", async () => {
  const { context, lists, resolve } = await captureFixture("https://shop.example/products/coat?variant=1");
  lists.set("script[type='application/ld+json']", [{ textContent: JSON.stringify({
    "@context": "https://schema.org",
    "@type": "Product",
    name: "Coat",
    image: "https://shop.example/coat.jpg",
    url: "https://shop.example/products/coat",
    offers: [
      { "@type": "Offer", price: "20", priceCurrency: "USD", url: "https://shop.example/products/coat?variant=1" },
      { "@type": "Offer", price: "35", priceCurrency: "USD", url: "https://shop.example/products/coat?variant=2" },
    ],
  }) }]);

  const first = resolve([], ["posts-and-cards"])[0];
  assert.equal(first.product.price, "$20");
  assert.equal(first.media[0].address, "https://shop.example/coat.jpg");
  assert.match(first.address, /variant=1$/);
  context.location = new URL("https://shop.example/products/coat?variant=2");
  const second = resolve([], ["posts-and-cards"])[0];
  assert.equal(second.product.price, "$35");
  assert.match(second.address, /variant=2$/);
});

test("bundled captureDetectors works without captureProduct.js or captureReading.js", async () => {
  const { Element, Image, context, document, hits, lists, resolve } = await captureFixture(
    "https://x.com/reader/status/42",
    bundledSources,
  );
  assert.equal(context.universalLikeButtonCaptureProduct, undefined);
  assert.equal(context.universalLikeButtonCaptureReading, undefined);
  assert.deepEqual(structuredClone(context.universalLikeButtonCaptureDetectors.productCandidatesAt([], () => [])), []);

  const scope = new Element("article");
  const image = new Image("img", { alt: "Illustration" });
  image.src = "https://pbs.twimg.com/media/photo.jpg?name=small";
  scope.descendants = [image];
  hits.push(scope);
  context.xDom = { isXMediaImage: () => true };
  context.universalLikeButtonSiteExtractors = {
    x: {
      postSelector: "article",
      extractPost: () => ({ address: "https://x.com/reader/status/42", title: "Post title", words: "Post text", media: [] }),
    },
  };
  lists.set("script[type='application/ld+json']", [{ textContent: JSON.stringify({
    "@context": "https://schema.org",
    "@type": "Product",
    name: "Ignored without product script",
    offers: { "@type": "Offer", price: "20", priceCurrency: "USD" },
  }) }]);

  const candidates = Array.from(resolve([document.body]), (candidate) => [
    candidate.family, candidate.source, candidate.label, candidate.address,
  ]);
  assert.deepEqual(candidates, [
    ["media", "site", "Image", "https://pbs.twimg.com/media/photo.jpg?name=small"],
    ["posts-and-cards", "site", "Post", "https://x.com/reader/status/42"],
  ]);

  const readingFixture = await captureFixture("https://arxiv.org/abs/2401.00001", bundledSources);
  assert.deepEqual(
    Array.from(readingFixture.resolve([], ["links"]), (candidate) => candidate.site ?? candidate.kind),
    [],
  );
  const wikiImage = new readingFixture.Image("img");
  wikiImage.src = "https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/Test.jpg/320px-Test.jpg";
  assert.equal(readingFixture.resolve([wikiImage, readingFixture.document.body], ["media"])[0].address, wikiImage.src);
});
