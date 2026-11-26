// What the page says of the release agrees with the project, and every icon the page
// draws is among the outlines written for it.

import assert from "node:assert/strict";
import { readdir, readFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";

import { archiveProfiles } from "../docs/archiveProfiles.js";
import { KINDS, STANDARD_REACTIONS, SYMBOL_CHOICES, TINT_COLORS } from "../docs/demonstrationStore.js";
import { release } from "../docs/release.js";
import { tablerIconPaths } from "../docs/tablerIconPaths.js";
import { readProjectMetadata } from "../Scripts/lib/projectMetadata.mjs";
import { pageDirectory, repositoryDirectory } from "./support.js";

test("the page names the version and the system the project builds for", async () => {
  const metadata = await readProjectMetadata(repositoryDirectory);
  assert.equal(metadata.version, release.version);
  assert.equal(metadata.minimumSystemVersion, release.minimumSystemVersion);
});

test("an address is a web address or is not published", () => {
  for (const field of ["diskImageAddress", "extensionAddress", "sourceAddress"]) {
    const address = release[field];
    assert.ok(address === null || new URL(address).protocol === "https:", `${field} is neither null nor an https address`);
  }
});

test("every icon the page draws has an outline", async () => {
  const markup = await readFile(path.join(pageDirectory, "index.html"), "utf8");
  const uiFiles = (await readdir(path.join(pageDirectory, "ui")))
    .filter((name) => name.endsWith(".js"))
    .map((name) => path.join(pageDirectory, "ui", name));
  const scripts = await Promise.all([readFile(path.join(pageDirectory, "page.js"), "utf8"), ...uiFiles.map((file) => readFile(file, "utf8"))]);
  const drawn = new Set([
    ...STANDARD_REACTIONS.map((reaction) => reaction.icon.name),
    ...SYMBOL_CHOICES.map((choice) => choice.icon.name),
    ...archiveProfiles.flatMap((profile) => profile.reactions.map((reaction) => reaction.icon.name)),
    ...KINDS.map((kind) => kind.icon),
    ...[...markup.matchAll(/data-icon="([^"]+)"/g)].map((match) => match[1]),
    ...scripts.flatMap((script) => [...script.matchAll(/iconElement\(\s*(?:doc,\s*)?"([^"]+)"/g)].map((match) => match[1])),
  ]);
  assert.ok(drawn.size > 20);
  for (const name of drawn) assert.ok(tablerIconPaths[name]?.startsWith("M"), `no outline for ${name}`);
  assert.deepEqual(
    Object.keys(tablerIconPaths).sort(),
    [...drawn].sort(),
    "tablerIconPaths.js must contain exactly the icons drawn by docs/",
  );
  const allReactions = [...STANDARD_REACTIONS, ...SYMBOL_CHOICES, ...archiveProfiles.flatMap((profile) => profile.reactions)];
  for (const choice of allReactions) assert.ok(TINT_COLORS[choice.icon.tint], `no colour for ${choice.icon.tint}`);
});

test("the page loads nothing from another site", async () => {
  const markup = await readFile(path.join(pageDirectory, "index.html"), "utf8");
  const styles = await readFile(path.join(pageDirectory, "page.css"), "utf8");
  const loaded = [...markup.matchAll(/<(?:script|link|img|source|iframe)\b[^>]*\b(?:src|href)="([^"]+)"/g)].map((match) => match[1]);
  assert.ok(loaded.length >= 6);
  for (const address of loaded) assert.ok(!/^(?:[a-z]+:)?\/\//i.test(address), `${address} is loaded from another site`);
  assert.ok(!/url\(|@import/.test(styles), "the styles load a file");
});

const SITE_FAMILIES = [
  { name: "X", hosts: new Set(["x.com", "twitter.com", "mobile.x.com", "mobile.twitter.com"]) },
  { name: "YouTube", hosts: new Set(["www.youtube.com"]) },
  { name: "Reddit", hosts: new Set(["reddit.com", "*.reddit.com"]) },
  { name: "GitHub", hosts: new Set(["github.com"]) },
  { name: "Bluesky", hosts: new Set(["bsky.app"]) },
  { name: "Pinterest", test: (host) => /^(?:\*\.)?pinterest\.[a-z.]+$/.test(host) },
];

function siteNameForPattern(pattern) {
  const host = /^https:\/\/([^/]+)\//.exec(pattern)?.[1];
  assert.ok(host, `unexpected content_script match pattern: ${pattern}`);
  const match = SITE_FAMILIES.find((site) => (site.hosts ? site.hosts.has(host) : site.test(host)));
  assert.ok(match, `unmapped content_script host in manifest.json: ${host} — update docs/index.html and SITE_FAMILIES`);
  return match.name;
}

test("the page documents every site in the extension manifest", async () => {
  const manifest = JSON.parse(await readFile(path.join(repositoryDirectory, "BrowserExtension", "manifest.json"), "utf8"));
  const markup = await readFile(path.join(pageDirectory, "index.html"), "utf8");

  const manifestSites = new Set();
  for (const script of manifest.content_scripts ?? []) {
    for (const pattern of script.matches ?? []) manifestSites.add(siteNameForPattern(pattern));
  }
  assert.ok(manifestSites.size >= 6);

  const sitesSection = /<section\b[^>]*id="sites"[^>]*>[\s\S]*?<\/section>/.exec(markup)?.[0];
  const privacySection = /<section\b[^>]*id="privacy"[^>]*>[\s\S]*?<\/section>/.exec(markup)?.[0];
  assert.ok(sitesSection, "missing #sites section in docs/index.html");
  assert.ok(privacySection, "missing #privacy section in docs/index.html");

  for (const site of manifestSites) {
    const word = new RegExp(`\\b${site}\\b`);
    assert.match(sitesSection, word, `#sites does not name ${site}`);
    assert.match(privacySection, word, `#privacy does not name ${site}`);
  }
  assert.doesNotMatch(privacySection, /with one exception:\s*on X/i);
  assert.doesNotMatch(privacySection, /no script in any page/i);
});
