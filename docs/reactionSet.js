// A set of reactions as the application tells it: read from its code, and described
// by the application's own rules (Sources/LikeButtonCore/Domain/ReactionSet.swift and
// ReactionStyle.swift). PageTests/reactionSets.json holds both to the same sets.

import { reactionRegistry } from "./reactionRegistry.js";

/** The version of the code that is read. */
const CODE_VERSION = 1;
/** The longest code that is read, in characters. */
export const MAXIMUM_CODE_LENGTH = 1024;
/** What comes before a set's code in the part of an address after `#`. */
const FRAGMENT_PREFIX = "#set=";

const entriesByNumber = new Map(
  reactionRegistry.map(([number, emoji, title, meaning]) => [number, { number, emoji, title, meaning }]),
);

const entriesByEmojiAndTitle = new Map();
for (const [number, emoji, title, meaning] of reactionRegistry) {
  const key = `${emoji.normalize("NFC")}\0${title.normalize("NFC").toLowerCase()}`;
  if (!entriesByEmojiAndTitle.has(key)) {
    entriesByEmojiAndTitle.set(key, { number, emoji, title, meaning });
  }
}

/**
 * The set a code stands for: the registry's entries it numbers, in order and each
 * once, and the count of the reactions a person made themselves. Null for text that
 * is no code, or is one of another version. A number no entry has is left out.
 */
export function reactionSetOfCode(code) {
  if (typeof code !== "string" || [...code].length > MAXIMUM_CODE_LENGTH) return null;
  const fields = code.split(".");
  if (fields.length < 2 || !fields.every((field) => /^[0-9]{1,9}$/.test(field))) return null;
  const numbers = fields.map(Number);
  if (numbers[0] !== CODE_VERSION) return null;
  const entries = [];
  for (const number of numbers.slice(2)) {
    const entry = entriesByNumber.get(number);
    if (entry && !entries.includes(entry)) entries.push(entry);
  }
  return { entries, customCount: numbers[1] };
}

/** The set the part of an address after `#` tells, with its `#`, or null when it tells none. */
export function reactionSetOfFragment(fragment) {
  if (typeof fragment !== "string" || !fragment.startsWith(FRAGMENT_PREFIX)) return null;
  return reactionSetOfCode(fragment.slice(FRAGMENT_PREFIX.length));
}

/**
 * The code of a set as the application writes it: the version, the count of the
 * reactions a person made themselves and the numbers of the entries, with dots between.
 */
export function codeOfReactionSet(set) {
  return [CODE_VERSION, set.customCount, ...set.entries.map((entry) => entry.number)].join(".");
}

/**
 * The set a store's reactions encode to: registry entries matching both emoji and
 * normalized title, in order and deduplicated, plus the count of custom reactions.
 */
export function reactionSetOfReactions(reactions) {
  const entries = [];
  const seen = new Set();
  let customCount = 0;
  for (const reaction of reactions) {
    const title = (reaction.title ?? "").trim().normalize("NFC").toLowerCase();
    const emoji = (reaction.emoji ?? "").normalize("NFC");
    const match = entriesByEmojiAndTitle.get(`${emoji}\0${title}`);
    if (match) {
      if (!seen.has(match.number)) {
        seen.add(match.number);
        entries.push(match);
      }
    } else {
      customCount += 1;
    }
  }
  return { entries, customCount };
}

/** The scheme of the addresses the application answers (`ReactionSet.applicationScheme`). */
const APPLICATION_SCHEME = "universal-like-button";

/**
 * The address that has the application offer a set to the person. It is written from
 * the set as it was read, never from the text of the address, so it holds only
 * digits and dots after the scheme.
 */
export function applicationAddressOfReactionSet(set) {
  return `${APPLICATION_SCHEME}://set/${codeOfReactionSet(set)}`;
}

function listed(parts) {
  if (parts.length <= 1) return parts[0] ?? "";
  return `${parts.slice(0, -1).join(", ")} and ${parts[parts.length - 1]}`;
}

/** The meanings a button is named for when more than half its entries have one, in order. */
const NAMED_MEANINGS = [
  ["animal", "The Zookeeper"],
  ["astrology", "The Stargazer"],
  ["topic", "The Collector"],
  ["purpose", "The Planner"],
  ["verdict", "The Skeptic"],
  ["feeling", "The Open Book"],
];

/** The meanings counted after yes and no, each with its word for one and for more. */
const OTHER_MEANINGS = [
  ["feeling", "feeling", "feelings"],
  ["purpose", "purpose", "purposes"],
  ["verdict", "verdict", "verdicts"],
  ["topic", "topic", "topics"],
  ["animal", "animal", "animals"],
  ["astrology", "from astrology", "from astrology"],
];

/** What a set says of who chose it: a name for the kind of button, and what it holds. */
export function reactionStyle(set) {
  const count = (meaning) => set.entries.filter((entry) => entry.meaning === meaning).length;
  const entryCount = set.entries.length;
  const approval = count("approval");
  const disapproval = count("disapproval");

  let title;
  if (entryCount === 0) title = set.customCount === 0 ? "The Blank Slate" : "The Original";
  else if (set.customCount > entryCount) title = "The Original";
  else {
    const named = NAMED_MEANINGS.find(([meaning]) => count(meaning) * 2 > entryCount);
    if (named) title = named[1];
    else if (disapproval > approval) title = "The Critic";
    else if (entryCount + set.customCount <= 2) title = "The Minimalist";
    else if (approval >= 4) title = "The Connoisseur";
    else if (approval >= 1 && disapproval === 0) title = "The Enthusiast";
    else if (approval >= 1) title = "The Judge";
    else title = "The Generalist";
  }

  const lines = [];
  if (entryCount > 0) {
    const ways = approval === 1 ? "1 way" : `${approval} ways`;
    if (approval > 0 && disapproval > 0) lines.push(`${ways} to say yes, ${disapproval} to say no.`);
    else if (approval > 0) lines.push(`${ways} to say yes and none to say no.`);
    else if (disapproval > 0) lines.push(`No way to say yes, ${disapproval} to say no.`);
    else lines.push("No way to say yes or no.");
    const parts = OTHER_MEANINGS.map(([meaning, one, many]) => [count(meaning), one, many])
      .filter(([number]) => number > 0)
      .map(([number, one, many]) => `${number} ${number === 1 ? one : many}`);
    if (parts.length > 0) lines.push(`Also ${listed(parts)}.`);
  }
  if (set.customCount > 0) lines.push(`Plus ${set.customCount} made by hand.`);
  return { title, lines };
}
