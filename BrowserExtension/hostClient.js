// SPDX-License-Identifier: MIT
// Shared admission and deadlines for pooled ports and one-shot native messages.

import { REQUEST_DEFINITION } from "./requestDefinition.js";

const IDLE_DISCONNECT_MS = 15_000;
const MAXIMUM_IN_FLIGHT = 8;
const MAXIMUM_CONCURRENT_MEDIA = 4;

/** The actions whose definition in the application says `property`. */
function actionsWhere(property) {
  return new Set(Object.entries(REQUEST_DEFINITION.actions).filter(([, action]) => action[property]).map(([name]) => name));
}

/**
 * How long the application may take to answer. An action that may fetch media, which the
 * application bounds at 20 seconds a download, run side by side, may take longer; every
 * other action only reads or writes the store.
 */
const ANSWER_TIME_LIMIT_MS = 20_000;
const MEDIA_ANSWER_TIME_LIMIT_MS = 60_000;
const MEDIA_ACTIONS = actionsWhere("fetchesMedia");

export function answerTimeLimit(action) {
  return MEDIA_ACTIONS.has(action) ? MEDIA_ANSWER_TIME_LIMIT_MS : ANSWER_TIME_LIMIT_MS;
}

/** The failure of a request the application did not answer within its time limit. */
export class HostTimeoutError extends Error {
  constructor(action, outcomeUnknown = true) {
    super(`The application did not answer ${action} in time.`);
    this.name = "HostTimeoutError";
    this.outcomeUnknown = outcomeUnknown;
  }
}

/** The actions the application performs the same way twice, so a lost answer may be asked again. */
const IDEMPOTENT_ACTIONS = actionsWhere("idempotent");

export function isHostAction(action) {
  return typeof action === "string" && Object.hasOwn(REQUEST_DEFINITION.actions, action);
}

function stripRequestId(reply) {
  if (!reply || typeof reply !== "object" || Array.isArray(reply)) return reply;
  if (!("requestId" in reply)) return reply;
  const cleaned = { ...reply };
  delete cleaned.requestId;
  return cleaned;
}

export const UNUSABLE_HOST_REPLY = "The application sent no usable reply.";

function usableReply(reply) {
  return reply && !Array.isArray(reply) && typeof reply.ok === "boolean"
    ? stripRequestId(reply)
    : { ok: false, error: UNUSABLE_HOST_REPLY };
}

function createPortTransport(runtime, hostName, idleTimeoutMs, pump) {
  const ports = new Set();
  let current = null;
  let nextRequestId = 1;

  function close(connection) {
    if (current === connection) current = null;
    ports.delete(connection);
    clearTimeout(connection.idleTimer);
    const { port, onMessage, onDisconnect } = connection;
    port.onMessage.removeListener(onMessage);
    port.onDisconnect.removeListener(onDisconnect);
    port.disconnect();
  }

  function closeWhenIdle(connection) {
    if (connection.pending.size > 0) return;
    if (current !== connection || connection.lostReply) close(connection);
    else if (idleTimeoutMs >= 0 && Number.isFinite(idleTimeoutMs)) {
      connection.idleTimer = setTimeout(() => close(connection), idleTimeoutMs);
    }
  }

  function lostConnection(connection, error, unsent) {
    const { pending, used } = connection;
    const failQueue = !used && current === connection && !unsent;
    close(connection);
    const failures = [...pending.values()].map((complete) => ({
      complete,
      outcome: { error, retry: used && (complete === unsent ? "unsent" : "idempotent"), failQueue },
    }));
    pending.clear();
    // Settle all requests from this port before the coordinator dispatches again.
    failures.forEach(({ complete, outcome }) => complete(outcome, false));
    pump();
  }

  function open() {
    const port = runtime.connectNative(hostName);
    const pending = new Map();
    const connection = {
      port, pending, used: false, idleTimer: null, multiplexed: false, lostReply: false, onMessage, onDisconnect,
    };

    function onMessage(reply) {
      const hasId = reply && typeof reply === "object" && "requestId" in reply;
      // An ID-less frame could belong to any request in an overlapping batch,
      // including a timed-out request whose answer may still arrive later.
      const singleFlight = pending.size === 1 && !connection.multiplexed && !connection.lostReply;
      const id = hasId ? reply.requestId : singleFlight ? pending.keys().next().value : null;
      const complete = pending.get(id);
      if (!complete) return;
      pending.delete(id);
      connection.used = true;
      if (pending.size === 0) connection.multiplexed = false;
      closeWhenIdle(connection);
      complete({ reply: usableReply(reply) });
    }

    function onDisconnect(disconnectedPort) {
      const reason = disconnectedPort?.error?.message ?? port.error?.message ??
        runtime.lastError?.message ?? "Native host has exited.";
      lostConnection(connection, new Error(reason));
    }

    port.onMessage.addListener(onMessage);
    port.onDisconnect.addListener(onDisconnect);
    ports.add(connection);
    current = connection;
    return connection;
  }

  return {
    dispatch(request, complete) {
      const connection = current ?? open();
      clearTimeout(connection.idleTimer);
      const id = `r${nextRequestId++}`;
      connection.pending.set(id, complete);
      if (connection.pending.size > 1) connection.multiplexed = true;
      try {
        connection.port.postMessage({ ...request, requestId: id });
      } catch (error) {
        lostConnection(connection, error, complete);
      }
      return (isMedia) => {
        connection.pending.delete(id);
        connection.lostReply = true;
        if (current === connection && (!isMedia || connection.pending.size === 0)) current = null;
        closeWhenIdle(connection);
      };
    },
    disconnect() {
      for (const connection of ports) close(connection);
    },
  };
}

function createOneShotTransport(sendNativeMessage) {
  return {
    dispatch(request, complete) {
      Promise.resolve(sendNativeMessage(request)).then(
        (reply) => complete({ reply: usableReply(reply) }),
        (error) => complete({ error }),
      );
      // One-shot calls cannot be cancelled. Keep their admission slots until they settle.
      return null;
    },
    disconnect() {},
  };
}

/** Coordinates request admission, deadlines, and retries for either native transport. */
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
  const runtime = api.runtime;
  // Safari routes messages to the containing app extension, whose request context completes once.
  const isSafari = runtime.getURL?.("/")?.startsWith("safari-web-extension:");
  const transport = isSafari
    ? createOneShotTransport((request) => runtime.sendNativeMessage(request))
    : typeof runtime.connectNative === "function"
      ? createPortTransport(runtime, hostName, idleTimeoutMs, pump)
      : createOneShotTransport((request) => runtime.sendNativeMessage(hostName, request));
  const active = new Set();
  const queue = [];
  let mediaInFlight = 0;
  let pumping = false;

  function release(entry) {
    active.delete(entry);
    if (entry.isMedia) mediaInFlight--;
    entry.expireTransport = null;
  }

  function reject(entry, error) {
    clearTimeout(entry.timer);
    entry.reject(error);
  }

  function rejectQueue(error) {
    for (const entry of queue.splice(0)) reject(entry, error);
  }

  function expire(entry) {
    entry.expired = true;
    if (active.has(entry)) {
      if (entry.expireTransport) {
        entry.expireTransport(entry.isMedia);
        release(entry);
      }
    } else {
      const index = queue.indexOf(entry);
      if (index >= 0) queue.splice(index, 1);
    }
    entry.reject(new HostTimeoutError(entry.request.action, entry.attempted === true));
    pump();
  }

  function start(entry) {
    entry.attempted = true;
    active.add(entry);
    if (entry.isMedia) mediaInFlight++;
    function complete(outcome, dispatchNext = true) {
      if (active.has(entry)) {
        release(entry);
        if (!entry.expired) {
          const { error, reply, retry, failQueue } = outcome;
          if (failQueue) rejectQueue(error);
          if (retry && !entry.retried && (retry === "unsent" || IDEMPOTENT_ACTIONS.has(entry.request.action))) {
            entry.retried = true;
            queue.unshift(entry);
          } else if ("error" in outcome) {
            reject(entry, error);
          } else {
            clearTimeout(entry.timer);
            entry.resolve(reply);
          }
        }
      }
      if (dispatchNext) pump();
    }

    try {
      const expireTransport = transport.dispatch(entry.request, complete);
      if (active.has(entry)) entry.expireTransport = expireTransport;
    } catch (error) {
      complete({ error });
    }
  }

  function pump() {
    if (pumping) return;
    pumping = true;
    try {
      while (active.size < maxInFlight) {
        const index = queue.findIndex((entry) => !entry.isMedia || mediaInFlight < maxConcurrentMedia);
        if (index < 0) break;
        const [entry] = queue.splice(index, 1);
        start(entry);
      }
    } finally {
      pumping = false;
    }
  }

  return {
    send(request) {
      if (!isHostAction(request?.action)) return Promise.reject(new Error("Unknown native action."));
      return new Promise((resolve, reject) => {
        const entry = { request, isMedia: MEDIA_ACTIONS.has(request.action), resolve, reject };
        entry.timer = setTimeout(() => expire(entry), timeLimit(request.action));
        queue.push(entry);
        pump();
      });
    },
    disconnect() {
      const error = new Error("Native host connection closed.");
      transport.disconnect();
      for (const entry of active) {
        release(entry);
        reject(entry, error);
      }
      rejectQueue(error);
    },
  };
}

const clientsByAPI = new WeakMap();

export function sendViaHostClient(api, hostName, request) {
  if (!isHostAction(request?.action)) return Promise.reject(new Error("Unknown native action."));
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
