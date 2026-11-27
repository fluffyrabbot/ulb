// Pooled connectNative host client tests: reuse, FIFO serialization, idle teardown,
// idempotent retry on reused-port drops, and safe failure without retry on fresh or
// non-idempotent requests.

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

test("hostClient reuses one port for queued requests and disconnects after idle timeout", async () => {
  const inOrder = [];
  const { api, ports } = makeFakeAPI([
    (_port, request, { reply }) => {
      const delay = request.delay ?? 0;
      setTimeout(() => {
        inOrder.push(request.id);
        reply({ ok: true, id: request.id });
      }, delay);
    },
    (_port, request, { reply }) => reply({ ok: true, id: request.id, reopened: true }),
  ]);

  const client = createHostClient(api, "host.example", { idleTimeoutMs: 40 });
  const first = client.send({ action: "list-reactions", id: 1, delay: 20 });
  const second = client.send({ action: "save", id: 2, delay: 0 });
  const third = client.send({ action: "set-recording", id: 3, delay: 0 });

  assert.deepEqual(await Promise.all([first, second, third]), [
    { ok: true, id: 1 },
    { ok: true, id: 2 },
    { ok: true, id: 3 },
  ]);
  assert.deepEqual(inOrder, [1, 2, 3], "requests are serialized strictly FIFO");
  assert.equal(ports.length, 1);
  assert.equal(ports[0].disconnectedByClient, false);

  await new Promise((resolve) => setTimeout(resolve, 75));
  assert.equal(ports[0].disconnectedByClient, true, "port closes after idle period");

  const fourth = await client.send({ action: "list-reactions", id: 4 });
  assert.equal(fourth.reopened, true);
  assert.equal(ports.length, 2, "lazily opens a new port after idle disconnect");
  client.disconnect();
});

test("reused port disconnect retries idempotent requests once but does not retry save", async () => {
  const { api, ports } = makeFakeAPI([
    (_port, request, { reply, drop }) => {
      if (request.id === "drop") {
        setTimeout(() => drop("Native host has exited."), 5);
        return;
      }
      setTimeout(() => reply({ ok: true, id: request.id }), 5);
    },
    (_port, request, { reply }) => setTimeout(() => reply({ ok: true, retried: true, id: request.id }), 5),
    (_port, request, { drop }) => setTimeout(() => drop("Broken pipe"), 5),
    () => assert.fail("save must not be retried after port disconnect"),
  ]);

  const client = createHostClient(api, "host.example", { idleTimeoutMs: 500 });
  assert.equal((await client.send({ action: "list-reactions", id: "warm" })).id, "warm");

  // Idempotent action on reused port drops once, reconnects to port #2, and succeeds.
  const retried = await client.send({ action: "list-reactions", id: "drop" });
  assert.deepEqual(retried, { ok: true, retried: true, id: "drop" });
  assert.equal(ports.length, 2);

  // Use port #2 so it is marked reused, then drop a non-idempotent `save` on port #3.
  const client2 = createHostClient(api, "host.example", { idleTimeoutMs: 500 });
  const { api: api2, ports: ports2 } = makeFakeAPI([
    (_port, request, { reply, drop }) => {
      if (request.action === "save") setTimeout(() => drop("Host crashed mid-save"), 5);
      else setTimeout(() => reply({ ok: true }), 5);
    },
    () => assert.fail("non-idempotent save must not auto-retry"),
  ]);
  const clientNonIdempotent = createHostClient(api2, "host.example", { idleTimeoutMs: 500 });
  await clientNonIdempotent.send({ action: "list-reactions" });
  await assert.rejects(clientNonIdempotent.send({ action: "save" }), /Host crashed mid-save/);
  assert.equal(ports2.length, 1);
  client.disconnect();
  client2.disconnect();
  clientNonIdempotent.disconnect();
});

test("synchronous postMessage failure on a reused port reconnects and retries even save", async () => {
  const { api, ports } = makeFakeAPI([
    (_port, request, { reply }) => {
      if (request.action === "save") throw new Error("Attempting to use a disconnected port object");
      reply({ ok: true });
    },
    (_port, request, { reply }) => reply({ ok: true, saved: "text", onFreshPort: true, action: request.action }),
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

test("a request the application does not answer in time fails, closes its port, and lets the next go on a fresh one", async () => {
  const { api, ports } = makeFakeAPI([
    (port, request, { reply }) => {
      port.reply = reply;
    },
    (_port, request, { reply }) => reply({ ok: true, id: request.id }),
  ]);
  const client = createHostClient(api, "host.example", { timeLimit: () => 20 });
  const unanswered = client.send({ action: "save", id: 1 });
  const next = client.send({ action: "list-reactions", id: 2 });
  await assert.rejects(unanswered, HostTimeoutError);
  assert.equal(ports[0].disconnectedByClient, true);
  assert.deepEqual(await next, { ok: true, id: 2 });
  assert.equal(ports[1].sent[0].id, 2);
  ports[0].reply({ ok: true, id: 1, late: true });
  client.disconnect();
});

test("saves and recorded reactions may fetch media and so wait longer than other actions", () => {
  assert.equal(answerTimeLimit("save"), 60_000);
  assert.equal(answerTimeLimit("record-external-reaction"), 60_000);
  for (const action of ["list-reactions", "count-seen", "note-copy", "set-recording"]) assert.equal(answerTimeLimit(action), 20_000);
});
