// The page's own small copy of the application's store: reactions that are folders and
// items that are files, named by the application's rules. It lives in the page's memory
// only; nothing is sent anywhere and nothing is kept after the page is closed.

import { reactionRegistry } from "./reactionRegistry.js";

export const MAXIMUM_REACTION_COUNT = 9;
export const MAXIMUM_REACTION_TITLE_LENGTH = 40;
export const MAXIMUM_ITEM_TITLE_LENGTH = 80;

/** The system colours a reaction's icon is drawn in, as the application gives them to a browser. */
export const TINT_COLORS = {
  red: "#FF3B30",
  orange: "#FF9500",
  yellow: "#FFCC00",
  green: "#34C759",
  mint: "#00C7BE",
  teal: "#30B0C7",
  cyan: "#32ADE6",
  blue: "#007AFF",
  indigo: "#5856D6",
  purple: "#AF52DE",
  pink: "#FF2D55",
  brown: "#A2845E",
  gray: "#8E8E93",
};

/** The reactions a new store starts with. */
export const STANDARD_REACTIONS = [
  { id: "thumbs-up", emoji: "👍", title: "Like", icon: { name: "thumb-up", tint: "blue" } },
  { id: "heart", emoji: "❤️", title: "Love", icon: { name: "heart", tint: "red" } },
  { id: "star", emoji: "⭐️", title: "Favorite", icon: { name: "star", tint: "yellow" } },
  { id: "bookmark", emoji: "🔖", title: "Read Later", icon: { name: "bookmark", tint: "orange" } },
  { id: "laugh", emoji: "😂", title: "Funny", icon: { name: "mood-happy", tint: "yellow" } },
];

const registryByIdentifier = new Map(reactionRegistry.map(([, emoji, title]) => {
  const standard = STANDARD_REACTIONS.find((reaction) => isSameTitle(reaction.title, title));
  const id = standard?.id ?? (title.normalize("NFC").toLowerCase()
    .replace(/[^\p{L}\p{N}\p{M}]+/gu, "-").replace(/^-|-$/g, "") || "reaction");
  return [id, { emoji, title }];
}));

/** The symbols the page offers for a reaction: an emoji and the icon the application draws for it. */
export const SYMBOL_CHOICES = [
  { emoji: "👍", icon: { name: "thumb-up", tint: "blue" } },
  { emoji: "❤️", icon: { name: "heart", tint: "red" } },
  { emoji: "⭐️", icon: { name: "star", tint: "yellow" } },
  { emoji: "🔖", icon: { name: "bookmark", tint: "orange" } },
  { emoji: "😂", icon: { name: "mood-happy", tint: "yellow" } },
  { emoji: "🙂", icon: { name: "mood-smile", tint: "yellow" } },
  { emoji: "🔥", icon: { name: "flame", tint: "orange" } },
  { emoji: "💡", icon: { name: "bulb", tint: "yellow" } },
  { emoji: "📌", icon: { name: "pin", tint: "red" } },
  { emoji: "🎉", icon: { name: "confetti", tint: "pink" } },
  { emoji: "👀", icon: { name: "eye", tint: "indigo" } },
  { emoji: "✅", icon: { name: "circle-check", tint: "green" } },
  { emoji: "🎵", icon: { name: "music", tint: "purple" } },
  { emoji: "🚀", icon: { name: "rocket", tint: "indigo" } },
  { emoji: "📚", icon: { name: "books", tint: "brown" } },
  { emoji: "✈️", icon: { name: "plane", tint: "cyan" } },
  { emoji: "📷", icon: { name: "camera", tint: "gray" } },
  { emoji: "🍕", icon: { name: "pizza", tint: "orange" } },
];

/** The kinds the history lists items under, in its order, with its names for them. */
export const KINDS = [
  { id: "images", title: "Images", icon: "photo" },
  { id: "videos", title: "Videos", icon: "movie" },
  { id: "links", title: "Links", icon: "link" },
  { id: "text", title: "Text", icon: "file-text" },
  { id: "files", title: "Other Files", icon: "file" },
];

/**
 * The kinds the history's sidebar lists: those there is an item of. The kind whose
 * items the history shows stays listed when its last item is gone, so the part a
 * person is looking at does not leave the sidebar under them.
 */
export function kindsShown(items, chosenKind = null) {
  return KINDS.filter((kind) => kind.id === chosenKind || items.some((item) => item.kind === kind.id));
}

/**
 * What the history says in place of the items of a part that has none, in the
 * application's words: the reaction or the kind by its name, else the whole history.
 */
export function emptyNotice({ reaction = null, kind = null } = {}) {
  if (reaction) {
    return {
      title: `Nothing under ${reaction.title} yet`,
      description: `Drag an image, a link, a file or text onto ${reaction.title} on the floating button, or put a file into its folder.`,
    };
  }
  const named = KINDS.find((candidate) => candidate.id === kind);
  if (named) {
    return {
      title: `No ${named.title.toLowerCase()} yet`,
      description: "Whatever is saved of this kind is listed here, under any reaction.",
    };
  }
  return {
    title: "Nothing here yet",
    description: "Drag an image, a link, a file or text onto the floating button, or put a file into a reaction's folder.",
  };
}

/** The name of a reaction's folder: its emoji, a space and its title, in NFC form. */
export function folderName(reaction) {
  return (reaction.emoji ? `${reaction.emoji} ${reaction.title}` : reaction.title).normalize("NFC");
}

// A browser without a segmenter still shows the page: it counts by code point there.
const GRAPHEME_SEGMENTER =
  typeof Intl.Segmenter === "function" ? new Intl.Segmenter(undefined, { granularity: "grapheme" }) : null;

function graphemes(text) {
  if (!GRAPHEME_SEGMENTER) return Array.from(text);
  return Array.from(GRAPHEME_SEGMENTER.segment(text), (segment) => segment.segment);
}

const WINDOWS_DEVICE_NAMES = new Set([
  "CON",
  "PRN",
  "AUX",
  "NUL",
  ...Array.from({ length: 10 }, (_, digit) => `COM${digit}`),
  ...Array.from({ length: 10 }, (_, digit) => `LPT${digit}`),
]);

/** Whether Windows keeps a folder or file name for a device (`CON`, `nul.txt`, ...). */
function isWindowsDeviceName(name) {
  const dot = name.indexOf(".");
  const stem = (dot === -1 ? name : name.slice(0, dot)).trim().toUpperCase();
  return WINDOWS_DEVICE_NAMES.has(stem);
}

/** The start of an item's file name: the minute it was saved, in local time. */
export function datePrefix(date) {
  const two = (number) => String(number).padStart(2, "0");
  return (
    `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())} ` +
    `${two(date.getHours())}.${two(date.getMinutes())}`
  );
}

/** The characters that separate the parts of a path or of a name on some platform. */
const SEPARATORS = new Set(["/", "\\", ":", "|"]);
/** The other characters Windows refuses in a name. */
const OTHER_FORBIDDEN_CHARACTERS = new Set(["*", "?", '"', "<", ">"]);

/**
 * A string made fit to be part of a file name on every platform: in the composed
 * Unicode form; a separator becomes a hyphen, a double quotation mark a single one, and
 * the other characters Windows refuses are left out; runs of spaces and control
 * characters become one space, with none at either end; no dot at the start; and at
 * most the longest title a name carries. A dot may end it, as a sentence's does: what
 * ends a whole name is seen to where the name is made (see `freeName`).
 */
export function fileNameSafe(string) {
  let result = "";
  let lastWasSpace = true;
  for (const character of string.normalize("NFC")) {
    if (SEPARATORS.has(character)) {
      result += "-";
      lastWasSpace = false;
    } else if (character === '"') {
      result += "'";
      lastWasSpace = false;
    } else if (OTHER_FORBIDDEN_CHARACTERS.has(character)) {
      continue;
    } else if (/[\s\p{Cc}]/u.test(character)) {
      if (!lastWasSpace) result += " ";
      lastWasSpace = true;
    } else {
      result += character;
      lastWasSpace = false;
    }
  }
  result = result.replace(/^[. ]+/, "");
  return graphemes(result).slice(0, MAXIMUM_ITEM_TITLE_LENGTH).join("").replace(/ +$/, "");
}

function withoutExtension(name) {
  const dot = name.lastIndexOf(".");
  return dot > 0 ? name.slice(0, dot) : name;
}

function extensionOf(name) {
  const dot = name.lastIndexOf(".");
  return dot > 0 ? name.slice(dot + 1).toLowerCase() : "";
}

function webAddress(text) {
  try {
    const address = new URL(text.trim());
    return address.protocol === "http:" || address.protocol === "https:" ? address : null;
  } catch {
    return null;
  }
}

/**
 * What a capture is saved as.
 *
 * A capture is `{ kind, title?, fileName?, address?, text?, source? }`, where `kind` is
 * one of the history's kinds. The title is what the capture is called, or failing that
 * what it is.
 */
export function titleOf(capture) {
  const address = capture.address ? webAddress(capture.address) : null;
  const candidates = {
    images: [capture.title, capture.fileName && withoutExtension(capture.fileName)],
    videos: [capture.title, capture.fileName && withoutExtension(capture.fileName)],
    files: [capture.title, capture.fileName && withoutExtension(capture.fileName)],
    links: [capture.title, address?.hostname, address?.pathname.split("/").filter(Boolean).pop()],
    text: [capture.text?.split(/\r?\n/).find((line) => line.trim() !== "")],
  }[capture.kind];
  const fallback = { images: "Image", videos: "Video", files: "File", links: "Link", text: "Text" }[capture.kind];
  for (const candidate of candidates) {
    const safe = candidate ? fileNameSafe(candidate) : "";
    if (safe !== "") return safe;
  }
  return fallback;
}

/** The site an address is of: its host in lower case, without a leading `www.`; null for none. */
export function siteOf(address) {
  const host = ((address ? webAddress(address) : null)?.hostname.toLowerCase() ?? "").replace(/\.+$/, "");
  if (host === "") return null;
  return host.startsWith("www.") ? host.slice(4) : host;
}

/**
 * An item's name, where its preview in the history does not already give it. A text is
 * named by its first line and an untitled link by its host, and the preview shows both,
 * so neither has a line of its own: null then.
 */
export function titleShownUnder(item) {
  if (item.kind === "text") return null;
  if (item.kind === "links" && item.address) {
    const host = webAddress(item.address)?.hostname ?? "";
    if (item.title.toLowerCase() === host.toLowerCase()) return null;
  }
  return item.title;
}

/** Where an item came from, unless that is the site a link's own preview names: null then. */
export function originShownUnder(item) {
  if (!item.source) return null;
  if (item.kind === "links" && siteOf(item.address) !== null && siteOf(`https://${item.source}`) === siteOf(item.address)) return null;
  return item.source;
}

/** The extension of the file a capture is saved as: a link is a `.webloc`, text a `.txt`. */
export function extensionFor(capture) {
  if (capture.kind === "links") return "webloc";
  if (capture.kind === "text") return "txt";
  return capture.fileName ? extensionOf(capture.fileName) : "";
}

/** The first of `stem`, `stem 2`, `stem 3`… that no file in `names` has, with its extension. */
export function freeName(names, stem, extension) {
  // With no extension the stem is the whole name, and ends with no dot or space, which
  // Windows would drop. Avoid Windows reserved device names on every platform.
  const escapeDeviceName = (name) => {
    if (!isWindowsDeviceName(name)) return name;
    const dot = name.indexOf(".");
    return dot === -1 ? `${name}_` : `${name.slice(0, dot)}_${name.slice(dot)}`;
  };
  const named = (stem) => escapeDeviceName(extension ? `${stem}.${extension}` : stem.replace(/[. ]+$/, ""));
  const taken = new Set(names.map((name) => name.toLowerCase()));
  let candidate = named(stem);
  for (let number = 2; taken.has(candidate.toLowerCase()); number += 1) candidate = named(`${stem} ${number}`);
  return candidate;
}

/**
 * The capture a drop from outside the page stands for, or null when it carries nothing
 * that can be saved. A file comes first, then a web address, then text, as in the
 * application.
 *
 * `transfer` is `{ files: [{ name, type }], addresses: string, text: string }`.
 */
export function captureFromTransfer(transfer) {
  const file = transfer.files?.[0];
  if (file) {
    const type = file.type ?? "";
    const kind = type.startsWith("image/") ? "images" : type.startsWith("video/") ? "videos" : "files";
    return { kind, fileName: file.name, source: "Your Mac" };
  }
  const listed = (transfer.addresses ?? "")
    .split(/\r?\n/)
    .map((line) => line.trim())
    .find((line) => line !== "" && !line.startsWith("#"));
  const address = webAddress(listed ?? "") ?? webAddress(transfer.text ?? "");
  if (address) return { kind: "links", address: address.href, source: address.hostname };
  const text = (transfer.text ?? "").trim();
  if (text !== "") return { kind: "text", text };
  return null;
}

/** Whether two titles are one: the same letters, whatever their case and Unicode form. */
function isSameTitle(one, other) {
  return one.normalize("NFC").toLowerCase() === other.normalize("NFC").toLowerCase();
}

/**
 * What is wrong with giving a reaction this title among `reactions`, in the
 * application's words, or null. The reaction `excluding` names is the one being
 * renamed, so its own title is no duplicate.
 *
 * A title may hold nothing some platform's file systems refuse in a folder's name,
 * including Windows reserved device names when no leading emoji separates the name.
 */
export function reactionProblem(title, reactions, excluding = null, emoji = "🙂") {
  const trimmed = title.trim();
  if (trimmed === "") return "A reaction needs a name.";
  if (graphemes(trimmed).length > MAXIMUM_REACTION_TITLE_LENGTH) return `Use at most ${MAXIMUM_REACTION_TITLE_LENGTH} characters.`;
  if (trimmed.startsWith(".") || trimmed.endsWith(".") || /[/\\:*?"<>|\p{Cc}]/u.test(trimmed)) {
    return 'A name cannot start or end with a dot, or contain / \\ : * ? " < > |.';
  }
  const folder = folderName({ emoji, title: trimmed });
  if (isWindowsDeviceName(folder)) {
    return `A folder cannot be named ${folder} on Windows. Try another name.`;
  }
  const duplicate = reactions.find((reaction) => reaction.id !== excluding && isSameTitle(reaction.title, trimmed));
  if (duplicate) return `${duplicate.title} is already a reaction. Try another name.`;
  return null;
}

/** Reactions, the items filed under them, and whoever wants to hear of a change. */
export class DemonstrationStore {
  constructor() {
    this.reactions = STANDARD_REACTIONS.map((reaction) => ({ ...reaction, icon: { ...reaction.icon } }));
    /** Every item, newest first. */
    this.items = [];
    /** How reactions are drawn: "emoji" or "icons". */
    this.symbolStyle = "emoji";
    /** How the history lays its items out: "grid" or "list". */
    this.historyLayout = "grid";
    /** How densely the grid draws thumbnails: "standard" or "compact". */
    this.historyDensity = "standard";
    /** How the floating button opens on desktop: "horizontal" or "vertical". */
    this.buttonOrientation = "horizontal";
    /** Active starting setup identifier, if one was chosen on the page. */
    this.activeProfileId = null;
    this.listeners = new Set();
    this.nextNumber = 1;
  }

  /** Calls `listener` after every change. */
  subscribe(listener) {
    this.listeners.add(listener);
  }

  announce(change) {
    for (const listener of this.listeners) listener(change);
  }

  reaction(identifier) {
    return this.reactions.find((reaction) => reaction.id === identifier) ?? null;
  }

  itemsOf(identifier) {
    return this.items.filter((item) => item.reactionId === identifier);
  }

  /**
   * Files a capture under a reaction and returns the item, or null for a reaction the
   * store does not have. The file gets the first free name in the reaction's folder.
   */
  save(identifier, capture, date = new Date()) {
    if (!this.reaction(identifier)) return null;
    const names = this.itemsOf(identifier).map((item) => item.fileName);
    const stem = `${datePrefix(date)} ${titleOf(capture)}`;
    const item = {
      id: `item-${this.nextNumber++}`,
      reactionId: identifier,
      kind: capture.kind,
      title: titleOf(capture),
      fileName: freeName(names, stem, extensionFor(capture)),
      date,
      address: capture.address ?? null,
      text: capture.text ?? null,
      source: capture.source ?? null,
      picture: capture.picture ?? null,
    };
    this.items.unshift(item);
    this.announce({ type: "item-saved", saved: item });
    return item;
  }

  /** Removes an item, as Move to Trash does. */
  remove(itemIdentifier) {
    const before = this.items.length;
    this.items = this.items.filter((item) => item.id !== itemIdentifier);
    if (this.items.length !== before) this.announce({ type: "item-removed", itemId: itemIdentifier });
  }

  setSymbolStyle(style) {
    if (style !== "emoji" && style !== "icons") return;
    this.symbolStyle = style;
    this.announce({ type: "style-changed", symbolStyle: style });
  }

  /** Applies a starting setup profile to the demonstration store. */
  applyProfile(profile) {
    const matches = (reaction, entry) => reaction.id === entry.id || isSameTitle(reaction.title, entry.title);
    const held = new Map();
    const holding = new Set();
    for (const entry of profile.reactions) {
      const candidates = this.reactions.filter((reaction) => !holding.has(reaction.id));
      const reaction = candidates.find((candidate) => candidate.id === entry.id) ??
        candidates.find((candidate) => matches(candidate, entry));
      if (!reaction) continue;
      held.set(entry.id, reaction);
      holding.add(reaction.id);
    }
    const populated = new Set(this.items.map((item) => item.reactionId));
    const remaining = this.reactions.filter((reaction) => {
      const entry = registryByIdentifier.get(reaction.id);
      const isRegistryReaction = entry && entry.emoji === reaction.emoji && isSameTitle(entry.title, reaction.title);
      return holding.has(reaction.id) || populated.has(reaction.id) || !isRegistryReaction;
    });
    let room = MAXIMUM_REACTION_COUNT - remaining.length;
    const ordered = [];
    for (const entry of profile.reactions) {
      const existing = held.get(entry.id);
      if (existing) ordered.push(existing);
      else if (room > 0 && !remaining.some((reaction) => matches(reaction, entry))) {
        ordered.push({ ...entry, icon: { ...entry.icon } });
        room -= 1;
      }
    }
    ordered.push(...remaining.filter((reaction) => !holding.has(reaction.id)));
    if (profile.reactions.length && ordered.length) this.reactions = ordered;
    this.symbolStyle = profile.symbolStyle;
    this.historyLayout = profile.historyLayout;
    this.historyDensity = profile.historyDensity;
    this.buttonOrientation = profile.buttonOrientation;
    this.activeProfileId = profile.id;
    this.announce({ type: "profile-applied", profile });
  }

  /** Restores the default demonstration reactions, layout, and symbol style. */
  resetToDefault(defaultSymbolStyle = "emoji") {
    this.reactions = STANDARD_REACTIONS.map((reaction) => ({ ...reaction, icon: { ...reaction.icon } }));
    this.symbolStyle = defaultSymbolStyle;
    this.historyLayout = "grid";
    this.historyDensity = "standard";
    this.buttonOrientation = "horizontal";
    this.activeProfileId = null;
    const originalFolders = new Map([
      ["List of unusual units of measurement", "bookmark"],
      ["Cosmic Cliffs, Carina Nebula", "heart"],
      ["Brown the butter until it smells like toasted hazelnuts", "thumbs-up"],
    ]);
    const fallbackId = this.reactions[0]?.id ?? null;
    for (const item of this.items) {
      const originalReaction = originalFolders.get(item.title);
      if (originalReaction && this.reaction(originalReaction)) {
        item.reactionId = originalReaction;
      } else if (fallbackId && !this.reaction(item.reactionId)) {
        item.reactionId = fallbackId;
      }
    }
    this.announce({ type: "profile-reset" });
  }

  /** Adds a reaction with a title no other has, last; null when the button is full. */
  addReaction() {
    if (this.reactions.length >= MAXIMUM_REACTION_COUNT) return null;
    const titles = new Set(this.reactions.map((reaction) => reaction.title.toLowerCase()));
    let title = "New Reaction";
    for (let number = 2; titles.has(title.toLowerCase()); number += 1) title = `New Reaction ${number}`;
    const tints = Object.keys(TINT_COLORS);
    const reaction = {
      id: `reaction-${this.nextNumber++}`,
      emoji: "🙂",
      title,
      icon: { name: "mood-smile", tint: tints[this.reactions.length % tints.length] },
    };
    this.reactions.push(reaction);
    this.announce({ type: "reaction-added", reaction });
    return reaction;
  }

  /** Renames a reaction, and so its folder; returns the problem instead when there is one. */
  renameReaction(identifier, title) {
    const reaction = this.reaction(identifier);
    if (!reaction) return null;
    const problem = reactionProblem(title, this.reactions, identifier);
    if (problem) return problem;
    reaction.title = title.trim();
    this.announce({ type: "reaction-renamed", reactionId: identifier, title: reaction.title });
    return null;
  }

  /** Gives a reaction one of the symbols the page offers. */
  setSymbol(identifier, choice) {
    const reaction = this.reaction(identifier);
    if (!reaction) return;
    reaction.emoji = choice.emoji;
    reaction.icon = { ...choice.icon };
    this.announce({ type: "reaction-symbol-changed", reactionId: identifier });
  }

  /** Removes a reaction and the items under it, as its folder goes to the Trash. The last one stays. */
  removeReaction(identifier) {
    if (this.reactions.length <= 1 || !this.reaction(identifier)) return;
    this.reactions = this.reactions.filter((reaction) => reaction.id !== identifier);
    this.items = this.items.filter((item) => item.reactionId !== identifier);
    this.announce({ type: "reaction-removed", reactionId: identifier });
  }

  /**
   * The items the history shows: those of one reaction or one kind, or all for
   * `{ reactionId: null, kind: null }`, that hold every word of `text` in their
   * name, title, source, address or text.
   */
  itemsMatching({ reactionId = null, kind = null, text = "" } = {}) {
    const words = text.toLowerCase().split(/\s+/).filter(Boolean);
    return this.items.filter((item) => {
      if (reactionId && item.reactionId !== reactionId) return false;
      if (kind && item.kind !== kind) return false;
      const searched = [item.fileName, item.title, item.source, item.address, item.text]
        .filter(Boolean)
        .join("\n")
        .toLowerCase();
      return words.every((word) => searched.includes(word));
    });
  }
}
