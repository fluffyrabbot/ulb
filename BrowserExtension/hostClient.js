// SPDX-License-Identifier: MIT
// A short-lived pooled native messaging client shared across extension requests.
// Lazily opens one `connectNative` port, serializes requests FIFO over it, closes it
// after an idle period, and automatically retries once on a fresh port if a reused
// port drops during an idempotent request (or synchronous send failure). A request
// the application does not answer within its time limit fails, and its port is closed,
// since a late answer on that port would be taken for the next request's.

const IDLE_DISCONNECT_MS = 15_000;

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

/** Creates a pooled native messaging client over `api.runtime.connectNative`. */
export function createHostClient(api, hostName, { idleTimeoutMs = IDLE_DISCONNECT_MS, timeLimit = answerTimeLimit } = {}) {
  let port = null;
  let portUsed = false;
  let idleTimer = null;
  let active = null;
  const queue = [];

  function clearIdleTimer() {
    if (idleTimer !== null) {
      clearTimeout(idleTimer);
      idleTimer = null;
    }
  }

  function scheduleIdleDisconnect() {
    clearIdleTimer();
    if (!port || active || queue.length > 0) return;
    if (!(idleTimeoutMs >= 0 && Number.isFinite(idleTimeoutMs))) return;
    idleTimer = setTimeout(() => {
      idleTimer = null;
      if (!active && queue.length === 0) closePort();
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

  function onMessage(reply) {
    const current = active;
    if (!current) return;
    clearTimeout(current.timer);
    active = null;
    portUsed = true;
    if (reply && !Array.isArray(reply) && typeof reply.ok === "boolean") current.resolve(reply);
    else current.resolve({ ok: false, error: "The application sent no usable reply." });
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

    const current = active;
    active = null;
    if (current) {
      clearTimeout(current.timer);
      const canRetry = wasReused && !current.retried && IDEMPOTENT_ACTIONS.has(current.request?.action);
      if (canRetry) {
        current.retried = true;
        queue.unshift(current);
      } else {
        current.reject(new Error(reason));
        if (!wasReused) {
          while (queue.length > 0) queue.shift().reject(new Error(reason));
          return;
        }
      }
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

  function pump() {
    if (active) return;
    if (queue.length === 0) {
      scheduleIdleDisconnect();
      return;
    }
    clearIdleTimer();
    const entry = queue.shift();
    active = entry;
    const wasReused = portUsed;
    try {
      const activePort = port ?? openPort();
      entry.timer = setTimeout(() => {
        if (active !== entry) return;
        active = null;
        closePort();
        entry.reject(new HostTimeoutError(entry.request.action));
        pump();
      }, timeLimit(entry.request.action));
      activePort.postMessage(entry.request);
    } catch (error) {
      clearTimeout(entry.timer);
      active = null;
      closePort();
      if (wasReused && !entry.retried) {
        entry.retried = true;
        queue.unshift(entry);
        pump();
        return;
      }
      entry.reject(error);
      pump();
    }
  }

  return {
    send(request) {
      if (!isHostAction(request?.action)) return Promise.reject(new Error("Unknown native action."));
      if (typeof api?.runtime?.connectNative !== "function") {
        return withinTimeLimit(api.runtime.sendNativeMessage(hostName, request), request.action, timeLimit);
      }
      return new Promise((resolve, reject) => {
        queue.push({ request, resolve, reject, retried: false });
        pump();
      });
    },
    disconnect() {
      const closedError = new Error("Native host connection closed.");
      const current = active;
      active = null;
      closePort();
      if (current) {
        clearTimeout(current.timer);
        current.reject(closedError);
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
