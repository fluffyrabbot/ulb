// SPDX-License-Identifier: MIT

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

import { EXTERNAL_REACTIONS } from "../BrowserExtension/protocol.js";
import { REQUEST_DEFINITION } from "../BrowserExtension/requestDefinition.js";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, "..");

async function loadCaptureProductHelpers() {
  const sandbox = {
    URL,
    URLSearchParams,
    console,
    document: { baseURI: "https://example.com/" },
    window: {},
    location: { href: "https://example.com/" },
  };
  sandbox.globalThis = sandbox;
  sandbox.universalLikeButtonCaptureDOM = {
    bestImageAddress: () => null,
    createElementMatcher: () => () => false,
    hostDetail: () => "",
    isSavableImageAddress: () => false,
    isVisibleElement: () => true,
  };
  sandbox.universalLikeButtonCaptureText = {
    MAXIMUM_LIVE_ARTICLE_LENGTH: 64_000,
  };

  const context = vm.createContext(sandbox);
  const commonCode = await readFile(path.join(repoRoot, "BrowserExtension/siteScriptCommon.js"), "utf8");
  const productCode = await readFile(path.join(repoRoot, "BrowserExtension/captureProduct.js"), "utf8");
  vm.runInContext(commonCode, context, { filename: "siteScriptCommon.js" });
  vm.runInContext(productCode, context, { filename: "captureProduct.js" });
  return {
    captureProduct: context.universalLikeButtonCaptureProduct,
    common: context.universalLikeButtonCommon,
  };
}

test("JS captureProduct canonicalizeProductURL matches shared Swift-JS fixture corpus", async () => {
  const { captureProduct: { canonicalizeProductURL }, common: { isCheckoutOrPaymentURL } } = await loadCaptureProductHelpers();
  const fixturePath = path.join(__dirname, "fixtures/product-url-canonicalizer-cases.json");
  const fixture = JSON.parse(await readFile(fixturePath, "utf8"));

  for (const entry of fixture.canonicalize) {
    const actual = canonicalizeProductURL(entry.input, entry.stripFragment);
    assert.equal(actual, entry.expected, `Canonicalization mismatch for '${entry.name}'`);
  }

  for (const entry of fixture.checkout) {
    const actual = isCheckoutOrPaymentURL(entry.url);
    assert.equal(actual, entry.expected, `Checkout guard mismatch for '${entry.url}'`);
  }
});

test("REQUEST_DEFINITION generated externalReactions and sites match protocol.js", () => {
  const protocolReactions = EXTERNAL_REACTIONS.map((entry) => entry.identifier);
  const protocolSites = [...new Set(EXTERNAL_REACTIONS.map((entry) => entry.siteIdentifier))];
  assert.deepEqual(REQUEST_DEFINITION.externalReactions, protocolReactions);
  assert.deepEqual(REQUEST_DEFINITION.sites, protocolSites);
});
