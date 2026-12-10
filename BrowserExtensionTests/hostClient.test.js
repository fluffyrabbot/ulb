// SPDX-License-Identifier: MIT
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

// A client that held the fast requests behind the save would wait for ever: the timeout fails it.
test("hostClient multiplexes fast requests past slow media requests over one port and disconnects when idle", { timeout: 5_000 }, async () => {
  const completionOrder = [];
  let releaseSlowSave = null;
  const { api, ports } = makeFakeAPI([
    (_port, request, { reply }) => {
      const answer = () => {
        completionOrder.push(request.id);
        reply({ ok: true, id: request.id, requestId: request.requestId });
      };
      // The save is answered only once the test lets it, so the fast requests are
      // answered past it however long the machine takes.
      if (request.action === "save") releaseSlowSave = answer;
      else setTimeout(answer, request.delay ?? 0);
    },
    (_port, request, { reply }) => reply({ ok: true, id: request.id, requestId: request.requestId, reopened: true }),
  ]);

  const client = createHostClient(api, "host.example", { idleTimeoutMs: 40 });
  const slowMedia = client.send({ action: "save", id: "slow-save" });
  const fastList = client.send({ action: "list-reactions", id: "fast-list", delay: 0 });
  const fastSetting = client.send({ action: "set-recording", id: "fast-setting", delay: 5 });

  assert.deepEqual(await Promise.all([fastList, fastSetting]), [
    { ok: true, id: "fast-list" },
    { ok: true, id: "fast-setting" },
  ], "fast control requests complete while the media save is still pending");
  assert.equal(typeof releaseSlowSave, "function", "the save was sent first, on the same port");
  releaseSlowSave();
  assert.deepEqual(await slowMedia, { ok: true, id: "slow-save" });
  assert.deepEqual(completionOrder, ["fast-list", "fast-setting", "slow-save"]);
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

test("a fast timeout retires its port while a concurrent save completes on its own deadline", async (context) => {
  const pending = new Map();
  const { api, ports } = makeFakeAPI([
    (_port, request, { reply }) => pending.set(request.id, (id = request.requestId) => reply({ ok: true, id: request.id, requestId: id })),
    (_port, request, { reply }) => reply({ ok: true, id: request.id, requestId: request.requestId }),
  ]);
  const client = createHostClient(api, "host.example", { timeLimit: (action) => action === "save" ? 1000 : 20 });
  context.after(() => client.disconnect());
  const save = client.send({ action: "save", id: "save" });
  const list = client.send({ action: "list-reactions", id: "stalled" });
  await assert.rejects(list, HostTimeoutError);
  assert.equal(ports[0].disconnectedByClient, false);
  assert.deepEqual(await client.send({ action: "list-reactions", id: "fresh" }), { ok: true, id: "fresh" });
  assert.equal(ports.length, 2);
  pending.get("stalled")();
  pending.get("save")();
  assert.deepEqual(await save, { ok: true, id: "save" });
  assert.equal(ports[0].disconnectedByClient, true);
});

test("Safari sends a one-shot message to the containing extension even when native ports are available", async () => {
  const request = { action: "list-reactions", version: 2 };
  const api = { runtime: {
    getURL: () => "safari-web-extension://extension/",
    connectNative: () => assert.fail("Safari should use one-shot messaging"),
    sendNativeMessage: async (...args) => {
      assert.deepEqual(args, [request]);
      return { ok: true };
    },
  } };

  assert.deepEqual(await createHostClient(api, "host.example").send(request), { ok: true });
});

test("the shared one-shot client bounds concurrent media and admits fast work past that queue", async (context) => {
  const pending = new Map();
  const api = {
    runtime: {
      sendNativeMessage(_host, request) {
        const answer = Promise.withResolvers();
        pending.set(request.id, answer.resolve);
        return answer.promise;
      },
    },
  };
  context.after(() => disconnectHost(api));
  const send = (action, id) => sendViaHostClient(api, "host.example", { action, id });
  const media = Array.from({ length: 5 }, (_, index) => send(index % 2 ? "save" : "record-external-reaction", index));
  const list = send("list-reactions", "fast");
  assert.deepEqual([...pending.keys()], [0, 1, 2, 3, "fast"]);
  pending.get("fast")({ ok: true });
  await list;
  assert.equal(pending.has(4), false);
  pending.get(1)({ ok: true });
  await media[1];
  assert.equal(pending.has(4), true);
  for (const resolve of pending.values()) resolve({ ok: true });
  await Promise.all(media);
});

test("an uncorrelated multiplexed reply cannot answer either request", async (context) => {
  const pending = new Map();
  const { api } = makeFakeAPI([
    (_port, request, { reply }) => pending.set(request.id, { request, reply }),
  ]);
  const client = createHostClient(api, "host.example");
  context.after(() => client.disconnect());
  const first = client.send({ action: "save", id: "save" });
  const second = client.send({ action: "list-reactions", id: "list" });
  pending.get("list").reply({ ok: true, id: "ambiguous" });
  for (const id of ["list", "save"]) {
    const { request, reply } = pending.get(id);
    reply({ ok: true, id, requestId: request.requestId });
    if (id === "list") reply({ ok: true, id: "ambiguous after overlap" });
  }
  assert.deepEqual(await Promise.all([first, second]), [{ ok: true, id: "save" }, { ok: true, id: "list" }]);

  const single = client.send({ action: "list-reactions", id: "single" });
  pending.get("single").reply({ ok: true, id: "legacy single-flight" });
  assert.deepEqual(await single, { ok: true, id: "legacy single-flight" });
});

test("a timed-out one-shot call keeps its slot until the native call settles", async (context) => {
  const held = Promise.withResolvers();
  const sent = [];
  const client = createHostClient({
    runtime: {
      sendNativeMessage(_host, request) {
        sent.push(request.id);
        return request.id === "held" ? held.promise : Promise.resolve({ ok: true });
      },
    },
  }, "host.example", { maxConcurrentMedia: 1, timeLimit: () => 20 });
  context.after(() => client.disconnect());

  const heldSave = client.send({ action: "save", id: "held" });
  const queuedSave = client.send({ action: "save", id: "queued" });
  await Promise.all([
    assert.rejects(heldSave, { name: "HostTimeoutError", outcomeUnknown: true }),
    assert.rejects(queuedSave, { name: "HostTimeoutError", outcomeUnknown: false }),
  ]);
  assert.deepEqual(sent, ["held"]);
  held.resolve({ ok: true });
  assert.deepEqual(await client.send({ action: "save", id: "fresh" }), { ok: true });
  assert.deepEqual(sent, ["held", "fresh"]);
});
