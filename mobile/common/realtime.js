const FATAL_CODES = new Set(["AUTH_REQUIRED", "NOT_AUTHORIZED", "UNAUTHENTICATED"]);
const BOARD_STATUSES = ["TODO", "DOING", "DONE"];
const STATUS_ORDER = { TODO: 0, DOING: 1, DONE: 2 };

function eventKey(projectId, taskId) {
  return `${Number(projectId)}:${Number(taskId)}`;
}

function taskVersion(task) {
  const version = Number(task?.version);
  return Number.isSafeInteger(version) && version > 0 ? version : 0;
}

function flattenBoard(board) {
  return (board?.columns ?? []).flatMap((column) => column.tasks ?? []);
}

function compareTasks(first, second) {
  return (STATUS_ORDER[first.status] ?? 99) - (STATUS_ORDER[second.status] ?? 99)
    || String(first.dueAt ?? "9999").localeCompare(String(second.dueAt ?? "9999"))
    || Number(first.sortOrder) - Number(second.sortOrder)
    || Number(first.id) - Number(second.id);
}

export function toWebSocketUrl(baseUrl) {
  const url = new URL(baseUrl);
  url.protocol = url.protocol === "https:" ? "wss:" : "ws:";
  url.pathname = "/ws";
  url.search = "";
  url.hash = "";
  return url.toString();
}

export function mergeAssignedTaskSnapshot(previousTasks, incomingTasks, eventVersions = new Map()) {
  const previous = new Map(
    (previousTasks ?? []).map((task) => [eventKey(task.projectId, task.id), task]),
  );
  const assignedTasks = new Map();
  for (const task of incomingTasks ?? []) {
    const key = eventKey(task.projectId, task.id);
    const oldTask = previous.get(key);
    let latest = oldTask && taskVersion(oldTask) > taskVersion(task) ? oldTask : task;
    const event = eventVersions.get(key);
    if (event && Number(event.version) > taskVersion(latest)) {
      if (event.status === "DONE") continue;
      latest = {
        ...latest,
        status: event.status,
        sortOrder: event.sortOrder,
        version: Number(event.version),
      };
    }
    assignedTasks.set(key, latest);
  }
  return [...assignedTasks.values()].sort(compareTasks);
}

export function mergeRealtimeSnapshot(previous, incoming, {
  userId,
  projectName,
  eventVersions = new Map(),
} = {}) {
  const projectId = Number(incoming?.board?.projectId);
  const previousBoard = Number(previous?.board?.projectId) === projectId
    ? previous.board
    : null;
  const previousBoardTasks = new Map(
    flattenBoard(previousBoard).map((task) => [Number(task.id), task]),
  );
  const nextBoardTasks = new Map();

  for (const task of flattenBoard(incoming?.board)) {
    const id = Number(task.id);
    const oldTask = previousBoardTasks.get(id);
    let latest = oldTask && taskVersion(oldTask) > taskVersion(task) ? oldTask : task;
    const event = eventVersions.get(eventKey(projectId, id));
    if (event && Number(event.version) > taskVersion(latest)) {
      latest = {
        ...latest,
        status: event.status,
        sortOrder: event.sortOrder,
        version: Number(event.version),
      };
    }
    nextBoardTasks.set(id, latest);
  }

  for (const [id, oldTask] of previousBoardTasks) {
    if (nextBoardTasks.has(id)) continue;
    const event = eventVersions.get(eventKey(projectId, id));
    if (event && Number(event.version) > taskVersion(oldTask)) {
      nextBoardTasks.set(id, {
        ...oldTask,
        status: event.status,
        sortOrder: event.sortOrder,
        version: Number(event.version),
      });
    }
  }

  const board = incoming?.board
    ? {
        ...incoming.board,
        columns: incoming.board.columns.map((column) => {
          const tasks = [...nextBoardTasks.values()]
            .filter((task) => task.status === column.status)
            .sort((first, second) =>
              Number(first.sortOrder) - Number(second.sortOrder)
                || Number(first.id) - Number(second.id));
          return { ...column, count: tasks.length, tasks };
        }),
      }
    : null;

  const assignedTasks = new Map();
  for (const task of mergeAssignedTaskSnapshot(
    previous?.tasks,
    incoming?.tasks,
    eventVersions,
  )) {
    if (Number(task.projectId) !== projectId) {
      assignedTasks.set(eventKey(task.projectId, task.id), task);
    }
  }

  const assignedProjectTasks = flattenBoard(board)
    .filter((task) => task.status !== "DONE"
      && task.assignees?.some((assignee) => Number(assignee.userId) === Number(userId)))
    .map((task) => ({ ...task, projectName }));
  for (const task of assignedProjectTasks) {
    assignedTasks.set(eventKey(projectId, task.id), task);
  }

  return {
    board,
    tasks: [...assignedTasks.values()].sort(compareTasks),
  };
}

function defaultCreateSocketTask(url) {
  const runtime = globalThis.uni;
  if (typeof runtime?.connectSocket !== "function") {
    throw new Error("uni.connectSocket is unavailable.");
  }
  return runtime.connectSocket({
    url,
    complete() {},
  });
}

export function createProjectRealtimeClient({
  url,
  token,
  projectId,
  createSocketTask = defaultCreateSocketTask,
  fetchSnapshot,
  onSnapshot,
  onTaskMoved = () => {},
  onState = () => {},
  onFailure = () => {},
  setTimer = setTimeout,
  clearTimer = clearTimeout,
  baseDelayMs = 500,
  maxDelayMs = 10_000,
  heartbeatIntervalMs = 30_000,
  heartbeatTimeoutMs = 10_000,
}) {
  let active = false;
  let socket = null;
  let retryTimer = null;
  let heartbeatTimer = null;
  let pongTimer = null;
  let pendingPongId = null;
  let heartbeatSequence = 0;
  let retryAttempt = 0;
  let generation = 0;
  let syncingSocket = null;
  let syncRequested = false;

  function setState(state) {
    onState(state);
  }

  function isCurrent(current, currentGeneration) {
    return active && socket === current && generation === currentGeneration;
  }

  function clearRetry() {
    if (retryTimer === null) return;
    clearTimer(retryTimer);
    retryTimer = null;
  }

  function clearHeartbeat() {
    if (heartbeatTimer !== null) clearTimer(heartbeatTimer);
    if (pongTimer !== null) clearTimer(pongTimer);
    heartbeatTimer = null;
    pongTimer = null;
    pendingPongId = null;
  }

  function closeSocket(current, code = 1011, reason = "Connection recovery") {
    try {
      current?.close?.({
        code,
        reason,
        complete() {},
      });
    } catch {
      if (socket === current) socket = null;
      clearHeartbeat();
      scheduleRetry();
    }
  }

  function scheduleHeartbeat(current, currentGeneration) {
    if (!isCurrent(current, currentGeneration) || heartbeatTimer !== null) return;
    heartbeatTimer = setTimer(() => {
      heartbeatTimer = null;
      if (!isCurrent(current, currentGeneration)) return;
      const requestId = `mobile-heartbeat-${++heartbeatSequence}`;
      pendingPongId = requestId;
      if (!send(current, { type: "PING", requestId })) return;
      pongTimer = setTimer(() => {
        pongTimer = null;
        if (isCurrent(current, currentGeneration) && pendingPongId === requestId) {
          closeSocket(current, 4000, "Heartbeat timed out");
        }
      }, heartbeatTimeoutMs);
    }, heartbeatIntervalMs);
  }

  function scheduleRetry() {
    if (!active || retryTimer !== null) return;
    const delay = Math.min(baseDelayMs * (2 ** retryAttempt), maxDelayMs);
    retryAttempt = Math.min(retryAttempt + 1, 20);
    setState("reconnecting");
    retryTimer = setTimer(() => {
      retryTimer = null;
      connect();
    }, delay);
  }

  function send(current, message) {
    try {
      current.send({
        data: JSON.stringify(message),
        fail(failure) {
          onFailure(failure);
          if (socket === current) closeSocket(current);
        },
      });
      return true;
    } catch (failure) {
      onFailure(failure);
      closeSocket(current);
      return false;
    }
  }

  function stopWithFailure(current, failure) {
    active = false;
    generation += 1;
    clearRetry();
    clearHeartbeat();
    if (socket === current) socket = null;
    syncingSocket = null;
    syncRequested = false;
    try {
      current?.close?.({
        code: 1008,
        reason: "Project connection is no longer authorized",
        complete() {},
      });
    } catch {
      // The task may already be closed.
    }
    setState("error");
    onFailure(failure);
  }

  async function synchronize(current, currentGeneration) {
    if (!isCurrent(current, currentGeneration)) return;
    if (syncingSocket === current) {
      syncRequested = true;
      return;
    }
    syncingSocket = current;
    do {
      syncRequested = false;
      setState("syncing");
      try {
        const snapshot = await fetchSnapshot();
        if (!isCurrent(current, currentGeneration)) return;
        await onSnapshot(snapshot);
      } catch (failure) {
        if (!isCurrent(current, currentGeneration)) return;
        if (syncingSocket === current) syncingSocket = null;
        syncRequested = false;
        onFailure(failure);
        closeSocket(current, 1011, "Snapshot recovery failed");
        return;
      }
    } while (syncRequested && isCurrent(current, currentGeneration));

    if (!isCurrent(current, currentGeneration)) return;
    if (syncingSocket === current) syncingSocket = null;
    retryAttempt = 0;
    setState("connected");
    scheduleHeartbeat(current, currentGeneration);
  }

  function receive(current, currentGeneration, event) {
    if (!isCurrent(current, currentGeneration)) return;
    let message;
    try {
      message = JSON.parse(event?.data);
    } catch {
      closeSocket(current, 1007, "Invalid server message");
      return;
    }
    if (!message || typeof message !== "object") return;

    if (message.type === "AUTH_OK") {
      setState("subscribing");
      send(current, {
        type: "SUBSCRIBE",
        requestId: `mobile-${projectId}`,
        projectId: Number(projectId),
      });
      return;
    }
    if (message.type === "SUBSCRIBED") {
      if (Number(message.projectId) === Number(projectId)) {
        void synchronize(current, currentGeneration);
      }
      return;
    }
    if (message.type === "TASK_MOVED") {
      const data = message.data;
      if (Number(message.projectId) !== Number(projectId)
          || !Number.isSafeInteger(Number(data?.taskId))
          || !Number.isSafeInteger(Number(data?.version))
          || Number(data?.version) < 1
          || !BOARD_STATUSES.includes(data?.status)
          || !Number.isSafeInteger(Number(data?.sortOrder))
          || Number(data?.sortOrder) < 0) {
        return;
      }
      onTaskMoved(message);
      void synchronize(current, currentGeneration);
      return;
    }
    if (message.type === "PONG") {
      if (message.requestId === pendingPongId) {
        if (pongTimer !== null) clearTimer(pongTimer);
        pongTimer = null;
        pendingPongId = null;
        scheduleHeartbeat(current, currentGeneration);
      }
      return;
    }
    if (message.type === "ERROR") {
      const failure = Object.assign(
        new Error(message.message || "WebSocket request failed."),
        { code: message.code },
      );
      if (FATAL_CODES.has(message.code)) stopWithFailure(current, failure);
      else onFailure(failure);
    }
  }

  function connect() {
    if (!active || socket !== null) return;
    const currentGeneration = ++generation;
    setState("connecting");
    let current;
    try {
      current = createSocketTask(url);
      if (!current
          || typeof current.onOpen !== "function"
          || typeof current.onMessage !== "function"
          || typeof current.onClose !== "function"
          || typeof current.onError !== "function") {
        throw new Error("uni.connectSocket did not return a SocketTask.");
      }
      socket = current;
      current.onOpen(() => {
        if (!isCurrent(current, currentGeneration)) return;
        setState("authenticating");
        send(current, { type: "AUTH", token });
      });
      current.onMessage((event) => receive(current, currentGeneration, event));
      current.onClose(() => {
        if (!isCurrent(current, currentGeneration)) return;
        socket = null;
        syncingSocket = null;
        syncRequested = false;
        clearHeartbeat();
        scheduleRetry();
      });
      current.onError((failure) => {
        if (!isCurrent(current, currentGeneration)) return;
        onFailure(failure);
        closeSocket(current);
      });
    } catch (failure) {
      if (socket === current) socket = null;
      onFailure(failure);
      scheduleRetry();
    }
  }

  return {
    start() {
      if (active) return;
      active = true;
      retryAttempt = 0;
      connect();
    },
    stop() {
      if (!active && socket === null && retryTimer === null) return;
      active = false;
      generation += 1;
      clearRetry();
      clearHeartbeat();
      const current = socket;
      socket = null;
      syncingSocket = null;
      syncRequested = false;
      try {
        current?.close?.({
          code: 1000,
          reason: "Client stopped",
          complete() {},
        });
      } catch {
        // The task may already be closed.
      }
      setState("idle");
    },
  };
}

let appVisible = true;
let desiredClient = null;
let desiredKey = "";
let activeClient = null;

function startDesiredClient() {
  if (!appVisible || !desiredClient || activeClient) return;
  const options = desiredClient;
  let client;
  client = createProjectRealtimeClient({
    ...options,
    onState(state) {
      if (state === "error" && activeClient === client) activeClient = null;
      options.onState?.(state);
    },
  });
  activeClient = client;
  client.start();
}

export function configureProjectRealtime(options) {
  const key = `${options.url}\u0000${options.token}\u0000${Number(options.projectId)}`;
  if (key === desiredKey) {
    desiredClient = options;
    startDesiredClient();
    return;
  }
  activeClient?.stop();
  activeClient = null;
  desiredClient = options;
  desiredKey = key;
  startDesiredClient();
}

export function clearProjectRealtime() {
  activeClient?.stop();
  activeClient = null;
  desiredClient = null;
  desiredKey = "";
}

export function pauseProjectRealtime() {
  appVisible = false;
  activeClient?.stop();
  activeClient = null;
}

export function resumeProjectRealtime() {
  appVisible = true;
  startDesiredClient();
}
