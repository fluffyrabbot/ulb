// A stand-in for the application, for the tests of reactions given on sites: it takes
// the place of the native messaging host in the extension's service worker, keeps what
// it is asked, and answers as the application does.

import {
  CAPTURE_BAR_DEFAULTS,
  DEFAULT_DISCORD_SAVE_EMOJI,
  DISCORD_INCLUDE_DMS_SETTING_KEY,
  DISCORD_SAVE_EMOJI_SETTING_KEY,
  EXTERNAL_REACTIONS,
  EXTERNAL_REACTIONS_SETTING_KEY,
  RETRY_ALARM_NAME,
} from "../BrowserExtension/protocol.js";
import { installMockNativeTransport, waitFor } from "./support.js";

/** Every external reaction the extension knows, in the order the application lists them. */
export const EVERY_EXTERNAL_REACTION = EXTERNAL_REACTIONS.map((each) => each.identifier).sort();

/**
 * Replaces the application, in a service worker, with a stand-in that keeps every
 * request but those for its reactions, and keeps the checks of sites apart. `recorded` is what its setting has it record:
 * everything (of `everything`), nothing, or the external reactions listed. Its replies
 * say how the setting stands, as the application's do, and it refuses a reaction it
 * does not record. `heard` is what the browser last heard of the setting, which is
 * the same unless given.
 */
export async function standIn(
  worker,
  {
    recorded = true,
    heard = recorded,
    everything = EVERY_EXTERNAL_REACTION,
    discordSaveEmoji = DEFAULT_DISCORD_SAVE_EMOJI,
    discordIncludeDirectMessages = false,
  } = {},
) {
  const listOf = (setting) => (setting === true ? everything : setting === false ? [] : setting);
  await worker.evaluate(
    async ({
      key,
      discordEmojiKey,
      discordDMsKey,
      retryAlarm,
      recorded,
      heard,
      everything,
      captureBar,
      discordSaveEmoji,
      discordIncludeDirectMessages,
    }) => {
      await chrome.alarms.clear(retryAlarm);
      await chrome.storage.session.remove("siteChecksSent");
      globalThis.requests = [];
      globalThis.siteChecks = [];
      globalThis.listed ??= 0;
      globalThis.universalLikeButtonTestHostHandler = async (request) => {
        const common = {
          state: {
            revision: "first",
            recordedExternalReactions: recorded,
            recordsExternalReactions: true,
            includedExternalReactions: everything,
            countsPostsSeen: false,
            captureBar,
            discordSaveEmoji,
            discordIncludeDirectMessages,
          },
        };
        if (request.action === "list-reactions") {
          globalThis.listed += 1;
          return { ok: true, reactions: [{ id: "heart", title: "Love", emoji: "❤️" }], ...common };
        }
        if (request.action === "note-site-check") {
          globalThis.siteChecks.push(request);
          return { ok: true, ...common, state: { ...common.state, sitesNotFound: [] } };
        }
        globalThis.requests.push(request);
        if (!recorded.includes(request.externalReaction)) {
          return { ok: false, error: "The record of that reaction is turned off in the application.", ...common };
        }
        const hasImage = Array.isArray(request.media) && request.media.some((item) => item.kind === "image");
        if (request.action === "record-external-reaction") return { ok: true, saved: hasImage ? "image" : "link", ...common };
        return { ok: true, removed: 1, ...common };
      };
      await chrome.storage.local.set({
        [key]: Object.fromEntries(everything.map((each) => [each, heard.includes(each)])),
        [discordEmojiKey]: discordSaveEmoji,
        [discordDMsKey]: discordIncludeDirectMessages,
      });
    },
    {
      key: EXTERNAL_REACTIONS_SETTING_KEY,
      discordEmojiKey: DISCORD_SAVE_EMOJI_SETTING_KEY,
      discordDMsKey: DISCORD_INCLUDE_DMS_SETTING_KEY,
      retryAlarm: RETRY_ALARM_NAME,
      recorded: listOf(recorded),
      heard: listOf(heard),
      everything,
      captureBar: CAPTURE_BAR_DEFAULTS,
      discordSaveEmoji,
      discordIncludeDirectMessages,
    },
  );
  await installMockNativeTransport(worker);
}

/** What the browser last heard the application records of an external reaction. */
export const heardOf = (worker, identifier) =>
  worker.evaluate(async ({ key, identifier }) => (await chrome.storage.local.get(key))[key]?.[identifier], {
    key: EXTERNAL_REACTIONS_SETTING_KEY,
    identifier,
  });

/** The requests the stand-in was sent, but those for its reactions. */
export const requestsTo = (worker) => worker.evaluate(() => globalThis.requests);

/** The checks of sites the stand-in was sent, as `[site, found]`. */
export const siteChecksTo = (worker) =>
  worker.evaluate(() => globalThis.siteChecks.map((request) => [request.site, request.found]));

/** How many times the stand-in was asked for its reactions, which is how a page asks what is recorded. */
export const timesListed = (worker) => worker.evaluate(() => globalThis.listed ?? 0);

/**
 * Opens a page, and waits until the stand-in is asked what is recorded, as a page has
 * it asked on opening: what a test does to the stand-in next comes after that answer.
 */
export async function openWatchedPage(context, worker, address) {
  const earlier = await timesListed(worker);
  const page = await context.newPage();
  await page.goto(address);
  await waitFor(async () => (await timesListed(worker)) > earlier, "the page has the application asked what is recorded");
  await worker.evaluate(() => new Promise((resolve) => setTimeout(resolve, 25)));
  return page;
}

/** Waits past the time a page's script takes to read a control again, and then some. */
export const settle = (milliseconds = 1700) => new Promise((resolve) => setTimeout(resolve, milliseconds));
