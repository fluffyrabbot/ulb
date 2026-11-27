// SPDX-License-Identifier: MIT
// A short-lived pooled native messaging client shared across extension requests.
// Lazily opens one `connectNative` port, multiplexes concurrent requests over it using
// per-request `requestId` correlation (with dedicated fast/media concurrency budgets so
// slow media downloads never head-of-line block control requests), closes the port after
// an idle period, and automatically retries once on a fresh port if a reused port drops
// during an idempotent request (or synchronous send failure).

const IDLE_DISCONNECT_MS = 15_000;
const MAXIMUM_IN_FLIGHT = 8;
const MAXIMUM_CONCURRENT_MEDIA = 4;

/**
 * How long the application may take to answer. A save or a recorded reaction may fetch
 * media, which the application bounds at 20 seconds a download, run side by side; every
 * other action only reads or writes the store.
 */
const ANSWER_TIME_LIMIT_MS = 20_000;
const MEDIA_ANSWER_TIME_LIMIT_MS = 60_000;
const MEDIA_ACTIONS = new Set(["save", "record-external-reaction"]);

export function answerTimeLimit(action) {
  return MEDIA_ACTIONS.has(action) ? MEDIA_ANSWER_TIME_LIMIT_MS : ANSWER_TIME_LIMIT_MS;
}

/** The failure of a request the application did not answer within its time limit. */
export class HostTimeoutError extends Error {
  constructor(action) {
    super(`The application did not answer ${action} in time.`);
    this.name = "HostTimeoutError";
  }
}

const IDEMPOTENT_ACTIONS = new Set([
  "list-reactions",
  "set-recording",
  "set-external-reaction-recorded",
  "set-counting-seen",
  "set-capture-bar-configuration",
  "set-noting-clipboard-origin",
  "withdraw-external-reaction",
]);

const HOST_ACTIONS = new Set([...IDEMPOTENT_ACTIONS, "save", "record-external-reaction", "count-seen", "note-copy"]);

export function isHostAction(action) {
  return HOST_ACTIONS.has(action);
}

function stripRequestId(reply) {
  if (!reply || typeof reply !== "object" || Array.isArray(reply)) return reply;
  if (!("requestId" in reply)) return reply;
  const cleaned = { ...reply };
  delete cleaned.requestId;
  return cleaned;
}

/** Creates a pooled multiplexed native messaging client over `api.runtime.connectNative`. */
export function createHostClient(
  api,
  hostName,
  {
    idleTimeoutMs = IDLE_DISCONNECT_MS,
    timeLimit = answerTimeLimit,
    maxInFlight = MAXIMUM_IN_FLIGHT,
    maxConcurrentMedia = MAXIMUM_CONCURRENT_MEDIA,
  } = {},
) {
  let port = null;
  let portUsed = false;
  let idleTimer = null;
  let nextRequestId = 1;
  const inFlight = new Map();
  let mediaInFlight = 0;
  const queue = [];

  function clearIdleTimer() {
    if (idleTimer !== null) {
      clearTimeout(idleTimer);
      idleTimer = null;
    }
  }

  function scheduleIdleDisconnect() {
    clearIdleTimer();
    if (!port || inFlight.size > 0 || queue.length > 0) return;
    if (!(idleTimeoutMs >= 0 && Number.isFinite(idleTimeoutMs))) return;
    idleTimer = setTimeout(() => {
      idleTimer = null;
      if (inFlight.size === 0 && queue.length === 0) closePort();
    }, idleTimeoutMs);
  }

  function closePort() {
    clearIdleTimer();
    if (!port) return;
    const current = port;
    port = null;
    portUsed = false;
    try {
      current.onMessage?.removeListener?.(onMessage);
      current.onDisconnect?.removeListener?.(onDisconnect);
      current.disconnect?.();
    } catch {
      // The browser may have already closed the port.
    }
  }

  function removeFromInFlight(requestId) {
    const entry = inFlight.get(requestId);
    if (!entry) return null;
    inFlight.delete(requestId);
    clearTimeout(entry.timer);
    if (entry.isMedia) mediaInFlight = Math.max(0, mediaInFlight - 1);
    return entry;
  }

  function takeOldestInFlight() {
    const first = inFlight.entries().next();
    if (first.done) return null;
    return removeFromInFlight(first.value[0]);
  }

  function onMessage(reply) {
    if (inFlight.size === 0) return;
    let entry = null;
    if (reply && typeof reply === "object" && !Array.isArray(reply) && typeof reply.requestId === "string") {
      entry = removeFromInFlight(reply.requestId);
      if (!entry) return; // Late reply for a timed-out or cancelled request.
    } else {
      entry = takeOldestInFlight();
      if (!entry) return;
    }
    portUsed = true;
    const cleaned = stripRequestId(reply);
    if (cleaned && !Array.isArray(cleaned) && typeof cleaned.ok === "boolean") {
      entry.resolve(cleaned);
    } else {
      entry.resolve({ ok: false, error: "The application sent no usable reply." });
    }
    pump();
  }

  function onDisconnect(disconnectedPort) {
    if (port && disconnectedPort && disconnectedPort !== port) return;
    const currentPort = port;
    const wasReused = portUsed;
    const reason =
      disconnectedPort?.error?.message ??
      currentPort?.error?.message ??
      api?.runtime?.lastError?.message ??
      "Native host has exited.";
    closePort();

    const activeEntries = [...inFlight.values()];
    inFlight.clear();
    mediaInFlight = 0;

    const retryable = [];
    for (const entry of activeEntries) {
      clearTimeout(entry.timer);
      const canRetry = wasReused && !entry.retried && IDEMPOTENT_ACTIONS.has(entry.request?.action);
      if (canRetry) {
        entry.retried = true;
        retryable.push(entry);
      } else {
        entry.reject(new Error(reason));
      }
    }

    if (!wasReused) {
      while (queue.length > 0) queue.shift().reject(new Error(reason));
      return;
    }

    if (retryable.length > 0) {
      queue.unshift(...retryable);
    }
    pump();
  }

  function openPort() {
    const next = api.runtime.connectNative(hostName);
    port = next;
    portUsed = false;
    next.onMessage.addListener(onMessage);
    next.onDisconnect.addListener(onDisconnect);
    return next;
  }

  function nextDispatchableIndex() {
    if (inFlight.size >= maxInFlight) return -1;
    for (let index = 0; index < queue.length; index += 1) {
      const candidate = queue[index];
      if (!candidate.isMedia || mediaInFlight < maxConcurrentMedia) {
        return index;
      }
    }
    return -1;
  }

  function pump() {
    while (queue.length > 0) {
      const index = nextDispatchableIndex();
      if (index < 0) break;
      clearIdleTimer();
      const [entry] = queue.splice(index, 1);
      const requestId = `r${nextRequestId++}`;
      entry.requestId = requestId;
      const wasReused = portUsed;
      try {
        const activePort = port ?? openPort();
        inFlight.set(requestId, entry);
        if (entry.isMedia) mediaInFlight += 1;
        entry.timer = setTimeout(() => {
          const timedOut = removeFromInFlight(requestId);
          if (!timedOut) return;
          if (!timedOut.isMedia || inFlight.size === 0) {
            const stranded = [...inFlight.values()];
            inFlight.clear();
            mediaInFlight = 0;
            closePort();
            for (const other of stranded) {
              clearTimeout(other.timer);
              if (IDEMPOTENT_ACTIONS.has(other.request?.action) && !other.retried) {
                other.retried = true;
                queue.unshift(other);
              } else {
                other.reject(new HostTimeoutError(other.request.action));
              }
            }
          }
          timedOut.reject(new HostTimeoutError(timedOut.request.action));
          pump();
        }, timeLimit(entry.request.action));
        activePort.postMessage({ ...entry.request, requestId });
      } catch (error) {
        removeFromInFlight(requestId);
        const stranded = [...inFlight.values()];
        inFlight.clear();
        mediaInFlight = 0;
        closePort();
        for (const other of stranded) {
          clearTimeout(other.timer);
          if (wasReused && !other.retried && IDEMPOTENT_ACTIONS.has(other.request?.action)) {
            other.retried = true;
            queue.unshift(other);
          } else {
            other.reject(error);
          }
        }
        if (wasReused && !entry.retried) {
          entry.retried = true;
          queue.unshift(entry);
          continue;
        }
        entry.reject(error);
      }
    }
    if (inFlight.size === 0 && queue.length === 0) {
      scheduleIdleDisconnect();
    }
  }

  return {
    send(request) {
      if (!isHostAction(request?.action)) return Promise.reject(new Error("Unknown native action."));
      if (typeof api?.runtime?.connectNative !== "function") {
        return withinTimeLimit(api.runtime.sendNativeMessage(hostName, request), request.action, timeLimit);
      }
      return new Promise((resolve, reject) => {
        queue.push({
          request,
          isMedia: MEDIA_ACTIONS.has(request.action),
          resolve,
          reject,
          retried: false,
          requestId: null,
          timer: null,
        });
        pump();
      });
    },
    disconnect() {
      const closedError = new Error("Native host connection closed.");
      const activeEntries = [...inFlight.values()];
      inFlight.clear();
      mediaInFlight = 0;
      closePort();
      for (const entry of activeEntries) {
        clearTimeout(entry.timer);
        entry.reject(closedError);
      }
      while (queue.length > 0) queue.shift().reject(closedError);
    },
  };
}

/** A one-off native message, failed when it is not answered within the action's time limit. */
function withinTimeLimit(answer, action, timeLimit) {
  let timer;
  const expiry = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new HostTimeoutError(action)), timeLimit(action));
  });
  return Promise.race([answer, expiry]).finally(() => clearTimeout(timer));
}

const clientsByAPI = new WeakMap();

export function sendViaHostClient(api, hostName, request) {
  if (!isHostAction(request?.action)) return Promise.reject(new Error("Unknown native action."));
  if (typeof api?.runtime?.connectNative !== "function") {
    return withinTimeLimit(api.runtime.sendNativeMessage(hostName, request), request.action, answerTimeLimit);
  }
  let record = clientsByAPI.get(api);
  if (!record || record.hostName !== hostName) {
    record?.client.disconnect();
    record = { hostName, client: createHostClient(api, hostName) };
    clientsByAPI.set(api, record);
  }
  return record.client.send(request);
}

export function disconnectHost(api) {
  if (!api || typeof api !== "object") return;
  const record = clientsByAPI.get(api);
  if (!record) return;
  clientsByAPI.delete(api);
  record.client.disconnect();
}

globalThis.universalLikeButtonDisconnectHost = () => disconnectHost(globalThis.browser ?? globalThis.chrome);
