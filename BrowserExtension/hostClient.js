// SPDX-License-Identifier: MIT
// A short-lived pooled native messaging client shared across extension requests.
// Lazily opens one `connectNative` port, serializes requests FIFO over it, closes it
// after an idle period, and automatically retries once on a fresh port if a reused
// port drops during an idempotent request (or synchronous send failure).

const IDLE_DISCONNECT_MS = 15_000;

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
export function createHostClient(api, hostName, { idleTimeoutMs = IDLE_DISCONNECT_MS } = {}) {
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
      activePort.postMessage(entry.request);
    } catch (error) {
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
        return api.runtime.sendNativeMessage(hostName, request);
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
      if (current) current.reject(closedError);
      while (queue.length > 0) queue.shift().reject(closedError);
    },
  };
}

const clientsByAPI = new WeakMap();

export function sendViaHostClient(api, hostName, request) {
  if (!isHostAction(request?.action)) return Promise.reject(new Error("Unknown native action."));
  if (typeof api?.runtime?.connectNative !== "function") {
    return api.runtime.sendNativeMessage(hostName, request);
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
