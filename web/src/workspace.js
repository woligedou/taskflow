import { ApiError } from "./auth.js";

const STATUS_ORDER = ["TODO", "DOING", "DONE"];

async function request(path, { method = "GET", token, body } = {}) {
  const headers = { Accept: "application/json" };
  if (token) headers.Authorization = `Bearer ${token}`;
  if (body !== undefined) headers["Content-Type"] = "application/json";

  let response;
  try {
    response = await fetch(path, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
      cache: "no-store",
    });
  } catch {
    throw new ApiError(0, "NETWORK_ERROR", "无法连接工作区服务，请检查网络后重试。");
  }

  let envelope;
  try {
    envelope = await response.json();
  } catch {
    throw new ApiError(
      response.status,
      response.status >= 500 ? "SERVICE_UNAVAILABLE" : "INVALID_RESPONSE",
      response.status >= 500
        ? "工作区服务暂时不可用，请稍后重试。"
        : "工作区服务返回格式异常，请稍后重试。",
    );
  }

  if (!response.ok || envelope?.code !== "OK") {
    throw new ApiError(
      response.status,
      envelope?.code ?? "INVALID_RESPONSE",
      envelope?.message || "请求未能完成，请稍后重试。",
    );
  }
  return envelope.data;
}

export async function fetchProjects(token, status = "ACTIVE") {
  const data = await request(
    `/api/projects?status=${encodeURIComponent(status)}&page=1&size=100`,
    { token },
  );
  if (!Array.isArray(data?.items)) {
    throw new ApiError(200, "INVALID_RESPONSE", "项目列表格式异常，请稍后重试。");
  }
  return data.items;
}

export async function fetchBoard(token, projectId) {
  const data = await request(`/api/projects/${encodeURIComponent(projectId)}/board`, { token });
  if (data?.projectId !== projectId || !Array.isArray(data?.columns)) {
    throw new ApiError(200, "INVALID_RESPONSE", "看板数据格式异常，请稍后重试。");
  }
  return data;
}

export function updateTaskStatus(token, taskId, status, sortOrder, version) {
  return request(`/api/tasks/${encodeURIComponent(taskId)}/status`, {
    method: "PUT",
    token,
    body: { status, sortOrder, version },
  });
}

export async function fetchTaskComments(token, taskId, page = 1, size = 20) {
  const data = await request(
    `/api/tasks/${encodeURIComponent(taskId)}/comments?page=${encodeURIComponent(page)}&size=${encodeURIComponent(size)}`,
    { token },
  );
  if (!Number.isInteger(data?.page) || !Number.isInteger(data?.size)
      || !Number.isFinite(data?.total) || !Array.isArray(data?.items)) {
    throw new ApiError(200, "INVALID_RESPONSE", "评论列表格式异常，请稍后重试。");
  }
  return data;
}

export function createTaskComment(token, taskId, content) {
  return request(`/api/tasks/${encodeURIComponent(taskId)}/comments`, {
    method: "POST",
    token,
    body: { content },
  });
}

export function updateTaskComment(token, commentId, content) {
  return request(`/api/comments/${encodeURIComponent(commentId)}`, {
    method: "PUT",
    token,
    body: { content },
  });
}

export function deleteTaskComment(token, commentId) {
  return request(`/api/comments/${encodeURIComponent(commentId)}`, {
    method: "DELETE",
    token,
  });
}

export async function fetchNotifications(token, page = 1, size = 20, read = "all") {
  const data = await request(
    `/api/notifications?page=${encodeURIComponent(page)}&size=${encodeURIComponent(size)}&read=${encodeURIComponent(read)}`,
    { token },
  );
  if (!Number.isInteger(data?.page) || !Number.isInteger(data?.size)
      || !Number.isFinite(data?.total) || !Array.isArray(data?.items)) {
    throw new ApiError(200, "INVALID_RESPONSE", "通知列表格式异常，请稍后重试。");
  }
  return data;
}

export async function fetchNotificationUnreadCount(token) {
  const data = await request("/api/notifications/unread-count", { token });
  if (!Number.isInteger(data?.count) || data.count < 0) {
    throw new ApiError(200, "INVALID_RESPONSE", "通知数量格式异常，请稍后重试。");
  }
  return data.count;
}

export function markNotificationRead(token, notificationId) {
  return request(`/api/notifications/${encodeURIComponent(notificationId)}/read`, {
    method: "PUT",
    token,
  });
}

export function markAllNotificationsRead(token) {
  return request("/api/notifications/read-all", {
    method: "PUT",
    token,
  });
}

export async function fetchAdminUsers(
  token,
  { q = "", status = "ALL", page = 1, size = 20 } = {},
) {
  const query = [
    `q=${encodeURIComponent(q)}`,
    `status=${encodeURIComponent(status)}`,
    `page=${encodeURIComponent(page)}`,
    `size=${encodeURIComponent(size)}`,
  ].join("&");
  const data = await request(`/api/admin/users?${query}`, { token });
  if (!Number.isInteger(data?.page) || !Number.isInteger(data?.size)
      || !Number.isFinite(data?.total) || !Array.isArray(data?.items)) {
    throw new ApiError(200, "INVALID_RESPONSE", "管理员用户列表格式异常，请稍后重试。");
  }
  return data;
}

export function updateAdminUserStatus(token, userId, status) {
  return request(`/api/admin/users/${encodeURIComponent(userId)}/status`, {
    method: "PUT",
    token,
    body: { status },
  });
}

export async function resetAdminUserPassword(token, userId) {
  const data = await request(
    `/api/admin/users/${encodeURIComponent(userId)}/reset-password`,
    { method: "POST", token },
  );
  if (typeof data?.temporaryPassword !== "string"
      || data.temporaryPassword.length === 0
      || data.mustChangePassword !== true) {
    throw new ApiError(200, "INVALID_RESPONSE", "临时密码响应格式异常，请检查账号状态。");
  }
  return data;
}

export async function fetchAdminProjectOverview(token) {
  const data = await request("/api/admin/projects/overview", { token });
  const counts = data?.counts;
  if (!counts || !["total", "active", "archived", "deleted"]
    .every((key) => Number.isFinite(counts[key])) || !Array.isArray(data.projects)) {
    throw new ApiError(200, "INVALID_RESPONSE", "项目总览格式异常，请稍后重试。");
  }
  return data;
}

export function applyTaskUpdate(board, updatedTask) {
  const columns = board.columns.map((column) => ({
    ...column,
    tasks: column.tasks.filter((task) => task.id !== updatedTask.id),
  }));
  const target = columns.find((column) => column.status === updatedTask.status);
  if (!target) return board;
  target.tasks.push(updatedTask);
  target.tasks.sort((first, second) =>
    first.sortOrder - second.sortOrder || first.id - second.id);
  return {
    ...board,
    columns: columns.map((column) => ({ ...column, count: column.tasks.length })),
  };
}

export function applyTaskMovedEvent(board, event) {
  if (!board || Number(board.projectId) !== Number(event?.projectId)) {
    return { board, outcome: "ignored" };
  }
  const taskId = Number(event?.data?.taskId);
  const version = Number(event?.data?.version);
  const currentTask = board.columns.flatMap((column) => column.tasks)
    .find((task) => Number(task.id) === taskId);
  if (!currentTask) return { board, outcome: "snapshot-required" };
  if (!Number.isInteger(taskId) || !Number.isInteger(version)
      || !STATUS_ORDER.includes(event.data.status)
      || !Number.isFinite(Number(event.data.sortOrder))) {
    return { board, outcome: "snapshot-required" };
  }
  const currentVersion = Number(currentTask.version);
  if (version <= currentVersion) return { board, outcome: "ignored" };
  if (version !== currentVersion + 1) return { board, outcome: "snapshot-required" };

  return {
    board: applyTaskUpdate(board, {
      ...currentTask,
      status: event.data.status,
      sortOrder: Number(event.data.sortOrder),
      version,
    }),
    outcome: "applied",
  };
}

export function mergeBoardSnapshot(current, snapshot) {
  if (!snapshot || Number(current?.projectId) !== Number(snapshot.projectId)) return snapshot;
  let merged = snapshot;
  for (const task of current.columns.flatMap((column) => column.tasks)) {
    const serverTask = snapshot.columns.flatMap((column) => column.tasks)
      .find((candidate) => Number(candidate.id) === Number(task.id));
    if (serverTask && Number(task.version) > Number(serverTask.version)) {
      merged = applyTaskUpdate(merged, task);
    }
  }
  return merged;
}

export function nextSortOrder(column) {
  return Math.max(0, ...column.tasks.map((task) => Number(task.sortOrder) || 0)) + 10;
}

export function statusLabel(status) {
  return ({ TODO: "待处理", DOING: "进行中", DONE: "已完成" })[status] ?? status;
}

export function isKnownBoardStatus(status) {
  return STATUS_ORDER.includes(status);
}
