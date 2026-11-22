// The page's reading of a set of reactions: the same sets are read and described here
// as in the application, which Tests/LikeButtonCoreTests/ReactionStyleTests.swift holds
// to the same file.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";

import { reactionRegistry } from "../docs/reactionRegistry.js";
import {
  MAXIMUM_CODE_LENGTH,
  applicationAddressOfReactionSet,
  codeOfReactionSet,
  reactionSetOfCode,
  reactionSetOfFragment,
  reactionStyle,
} from "../docs/reactionSet.js";
import { repositoryDirectory } from "./support.js";

const fixtures = JSON.parse(await readFile(path.join(repositoryDirectory, "PageTests", "reactionSets.json"), "utf8"));

test("every entry of the registry has a number of its own, an emoji, a title and a meaning", () => {
  const meanings = ["approval", "disapproval", "feeling", "purpose", "verdict", "topic", "animal", "astrology"];
  assert.ok(reactionRegistry.length > 100);
  assert.deepEqual(reactionRegistry.map(([number]) => number), reactionRegistry.map((_, index) => index + 1));
  assert.equal(new Set(reactionRegistry.map(([, emoji]) => emoji)).size, reactionRegistry.length);
  assert.equal(new Set(reactionRegistry.map(([, , title]) => title)).size, reactionRegistry.length);
  for (const [, emoji, title, meaning] of reactionRegistry) {
    assert.ok(emoji.length > 0 && title.length > 0, title);
    assert.ok(meanings.includes(meaning), `${title} means ${meaning}`);
  }
});

test("a code is read as the application reads it", () => {
  assert.ok(fixtures.sets.length >= 20);
  for (const fixture of fixtures.sets) {
    const set = reactionSetOfCode(fixture.code);
    assert.ok(set, fixture.code);
    assert.deepEqual(set.entries.map((entry) => entry.title), fixture.titles, fixture.code);
    assert.equal(set.customCount, fixture.customCount, fixture.code);
  }
});

test("a set is described as the application describes it", () => {
  for (const fixture of fixtures.sets) {
    const style = reactionStyle(reactionSetOfCode(fixture.code));
    assert.equal(style.title, fixture.style, fixture.code);
    assert.deepEqual(style.lines, fixture.lines, fixture.code);
  }
});

test("a set is offered to the application by the address the application reads", () => {
  for (const fixture of fixtures.sets) {
    const set = reactionSetOfCode(fixture.code);
    assert.equal(applicationAddressOfReactionSet(set), fixture.applicationAddress, fixture.code);
    // The code written is read back as the same set.
    assert.deepEqual(reactionSetOfCode(codeOfReactionSet(set)), set, fixture.code);
    assert.match(applicationAddressOfReactionSet(set), /^universal-like-button:\/\/set\/[0-9.]+$/);
  }
});

test("text that is no code, or is of another version, is not read", () => {
  assert.ok(fixtures.notCodes.length >= 20);
  for (const text of fixtures.notCodes) assert.equal(reactionSetOfCode(text), null, JSON.stringify(text));
  for (const value of [null, undefined, 1, ["1.0.1"]]) assert.equal(reactionSetOfCode(value), null);
  assert.equal(reactionSetOfCode(`1.0${".1".repeat(600)}`), null);
  const longest = `1.0${".1".repeat((MAXIMUM_CODE_LENGTH - 3) / 2)}`;
  assert.deepEqual(reactionSetOfCode(longest).entries.map((entry) => entry.title), ["Like"]);
});

test("a set is told by the part of an address after the hash", () => {
  assert.deepEqual(reactionSetOfFragment("#set=1.2.1.2").entries.map((entry) => entry.title), ["Like", "Love"]);
  assert.equal(reactionSetOfFragment("#set=1.2.1.2").customCount, 2);
  for (const fragment of ["", "#", "#install", "set=1.0.1", "#set=", "#set=1.0.x", "#Set=1.0.1", "?set=1.0.1"]) {
    assert.equal(reactionSetOfFragment(fragment), null, fragment);
  }
});
