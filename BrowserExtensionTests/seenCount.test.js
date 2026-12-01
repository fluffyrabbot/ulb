// The count of posts seen as the service worker keeps it while the browser runs, and
// the requests that send it: pure functions, run under Node.

import assert from "node:assert/strict";
import test from "node:test";

import { countSeenBatchRequest, isCounting, setCountingSeenRequest } from "../BrowserExtension/protocol.js";
import {
  addressDigest,
  beginCountBatch,
  dayOf,
  emptySeenCount,
  hasPending,
  noteReaction,
  noteSeen,
  pendingBatchRequest,
  pendingCountEntries,
  settleCountBatch,
} from "../BrowserExtension/seenCount.js";

const today = "2026-11-21";
const post = (number) => `https://bsky.app/profile/bsky.app/post/${number}`;

test("a day is named as on the person's clock", () => {
  assert.equal(dayOf(new Date(2026, 10, 21, 23, 59)), "2026-11-21");
  assert.equal(dayOf(new Date(2027, 0, 2, 0, 1)), "2027-01-02");
});

test("each post seen counts once a day, and the next day counts again", () => {
  let { state, counted } = noteSeen(undefined, today, "bluesky", [post(1), post(2), post(1)]);
  assert.equal(counted, 2);
  ({ state, counted } = noteSeen(state, today, "bluesky", [post(2), post(3)]));
  assert.equal(counted, 1);
  assert.deepEqual(pendingBatchRequest(state), {
    version: 2, action: "count-seen", counts: [{ day: today, site: "bluesky", seen: 3, given: {} }],
  });

  ({ state, counted } = noteSeen(state, "2026-11-22", "bluesky", [post(1)]));
  assert.equal(counted, 1);
  assert.deepEqual(Object.keys(state.seen.bluesky), [addressDigest(post(1))], "the day before is forgotten and stored as digest");
  assert.equal(JSON.stringify(state).includes("https://"), false, "no plaintext URLs are stored in session state");
  assert.deepEqual(
    pendingBatchRequest(state).counts.map((count) => [count.day, count.seen]),
    [[today, 3], ["2026-11-22", 1]],
    "what was not yet sent of the day before stays to be sent",
  );
});

test("what is not a post of a known site counts nothing", () => {
  const state = emptySeenCount(today);
  assert.equal(noteSeen(state, today, "mastodon", [post(1)]).counted, 0);
  assert.equal(noteSeen(state, today, "bluesky", ["javascript:alert(1)", "", null, `https://x.com/${"a".repeat(3000)}`]).counted, 0);
  assert.equal(noteSeen(state, today, "bluesky", "not a list").counted, 0);
  const many = Array.from({ length: 500 }, (_, index) => post(index));
  assert.equal(noteSeen(state, today, "bluesky", many).counted, 200, "one message counts at most 200");
  assert.equal(hasPending(state), false);
});

test("a reaction given counts once, and taken back the same day takes its one away", () => {
  let { state, change } = noteReaction(undefined, today, "bluesky-like", post(1), true);
  assert.equal(change, 1);
  assert.equal(noteReaction(state, today, "bluesky-like", post(1), true).change, 0, "given twice is given once");
  ({ state, change } = noteReaction(state, today, "bluesky-like", post(1), false));
  assert.equal(change, -1);
  // Taken back from a post given the reaction before the count began: nothing to take away.
  ({ state, change } = noteReaction(state, today, "bluesky-like", post(9), false));
  assert.equal(change, 0);
  ({ state } = noteReaction(state, today, "bluesky-save", post(2), true));
  ({ state } = noteReaction(state, today, "x-like", "https://x.com/a/status/1", true));
  assert.equal(noteReaction(state, today, "mastodon-favourite", post(1), true).change, 0);
  assert.deepEqual(pendingBatchRequest(state), {
    version: 2,
    action: "count-seen",
    counts: [
      { day: today, site: "bluesky", seen: 0, given: { "bluesky-save": 1 } },
      { day: today, site: "x", seen: 0, given: { "x-like": 1 } },
    ],
  });
});

test("counts confirmed sent are pending no more, and those that could not be sent stay pending", () => {
  let { state } = noteSeen(undefined, today, "reddit", ["https://www.reddit.com/r/swift/comments/1abc/"]);
  ({ state } = noteReaction(state, today, "reddit-upvote", "https://www.reddit.com/r/swift/comments/1abc/", true));
  const confirmed = settleCountBatch(beginCountBatch(state).state, { ok: true }).state;
  assert.equal(hasPending(confirmed), false);
  assert.deepEqual(pendingCountEntries(confirmed), []);
  assert.equal(pendingBatchRequest(confirmed), null);
  // Seen meanwhile, then the application could not be reached: nothing is taken away.
  ({ state } = noteSeen(state, today, "reddit", ["https://www.reddit.com/r/swift/comments/2def/"]));
  assert.deepEqual(pendingBatchRequest(state), {
    version: 2, action: "count-seen", counts: [{ day: today, site: "reddit", seen: 2, given: { "reddit-upvote": 1 } }],
  });
  // The posts seen stay known, so a post seen again is still not counted twice.
  assert.equal(noteSeen(state, today, "reddit", ["https://www.reddit.com/r/swift/comments/1abc/"]).counted, 0);
  assert.equal(noteSeen(confirmed, today, "reddit", ["https://www.reddit.com/r/swift/comments/1abc/"]).counted, 0);
});

test("acknowledging a batch retains newer seen and withdrawal deltas", () => {
  let { state } = noteSeen(undefined, today, "x", ["https://x.com/a/status/1", "https://x.com/a/status/2"]);
  ({ state } = noteReaction(state, today, "x-like", "https://x.com/a/status/1", true));
  ({ state } = beginCountBatch(state));

  // Additional activity arrives while the flush is in flight.
  ({ state } = noteSeen(state, today, "x", ["https://x.com/a/status/3"]));
  ({ state } = noteReaction(state, today, "x-like", "https://x.com/a/status/1", false));
  const after = settleCountBatch(state, { ok: true }).state;
  assert.deepEqual(pendingCountEntries(after), [{ day: today, site: "x", seen: 1, given: { "x-like": -1 } }]);
});

test("the requests name a day, a site and counts alone", () => {
  assert.deepEqual(countSeenBatchRequest([{ day: today, site: "x", seen: 4, given: { "x-like": 1, "x-bookmark": 0 } }]), {
    version: 2, action: "count-seen", counts: [{ day: today, site: "x", seen: 4, given: { "x-like": 1 } }],
  });
  assert.deepEqual(setCountingSeenRequest(true), { version: 2, action: "set-counting-seen", counting: true });
  assert.equal(isCounting(true), true);
  assert.equal(isCounting(undefined), false);
  assert.equal(isCounting("true"), false);
});

test("pendingBatchRequest packages all pending entries", () => {
  assert.equal(pendingBatchRequest(emptySeenCount(today)), null);
  let { state } = noteSeen(undefined, today, "x", ["https://x.com/a/status/1", "https://x.com/a/status/2"]);
  ({ state } = noteReaction(state, today, "x-like", "https://x.com/a/status/1", true));
  ({ state } = noteSeen(state, "2026-11-22", "bluesky", [post(1)]));

  const entries = pendingCountEntries(state);
  assert.deepEqual(entries, [
    { day: today, site: "x", seen: 2, given: { "x-like": 1 } },
    { day: "2026-11-22", site: "bluesky", seen: 1, given: {} },
  ]);
  assert.deepEqual(pendingBatchRequest(state), countSeenBatchRequest(entries));

});

test("an explicit failure merges deltas back into pending and permits one recovery", () => {
  let { state } = noteReaction(undefined, today, "x-like", "https://x.com/a/status/1", true);
  const first = beginCountBatch(state);
  ({ state } = noteReaction(first.state, today, "x-like", "https://x.com/a/status/1", false));
  ({ state } = noteSeen(state, today, "x", ["https://x.com/a/status/2"]));
  const failed = settleCountBatch(state, { ok: false });
  assert.deepEqual(pendingCountEntries(failed.state), [{ day: today, site: "x", seen: 1, given: {} }]);
  assert.deepEqual(failed.state.inFlightUnknown, []);
  assert.equal(failed.retry, true);
  const retried = settleCountBatch(beginCountBatch(failed.state).state, { ok: false });
  assert.deepEqual(pendingCountEntries(retried.state), pendingCountEntries(failed.state));
  assert.equal(retried.retry, false);
});

test("a persisted unknown outcome survives rollover and is excluded from later batches", () => {
  let { state } = noteSeen(undefined, today, "bluesky", [post(1)]);
  const first = beginCountBatch(state);
  assert.deepEqual(first.state.inFlightUnknown, [first.request.counts]);
  assert.equal(hasPending(first.state), false);
  ({ state } = noteSeen(first.state, "2026-11-22", "bluesky", [post(2)]));
  const next = beginCountBatch(state);
  assert.deepEqual(next.request.counts, [{ day: "2026-11-22", site: "bluesky", seen: 1, given: {} }]);
  const confirmed = settleCountBatch(next.state, { ok: true });
  assert.deepEqual(confirmed.state.inFlightUnknown, [first.request.counts]);
});
