// SPDX-License-Identifier: MIT
// Unit tests for ULB-04 (Unicode-safe UTF-16/grapheme truncation across capture boundaries)
// and ULB-05 (5-locale extension message catalog, fallback rules, and DOM/menu/outcome L10n).

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";
import vm from "node:vm";

import {
  EXTENSION_MESSAGES,
  MAXIMUM_EXTERNAL_TITLE_LENGTH,
  MAXIMUM_WORDS_LENGTH,
  applyDocumentTranslations,
  externalReactionOutcomeTitle,
  externalReactionRequest,
  menuDefinitions,
  notConnectedMessage,
  outcomeTitle,
  preservationTierLabel,
  resolveExtensionLocale,
  retryMenuDefinition,
  saveRequestForCandidate,
  saveRequestFromMenuClick,
  siteNotFoundText,
  t,
  truncateUnicode,
} from "../BrowserExtension/protocol.js";
import { repositoryDirectory } from "../TestSupport/index.mjs";

const LOCALES = ["en", "zh-Hans", "zh-Hant", "es-419", "vi"];

function assertWellFormedAndBounded(value, limit, label) {
  assert.equal(typeof value, "string", `${label} must be a string`);
  assert.equal(value.isWellFormed(), true, `${label} must not contain lone UTF-16 surrogates`);
  assert.ok(value.length <= limit, `${label} length ${value.length} exceeds ${limit}`);
}

test("ULB-04: truncateUnicode preserves surrogate pairs, grapheme clusters, NFC Vietnamese, and CJK supplementary planes", () => {
  const books = "a".repeat(299) + "📚";
  const cutBooks = truncateUnicode(books, 300);
  assertWellFormedAndBounded(cutBooks, 300, "299 a + 📚");
  assert.equal(cutBooks, "a".repeat(299));

  const orange = "b".repeat(99_999) + "🍊";
  const cutOrange = truncateUnicode(orange, 100_000);
  assertWellFormedAndBounded(cutOrange, 100_000, "99999 b + 🍊");
  assert.equal(cutOrange, "b".repeat(99_999));

  // Vietnamese precomposed NFC and decomposed NFD combining marks must not be severed.
  const vietNFC = "Tiếng Việt ";
  const cutViet = truncateUnicode(vietNFC.repeat(30), 300);
  assertWellFormedAndBounded(cutViet, 300, "Vietnamese NFC");
  const nfdCluster = "e\u0302\u0323"; // ệ in NFD (3 UTF-16 code units)
  assert.equal(truncateUnicode("x".repeat(298) + nfdCluster, 300), "x".repeat(298));
  assert.equal(truncateUnicode("x".repeat(297) + nfdCluster, 300), "x".repeat(297) + nfdCluster);

  // CJK Unified Ideographs Extension B (surrogate pair: 2 UTF-16 code units per character).
  const cjkExtB = "𠀀".repeat(160);
  const cutCjk = truncateUnicode(cjkExtB, 300);
  assertWellFormedAndBounded(cutCjk, 300, "CJK Ext B");
  assert.equal(cutCjk, "𠀀".repeat(150));
  assert.equal(truncateUnicode("𠀀".repeat(150), 299), "𠀀".repeat(149));

  // ZWJ family emoji (11 UTF-16 code units) must stay intact or be dropped whole.
  const family = "👨\u200d👩\u200d👧\u200d👦";
  assert.equal(truncateUnicode("z".repeat(295) + family, 300), "z".repeat(295));
  assert.equal(truncateUnicode("z".repeat(289) + family, 300), "z".repeat(289) + family);

  // Degenerate bounds.
  assert.equal(truncateUnicode("hello", 0), "");
  assert.equal(truncateUnicode("hello", -5), "");
  assert.equal(truncateUnicode(null, 10), "");
});

test("ULB-04: protocol request builders never split surrogate pairs at title/text boundaries", () => {
  const tab = { url: "https://example.com/article", title: "a".repeat(299) + "📚" };
  const extReq = externalReactionRequest(tab, {
    externalReaction: "x-like",
    given: true,
    address: "https://x.com/octocat/status/42",
    title: "a".repeat(299) + "📚",
    words: "b".repeat(99_999) + "🍊",
  });
  assertWellFormedAndBounded(extReq.pageTitle, MAXIMUM_EXTERNAL_TITLE_LENGTH, "external pageTitle");
  assertWellFormedAndBounded(extReq.title, MAXIMUM_EXTERNAL_TITLE_LENGTH, "external title");
  assertWellFormedAndBounded(extReq.text, MAXIMUM_WORDS_LENGTH, "external text");
  assert.equal(extReq.title.endsWith("a"), true);
  assert.equal(extReq.text.endsWith("b"), true);

  const candReq = saveRequestForCandidate(tab, "heart", {
    kind: "post",
    address: "https://example.com/post/1",
    title: "𠀀".repeat(160),
    text: "b".repeat(99_999) + "🍊",
  });
  assertWellFormedAndBounded(candReq.title, MAXIMUM_EXTERNAL_TITLE_LENGTH, "candidate title");
  assertWellFormedAndBounded(candReq.text, MAXIMUM_WORDS_LENGTH, "candidate text");

  const menuReq = saveRequestFromMenuClick(
    { selectionText: "b".repeat(99_999) + "🍊" },
    tab,
    { menuName: "text", reactionId: "heart" },
  );
  assertWellFormedAndBounded(menuReq.text, MAXIMUM_WORDS_LENGTH, "menu selection text");
  assertWellFormedAndBounded(menuReq.pageTitle, MAXIMUM_EXTERNAL_TITLE_LENGTH, "menu pageTitle");
});

test("ULB-04: reactionWatcher wordsOf respects UTF-16 ceiling without splitting emoji", async () => {
  const commonSource = await readFile(path.join(repositoryDirectory, "BrowserExtension", "siteScriptCommon.js"), "utf8");
  const watcherSource = await readFile(path.join(repositoryDirectory, "BrowserExtension", "reactionWatcher.js"), "utf8");
  const context = { globalThis: {} };
  vm.runInNewContext(commonSource, context);
  const { truncateUnicode: vmTruncate, shortened } = context.globalThis.universalLikeButtonCommon;
  assert.equal(vmTruncate("a".repeat(299) + "📚", 300), "a".repeat(299));
  assert.equal(shortened("a".repeat(299) + "📚", 300), "a".repeat(299) + "…");
  // Ensure reactionWatcher.js contains zero raw `.slice(0,` calls for titles/words.
  assert.equal(watcherSource.includes(".slice(0, 300)"), false);
  assert.equal(watcherSource.includes(".slice(0, 100_000)"), false);
  assert.equal(watcherSource.includes("truncateUnicode("), true);
});

test("ULB-05: all 5 locales cover every English message key with zero omissions and safe interpolation", () => {
  const enKeys = Object.keys(EXTENSION_MESSAGES.en).sort();
  assert.ok(enKeys.length > 80);
  for (const locale of LOCALES) {
    assert.ok(EXTENSION_MESSAGES[locale], `missing locale ${locale}`);
    const keys = Object.keys(EXTENSION_MESSAGES[locale]).sort();
    assert.deepEqual(keys, enKeys, `locale ${locale} key mismatch vs en`);
    for (const key of enKeys) {
      assert.equal(typeof EXTENSION_MESSAGES[locale][key], "string", `${locale}.${key} must be string`);
      assert.ok(EXTENSION_MESSAGES[locale][key].length > 0, `${locale}.${key} must be non-empty`);
    }
  }

  // Fallback mapping matches Safari/Chrome UI language variants.
  assert.equal(resolveExtensionLocale("zh-CN"), "zh-Hans");
  assert.equal(resolveExtensionLocale("zh_SG"), "zh-Hans");
  assert.equal(resolveExtensionLocale("zh-TW"), "zh-Hant");
  assert.equal(resolveExtensionLocale("zh-HK"), "zh-Hant");
  assert.equal(resolveExtensionLocale("zh-Hant-MO"), "zh-Hant");
  assert.equal(resolveExtensionLocale("es-MX"), "es-419");
  assert.equal(resolveExtensionLocale("es"), "es-419");
  assert.equal(resolveExtensionLocale("vi-VN"), "vi");
  assert.equal(resolveExtensionLocale("fr-FR"), "en");

  // Single-pass interpolation must not recursively expand user reaction names containing `{foo}`.
  assert.equal(
    t("bar.savedUnder", { reaction: "{other}" }, "en"),
    "Saved under {other}.",
  );

  // Confirm Vietnamese rescue.idle explicitly reflects manual scrolling (no auto-scroll claim).
  assert.doesNotMatch(EXTENSION_MESSAGES.vi["rescue.idle"], /Tự cuộn/);
});

test("ULB-05: menus, replies, outcomes, site checks, tiers, and HTML documents localize across all 5 locales", async () => {
  const fakeSafari = { runtime: { getURL: () => "safari-web-extension://id/" } };
  const fakeChrome = { runtime: { getURL: () => "chrome-extension://id/" } };
  const reactions = [{ id: "heart", title: "Heart", symbol: "♥" }];

  for (const locale of LOCALES) {
    const menus = menuDefinitions(reactions, locale);
    assert.equal(menus[0].title, EXTENSION_MESSAGES[locale]["menu.root"]);
    assert.equal(retryMenuDefinition(locale).title, EXTENSION_MESSAGES[locale]["menu.retry"]);
    assert.equal(notConnectedMessage(fakeSafari, locale), EXTENSION_MESSAGES[locale]["host.notConnectedSafari"]);
    assert.equal(notConnectedMessage(fakeChrome, locale), EXTENSION_MESSAGES[locale]["host.notConnected"]);
    assert.ok(outcomeTitle({ ok: true, saved: "image" }, "image", locale).length > 0);
    assert.ok(externalReactionOutcomeTitle({ ok: true, saved: "image" }, { externalReaction: "x-like", given: true }, locale).length > 0);
    assert.ok(siteNotFoundText({ since: "2027-01-01", postsFound: false }, locale).length > 0);
    assert.ok(preservationTierLabel("local-media-and-text", locale).length > 0);
    if (locale !== "en") {
      assert.notEqual(menus[0].title, EXTENSION_MESSAGES.en["menu.root"], `${locale} menu root should be localized`);
      assert.notEqual(retryMenuDefinition(locale).title, EXTENSION_MESSAGES.en["menu.retry"], `${locale} retry menu should be localized`);
    }
  }

  // Verify every data-i18n* attribute in popup.html and welcome.html maps to a real catalog key.
  for (const htmlFile of ["popup.html", "welcome.html"]) {
    const html = await readFile(path.join(repositoryDirectory, "BrowserExtension", htmlFile), "utf8");
    const keys = [...html.matchAll(/data-i18n(?:-[a-z-]+)?="([^"]+)"/g)].map((m) => m[1]);
    assert.ok(keys.length >= 7, `${htmlFile} should declare data-i18n keys`);
    for (const key of keys) {
      assert.ok(Object.hasOwn(EXTENSION_MESSAGES.en, key), `${htmlFile} references missing i18n key ${key}`);
    }
  }

  // Exercise applyDocumentTranslations against a fake DOM.
  const els = [
    { dataset: { i18n: "popup.heading" }, textContent: "" },
    { dataset: { i18nAriaLabel: "popup.tabsLabel" }, setAttribute(k, v) { this[k] = v; } },
  ];
  const doc = {
    documentElement: { lang: "en" },
    querySelectorAll(sel) {
      if (sel === "[data-i18n]") return [els[0]];
      if (sel === "[data-i18n-aria-label]") return [els[1]];
      return [];
    },
  };
  applyDocumentTranslations(doc, "zh-Hans");
  assert.equal(doc.documentElement.lang, "zh-Hans");
  assert.equal(els[0].textContent, EXTENSION_MESSAGES["zh-Hans"]["popup.heading"]);
  assert.equal(els[1]["aria-label"], EXTENSION_MESSAGES["zh-Hans"]["popup.tabsLabel"]);
});
