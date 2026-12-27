// Reactions given while the application could not be reached, kept until it can: pure
// functions, run under Node.

import assert from "node:assert/strict";
import test from "node:test";

import { externalReactionRequest } from "../BrowserExtension/protocol.js";
import {
  MAXIMUM_PENDING_REACTIONS,
  PENDING_REACTION_LIFETIME,
  duePending,
  forgetPending,
  isKeptRequest,
  isStillPending,
  keepPending,
  pendingSubject,
  settlePending,
} from "../BrowserExtension/pendingReactions.js";

const tab = { url: "https://bsky.app/", title: "Home" };
const post = (number) => `https://bsky.app/profile/alice.bsky.social/post/3k${number}`;
const like = (number, given = true, media = []) =>
  externalReactionRequest(tab, { externalReaction: "bluesky-like", address: post(number), given }, media);
const start = 1_800_000_000_000;

test("a like and then its withdrawal leave the withdrawal, for the record to come to", () => {
  let list = keepPending(undefined, like(1), start);
  list = keepPending(list, like(2), start + 1);
  list = keepPending(list, like(1, false), start + 2);
  const due = duePending(list, start + 3);
  assert.deepEqual(due.map((entry) => [entry.request.url, entry.request.action]), [
    [post(2), "record-external-reaction"],
    [post(1), "withdraw-external-reaction"],
  ]);
});

test("one post is one subject, whatever its address carries after it", () => {
  assert.equal(pendingSubject(like(1)), pendingSubject({ ...like(1), url: `${post(1)}?ref=share` }));
  assert.notEqual(pendingSubject(like(1)), pendingSubject(like(2)));
});

test("only likes and their withdrawals are kept", () => {
  assert.equal(isKeptRequest(like(1)), true);
  assert.equal(isKeptRequest(like(1, false)), true);
  assert.equal(isKeptRequest({ action: "save" }), false);
  assert.equal(isKeptRequest({ action: "count-seen" }), false);
});

test("what the application took or refused for good is no longer kept; what it could not be reached for is", () => {
  const list = keepPending(keepPending(undefined, like(1), start), like(2), start + 1);
  const [first, second] = duePending(list, start + 2);

  const unreachable = settlePending(list, first, { ok: false, notConnected: true }, start + 3);
  assert.equal(unreachable.retry, true);
  assert.equal(unreachable.list.length, 2);

  const unanswered = settlePending(list, first, { ok: false, outcomeUnknown: true }, start + 3);
  assert.equal(unanswered.retry, true);
  assert.equal(unanswered.list.length, 2);

  const taken = settlePending(list, first, { ok: true, saved: "post" }, start + 3);
  assert.equal(taken.retry, false);
  assert.deepEqual(taken.list.map((entry) => entry.request.url), [post(2)]);

  const refused = settlePending(taken.list, second, { ok: false, error: "The record of that reaction is turned off." }, start + 3);
  assert.equal(refused.retry, false);
  assert.deepEqual(refused.list, []);

  // Transient host refusals (e.g. store moving, host busy, volume offline) keep the reaction queued.
  const transient = settlePending(taken.list, second, { ok: false, retryable: true, error: "The browser host is busy." }, start + 3);
  assert.equal(transient.retry, true);
  assert.equal(transient.list.length, 1);

  // Bluesky handle and DID URLs for the same rkey share one canonical pending subject.
  const bskyHandle = {
    action: "record-external-reaction",
    externalReaction: "bluesky-like",
    url: "https://bsky.app/profile/alice.bsky.social/post/3kabcdef123",
  };
  const bskyDID = {
    action: "withdraw-external-reaction",
    externalReaction: "bluesky-like",
    url: "https://bsky.app/profile/did:plc:xyz123/post/3kabcdef123",
  };
  assert.equal(pendingSubject(bskyHandle), pendingSubject(bskyDID));
  const keptBsky = keepPending([], bskyHandle, start);
  assert.deepEqual(forgetPending(keptBsky, pendingSubject(bskyDID), start + 1), []);
});

test("one taken over by a later transition of its subject is not sent", () => {
  const list = keepPending(undefined, like(1), start);
  const [kept] = duePending(list, start);
  const later = keepPending(list, like(1, false), start + 5);
  assert.equal(isStillPending(later, kept), false);
  assert.equal(isStillPending(list, kept), true);
  assert.deepEqual(forgetPending(later, pendingSubject(like(1)), start + 6), []);
});

test("one is kept for a week, and 500 at most, the oldest going first", () => {
  const list = keepPending(undefined, like(1), start);
  assert.equal(duePending(list, start + PENDING_REACTION_LIFETIME).length, 1);
  assert.equal(duePending(list, start + PENDING_REACTION_LIFETIME + 1).length, 0);

  let many = [];
  for (let number = 0; number < MAXIMUM_PENDING_REACTIONS + 5; number += 1) {
    many = keepPending(many, like(number), start + number);
  }
  assert.equal(many.length, MAXIMUM_PENDING_REACTIONS);
  assert.equal(many[0].request.url, post(5));
});

test("a signed Discord attachment address is not kept, and no request identifier is", () => {
  const signed = "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/a.png?ex=1&is=2&hm=3";
  const durable = "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/b.png";
  const request = {
    ...externalReactionRequest(
      { url: "https://discord.com/channels/1/2" },
      { externalReaction: "discord-save", address: "https://discord.com/channels/123456789012345678/123456789012345678/123456789012345678", given: true },
      [{ kind: "image", url: signed }, { kind: "image", url: durable }],
    ),
    requestId: "abc",
  };
  const [kept] = keepPending(undefined, request, start);
  assert.deepEqual(kept.request.media, [{ kind: "image", url: durable }]);
  assert.equal("requestId" in kept.request, false);

  const [bare] = keepPending(undefined, { ...request, media: [{ kind: "image", url: signed }] }, start);
  assert.equal("media" in bare.request, false);
});

test("a damaged list is read as an empty one", () => {
  assert.deepEqual(duePending("not a list", start), []);
  assert.deepEqual(duePending([null, { subject: 1 }, { subject: "x", request: { action: "save" }, keptAt: start }], start), []);
});
