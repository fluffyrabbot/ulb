// SPDX-License-Identifier: MIT
// Copies the animals of Fluent UI Emoji, in its High Contrast style, into the application.
//
// Usage:
//   node Scripts/import-fluent-emoji.mjs <checkout of microsoft/fluentui-emoji> <commit>
//
// The checkout holds `LICENSE` and, for each emoji, `assets/<name>/metadata.json` and
// `assets/<name>/High Contrast/<name>_high_contrast.svg`; only the folders of the emoji
// listed below need be there. The commit must match the checkout's HEAD and the
// input files must be clean. The commit is recorded beside the pictures.
//
// Each picture is written as the shapes it fills, every shape as SVG path data of
// absolute `M`, `L`, `C` and `Z` commands in the picture's square of 32 units, with
// whether it is filled by the even-odd rule. That is all a platform needs to draw one.

import { execFile } from "node:child_process";
import { copyFile, mkdir, readdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { promisify } from "node:util";

import { REPOSITORY_DIRECTORY } from "./lib/projectMetadata.mjs";

const execFileAsync = promisify(execFile);

export const DEFAULT_FLUENT_DESTINATION = path.join(
  REPOSITORY_DIRECTORY,
  "Sources",
  "LikeButtonCore",
  "Resources",
  "FluentEmoji",
);

// The name each picture is given here, and the emoji whose picture it is.
export const ICONS = [
  ["cat", "🐱"], ["dog", "🐶"], ["rabbit", "🐰"], ["fox", "🦊"], ["bear", "🐻"], ["panda", "🐼"], ["frog", "🐸"],
  ["owl", "🦉"], ["monkey", "🐵"], ["unicorn", "🦄"], ["goat", "🐐"], ["snake", "🐍"], ["raccoon", "🦝"], ["wolf", "🐺"],
  ["lion", "🦁"], ["tiger", "🐯"], ["penguin", "🐧"], ["shark", "🦈"], ["pig", "🐷"], ["cow", "🐮"], ["horse", "🐴"],
  ["mouse", "🐭"], ["hamster", "🐹"], ["koala", "🐨"], ["sloth", "🦥"], ["otter", "🦦"], ["hedgehog", "🦔"], ["bee", "🐝"],
  ["turtle", "🐢"], ["octopus", "🐙"], ["whale", "🐳"], ["dolphin", "🐬"], ["duck", "🦆"], ["chicken", "🐔"], ["bat", "🦇"],
  ["rat", "🐀"], ["skunk", "🦨"], ["dinosaur", "🦖"], ["dragon", "🐉"], ["crab", "🦀"], ["sheep", "🐑"], ["elephant", "🐘"],
  ["fish", "🐟"],
];

// The spider and the deer are left to Tabler: their pictures here are drawn with
// strokes and a mask, which a shape that is only filled cannot say.
export const NAME_PREFIX = "fluent-";
export const SIDE = 32;
export const INK = "#212121";

const TOKEN_PATTERN = /[A-Za-z]|[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?/g;
const ARGUMENT_COUNT = { M: 2, L: 2, H: 1, V: 1, C: 6, S: 4, Q: 4, T: 2, Z: 0 };

/** An emoji without the selector that asks for its coloured form. */
export function plain(emoji) {
  return emoji.replaceAll("\uFE0F", "");
}

/**
 * A number to three decimal places, without trailing zeros it does not need.
 *
 * The number is rounded as it is held, not as it was written, and one exactly halfway
 * between two neighbours goes to the even one: the pictures were first written that
 * way, and written any other way hundreds of their numbers would move by a thousandth.
 */
export function written(value) {
  let fixed = value.toFixed(3);
  // Only a number of whole sixteenths can lie exactly halfway, and its double in
  // thousandths is then held exactly; `toFixed` takes such a number upward.
  const doubled = value * 2000;
  if (Number.isInteger(value * 16) && Number.isInteger(doubled) && Math.abs(doubled) % 2 === 1) {
    const below = Math.floor(doubled / 2);
    fixed = ((below % 2 === 0 ? below : below + 1) / 1000).toFixed(3);
  }
  const text = fixed.replace(/0+$/, "").replace(/\.$/, "");
  return text === "-0" || text === "" ? "0" : text;
}

/** Path data rewritten with absolute M, L, C and Z commands only. */
export function absolutePath(data) {
  const tokens = data.match(TOKEN_PATTERN) ?? [];
  const commands = [];
  let position = 0;
  let current = [0, 0];
  let start = [0, 0];
  let previousCommand = "";
  let previousControl = null;
  let command = "";

  while (position < tokens.length) {
    if (/^[A-Za-z]$/.test(tokens[position])) {
      command = tokens[position];
      position += 1;
    } else if (command === "M" || command === "m") {
      // Further pairs after a move are lines.
      command = command === "M" ? "L" : "l";
    } else if (!command || command === "Z" || command === "z") {
      throw new Error(`a number where a command was expected in ${JSON.stringify(data.slice(0, 40))}`);
    }

    const kind = command.toUpperCase();
    if (!(kind in ARGUMENT_COUNT)) {
      throw new Error(`the command ${JSON.stringify(command)} is not read`);
    }
    const count = ARGUMENT_COUNT[kind];
    if (position + count > tokens.length) {
      throw new Error(`too few numbers for ${JSON.stringify(command)}`);
    }
    const numbers = [];
    for (let i = 0; i < count; i += 1) {
      const parsed = Number.parseFloat(tokens[position + i]);
      if (!Number.isFinite(parsed)) {
        throw new Error(`too few numbers for ${JSON.stringify(command)}`);
      }
      numbers.push(parsed);
    }
    position += count;
    const relative = command === command.toLowerCase();
    const point = (x, y) => (relative ? [current[0] + x, current[1] + y] : [x, y]);

    let control = null;
    if (kind === "M") {
      current = start = point(numbers[0], numbers[1]);
      commands.push(["M", [current]]);
    } else if (kind === "L") {
      current = point(numbers[0], numbers[1]);
      commands.push(["L", [current]]);
    } else if (kind === "H") {
      current = [relative ? current[0] + numbers[0] : numbers[0], current[1]];
      commands.push(["L", [current]]);
    } else if (kind === "V") {
      current = [current[0], relative ? current[1] + numbers[0] : numbers[0]];
      commands.push(["L", [current]]);
    } else if (kind === "C" || kind === "S") {
      let first;
      let second;
      let end;
      if (kind === "C") {
        first = point(numbers[0], numbers[1]);
        second = point(numbers[2], numbers[3]);
        end = point(numbers[4], numbers[5]);
      } else {
        const reflected = previousCommand === "C" || previousCommand === "S" ? previousControl : null;
        first = reflected ? [2 * current[0] - reflected[0], 2 * current[1] - reflected[1]] : current;
        second = point(numbers[0], numbers[1]);
        end = point(numbers[2], numbers[3]);
      }
      commands.push(["C", [first, second, end]]);
      control = second;
      current = end;
    } else if (kind === "Q" || kind === "T") {
      let quadratic;
      let end;
      if (kind === "Q") {
        quadratic = point(numbers[0], numbers[1]);
        end = point(numbers[2], numbers[3]);
      } else {
        const reflected = previousCommand === "Q" || previousCommand === "T" ? previousControl : null;
        quadratic = reflected ? [2 * current[0] - reflected[0], 2 * current[1] - reflected[1]] : current;
        end = point(numbers[0], numbers[1]);
      }
      // The cubic curve that is the same as a quadratic one.
      const first = [
        current[0] + (2 / 3) * (quadratic[0] - current[0]),
        current[1] + (2 / 3) * (quadratic[1] - current[1]),
      ];
      const second = [
        end[0] + (2 / 3) * (quadratic[0] - end[0]),
        end[1] + (2 / 3) * (quadratic[1] - end[1]),
      ];
      commands.push(["C", [first, second, end]]);
      control = quadratic;
      current = end;
    } else {
      commands.push(["Z", []]);
      current = start;
    }
    previousCommand = kind;
    previousControl = control;
  }

  if (commands.length === 0 || commands[0][0] !== "M") {
    throw new Error(`path data that does not begin with a move: ${JSON.stringify(data.slice(0, 40))}`);
  }

  return commands
    .map(([name, points]) => [name, ...points.map(([x, y]) => `${written(x)} ${written(y)}`)].join(" "))
    .join(" ");
}

const NAMED_CHARACTERS = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'" };

/** An attribute's value with its character references read. */
function unescaped(value) {
  return value.replace(/&(#x[0-9A-Fa-f]+|#[0-9]+|[A-Za-z]+);/g, (reference, name) => {
    if (name.startsWith("#x")) return String.fromCodePoint(Number.parseInt(name.slice(2), 16));
    if (name.startsWith("#")) return String.fromCodePoint(Number.parseInt(name.slice(1), 10));
    if (name in NAMED_CHARACTERS) return NAMED_CHARACTERS[name];
    throw new Error(`a character reference this does not read, ${reference}`);
  });
}

function parseAttributes(rawAttributes) {
  const attributes = {};
  const attributePattern = /([A-Za-z_:-][A-Za-z0-9_.:-]*)\s*=\s*("([^"]*)"|'([^']*)')/g;
  for (const match of rawAttributes.matchAll(attributePattern)) {
    attributes[match[1]] = unescaped(match[3] ?? match[4] ?? "");
  }
  return attributes;
}

/** Parses filled High Contrast SVG `<path>` shapes strictly with zero XML dependencies. */
export function parseSvgShapes(svgText, fileLabel = "<svg>") {
  const withoutComments = svgText
    .replace(/<!--[\s\S]*?-->/g, "")
    .replace(/<!\[CDATA\[[\s\S]*?\]\]>/g, "")
    .replace(/<\?[\s\S]*?\?>/g, "");
  const tagPattern = /<(\/?)\s*([A-Za-z_:-][A-Za-z0-9_.:-]*)([^>]*?)(\/?)>/g;

  // How deep the reading is inside a `defs` or a `clipPath`, the element itself counted:
  // everything there is passed over, down to the tag that closes the one first entered.
  let skipDepth = 0;
  let rootChecked = false;
  const found = [];

  for (const match of withoutComments.matchAll(tagPattern)) {
    const isClosing = match[1] === "/";
    const tag = match[2];
    const isSelfClosing = match[4] === "/";

    if (skipDepth > 0) {
      if (isClosing) skipDepth -= 1;
      else if (!isSelfClosing) skipDepth += 1;
      continue;
    }
    if (isClosing) continue;

    if (tag === "defs" || tag === "clipPath") {
      // A picture is clipped only to its own square.
      if (!isSelfClosing) skipDepth = 1;
      continue;
    }

    let attributes;
    try {
      attributes = parseAttributes(match[3]);
    } catch (error) {
      throw new Error(`${fileLabel}: ${error.message}`);
    }

    if (tag === "svg") {
      if (!rootChecked) {
        rootChecked = true;
        if (attributes.viewBox !== `0 0 ${SIDE} ${SIDE}`) {
          throw new Error(`${fileLabel}: a square of ${JSON.stringify(attributes.viewBox)} not of ${SIDE} units`);
        }
      }
      if (attributes.transform !== undefined) {
        throw new Error(`${fileLabel}: a group that is transformed`);
      }
    } else if (tag === "g") {
      if (attributes.transform !== undefined) {
        throw new Error(`${fileLabel}: a group that is transformed`);
      }
    } else if (tag === "path") {
      if (attributes.fill !== INK || attributes.stroke !== undefined || attributes.transform !== undefined) {
        throw new Error(`${fileLabel}: a path that is not plainly filled with ${INK}`);
      }
      found.push([(attributes["fill-rule"] ?? "nonzero") === "evenodd", absolutePath(attributes.d ?? "")]);
    } else {
      // An element of another namespace is one of these too: its name has a prefix.
      throw new Error(`${fileLabel}: an element this does not read, ${tag}`);
    }
  }

  if (!rootChecked) {
    throw new Error(`${fileLabel}: missing <svg> root element`);
  }
  if (found.length === 0) {
    throw new Error(`${fileLabel}: no shape`);
  }
  return found;
}

/** Reads `checkoutDirectory` High Contrast emoji SVGs and writes compact `fluent-emoji.json` and `LICENSE`. */
export async function importFluentEmoji({
  checkoutDirectory,
  commit,
  destinationDirectory = DEFAULT_FLUENT_DESTINATION,
}) {
  if (!checkoutDirectory || !commit) {
    throw new Error("Usage: node Scripts/import-fluent-emoji.mjs <checkout of microsoft/fluentui-emoji> <commit>");
  }
  if (!/^[0-9a-f]{40}$/.test(commit)) {
    throw new Error("The commit is given as its forty hexadecimal digits.");
  }

  const assetsDirectory = path.join(checkoutDirectory, "assets");
  const assetEntries = (await readdir(assetsDirectory, { withFileTypes: true }))
    .filter((entry) => entry.isDirectory() || entry.isSymbolicLink())
    .sort((left, right) => (left.name < right.name ? -1 : left.name > right.name ? 1 : 0));

  const folders = new Map();
  for (const entry of assetEntries) {
    const folderPath = path.join(assetsDirectory, entry.name);
    const metadataPath = path.join(folderPath, "metadata.json");
    let metadataText;
    try {
      metadataText = await readFile(metadataPath, "utf8");
    } catch (error) {
      // A folder that describes no emoji is passed over; one that cannot be read is not.
      if (error.code === "ENOENT" || error.code === "ENOTDIR") continue;
      throw error;
    }
    const metadata = JSON.parse(metadataText);
    if (typeof metadata?.glyph !== "string") {
      throw new Error(`${metadataPath}: no glyph`);
    }
    folders.set(plain(metadata.glyph), { folderPath, metadata });
  }

  const catalog = [];
  let shapeCount = 0;
  for (const [name, emoji] of ICONS) {
    const match = folders.get(plain(emoji));
    if (!match) {
      throw new Error(`The checkout has no picture of ${emoji}.`);
    }
    const highContrastDirectory = path.join(match.folderPath, "High Contrast");
    const pictures = (await readdir(highContrastDirectory))
      .filter((entry) => entry.endsWith(".svg"))
      .sort((left, right) => (left < right ? -1 : left > right ? 1 : 0));
    if (pictures.length !== 1) {
      throw new Error(`${match.folderPath}: one High Contrast picture was expected, and there are ${pictures.length}.`);
    }
    const svgPath = path.join(highContrastDirectory, pictures[0]);
    const svgText = await readFile(svgPath, "utf8");
    const parsedShapes = parseSvgShapes(svgText, svgPath);
    shapeCount += parsedShapes.length;

    const words = [
      match.metadata.cldr ?? "",
      ...(Array.isArray(match.metadata.keywords) ? match.metadata.keywords.map((keyword) => String(keyword)) : []),
    ];
    const tags = [...new Set(words.filter(Boolean).map((word) => word.toLowerCase()))].join(" ");
    catalog.push([NAME_PREFIX + name, plain(emoji), tags, parsedShapes]);
  }

  const git = async (...args) => (await execFileAsync("git", args, { cwd: checkoutDirectory })).stdout.trim();
  const head = await git("rev-parse", "--verify", "HEAD");
  if (await git("rev-parse", "--show-prefix") || head !== commit) {
    throw new Error(`The Fluent Emoji checkout root must be at commit ${commit} (HEAD is ${head})`);
  }
  if (await git("status", "--porcelain", "--untracked-files=all", "--ignored", "--", "LICENSE", "assets")) {
    throw new Error("The Fluent Emoji checkout has uncommitted LICENSE or asset changes");
  }

  await mkdir(destinationDirectory, { recursive: true });
  await writeFile(
    path.join(destinationDirectory, "fluent-emoji.json"),
    JSON.stringify({
      source: "https://github.com/microsoft/fluentui-emoji",
      commit,
      style: "High Contrast",
      side: SIDE,
      icons: catalog,
    }),
    "utf8",
  );
  await copyFile(path.join(checkoutDirectory, "LICENSE"), path.join(destinationDirectory, "LICENSE"));
  return { commit, count: catalog.length, shapeCount };
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  const [checkoutDirectory, commit] = process.argv.slice(2);
  const result = await importFluentEmoji({ checkoutDirectory, commit });
  console.log(`Fluent UI Emoji ${result.commit.slice(0, 12)}: ${result.count} pictures, ${result.shapeCount} shapes`);
}
