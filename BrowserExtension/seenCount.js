// SPDX-License-Identifier: MIT
// Session-only deduplication and batching for daily seen-post and reaction-rate counts.
//
// Post URLs are hashed with 64-bit FNV-1a (`addressDigest`) before entering `storage.session`
// so plaintext browsing history is never retained in session storage, and per-day maps are
// bounded at `MAXIMUM_DAILY_KEYS`. Only aggregate numeric counts reach the native host.

import { EXTERNAL_REACTIONS, MAXIMUM_SEEN_ADDRESSES, countSeenBatchRequest, isWebAddress } from "./protocol.js";

/** Session storage key holding the current day's digests and unsent count deltas. */
export const SEEN_COUNT_KEY = "seenCount";

/** Maximum post URL length accepted for hashing. */
const MAXIMUM_ADDRESS_LENGTH = 2048;

/** Maximum distinct post digests tracked per site or reaction in a single day. */
export const MAXIMUM_DAILY_KEYS = 10_000;

const FNV_OFFSET_BASIS = 0xcbf29ce484222325n;
const FNV_PRIME = 0x100000001b3n;
const FNV_MASK = 0xffffffffffffffffn;
const utf8Encoder = new TextEncoder();

/** Deterministic 64-bit FNV-1a hex digest of `address` (16 lowercase hex digits). */
export function addressDigest(address) {
  let hash = FNV_OFFSET_BASIS;
  for (const byte of utf8Encoder.encode(address)) {
    hash = ((hash ^ BigInt(byte)) * FNV_PRIME) & FNV_MASK;
  }
  return hash.toString(16).padStart(16, "0");
}

/** Formats `date` in local calendar time as `yyyy-mm-dd`. */
export function dayOf(date) {
  const two = (number) => String(number).padStart(2, "0");
  return `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())}`;
}

/** Empty daily count state for `day`. */
export function emptySeenCount(day) {
  return { day, seen: {}, given: {}, pending: {}, inFlightUnknown: [], retryScheduled: false };
}

const SITES = new Set(EXTERNAL_REACTIONS.map((each) => each.siteIdentifier));

/** Rolls `seen` and `given` maps over when the local day changes while preserving unsent `pending` deltas. */
function onDay(state, day) {
  const kept = state && typeof state === "object" ? state : emptySeenCount(day);
  if (kept.day === day) return { ...kept, seen: { ...kept.seen }, given: { ...kept.given }, pending: { ...kept.pending } };
  return { ...kept, day, seen: {}, given: {}, pending: { ...kept.pending } };
}

function pendingOf(state, day, site) {
  const days = (state.pending[day] = { ...(state.pending[day] ?? {}) });
  days[site] = { seen: days[site]?.seen ?? 0, given: { ...(days[site]?.given ?? {}) } };
  return days[site];
}

/**
 * Records unseen post addresses on `site` for `day` by their hash digest.
 * Returns `{ state, counted }`.
 */
export function noteSeen(state, day, site, addresses) {
  const next = onDay(state, day);
  if (!SITES.has(site) || !Array.isArray(addresses)) return { state: next, counted: 0 };
  const seen = { ...(next.seen[site] ?? {}) };
  let keyCount = Object.keys(seen).length;
  let counted = 0;
  for (const address of addresses.slice(0, MAXIMUM_SEEN_ADDRESSES)) {
    if (keyCount >= MAXIMUM_DAILY_KEYS) break;
    if (!isWebAddress(address) || address.length > MAXIMUM_ADDRESS_LENGTH) continue;
    const digest = addressDigest(address);
    if (seen[digest]) continue;
    seen[digest] = true;
    keyCount += 1;
    counted += 1;
  }
  next.seen[site] = seen;
  if (counted > 0) pendingOf(next, day, site).seen += counted;
  return { state: next, counted };
}

/**
 * Records an external reaction given (`given === true`) or withdrawn (`given === false`)
 * on `day` by its post's hash digest. Returns `{ state, change }`.
 */
export function noteReaction(state, day, identifier, address, given) {
  const next = onDay(state, day);
  const reaction = EXTERNAL_REACTIONS.find((each) => each.identifier === identifier);
  if (!reaction || !isWebAddress(address) || address.length > MAXIMUM_ADDRESS_LENGTH) return { state: next, change: 0 };
  const reacted = { ...(next.given[identifier] ?? {}) };
  const digest = addressDigest(address);
  let change = 0;
  if (given && !reacted[digest]) {
    if (Object.keys(reacted).length >= MAXIMUM_DAILY_KEYS) return { state: next, change: 0 };
    reacted[digest] = true;
    change = 1;
  } else if (!given && reacted[digest]) {
    delete reacted[digest];
    change = -1;
  }
  next.given[identifier] = reacted;
  if (change !== 0) {
    const pending = pendingOf(next, day, reaction.siteIdentifier);
    pending.given[identifier] = (pending.given[identifier] ?? 0) + change;
  }
  return { state: next, change };
}

/** Whether any day/site entry has non-zero unsent deltas. */
export function hasPending(state) {
  return Object.values(state?.pending ?? {}).some((sites) =>
    Object.values(sites).some((count) => count.seen > 0 || Object.values(count.given).some((change) => change !== 0)),
  );
}

/** Pending day/site count entries in chronological order. */
export function pendingCountEntries(state) {
  const entries = [];
  for (const day of Object.keys(state?.pending ?? {}).sort()) {
    for (const [site, count] of Object.entries(state.pending[day])) {
      if (count.seen === 0 && Object.values(count.given).every((change) => change === 0)) continue;
      const given = Object.fromEntries(Object.entries(count.given).filter(([, change]) => change !== 0));
      entries.push({ day, site, seen: count.seen, given });
    }
  }
  return entries;
}

/** Single batched `count-seen` request covering all pending entries, or null when empty. */
export function pendingBatchRequest(state) {
  const entries = pendingCountEntries(state);
  return entries.length > 0 ? countSeenBatchRequest(entries) : null;
}

/**
 * Moves pending deltas to the unknown-outcome journal before dispatch. A worker restart
 * during dispatch leaves that batch quarantined. Later activity can still be sent.
 */
export function beginCountBatch(state) {
  const request = pendingBatchRequest(state);
  if (!request) return null;
  return {
    request,
    state: {
      ...state,
      pending: {},
      inFlightUnknown: [...(state.inFlightUnknown ?? []), request.counts],
    },
  };
}

/** The last journal entry belongs to the current flush, which the worker serializes. */
export function settleCountBatch(state, reply) {
  if (reply.outcomeUnknown) return { state: { ...state, retryScheduled: false }, retry: false };

  const inFlightUnknown = state.inFlightUnknown.slice(0, -1);
  if (reply.ok === true) return { state: { ...state, inFlightUnknown, retryScheduled: false }, retry: false };

  const retry = !state.retryScheduled;
  const next = { ...state, inFlightUnknown, pending: { ...state.pending }, retryScheduled: retry };
  for (const entry of state.inFlightUnknown.at(-1)) {
    const pending = pendingOf(next, entry.day, entry.site);
    pending.seen += entry.seen;
    for (const [identifier, change] of Object.entries(entry.given)) {
      pending.given[identifier] = (pending.given[identifier] ?? 0) + change;
    }
  }
  return { state: next, retry };
}
