// Pooled multiplexed connectNative host client tests: port reuse, concurrent fast/media
// lanes with requestId correlation, idle teardown, idempotent retry on reused-port drops,
// per-request timeouts, and safe failure without retry on fresh or non-idempotent requests.

import assert from "node:assert/strict";
import test from "node:test";

import { answerTimeLimit, createHostClient, disconnectHost, HostTimeoutError, sendViaHostClient } from "../BrowserExtension/hostClient.js";

function makeFakeAPI(handlers) {
  let nextPortId = 1;
  const ports = [];
  const api = {
    runtime: {
      lastError: null,
      connectNative(hostName) {
        const messageListeners = [];
        const disconnectListeners = [];
        const port = {
          id: nextPortId++,
          hostName,
          disconnectedByClient: false,
          sent: [],
          error: null,
          onMessage: {
            addListener: (fn) => messageListeners.push(fn),
            removeListener: (fn) => {
              const i = messageListeners.indexOf(fn);
              if (i >= 0) messageListeners.splice(i, 1);
            },
          },
          onDisconnect: {
            addListener: (fn) => disconnectListeners.push(fn),
            removeListener: (fn) => {
              const i = disconnectListeners.indexOf(fn);
              if (i >= 0) disconnectListeners.splice(i, 1);
            },
          },
          postMessage: (request) => {
            port.sent.push(request);
            const script = handlers[port.id - 1];
            script(port, request, {
              reply: (value) => messageListeners.forEach((fn) => fn(value)),
              drop: (message) => {
                port.error = message ? { message } : null;
                disconnectListeners.forEach((fn) => fn(port));
              },
            });
          },
          disconnect: () => {
            port.disconnectedByClient = true;
          },
        };
        ports.push(port);
        return port;
      },
    },
  };
  return { api, ports };
}

test("hostClient multiplexes fast requests past slow media requests over one port and disconnects when idle", async () => {
  const completionOrder = [];
  const { api, ports } = makeFakeAPI([
    (_port, request, { reply }) => {
      const delay = request.delay ?? 0;
      setTimeout(() => {
        completionOrder.push(request.id);
        reply({ ok: true, id: request.id, requestId: request.requestId });
      }, delay);
    },
    (_port, request, { reply }) => reply({ ok: true, id: request.id, requestId: request.requestId, reopened: true }),
  ]);

  const client = createHostClient(api, "host.example", { idleTimeoutMs: 40 });
  const slowMedia = client.send({ action: "save", id: "slow-save", delay: 40 });
  const fastList = client.send({ action: "list-reactions", id: "fast-list", delay: 0 });
  const fastSetting = client.send({ action: "set-recording", id: "fast-setting", delay: 5 });

  const results = await Promise.all([slowMedia, fastList, fastSetting]);
  assert.deepEqual(results, [
    { ok: true, id: "slow-save" },
    { ok: true, id: "fast-list" },
    { ok: true, id: "fast-setting" },
  ]);
  assert.equal(completionOrder[0], "fast-list", "fast control request completes before slow media save");
  assert.equal(completionOrder[2], "slow-save");
  assert.equal(ports.length, 1);
  assert.equal(ports[0].disconnectedByClient, false);

  await new Promise((resolve) => setTimeout(resolve, 75));
  assert.equal(ports[0].disconnectedByClient, true, "port closes after idle period");

  const fourth = await client.send({ action: "list-reactions", id: 4 });
  assert.equal(fourth.reopened, true);
  assert.equal(ports.length, 2, "lazily opens a new port after idle disconnect");
  client.disconnect();
});

test("media concurrency limit reserves immediate slots for fast actions", async () => {
  const dispatched = [];
  const pendingReplies = new Map();
  const { api } = makeFakeAPI([
    (_port, request, { reply }) => {
      dispatched.push(request.id);
      pendingReplies.set(request.id, () => reply({ ok: true, id: request.id, requestId: request.requestId }));
    },
  ]);

  const client = createHostClient(api, "host.example", { maxInFlight: 4, maxConcurrentMedia: 2 });
  const m1 = client.send({ action: "save", id: "m1" });
  const m2 = client.send({ action: "record-external-reaction", id: "m2" });
  const m3 = client.send({ action: "save", id: "m3" });
  const fast = client.send({ action: "list-reactions", id: "fast" });

  assert.deepEqual(dispatched, ["m1", "m2", "fast"], "third media save waits while fast action dispatches immediately");

  pendingReplies.get("fast")();
  assert.deepEqual(await fast, { ok: true, id: "fast" });

  pendingReplies.get("m1")();
  assert.deepEqual(await m1, { ok: true, id: "m1" });
  assert.deepEqual(dispatched, ["m1", "m2", "fast", "m3"], "queued media save starts once a media slot frees");

  pendingReplies.get("m2")();
  pendingReplies.get("m3")();
  assert.deepEqual(await Promise.all([m2, m3]), [
    { ok: true, id: "m2" },
    { ok: true, id: "m3" },
  ]);
  client.disconnect();
});

test("reused port disconnect retries idempotent requests once but does not retry save", async () => {
  const { api, ports } = makeFakeAPI([
    (_port, request, { reply, drop }) => {
      if (request.id === "drop") {
        setTimeout(() => drop("Native host has exited."), 5);
        return;
      }
      setTimeout(() => reply({ ok: true, id: request.id, requestId: request.requestId }), 5);
    },
    (_port, request, { reply }) => setTimeout(() => reply({ ok: true, retried: true, id: request.id, requestId: request.requestId }), 5),
  ]);

  const client = createHostClient(api, "host.example", { idleTimeoutMs: 500 });
  assert.equal((await client.send({ action: "list-reactions", id: "warm" })).id, "warm");

  // Idempotent action on reused port drops once, reconnects to port #2, and succeeds.
  const retried = await client.send({ action: "list-reactions", id: "drop" });
  assert.deepEqual(retried, { ok: true, retried: true, id: "drop" });
  assert.equal(ports.length, 2);

  // Use port #1 so it is marked reused, then drop a non-idempotent `save`.
  const { api: api2, ports: ports2 } = makeFakeAPI([
    (_port, request, { reply, drop }) => {
      if (request.action === "save") setTimeout(() => drop("Host crashed mid-save"), 5);
      else setTimeout(() => reply({ ok: true, requestId: request.requestId }), 5);
    },
    () => assert.fail("non-idempotent save must not auto-retry"),
  ]);
  const clientNonIdempotent = createHostClient(api2, "host.example", { idleTimeoutMs: 500 });
  await clientNonIdempotent.send({ action: "list-reactions" });
  await assert.rejects(clientNonIdempotent.send({ action: "save" }), /Host crashed mid-save/);
  assert.equal(ports2.length, 1);
  client.disconnect();
  clientNonIdempotent.disconnect();
});

test("synchronous postMessage failure on a reused port reconnects and retries even save", async () => {
  const { api, ports } = makeFakeAPI([
    (_port, request, { reply }) => {
      if (request.action === "save") throw new Error("Attempting to use a disconnected port object");
      reply({ ok: true, requestId: request.requestId });
    },
    (_port, request, { reply }) =>
      reply({ ok: true, saved: "text", onFreshPort: true, action: request.action, requestId: request.requestId }),
  ]);

  const client = createHostClient(api, "host.example", { idleTimeoutMs: 500 });
  await client.send({ action: "list-reactions" });
  const saved = await client.send({ action: "save" });
  assert.deepEqual(saved, { ok: true, saved: "text", onFreshPort: true, action: "save" });
  assert.equal(ports.length, 2);
  client.disconnect();
});

test("fresh port failure rejects immediately without retrying and fails queued requests", async () => {
  const { api, ports } = makeFakeAPI([
    (_port, _request, { drop }) => setTimeout(() => drop("Specified native messaging host not found."), 5),
    () => assert.fail("must not retry after a fresh port fails"),
  ]);

  const client = createHostClient(api, "host.example", { idleTimeoutMs: 500 });
  const p1 = client.send({ action: "list-reactions" });
  const p2 = client.send({ action: "list-reactions" });
  await assert.rejects(p1, /Specified native messaging host not found/);
  await assert.rejects(p2, /Specified native messaging host not found/);
  assert.equal(ports.length, 1);
  client.disconnect();
});

test("disconnectHost closes pooled port and rejects in-flight requests", async () => {
  const { api, ports } = makeFakeAPI([
    () => {
      // Hold open without replying.
    },
  ]);

  const inflight = sendViaHostClient(api, "host.example", { action: "list-reactions" });
  assert.equal(ports.length, 1);
  disconnectHost(api);
  assert.equal(ports[0].disconnectedByClient, true);
  await assert.rejects(inflight, /Native host connection closed/);
});

test("unknown actions never open a native port and malformed replies fail cleanly", async () => {
  const { api, ports } = makeFakeAPI([(_port, _request, { reply }) => reply([])]);
  const client = createHostClient(api, "host.example");
  await assert.rejects(client.send({ action: "constructor" }), /Unknown native action/);
  assert.equal(ports.length, 0);
  assert.deepEqual(await client.send({ action: "list-reactions" }), { ok: false, error: "The application sent no usable reply." });
  client.disconnect();
});

test("a slow media request that times out ignores late replies without breaking healthy requests on the same port", async () => {
  const repliesByRequest = new Map();
  const { api, ports } = makeFakeAPI([
    (_port, request, { reply }) => {
      repliesByRequest.set(request.id, () => reply({ ok: true, id: request.id, requestId: request.requestId }));
    },
  ]);

  const client = createHostClient(api, "host.example", {
    timeLimit: (action) => (action === "save" ? 20 : 200),
  });
  const stalledSave = client.send({ action: "save", id: "stalled" });
  const healthyList = client.send({ action: "list-reactions", id: "healthy" });

  await assert.rejects(stalledSave, HostTimeoutError);
  assert.equal(ports[0].disconnectedByClient, false, "healthy concurrent request keeps the multiplexed port open");

  // A late reply for the timed-out save is ignored and never steals the healthy request's answer.
  repliesByRequest.get("stalled")();
  repliesByRequest.get("healthy")();
  assert.deepEqual(await healthyList, { ok: true, id: "healthy" });
  client.disconnect();
});

test("a stalled non-media request closes its port and lets the next request open a fresh one", async () => {
  const { api, ports } = makeFakeAPI([
    (port, request, { reply }) => {
      port.lateReply = () => reply({ ok: true, id: request.id, requestId: request.requestId, late: true });
    },
    (_port, request, { reply }) => reply({ ok: true, id: request.id, requestId: request.requestId }),
  ]);
  const client = createHostClient(api, "host.example", { timeLimit: () => 20 });
  const unanswered = client.send({ action: "list-reactions", id: 1 });
  await assert.rejects(unanswered, HostTimeoutError);
  assert.equal(ports[0].disconnectedByClient, true);

  const next = await client.send({ action: "list-reactions", id: 2 });
  assert.deepEqual(next, { ok: true, id: 2 });
  assert.equal(ports[1].sent[0].id, 2);
  ports[0].lateReply();
  client.disconnect();
});

test("saves and recorded reactions may fetch media and so wait longer than other actions", () => {
  assert.equal(answerTimeLimit("save"), 60_000);
  assert.equal(answerTimeLimit("record-external-reaction"), 60_000);
  for (const action of ["list-reactions", "count-seen", "note-copy", "set-recording"]) assert.equal(answerTimeLimit(action), 20_000);
});
