import assert from "node:assert/strict";
import { test } from "node:test";
import { createProjectRealtimeClient } from "./realtime.js";

class FakeSocket {
  constructor(url) {
    this.url = url;
    this.messages = [];
    this.closeCalls = [];
    this.readyState = 0;
  }

  send(value) {
    this.messages.push(JSON.parse(value));
  }

  close(code = 1000, reason = "") {
    this.closeCalls.push({ code, reason });
    this.readyState = 3;
    this.onclose?.({ code, reason });
  }

  open() {
    this.readyState = 1;
    this.onopen?.();
  }

  receive(message) {
    this.onmessage?.({ data: JSON.stringify(message) });
  }

  disconnect() {
    this.readyState = 3;
    this.onclose?.({ code: 1006 });
  }
}

function createFakeTimers() {
  let nextId = 0;
  const callbacks = new Map();
  return {
    callbacks,
    set(callback, delay) {
      const id = ++nextId;
      callbacks.set(id, { callback, delay });
      return id;
    },
    clear(id) {
      callbacks.delete(id);
    },
    runNext() {
      const [id, timer] = callbacks.entries().next().value ?? [];
      if (id === undefined) return null;
      callbacks.delete(id);
      timer.callback();
      return timer.delay;
    },
  };
}

async function flushPromises() {
  for (let count = 0; count < 8; count += 1) await Promise.resolve();
}

function openAndAuthenticate(socket, projectId = 12) {
  socket.open();
  assert.deepEqual(socket.messages[0], { type: "AUTH", token: "test-token" });
  socket.receive({ type: "AUTH_OK", userId: 7 });
  assert.deepEqual(socket.messages[1], {
    type: "SUBSCRIBE",
    requestId: `web-${projectId}`,
    projectId,
  });
  socket.receive({ type: "SUBSCRIBED", projectId });
}

test("the browser authenticates, subscribes, restores a snapshot, then replays queued events", async () => {
  const sockets = [];
  const order = [];
  const snapshot = { projectId: 12, marker: "authoritative" };
  let finishSnapshot;
  const client = createProjectRealtimeClient({
    url: "ws://localhost:5173/ws",
    token: "test-token",
    projectId: 12,
    createSocket(url) {
      const socket = new FakeSocket(url);
      sockets.push(socket);
      return socket;
    },
    fetchSnapshot: () => new Promise((resolve) => {
      finishSnapshot = resolve;
    }),
    onSnapshot(value) {
      order.push(["snapshot", value]);
    },
    onTaskMoved(event) {
      order.push(["event", event.data.taskId]);
    },
  });

  client.start();
  client.start();
  assert.equal(sockets.length, 1);
  assert.equal(sockets[0].url, "ws://localhost:5173/ws");
  openAndAuthenticate(sockets[0]);
  sockets[0].receive({
    type: "TASK_MOVED",
    projectId: 12,
    data: { taskId: 44, status: "DOING", sortOrder: 20, version: 2 },
  });
  finishSnapshot(snapshot);
  await flushPromises();

  assert.equal(order[0][0], "snapshot");
  assert.equal(order[0][1], snapshot);
  assert.deepEqual(order[1], ["event", 44]);
  client.stop();
});

test("a closed socket reconnects with AUTH, resubscription, and a fresh snapshot", async () => {
  const sockets = [];
  const timers = createFakeTimers();
  const snapshots = [];
  const states = [];
  const client = createProjectRealtimeClient({
    url: "ws://127.0.0.1:5173/ws",
    token: "test-token",
    projectId: 12,
    createSocket(url) {
      const socket = new FakeSocket(url);
      sockets.push(socket);
      return socket;
    },
    fetchSnapshot: async () => ({ projectId: 12, sequence: snapshots.length + 1 }),
    onSnapshot: (value) => snapshots.push(value),
    onTaskMoved: () => {},
    onState: (state) => states.push(state),
    setTimer: timers.set.bind(timers),
    clearTimer: timers.clear.bind(timers),
    baseDelayMs: 25,
    maxDelayMs: 40,
  });

  client.start();
  openAndAuthenticate(sockets[0]);
  await flushPromises();
  assert.equal(snapshots.length, 1);
  assert.equal(states.at(-1), "connected");

  sockets[0].disconnect();
  assert.equal(states.at(-1), "reconnecting");
  assert.equal(timers.runNext(), 25);
  assert.equal(sockets.length, 2);
  openAndAuthenticate(sockets[1]);
  await flushPromises();

  assert.equal(snapshots.length, 2);
  assert.deepEqual(snapshots[1], { projectId: 12, sequence: 2 });
  assert.equal(states.at(-1), "connected");
  client.stop();
});

test("matching PONG keeps the socket alive and a silent heartbeat triggers reconnect", async () => {
  const sockets = [];
  const timers = createFakeTimers();
  const client = createProjectRealtimeClient({
    url: "ws://localhost:5173/ws",
    token: "test-token",
    projectId: 12,
    createSocket(url) {
      const socket = new FakeSocket(url);
      sockets.push(socket);
      return socket;
    },
    fetchSnapshot: async () => ({ projectId: 12 }),
    onSnapshot: () => {},
    onTaskMoved: () => {},
    setTimer: timers.set.bind(timers),
    clearTimer: timers.clear.bind(timers),
    baseDelayMs: 500,
    heartbeatIntervalMs: 25,
    heartbeatTimeoutMs: 10,
  });

  client.start();
  openAndAuthenticate(sockets[0]);
  await flushPromises();
  assert.equal(timers.runNext(), 25);
  const firstPing = sockets[0].messages.at(-1);
  assert.equal(firstPing.type, "PING");
  sockets[0].receive({ type: "PONG", requestId: firstPing.requestId });

  assert.equal(timers.runNext(), 25);
  assert.equal(sockets[0].messages.at(-1).type, "PING");
  assert.equal(timers.runNext(), 10);
  assert.equal(sockets[0].closeCalls.at(-1).code, 4000);
  assert.deepEqual([...timers.callbacks.values()].map((timer) => timer.delay), [500]);
  client.stop();
});

test("reconnect delay grows exponentially and stays capped", () => {
  const sockets = [];
  const timers = createFakeTimers();
  const client = createProjectRealtimeClient({
    url: "ws://localhost:5173/ws",
    token: "test-token",
    projectId: 12,
    createSocket(url) {
      const socket = new FakeSocket(url);
      sockets.push(socket);
      return socket;
    },
    fetchSnapshot: async () => ({ projectId: 12 }),
    onSnapshot: () => {},
    onTaskMoved: () => {},
    setTimer: timers.set.bind(timers),
    clearTimer: timers.clear.bind(timers),
    baseDelayMs: 25,
    maxDelayMs: 40,
  });

  client.start();
  sockets[0].disconnect();
  assert.equal(timers.runNext(), 25);
  sockets[1].disconnect();
  assert.equal(timers.runNext(), 40);
  sockets[2].disconnect();
  assert.equal([...timers.callbacks.values()][0].delay, 40);
  client.stop();
});

test("stopping cancels pending retries and fatal authorization errors do not redial", () => {
  const sockets = [];
  const timers = createFakeTimers();
  const failures = [];
  const client = createProjectRealtimeClient({
    url: "ws://localhost:5173/ws",
    token: "test-token",
    projectId: 12,
    createSocket(url) {
      const socket = new FakeSocket(url);
      sockets.push(socket);
      return socket;
    },
    fetchSnapshot: async () => ({ projectId: 12 }),
    onSnapshot: () => {},
    onTaskMoved: () => {},
    onFailure: (failure) => failures.push(failure),
    setTimer: timers.set.bind(timers),
    clearTimer: timers.clear.bind(timers),
  });

  client.start();
  sockets[0].disconnect();
  assert.equal(timers.callbacks.size, 1);
  client.stop();
  assert.equal(timers.callbacks.size, 0);
  assert.equal(timers.runNext(), null);
  assert.equal(sockets.length, 1);

  client.start();
  sockets[1].open();
  sockets[1].receive({
    type: "ERROR",
    code: "UNAUTHENTICATED",
    message: "Session expired",
  });
  assert.equal(failures.length, 1);
  assert.equal(failures[0].code, "UNAUTHENTICATED");
  assert.equal(timers.callbacks.size, 0);
  client.stop();
});
