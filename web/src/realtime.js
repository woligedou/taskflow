const FATAL_CODES = new Set(["AUTH_REQUIRED", "NOT_AUTHORIZED", "UNAUTHENTICATED"]);

export function createProjectRealtimeClient({
  url,
  token,
  projectId,
  createSocket = (socketUrl) => new WebSocket(socketUrl),
  fetchSnapshot,
  onSnapshot,
  onTaskMoved,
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
  let pendingEvents = [];

  function setState(value) {
    onState(value);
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

  function scheduleHeartbeat(current, currentGeneration) {
    if (!isCurrent(current, currentGeneration)) return;
    heartbeatTimer = setTimer(() => {
      heartbeatTimer = null;
      if (!isCurrent(current, currentGeneration)) return;
      const requestId = `web-heartbeat-${++heartbeatSequence}`;
      pendingPongId = requestId;
      if (!send(current, { type: "PING", requestId })) return;
      pongTimer = setTimer(() => {
        pongTimer = null;
        if (isCurrent(current, currentGeneration) && pendingPongId === requestId) {
          current.close(4000, "Heartbeat timed out");
        }
      }, heartbeatTimeoutMs);
      scheduleHeartbeat(current, currentGeneration);
    }, heartbeatIntervalMs);
  }

  function stopWithFailure(current, failure) {
    active = false;
    generation += 1;
    clearRetry();
    clearHeartbeat();
    if (socket === current) socket = null;
    syncingSocket = null;
    pendingEvents = [];
    try {
      current?.close?.(1008, "Project connection is no longer authorized");
    } catch {
      // A closing browser socket needs no further recovery.
    }
    setState("error");
    onFailure(failure);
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
      current.send(JSON.stringify(message));
      return true;
    } catch (failure) {
      onFailure(failure);
      try {
        current.close();
      } catch {
        scheduleRetry();
      }
      return false;
    }
  }

  async function synchronize(current, currentGeneration) {
    if (syncingSocket === current) return;
    syncingSocket = current;
    pendingEvents = [];
    setState("syncing");
    try {
      const snapshot = await fetchSnapshot();
      if (!isCurrent(current, currentGeneration)) return;
      await onSnapshot(snapshot);
      const events = pendingEvents;
      pendingEvents = [];
      syncingSocket = null;
      for (const event of events) {
        if (!isCurrent(current, currentGeneration)) return;
        onTaskMoved(event);
      }
      if (!isCurrent(current, currentGeneration)) return;
      retryAttempt = 0;
      setState("connected");
      scheduleHeartbeat(current, currentGeneration);
    } catch (failure) {
      if (!isCurrent(current, currentGeneration)) return;
      syncingSocket = null;
      pendingEvents = [];
      onFailure(failure);
      if (isCurrent(current, currentGeneration)) {
        try {
          current.close(1011, "Snapshot recovery failed");
        } catch {
          scheduleRetry();
        }
      }
    }
  }

  async function receive(current, currentGeneration, event) {
    if (!isCurrent(current, currentGeneration)) return;
    let message;
    try {
      message = JSON.parse(event.data);
    } catch {
      current.close(1007, "Invalid server message");
      return;
    }
    if (!message || typeof message !== "object") return;

    if (message.type === "AUTH_OK") {
      setState("subscribing");
      send(current, {
        type: "SUBSCRIBE",
        requestId: `web-${projectId}`,
        projectId: Number(projectId),
      });
      return;
    }
    if (message.type === "SUBSCRIBED") {
      if (Number(message.projectId) === Number(projectId)) {
        await synchronize(current, currentGeneration);
      }
      return;
    }
    if (message.type === "TASK_MOVED") {
      if (Number(message.projectId) !== Number(projectId)
          || !message.data
          || !Number.isInteger(Number(message.data.taskId))
          || !Number.isInteger(Number(message.data.version))) {
        return;
      }
      if (syncingSocket === current) pendingEvents.push(message);
      else onTaskMoved(message);
      return;
    }
    if (message.type === "PONG") {
      if (message.requestId === pendingPongId) {
        if (pongTimer !== null) clearTimer(pongTimer);
        pongTimer = null;
        pendingPongId = null;
      }
      return;
    }
    if (message.type === "ERROR") {
      const failure = Object.assign(new Error(message.message || "WebSocket request failed."), {
        code: message.code,
      });
      if (FATAL_CODES.has(message.code)) stopWithFailure(current, failure);
    }
  }

  function connect() {
    if (!active) return;
    const currentGeneration = ++generation;
    setState("connecting");
    let current;
    try {
      current = createSocket(url);
      socket = current;
    } catch (failure) {
      onFailure(failure);
      scheduleRetry();
      return;
    }

    current.onopen = () => {
      if (!isCurrent(current, currentGeneration)) return;
      setState("authenticating");
      send(current, { type: "AUTH", token });
    };
    current.onmessage = (event) => {
      void receive(current, currentGeneration, event);
    };
    current.onclose = () => {
      if (!isCurrent(current, currentGeneration)) return;
      socket = null;
      syncingSocket = null;
      pendingEvents = [];
      clearHeartbeat();
      scheduleRetry();
    };
    current.onerror = () => {
      if (!isCurrent(current, currentGeneration)) return;
      try {
        current.close();
      } catch {
        socket = null;
        scheduleRetry();
      }
    };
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
      pendingEvents = [];
      try {
        current?.close?.(1000, "Client stopped");
      } catch {
        // The socket may already have completed its close handshake.
      }
      setState("idle");
    },
  };
}
