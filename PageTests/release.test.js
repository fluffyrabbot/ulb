// What the page says of the release agrees with the project, and every icon the page
// draws is among the outlines written for it.

import assert from "node:assert/strict";
import { readdir, readFile, stat } from "node:fs/promises";
import { createServer } from "node:http";
import path from "node:path";
import test, { after, before } from "node:test";

import { archiveProfiles } from "../docs/archiveProfiles.js";
import { KINDS, STANDARD_REACTIONS, SYMBOL_CHOICES, TINT_COLORS } from "../docs/demonstrationStore.js";
import { release } from "../docs/release.js";
import { tablerIconPaths } from "../docs/tablerIconPaths.js";
import { demoMessage, resolveDocLocale } from "../docs/ui/i18n.js";
import { hasLicenseFragment, parseLicenseFragment } from "../docs/ui/licenseActivation.js";
import { renderRelease } from "../docs/ui/releaseBanner.js";
import { readProjectMetadata } from "../Scripts/lib/projectMetadata.mjs";
import { engines, navigate, pageDirectory, repositoryDirectory } from "./support.js";

test("the page names the version and the system the project builds for", async () => {
  const metadata = await readProjectMetadata(repositoryDirectory);
  assert.equal(metadata.version, release.version);
  assert.equal(metadata.minimumSystemVersion, release.minimumSystemVersion);
  const host = await readFile(path.join(repositoryDirectory, "Sources/LikeButtonHost/Commands/BuildVersion.swift"), "utf8");
  assert.equal(host.match(/static let fallback = "([^"]+)"/)?.[1], metadata.version);
  if (release.diskImageAddress !== null) {
    assert.equal(
      release.diskImageAddress,
      `${release.sourceAddress}/releases/download/v${metadata.version}/UniversalLikeButton-${metadata.version}.dmg`,
    );
  }
});

test("an address is a web address or is not published", () => {
  for (const field of ["diskImageAddress", "extensionAddress", "sourceAddress", "checkoutAddress"]) {
    const address = release[field];
    assert.ok(address === null || new URL(address).protocol === "https:", `${field} is neither null nor an https address`);
  }
});

function fakeReleaseElement(dataset = {}) {
  const attributes = new Map();
  return {
    dataset,
    hidden: false,
    textContent: "",
    setAttribute(name, value) {
      attributes.set(name, String(value));
    },
    getAttribute(name) {
      return attributes.get(name) ?? null;
    },
    removeAttribute(name) {
      attributes.delete(name);
    },
  };
}

test("renderRelease handles checkoutAddress when null and when published over https", () => {
  const makeDoc = () => {
    const links = [
      fakeReleaseElement({ releaseLink: "diskImageAddress" }),
      fakeReleaseElement({ releaseLink: "extensionAddress" }),
      fakeReleaseElement({ releaseLink: "sourceAddress" }),
      fakeReleaseElement({ releaseLink: "checkoutAddress" }),
    ];
    const notes = [
      fakeReleaseElement({ releaseNote: "diskImageAddress" }),
      fakeReleaseElement({ releaseNote: "extensionAddress" }),
      fakeReleaseElement({ releaseNote: "checkoutAddress" }),
    ];
    const versions = [fakeReleaseElement()];
    const doc = {
      querySelectorAll(selector) {
        if (selector === "[data-release-link]") return links;
        if (selector === "[data-release-note]") return notes;
        if (selector === "[data-release-text=version]") return versions;
        return [];
      },
    };
    return { doc, checkoutLink: links[3], checkoutNote: notes[2], versionText: versions[0] };
  };

  const unpublished = makeDoc();
  renderRelease(unpublished.doc, {
    version: "0.1.0",
    minimumSystemVersion: "14.0",
    diskImageAddress: null,
    extensionAddress: null,
    sourceAddress: null,
    checkoutAddress: null,
  });
  assert.equal(unpublished.checkoutLink.getAttribute("href"), null);
  assert.equal(unpublished.checkoutLink.getAttribute("aria-disabled"), "true");
  assert.equal(unpublished.checkoutLink.getAttribute("role"), "link");
  assert.equal(unpublished.checkoutLink.hidden, false);
  assert.match(unpublished.checkoutNote.textContent, /opening soon.*\$19.*macOS 14/i);

  const published = makeDoc();
  renderRelease(published.doc, {
    version: "1.0.0",
    minimumSystemVersion: "14.0",
    diskImageAddress: "https://example.com/Universal-Like-Button.dmg",
    extensionAddress: "https://example.com/extension",
    sourceAddress: "https://example.com/source",
    checkoutAddress: "https://example.com/pro-checkout",
  });
  assert.equal(published.checkoutLink.getAttribute("href"), "https://example.com/pro-checkout");
  assert.equal(published.checkoutLink.getAttribute("aria-disabled"), null);
  assert.equal(published.checkoutLink.getAttribute("role"), null);
  assert.equal(published.checkoutLink.hidden, false);
  assert.match(published.checkoutNote.textContent, /\$19.*macOS 14/i);
  assert.doesNotMatch(published.checkoutNote.textContent, /opening soon/i);
  assert.equal(published.versionText.textContent, "1.0.0");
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

test("the page source loads only local assets and declares its production address", async () => {
  const markup = await readFile(path.join(pageDirectory, "index.html"), "utf8");
  const styles = await readFile(path.join(pageDirectory, "page.css"), "utf8");
  assert.match(markup, /<link rel="canonical" href="https:\/\/memorysynchub\.com\/universal-like-button\/">/);
  assert.match(markup, /<meta property="og:site_name" content="Universal Like Button">/);
  assert.match(markup, /<meta property="og:image:width" content="1280">/);
  assert.match(markup, /<meta property="og:image:height" content="720">/);
  assert.match(markup, /<meta property="og:image:alt" content="[^"]+">/);
  assert.match(markup, /<meta name="twitter:card" content="summary_large_image">/);
  assert.match(markup, /<link rel="apple-touch-icon" sizes="180x180" href="apple-touch-icon\.png">/);
  const resources = markup
    .replace(/<link rel="canonical"[^>]+>/g, "")
    .replace(
      /<link rel="alternate" hreflang="[^"]+" href="https:\/\/memorysynchub\.com\/universal-like-button\/(?:[a-z-]+\/)?">/g,
      "",
    );
  const loaded = [...resources.matchAll(/<(?:script|link|img|source|video|iframe)\b[^>]*\b(?:src|href)="([^"]+)"/g)].map((match) => match[1]);
  assert.ok(loaded.length >= 8);
  assert.ok(loaded.includes("demo.mp4"), "expected self-hosted demo.mp4 in page markup");
  assert.ok(loaded.includes("apple-touch-icon.png"), "expected local apple-touch-icon.png in page markup");
  for (const address of loaded) assert.ok(!/^(?:[a-z]+:)?\/\//i.test(address), `${address} is loaded from another site`);
  assert.ok(!/url\(|@import/.test(styles), "the styles load a file");
});

test("the page documents Pro licensing, privacy boundaries, Reddit saves, and mobile handoff accurately", async () => {
  const markup = await readFile(path.join(pageDirectory, "index.html"), "utf8");
  const sitesSection = /<section\b[^>]*id="sites"[^>]*>[\s\S]*?<\/section>/.exec(markup)?.[0] ?? "";
  const filesSection = /<section\b[^>]*id="files"[^>]*>[\s\S]*?<\/section>/.exec(markup)?.[0] ?? "";
  const proSection = /<section\b[^>]*id="pro"[^>]*>[\s\S]*?<\/section>/.exec(markup)?.[0] ?? "";
  const privacySection = /<section\b[^>]*id="privacy"[^>]*>[\s\S]*?<\/section>/.exec(markup)?.[0] ?? "";
  const demoSection = /<section\b[^>]*id="demo"[^>]*>[\s\S]*?<\/section>/.exec(markup)?.[0] ?? "";
  const installSection = /<section\b[^>]*id="install"[^>]*>[\s\S]*?<\/section>/.exec(markup)?.[0] ?? "";

  assert.match(sitesSection, /Upvotes and saves\./);
  assert.doesNotMatch(sitesSection, /saves on <code>old\.reddit\.com<\/code>/);

  assert.match(filesSection, /no proprietary database/i);

  assert.ok(proSection, "missing #pro section in docs/index.html");
  assert.match(proSection, /\$19/);
  assert.match(proSection, /all 11 Pro tools/i);
  assert.match(proSection, /macOS 14\+/);
  assert.match(proSection, /every Mac you use/i);
  assert.match(proSection, /like-button-host/);
  assert.match(proSection, /free forever/i);
  assert.match(proSection, /Vision OCR/);
  assert.match(proSection, /transcription/i);
  assert.match(proSection, /Obsidian &amp; Markdown vault bridge/);
  assert.match(proSection, /export-markdown/);
  assert.match(proSection, /Backlog Rescue/);
  assert.match(proSection, /Scroll Rescue/);
  assert.match(proSection, /Product Comparison/i);
  assert.match(proSection, /Auto-Filing Rules/i);
  assert.match(proSection, /Scoped MCP Context Packs/i);
  assert.match(proSection, /Ask Your Archive/i);
  assert.match(proSection, /off by default/i);
  assert.match(proSection, /data-release-link="checkoutAddress"/);
  assert.match(proSection, /data-release-note="checkoutAddress"/);
  assert.doesNotMatch(proSection, /Pro v2/i);

  assert.match(privacySection, /alarms/);
  assert.match(privacySection, /storage/);
  assert.match(privacySection, /nativeMessaging/);
  assert.match(privacySection, /site-checks\.json/);
  assert.match(privacySection, /link and GitHub README indexing/i);
  assert.match(privacySection, /off by default/i);
  assert.match(privacySection, /Speech Recognition/i);
  assert.match(privacySection, /Wayback Machine/i);
  assert.match(privacySection, /licenses@memorysynchub\.com/);
  assert.match(privacySection, /macOS Caches/i);
  assert.match(privacySection, /100% offline/i);
  assert.match(privacySection, /Control-Shift-L/);
  assert.match(privacySection, /Keep the Mac app open when saving with the bundled Safari extension/);
  assert.match(privacySection, /Browser extension 0\.1\.132 or later can queue a reaction in your browser[^.]+up to a week/);
  assert.match(privacySection, /revokes that host permission/i);
  assert.match(privacySection, /Discord channel\/thread webhook/i);
  assert.match(privacySection, /Backlog Rescue API tokens/i);
  assert.match(privacySection, /Scroll Rescue/);
  assert.match(privacySection, /macOS login keychain/i);
  assert.doesNotMatch(privacySection, /mcp-audit\.jsonl/);
  assert.doesNotMatch(privacySection, /Pro v2/i);
  assert.doesNotMatch(privacySection, /nothing else leaves your Mac/i);

  assert.match(installSection, /brew install --cask fluffyrabbot\/tap\/universal-like-button/);
  assert.match(markup, /On iPhone\? Send this link to your Mac/);
  assert.doesNotMatch(
    markup,
    /<code>(?:Command|Control|Option|Alt|Shift|Delete|Space)[^<]*<\/code>/i,
    "keyboard shortcuts must use canonical <kbd data-keys> markup instead of <code>",
  );
  assert.ok(demoSection, "missing #demo section in docs/index.html");
  assert.match(demoSection, /<source\s+src="demo\.mp4"\s+type="video\/mp4">/);
});

const SITE_FAMILIES = [
  { name: "X", hosts: new Set(["x.com", "twitter.com", "mobile.x.com", "mobile.twitter.com"]) },
  { name: "YouTube", hosts: new Set(["www.youtube.com"]) },
  { name: "Reddit", hosts: new Set(["reddit.com", "*.reddit.com"]) },
  { name: "GitHub", hosts: new Set(["github.com"]) },
  { name: "Bluesky", hosts: new Set(["bsky.app"]) },
  { name: "Pinterest", test: (host) => /^(?:\*\.)?pinterest\.[a-z.]+$/.test(host) },
  { name: "Discord", hosts: new Set(["discord.com"]) },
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
  assert.ok(manifestSites.size >= 7);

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

test("self-hosted demo.mp4 and apple-touch-icon.png exist and are valid sizes", async () => {
  const details = await stat(path.join(pageDirectory, "demo.mp4"));
  assert.ok(details.isFile() && details.size > 10_000);
  const touchIcon = await stat(path.join(pageDirectory, "apple-touch-icon.png"));
  assert.ok(touchIcon.isFile() && touchIcon.size > 2_000);
});

const RELEASE_CONTENT_TYPES = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".webp": "image/webp",
  ".mp4": "video/mp4",
};

async function startRangePageServer(replacements = {}) {
  const resolvedRoot = path.resolve(pageDirectory);
  const server = createServer(async (request, response) => {
    const rawPathname = new URL(request.url, "http://localhost").pathname;
    if (rawPathname in replacements) {
      response.writeHead(200, { "content-type": "text/javascript; charset=utf-8" });
      response.end(replacements[rawPathname]);
      return;
    }
    const decoded = decodeURIComponent(rawPathname);
    const mapped = decoded === "/" ? "/index.html" : decoded;
    const relative = path.posix.normalize(mapped).replace(/^\/+/, "");
    const file = path.resolve(resolvedRoot, relative);
    if (file !== resolvedRoot && !file.startsWith(resolvedRoot + path.sep)) {
      response.writeHead(404).end();
      return;
    }
    let data;
    try {
      const details = await stat(file);
      if (!details.isFile()) throw new Error("not a file");
      data = await readFile(file);
    } catch {
      response.writeHead(404).end();
      return;
    }
    const contentType = RELEASE_CONTENT_TYPES[path.extname(file)] ?? "application/octet-stream";
    const range = request.headers.range;
    if (range) {
      const match = /^bytes=(\d+)-(\d*)$/.exec(range);
      if (!match) {
        response.writeHead(416, { "content-range": `bytes */${data.length}` }).end();
        return;
      }
      const start = Number(match[1]);
      const end = match[2] ? Math.min(Number(match[2]), data.length - 1) : data.length - 1;
      if (start > end || start >= data.length) {
        response.writeHead(416, { "content-range": `bytes */${data.length}` }).end();
        return;
      }
      response.writeHead(206, {
        "content-type": contentType,
        "accept-ranges": "bytes",
        "content-range": `bytes ${start}-${end}/${data.length}`,
        "content-length": end - start + 1,
      });
      response.end(data.subarray(start, end + 1));
      return;
    }
    response.writeHead(200, {
      "content-type": contentType,
      "accept-ranges": "bytes",
      "content-length": data.length,
    });
    response.end(data);
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  return {
    origin: `http://127.0.0.1:${server.address().port}`,
    stop: () =>
      new Promise((resolve) => {
        server.close(resolve);
        server.closeAllConnections();
      }),
  };
}

let releaseServer;
let unpublishedReleaseServer;
let publishedReleaseServer;

before(async () => {
  releaseServer = await startRangePageServer();
  unpublishedReleaseServer = await startRangePageServer({
    "/release.js": `export const release = {
      version: "${release.version}",
      minimumSystemVersion: "14.0",
      diskImageAddress: null,
      extensionAddress: null,
      sourceAddress: null,
      checkoutAddress: null,
    };`,
  });
  publishedReleaseServer = await startRangePageServer({
    "/release.js": `export const release = {
      version: "1.2.0",
      minimumSystemVersion: "14.0",
      diskImageAddress: "https://example.com/Universal-Like-Button.dmg",
      extensionAddress: "https://example.com/extension",
      sourceAddress: "https://example.com/source",
      checkoutAddress: "https://example.com/pro-checkout",
    };`,
  });
});

after(async () => {
  await releaseServer?.stop();
  await unpublishedReleaseServer?.stop();
  await publishedReleaseServer?.stop();
});

for (const engine of engines) {
  const skip = !engine.executablePath && `no ${engine.name} build is installed for Playwright`;
  const videoSkip = skip || (!engine.loadsVideo && `Playwright's ${engine.name} build for this system never loads a video`);
  let browser;

  before(async () => {
    if (!skip) browser = await engine.browserType.launch({ executablePath: engine.executablePath });
  });
  after(async () => {
    await browser?.close();
  });

  for (const width of [320, 1280]) {
    test(`The demo video loads at its stated size and length (${engine.name}, ${width}px)`, { skip: videoSkip }, async () => {
      const page = await browser.newPage({ viewport: { width, height: 720 }, reducedMotion: "reduce" });
      const problems = [];
      page.on("pageerror", (error) => problems.push(String(error)));
      page.on("console", (message) => {
        if (message.type() === "error") problems.push(message.text());
      });

      await navigate(page, releaseServer.origin);
      const video = page.locator("video.demo-video");
      await video.scrollIntoViewIfNeeded();
      await page.waitForFunction(() => {
        const el = document.querySelector("video.demo-video");
        return Boolean(el && el.readyState >= 1);
      });
      const videoMetrics = await video.evaluate((el) => ({
        videoWidth: el.videoWidth,
        videoHeight: el.videoHeight,
        duration: el.duration,
      }));
      assert.equal(videoMetrics.videoWidth, 1280);
      assert.equal(videoMetrics.videoHeight, 720);
      assert.equal(Math.round(videoMetrics.duration), 35);

      assert.deepEqual(problems, []);
      await page.close();
    });

    test(`Pro checkout, mobile handoff banner, and license link behave cleanly (${engine.name}, ${width}px)`, { skip }, async () => {
      const page = await browser.newPage({ viewport: { width, height: 720 }, reducedMotion: "reduce" });
      const problems = [];
      page.on("pageerror", (error) => problems.push(String(error)));
      page.on("console", (message) => {
        if (message.type() === "error") problems.push(message.text());
      });

      await navigate(page, releaseServer.origin);

      const scrollWidth = await page.evaluate(() => document.documentElement.scrollWidth);
      assert.ok(scrollWidth <= width, `content is ${scrollWidth}px wide in a ${width}px window`);

      const checkoutLink = page.locator('[data-release-link="checkoutAddress"]');
      if (release.checkoutAddress) {
        assert.equal(await checkoutLink.getAttribute("href"), release.checkoutAddress);
        assert.equal(await checkoutLink.getAttribute("aria-disabled"), null);
        assert.doesNotMatch(await page.locator('[data-release-note="checkoutAddress"]').textContent(), /opening soon/i);
      } else {
        assert.equal(await checkoutLink.getAttribute("href"), null);
        assert.equal(await checkoutLink.getAttribute("aria-disabled"), "true");
        assert.equal(await checkoutLink.isVisible(), false);
        assert.match(await page.locator('[data-release-note="checkoutAddress"]').textContent(), /opening soon/i);
      }

      const mobileBanner = page.locator("#mobile-handoff");
      if (width <= 760) {
        assert.equal(await mobileBanner.isVisible(), true);
        await page.locator("#mobile-send-link").click();
        await page.locator("#notice.is-shown").waitFor();
        assert.notEqual((await page.locator("#notice").textContent()).trim(), "");
      } else {
        assert.equal(await mobileBanner.isVisible(), false);
      }

      await navigate(page, unpublishedReleaseServer.origin);
      assert.equal(await checkoutLink.getAttribute("href"), null);
      assert.equal(await checkoutLink.getAttribute("aria-disabled"), "true");
      assert.match(await page.locator('[data-release-note="checkoutAddress"]').textContent(), /opening soon/i);

      await navigate(page, publishedReleaseServer.origin);
      assert.equal(await checkoutLink.getAttribute("href"), "https://example.com/pro-checkout");
      assert.equal(await checkoutLink.getAttribute("aria-disabled"), null);
      assert.doesNotMatch(await page.locator('[data-release-note="checkoutAddress"]').textContent(), /opening soon/i);

      // Verify client-side-only #license= activation banner renders cleanly at 320px and 1280px and rejects invalid fragments.
      const sampleLicenseKey = "ULB1.eyJrZXlJZCI6ImsxIiwiZWRpdGlvbiI6InYxIn0.AAAAAAAAAAAAAAAA";
      await navigate(page, `${releaseServer.origin}/#license=${sampleLicenseKey}`);
      const activationSection = page.locator("#license-activation");
      assert.equal(await activationSection.isVisible(), true);
      assert.match(await page.locator("#license-activation-heading").textContent(), /\(v1\)/);
      assert.equal(
        await page.locator("#license-activation-open").getAttribute("href"),
        `universal-like-button://license/${sampleLicenseKey}`,
      );
      assert.equal(await page.locator("#license-activation-key").textContent(), sampleLicenseKey);
      const activationScrollWidth = await page.evaluate(() => document.documentElement.scrollWidth);
      assert.ok(activationScrollWidth <= width, `#license banner overflows ${width}px viewport (${activationScrollWidth}px)`);

      // Only the fragment changes, so the page is not loaded again: it hides the banner
      // when it hears of the change, which a slow engine does after `navigate` returns.
      await navigate(page, `${releaseServer.origin}/#license=javascript:alert(1)`);
      await activationSection.waitFor({ state: "hidden" });
      assert.equal(await activationSection.isVisible(), false);

      assert.deepEqual(problems, []);
      await page.close();
    });
  }

  test(`Localized San Jose subsite pages render cleanly with zero 404s and working sample drops (${engine.name})`, { skip }, async () => {
    const locales = [
      { slug: "zh-hans", lang: "zh-Hans", allItems: "所有项目", placeholder: "搜索", checkoutRe: /即将开放/ },
      { slug: "zh-hant", lang: "zh-Hant", allItems: "所有項目", placeholder: "搜尋", checkoutRe: /即將開放/ },
      { slug: "es", lang: "es-419", allItems: "Todos los elementos", placeholder: "Buscar", checkoutRe: /Próximamente/ },
      { slug: "vi", lang: "vi", allItems: "Tất cả mục", placeholder: "Tìm kiếm", checkoutRe: /Sắp mở bán/ },
    ];
    for (const loc of locales) {
      const page = await browser.newPage({ viewport: { width: 320, height: 720 }, reducedMotion: "reduce" });
      const problems = [];
      page.on("pageerror", (error) => problems.push(String(error)));
      page.on("console", (message) => {
        if (message.type() === "error") problems.push(message.text());
      });
      page.on("response", (response) => {
        if (response.status() >= 400) problems.push(`${response.status()} ${response.url()}`);
      });

      await navigate(page, `${releaseServer.origin}/${loc.slug}/index.html`);
      assert.equal(await page.locator("html").getAttribute("lang"), loc.lang);
      const scrollWidth = await page.evaluate(() => document.documentElement.scrollWidth);
      assert.ok(scrollWidth <= 320, `/${loc.slug}/ overflows 320px viewport (${scrollWidth}px)`);
      assert.equal((await page.locator("#history-title").textContent()).trim(), loc.allItems);
      assert.equal(await page.locator("#history-search").getAttribute("placeholder"), loc.placeholder);
      assert.match(await page.locator('[data-release-note="checkoutAddress"]').textContent(), loc.checkoutRe);

      // Verify H1 fix: clicking the winter cat sample and saving to Love loads a real non-broken image thumbnail.
      await page.locator('.sample[data-capture*="winter-cat.jpg"]').click();
      await page.locator('#reaction-button button[data-reaction="heart"]').click();
      const catThumb = page.locator('#history-items img[src*="winter-cat.jpg"]');
      await catThumb.waitFor({ state: "visible" });
      const loadedOk = await catThumb.evaluate((img) => img.complete && img.naturalWidth > 0);
      assert.equal(loadedOk, true, `/${loc.slug}/ saved winter-cat.jpg thumbnail failed to load`);

      assert.deepEqual(problems, [], `/${loc.slug}/ reported errors: ${problems.join("; ")}`);
      await page.close();
    }
  });

  test(`ULB-02: all 6 ULB1/ULB2 license fixtures activate cleanly across all 5 locales and strip from share URLs (${engine.name})`, { skip }, async () => {
    const vectors = JSON.parse(await readFile(path.join(repositoryDirectory, "PageTests/fixtures/license-activation-vectors.json"), "utf8"));
    assert.equal(vectors.length, 6);
    const locales = [
      { slug: "", lang: "en" },
      { slug: "zh-hans/", lang: "zh-Hans" },
      { slug: "zh-hant/", lang: "zh-Hant" },
      { slug: "es/", lang: "es-419" },
      { slug: "vi/", lang: "vi" },
    ];
    for (const loc of locales) {
      const page = await browser.newPage({ viewport: { width: 390, height: 720 }, reducedMotion: "reduce" });
      const problems = [];
      page.on("pageerror", (error) => problems.push(String(error)));
      page.on("console", (message) => {
        if (message.type() === "error") problems.push(message.text());
      });
      for (const vector of vectors) {
        await navigate(page, `${releaseServer.origin}/${loc.slug}index.html#license=${vector.token}`);
        const section = page.locator("#license-activation");
        await section.waitFor({ state: "visible" });
        assert.equal(await page.locator("#license-activation-key").textContent(), vector.token, `${loc.lang} ${vector.id}`);
        assert.equal(
          await page.locator("#license-activation-open").getAttribute("href"),
          `universal-like-button://license/${vector.token}`,
          `${loc.lang} ${vector.id} deep link`,
        );
        assert.match(await page.locator("#license-activation-heading").textContent(), new RegExp(`\\(${vector.edition.replace(".", "\\.")}\\)`));
      }
      // Verify mobile-send-link strips activation hash even if #license-activation is removed from the DOM.
      await page.evaluate(() => {
        window.__copied = null;
        Object.defineProperty(navigator, "clipboard", {
          configurable: true,
          value: { writeText: async (text) => { window.__copied = text; } },
        });
        document.getElementById("license-activation")?.remove();
      });
      await page.locator("#mobile-send-link").click();
      const copied = await page.evaluate(() => window.__copied);
      assert.equal(copied, `${releaseServer.origin}/${loc.slug}index.html`, `${loc.lang} share link must strip #license=`);
      assert.equal((await page.locator("#notice").textContent()).trim(), demoMessage(loc.lang, "link.copied"));

      // Ordinary share hashes stay intact.
      await page.evaluate(() => { window.location.hash = "#profile=research"; });
      await page.locator("#mobile-send-link").click();
      assert.equal(await page.evaluate(() => window.__copied), `${releaseServer.origin}/${loc.slug}index.html#profile=research`);

      assert.deepEqual(problems, [], `/${loc.slug} ULB-02 reported errors: ${problems.join("; ")}`);
      await page.close();
    }
  });
}

test("ULB-02: parseLicenseFragment and hasLicenseFragment enforce ULB1/ULB2 algorithm ceilings and reject invalid tokens", async () => {
  const vectors = JSON.parse(await readFile(path.join(repositoryDirectory, "PageTests/fixtures/license-activation-vectors.json"), "utf8"));
  for (const vector of vectors) {
    const parsed = parseLicenseFragment(`#license=${vector.token}`);
    assert.ok(parsed, vector.id);
    assert.equal(parsed.version, vector.version, vector.id);
    assert.equal(parsed.alg, vector.alg, vector.id);
    assert.equal(parsed.edition, vector.edition, vector.id);
    assert.equal(parsed.key, vector.token, vector.id);
    assert.equal(hasLicenseFragment(`#foo=bar&license=${vector.token}`), true, vector.id);
  }
  assert.equal(hasLicenseFragment(""), false);
  assert.equal(hasLicenseFragment("#profile=research"), false);
  assert.equal(hasLicenseFragment("#set=abc"), false);
  assert.equal(hasLicenseFragment("#license=bad"), true);
  assert.equal(parseLicenseFragment("#license=javascript:alert(1)"), null);
  assert.equal(parseLicenseFragment("#license=ULB3.abc.def"), null);
  const ulb1Header = Buffer.from(JSON.stringify({ keyId: "k1", edition: "v1" })).toString("base64url");
  assert.equal(parseLicenseFragment(`#license=ULB1.${ulb1Header}.${"A".repeat(2049 - 6 - ulb1Header.length)}`), null);
  const p384Header = Buffer.from(JSON.stringify({ keyId: "p1", alg: "ecdsa-p384-sha384", edition: "v1" })).toString("base64url");
  assert.equal(parseLicenseFragment(`#license=ULB2.${p384Header}.${"A".repeat(2049 - 6 - p384Header.length)}`), null);
  const mldsaHeader = Buffer.from(JSON.stringify({ keyId: "pq1", alg: "ml-dsa-65", edition: "v1" })).toString("base64url");
  assert.equal(parseLicenseFragment(`#license=ULB2.${mldsaHeader}.${"A".repeat(8193 - 6 - mldsaHeader.length)}`), null);
  const edHeader = Buffer.from(JSON.stringify({ keyId: "k1", alg: "ed25519", edition: "v1" })).toString("base64url");
  assert.equal(parseLicenseFragment(`#license=ULB2.${edHeader}.AAAA`), null);
  const p256Header = Buffer.from(JSON.stringify({ keyId: "p1", alg: "ecdsa-p256", edition: "v1" })).toString("base64url");
  assert.equal(parseLicenseFragment(`#license=ULB2.${p256Header}.AAAA`), null);
  const missingAlgHeader = Buffer.from(JSON.stringify({ keyId: "p1", edition: "v1" })).toString("base64url");
  assert.equal(parseLicenseFragment(`#license=ULB2.${missingAlgHeader}.AAAA`), null);
});

test("ULB-05: docs/ui/i18n.js resolves all 5 locales and localizes dynamic feedback strings", () => {
  assert.equal(resolveDocLocale("en"), "en");
  assert.equal(resolveDocLocale("zh-Hans"), "zh-Hans");
  assert.equal(resolveDocLocale("zh-TW"), "zh-Hant");
  assert.equal(resolveDocLocale("es-MX"), "es-419");
  assert.equal(resolveDocLocale("vi-VN"), "vi");
  for (const locale of ["zh-Hans", "zh-Hant", "es-419", "vi"]) {
    assert.notEqual(demoMessage(locale, "saved.under", { name: "Love" }), demoMessage("en", "saved.under", { name: "Love" }));
    assert.notEqual(demoMessage(locale, "link.copied"), demoMessage("en", "link.copied"));
    assert.notEqual(demoMessage(locale, "history.emptyAllTitle"), demoMessage("en", "history.emptyAllTitle"));
  }
  assert.equal(demoMessage("en", "saved.under", { name: "{foo}" }), "Saved under {foo}");
});
