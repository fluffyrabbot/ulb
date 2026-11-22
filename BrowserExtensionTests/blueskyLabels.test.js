// What Bluesky's controls say in each language: the catalogs read, and the patterns kept.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";
import vm from "node:vm";

import { labelsOf, patternOf, rendered, translations } from "../Scripts/write-bluesky-labels.mjs";
import { extensionDirectory } from "./support.js";

/** The labels blueskyLabels.js holds, as the content script sees them. */
async function shippedLabels() {
  const context = {};
  context.globalThis = context;
  vm.runInNewContext(await readFile(path.join(extensionDirectory, "blueskyLabels.js"), "utf8"), context);
  return context.blueskyLabels;
}

/** What a label says by the shipped patterns: true, false, or null when it says neither or both. */
function says(labels, label) {
  const matches = (sources) => sources.some((source) => new RegExp(source, "su").test(label));
  const given = matches(labels.given);
  return given === matches(labels.notGiven) ? null : given;
}

test("a catalog's translations are read across lines, with their escapes, and empty ones left out", () => {
  const catalog = translations(`#: src/components/PostControls/index.tsx:274
msgid "Unlike ({0, plural, one {# like} other {# likes}})"
msgstr ""
"Gefällt mir nicht mehr ({0, plural, one {# Gefällt mir} "
"other {# Gefällt mir}})"

msgid "Add to saved posts"
msgstr "Zu \\"gespeicherten\\" Posts hinzufügen"

msgid "Remove from saved posts"
msgstr ""
`);
  assert.equal(catalog.get("Unlike ({0, plural, one {# like} other {# likes}})"), "Gefällt mir nicht mehr ({0, plural, one {# Gefällt mir} other {# Gefällt mir}})");
  assert.equal(catalog.get("Add to saved posts"), 'Zu "gespeicherten" Posts hinzufügen');
  assert.equal(catalog.has("Remove from saved posts"), false);
});

test("a message becomes a pattern of its words, with anything in place of its count", () => {
  const pattern = new RegExp(patternOf("いいねを外す（{0, plural, other {# 件のいいね}}）"), "su");
  assert.ok(pattern.test("いいねを外す（12 件のいいね）"));
  assert.ok(!pattern.test("いいねを外す"));
  assert.equal(rendered("Like ({0, plural, one {# like} other {# likes}})"), "Like (12 12)");
});

test("in a language whose label for a like given begins as the other's, each is still read as itself", () => {
  const german = translations(`msgid "Like ({0, plural, one {# like} other {# likes}})"
msgstr "Gefällt mir ({0, plural, one {# Gefällt mir} other {# Gefällt mir}})"

msgid "Unlike ({0, plural, one {# like} other {# likes}})"
msgstr "Gefällt mir nicht mehr ({0, plural, one {# Gefällt mir} other {# Gefällt mir}})"
`);
  const { labels, omitted } = labelsOf([["de", german]]);
  assert.deepEqual(omitted, []);
  assert.equal(says(labels.like, "Gefällt mir (3 Gefällt mir)"), false);
  assert.equal(says(labels.like, "Gefällt mir nicht mehr (4 Gefällt mir)"), true);
});

test("a language whose label for one state could be read as the other's is named, and says neither", () => {
  const confusing = translations(`msgid "Like ({0, plural, one {# like} other {# likes}})"
msgstr "Gustar ({0, plural, other {#}})"

msgid "Unlike ({0, plural, one {# like} other {# likes}})"
msgstr "Gustar ({0, plural, other {#}}) (no)"
`);
  const { labels, omitted } = labelsOf([["xx", confusing]]);
  assert.deepEqual(omitted, ["xx (like)"]);
  // Anything in place of the count lets the first read "3) (no" as one, so the label
  // of a like given says both, and so neither.
  assert.equal(says(labels.like, "Gustar (3) (no)"), null);
  assert.equal(says(labels.like, "Gustar (3)"), false);
});

test("the shipped labels read English and several of Bluesky's languages the right way round", async () => {
  const labels = await shippedLabels();
  assert.match(labels.revision, /^[0-9a-f]{40}$/);
  const cases = [
    ["like", "Like (63,827 likes)", false],
    ["like", "Unlike (63,828 likes)", true],
    ["like", "Gefällt mir (3 Gefällt mir)", false],
    ["like", "Gefällt mir nicht mehr (4 Gefällt mir)", true],
    ["like", "いいねする（3 件のいいね）", false],
    ["like", "いいねを外す（4 件のいいね）", true],
    ["save", "Add to saved posts", false],
    ["save", "Remove from saved posts", true],
    ["like", "Qapla' (3)", null],
  ];
  for (const [gesture, label, expected] of cases) assert.equal(says(labels[gesture], label), expected, label);
  assert.ok(labels.like.given.length > 20 && labels.save.given.length > 20);
});
