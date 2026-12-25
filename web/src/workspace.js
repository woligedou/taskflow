import { ApiError } from "./auth.js";

const STATUS_ORDER = ["TODO", "DOING", "DONE"];

async function request(path, { method = "GET", token, body, expectedStatus } = {}) {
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
  if (expectedStatus && response.status !== expectedStatus) {
    throw new ApiError(response.status, "INVALID_RESPONSE", "工作区服务返回状态异常。");
  }
  return envelope.data;
}

const JAVA_EDGE_WHITESPACE = /^[\u0009-\u000d\u001c-\u0020\u1680\u2000-\u2006\u2008-\u200a\u2028\u2029\u205f\u3000]+|[\u0009-\u000d\u001c-\u0020\u1680\u2000-\u2006\u2008-\u200a\u2028\u2029\u205f\u3000]+$/gu;
const PROJECT_CONTROL_CHARACTERS = /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/u;
const PROJECT_USERNAME_WHITESPACE = /[\u0009-\u000d\u001c-\u0020\u1680\u2000-\u2006\u2008-\u200a\u2028\u2029\u205f\u3000]/u;

function normalizeProjectText(value) {
  return value.replace(JAVA_EDGE_WHITESPACE, "").normalize("NFC");
}

export async function createProject(token, fields) {
  if (!token || !fields || typeof fields.name !== "string") {
    throw new ApiError(0, "VALIDATION_ERROR", "请输入项目名称。");
  }

  const name = normalizeProjectText(fields.name);
  const description = fields.description == null
    ? ""
    : typeof fields.description === "string" ? normalizeProjectText(fields.description) : null;
  const color = fields.color == null
    ? "#4F7CAC"
    : typeof fields.color === "string" ? fields.color.trim().toUpperCase() : "";
  if (!name
      || Array.from(name).length > 30
      || PROJECT_CONTROL_CHARACTERS.test(name)
      || description === null
      || Array.from(description).length > 2000
      || PROJECT_CONTROL_CHARACTERS.test(description)
      || !/^#[0-9A-F]{6}$/u.test(color)) {
    throw new ApiError(
      0,
      "VALIDATION_ERROR",
      "项目名称需为 1 到 30 个字符，描述不超过 2000 个字符，并选择有效颜色。",
    );
  }

  const data = await request("/api/projects", {
    method: "POST",
    token,
    body: { name, description, color },
    expectedStatus: 201,
  });
  const project = data?.project;
  if (!Number.isSafeInteger(project?.id) || project.id < 1
      || project.status !== "ACTIVE" || !Number.isSafeInteger(project?.owner?.id)
      || project.memberCount !== 1) {
    throw new ApiError(201, "INVALID_RESPONSE", "创建项目的响应格式异常，请刷新项目列表。");
  }
  return project;
}

export async function addProjectMember(token, projectId, value) {
  if (!token || !Number.isSafeInteger(projectId) || projectId < 1 || typeof value !== "string") {
    throw new ApiError(0, "VALIDATION_ERROR", "请输入有效的项目和用户名。");
  }

  const username = normalizeProjectText(value);
  if (!username
      || Array.from(username).length > 64
      || PROJECT_USERNAME_WHITESPACE.test(username)
      || PROJECT_CONTROL_CHARACTERS.test(username)) {
    throw new ApiError(
      0,
      "VALIDATION_ERROR",
      "用户名需为 1 到 64 个字符，且不能包含空白或控制字符。",
    );
  }

  const member = await request(`/api/projects/${encodeURIComponent(projectId)}/members`, {
    method: "POST",
    token,
    body: { username },
    expectedStatus: 201,
  });
  if (!Number.isSafeInteger(member?.userId) || member.userId < 1
      || member.username !== username
      || typeof member.nickname !== "string"
      || member.projectRole !== "MEMBER") {
    throw new ApiError(201, "INVALID_RESPONSE", "成员添加结果格式异常，请刷新项目后重试。");
  }
  return member;
}

export async function fetchProjectMembers(token, projectId) {
  if (!token || !Number.isSafeInteger(projectId) || projectId < 1) {
    throw new ApiError(0, "VALIDATION_ERROR", "请输入有效的项目。");
  }

  const detail = await request(`/api/projects/${encodeURIComponent(projectId)}`, { token });
  if (detail?.project?.id !== projectId || !Array.isArray(detail.members)
      || detail.members.some((member) =>
        !Number.isSafeInteger(member?.userId)
        || member.userId < 1
        || typeof member.username !== "string"
        || typeof member.nickname !== "string"
        || !["OWNER", "MEMBER"].includes(member.projectRole))) {
    throw new ApiError(200, "INVALID_RESPONSE", "项目成员列表格式异常，请刷新项目后重试。");
  }
  return detail.members;
}

export async function createTask(token, projectId, fields) {
  if (!token || !Number.isSafeInteger(projectId) || projectId < 1
      || !fields || typeof fields.title !== "string") {
    throw new ApiError(0, "VALIDATION_ERROR", "请输入有效的项目和任务标题。");
  }

  const title = normalizeProjectText(fields.title);
  const description = fields.description == null
    ? ""
    : typeof fields.description === "string" ? fields.description.normalize("NFC") : null;
  const priority = fields.priority == null || fields.priority === ""
    ? "MEDIUM"
    : typeof fields.priority === "string" ? fields.priority.trim().toUpperCase() : "";
  const rawDueAt = fields.dueAt == null
    ? ""
    : typeof fields.dueAt === "string" ? normalizeProjectText(fields.dueAt) : null;
  const dueHasTime = fields.dueHasTime == null ? false : fields.dueHasTime;
  const dueAt = rawDueAt || null;
  const assigneeUserIds = fields.assigneeUserIds == null ? [] : fields.assigneeUserIds;
  const descriptionControlCharacters = /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/u;

  if (!title
      || Array.from(title).length > 100
      || PROJECT_CONTROL_CHARACTERS.test(title)
      || description === null
      || Array.from(description).length > 2000
      || descriptionControlCharacters.test(description)
      || !["LOW", "MEDIUM", "HIGH"].includes(priority)
      || typeof dueHasTime !== "boolean"
      || rawDueAt === null
      || (dueAt && !(dueHasTime
        ? /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/u.test(dueAt)
        : /^\d{4}-\d{2}-\d{2}$/u.test(dueAt)))
      || (!dueAt && dueHasTime)
      || !Array.isArray(assigneeUserIds)
      || assigneeUserIds.length > 5
      || assigneeUserIds.some((id) => !Number.isSafeInteger(id) || id < 1)
      || new Set(assigneeUserIds).size !== assigneeUserIds.length) {
    throw new ApiError(0, "VALIDATION_ERROR", "任务字段或负责人列表不符合要求。");
  }

  const task = await request(`/api/projects/${encodeURIComponent(projectId)}/tasks`, {
    method: "POST",
    token,
    body: {
      title,
      description,
      priority,
      dueAt,
      dueHasTime,
      assigneeUserIds,
    },
    expectedStatus: 201,
  });
  const taskAssignees = task?.assignees;
  const actualAssigneeIds = Array.isArray(taskAssignees)
    ? taskAssignees.map((assignee) => assignee?.userId)
    : [];
  const expectedAssigneeIds = new Set(assigneeUserIds);
  const actualAssigneeIdSet = new Set(actualAssigneeIds);
  if (!Number.isSafeInteger(task?.id) || task.id < 1
      || task.projectId !== projectId
      || task.title !== title
      || task.description !== description
      || task.priority !== priority
      || task.status !== "TODO"
      || task.dueAt !== dueAt
      || task.dueHasTime !== dueHasTime
      || task.version !== 1
      || !Array.isArray(taskAssignees)
      || taskAssignees.some((assignee) =>
        !Number.isSafeInteger(assignee?.userId)
        || assignee.userId < 1
        || typeof assignee.username !== "string"
        || typeof assignee.nickname !== "string")
      || actualAssigneeIds.length !== assigneeUserIds.length
      || actualAssigneeIdSet.size !== actualAssigneeIds.length
      || expectedAssigneeIds.size !== actualAssigneeIdSet.size
      || actualAssigneeIds.some((id) => !expectedAssigneeIds.has(id))) {
    throw new ApiError(201, "INVALID_RESPONSE", "创建任务的响应格式异常，请刷新看板后重试。");
  }
  return task;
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

export async function fetchAccessInfo(token) {
  const data = await request("/api/access-info", { token });
  return {
    url: typeof data?.url === "string" ? data.url : "",
    port: Number(data?.port) || 8082,
    candidates: Array.isArray(data?.candidates) ? data.candidates : [],
  };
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

export async function askAi(token, question) {
  if (!token || typeof question !== "string") {
    throw new ApiError(0, "VALIDATION_ERROR", "请输入任务协作问题。");
  }

  const normalizedQuestion = normalizeProjectText(question);
  if (!normalizedQuestion
      || Array.from(normalizedQuestion).length > 2_000
      || PROJECT_CONTROL_CHARACTERS.test(normalizedQuestion)) {
    throw new ApiError(
      0,
      "VALIDATION_ERROR",
      "问题需为 1 到 2000 个字符，且不能包含控制字符。",
    );
  }

  const data = await request("/api/ai/ask", {
    method: "POST",
    token,
    body: { question: normalizedQuestion },
    expectedStatus: 200,
  });
  if (typeof data?.answer !== "string"
      || !data.answer.trim()
      || typeof data?.model !== "string"
      || !data.model.trim()) {
    throw new ApiError(200, "INVALID_RESPONSE", "AI 助手返回格式异常，请稍后重试。");
  }
  return {
    answer: data.answer,
    model: data.model,
  };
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
