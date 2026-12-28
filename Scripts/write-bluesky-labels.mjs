// SPDX-License-Identifier: MIT
// Writes BrowserExtension/blueskyLabels.js: what Bluesky's like and save controls say,
// in every language Bluesky ships, read from its translation catalogs.
//
// Bluesky tells a control's state only by what the control says (see
// blueskyReactions.js), so the extension must know what it says in each language. The
// catalogs are the `messages.po` files of bluesky-social/social-app. Each message is
// turned into a pattern matched against a whole label: its words as they are, and in
// place of the count of likes, which Bluesky writes as an ICU plural, anything. The
// extension takes a label to say a state only when it matches that state's patterns
// and none of the other's, so a reaction is never reported the wrong way round; the
// languages whose labels would match both are named in the file, as not reported.
//
// Usage: node Scripts/write-bluesky-labels.mjs [revision]
// The revision is a commit of bluesky-social/social-app; by default, the newest on main.

import { writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const REPOSITORY = "bluesky-social/social-app";
const MESSAGES = {
  like: {
    given: "Unlike ({0, plural, one {# like} other {# likes}})",
    notGiven: "Like ({0, plural, one {# like} other {# likes}})",
  },
  save: {
    given: "Remove from saved posts",
    notGiven: "Add to saved posts",
  },
};

/** The text of a quoted string of a catalog, with its escapes undone. */
function unquoted(line) {
  const match = /^"(.*)"$/.exec(line.trim());
  if (!match) return null;
  return match[1].replace(/\\(.)/g, (_, character) => ({ n: "\n", t: "\t" })[character] ?? character);
}

/** The translations a catalog holds, by the message they translate; an empty one is left out. */
export function translations(catalog) {
  const result = new Map();
  let field = null;
  let entry = { msgid: "", msgstr: "" };
  const finish = () => {
    if (entry.msgid && entry.msgstr) result.set(entry.msgid, entry.msgstr);
    entry = { msgid: "", msgstr: "" };
    field = null;
  };
  for (const line of catalog.split(/\r?\n/)) {
    if (!line.trim()) {
      finish();
      continue;
    }
    if (line.startsWith("#")) continue;
    const start = /^(msgid|msgstr)\s+(".*")$/.exec(line);
    if (start) {
      field = start[1];
      entry[field] = unquoted(start[2]) ?? "";
    } else if (field && line.trim().startsWith('"')) {
      entry[field] += unquoted(line) ?? "";
    }
  }
  finish();
  return result;
}

/** The parts of a message: its words, and the ICU arguments, such as the count, between them. */
function parts(message) {
  const result = [];
  let words = "";
  for (let index = 0; index < message.length; index += 1) {
    if (message[index] !== "{") {
      words += message[index];
      continue;
    }
    let depth = 0;
    let end = index;
    for (; end < message.length; end += 1) {
      if (message[end] === "{") depth += 1;
      if (message[end] === "}" && --depth === 0) break;
    }
    result.push({ words }, { argument: message.slice(index, end + 1) });
    words = "";
    index = end;
  }
  result.push({ words });
  return result.filter((part) => part.argument || part.words);
}

const collapsed = (text) => text.replace(/\s+/g, " ").trim();
const escaped = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

/** The pattern a label must match whole to be this message. */
export function patternOf(message) {
  const body = parts(collapsed(message))
    .map((part) => (part.argument ? ".+?" : escaped(part.words)))
    .join("");
  return `^${body}$`;
}

/** The message as a control shows it, with a count of likes in place of each argument. */
export function rendered(message, count = 12) {
  return collapsed(
    parts(message)
      .map((part) => (part.argument ? `${count} ${count}` : part.words))
      .join(""),
  );
}

/**
 * The patterns of every language for each gesture, and the languages whose label for
 * a state also matches a pattern of the other state, which the extension reads as
 * saying neither.
 */
export function labelsOf(catalogs) {
  const result = {};
  const omitted = [];
  for (const [gesture, { given, notGiven }] of Object.entries(MESSAGES)) {
    const languages = [["en", given, notGiven]];
    for (const [language, catalog] of catalogs) {
      if (catalog.has(given) && catalog.has(notGiven)) languages.push([language, catalog.get(given), catalog.get(notGiven)]);
    }
    const accepted = languages.map(([language, givenText, notGivenText]) => {
      const givenPattern = patternOf(givenText);
      const notGivenPattern = patternOf(notGivenText);
      return {
        language,
        renderedGiven: rendered(givenText),
        renderedNotGiven: rendered(notGivenText),
        givenPattern,
        notGivenPattern,
        givenRegex: new RegExp(givenPattern, "su"),
        notGivenRegex: new RegExp(notGivenPattern, "su"),
      };
    });
    // A label that a pattern of the other state matches too says neither.
    const ambiguous = new Set();
    for (const one of accepted) {
      for (const other of accepted) {
        if (other.notGivenRegex.test(one.renderedGiven)) ambiguous.add(one.language);
        if (other.givenRegex.test(one.renderedNotGiven)) ambiguous.add(one.language);
      }
    }
    if (ambiguous.has("en")) throw new Error(`English ${gesture} labels are ambiguous`);
    omitted.push(...[...ambiguous].map((language) => `${language} (${gesture})`));
    result[gesture] = {
      given: [...new Set(accepted.map((each) => each.givenPattern))],
      notGiven: [...new Set(accepted.map((each) => each.notGivenPattern))],
    };
  }
  return { labels: result, omitted };
}

async function text(address) {
  const response = await fetch(address);
  if (!response.ok) throw new Error(`${address}: ${response.status}`);
  return response.text();
}

async function main() {
  const revision =
    process.argv[2] ?? JSON.parse(await text(`https://api.github.com/repos/${REPOSITORY}/commits/main`)).sha;
  const listing = JSON.parse(
    await text(`https://api.github.com/repos/${REPOSITORY}/contents/src/locale/locales?ref=${revision}`),
  );
  const languages = listing.filter((each) => each.type === "dir" && each.name !== "en").map((each) => each.name).sort();
  const catalogs = [];
  for (const language of languages) {
    const catalog = await text(
      `https://raw.githubusercontent.com/${REPOSITORY}/${revision}/src/locale/locales/${language}/messages.po`,
    );
    catalogs.push([language, translations(catalog)]);
  }
  const { labels, omitted } = labelsOf(catalogs);
  const output = `// SPDX-License-Identifier: MIT
// What Bluesky's like and save controls say, in every language Bluesky ships: one
// pattern to a language and state, matched against the whole of a control's label.
// Written by Scripts/write-bluesky-labels.mjs from the translation catalogs of
// ${REPOSITORY} at ${revision}; run it again, not an edit, to change this.
${omitted.length ? `// Not reported, as their labels match both states: ${omitted.join(", ")}.\n` : ""}
globalThis.blueskyLabels = ${JSON.stringify({ revision, ...labels }, null, 2)};
`;
  const destination = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "BrowserExtension", "blueskyLabels.js");
  await writeFile(destination, output);
  console.log(`Wrote ${destination}: ${languages.length + 1} languages; not reported: ${omitted.join(", ") || "none"}.`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) await main();
