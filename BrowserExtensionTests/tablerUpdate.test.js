// A failed update must leave the last complete catalog, font and license together.
import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, readdir, rename, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { importTablerIcons } from "../Scripts/import-tabler-icons.mjs";

async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), "tabler-update-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  const icons = join(root, "icons");
  const webfont = join(root, "webfont");
  const output = join(root, "out");
  await mkdir(icons);
  await mkdir(join(webfont, "dist", "fonts"), { recursive: true });
  const sources = {
    "icons.json": join(icons, "icons.json"),
    "tabler-icons.ttf": join(webfont, "dist", "fonts", "tabler-icons.ttf"),
    LICENSE: join(webfont, "LICENSE"),
  };
  const publish = () => importTablerIcons({
    iconsPackageDirectory: icons, webfontPackageDirectory: webfont, destinationDirectory: output,
  });
  async function prepare(version, unicode) {
    const metadata = JSON.stringify({ version });
    await writeFile(join(icons, "package.json"), metadata);
    await writeFile(join(webfont, "package.json"), metadata);
    await writeFile(sources["icons.json"], JSON.stringify({ heart: { styles: { outline: { unicode } } } }));
    await writeFile(sources["tabler-icons.ttf"], "font-" + version);
    await writeFile(sources.LICENSE, "license-" + version);
  }
  const read = name => readFile(join(output, name), "utf8");
  async function installed() {
    return [JSON.parse(await read("tabler-icons.json")).version, await read("tabler-icons.ttf"), await read("LICENSE")];
  }
  await prepare("1.0.0", "eb00");
  await publish();
  assert.deepEqual(await installed(), ["1.0.0", "font-1.0.0", "license-1.0.0"]);
  await prepare("2.0.0", "eb01");
  return { output, sources, publish, installed };
}

for (const missing of ["icons.json", "tabler-icons.ttf", "LICENSE"]) {
  test(`missing ${missing} preserves the installed icon set until retry`, async t => {
    const { output, sources, publish, installed } = await fixture(t);
    const source = sources[missing];
    await rename(source, source + ".away");
    await assert.rejects(publish(), { code: "ENOENT", path: source });
    assert.deepEqual(await installed(), ["1.0.0", "font-1.0.0", "license-1.0.0"]);
    assert.deepEqual((await readdir(output)).sort(), ["LICENSE", "tabler-icons.json", "tabler-icons.ttf"]);
    await rename(source + ".away", source);
    await publish();
    assert.deepEqual(await installed(), ["2.0.0", "font-2.0.0", "license-2.0.0"]);
  });
}

test("a blocked final destination rolls back earlier replacements and preserves unrelated files", async t => {
  const { output, publish, installed } = await fixture(t);
  const license = join(output, "LICENSE");
  await rename(license, license + ".saved");
  await mkdir(license);
  await writeFile(join(license, "keep"), "other data");
  await assert.rejects(publish());
  assert.equal(await readFile(join(license, "keep"), "utf8"), "other data");
  await rm(license, { recursive: true });
  await rename(license + ".saved", license);
  assert.deepEqual(await installed(), ["1.0.0", "font-1.0.0", "license-1.0.0"]);
  await publish();
  assert.deepEqual(await installed(), ["2.0.0", "font-2.0.0", "license-2.0.0"]);
});
