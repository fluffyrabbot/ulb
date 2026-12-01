// SPDX-License-Identifier: MIT
import assert from "node:assert/strict";

// Chromium's debugger can inspect closed roots. Give only Playwright's locator
// world access to the current bar. Page JavaScript still sees a closed root.
export async function inspectCaptureBar(page, { required = false } = {}) {
  const host = page.locator("[data-universal-like-button-bar]");
  if (required) await host.waitFor({ state: "attached" });
  if (!(await host.count())) return;
  const session = await page.context().newCDPSession(page);
  try {
    const contexts = [];
    session.on("Runtime.executionContextCreated", ({ context }) => contexts.push(context));
    await session.send("Runtime.enable");
    const { frameTree } = await session.send("Page.getFrameTree");
    const world = contexts.find(context => context.auxData?.frameId === frameTree.frame.id &&
      context.name.startsWith("__playwright_utility_world"));
    assert.ok(world, "Playwright locator world exists");
    const { root } = await session.send("DOM.getDocument");
    const { nodeId } = await session.send("DOM.querySelector", { nodeId: root.nodeId, selector: "[data-universal-like-button-bar]" });
    const { node } = await session.send("DOM.describeNode", { nodeId, pierce: true });
    const shadow = node.shadowRoots?.[0];
    assert.equal(shadow?.shadowRootType, "closed");
    const { object } = await session.send("DOM.resolveNode", { backendNodeId: shadow.backendNodeId, executionContextId: world.id });
    const result = await session.send("Runtime.callFunctionOn", {
      objectId: object.objectId,
      functionDeclaration: "function () { Object.defineProperty(this.host, 'shadowRoot', { value: this, configurable: true }); }",
    });
    assert.equal(result.exceptionDetails, undefined);
  } finally {
    await session.detach();
  }
}

if (process.argv[1] === import.meta.filename) {
  const { test } = await import("node:test");
  const { readFile } = await import("node:fs/promises");
  const vm = await import("node:vm");

  test("only a trusted context menu creates a closed root on an ordinary element", async () => {
    let contextMenu;
    let created = 0;
    const attached = new Error("root attached");
    const context = vm.createContext({
      URL,
      chrome: {
        runtime: { id: "extension", getManifest: () => ({ content_scripts: [] }) },
        storage: { local: { get: async () => ({ allSitesAccessGranted: true }) } },
      },
      location: { href: "https://example.com/", hostname: "example.com" },
      document: {
        contentType: "text/html",
        createElement(tag) {
          assert.equal(tag, "div");
          created++;
          return {
            setAttribute() {},
            attachShadow(options) {
              assert.equal(options.mode, "closed");
              throw attached;
            },
          };
        },
      },
      HTMLElement: class {},
      window: {
        addEventListener(type, listener) { if (type === "contextmenu") contextMenu = listener; },
        removeEventListener() {},
      },
      universalLikeButtonCaptureDetectors: { resolveCandidates: () => [{ kind: "page", label: "Page" }] },
    });
    for (const name of ["siteScriptCommon", "captureBar"]) {
      vm.runInContext(await readFile(new URL(`../BrowserExtension/${name}.js`, import.meta.url), "utf8"), context);
    }
    await new Promise((resolve) => setTimeout(resolve, 0));
    contextMenu({ isTrusted: false });
    assert.equal(created, 0);
    assert.throws(() => contextMenu({ isTrusted: true }), error => error === attached);
    assert.equal(created, 1);
  });
}
