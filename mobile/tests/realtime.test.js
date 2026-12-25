import assert from "node:assert/strict";
import { test } from "node:test";
import {
  clearProjectRealtime,
  configureProjectRealtime,
  createProjectRealtimeClient,
  mergeRealtimeSnapshot,
  pauseProjectRealtime,
  resumeProjectRealtime,
  toWebSocketUrl,
} from "../common/realtime.js";

import { FakeSocketTask } from "./fake-socket.js";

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
  for (let count = 0; count < 10; count += 1) await Promise.resolve();
}

function makeSocketFactory() {
  const sockets = [];
  return {
    sockets,
    createSocketTask(url) {
      const socket = new FakeSocketTask(url);
      sockets.push(socket);
      return socket;
    },
  };
}

function authenticateAndSubscribe(socket, projectId = 12) {
  socket.open();
  assert.deepEqual(socket.sent[0], { type: "AUTH", token: "test-token" });
  socket.receive({ type: "AUTH_OK", userId: 7 });
  assert.deepEqual(socket.sent[1], {
    type: "SUBSCRIBE",
    requestId: `mobile-${projectId}`,
    projectId,
  });
  socket.receive({ type: "SUBSCRIBED", projectId });
}

test("backend URLs map to ws/wss without putting the token in the URL", () => {
  assert.equal(toWebSocketUrl("http://192.168.1.40:8080"), "ws://192.168.1.40:8080/ws");
  assert.equal(toWebSocketUrl("https://172.20.0.4:8443/"), "wss://172.20.0.4:8443/ws");
});

test("the default connector requests a SocketTask instead of the Promise-only form", () => {
  const original = globalThis.uni;
  const factory = makeSocketFactory();
  let connectOptions;
  globalThis.uni = {
    connectSocket(options) {
      connectOptions = options;
      return factory.createSocketTask(options.url);
    },
  };
  const client = createProjectRealtimeClient({
    url: "ws://192.168.1.40:8080/ws",
    token: "test-token",
    projectId: 12,
    fetchSnapshot: async () => ({}),
    onSnapshot: () => {},
  });
  try {
    client.start();
    assert.equal(typeof connectOptions.complete, "function");
    assert.equal(factory.sockets.length, 1);
    factory.sockets[0].open();
    assert.deepEqual(factory.sockets[0].sent[0], { type: "AUTH", token: "test-token" });
  } finally {
    client.stop();
    if (original === undefined) delete globalThis.uni;
    else globalThis.uni = original;
  }
});

test("the SocketTask authenticates, subscribes, and restores a snapshot", async () => {
  const factory = makeSocketFactory();
  const snapshots = [];
  const states = [];
  const client = createProjectRealtimeClient({
    url: "ws://192.168.1.40:8080/ws",
    token: "test-token",
    projectId: 12,
    ...factory,
    fetchSnapshot: async () => ({ sequence: snapshots.length + 1 }),
    onSnapshot: (snapshot) => snapshots.push(snapshot),
    onState: (state) => states.push(state),
  });

  client.start();
  client.start();
  assert.equal(factory.sockets.length, 1);
  assert.equal(factory.sockets[0].url.includes("test-token"), false);
  authenticateAndSubscribe(factory.sockets[0]);
  await flushPromises();

  assert.deepEqual(snapshots, [{ sequence: 1 }]);
  assert.equal(states.at(-1), "connected");
  client.stop();
  assert.equal(factory.sockets[0].closeCalls.at(-1).code, 1000);
});

test("disconnect retries with a cap and a new socket reauthenticates and resnapshots", async () => {
  const factory = makeSocketFactory();
  const timers = createFakeTimers();
  let snapshotCount = 0;
  const client = createProjectRealtimeClient({
    url: "ws://192.168.1.40:8080/ws",
    token: "test-token",
    projectId: 12,
    ...factory,
    fetchSnapshot: async () => ({ sequence: ++snapshotCount }),
    onSnapshot: () => {},
    setTimer: timers.set.bind(timers),
    clearTimer: timers.clear.bind(timers),
    baseDelayMs: 25,
    maxDelayMs: 40,
  });

  client.start();
  authenticateAndSubscribe(factory.sockets[0]);
  await flushPromises();
  factory.sockets[0].disconnect();
  assert.equal(timers.runNext(), 25);
  authenticateAndSubscribe(factory.sockets[1]);
  await flushPromises();
  assert.equal(snapshotCount, 2);

  factory.sockets[1].disconnect();
  assert.equal(timers.runNext(), 25);
  factory.sockets[2].disconnect();
  assert.equal(timers.runNext(), 40);
  assert.equal(factory.sockets.length, 4);
  client.stop();
  assert.equal(timers.callbacks.size, 0);
});

test("a native error without close retries once and ignores late events from the failed task", async () => {
  const factory = makeSocketFactory();
  const timers = createFakeTimers();
  const failures = [];
  const states = [];
  const client = createProjectRealtimeClient({
    url: "ws://10.0.2.2:8081/ws",
    token: "test-token",
    projectId: 12,
    ...factory,
    fetchSnapshot: async () => ({}),
    onSnapshot: () => {},
    onFailure: (failure) => failures.push(failure),
    onState: (state) => states.push(state),
    setTimer: timers.set,
    clearTimer: timers.clear,
  });

  client.start();
  const first = factory.sockets[0];
  first.close = (options) => first.closeCalls.push(options);
  first.handlers.error("offline");
  assert.equal(states.at(-1), "reconnecting");
  assert.equal(timers.callbacks.size, 1);
  assert.equal(timers.runNext(), 500);
  const next = factory.sockets[1];
  authenticateAndSubscribe(next);
  await flushPromises();
  first.disconnect();
  first.handlers.error("late");
  assert.deepEqual(failures, ["offline"]);
  assert.equal(states.at(-1), "connected");
  assert.equal(timers.runNext(), 30_000);
  assert.equal(next.sent.at(-1).type, "PING");

  // FakeSocketTask.close() delivers onClose synchronously while recovering.
  next.handlers.error("lost");
  assert.equal(next.closeCalls.length, 1);
  assert.equal(timers.callbacks.size, 1);
  assert.equal(states.filter((state) => state === "reconnecting").length, 2);
  client.stop();
  next.disconnect();
  next.handlers.error("late");
  assert.deepEqual(failures, ["offline", "lost"]);
  assert.equal(timers.callbacks.size, 0);
});

test("a matching PONG schedules the next heartbeat and a timeout reconnects", async () => {
  const factory = makeSocketFactory();
  const timers = createFakeTimers();
  const client = createProjectRealtimeClient({
    url: "ws://192.168.1.40:8080/ws",
    token: "test-token",
    projectId: 12,
    ...factory,
    fetchSnapshot: async () => ({}),
    onSnapshot: () => {},
    setTimer: timers.set.bind(timers),
    clearTimer: timers.clear.bind(timers),
    heartbeatIntervalMs: 25,
    heartbeatTimeoutMs: 10,
    baseDelayMs: 30,
  });

  client.start();
  authenticateAndSubscribe(factory.sockets[0]);
  await flushPromises();
  assert.equal(timers.runNext(), 25);
  const ping = factory.sockets[0].sent.at(-1);
  assert.equal(ping.type, "PING");
  factory.sockets[0].receive({ type: "PONG", requestId: ping.requestId });
  assert.equal(timers.runNext(), 25);
  assert.equal(factory.sockets[0].sent.at(-1).type, "PING");
  assert.equal(timers.runNext(), 10);
  assert.equal(factory.sockets[0].closeCalls.at(-1).code, 4000);
  assert.equal(timers.runNext(), 30);
  assert.equal(factory.sockets.length, 2);
  client.stop();
});

test("TASK_MOVED during snapshot recovery requests a fresh serialized snapshot", async () => {
  const factory = makeSocketFactory();
  let finishFirstSnapshot;
  let snapshotCount = 0;
  const moved = [];
  const client = createProjectRealtimeClient({
    url: "ws://192.168.1.40:8080/ws",
    token: "test-token",
    projectId: 12,
    ...factory,
    fetchSnapshot: () => {
      snapshotCount += 1;
      if (snapshotCount === 1) {
        return new Promise((resolve) => {
          finishFirstSnapshot = resolve;
        });
      }
      return Promise.resolve({ sequence: snapshotCount });
    },
    onSnapshot: () => {},
    onTaskMoved: (message) => moved.push(message),
  });

  client.start();
  const socket = factory.sockets[0];
  socket.open();
  socket.receive({ type: "AUTH_OK" });
  socket.receive({ type: "SUBSCRIBED", projectId: 12 });
  socket.receive({
    type: "TASK_MOVED",
    projectId: 12,
    data: { taskId: 44, status: "DONE", sortOrder: 5, version: 2, operatorId: 7 },
  });
  socket.receive({
    type: "TASK_MOVED",
    projectId: 99,
    data: { taskId: 44, status: "TODO", sortOrder: 5, version: 3 },
  });
  assert.equal(snapshotCount, 1);
  assert.equal(moved.length, 1);
  finishFirstSnapshot({ sequence: 1 });
  await flushPromises();
  assert.equal(snapshotCount, 2);
  client.stop();
});

test("version-aware snapshots retain newer tasks and apply current project events", () => {
  const previousBoard = {
    projectId: 12,
    columns: [
      {
        status: "DOING",
        count: 1,
        tasks: [{
          id: 44,
          projectId: 12,
          status: "DOING",
          sortOrder: 10,
          version: 5,
          assignees: [{ userId: 7 }],
        }],
      },
      { status: "TODO", count: 0, tasks: [] },
      { status: "DONE", count: 0, tasks: [] },
    ],
  };
  const previous = {
    board: previousBoard,
    tasks: [{
      id: 44,
      projectId: 12,
      status: "DOING",
      sortOrder: 10,
      version: 5,
      assignees: [{ userId: 7 }],
    }],
  };
  const stale = {
    board: {
      projectId: 12,
      columns: [
        { status: "TODO", count: 0, tasks: [] },
        {
          status: "DOING",
          count: 1,
          tasks: [{
            id: 44,
            projectId: 12,
            status: "DOING",
            sortOrder: 2,
            version: 3,
            assignees: [{ userId: 7 }],
          }],
        },
        { status: "DONE", count: 0, tasks: [] },
      ],
    },
    tasks: [{
      id: 44,
      projectId: 12,
      status: "DOING",
      sortOrder: 2,
      version: 3,
      assignees: [{ userId: 7 }],
    }],
  };
  const done = mergeRealtimeSnapshot(previous, stale, {
    userId: 7,
    projectName: "Current",
    eventVersions: new Map([["12:44", { version: 6, status: "DONE", sortOrder: 4 }]]),
  });
  assert.equal(done.board.columns.find((column) => column.status === "DONE").tasks[0].version, 6);
  assert.equal(done.tasks.length, 0);

  const activeAgain = mergeRealtimeSnapshot(done, stale, {
    userId: 7,
    projectName: "Current",
    eventVersions: new Map([["12:44", { version: 7, status: "TODO", sortOrder: 1 }]]),
  });
  assert.equal(activeAgain.board.columns.find((column) => column.status === "TODO").tasks[0].version, 7);
  assert.equal(activeAgain.tasks[0].status, "TODO");
  assert.equal(activeAgain.tasks[0].projectName, "Current");
});

test("fatal authorization errors do not retry and old callbacks are ignored after stop", () => {
  const factory = makeSocketFactory();
  const timers = createFakeTimers();
  const client = createProjectRealtimeClient({
    url: "ws://192.168.1.40:8080/ws",
    token: "test-token",
    projectId: 12,
    ...factory,
    fetchSnapshot: async () => ({}),
    onSnapshot: () => {},
    setTimer: timers.set.bind(timers),
    clearTimer: timers.clear.bind(timers),
  });

  client.start();
  const socket = factory.sockets[0];
  socket.open();
  socket.receive({ type: "ERROR", code: "UNAUTHENTICATED", message: "Expired" });
  socket.handlers.error("late");
  socket.disconnect();
  assert.equal(socket.closeCalls.at(-1).code, 1008);
  assert.equal(timers.callbacks.size, 0);
  client.stop();
  socket.receive({ type: "AUTH_OK" });
  assert.equal(socket.sent.length, 1);
});

test("a fatal project authorization error can be retried after the same project is refreshed", () => {
  const factory = makeSocketFactory();
  const options = {
    url: "ws://192.168.1.40:8080/ws",
    token: "test-token",
    projectId: 12,
    ...factory,
    fetchSnapshot: async () => ({}),
    onSnapshot: () => {},
  };
  try {
    configureProjectRealtime(options);
    factory.sockets[0].open();
    factory.sockets[0].receive({ type: "ERROR", code: "NOT_AUTHORIZED" });
    configureProjectRealtime(options);
    assert.equal(factory.sockets.length, 2);
  } finally {
    clearProjectRealtime();
  }
});

test("app pause and project changes stop old SocketTasks; resume starts one fresh client", async () => {
  const factory = makeSocketFactory();
  const timers = createFakeTimers();
  const options = {
    url: "ws://192.168.1.40:8080/ws",
    token: "test-token",
    projectId: 12,
    ...factory,
    fetchSnapshot: async () => ({}),
    onSnapshot: () => {},
    setTimer: timers.set.bind(timers),
    clearTimer: timers.clear.bind(timers),
    heartbeatIntervalMs: 500,
  };

  try {
    configureProjectRealtime(options);
    assert.equal(factory.sockets.length, 1);
    authenticateAndSubscribe(factory.sockets[0]);
    await flushPromises();
    configureProjectRealtime({ ...options, projectId: 13 });
    assert.equal(factory.sockets[0].closeCalls.at(-1).code, 1000);
    assert.equal(factory.sockets.length, 2);
    authenticateAndSubscribe(factory.sockets[1], 13);
    await flushPromises();
    factory.sockets[0].handlers.error("previous project");
    factory.sockets[0].disconnect();
    assert.equal(timers.callbacks.size, 1);
    pauseProjectRealtime();
    assert.equal(factory.sockets[1].closeCalls.at(-1).code, 1000);
    assert.equal(timers.callbacks.size, 0);
    resumeProjectRealtime();
    assert.equal(factory.sockets.length, 3);
    assert.equal(factory.sockets[2].url, options.url);
  } finally {
    clearProjectRealtime();
    resumeProjectRealtime();
  }
});
