// What the page says of the release agrees with the project, and every icon the page
// draws is among the outlines written for it.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";

import { KINDS, STANDARD_REACTIONS, SYMBOL_CHOICES, TINT_COLORS } from "../docs/demonstrationStore.js";
import { release } from "../docs/release.js";
import { tablerIconPaths } from "../docs/tablerIconPaths.js";
import { pageDirectory, repositoryDirectory } from "./support.js";

test("the page names the version and the system the project builds for", async () => {
  const project = await readFile(path.join(repositoryDirectory, "project.yml"), "utf8");
  assert.equal(/CFBundleShortVersionString: "([^"]+)"/.exec(project)?.[1], release.version);
  assert.equal(/macOS: "([^"]+)"/.exec(project)?.[1], release.minimumSystemVersion);
});

test("an address is a web address or is not published", () => {
  for (const field of ["diskImageAddress", "extensionAddress", "sourceAddress"]) {
    const address = release[field];
    assert.ok(address === null || new URL(address).protocol === "https:", `${field} is neither null nor an https address`);
  }
});

test("every icon the page draws has an outline", async () => {
  const markup = await readFile(path.join(pageDirectory, "index.html"), "utf8");
  const script = await readFile(path.join(pageDirectory, "page.js"), "utf8");
  const drawn = new Set([
    ...STANDARD_REACTIONS.map((reaction) => reaction.icon.name),
    ...SYMBOL_CHOICES.map((choice) => choice.icon.name),
    ...KINDS.map((kind) => kind.icon),
    ...[...markup.matchAll(/data-icon="([^"]+)"/g)].map((match) => match[1]),
    ...[...script.matchAll(/iconElement\("([^"]+)"/g)].map((match) => match[1]),
  ]);
  assert.ok(drawn.size > 20);
  for (const name of drawn) assert.ok(tablerIconPaths[name]?.startsWith("M"), `no outline for ${name}`);
  for (const choice of [...STANDARD_REACTIONS, ...SYMBOL_CHOICES]) assert.ok(TINT_COLORS[choice.icon.tint], `no colour for ${choice.icon.tint}`);
});

test("the page loads nothing from another site", async () => {
  const markup = await readFile(path.join(pageDirectory, "index.html"), "utf8");
  const styles = await readFile(path.join(pageDirectory, "page.css"), "utf8");
  const loaded = [...markup.matchAll(/<(?:script|link|img|source|iframe)\b[^>]*\b(?:src|href)="([^"]+)"/g)].map((match) => match[1]);
  assert.ok(loaded.length >= 6);
  for (const address of loaded) assert.ok(!/^(?:[a-z]+:)?\/\//i.test(address), `${address} is loaded from another site`);
  assert.ok(!/url\(|@import/.test(styles), "the styles load a file");
});
