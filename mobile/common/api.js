const PROJECT_PAGE_SIZE = 100;
const BOARD_CONCURRENCY = 4;
const STATUS_ORDER = { TODO: 0, DOING: 1, DONE: 2 };

export class MobileApiError extends Error {
  constructor(status, code, message, data) {
    super(message);
    this.name = "MobileApiError";
    this.status = status;
    this.code = code;
    this.data = data;
  }
}

function isPrivateIpv4(hostname) {
  const match = hostname.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
  if (!match) return false;
  const octets = match.slice(1).map(Number);
  if (octets.join(".") !== hostname || octets.some((octet) => octet > 255)) return false;
  return octets[0] === 10
    || (octets[0] === 172 && octets[1] >= 16 && octets[1] <= 31)
    || (octets[0] === 192 && octets[1] === 168);
}

export function normalizeBackendUrl(value) {
  // App-Plus may not provide the browser URL API. Accept only a private IPv4 origin.
  const input = typeof value === "string" ? value.trim() : "";
  const match = /^(https?):\/\/([\d.]+)(?::([1-9]\d{0,4}))?\/?$/i.exec(input);
  if (!match || !isPrivateIpv4(match[2]) || Number(match[3]) > 65535) {
    throw new MobileApiError(0, "INVALID_BACKEND_URL", "请输入电脑局域网 IPv4 地址及可选端口。");
  }
  const [, scheme, host, port] = match;
  const protocol = scheme.toLowerCase();
  const defaultPort = protocol === "https" ? "443" : "80";
  return `${protocol}://${host}${port && port !== defaultPort ? `:${port}` : ""}`;
}

export function extractBackendOrigin(raw) {
  const text = typeof raw === "string" ? raw.trim() : "";
  // App-Plus may not provide browser URL. Extract scheme://host:port and apply strict private IPv4 validation.
  const match = /^(https?):\/\/([^\s/:?#]+)(?::([1-9]\d{0,4}))?(?:[/?#][^\s]*)?$/i.exec(text);
  if (!match) return null;
  const origin = `${match[1].toLowerCase()}://${match[2]}${match[3] ? `:${match[3]}` : ""}`;
  try {
    return normalizeBackendUrl(origin);
  } catch {
    return null;
  }
}

export function readSessionContext() {
  const saved = uni.getStorageSync("taskflowMobileSession");
  if (typeof saved?.token !== "string" || !saved.token) return null;
  try {
    const backendUrl = normalizeBackendUrl(uni.getStorageSync("taskflowBackendUrl"));
    // Never replay a token if its original server is unknown or has changed.
    return saved.backendUrl === backendUrl ? { backendUrl, token: saved.token } : null;
  } catch {
    return null;
  }
}

export function requestJson(baseUrl, path, { method = "GET", token, data } = {}) {
  return new Promise((resolve, reject) => {
    const runtime = typeof uni === "undefined" ? null : uni;
    if (!runtime || typeof runtime.request !== "function") {
      reject(new MobileApiError(0, "RUNTIME_UNAVAILABLE", "移动端网络服务尚未就绪。"));
      return;
    }
    const header = { Accept: "application/json" };
    if (token) header.Authorization = `Bearer ${token}`;
    if (data !== undefined) header["Content-Type"] = "application/json";

    runtime.request({
      url: `${baseUrl}${path}`,
      method,
      header,
      data,
      timeout: 10000,
      success(response) {
        const envelope = response.data;
        if (response.statusCode < 200
            || response.statusCode >= 300
            || envelope?.code !== "OK") {
          reject(new MobileApiError(
            response.statusCode,
            envelope?.code ?? "INVALID_RESPONSE",
            envelope?.message || "请求未能完成，请稍后重试。",
            envelope?.data,
          ));
          return;
        }
        resolve(envelope.data);
      },
      fail() {
        reject(new MobileApiError(0, "NETWORK_ERROR", "无法连接电脑端服务，请检查局域网地址和网络。"));
      },
    });
  });
}

export function signIn(baseUrl, username, password) {
  return requestJson(baseUrl, "/api/auth/login", {
    method: "POST",
    data: { username, password, rememberMe: false },
  });
}

export function signOut(baseUrl, token) {
  return requestJson(baseUrl, "/api/auth/logout", { method: "POST", token });
}

export async function fetchCurrentUser(baseUrl, token) {
  const data = await requestJson(baseUrl, "/api/users/me", { token });
  return data.user;
}

export function parseTaskId(value) {
  if (typeof value === "number") {
    return Number.isSafeInteger(value) && value > 0 ? value : null;
  }
  if (typeof value !== "string" || !/^[1-9]\d*$/.test(value)) return null;
  const taskId = Number(value);
  return Number.isSafeInteger(taskId) ? taskId : null;
}

function isValidTaskSummary(data, taskId) {
  const validAssignees = Array.isArray(data?.assignees)
    && data.assignees.every((assignee) =>
      parseTaskId(assignee?.userId) !== null
      && typeof assignee.username === "string"
      && (assignee.nickname === null || typeof assignee.nickname === "string"));
  return parseTaskId(data?.id) === taskId
    && parseTaskId(data?.projectId) !== null
    && typeof data?.title === "string"
    && typeof data?.description === "string"
    && ["TODO", "DOING", "DONE"].includes(data?.status)
    && ["LOW", "MEDIUM", "HIGH"].includes(data?.priority)
    && (data?.dueAt === null || typeof data?.dueAt === "string")
    && typeof data?.dueHasTime === "boolean"
    && Number.isSafeInteger(data?.sortOrder)
    && data.sortOrder >= 0
    && Number.isSafeInteger(data?.version)
    && data.version > 0
    && validAssignees;
}

function requireValidTaskSummary(data, taskId) {
  if (!isValidTaskSummary(data, taskId)) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "任务详情格式异常，请稍后重试。");
  }
  return data;
}

function requireTaskFieldVersion(version) {
  if (!Number.isSafeInteger(version) || version < 1) {
    throw new MobileApiError(0, "INVALID_TASK_VERSION", "任务版本无效，请刷新任务后重试。");
  }
}

function normalizeTaskTitle(value) {
  if (typeof value !== "string") {
    throw new MobileApiError(0, "INVALID_TASK_FIELDS", "任务标题必须是文本。");
  }
  const title = stripJavaWhitespace(value).normalize("NFC");
  if (Array.from(title).length < 1
      || Array.from(title).length > 100
      || /[\u0000-\u001f\u007f-\u009f]/u.test(title)) {
    throw new MobileApiError(0, "INVALID_TASK_FIELDS", "任务标题需为 1-100 个字符，且不能包含控制字符。");
  }
  return title;
}

function normalizeTaskDescription(value) {
  if (typeof value !== "string") {
    throw new MobileApiError(0, "INVALID_TASK_FIELDS", "任务描述必须是文本。");
  }
  const description = value.normalize("NFC");
  if (Array.from(description).length > 2000
      || Array.from(description).some((character) => {
        const codePoint = character.codePointAt(0);
        return (codePoint <= 0x1f || (codePoint >= 0x7f && codePoint <= 0x9f))
          && ![0x09, 0x0a, 0x0d].includes(codePoint);
      })) {
    throw new MobileApiError(0, "INVALID_TASK_FIELDS", "任务描述最多 2000 个字符，可包含换行和制表符。");
  }
  return description;
}

function normalizeTaskDue(dueAt, dueHasTime) {
  if (typeof dueHasTime !== "boolean") {
    throw new MobileApiError(0, "INVALID_TASK_FIELDS", "截止时间格式无效。");
  }
  if (dueAt === null || dueAt === "") {
    if (dueHasTime) {
      throw new MobileApiError(0, "INVALID_TASK_FIELDS", "有时刻截止时间不能为空。");
    }
    return { dueAt: null, dueHasTime: false };
  }
  if (typeof dueAt !== "string") {
    throw new MobileApiError(0, "INVALID_TASK_FIELDS", "截止时间格式无效。");
  }
  const normalized = dueAt.trim();
  const datePattern = /^\d{4}-\d{2}-\d{2}$/u;
  const dateTimePattern = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/u;
  if ((dueHasTime && !dateTimePattern.test(normalized))
      || (!dueHasTime && !datePattern.test(normalized))) {
    throw new MobileApiError(0, "INVALID_TASK_FIELDS", "截止时间格式无效。");
  }
  const probe = dueHasTime ? `${normalized}:00` : `${normalized}T23:59:00`;
  const parsed = new Date(`${probe}Z`);
  if (Number.isNaN(parsed.getTime())
      || parsed.toISOString().slice(0, dueHasTime ? 16 : 10) !== normalized) {
    throw new MobileApiError(0, "INVALID_TASK_FIELDS", "截止时间格式无效。");
  }
  return { dueAt: normalized, dueHasTime };
}

function normalizeTaskPriority(value) {
  const priority = typeof value === "string" ? value.trim().toUpperCase() : "";
  if (!["LOW", "MEDIUM", "HIGH"].includes(priority)) {
    throw new MobileApiError(0, "INVALID_TASK_FIELDS", "任务优先级无效。");
  }
  return priority;
}

function requireMatchingTaskFields(task, fields) {
  if (task.title !== fields.title
      || task.description !== fields.description
      || task.priority !== fields.priority
      || task.dueAt !== fields.dueAt
      || task.dueHasTime !== fields.dueHasTime) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "任务字段更新响应与请求不一致。");
  }
  return task;
}

export async function updateTaskFields(
  baseUrl,
  token,
  taskId,
  { title, description, priority, dueAt, dueHasTime, version } = {},
) {
  const normalizedId = parseTaskId(taskId);
  if (normalizedId === null) {
    throw new MobileApiError(0, "INVALID_TASK_ID", "任务链接无效，请返回后重新打开。");
  }
  const fields = {
    title: normalizeTaskTitle(title),
    description: normalizeTaskDescription(description),
    priority: normalizeTaskPriority(priority),
    ...normalizeTaskDue(dueAt, dueHasTime),
  };
  requireTaskFieldVersion(version);
  const data = await requestJson(
    baseUrl,
    `/api/tasks/${encodeURIComponent(normalizedId)}`,
    { method: "PUT", token, data: { ...fields, version } },
  );
  const task = requireValidTaskSummary(data, normalizedId);
  if (task.version !== version + 1) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "任务字段更新版本响应异常。");
  }
  return requireMatchingTaskFields(task, fields);
}

export async function updateTaskAssignees(baseUrl, token, taskId, userIds, version) {
  const normalizedId = parseTaskId(taskId);
  if (normalizedId === null) {
    throw new MobileApiError(0, "INVALID_TASK_ID", "任务链接无效，请返回后重新打开。");
  }
  if (!Array.isArray(userIds)
      || userIds.length > 5
      || userIds.some((userId) => !Number.isSafeInteger(userId) || userId <= 0)
      || new Set(userIds).size !== userIds.length) {
    throw new MobileApiError(0, "INVALID_ASSIGNEES", "任务负责人最多 5 人且不能重复。");
  }
  requireTaskFieldVersion(version);
  const data = await requestJson(
    baseUrl,
    `/api/tasks/${encodeURIComponent(normalizedId)}/assignees`,
    { method: "PUT", token, data: { userIds, version } },
  );
  const task = requireValidTaskSummary(data, normalizedId);
  const actualIds = task.assignees.map((assignee) => Number(assignee.userId));
  if (task.version !== version + 1
      || actualIds.length !== userIds.length
      || actualIds.some((userId, index) => userId !== userIds[index])) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "任务负责人更新响应与请求不一致。");
  }
  return task;
}

export async function searchProjectMembers(baseUrl, token, projectId, query) {
  const normalizedProjectId = parseTaskId(projectId);
  if (normalizedProjectId === null || typeof query !== "string") {
    throw new MobileApiError(0, "INVALID_MEMBER_QUERY", "成员搜索条件无效。");
  }
  const normalizedQuery = stripJavaWhitespace(query).normalize("NFC");
  if (Array.from(normalizedQuery).length < 1
      || Array.from(normalizedQuery).length > 64
      || /[\u0000-\u001f\u007f-\u009f]/u.test(normalizedQuery)) {
    throw new MobileApiError(0, "INVALID_MEMBER_QUERY", "成员搜索条件需为 1-64 个字符。");
  }
  const data = await requestJson(
    baseUrl,
    `/api/projects/${encodeURIComponent(normalizedProjectId)}/members/search?q=${encodeURIComponent(normalizedQuery)}`,
    { token },
  );
  if (!Array.isArray(data?.items)
      || data.items.length > 20
      || !data.items.every((member) =>
        parseTaskId(member?.id) !== null
        && typeof member.username === "string"
        && (member.nickname === null || typeof member.nickname === "string"))) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "项目成员搜索响应格式异常。");
  }
  return data.items;
}

function isValidNotification(item) {
  return parseTaskId(item?.id) !== null
    && (item.actorId === null || parseTaskId(item.actorId) !== null)
    && (item.actorNickname === null || typeof item.actorNickname === "string")
    && typeof item.type === "string"
    && typeof item.content === "string"
    && ["PROJECT", "TASK"].includes(item.targetType)
    && parseTaskId(item.projectId) !== null
    && (item.taskId === null || parseTaskId(item.taskId) !== null)
    && typeof item.isRead === "boolean"
    && typeof item.createdAt === "string"
    && (item.readAt === null || typeof item.readAt === "string");
}

export async function fetchNotifications(baseUrl, token, page = 1, size = 20, read = "all") {
  if (!Number.isSafeInteger(page) || page < 1
      || !Number.isSafeInteger(size) || size < 1 || size > 100
      || !["all", "read", "unread"].includes(read)) {
    throw new MobileApiError(0, "INVALID_NOTIFICATION_QUERY", "通知筛选或分页参数无效。");
  }
  const data = await requestJson(
    baseUrl,
    `/api/notifications?page=${page}&size=${size}&read=${encodeURIComponent(read)}`,
    { token },
  );
  if (data?.page !== page
      || data?.size !== size
      || !Number.isSafeInteger(data?.total)
      || data.total < 0
      || !Array.isArray(data?.items)
      || data.items.length > size
      || !data.items.every(isValidNotification)) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "通知列表数据格式异常。");
  }
  return data;
}

export async function fetchNotificationUnreadCount(baseUrl, token) {
  const data = await requestJson(baseUrl, "/api/notifications/unread-count", { token });
  if (!Number.isSafeInteger(data?.count) || data.count < 0) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "未读通知数量格式异常。");
  }
  return data.count;
}

export async function markNotificationRead(baseUrl, token, notificationId) {
  const normalizedId = parseTaskId(notificationId);
  if (normalizedId === null) {
    throw new MobileApiError(0, "INVALID_NOTIFICATION_ID", "通知编号无效。");
  }
  const data = await requestJson(
    baseUrl,
    `/api/notifications/${encodeURIComponent(normalizedId)}/read`,
    { method: "PUT", token },
  );
  if (parseTaskId(data?.id) !== normalizedId
      || data?.isRead !== true
      || (data.readAt !== null && typeof data.readAt !== "string")) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "通知已读响应格式异常。");
  }
  return data;
}

export async function markAllNotificationsRead(baseUrl, token) {
  const data = await requestJson(
    baseUrl,
    "/api/notifications/read-all",
    { method: "PUT", token },
  );
  if (!Number.isSafeInteger(data?.updatedCount) || data.updatedCount < 0) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "全部已读响应格式异常。");
  }
  return data;
}

export async function fetchTaskDetail(baseUrl, token, taskId) {
  const normalizedId = parseTaskId(taskId);
  if (normalizedId === null) {
    throw new MobileApiError(0, "INVALID_TASK_ID", "任务链接无效，请返回后重新打开。");
  }
  const data = await requestJson(
    baseUrl,
    `/api/tasks/${encodeURIComponent(normalizedId)}`,
    { token },
  );
  return requireValidTaskSummary(data, normalizedId);
}

export async function updateTaskStatus(baseUrl, token, taskId, status, sortOrder, version) {
  const normalizedId = parseTaskId(taskId);
  if (normalizedId === null) {
    throw new MobileApiError(0, "INVALID_TASK_ID", "任务链接无效，请返回后重新打开。");
  }
  if (!["TODO", "DOING", "DONE"].includes(status)
      || !Number.isSafeInteger(sortOrder)
      || sortOrder < 0
      || !Number.isSafeInteger(version)
      || version < 1) {
    throw new MobileApiError(0, "INVALID_TASK_UPDATE", "任务状态更新参数无效。");
  }

  const data = await requestJson(
    baseUrl,
    `/api/tasks/${encodeURIComponent(normalizedId)}/status`,
    { method: "PUT", token, data: { status, sortOrder, version } },
  );
  const updated = requireValidTaskSummary(data, normalizedId);
  if (updated.status !== status
      || updated.sortOrder !== sortOrder
      || updated.version !== version + 1) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "状态更新响应与请求不一致。");
  }
  return updated;
}

export async function createTask(baseUrl, token, projectId, fields) {
  const title = typeof fields?.title === "string"
    ? stripJavaWhitespace(fields.title).normalize("NFC") : "";
  if (!Number.isSafeInteger(projectId) || projectId < 1
      || !title || Array.from(title).length > 100) {
    throw new MobileApiError(0, "VALIDATION_ERROR", "请输入有效的任务标题（1–100 字）。");
  }
  const assigneeUserIds = Array.isArray(fields?.assigneeUserIds) ? fields.assigneeUserIds : [];
  if (assigneeUserIds.length > 5
      || assigneeUserIds.some((id) => !Number.isSafeInteger(id) || id < 1)
      || new Set(assigneeUserIds).size !== assigneeUserIds.length) {
    throw new MobileApiError(0, "VALIDATION_ERROR", "负责人列表不符合要求。");
  }
  return requestJson(
    baseUrl,
    `/api/projects/${encodeURIComponent(projectId)}/tasks`,
    {
      method: "POST",
      token,
      data: {
        title,
        description: "",
        priority: "MEDIUM",
        dueAt: null,
        dueHasTime: false,
        assigneeUserIds,
      },
    },
  );
}

function stripJavaWhitespace(value) {
  return value.replace(
    /^[\u0009-\u000d\u001c-\u0020\u1680\u2000-\u2006\u2008-\u200a\u2028\u2029\u205f\u3000]+|[\u0009-\u000d\u001c-\u0020\u1680\u2000-\u2006\u2008-\u200a\u2028\u2029\u205f\u3000]+$/gu,
    "",
  );
}

export function normalizeChecklistContent(value) {
  if (typeof value !== "string") {
    throw new MobileApiError(0, "INVALID_CHECKLIST_CONTENT", "清单内容必须是文本。");
  }
  const content = stripJavaWhitespace(value).normalize("NFC");
  const codePointLength = Array.from(content).length;
  if (codePointLength < 1
      || codePointLength > 100
      || /[\u0000-\u001f\u007f-\u009f]/u.test(content)) {
    throw new MobileApiError(
      0,
      "INVALID_CHECKLIST_CONTENT",
      "清单内容需为 1-100 个字符，且不能包含控制字符。",
    );
  }
  return content;
}

export function normalizeTaskCommentContent(value) {
  if (typeof value !== "string") {
    throw new MobileApiError(0, "INVALID_COMMENT_CONTENT", "评论内容必须是文本。");
  }
  const content = stripJavaWhitespace(value).normalize("NFC");
  const codePoints = Array.from(content);
  if (codePoints.length < 1
      || codePoints.length > 500
      || codePoints.some((character) => {
        const codePoint = character.codePointAt(0);
        return (codePoint <= 0x1f || (codePoint >= 0x7f && codePoint <= 0x9f))
          && ![0x09, 0x0a, 0x0d].includes(codePoint);
      })) {
    throw new MobileApiError(
      0,
      "INVALID_COMMENT_CONTENT",
      "评论内容需为 1-500 个字符，可包含换行和制表符。",
    );
  }
  return content;
}

function isValidTaskComment(comment, taskId) {
  let normalizedContent = null;
  if (typeof comment?.content === "string") {
    try {
      normalizedContent = normalizeTaskCommentContent(comment.content);
    } catch {
      return false;
    }
  }
  return parseTaskId(comment?.id) !== null
    && parseTaskId(comment?.taskId) === taskId
    && parseTaskId(comment?.userId) !== null
    && typeof comment?.username === "string"
    && (comment?.nickname === null || typeof comment?.nickname === "string")
    && typeof comment?.content === "string"
    && normalizedContent === comment.content
    && (comment?.editedAt === null || typeof comment?.editedAt === "string")
    && typeof comment?.createdAt === "string"
    && typeof comment?.updatedAt === "string";
}

function requireValidTaskComment(data, taskId) {
  if (!isValidTaskComment(data, taskId)) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "任务评论数据格式异常，请稍后重试。");
  }
  return data;
}

export async function fetchTaskComments(baseUrl, token, taskId, page = 1, size = 20) {
  const normalizedId = parseTaskId(taskId);
  if (normalizedId === null
      || !Number.isSafeInteger(page)
      || page < 1
      || !Number.isSafeInteger(size)
      || size < 1
      || size > 100) {
    throw new MobileApiError(0, "INVALID_COMMENT_PAGE", "评论分页参数无效。");
  }
  const data = await requestJson(
    baseUrl,
    `/api/tasks/${encodeURIComponent(normalizedId)}/comments?page=${page}&size=${size}`,
    { token },
  );
  if (data?.page !== page
      || data?.size !== size
      || !Number.isSafeInteger(data?.total)
      || data.total < 0
      || !Array.isArray(data?.items)
      || data.items.length > size
      || !data.items.every((comment) => isValidTaskComment(comment, normalizedId))
      || new Set(data.items.map((comment) => comment.id)).size !== data.items.length) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "任务评论分页数据格式异常。");
  }
  return data;
}

export async function createTaskComment(baseUrl, token, taskId, content) {
  const normalizedId = parseTaskId(taskId);
  if (normalizedId === null) {
    throw new MobileApiError(0, "INVALID_TASK_ID", "任务链接无效，请返回后重新打开。");
  }
  const normalizedContent = normalizeTaskCommentContent(content);
  const data = await requestJson(
    baseUrl,
    `/api/tasks/${encodeURIComponent(normalizedId)}/comments`,
    { method: "POST", token, data: { content: normalizedContent } },
  );
  const comment = requireValidTaskComment(data, normalizedId);
  if (comment.content !== normalizedContent) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "评论新增响应与请求不一致。");
  }
  return comment;
}

export async function updateTaskComment(baseUrl, token, taskId, commentId, content) {
  const normalizedTaskId = parseTaskId(taskId);
  const normalizedCommentId = parseTaskId(commentId);
  if (normalizedTaskId === null || normalizedCommentId === null) {
    throw new MobileApiError(0, "INVALID_COMMENT_ID", "评论编号无效。");
  }
  const normalizedContent = normalizeTaskCommentContent(content);
  const data = await requestJson(
    baseUrl,
    `/api/comments/${encodeURIComponent(normalizedCommentId)}`,
    { method: "PUT", token, data: { content: normalizedContent } },
  );
  const comment = requireValidTaskComment(data, normalizedTaskId);
  if (comment.id !== normalizedCommentId || comment.content !== normalizedContent) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "评论更新响应与请求不一致。");
  }
  return comment;
}

export async function deleteTaskComment(baseUrl, token, taskId, commentId) {
  const normalizedTaskId = parseTaskId(taskId);
  const normalizedCommentId = parseTaskId(commentId);
  if (normalizedTaskId === null || normalizedCommentId === null) {
    throw new MobileApiError(0, "INVALID_COMMENT_ID", "评论编号无效。");
  }
  const data = await requestJson(
    baseUrl,
    `/api/comments/${encodeURIComponent(normalizedCommentId)}`,
    { method: "DELETE", token },
  );
  if (parseTaskId(data?.commentId) !== normalizedCommentId
      || parseTaskId(data?.taskId) !== normalizedTaskId
      || data?.deleted !== true) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "评论删除响应格式异常。");
  }
  return data;
}

function requireTaskVersion(version) {
  if (!Number.isSafeInteger(version) || version < 1) {
    throw new MobileApiError(0, "INVALID_TASK_VERSION", "任务版本无效，请刷新任务后重试。");
  }
}

function isValidChecklistItem(item, taskId) {
  let normalizedContent = null;
  if (typeof item?.content === "string") {
    try {
      normalizedContent = normalizeChecklistContent(item.content);
    } catch {
      return false;
    }
  }
  return parseTaskId(item?.id) !== null
    && parseTaskId(item?.taskId) === taskId
    && typeof item?.content === "string"
    && normalizedContent === item.content
    && typeof item?.isDone === "boolean"
    && Number.isSafeInteger(item?.sortOrder)
    && item.sortOrder >= 0
    && typeof item?.createdAt === "string"
    && typeof item?.updatedAt === "string";
}

function requireValidChecklist(data, taskId) {
  const items = data?.items;
  if (parseTaskId(data?.taskId) !== taskId
      || !Number.isSafeInteger(data?.taskVersion)
      || data.taskVersion < 1
      || !Array.isArray(items)
      || items.length > 20
      || !items.every((item) => isValidChecklistItem(item, taskId))
      || new Set(items.map((item) => item.id)).size !== items.length) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "任务清单数据格式异常，请稍后重试。");
  }
  return data;
}

function requireValidChecklistMutation(data, taskId, version) {
  if (parseTaskId(data?.taskId) !== taskId
      || data?.taskVersion !== version + 1
      || !isValidChecklistItem(data?.item, taskId)) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "任务清单更新响应格式异常。");
  }
  return data;
}

export async function fetchTaskChecklist(baseUrl, token, taskId) {
  const normalizedId = parseTaskId(taskId);
  if (normalizedId === null) {
    throw new MobileApiError(0, "INVALID_TASK_ID", "任务链接无效，请返回后重新打开。");
  }
  const data = await requestJson(
    baseUrl,
    `/api/tasks/${encodeURIComponent(normalizedId)}/checklist`,
    { token },
  );
  return requireValidChecklist(data, normalizedId);
}

export async function createTaskChecklistItem(baseUrl, token, taskId, content, version) {
  const normalizedId = parseTaskId(taskId);
  if (normalizedId === null) {
    throw new MobileApiError(0, "INVALID_TASK_ID", "任务链接无效，请返回后重新打开。");
  }
  const normalizedContent = normalizeChecklistContent(content);
  requireTaskVersion(version);
  const data = await requestJson(
    baseUrl,
    `/api/tasks/${encodeURIComponent(normalizedId)}/checklist`,
    {
      method: "POST",
      token,
      data: { content: normalizedContent, version },
    },
  );
  const result = requireValidChecklistMutation(data, normalizedId, version);
  if (result.item.content !== normalizedContent) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "清单新增响应与请求不一致。");
  }
  return result;
}

export async function updateTaskChecklistItem(
  baseUrl,
  token,
  taskId,
  itemId,
  { content, isDone, sortOrder, version } = {},
) {
  const normalizedTaskId = parseTaskId(taskId);
  const normalizedId = parseTaskId(itemId);
  if (normalizedTaskId === null || normalizedId === null) {
    throw new MobileApiError(0, "INVALID_CHECKLIST_ITEM_ID", "清单项目编号无效。");
  }
  const normalizedContent = normalizeChecklistContent(content);
  if (typeof isDone !== "boolean"
      || !Number.isSafeInteger(sortOrder)
      || sortOrder < 0) {
    throw new MobileApiError(0, "INVALID_CHECKLIST_UPDATE", "清单更新参数无效。");
  }
  requireTaskVersion(version);
  const data = await requestJson(
    baseUrl,
    `/api/checklist/${encodeURIComponent(normalizedId)}`,
    {
      method: "PUT",
      token,
      data: {
        content: normalizedContent,
        isDone,
        sortOrder,
        version,
      },
    },
  );
  const result = requireValidChecklistMutation(data, normalizedTaskId, version);
  if (result.item.content !== normalizedContent
      || result.item.isDone !== isDone
      || result.item.sortOrder !== sortOrder) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "清单更新响应与请求不一致。");
  }
  return result;
}

export async function deleteTaskChecklistItem(baseUrl, token, taskId, itemId, version) {
  const normalizedTaskId = parseTaskId(taskId);
  const normalizedId = parseTaskId(itemId);
  if (normalizedTaskId === null || normalizedId === null) {
    throw new MobileApiError(0, "INVALID_CHECKLIST_ITEM_ID", "清单项目编号无效。");
  }
  requireTaskVersion(version);
  const data = await requestJson(
    baseUrl,
    `/api/checklist/${encodeURIComponent(normalizedId)}`,
    { method: "DELETE", token, data: { version } },
  );
  if (parseTaskId(data?.taskId) !== normalizedTaskId
      || parseTaskId(data?.itemId) !== normalizedId
      || data.taskVersion !== version + 1) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "清单删除响应格式异常。");
  }
  return data;
}

export async function checkBackend(baseUrl) {
  return requestJson(baseUrl, "/api/health");
}

export async function fetchProjects(baseUrl, token, status = "ACTIVE") {
  const firstPage = await requestJson(
    baseUrl,
    `/api/projects?status=${encodeURIComponent(status)}&page=1&size=${PROJECT_PAGE_SIZE}`,
    { token },
  );
  if (!Array.isArray(firstPage?.items) || !Number.isInteger(firstPage?.total)) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "项目列表格式异常，请稍后重试。");
  }

  const projects = [...firstPage.items];
  const pageCount = Math.ceil(firstPage.total / PROJECT_PAGE_SIZE);
  for (let page = 2; page <= pageCount; page += 1) {
    const nextPage = await requestJson(
      baseUrl,
      `/api/projects?status=${encodeURIComponent(status)}&page=${page}&size=${PROJECT_PAGE_SIZE}`,
      { token },
    );
    if (!Array.isArray(nextPage?.items)) {
      throw new MobileApiError(200, "INVALID_RESPONSE", "项目列表格式异常，请稍后重试。");
    }
    projects.push(...nextPage.items);
  }
  return projects;
}

export async function fetchReadableProjects(baseUrl, token) {
  const activeProjects = await fetchProjects(baseUrl, token, "ACTIVE");
  const archivedProjects = await fetchProjects(baseUrl, token, "ARCHIVED");
  return [...activeProjects, ...archivedProjects];
}

export async function fetchProjectBoard(baseUrl, token, projectId, assigneeId) {
  const query = assigneeId ? `?assigneeId=${encodeURIComponent(assigneeId)}` : "";
  const board = await requestJson(
    baseUrl,
    `/api/projects/${encodeURIComponent(projectId)}/board${query}`,
    { token },
  );
  if (Number(board?.projectId) !== Number(projectId) || !Array.isArray(board?.columns)) {
    throw new MobileApiError(200, "INVALID_RESPONSE", "看板数据格式异常，请稍后重试。");
  }
  return board;
}

export async function fetchAssignedTasks(baseUrl, token, userId, projects) {
  const boards = new Array(projects.length);
  let nextProject = 0;
  const worker = async () => {
    while (nextProject < projects.length) {
      const index = nextProject;
      nextProject += 1;
      const project = projects[index];
      boards[index] = await fetchProjectBoard(baseUrl, token, project.id, userId);
    }
  };
  const workerCount = Math.min(BOARD_CONCURRENCY, projects.length);
  await Promise.all(Array.from({ length: workerCount }, () => worker()));

  const tasks = [];
  boards.forEach((projectBoard, index) => {
    for (const column of projectBoard.columns) {
      for (const task of column.tasks ?? []) {
        if (task.status !== "DONE"
            && task.assignees?.some((assignee) => Number(assignee.userId) === Number(userId))) {
          tasks.push({ ...task, projectName: projects[index].name });
        }
      }
    }
  });
  return tasks.sort((first, second) =>
    (STATUS_ORDER[first.status] ?? 99) - (STATUS_ORDER[second.status] ?? 99)
      || String(first.dueAt ?? "9999").localeCompare(String(second.dueAt ?? "9999"))
      || Number(first.sortOrder) - Number(second.sortOrder)
      || Number(first.id) - Number(second.id));
}

export function statusLabel(status) {
  return ({ TODO: "待处理", DOING: "进行中", DONE: "已完成" })[status] ?? "未知状态";
}

export function priorityLabel(priority) {
  return ({ HIGH: "高", MEDIUM: "中", LOW: "低" })[priority] ?? "普通";
}
