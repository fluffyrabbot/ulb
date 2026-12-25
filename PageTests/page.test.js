// The page in a browser: the reaction button, and the folder listing, history, browser
// menu and reactions editor that follow it. Each journey runs at 320 pixels and at a
// desktop width, in Chromium and in WebKit.

import assert from "node:assert/strict";
import test, { after, before } from "node:test";

import { release } from "../docs/release.js";
import { engines, navigate, startServer } from "./support.js";

const widths = [320, 1280];
const savedName = (title) =>
  new RegExp(`^\\d{4}-\\d{2}-\\d{2} \\d{2}\\.\\d{2} ${title.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}$`);

let server;
/** The same page with no release addresses published yet. */
let unpublishedServer;
/** The same page with a release that names its addresses. */
let publishedServer;

before(async () => {
  server = await startServer();
  unpublishedServer = await startServer({
    "/release.js": `export const release = {
      version: "${release.version}",
      minimumSystemVersion: "14.0",
      diskImageAddress: null,
      extensionAddress: null,
      sourceAddress: "https://github.com/fluffyrabbot/ulb",
      checkoutAddress: null,
    };`,
  });
  publishedServer = await startServer({
    "/release.js": `export const release = {
      version: "1.2.0",
      minimumSystemVersion: "14.0",
      diskImageAddress: "https://example.com/Universal-Like-Button.dmg",
      extensionAddress: "https://example.com/extension",
      sourceAddress: "https://example.com/source",
    };`,
  });
});

after(async () => {
  await server?.stop();
  await unpublishedServer?.stop();
  await publishedServer?.stop();
});

for (const engine of engines) {
  const skip = !engine.executablePath && `no ${engine.name} build is installed for Playwright`;
  let browser;

  before(async () => {
    if (!skip) browser = await engine.browserType.launch({ executablePath: engine.executablePath });
  });
  after(async () => {
    await browser?.close();
  });

  /**
   * Opens the page and waits for its script; what the page logs as an error fails the journey.
   * With `platform`, the page takes the visitor's system for that one, whatever machine
   * the journey runs on: the page draws emoji only where they are Apple's.
   */
  async function openPage(width, origin = server.origin, fragment = "", { platform, fixedTime } = {}) {
    // Reduced motion makes scrolling immediate, so a position read after it is the final one.
    const page = await browser.newPage({ viewport: { width, height: 720 }, reducedMotion: "reduce" });
    if (fixedTime !== undefined) {
      await page.clock.setFixedTime(fixedTime);
    }
    if (platform) {
      await page.addInitScript((value) => {
        Object.defineProperty(Navigator.prototype, "platform", { get: () => value, configurable: true });
      }, platform);
    }
    page.problems = [];
    page.on("pageerror", (error) => page.problems.push(String(error)));
    page.on("console", (message) => {
      if (message.type() === "error") page.problems.push(message.text());
    });
    await navigate(page, origin + fragment);
    return page;
  }

  async function closePage(page) {
    assert.deepEqual(page.problems, [], "the page reported an error");
    await page.close();
  }

  const cell = (page, title) => page.locator("#reaction-button").getByRole("button", { name: title, exact: true });
  const sample = (page, text) => page.locator(".sample").filter({ hasText: text });
  const fileNames = (page, folder) =>
    page.evaluate((folder) => {
      const names = [];
      let inside = false;
      for (const row of document.querySelectorAll("#listing > li")) {
        if (row.classList.contains("listing-folder")) inside = row.firstElementChild.nextElementSibling.textContent === folder;
        else if (inside) names.push(row.querySelector(".listing-file-name").textContent);
      }
      return names;
    }, folder);

  async function assertFitsWidth(page, width) {
    const scrollWidth = await page.evaluate(() => document.documentElement.scrollWidth);
    assert.ok(scrollWidth <= width, `content is ${scrollWidth}px wide in a ${width}px window`);
  }

  /** Presses on a sample, drags it onto a reaction's cell and lets go, as a person would. */
  async function dragOnto(page, source, reactionTitle) {
    await source.evaluate((element) => element.scrollIntoView({ block: "center" }));
    const from = await source.boundingBox();
    const start = { x: from.x + from.width / 2, y: from.y + 24 };
    await page.mouse.move(start.x, start.y);
    await page.mouse.down();
    await page.mouse.move(start.x + 14, start.y + 14, { steps: 4 });
    const target = cell(page, reactionTitle);
    await target.waitFor({ state: "visible" });
    const to = await target.boundingBox();
    await page.mouse.move(to.x + to.width / 2, to.y + to.height / 2, { steps: 8 });
    // A held drag keeps reporting where it is; the driven mouse reports only when moved.
    await page.mouse.move(to.x + to.width / 2 + 2, to.y + to.height / 2 + 2, { steps: 2 });
    await page.mouse.up();
  }

  /** Performs a drag that began outside the page, carrying files and data, onto a target. */
  function dropFromOutside(page, selector, { files = [], data = {} }) {
    return page.evaluate(
      ({ selector, files, data }) => {
        const transfer = new DataTransfer();
        for (const file of files) transfer.items.add(new File(["contents"], file.name, { type: file.type }));
        for (const [type, value] of Object.entries(data)) transfer.setData(type, value);
        const fire = (target, type) =>
          target.dispatchEvent(new DragEvent(type, { bubbles: true, cancelable: true, dataTransfer: transfer }));
        fire(document.body, "dragover");
        const opened = document.getElementById("reaction-button").classList.contains("is-open");
        const target = document.querySelector(selector);
        fire(target, "dragover");
        const refused = fire(target, "drop") === false;
        return { opened, refused };
      },
      { selector, files, data },
    );
  }

  for (const width of widths) {
    const label = `${engine.name}, ${width}px`;

    test(`the page shows its examples and fits the window (${label})`, { skip }, async () => {
      const page = await openPage(width);
      await assertFitsWidth(page, width);
      assert.equal(await page.locator(".reaction-cell").count(), 5);
      assert.equal(await page.locator(".reaction-cell:visible").count(), 1, "the button starts as its first reaction alone");
      assert.equal(await page.locator("#listing-count").textContent(), "3 items");
      assert.match((await fileNames(page, "❤️ Love"))[0], savedName("Cosmic Cliffs, Carina Nebula.jpg"));
      assert.match((await fileNames(page, "🔖 Read Later"))[0], savedName("List of unusual units of measurement.webloc"));
      assert.match((await fileNames(page, "👍 Like"))[0], savedName("Brown the butter until it smells like toasted hazelnuts.txt"));
      assert.equal(await page.locator(".history-item").count(), 3);
      // The full-resolution Mac captures load only when the visitor opens the gallery.
      await page.locator(".captures summary").click();
      assert.equal(await page.locator(".captures img").count(), 3);
      for (const picture of await page.locator("img").all()) {
        await picture.evaluate(async (image) => {
          if (image.loading === "lazy") image.scrollIntoView({ block: "center" });
          await image.decode();
        });
        assert.ok(await picture.evaluate((image) => image.complete && image.naturalWidth > 0), "a picture did not load");
      }
      const box = await page.locator("#reaction-button").boundingBox();
      assert.ok(box.x >= 0 && box.x + box.width <= width, "the button is cut off");
      await closePage(page);
    });

    test(`an address that tells a set of reactions draws the button shared (${label})`, { skip }, async () => {
      const page = await openPage(width, server.origin, "/#set=1.2.11.1.24");
      const shared = page.locator("#shared-set");
      await shared.waitFor({ state: "visible" });
      assert.equal(await shared.getByRole("heading").textContent(), "The Judge");
      assert.deepEqual(await shared.locator(".shared-set-name").allTextContents(), ["F This", "Like", "Bait", "by hand"]);
      assert.equal(await shared.locator(".shared-set-more .shared-set-symbol").textContent(), "+2");
      assert.equal(
        await shared.locator("#shared-set-lines").textContent(),
        "1 way to say yes, 1 to say no. Also 1 verdict. Plus 2 made by hand.",
      );
      // The application is offered the set as it was read.
      const application = shared.getByRole("link", { name: "Open in the application" });
      assert.equal(await application.getAttribute("href"), "universal-like-button://set/1.2.11.1.24");
      // It is the first thing in the page's content, above the fold.
      const box = await shared.boundingBox();
      assert.ok(box.y < 200, `the shared button starts ${box.y}px down`);
      await assertFitsWidth(page, width);

      // A link within the page changes what follows the hash, and the button stays.
      await shared.getByRole("link", { name: "choose a button of your own" }).click();
      await page.waitForFunction(() => location.hash === "#install");
      assert.ok(await shared.isVisible());
      assert.equal(await shared.getByRole("heading").textContent(), "The Judge");

      // Another set in the address is drawn in its place: nine reactions, which still fit.
      await page.evaluate(() => {
        location.hash = "#set=1.0.132.133.134.31.138.139.140.135.136";
      });
      await page.waitForFunction(() => document.getElementById("shared-set-heading").textContent === "The Stargazer");
      assert.equal(await shared.locator(".shared-set-name").count(), 9);
      assert.equal(await shared.locator(".shared-set-more").count(), 0);
      assert.equal(await application.getAttribute("href"), "universal-like-button://set/1.0.132.133.134.31.138.139.140.135.136");
      await assertFitsWidth(page, width);

      // The link is written from the set read, not from the address: a number no
      // entry has and one written twice are not in it.
      await page.evaluate(() => {
        location.hash = "#set=1.0.2.999.24.2.0.1";
      });
      await page.waitForFunction(() => document.getElementById("shared-set-heading").textContent === "The Enthusiast");
      assert.equal(await application.getAttribute("href"), "universal-like-button://set/1.0.2.24.1");

      // A set with none of the registry's reactions has nothing to offer the application.
      await page.evaluate(() => {
        location.hash = "#set=1.3";
      });
      await page.waitForFunction(() => document.getElementById("shared-set-heading").textContent === "The Original");
      assert.equal(await shared.locator("#shared-set-application").isHidden(), true);
      assert.equal(await shared.locator("#shared-set-application").getAttribute("href"), null);

      // Switching from #set= to #profile= or #license= hides the shared-set banner.
      await page.evaluate(() => {
        location.hash = "#profile=research-queue";
      });
      await shared.waitFor({ state: "hidden" });
      await page.evaluate(() => {
        location.hash = "#set=1.2.11.1.24";
      });
      await shared.waitFor({ state: "visible" });
      await page.evaluate(() => {
        location.hash = "#license=ULB1.eyJrZXlJZCI6ImsxIiwiZWRpdGlvbiI6InYxIn0.AAAAAAAAAAAAAAAA";
      });
      await shared.waitFor({ state: "hidden" });
      await closePage(page);
    });

    test(`an address that tells no set shows no shared button (${label})`, { skip }, async () => {
      for (const fragment of ["/", "/#install", "/#set=1.0.x", "/#set=2.0.1"]) {
        const page = await openPage(width, server.origin, fragment);
        assert.ok(await page.locator("#shared-set").isHidden(), fragment);
        await closePage(page);
      }
    });

    test(`dragging a picture onto a reaction files it under that reaction (${label})`, { skip }, async () => {
      const page = await openPage(width);
      await dragOnto(page, page.locator(".hero .sample"), "Favorite");
      await page.locator("#notice.is-shown").waitFor();
      assert.equal(await page.locator("#notice").textContent(), "Saved under ⭐️ Favorite");
      const names = await fileNames(page, "⭐️ Favorite");
      assert.equal(names.length, 1);
      assert.match(names[0], savedName("Cat on a Cushion (Steinlen, 1909).jpg"));
      assert.equal(await page.locator("#listing-count").textContent(), "4 items");
      assert.equal(await page.locator(".history-item").count(), 4);
      assert.equal(await page.locator(".history-item").first().locator(".history-item-title").textContent(), "Cat on a Cushion (Steinlen, 1909)");
      assert.equal(await page.locator("#reaction-button.is-open").count(), 0, "the button closes after the drop");
      await assertFitsWidth(page, width);
      await closePage(page);
    });

    test(`each kind of sample is saved as its own kind of file (${label})`, { skip }, async () => {
      const page = await openPage(width);
      await dragOnto(page, sample(page, "A link"), "Read Later");
      await dragOnto(page, sample(page, "A passage of text"), "Love");
      await dragOnto(page, sample(page, "A file"), "Funny");
      const later = await fileNames(page, "🔖 Read Later");
      assert.ok(later.some((name) => savedName("List of animals awarded human credentials.webloc").test(name)), later.join(", "));
      const love = await fileNames(page, "❤️ Love");
      assert.ok(love.some((name) => savedName("418 I’m a teapot — the resulting entity body MAY be short and stout..txt").test(name)), love.join(", "));
      assert.match((await fileNames(page, "😂 Funny"))[0], savedName("Brown-butter-cookies.pdf"));
      await closePage(page);
    });

    test(`selecting a sample and then a reaction saves it without a drag (${label})`, { skip }, async () => {
      const page = await openPage(width, server.origin, "", { fixedTime: new Date(2026, 10, 19, 14, 2, 30) });
      const houseplant = sample(page, "An image");
      await houseplant.click();
      assert.equal(await page.locator(".sample.is-chosen").count(), 1);
      assert.equal(await page.locator(".reaction-cell:visible").count(), 5, "the button opens for the choice");
      const open = await page.locator("#reaction-button").boundingBox();
      assert.ok(open.x >= 0 && open.x + open.width <= width, "the open button is cut off");
      await cell(page, "Love").click();
      assert.equal(await page.locator(".sample.is-chosen").count(), 0);
      const love = await fileNames(page, "❤️ Love");
      assert.ok(love.some((name) => savedName("Frog flipping a rabbit (Chōjū-giga).jpg").test(name)), love.join(", "));

      // The same picture again in the same minute takes the next free name.
      await houseplant.click();
      await cell(page, "Love").click();
      const again = await fileNames(page, "❤️ Love");
      assert.ok(again.some((name) => savedName("Frog flipping a rabbit (Chōjū-giga) 2.jpg").test(name)), again.join(", "));

      await houseplant.click();
      await page.keyboard.press("Escape");
      assert.equal(await page.locator(".sample.is-chosen").count(), 0, "Escape gives the choice up");
      await closePage(page);
    });

    test(`the keyboard alone saves a sample (${label})`, { skip }, async () => {
      const page = await openPage(width);
      await sample(page, "A passage of text").focus();
      await page.keyboard.press("Enter");
      assert.equal(await page.evaluate(() => document.activeElement.dataset.reaction), "thumbs-up", "focus moves to the button");
      await page.keyboard.press("Enter");
      const like = await fileNames(page, "👍 Like");
      assert.ok(like.some((name) => savedName("418 I’m a teapot — the resulting entity body MAY be short and stout..txt").test(name)), like.join(", "));
      assert.ok(await page.evaluate(() => document.activeElement.classList.contains("sample")), "focus returns to the sample");
      await closePage(page);
    });

    test(`a drop from outside the page is saved, and refused beside the button (${label})`, { skip }, async () => {
      const page = await openPage(width);
      const photo = await dropFromOutside(page, '.reaction-cell[data-reaction="heart"]', {
        files: [{ name: "Holiday: day 1.png", type: "image/png" }],
      });
      assert.ok(photo.opened, "the button opens when a drag arrives");
      const love = await fileNames(page, "❤️ Love");
      assert.ok(love.some((name) => savedName("Holiday- day 1.png").test(name)), love.join(", "));
      assert.match(await page.locator(".history-item").first().locator("img").getAttribute("src"), /^blob:/, "a dropped image is shown");

      await dropFromOutside(page, '.reaction-cell[data-reaction="bookmark"]', {
        data: { "text/uri-list": "https://example.com/article", "text/plain": "https://example.com/article" },
      });
      const later = await fileNames(page, "🔖 Read Later");
      assert.ok(later.some((name) => savedName("example.com.webloc").test(name)), later.join(", "));

      await dropFromOutside(page, '.reaction-cell[data-reaction="laugh"]', { data: { "text/plain": "A line from elsewhere." } });
      assert.match((await fileNames(page, "😂 Funny"))[0], savedName("A line from elsewhere..txt"));

      const count = await page.locator("#listing-count").textContent();
      const beside = await dropFromOutside(page, "#try-heading", { files: [{ name: "stray.png", type: "image/png" }] });
      assert.ok(beside.refused, "a drop beside the button is answered, so the browser does not open the file");
      assert.equal(await page.locator("#listing-count").textContent(), count);

      await dropFromOutside(page, '.reaction-cell[data-reaction="laugh"]', { data: { "text/plain": "   " } });
      assert.equal(await page.locator("#notice").textContent(), "That drop carries nothing the button can save");
      assert.equal(await page.locator("#listing-count").textContent(), count);
      await closePage(page);
    });

    test(`a drag that leaves the page closes the button (${label})`, { skip }, async () => {
      const page = await openPage(width);
      await page.evaluate(() => {
        const transfer = new DataTransfer();
        transfer.setData("text/plain", "passing by");
        document.body.dispatchEvent(new DragEvent("dragover", { bubbles: true, cancelable: true, dataTransfer: transfer }));
      });
      assert.equal(await page.locator("#reaction-button.is-open").count(), 1);
      await page.locator("#reaction-button:not(.is-open)").waitFor({ timeout: 3000 });
      await closePage(page);
    });

    test(`a click on a reaction opens the history there, and search narrows it (${label})`, { skip }, async () => {
      const page = await openPage(width);
      await page.locator("#reaction-button").hover();
      await cell(page, "Love").click();
      const pressed = page.locator('.history-filter[aria-pressed="true"]');
      assert.equal(await pressed.locator(".history-filter-title").textContent(), "Love");
      assert.equal(await page.locator("#history-title").textContent(), "Love");
      assert.equal(await page.locator("#history-count").textContent(), "1 item");
      assert.equal(await page.locator(".history-item-title").textContent(), "Cosmic Cliffs, Carina Nebula");
      assert.ok(await page.locator("#history").evaluate((section) => section.getBoundingClientRect().top < innerHeight), "the history is scrolled to");

      // The sidebar lists the kinds there is something of, and an empty part of the
      // history says which it is.
      const filterTitles = () => page.locator(".history-filter-title").allTextContents();
      assert.deepEqual((await filterTitles()).slice(-3), ["Images", "Links", "Text"]);
      await page.locator(".history-filter", { hasText: "Funny" }).click();
      assert.match(await page.locator(".history-empty").textContent(), /^Nothing under Funny yetDrag an image, a link, a file or text onto Funny on the floating button/);

      await page.locator(".history-filter", { hasText: "Links" }).click();
      assert.equal(await page.locator(".history-item-title").textContent(), "List of unusual units of measurement");
      // The kind looked at stays listed when its last item goes, and leaves once
      // another part is chosen.
      await page.locator(".history-remove").click();
      assert.match(await page.locator(".history-empty").textContent(), /^No links yetWhatever is saved of this kind/);
      assert.equal(await page.locator('.history-filter[aria-pressed="true"] .history-filter-title').textContent(), "Links");
      assert.deepEqual((await filterTitles()).slice(-3), ["Images", "Links", "Text"]);
      await page.locator(".history-filter", { hasText: "All Items" }).click();
      assert.deepEqual((await filterTitles()).slice(-3), ["Funny", "Images", "Text"]);

      await page.locator("#history-search").fill("butter HAZELNUTS");
      assert.equal(await page.locator("#history-count").textContent(), "1 item");
      // A text's name is its first line, which its preview shows, so the cell does not say it again.
      assert.equal(await page.locator(".history-thumbnail.is-text").textContent(), "Brown the butter until it smells like toasted hazelnuts");
      assert.equal(await page.locator(".history-item-title").count(), 0);
      await page.locator("#history-search").fill("zebra");
      assert.match(await page.locator(".history-empty").textContent(), /^No Results for “zebra”/);
      await assertFitsWidth(page, width);
      await closePage(page);
    });

    test(`Move to Trash takes an item out of the history and its folder (${label})`, { skip }, async () => {
      const page = await openPage(width);
      await page.getByRole("button", { name: "Move Cosmic Cliffs, Carina Nebula to the Trash" }).click();
      assert.equal(await page.locator(".history-item").count(), 2);
      assert.deepEqual(await fileNames(page, "❤️ Love"), []);
      assert.equal(await page.locator("#listing-count").textContent(), "2 items");
      await closePage(page);
    });

    test(`on a system that is not Apple's the reactions are offered as icons (${label})`, { skip }, async () => {
      const page = await openPage(width, server.origin, "", { platform: "Win32" });
      const picture = page.locator("#browser-picture");
      await picture.evaluate((element) => element.scrollIntoView({ block: "center" }));
      await picture.click({ button: "right", position: { x: 30, y: 30 } });
      const menu = page.getByRole("menu", { name: "Save with reaction" });
      await menu.waitFor();
      // An icon is a drawing and has no text: the names alone are what the items say.
      assert.deepEqual(await menu.getByRole("menuitem").allTextContents(), ["Like", "Love", "Favorite", "Read Later", "Funny"]);
      assert.equal(await menu.locator('[role="menuitem"] svg').count(), 5);
      await closePage(page);
    });

    test(`a right-click on the browser's picture offers the capture bar with candidate switching and keyboard capture (${label})`, { skip }, async () => {
      const page = await openPage(width, server.origin, "", { platform: "MacIntel" });
      const picture = page.locator("#browser-picture");
      await picture.evaluate((element) => element.scrollIntoView({ block: "center" }));
      await picture.click({ button: "right", position: { x: 30, y: 30 } });
      const menu = page.getByRole("menu", { name: "Save with reaction" });
      await menu.waitFor();
      assert.equal(await menu.locator(".is-heading").textContent(), "Save image");
      assert.deepEqual(await menu.getByRole("menuitem").allTextContents(), ["👍Like", "❤️Love", "⭐️Favorite", "🔖Read Later", "😂Funny"]);
      const captureDialog = page.locator("#context-menu").getByRole("dialog", { name: "Save image with reaction" });
      await captureDialog.waitFor();
      const box = await page.locator("#context-menu").boundingBox();
      assert.ok(box.x >= 0 && box.x + box.width <= width, "the menu is cut off");
      await assertFitsWidth(page, width);

      // Saving from the native context menu saves the image.
      await menu.getByRole("menuitem", { name: "Favorite" }).click();
      assert.equal(await page.locator("#context-menu:visible").count(), 0);
      assert.match((await fileNames(page, "⭐️ Favorite"))[0], savedName("Under the Wave off Kanagawa.jpg"));

      // Opening from the button still gives keyboard control to the menu.
      await page.getByRole("button", { name: "Right-click target, or show menu" }).click();
      await menu.waitFor();
      assert.equal(await page.evaluate(() => document.activeElement.dataset.reaction), "thumbs-up", "the menu takes the keyboard");
      await page.keyboard.press("ArrowDown");
      assert.equal(await page.evaluate(() => document.activeElement.dataset.reaction), "heart");

      // Switching candidate chip from Image to Link updates both bar and menu heading and saves the link.
      await page.locator("#context-menu").getByRole("button", { name: /^Link/ }).click();
      assert.equal(await menu.locator(".is-heading").textContent(), "Save link");
      await page.locator("#context-menu .capture-bar-reaction[data-bar-reaction='bookmark']").click();
      assert.equal(await page.locator("#context-menu:visible").count(), 0);
      assert.ok(
        (await fileNames(page, "🔖 Read Later")).some((name) => savedName("The Great Wave — Art Institute of Chicago.webloc").test(name)),
        "switched Link candidate saved as .webloc",
      );

      // Switching to the arXiv paper scene and invoking keyboard capture supports [ / ] cycling and 1-9 direct save.
      await page.getByRole("button", { name: "arXiv paper" }).click();
      assert.equal(await page.locator("#browser-address").textContent(), "arxiv.org/abs/2305.07324");
      await page.getByRole("button", { name: /Try keyboard capture/ }).click();
      await page.locator("#context-menu").getByRole("dialog", { name: "Save paper with reaction" }).waitFor();
      assert.equal(await page.locator("#context-menu .capture-kbd-hint").textContent(), "[ / ] switch · 1–9 save");
      await assertFitsWidth(page, width);
      await page.keyboard.press("]");
      await page.locator("#context-menu").getByRole("dialog", { name: "Save PDF with reaction" }).waitFor();
      await page.keyboard.press("2");
      assert.equal(await page.locator("#context-menu:visible").count(), 0);
      assert.ok(
        (await fileNames(page, "❤️ Love")).some((name) => savedName("Penguin huddling- a continuum model (PDF).webloc").test(name)),
        "keyboard-cycled PDF saved under reaction 2",
      );

      // Switching to the Code block scene and saving saves a fenced code snippet as .txt.
      await page.getByRole("button", { name: "Code block" }).click();
      assert.equal(await page.locator("#browser-address").textContent(), "developer.mozilla.org/en-US/docs/Web/CSS/text-wrap");
      await page.getByRole("button", { name: /Try keyboard capture/ }).click();
      await page.locator("#context-menu").getByRole("dialog", { name: "Save code with reaction" }).waitFor();
      await page.keyboard.press("1");
      assert.equal(await page.locator("#context-menu:visible").count(), 0);
      assert.ok(
        (await fileNames(page, "👍 Like")).some((name) => savedName("```css.txt").test(name)),
        "code block saved as fenced .txt under reaction 1",
      );
      await closePage(page);
    });

    test(`reactions are renamed, redrawn, added up to nine and removed (${label})`, { skip }, async () => {
      const page = await openPage(width);
      const name = page.getByRole("textbox", { name: "Name of reaction 1" });

      await name.fill("Keep");
      assert.equal(await page.locator('.listing-folder[data-folder="thumbs-up"] span').first().textContent(), "👍 Keep");
      assert.equal(await page.locator(".reaction-cell").first().getAttribute("aria-label"), "Keep");
      assert.ok(await name.evaluate((field) => field === document.activeElement), "typing keeps its place");

      await name.fill("love");
      assert.equal(await page.locator(".editor-row").first().locator(".editor-problem").textContent(), "Love is already a reaction. Try another name.");
      assert.equal(await name.getAttribute("aria-invalid"), "true");
      await name.blur();
      assert.equal(await name.inputValue(), "Keep", "a refused name is put back");

      await page.getByRole("button", { name: "Icons", exact: true }).click();
      assert.equal(await page.locator('.reaction-cell .symbol[data-symbol-style="icons"] svg').count(), 5);
      assert.equal(await page.locator('.history-item .symbol[data-symbol-style="emoji"]').count(), 0);
      await page.getByRole("button", { name: "Emoji", exact: true }).click();
      assert.equal(await page.locator(".reaction-cell .symbol").first().textContent(), "👍");

      await page.getByRole("button", { name: "Symbol of reaction 1" }).click();
      await page.getByRole("group", { name: "Symbols for reaction 1" }).getByRole("button", { name: "rocket" }).click();
      assert.equal(await page.locator('.listing-folder[data-folder="thumbs-up"] span').first().textContent(), "🚀 Keep");
      assert.equal(await page.locator(".editor-choices").count(), 0);

      const add = page.getByRole("button", { name: "Add Reaction" });
      for (let count = 5; count < 9; count += 1) await add.click();
      assert.equal(await page.locator(".reaction-cell").count(), 9);
      assert.equal(await add.isVisible(), false, "a full button offers no tenth reaction");
      assert.equal(await page.locator("#editor-count").textContent(), "9 of 9. The button holds at most 9 reactions.");
      assert.equal(await page.getByRole("textbox", { name: "Name of reaction 9" }).inputValue(), "New Reaction 4");

      // Nine reactions still fit the window when the button is open.
      await sample(page, "A file").click();
      assert.equal(await page.locator(".reaction-cell:visible").count(), 9);
      const open = await page.locator("#reaction-button").boundingBox();
      assert.ok(open.x >= 0 && open.x + open.width <= width, `the button with nine reactions is cut off: ${JSON.stringify(open)}`);
      await page.keyboard.press("Escape");
      await assertFitsWidth(page, width);

      await page.getByRole("button", { name: "Remove reaction 2" }).click();
      assert.equal(await page.locator('.listing-folder[data-folder="heart"]').count(), 0);
      assert.equal(await page.locator(".reaction-cell").count(), 8);
      assert.equal(await page.locator("#listing-count").textContent(), "2 items", "a removed reaction takes its items with it");
      assert.equal(await page.locator("#editor-count").textContent(), "8 of 9");
      await closePage(page);
    });

    test(`the AI/MCP section is shown and Share this button builds a #set= link (${label})`, { skip }, async () => {
      const page = await openPage(width);
      const ai = page.locator("#ai");
      assert.equal(await ai.isVisible(), true);
      assert.match(await ai.textContent(), /serve-mcp/);

      const share = page.getByRole("button", { name: "Share this button" });
      await share.evaluate((element) => element.scrollIntoView({ block: "center" }));
      await share.click();
      await page.waitForFunction(() => location.hash.startsWith("#set="));
      assert.equal(await page.evaluate(() => location.hash), "#set=1.0.1.2.3.4.5");
      await page.locator("#shared-set").waitFor({ state: "visible" });
      assert.equal(await page.locator("#shared-set-heading").textContent(), "The Enthusiast");
      await assertFitsWidth(page, width);
      await closePage(page);
    });

    test(`the downloads say they are not published until they have an address (${label})`, { skip }, async () => {
      const unpublished = await openPage(width, unpublishedServer.origin);
      const unpublishedDownloads = unpublished.locator('[data-release-link="diskImageAddress"]');
      assert.equal(await unpublishedDownloads.count(), 2);
      for (const download of await unpublishedDownloads.all()) {
        assert.equal(await download.getAttribute("href"), null);
        assert.equal(await download.getAttribute("aria-disabled"), "true");
      }
      assert.equal(
        await unpublished.locator('.hero [data-release-note="diskImageAddress"]').textContent(),
        `Version ${release.version} needs macOS 14 or later. The signed build is not published yet.`,
      );
      assert.equal(await unpublished.locator('[data-release-note="extensionAddress"]').textContent(), "Chrome Web Store listing coming soon.");
      await closePage(unpublished);

      const page = await openPage(width);
      const downloads = page.locator('[data-release-link="diskImageAddress"]');
      assert.equal(await downloads.count(), 2);
      const minimumSystemLabel = release.minimumSystemVersion.replace(/\.0$/, "");
      if (release.diskImageAddress) {
        for (const download of await downloads.all()) {
          assert.equal(await download.getAttribute("href"), release.diskImageAddress);
          assert.equal(await download.getAttribute("aria-disabled"), null);
        }
        assert.equal(
          await page.locator('.hero [data-release-note="diskImageAddress"]').textContent(),
          `Version ${release.version} needs macOS ${minimumSystemLabel} or later. Signed and notarized.`,
        );
      } else {
        for (const download of await downloads.all()) {
          assert.equal(await download.getAttribute("href"), null);
          assert.equal(await download.getAttribute("aria-disabled"), "true");
        }
        assert.equal(
          await page.locator('.hero [data-release-note="diskImageAddress"]').textContent(),
          `Version ${release.version} needs macOS ${minimumSystemLabel} or later. The signed build is not published yet.`,
        );
      }
      if (release.extensionAddress) {
        assert.equal(await page.getByRole("link", { name: "Add to Chrome" }).getAttribute("href"), release.extensionAddress);
      } else {
        assert.equal(await page.locator('[data-release-note="extensionAddress"]').textContent(), "Chrome Web Store listing coming soon.");
      }
      assert.equal(await page.locator('[data-release-link="sourceAddress"]').isVisible(), true);
      assert.equal(await page.locator('[data-release-link="sourceAddress"]').getAttribute("href"), release.sourceAddress);
      await assertFitsWidth(page, width);
      await closePage(page);

      const published = await openPage(width, publishedServer.origin);
      for (const download of await published.locator('[data-release-link="diskImageAddress"]').all()) {
        assert.equal(await download.getAttribute("href"), "https://example.com/Universal-Like-Button.dmg");
        assert.equal(await download.getAttribute("aria-disabled"), null);
      }
      assert.equal(
        await published.locator('.hero [data-release-note="diskImageAddress"]').textContent(),
        "Version 1.2.0 needs macOS 14 or later. Signed and notarized.",
      );
      assert.equal(await published.getByRole("link", { name: "Add to Chrome" }).getAttribute("href"), "https://example.com/extension");
      assert.equal(await published.getByRole("link", { name: "Source" }).getAttribute("href"), "https://example.com/source");
      await assertFitsWidth(published, width);
      await closePage(published);
    });

    test(`starting setups adapt the live button, folders and history (${label})`, { skip }, async () => {
      const page = await openPage(width);
      assert.equal(await page.locator(".profile-card").count(), 7);
      assert.ok(await page.locator("#profile-detail").isHidden());

      const visualCard = page.locator('.profile-card[data-profile="visual-library"]');
      await visualCard.evaluate((element) => element.scrollIntoView({ block: "center" }));
      await visualCard.click();
      assert.equal(await visualCard.getAttribute("aria-pressed"), "true");
      assert.equal(await page.locator("#profile-detail-title").textContent(), "Visual Reference Library");
      assert.equal(await page.locator("#profile-apply-app").getAttribute("href"), "universal-like-button://profile/visual-library");
      assert.equal(await page.locator(".reaction-cell .symbol[data-symbol-style='icons'] svg").count(), 8);
      assert.equal(await page.locator(".history-grid.is-compact").count(), 1);
      await assertFitsWidth(page, width);

      const aiCard = page.locator('.profile-card[data-profile="developer-memory"]');
      await aiCard.click();
      assert.equal(await page.locator("#profile-detail-title").textContent(), "Developer & AI Memory");
      assert.equal(await page.locator("#profile-apply-app").getAttribute("href"), "universal-like-button://profile/developer-memory");
      assert.equal(await page.locator(".reaction-cell").count(), 6);
      assert.equal(await page.locator(".history-list-row").count(), 3);
      assert.ok(!(await page.locator("#profile-detail-note").isHidden()));
      await assertFitsWidth(page, width);

      const shoppingCard = page.locator('.profile-card[data-profile="shopping-wishlists"]');
      await shoppingCard.click();
      assert.equal(await page.locator("#profile-detail-title").textContent(), "Shopping & Wishlists");
      assert.equal(await page.locator("#profile-apply-app").getAttribute("href"), "universal-like-button://profile/shopping-wishlists");
      assert.equal(await page.locator(".reaction-cell .symbol[data-symbol-style='icons'] svg").count(), 8);
      assert.ok(await page.locator("#profile-detail-note").isHidden());
      await assertFitsWidth(page, width);

      await page.locator("#profile-reset").click();
      assert.ok(await page.locator("#profile-detail").isHidden());
      assert.equal(await page.locator(".reaction-cell").count(), 5);
      assert.equal(await page.locator(".history-grid").count(), 1);
      await closePage(page);
    });

    test(`a #profile= fragment loads that starting setup immediately (${label})`, { skip }, async () => {
      const page = await openPage(width, server.origin, "/#profile=research-queue");
      assert.ok(await page.locator("#shared-set").isHidden());
      assert.equal(await page.locator('.profile-card[data-profile="research-queue"]').getAttribute("aria-pressed"), "true");
      assert.equal(await page.locator("#profile-detail-title").textContent(), "Research & Reading Queue");
      assert.equal(await page.locator(".history-list-row").count(), 3);
      await assertFitsWidth(page, width);
      await closePage(page);

      const unknown = await openPage(width, server.origin, "/#profile=nonexistent");
      assert.ok(await unknown.locator("#profile-detail").isHidden());
      assert.equal(await unknown.locator(".reaction-cell").count(), 5);
      await closePage(unknown);
    });

    test(`shortcuts render as Tabler keycaps and auto-swap by visitor OS (${label})`, { skip }, async () => {
      const mac = await openPage(width, server.origin, "", { platform: "MacIntel" });
      const macCapture = mac.locator('#browser-keyboard-button kbd[data-keys="ctrl+shift+l"]');
      assert.equal(await macCapture.getAttribute("data-hydrated"), "true");
      assert.equal(await macCapture.getAttribute("data-active-keys"), "ctrl+shift+l");
      assert.equal(await macCapture.getAttribute("title"), "Control-Shift-L");
      assert.equal(await macCapture.locator(".visually-hidden").textContent(), "Control-Shift-L");
      assert.equal(await macCapture.locator("kbd.key").count(), 3);
      assert.equal(await macCapture.locator("kbd.key svg.icon").count(), 2);
      assert.equal(await macCapture.locator("kbd.key").nth(2).textContent(), "L");
      const macOption = mac.locator('#browser kbd[data-keys="opt"]');
      assert.equal(await macOption.getAttribute("title"), "Option");
      assert.equal(await macOption.locator("kbd.key svg.icon").count(), 1);
      const macDelete = mac.locator('#history kbd[data-keys="delete"]');
      assert.equal(await macDelete.getAttribute("title"), "Delete");
      assert.equal(await macDelete.locator("kbd.key svg.icon").count(), 1);
      await assertFitsWidth(mac, width);
      await closePage(mac);

      const linux = await openPage(width, server.origin, "", { platform: "Linux x86_64" });
      const linuxCapture = linux.locator('#browser-keyboard-button kbd[data-keys="ctrl+shift+l"]');
      assert.equal(await linuxCapture.getAttribute("data-hydrated"), "true");
      assert.equal(await linuxCapture.getAttribute("data-active-keys"), "alt+shift+s");
      assert.equal(await linuxCapture.getAttribute("title"), "Alt-Shift-S");
      assert.equal(await linuxCapture.locator(".visually-hidden").textContent(), "Alt-Shift-S");
      assert.equal(await linuxCapture.locator("kbd.key").count(), 3);
      assert.equal(await linuxCapture.locator("kbd.key").nth(0).textContent(), "Alt");
      assert.equal(await linuxCapture.locator("kbd.key svg.icon").count(), 1);
      assert.equal(await linuxCapture.locator("kbd.key").nth(2).textContent(), "S");
      const linuxOption = linux.locator('#browser kbd[data-keys="opt"]');
      assert.equal(await linuxOption.getAttribute("data-active-keys"), "alt");
      assert.equal(await linuxOption.getAttribute("title"), "Alt");
      assert.equal(await linuxOption.locator("kbd.key").textContent(), "Alt");
      // Mac-only desktop shortcuts remain canonical on non-Mac visitors.
      const linuxReview = linux.locator('#history kbd[data-keys="cmd+r"]');
      assert.equal(await linuxReview.getAttribute("title"), "Command-R");
      assert.equal(await linuxReview.locator("kbd.key svg.icon").count(), 1);
      await assertFitsWidth(linux, width);
      await closePage(linux);
    });
  }
}
