import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";

import { buildTablerCatalog, importTablerIcons } from "../Scripts/import-tabler-icons.mjs";
import {
  absolutePath,
  importFluentEmoji,
  parseSvgShapes,
  plain,
  written,
} from "../Scripts/import-fluent-emoji.mjs";

test("buildTablerCatalog filters to outline icons in code-unit order and importTablerIcons copies font assets", async () => {
  const catalog = buildTablerCatalog({
    zebra: { styles: { outline: { unicode: "ea02" } }, category: "Animals", tags: ["stripe", 2] },
    alpha: { styles: { outline: { unicode: "ea01" } }, category: "Letters", tags: ["first"] },
    "filled-only": { styles: { filled: { unicode: "ea03" } }, category: "Shapes", tags: [] },
  });
  assert.deepEqual(catalog, [
    ["alpha", 0xea01, "Letters", "first"],
    ["zebra", 0xea02, "Animals", "stripe 2"],
  ]);
  assert.throws(() => buildTablerCatalog({ nameless: { styles: { outline: {} } } }), /no code point/);

  const temporaryDirectory = await mkdtemp(path.join(os.tmpdir(), "ulb-tabler-import-"));
  try {
    const iconsPackage = path.join(temporaryDirectory, "icons");
    const webfontPackage = path.join(temporaryDirectory, "webfont");
    const destination = path.join(temporaryDirectory, "out");
    await mkdir(iconsPackage, { recursive: true });
    await mkdir(path.join(webfontPackage, "dist", "fonts"), { recursive: true });

    await writeFile(
      path.join(iconsPackage, "icons.json"),
      JSON.stringify({ heart: { styles: { outline: { unicode: "eb00" } }, category: "Shapes", tags: ["love"] } }),
    );
    await writeFile(path.join(iconsPackage, "package.json"), JSON.stringify({ version: "3.99.0" }));
    await writeFile(path.join(webfontPackage, "package.json"), JSON.stringify({ version: "3.99.0" }));
    await writeFile(path.join(webfontPackage, "dist", "fonts", "tabler-icons.ttf"), "font-bytes");
    await writeFile(path.join(webfontPackage, "LICENSE"), "MIT");

    const result = await importTablerIcons({ iconsPackageDirectory: iconsPackage, webfontPackageDirectory: webfontPackage, destinationDirectory: destination });
    assert.deepEqual(result, { version: "3.99.0", count: 1 });
    assert.equal(await readFile(path.join(destination, "tabler-icons.json"), "utf8"), '{"version":"3.99.0","icons":[["heart",60160,"Shapes","love"]]}');
    assert.equal(await readFile(path.join(destination, "tabler-icons.ttf"), "utf8"), "font-bytes");
    assert.equal(await readFile(path.join(destination, "LICENSE"), "utf8"), "MIT");
  } finally {
    await rm(temporaryDirectory, { recursive: true, force: true });
  }
});

test("fluent emoji SVG path normalization handles all path commands, reflections, and errors", () => {
  assert.equal(plain("❤️"), "❤");
  assert.equal(written(12.0), "12");
  assert.equal(written(-0.0001), "0");
  assert.equal(written(3.45001), "3.45");
  // A number is rounded as it is held: 28.1055 is held a little under, -0.0005 a little over.
  assert.equal(written(28.1055), "28.105");
  assert.equal(written(-0.0005), "-0.001");
  // One held exactly halfway goes to the even neighbour, up or down.
  assert.equal(written(0.0625), "0.062");
  assert.equal(written(0.1875), "0.188");
  assert.equal(written(-0.0625), "-0.062");
  assert.equal(written(12.3125), "12.312");

  assert.equal(absolutePath("M 1 2 5 6 h 4 v -2 l 1 1 z"), "M 1 2 L 5 6 L 9 6 L 9 4 L 10 5 Z");
  assert.equal(absolutePath("M0 0 C 1 2 3 4 5 6 s 2 0 4 -2 Z"), "M 0 0 C 1 2 3 4 5 6 C 7 8 7 6 9 4 Z");
  assert.equal(absolutePath("M0 0 Q 3 6 6 0 t 6 0 Z"), "M 0 0 C 2 4 4 4 6 0 C 8 -4 10 -4 12 0 Z");

  assert.throws(() => absolutePath("10 20"), /command was expected/);
  assert.throws(() => absolutePath("M 0 0 A 1 1 0 0 1 2 2"), /is not read/);
  assert.throws(() => absolutePath("M 0 0 L 5"), /too few numbers/);
  assert.throws(() => absolutePath(""), /begin with a move/);
});

test("parseSvgShapes validates High Contrast SVGs strictly", () => {
  const validSvg = `<svg viewBox="0 0 32 32"><defs><clipPath><path fill="#000" d="M0 0"/></clipPath></defs><g><path fill="#212121" fill-rule="evenodd" d="M1 1 L31 1 Z"/></g></svg>`;
  assert.deepEqual(parseSvgShapes(validSvg), [[true, "M 1 1 L 31 1 Z"]]);

  // Everything inside `defs` is passed over, whatever closes within it.
  const clipped = `<svg viewBox="0 0 32 32"><defs><clipPath id="a"><rect width="32" height="32"/></clipPath><path fill="#212121" d="M5 5Z"/><linearGradient id="b"><stop/></linearGradient></defs><path fill="#212121" d="M2 2 L3 3 Z"/></svg>`;
  assert.deepEqual(parseSvgShapes(clipped), [[false, "M 2 2 L 3 3 Z"]]);
  // A character reference in an attribute is read, and an element of another namespace is not.
  assert.deepEqual(parseSvgShapes('<svg viewBox="0 0 32 32"><path fill="&#x23;212121" d="M1 1Z"/></svg>'), [[false, "M 1 1 Z"]]);
  assert.throws(() => parseSvgShapes('<svg viewBox="0 0 32 32"><other:path fill="#212121" d="M0 0Z"/></svg>'), /does not read/);
  assert.throws(() => parseSvgShapes('<svg viewBox="0 0 32 32"><svg transform="scale(2)"><path fill="#212121" d="M0 0Z"/></svg></svg>'), /transformed/);

  assert.throws(() => parseSvgShapes('<svg viewBox="0 0 24 24"><path fill="#212121" d="M0 0Z"/></svg>'), /not of 32 units/);
  assert.throws(() => parseSvgShapes('<svg viewBox="0 0 32 32"><rect width="10" height="10"/></svg>'), /does not read/);
  assert.throws(() => parseSvgShapes('<svg viewBox="0 0 32 32"><path fill="#ff0000" d="M0 0Z"/></svg>'), /plainly filled/);
  assert.throws(() => parseSvgShapes('<svg viewBox="0 0 32 32"><g transform="scale(2)"><path fill="#212121" d="M0 0Z"/></g></svg>'), /transformed/);
});

test("importFluentEmoji validates commit and rejects missing emoji assets cleanly", async () => {
  const temporaryDirectory = await mkdtemp(path.join(os.tmpdir(), "ulb-fluent-import-"));
  try {
    await mkdir(path.join(temporaryDirectory, "assets"), { recursive: true });
    await assert.rejects(
      () => importFluentEmoji({ checkoutDirectory: temporaryDirectory, commit: "not-a-sha" }),
      /forty hexadecimal digits/,
    );
    await assert.rejects(
      () => importFluentEmoji({ checkoutDirectory: temporaryDirectory, commit: "a".repeat(40) }),
      /no picture/,
    );
  } finally {
    await rm(temporaryDirectory, { recursive: true, force: true });
  }
});
