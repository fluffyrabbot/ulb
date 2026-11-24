// What the service worker keeps of the count of posts seen, while the browser runs:
// which posts were seen today and which were given each external reaction, so that
// each counts once a day, and the counts not yet sent to the application. Everything
// here is a pure function of that state, so it runs unchanged under Node for tests.
//
// The addresses are kept only to tell a post seen again from one seen for the first
// time. They stay in the browser's memory for the session (`storage.session`), go
// when the day does or the browser closes, and are never sent: the application is
// sent counts alone.

import { EXTERNAL_REACTIONS, MAXIMUM_SEEN_ADDRESSES, countSeenBatchRequest, countSeenRequest, isWebAddress } from "./protocol.js";

/** Where the state is kept while the browser runs. */
export const SEEN_COUNT_KEY = "seenCount";

/** The longest address of a post kept, in characters. */
const MAXIMUM_ADDRESS_LENGTH = 2048;

/** A day on the person's clock, as `yyyy-mm-dd`. */
export function dayOf(date) {
  const two = (number) => String(number).padStart(2, "0");
  return `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())}`;
}

/** The state before anything was counted. */
export function emptySeenCount(day) {
  return { day, seen: {}, given: {}, pending: {} };
}

/** The sites a count may be of: those external reactions are given on. */
const SITES = new Set(EXTERNAL_REACTIONS.map((each) => each.siteIdentifier));

/** The state as it stands on `day`: the posts seen and reacted to are forgotten when the day changes; counts not yet sent stay. */
function onDay(state, day) {
  const kept = state && typeof state === "object" ? state : emptySeenCount(day);
  if (kept.day === day) return { ...kept, seen: { ...kept.seen }, given: { ...kept.given }, pending: { ...kept.pending } };
  return { ...emptySeenCount(day), pending: { ...(kept.pending ?? {}) } };
}

/** The pending count of a site on a day, made where there was none. */
function pendingOf(state, day, site) {
  const days = (state.pending[day] = { ...(state.pending[day] ?? {}) });
  days[site] = { seen: days[site]?.seen ?? 0, given: { ...(days[site]?.given ?? {}) } };
  return days[site];
}

/**
 * Notes posts seen on a site: each not yet seen today adds one to the site's count.
 * Returns the state after, and how many were counted.
 */
export function noteSeen(state, day, site, addresses) {
  const next = onDay(state, day);
  if (!SITES.has(site) || !Array.isArray(addresses)) return { state: next, counted: 0 };
  const seen = { ...(next.seen[site] ?? {}) };
  let counted = 0;
  for (const address of addresses.slice(0, MAXIMUM_SEEN_ADDRESSES)) {
    if (!isWebAddress(address) || address.length > MAXIMUM_ADDRESS_LENGTH || seen[address]) continue;
    seen[address] = true;
    counted += 1;
  }
  next.seen[site] = seen;
  if (counted > 0) pendingOf(next, day, site).seen += counted;
  return { state: next, counted };
}

/**
 * Notes an external reaction given to a post or taken back: given, it adds one to the
 * count unless it was already given today; taken back, it takes away the one it added
 * today, and nothing for one given before the count began. Returns the state after,
 * and the change.
 */
export function noteReaction(state, day, identifier, address, given) {
  const next = onDay(state, day);
  const reaction = EXTERNAL_REACTIONS.find((each) => each.identifier === identifier);
  if (!reaction || !isWebAddress(address) || address.length > MAXIMUM_ADDRESS_LENGTH) return { state: next, change: 0 };
  const reacted = { ...(next.given[identifier] ?? {}) };
  let change = 0;
  if (given && !reacted[address]) {
    reacted[address] = true;
    change = 1;
  } else if (!given && reacted[address]) {
    delete reacted[address];
    change = -1;
  }
  next.given[identifier] = reacted;
  if (change !== 0) {
    const pending = pendingOf(next, day, reaction.siteIdentifier);
    pending.given[identifier] = (pending.given[identifier] ?? 0) + change;
  }
  return { state: next, change };
}

/** Whether anything is counted that was not yet sent. */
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

/** A single batched `count-seen` request covering every pending entry, or null if empty. */
export function pendingBatchRequest(state) {
  const entries = pendingCountEntries(state);
  return entries.length > 0 ? countSeenBatchRequest(entries) : null;
}

/** The requests that send every count not yet sent, one for each day and site, in order. */
export function pendingRequests(state) {
  return pendingCountEntries(state).map((entry) => countSeenRequest(entry.day, entry.site, entry.seen, entry.given));
}

/** The state with nothing pending, once the counts were taken to be sent. */
export function withoutPending(state) {
  return { ...state, pending: {} };
}

/** The state with the counts of requests confirmed sent subtracted from pending. */
export function withoutSent(state, requests) {
  const entries = requests.flatMap((request) => request.counts ?? [request]);
  const pending = { ...(state?.pending ?? {}) };
  for (const request of entries) {
    const daySites = pending[request.day];
    const current = daySites?.[request.site];
    if (!current) continue;
    const seen = Math.max(0, (current.seen ?? 0) - (request.seen ?? 0));
    const given = { ...(current.given ?? {}) };
    for (const [identifier, change] of Object.entries(request.given ?? {})) {
      const remaining = (given[identifier] ?? 0) - change;
      if (remaining === 0) delete given[identifier];
      else given[identifier] = remaining;
    }
    const nextDays = { ...daySites };
    if (seen === 0 && Object.keys(given).length === 0) delete nextDays[request.site];
    else nextDays[request.site] = { seen, given };
    if (Object.keys(nextDays).length === 0) delete pending[request.day];
    else pending[request.day] = nextDays;
  }
  return { ...state, pending };
}

/** The state with the counts of requests that could not be sent pending again, to be sent later. */
export function withUnsent(state, requests) {
  const entries = requests.flatMap((request) => request.counts ?? [request]);
  const next = { ...state, pending: { ...state.pending } };
  for (const request of entries) {
    const pending = pendingOf(next, request.day, request.site);
    pending.seen += request.seen;
    for (const [identifier, change] of Object.entries(request.given ?? {})) {
      pending.given[identifier] = (pending.given[identifier] ?? 0) + change;
    }
  }
  return next;
}
