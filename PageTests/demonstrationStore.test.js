// The page's copy of the store: names, classification and reactions follow the
// application's rules.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";

import {
  DemonstrationStore,
  KINDS,
  MAXIMUM_ITEM_TITLE_LENGTH,
  MAXIMUM_REACTION_COUNT,
  MAXIMUM_REACTION_TITLE_LENGTH,
  STANDARD_REACTIONS,
  SYMBOL_CHOICES,
  TINT_COLORS,
  captureFromTransfer,
  datePrefix,
  emptyNotice,
  extensionFor,
  fileNameSafe,
  folderName,
  freeName,
  kindsShown,
  originShownUnder,
  reactionProblem,
  siteOf,
  titleOf,
  titleShownUnder,
} from "../docs/demonstrationStore.js";
import { saveExamples } from "../docs/ui/demonstrationExamples.js";
import { archiveProfiles } from "../docs/archiveProfiles.js";

const storeRules = JSON.parse(await readFile(path.join(import.meta.dirname, "..", "TestSupport", "storeRules.json"), "utf8"));

const afternoon = new Date(2026, 10, 19, 14, 2, 30);

test("a folder is named by its reaction's emoji and title", () => {
  assert.equal(folderName(STANDARD_REACTIONS[1]), "❤️ Love");
  assert.equal(folderName({ emoji: null, title: "Plain" }), "Plain");
});

test("a file name starts with the minute it was saved, in local time", () => {
  assert.equal(datePrefix(afternoon), "2026-11-19 14.02");
  assert.equal(datePrefix(new Date(2027, 0, 5, 9, 7)), "2027-01-05 09.07");
});

test("a title is made fit for a file name", () => {
  assert.equal(fileNameSafe("  NASA on X: \"Launch\" / live  "), "NASA on X- 'Launch' - live");
  assert.equal(fileNameSafe("a\\b|c"), "a-b-c");
  assert.equal(fileNameSafe("Why? <b>Because</b> *"), "Why bBecause-b");
  assert.equal(fileNameSafe("To be continued..."), "To be continued...", "a title may end with a dot");
  assert.equal(fileNameSafe("x".repeat(79) + "  more"), "x".repeat(79), "but never with a space");
  assert.equal(fileNameSafe("Cafe\u0301"), "Caf\u00e9", "a name is in the composed Unicode form");
  assert.equal(fileNameSafe("...hidden"), "hidden");
  assert.equal(fileNameSafe("one\n\ttwo   three"), "one two three");
  assert.equal([...fileNameSafe("x".repeat(200))].length, 80);
});

test("a capture is titled by what it is called, or failing that what it is", () => {
  assert.equal(titleOf({ kind: "images", title: "Lighthouse at dusk", fileName: "lighthouse.svg" }), "Lighthouse at dusk");
  assert.equal(titleOf({ kind: "images", fileName: "IMG_0042.jpeg" }), "IMG_0042");
  assert.equal(titleOf({ kind: "images" }), "Image");
  assert.equal(titleOf({ kind: "links", address: "https://tabler.io/icons" }), "tabler.io");
  assert.equal(titleOf({ kind: "links", title: "Tabler Icons", address: "https://tabler.io/icons" }), "Tabler Icons");
  assert.equal(titleOf({ kind: "text", text: "\nFirst line.\nSecond line." }), "First line.");
  assert.equal(titleOf({ kind: "text", text: "   " }), "Text");
  assert.equal(titleOf({ kind: "files", fileName: "Packing list.pdf" }), "Packing list");
});

test("a cell of the history says nothing its preview already does", () => {
  const store = new DemonstrationStore();
  const saved = (capture) => store.save("thumbs-up", capture, afternoon);
  // A text's name is its first line and an untitled link's is its host: the preview shows both.
  assert.equal(titleShownUnder(saved({ kind: "text", text: "First line.\nSecond line." })), null);
  assert.equal(titleShownUnder(saved({ kind: "links", address: "https://Tabler.io/icons" })), null);
  assert.equal(titleShownUnder(saved({ kind: "links", title: "Tabler Icons", address: "https://tabler.io/icons" })), "Tabler Icons");
  assert.equal(titleShownUnder(saved({ kind: "images", fileName: "IMG_0042.jpeg" })), "IMG_0042");
  assert.equal(titleShownUnder(saved({ kind: "files", fileName: "Packing list.pdf" })), "Packing list");

  assert.equal(siteOf("https://WWW.Example.com/a"), "example.com");
  assert.equal(siteOf("not an address"), null);
  assert.equal(siteOf(null), null);
  // A link dragged from a page comes from its own site, which its preview names.
  assert.equal(originShownUnder(saved({ kind: "links", address: "https://www.example.com/a", source: "example.com" })), null);
  assert.equal(originShownUnder(saved({ kind: "links", address: "https://tabler.io/icons", source: "Safari" })), "Safari");
  assert.equal(originShownUnder(saved({ kind: "images", fileName: "a.png", source: "example.com" })), "example.com");
  assert.equal(originShownUnder(saved({ kind: "text", text: "words" })), null);
});

test("a link is a .webloc, text a .txt, and a file keeps its extension", () => {
  assert.equal(extensionFor({ kind: "links", address: "https://example.com" }), "webloc");
  assert.equal(extensionFor({ kind: "text", text: "words" }), "txt");
  assert.equal(extensionFor({ kind: "images", fileName: "Photo.JPEG" }), "jpeg");
  assert.equal(extensionFor({ kind: "files", fileName: "Makefile" }), "");
});

test("a save takes the first free name and never another file's", () => {
  assert.equal(freeName([], "a", "txt"), "a.txt");
  assert.equal(freeName(["a.txt"], "a", "txt"), "a 2.txt");
  assert.equal(freeName(["a.txt", "A 2.TXT"], "a", "txt"), "a 3.txt");
  assert.equal(freeName(["a"], "a", ""), "a 2");
  assert.equal(freeName([], "To be continued. . ", ""), "To be continued", "a whole name ends with no dot or space");
  assert.equal(freeName([], "To be continued...", "txt"), "To be continued....txt");

  const store = new DemonstrationStore();
  const capture = { kind: "text", text: "Twice." };
  const first = store.save("heart", capture, afternoon);
  const second = store.save("heart", capture, afternoon);
  const elsewhere = store.save("star", capture, afternoon);
  assert.equal(first.fileName, "2026-11-19 14.02 Twice..txt");
  assert.equal(second.fileName, "2026-11-19 14.02 Twice. 2.txt");
  assert.equal(elsewhere.fileName, "2026-11-19 14.02 Twice..txt");
  assert.deepEqual(store.items.map((item) => item.id), [elsewhere.id, second.id, first.id], "the newest item is first");
  assert.equal(store.save("no-such-reaction", capture, afternoon), null);
});

test("a drop from outside is a file, then a web address, then text", () => {
  assert.deepEqual(captureFromTransfer({ files: [{ name: "Holiday.png", type: "image/png" }], text: "ignored" }), {
    kind: "images",
    fileName: "Holiday.png",
    source: "Your Mac",
  });
  assert.equal(captureFromTransfer({ files: [{ name: "clip.mp4", type: "video/mp4" }] }).kind, "videos");
  assert.equal(captureFromTransfer({ files: [{ name: "notes.pdf", type: "application/pdf" }] }).kind, "files");
  assert.deepEqual(captureFromTransfer({ addresses: "# a comment\r\nhttps://example.com/a\r\n", text: "https://example.com/a" }), {
    kind: "links",
    address: "https://example.com/a",
    source: "example.com",
  });
  assert.equal(captureFromTransfer({ text: " https://example.com/b " }).kind, "links");
  assert.deepEqual(captureFromTransfer({ text: "  Some words.  " }), { kind: "text", text: "Some words." });
  assert.equal(captureFromTransfer({ addresses: "file:///etc/passwd" }), null, "only web addresses are links");
  assert.equal(captureFromTransfer({ addresses: "javascript:alert(1)", text: "" }), null);
  assert.equal(captureFromTransfer({}), null);
});

test("a reaction's name is refused in the application's words", () => {
  const reactions = STANDARD_REACTIONS;
  assert.equal(reactionProblem("  ", reactions), "A reaction needs a name.");
  assert.equal(reactionProblem("x".repeat(41), reactions), "Use at most 40 characters.");
  const forbidden = 'A name cannot start or end with a dot, or contain / \\ : * ? " < > |.';
  for (const title of [".hidden", "etc.", "a/b", "a\\b", "a:b", "a*b", "why?", 'so "called"', "a<b", "a>b", "a|b", "bell\u0007"]) {
    assert.equal(reactionProblem(title, reactions), forbidden, title);
  }
  const cafe = [...reactions, { id: "cafe", title: "Caf\u00e9" }];
  assert.equal(reactionProblem("CAFE\u0301", cafe), "Caf\u00e9 is already a reaction. Try another name.");
  assert.equal(reactionProblem("love", reactions), "Love is already a reaction. Try another name.");
  assert.equal(reactionProblem("love", reactions, "heart"), null, "a reaction's own name is no duplicate");
  assert.equal(reactionProblem("Recipes", reactions), null);
});

test("reactions are added up to nine, renamed, given a symbol and removed", () => {
  const store = new DemonstrationStore();
  let announcements = 0;
  store.subscribe(() => (announcements += 1));

  const added = store.addReaction();
  assert.equal(added.title, "New Reaction");
  assert.equal(store.addReaction().title, "New Reaction 2");
  while (store.reactions.length < MAXIMUM_REACTION_COUNT) store.addReaction();
  assert.equal(store.addReaction(), null, "the button holds at most nine");
  assert.equal(store.reactions.length, 9);

  assert.equal(store.renameReaction(added.id, "Funny"), "Funny is already a reaction. Try another name.");
  assert.equal(store.reaction(added.id).title, "New Reaction", "a refused name changes nothing");
  assert.equal(store.renameReaction(added.id, " Recipes "), null);
  assert.equal(folderName(store.reaction(added.id)), "🙂 Recipes");

  store.setSymbol(added.id, SYMBOL_CHOICES.find((choice) => choice.emoji === "🍕"));
  assert.equal(folderName(store.reaction(added.id)), "🍕 Recipes");
  assert.equal(store.reaction(added.id).icon.name, "pizza");

  store.save(added.id, { kind: "text", text: "Dough." }, afternoon);
  store.save("heart", { kind: "text", text: "Kept." }, afternoon);
  store.removeReaction(added.id);
  assert.equal(store.reaction(added.id), null);
  assert.deepEqual(store.items.map((item) => item.title), ["Kept."], "a removed reaction takes its items with it");
  assert.ok(announcements > 0);

  while (store.reactions.length > 1) store.removeReaction(store.reactions[0].id);
  store.removeReaction(store.reactions[0].id);
  assert.equal(store.reactions.length, 1, "the last reaction stays");
});

test("the history finds items by reaction, by kind and by every word searched", () => {
  const store = new DemonstrationStore();
  store.save("heart", { kind: "images", title: "Mountains at dawn", fileName: "mountains.svg", source: "Safari" }, afternoon);
  store.save("bookmark", { kind: "links", title: "Tabler Icons", address: "https://tabler.io/icons" }, afternoon);
  store.save("heart", { kind: "text", text: "A sentence worth keeping." }, afternoon);
  const titles = (query) => store.itemsMatching(query).map((item) => item.title);

  assert.equal(titles().length, 3);
  assert.deepEqual(titles({ reactionId: "heart" }), ["A sentence worth keeping.", "Mountains at dawn"]);
  assert.deepEqual(titles({ kind: "links" }), ["Tabler Icons"]);
  assert.deepEqual(titles({ text: "TABLER io" }), ["Tabler Icons"], "the address is searched, in any case");
  assert.deepEqual(titles({ text: "sentence mountains" }), [], "every word must be found in one item");
  assert.deepEqual(titles({ text: "safari" }), ["Mountains at dawn"]);
  assert.deepEqual(titles({ reactionId: "heart", text: "worth" }), ["A sentence worth keeping."]);
  assert.deepEqual(KINDS.map((kind) => kind.title), ["Images", "Videos", "Links", "Text", "Other Files"]);
});

test("switching profiles preserves custom reactions and populated folders in their original order", () => {
  const store = new DemonstrationStore();
  const custom = store.addReaction();
  store.renameReaction("laugh", "Comedy");
  const saved = store.save("heart", { kind: "text", text: "Keep in Love." }, afternoon);
  const customItem = store.save(custom.id, { kind: "text", text: "Keep in the custom folder." }, afternoon);
  const visual = archiveProfiles.find((profile) => profile.id === "visual-library");
  const developer = archiveProfiles.find((profile) => profile.id === "developer-memory");
  store.applyProfile(visual);
  const inspiration = store.save("inspiration", { kind: "text", text: "Keep from the previous profile." }, afternoon);
  store.applyProfile(developer);

  assert.deepEqual(store.reactions.map(({ id }) => id), [
    ...developer.reactions.map(({ id }) => id), "inspiration", "heart", "laugh", custom.id,
  ]);
  assert.equal(store.reaction("star"), null);
  assert.equal(store.reaction("laugh").title, "Comedy");
  assert.equal(store.reaction(custom.id), custom);
  assert.deepEqual(store.itemsOf("heart"), [saved]);
  assert.deepEqual(store.itemsOf(custom.id), [customItem]);
  assert.deepEqual(store.itemsOf("inspiration"), [inspiration]);
});

test("a profile reuses a custom reaction by title and leaves a full button at capacity", () => {
  const store = new DemonstrationStore();
  const custom = store.addReaction();
  store.renameReaction(custom.id, "REFERENCE");
  for (const reaction of STANDARD_REACTIONS) store.save(reaction.id, { kind: "text", text: "Keep." }, afternoon);
  while (store.reactions.length < MAXIMUM_REACTION_COUNT) store.addReaction();

  store.applyProfile(archiveProfiles.find((profile) => profile.id === "developer-memory"));
  assert.equal(store.reactions.length, MAXIMUM_REACTION_COUNT);
  assert.equal(store.reactions[0], custom);
  assert.equal(store.reactions[1].id, "bookmark");
  assert.equal(store.reaction("code"), null);
});

test("the sidebar lists the kinds there is an item of, and the one being looked at", () => {
  const store = new DemonstrationStore();
  const ids = (chosenKind) => kindsShown(store.items, chosenKind).map((kind) => kind.id);
  assert.deepEqual(ids(), [], "with nothing saved there is no kind to list");
  assert.deepEqual(ids("videos"), ["videos"]);

  store.save("heart", { kind: "text", text: "A sentence worth keeping." }, afternoon);
  const picture = store.save("heart", { kind: "images", title: "Mountains at dawn", fileName: "mountains.svg" }, afternoon);
  assert.deepEqual(ids(), ["images", "text"], "in the history's order, not the order saved in");
  assert.deepEqual(ids("links"), ["images", "links", "text"]);

  // The kind looked at stays when its last item is gone; any other leaves.
  store.remove(picture.id);
  assert.deepEqual(ids("images"), ["images", "text"]);
  assert.deepEqual(ids(), ["text"]);
});

test("an empty part of the history is named in the application's words", () => {
  const store = new DemonstrationStore();
  assert.deepEqual(emptyNotice(), {
    title: "Nothing here yet",
    description: "Drag an image, a link, a file or text onto the floating button, or put a file into a reaction's folder.",
  });
  assert.deepEqual(emptyNotice({ reaction: store.reaction("laugh") }), {
    title: "Nothing under Funny yet",
    description: "Drag an image, a link, a file or text onto Funny on the floating button, or put a file into its folder.",
  });
  // By the name it has now, not the one it began with.
  store.renameReaction("laugh", "Comedy");
  assert.equal(emptyNotice({ reaction: store.reaction("laugh") }).title, "Nothing under Comedy yet");

  assert.deepEqual(
    KINDS.map((kind) => emptyNotice({ kind: kind.id }).title),
    ["No images yet", "No videos yet", "No links yet", "No text yet", "No other files yet"],
  );
  assert.equal(emptyNotice({ kind: "videos" }).description, "Whatever is saved of this kind is listed here, under any reaction.");
  // A reaction that is gone, or a kind there never was, has nothing to be named by.
  assert.equal(emptyNotice({ reaction: store.reaction("applause") ?? null, kind: "sounds" }).title, "Nothing here yet");
});

test("the demonstration store keeps the rules the application's store keeps", () => {
  assert.equal(MAXIMUM_REACTION_COUNT, storeRules.limits.maximumReactionCount);
  assert.equal(MAXIMUM_REACTION_TITLE_LENGTH, storeRules.limits.maximumReactionTitleLength);
  assert.equal(MAXIMUM_ITEM_TITLE_LENGTH, storeRules.limits.maximumItemTitleLength);
  assert.deepEqual(TINT_COLORS, storeRules.tintColors);
  assert.deepEqual(STANDARD_REACTIONS, storeRules.standardReactions);

  for (const { input, expected } of storeRules.fileNameSafeCases) {
    assert.equal(fileNameSafe(input), expected, `fileNameSafe(${JSON.stringify(input)})`);
  }
  for (const { existing, stem, extension, expected } of storeRules.freeNameCases) {
    assert.equal(freeName(existing, stem, extension), expected, `freeName(${stem}.${extension})`);
  }
  for (const { title, emoji, excluding, expected } of storeRules.reactionProblemCases) {
    assert.equal(reactionProblem(title, STANDARD_REACTIONS, excluding, emoji), expected, `reactionProblem(${JSON.stringify(title)})`);
  }

  const store = new DemonstrationStore();
  assert.deepEqual(emptyNotice(), storeRules.emptyNotices.all);
  assert.deepEqual(emptyNotice({ reaction: store.reaction(storeRules.emptyNotices.reaction.reactionId) }), {
    title: storeRules.emptyNotices.reaction.title,
    description: storeRules.emptyNotices.reaction.description,
  });
  assert.equal(KINDS.length, storeRules.emptyNotices.kinds.length);
  for (let index = 0; index < KINDS.length; index += 1) {
    const kindSpec = storeRules.emptyNotices.kinds[index];
    assert.equal(KINDS[index].id, kindSpec.id);
    assert.equal(KINDS[index].title, kindSpec.title);
    assert.deepEqual(emptyNotice({ kind: kindSpec.id }), {
      title: kindSpec.emptyTitle,
      description: kindSpec.description,
    });
  }
});

test("saveExamples keeps all initial items in the current local day across midnight", () => {
  for (const [hour, minute, expectExact] of [
    [0, 0, false],
    [0, 5, false],
    [0, 25, false],
    [0, 47, true],
    [14, 0, true],
  ]) {
    const store = new DemonstrationStore();
    const now = new Date(2026, 10, 28, hour, minute, 0);
    saveExamples(store, now);
    assert.equal(store.items.length, 3);
    const oldestFirstDates = store.items.map((item) => item.date).reverse();
    for (const date of oldestFirstDates) {
      assert.equal(date.getFullYear(), now.getFullYear());
      assert.equal(date.getMonth(), now.getMonth());
      assert.equal(date.getDate(), now.getDate());
      assert.ok(date.getTime() <= now.getTime());
    }
    assert.ok(oldestFirstDates[0].getTime() <= oldestFirstDates[1].getTime());
    assert.ok(oldestFirstDates[1].getTime() <= oldestFirstDates[2].getTime());
    if (expectExact) {
      assert.deepEqual(
        oldestFirstDates.map((date) => Math.round((now.getTime() - date.getTime()) / 60000)),
        [47, 21, 6],
      );
    }
  }
});
