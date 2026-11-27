// SPDX-License-Identifier: MIT
// What the service worker needs to save an image or video from X (formerly Twitter).
// X covers each image with a link and plays each video from a `blob:` address that only
// its own page can read, so the browser's context menu offers nothing to save there.
// The pointer capture bar (`captureDetectors.js` + `captureBar.js`) describes the media
// under the pointer instead, and the functions here turn that description into an address
// the application can fetch.
// Everything here is a pure function, or takes the fetch it needs, so it runs under Node.

import { isWebAddress, CAPTURE_BAR_REACTIONS_MESSAGE_TYPE, CAPTURE_BAR_SAVE_MESSAGE_TYPE } from "./protocol.js";

export { CAPTURE_BAR_REACTIONS_MESSAGE_TYPE, CAPTURE_BAR_SAVE_MESSAGE_TYPE };

/** The hosts X serves its images and videos from. */
const MEDIA_HOSTS = new Set(["pbs.twimg.com", "video.twimg.com"]);

/** The service X's embedded posts are drawn from, which answers without a sign-in. */
const SYNDICATION_ADDRESS = "https://cdn.syndication.twimg.com/tweet-result";

/** The hosts X's own pages are served from. */
const PAGE_HOSTS = new Set(["x.com", "twitter.com", "mobile.x.com", "mobile.twitter.com"]);

/** Whether an address is a page of X, whose reaction bar describes media as X draws it. */
export function isXPageAddress(address) {
  if (!isWebAddress(address)) return false;
  try {
    const url = new URL(address);
    return url.protocol === "https:" && PAGE_HOSTS.has(url.hostname);
  } catch {
    return false;
  }
}

/** Whether an address is an https address on one of X's media hosts. */
export function isXMediaAddress(address) {
  if (!isWebAddress(address)) return false;
  try {
    const url = new URL(address);
    return url.protocol === "https:" && MEDIA_HOSTS.has(url.hostname);
  } catch {
    return false;
  }
}

/**
 * The address of an image at the size it was posted. X names the size in the query
 * (`name=small`, `name=large`) and may serve WebP to a browser that accepts it; `orig`
 * is the posted file, and JPEG is what X stores a photo as.
 */
export function originalImageAddress(address) {
  if (!isXMediaAddress(address)) return null;
  const url = new URL(address);
  if (url.hostname !== "pbs.twimg.com" || !url.pathname.startsWith("/media/")) return url.href;
  if (url.searchParams.has("name")) url.searchParams.set("name", "orig");
  else if (!/:[a-z]+$/.test(url.pathname)) url.searchParams.set("name", "orig");
  else url.pathname = url.pathname.replace(/:[a-z]+$/, ":orig");
  if (url.searchParams.get("format") === "webp") url.searchParams.set("format", "jpg");
  return url.href;
}

/** Whether a string is the identifier of a post: a decimal number. */
export function isPostIdentifier(value) {
  return typeof value === "string" && /^\d{1,25}$/.test(value);
}

/**
 * Builds the `cdn.syndication.twimg.com` URL for `postIdentifier`.
 * Uses IEEE-754 `Number` arithmetic intentionally to match X's own embed widget token derivation.
 */
export function syndicationAddress(postIdentifier) {
  const token = ((Number(postIdentifier) / 1e15) * Math.PI).toString(36).replace(/(0+|\.)/g, "");
  const url = new URL(SYNDICATION_ADDRESS);
  url.searchParams.set("id", postIdentifier);
  url.searchParams.set("lang", "en");
  url.searchParams.set("token", token);
  return url.href;
}

/** An address with its query and fragment removed, for comparing the files two addresses name. */
function withoutQuery(address) {
  try {
    const url = new URL(address);
    return `${url.origin}${url.pathname}`;
  } catch {
    return null;
  }
}

/**
 * The largest video file the application accepts, in bytes, as the host names it
 * (`maximumVideoSize`). A larger file is not saved at all.
 */
export const MAXIMUM_VIDEO_SIZE = 250 * 1024 * 1024;

/**
 * The size a video file is estimated at, in bytes: its bitrate over the video's length,
 * or null when the record gives no length. X names a file's bitrate as the most it
 * streams at, so the file is smaller than this, by a factor of two to four for a talk.
 */
function estimatedSize(file, durationMilliseconds) {
  if (!Number.isFinite(durationMilliseconds) || durationMilliseconds <= 0) return null;
  return ((file.bitrate ?? 0) * durationMilliseconds) / 8000;
}

/**
 * The address of the best MP4 file of the video in a post record whose still image is
 * `posterAddress`, or null. The record's videos are its own and those of the post it
 * quotes. Without a still image to match, a record with exactly one video gives that one.
 * Of a video's files, the best is the one with the highest bitrate whose estimated size
 * is within `MAXIMUM_VIDEO_SIZE`, so that a long video is saved at a lower quality rather
 * than not at all; when none is, the one with the lowest bitrate, and when the record
 * gives no length, the one with the highest.
 */
export function videoAddressFromPost(post, posterAddress) {
  const boundedArray = value => Array.isArray(value) ? value.slice(0, 64) : [];
  const media = [...boundedArray(post?.mediaDetails), ...boundedArray(post?.quoted_tweet?.mediaDetails)];
  const videos = media.filter((item) => item?.type === "video" || item?.type === "animated_gif");
  const poster = posterAddress ? withoutQuery(posterAddress) : null;
  const video =
    (poster && videos.find((item) => withoutQuery(item.media_url_https) === poster)) ??
    (videos.length === 1 ? videos[0] : null);
  const files = boundedArray(video?.video_info?.variants).filter(
    (variant) => variant?.content_type === "video/mp4" && isXMediaAddress(variant.url) &&
      (variant.bitrate === undefined || (Number.isFinite(variant.bitrate) && variant.bitrate >= 0)),
  );
  if (files.length === 0) return null;
  const byBitrate = [...files].sort((one, other) => (other.bitrate ?? 0) - (one.bitrate ?? 0));
  const duration = video.video_info.duration_millis;
  const fitting = byBitrate.find((file) => (estimatedSize(file, duration) ?? 0) <= MAXIMUM_VIDEO_SIZE);
  return (fitting ?? byBitrate.at(-1)).url;
}

export const VIDEO_NOT_FOUND_REPLY = {
  ok: false,
  error: "X did not say where this video's file is, so nothing was saved.",
};

export const NOT_X_MEDIA_REPLY = {
  ok: false,
  error: "That is not an image or video from X, so nothing was saved.",
};

/**
 * The address to save for media the reaction bar describes: `{ address }`, or
 * `{ failure }` holding the reply to show. `fetchPost` takes a post identifier and
 * returns its record from the embedding service, or null.
 *
 * An image is described by its `address`. A video by its `source`, which is its own
 * file only for an animated GIF, its `poster` (still image) and the `post` it is in.
 */
export async function resolveMediaAddress(media, fetchPost) {
  if (media?.kind === "image") {
    if (!isXMediaAddress(media.address)) return { failure: NOT_X_MEDIA_REPLY };
    return { address: originalImageAddress(media.address) };
  }
  if (media?.kind !== "video") return { failure: NOT_X_MEDIA_REPLY };
  if (isXMediaAddress(media.source)) return { address: media.source };
  if (!isPostIdentifier(media.post)) return { failure: VIDEO_NOT_FOUND_REPLY };
  const address = videoAddressFromPost(await fetchPost(media.post), media.poster);
  return address ? { address } : { failure: VIDEO_NOT_FOUND_REPLY };
}
