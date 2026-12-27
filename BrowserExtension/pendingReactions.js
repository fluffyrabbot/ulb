// SPDX-License-Identifier: MIT
// Reactions given on a site while the application could not be reached, kept until it can.
//
// One transition is kept per subject, the latest: a like and then its withdrawal leave the
// withdrawal, which is what the record should come to. They are kept in `storage.local`, so
// a browser restart loses none, for a week at most and 500 at most, the oldest going first.
// Signed Discord attachment addresses are not kept, as the application keeps none on disk:
// a like is recorded without the copies they name.

import { externalReactionSubjectURL } from "./protocol.js";

/** Local storage key holding the reactions not yet recorded. */
export const PENDING_REACTIONS_KEY = "pendingExternalReactions";

/** Alarm that sends them again. */
export const PENDING_REACTIONS_ALARM_NAME = "send-pending-external-reactions";

/** Minutes between attempts while any is kept. */
export const PENDING_REACTIONS_DELAY_IN_MINUTES = 1;

/** The most kept at once. */
export const MAXIMUM_PENDING_REACTIONS = 500;

/** How long one is kept, in milliseconds. */
export const PENDING_REACTION_LIFETIME = 7 * 24 * 60 * 60 * 1000;

/** What the person is told of a reaction kept to record later. */
export const KEPT_MESSAGE =
  "The Universal Like Button application could not be reached. This is kept, and recorded when it can be.";

const SIGNED_DISCORD_QUERY_NAMES = new Set(["ex", "is", "hm"]);

function isSignedDiscordAddress(address) {
  try {
    const url = new URL(address);
    const host = url.hostname.toLowerCase();
    const discord = ["discord.com", "discordapp.com", "discordapp.net"].some(
      (domain) => host === domain || host.endsWith(`.${domain}`),
    );
    return discord && [...url.searchParams.keys()].some((name) => SIGNED_DISCORD_QUERY_NAMES.has(name.toLowerCase()));
  } catch {
    return false;
  }
}

/** The subject a request is of, as the order of a subject's transitions is kept by. */
export function pendingSubject(request) {
  return JSON.stringify([request.externalReaction, externalReactionSubjectURL({ externalReaction: request.externalReaction, address: request.url })]);
}

/** Whether a request is one to keep when the application cannot be reached. */
export function isKeptRequest(request) {
  return request?.action === "record-external-reaction" || request?.action === "withdraw-external-reaction";
}

function current(list, now) {
  return (Array.isArray(list) ? list : [])
    .filter(
      (entry) => entry && typeof entry.subject === "string" && isKeptRequest(entry.request) &&
        typeof entry.keptAt === "number" && now - entry.keptAt <= PENDING_REACTION_LIFETIME,
    )
    .map((entry) => {
      try {
        const canonical = pendingSubject(entry.request);
        return canonical === entry.subject ? entry : { ...entry, subject: canonical };
      } catch {
        return entry;
      }
    });
}

/** `list` with `request` kept in place of any earlier one of its subject. */
export function keepPending(list, request, now) {
  const kept = { ...request };
  delete kept.requestId;
  if (Array.isArray(kept.media)) {
    kept.media = kept.media.filter((copy) => !isSignedDiscordAddress(copy?.url));
    if (kept.media.length === 0) delete kept.media;
  }
  const subject = pendingSubject(request);
  const next = current(list, now).filter((entry) => entry.subject !== subject);
  next.push({ subject, request: kept, keptAt: now });
  return next.slice(-MAXIMUM_PENDING_REACTIONS);
}

/** Those of `list` still to be sent, oldest first. */
export function duePending(list, now) {
  return current(list, now);
}

/** Whether `entry` is still kept in `list`, not yet sent and not taken over by another. */
export function isStillPending(list, entry) {
  return (Array.isArray(list) ? list : []).some((each) => each?.subject === entry.subject && each.keptAt === entry.keptAt);
}

/**
 * `list` once `entry` was sent and answered with `reply`. A reaction the application took,
 * or refused for good, is no longer kept; one it could not be reached for, or did not
 * answer in time for, is kept to send again (the application records a reaction once
 * however often it is sent). `retry` says whether to stop and try the rest later.
 */
export function settlePending(list, entry, reply, now) {
  const retry = !reply || reply.notConnected === true || reply.outcomeUnknown === true || reply.retryable === true;
  if (retry) return { list: current(list, now), retry };
  return {
    list: current(list, now).filter((each) => !(each.subject === entry.subject && each.keptAt === entry.keptAt)),
    retry,
  };
}

/** `list` without what was kept of `subject`, once a later transition of it was recorded. */
export function forgetPending(list, subject, now) {
  return current(list, now).filter((entry) => entry.subject !== subject);
}
