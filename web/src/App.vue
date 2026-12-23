<script setup>
import { computed, nextTick, onMounted, reactive, ref } from "vue";
import { ElMessageBox } from "element-plus";
import AdminPanel from "./AdminPanel.vue";
import {
  ApiError,
  clearStoredSession,
  fetchCurrentUser,
  readStoredSession,
  signIn,
  signOut,
  storeSession,
  updatePassword,
} from "./auth.js";
import {
  applyTaskMovedEvent,
  applyTaskUpdate,
  createTaskComment,
  deleteTaskComment,
  fetchTaskComments,
  fetchBoard,
  fetchNotificationUnreadCount,
  fetchNotifications,
  fetchProjects,
  markAllNotificationsRead,
  markNotificationRead,
  mergeBoardSnapshot,
  nextSortOrder,
  statusLabel,
  updateTaskComment,
  updateTaskStatus,
} from "./workspace.js";
import { createProjectRealtimeClient } from "./realtime.js";

const phase = ref("restoring");
const session = ref(null);
const activeView = ref("workspace");
const busy = ref(false);
const error = ref("");
const notice = ref("");
const noticeType = ref("success");
const loginForm = reactive({ username: "", password: "", rememberMe: false });
const passwordForm = reactive({ currentPassword: "", newPassword: "" });

const projectStatus = ref("ACTIVE");
const projects = ref([]);
const projectsLoading = ref(false);
const projectsError = ref("");
const selectedProjectId = ref(null);
const board = ref(null);
const boardLoading = ref(false);
const boardError = ref("");
const taskActionError = ref("");
const realtimeState = ref("idle");
const movingTaskIds = reactive(new Set());
const commentsVisible = ref(false);
const commentTask = ref(null);
const comments = ref([]);
const commentsPage = ref(1);
const commentsTotal = ref(0);
const commentsLoading = ref(false);
const commentsSaving = ref(false);
const commentsError = ref("");
const commentDraft = ref("");
const editingCommentId = ref(null);
const deletingCommentIds = reactive(new Set());
const commentPageSize = 20;
const notificationsVisible = ref(false);
const notifications = ref([]);
const notificationReadFilter = ref("all");
const notificationPage = ref(1);
const notificationTotal = ref(0);
const notificationUnreadCount = ref(0);
const notificationsLoading = ref(false);
const notificationCountLoading = ref(false);
const notificationMarkAllBusy = ref(false);
const notificationError = ref("");
const readingNotificationIds = reactive(new Set());
const highlightedTaskId = ref(null);
const notificationPageSize = 20;
let projectRequestId = 0;
let boardRequestId = 0;
let commentsRequestId = 0;
let commentMutationId = 0;
let notificationRequestId = 0;
let notificationCountRequestId = 0;
let notificationMutationId = 0;
let highlightTimer = null;
let realtimeClient = null;
let realtimeProjectId = null;
let realtimeToken = null;

const feedback = computed(() => error.value || notice.value);
const feedbackType = computed(() => error.value ? "error" : noticeType.value);
const displayName = computed(() =>
  session.value?.user?.nickname || session.value?.user?.username || "");
const initials = computed(() => Array.from(displayName.value)[0] || "T");
const currentProject = computed(() =>
  projects.value.find((project) => Number(project.id) === Number(selectedProjectId.value)) ?? null);
const boardColumns = computed(() => board.value?.columns ?? []);
const currentUserId = computed(() => Number(session.value?.user?.id));
const commentDraftLength = computed(() =>
  Array.from(commentDraft.value.normalize("NFC").trim()).length);
const realtimeStatusText = computed(() => ({
  connecting: "实时连接中",
  authenticating: "验证连接",
  subscribing: "订阅项目",
  syncing: "恢复看板",
  connected: "实时同步",
  reconnecting: "断线重连中",
  error: "连接受限",
})[realtimeState.value] ?? "");
const statusOptions = [
  { value: "TODO", label: "待处理" },
  { value: "DOING", label: "进行中" },
  { value: "DONE", label: "已完成" },
];

function clearFeedback() {
  error.value = "";
  notice.value = "";
}

function stopProjectRealtime() {
  const current = realtimeClient;
  realtimeClient = null;
  realtimeProjectId = null;
  realtimeToken = null;
  current?.stop();
  realtimeState.value = "idle";
}

function startProjectRealtime(projectId, token) {
  const normalizedProjectId = Number(projectId);
  if (realtimeClient
      && realtimeProjectId === normalizedProjectId
      && realtimeToken === token) {
    return;
  }
  stopProjectRealtime();

  const socketUrl = new URL("/ws", window.location.href);
  socketUrl.protocol = socketUrl.protocol === "https:" ? "wss:" : "ws:";
  const client = createProjectRealtimeClient({
    url: socketUrl.href,
    token,
    projectId: normalizedProjectId,
    fetchSnapshot: () => fetchBoard(token, normalizedProjectId),
    onSnapshot(snapshot) {
      if (session.value?.token !== token
          || Number(selectedProjectId.value) !== normalizedProjectId) return;
      board.value = mergeBoardSnapshot(board.value, snapshot);
      boardError.value = "";
    },
    onTaskMoved(event) {
      if (Number(selectedProjectId.value) !== normalizedProjectId) return;
      const result = applyTaskMovedEvent(board.value, event);
      if (result.outcome === "applied") {
        board.value = result.board;
      } else if (result.outcome === "snapshot-required") {
        void loadBoard(normalizedProjectId);
      }
    },
    onState(state) {
      if (realtimeClient === client) realtimeState.value = state;
    },
    onFailure(failure) {
      if (session.value?.token !== token) return;
      if ((failure instanceof ApiError && failure.status === 401)
          || failure?.code === "UNAUTHENTICATED") {
        expireSession();
      } else if ((failure instanceof ApiError && [403, 404].includes(failure.status))
          || failure?.code === "NOT_AUTHORIZED") {
        stopProjectRealtime();
        realtimeState.value = "error";
        boardError.value = failure instanceof ApiError
          ? errorText(failure)
          : "当前项目访问权限已变化，请重新加载项目。";
      }
    },
  });
  realtimeClient = client;
  realtimeProjectId = normalizedProjectId;
  realtimeToken = token;
  client.start();
}

function errorText(failure) {
  if (failure instanceof ApiError) {
    if (failure.code === "UNAUTHENTICATED") return "用户名或密码不正确，或当前会话已失效。";
    if (failure.code === "MUST_CHANGE_PASSWORD") return "请先更新初始密码。";
    if (failure.code === "AUTH_UNAVAILABLE" || failure.code === "SERVICE_UNAVAILABLE") {
      return "服务暂时不可用，请检查电脑端服务后重试。";
    }
    if (failure.code === "NETWORK_ERROR") return "无法连接电脑端服务，请检查网络后重试。";
    if (failure.code === "DATABASE_UNAVAILABLE") return "数据服务暂时不可用，请稍后重试。";
    if (failure.code === "PROJECT_READ_ONLY") return "归档项目为只读状态。";
    if (failure.code === "FORBIDDEN") return "当前账号没有执行此操作的权限。";
    if (failure.code === "VERSION_CONFLICT") return "任务已被更新，看板正在刷新。";
    if (failure.code === "NOT_FOUND") return "项目或任务已不存在，请刷新后重试。";
    if (failure.code === "INVALID_RESPONSE") return "服务返回的数据格式异常，请稍后重试。";
  }
  return failure?.message || "请求未能完成，请稍后重试。";
}

function closeTaskComments() {
  commentsRequestId += 1;
  commentMutationId += 1;
  commentsVisible.value = false;
  commentTask.value = null;
  comments.value = [];
  commentsPage.value = 1;
  commentsTotal.value = 0;
  commentsLoading.value = false;
  commentsSaving.value = false;
  commentsError.value = "";
  commentDraft.value = "";
  editingCommentId.value = null;
  deletingCommentIds.clear();
}

function isCurrentCommentContext(taskId, token) {
  return commentsVisible.value
    && Number(commentTask.value?.id) === Number(taskId)
    && session.value?.token === token;
}

function commentErrorText(failure) {
  if (failure instanceof ApiError) {
    if (failure.code === "COMMENT_EDIT_EXPIRED") {
      return "评论发布已超过 5 分钟，不能再编辑；请刷新后重试。";
    }
    if (failure.code === "INVALID_REQUEST") {
      return "评论内容需为 1 到 500 个字符，且不能包含不支持的控制字符。";
    }
    if (failure.code === "PROJECT_READ_ONLY") return "归档项目仅可查看评论。";
  }
  return errorText(failure);
}

async function loadTaskComments(page = commentsPage.value) {
  if (!session.value?.token || !commentTask.value) return;
  const taskId = Number(commentTask.value.id);
  const token = session.value.token;
  const requestId = ++commentsRequestId;
  commentsLoading.value = true;
  commentsError.value = "";
  try {
    const result = await fetchTaskComments(token, taskId, page, commentPageSize);
    if (requestId !== commentsRequestId || !isCurrentCommentContext(taskId, token)) return;
    comments.value = result.items;
    commentsPage.value = result.page;
    commentsTotal.value = result.total;
  } catch (failure) {
    if (requestId !== commentsRequestId || !isCurrentCommentContext(taskId, token)) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    commentsError.value = commentErrorText(failure);
  } finally {
    if (requestId === commentsRequestId && isCurrentCommentContext(taskId, token)) {
      commentsLoading.value = false;
    }
  }
}

async function openTaskComments(task) {
  closeTaskComments();
  commentTask.value = task;
  commentsVisible.value = true;
  await loadTaskComments(1);
}

function canWriteComment() {
  return currentProject.value?.status === "ACTIVE";
}

function canEditComment(comment) {
  return canWriteComment() && Number(comment.userId) === currentUserId.value;
}

function canDeleteComment(comment) {
  if (!canWriteComment()) return false;
  const isAuthor = Number(comment.userId) === currentUserId.value;
  const isProjectOwner = Number(currentProject.value?.owner?.id) === currentUserId.value;
  return isAuthor || isProjectOwner;
}

function beginCommentEdit(comment) {
  if (!canEditComment(comment)) return;
  editingCommentId.value = comment.id;
  commentDraft.value = comment.content;
  commentsError.value = "";
}

function cancelCommentEdit() {
  editingCommentId.value = null;
  commentDraft.value = "";
}

async function submitTaskComment() {
  if (commentsSaving.value || !canWriteComment() || !commentTask.value || !session.value?.token) return;
  const content = commentDraft.value.normalize("NFC").trim();
  const codePoints = Array.from(content).length;
  if (codePoints < 1 || codePoints > 500) {
    commentsError.value = "评论内容需为 1 到 500 个字符。";
    return;
  }

  const taskId = Number(commentTask.value.id);
  const token = session.value.token;
  const editingId = editingCommentId.value;
  const mutationId = ++commentMutationId;
  commentsSaving.value = true;
  commentsError.value = "";
  try {
    if (editingId) {
      await updateTaskComment(token, editingId, content);
    } else {
      await createTaskComment(token, taskId, content);
    }
    if (!isCurrentCommentContext(taskId, token)) return;
    if (mutationId !== commentMutationId) {
      await loadTaskComments(commentsPage.value);
      return;
    }
    commentDraft.value = "";
    editingCommentId.value = null;
    const totalAfterSave = commentsTotal.value + (editingId ? 0 : 1);
    const page = editingId
      ? commentsPage.value
      : Math.max(1, Math.ceil(totalAfterSave / commentPageSize));
    await loadTaskComments(page);
  } catch (failure) {
    if (mutationId !== commentMutationId || !isCurrentCommentContext(taskId, token)) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    commentsError.value = commentErrorText(failure);
  } finally {
    if (mutationId === commentMutationId) commentsSaving.value = false;
  }
}

async function confirmCommentDelete(comment) {
  if (!canDeleteComment(comment) || deletingCommentIds.has(comment.id)) return;
  try {
    await ElMessageBox.confirm(
      "删除后无法恢复。",
      "删除这条评论？",
      { confirmButtonText: "删除", cancelButtonText: "取消", type: "warning" },
    );
  } catch {
    return;
  }

  if (!commentTask.value || !session.value?.token) return;
  const taskId = Number(commentTask.value.id);
  const token = session.value.token;
  const mutationId = ++commentMutationId;
  deletingCommentIds.add(comment.id);
  commentsError.value = "";
  try {
    await deleteTaskComment(token, comment.id);
    if (!isCurrentCommentContext(taskId, token)) return;
    if (mutationId !== commentMutationId) {
      await loadTaskComments(commentsPage.value);
      return;
    }
    if (Number(editingCommentId.value) === Number(comment.id)) cancelCommentEdit();
    const totalAfterDelete = Math.max(0, commentsTotal.value - 1);
    const lastPage = Math.max(1, Math.ceil(totalAfterDelete / commentPageSize));
    await loadTaskComments(Math.min(commentsPage.value, lastPage));
  } catch (failure) {
    if (mutationId !== commentMutationId || !isCurrentCommentContext(taskId, token)) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    commentsError.value = commentErrorText(failure);
  } finally {
    if (mutationId === commentMutationId) deletingCommentIds.delete(comment.id);
  }
}

function formatCommentTime(value) {
  const timestamp = Date.parse(value);
  if (!Number.isFinite(timestamp)) return value || "";
  return new Intl.DateTimeFormat("zh-CN", {
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
  }).format(new Date(timestamp));
}

function closeNotificationCenter() {
  notificationRequestId += 1;
  notificationCountRequestId += 1;
  notificationMutationId += 1;
  notificationsVisible.value = false;
  notifications.value = [];
  notificationPage.value = 1;
  notificationTotal.value = 0;
  notificationsLoading.value = false;
  notificationCountLoading.value = false;
  notificationMarkAllBusy.value = false;
  notificationError.value = "";
  readingNotificationIds.clear();
}

async function loadNotificationCount() {
  if (!session.value?.token) return;
  const token = session.value.token;
  const requestId = ++notificationCountRequestId;
  notificationCountLoading.value = true;
  try {
    const count = await fetchNotificationUnreadCount(token);
    if (requestId === notificationCountRequestId && session.value?.token === token) {
      notificationUnreadCount.value = count;
    }
  } catch (failure) {
    if (requestId !== notificationCountRequestId || session.value?.token !== token) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    if (notificationsVisible.value) notificationError.value = errorText(failure);
  } finally {
    if (requestId === notificationCountRequestId) notificationCountLoading.value = false;
  }
}

async function loadNotifications(page = notificationPage.value) {
  if (!session.value?.token || !notificationsVisible.value) return;
  const token = session.value.token;
  const requestId = ++notificationRequestId;
  notificationsLoading.value = true;
  notificationError.value = "";
  try {
    const result = await fetchNotifications(
      token,
      page,
      notificationPageSize,
      notificationReadFilter.value,
    );
    if (requestId !== notificationRequestId
        || !notificationsVisible.value
        || session.value?.token !== token) return;
    notifications.value = result.items;
    notificationPage.value = result.page;
    notificationTotal.value = result.total;
  } catch (failure) {
    if (requestId !== notificationRequestId
        || !notificationsVisible.value
        || session.value?.token !== token) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    notificationError.value = errorText(failure);
  } finally {
    if (requestId === notificationRequestId) notificationsLoading.value = false;
  }
}

async function openNotificationCenter() {
  closeNotificationCenter();
  closeTaskComments();
  notificationReadFilter.value = "all";
  notificationsVisible.value = true;
  await Promise.all([loadNotifications(1), loadNotificationCount()]);
}

async function setNotificationReadFilter(filter) {
  if (filter === notificationReadFilter.value) return;
  notificationReadFilter.value = filter;
  await loadNotifications(1);
}

async function markOneNotificationRead(notification) {
  if (notification.isRead) return true;
  if (notificationMarkAllBusy.value
      || readingNotificationIds.size > 0
      || !session.value?.token) return false;
  const token = session.value.token;
  const mutationId = ++notificationMutationId;
  readingNotificationIds.add(notification.id);
  notificationError.value = "";
  try {
    await markNotificationRead(token, notification.id);
    if (mutationId !== notificationMutationId || session.value?.token !== token) return false;
    notifications.value = notifications.value.map((item) =>
      item.id === notification.id ? { ...item, isRead: true } : item);
    if (notificationReadFilter.value === "unread") {
      const lastPage = Math.max(
        1,
        Math.ceil(Math.max(0, notificationTotal.value - 1) / notificationPageSize),
      );
      await loadNotifications(Math.min(notificationPage.value, lastPage));
    }
    await loadNotificationCount();
    return true;
  } catch (failure) {
    if (mutationId !== notificationMutationId || session.value?.token !== token) return false;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return false;
    }
    notificationError.value = errorText(failure);
    return false;
  } finally {
    if (mutationId === notificationMutationId) readingNotificationIds.delete(notification.id);
  }
}

async function markAllNotificationsAsRead() {
  if (notificationMarkAllBusy.value
      || readingNotificationIds.size > 0
      || notificationUnreadCount.value === 0
      || !session.value?.token) return;
  const token = session.value.token;
  const mutationId = ++notificationMutationId;
  notificationMarkAllBusy.value = true;
  notificationError.value = "";
  try {
    await markAllNotificationsRead(token);
    if (mutationId !== notificationMutationId || session.value?.token !== token) return;
    notificationUnreadCount.value = 0;
    notifications.value = notifications.value.map((item) => ({ ...item, isRead: true }));
    if (notificationReadFilter.value === "unread") {
      await loadNotifications(1);
    }
    await loadNotificationCount();
  } catch (failure) {
    if (mutationId !== notificationMutationId || session.value?.token !== token) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    notificationError.value = errorText(failure);
  } finally {
    if (mutationId === notificationMutationId) notificationMarkAllBusy.value = false;
  }
}

function highlightNotificationTask(taskId) {
  const id = Number(taskId);
  highlightedTaskId.value = id;
  if (highlightTimer !== null) window.clearTimeout(highlightTimer);
  void nextTick().then(() => {
    const element = document.querySelector(`[data-task-id="${id}"]`);
    element?.scrollIntoView({ behavior: "smooth", block: "center", inline: "center" });
  });
  highlightTimer = window.setTimeout(() => {
    if (Number(highlightedTaskId.value) === id) highlightedTaskId.value = null;
    highlightTimer = null;
  }, 2500);
}

async function openNotificationTarget(notification) {
  if (!notification.isRead) {
    const marked = await markOneNotificationRead(notification);
    if (!marked || !notificationsVisible.value) return;
  }
  if (!session.value?.token || !notificationsVisible.value) return;
  const token = session.value.token;
  notificationError.value = "";
  try {
    let targetProjects = await fetchProjects(token, "ACTIVE");
    if (!notificationsVisible.value || session.value?.token !== token) return;
    let targetProject = targetProjects.find((project) =>
      Number(project.id) === Number(notification.projectId));
    let targetStatus = "ACTIVE";
    if (!targetProject) {
      targetProjects = await fetchProjects(token, "ARCHIVED");
      targetProject = targetProjects.find((project) =>
        Number(project.id) === Number(notification.projectId));
      targetStatus = "ARCHIVED";
    }
    if (!targetProject) {
      notificationError.value = "目标项目当前不可访问，可能已删除或你已不再是项目成员。";
      return;
    }

    if (!notificationsVisible.value || session.value?.token !== token) return;
    closeNotificationCenter();
    closeTaskComments();
    stopProjectRealtime();
    projectStatus.value = targetStatus;
    projects.value = targetProjects;
    selectedProjectId.value = Number(targetProject.id);
    board.value = null;
    boardError.value = "";
    taskActionError.value = "";
    const targetProjectId = Number(targetProject.id);
    await loadBoard(targetProjectId);
    if (session.value?.token !== token
        || Number(selectedProjectId.value) !== targetProjectId
        || !notification.taskId) return;
    const taskExists = board.value?.columns
      .some((column) => column.tasks.some((task) => Number(task.id) === Number(notification.taskId)));
    if (!taskExists) {
      taskActionError.value = "通知目标任务当前不可见或已删除。";
      return;
    }
    highlightNotificationTask(notification.taskId);
  } catch (failure) {
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    notificationError.value = errorText(failure);
  }
}

function resetWorkspace() {
  stopProjectRealtime();
  closeTaskComments();
  closeNotificationCenter();
  notificationUnreadCount.value = 0;
  highlightedTaskId.value = null;
  activeView.value = "workspace";
  if (highlightTimer !== null) window.clearTimeout(highlightTimer);
  highlightTimer = null;
  projectStatus.value = "ACTIVE";
  projects.value = [];
  projectsError.value = "";
  selectedProjectId.value = null;
  board.value = null;
  boardError.value = "";
  taskActionError.value = "";
  movingTaskIds.clear();
  projectRequestId += 1;
  boardRequestId += 1;
}

function expireSession() {
  clearStoredSession();
  session.value = null;
  resetWorkspace();
  phase.value = "signedOut";
  noticeType.value = "info";
  notice.value = "登录状态已失效，请重新登录。";
}

async function loadBoard(projectId) {
  if (!session.value?.token || !projectId) return;
  const requestId = ++boardRequestId;
  boardLoading.value = true;
  boardError.value = "";
  taskActionError.value = "";
  try {
    const result = await fetchBoard(session.value.token, Number(projectId));
    if (requestId === boardRequestId) {
      board.value = mergeBoardSnapshot(board.value, result);
      startProjectRealtime(projectId, session.value.token);
    }
  } catch (failure) {
    if (requestId !== boardRequestId) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    board.value = null;
    boardError.value = errorText(failure);
  } finally {
    if (requestId === boardRequestId) boardLoading.value = false;
  }
}

async function loadProjects() {
  if (!session.value?.token) return;
  const requestId = ++projectRequestId;
  const previousSelection = selectedProjectId.value;
  projectsLoading.value = true;
  projectsError.value = "";
  try {
    const result = await fetchProjects(session.value.token, projectStatus.value);
    if (requestId !== projectRequestId) return;
    projects.value = result;
    const retainedProject = result.find((project) =>
      Number(project.id) === Number(previousSelection));
    const selected = retainedProject ?? result[0] ?? null;
    if (Number(selected?.id) !== Number(previousSelection)) stopProjectRealtime();
    selectedProjectId.value = selected ? Number(selected.id) : null;
    if (selected) await loadBoard(selected.id);
    else {
      board.value = null;
      boardError.value = "";
      boardLoading.value = false;
    }
  } catch (failure) {
    if (requestId !== projectRequestId) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    projectsError.value = errorText(failure);
    projects.value = [];
    selectedProjectId.value = null;
    board.value = null;
  } finally {
    if (requestId === projectRequestId) projectsLoading.value = false;
  }
}

async function selectProject(project) {
  if (Number(project.id) === Number(selectedProjectId.value)) return;
  closeTaskComments();
  stopProjectRealtime();
  selectedProjectId.value = Number(project.id);
  board.value = null;
  await loadBoard(project.id);
}

async function selectProjectStatus(status) {
  if (status === projectStatus.value) return;
  closeTaskComments();
  stopProjectRealtime();
  projectStatus.value = status;
  selectedProjectId.value = null;
  board.value = null;
  await loadProjects();
}

function canMoveTask(task) {
  if (!currentProject.value || currentProject.value.status !== "ACTIVE") return false;
  const isOwner = Number(currentProject.value.owner?.id) === currentUserId.value;
  const isAssignee = task.assignees?.some((assignee) =>
    Number(assignee.userId) === currentUserId.value);
  return isOwner || isAssignee;
}

async function moveTask(task, nextStatus) {
  if (nextStatus === task.status || movingTaskIds.has(task.id)) return;
  if (!canMoveTask(task)) {
    taskActionError.value = "只有项目负责人或任务负责人可以修改任务状态。";
    return;
  }
  const destination = board.value?.columns.find((column) => column.status === nextStatus);
  if (!destination) return;

  movingTaskIds.add(task.id);
  taskActionError.value = "";
  try {
    const updatedTask = await updateTaskStatus(
      session.value.token,
      task.id,
      nextStatus,
      nextSortOrder(destination),
      task.version,
    );
    board.value = applyTaskUpdate(board.value, updatedTask);
  } catch (failure) {
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    if (failure instanceof ApiError && failure.code === "VERSION_CONFLICT") {
      await loadBoard(selectedProjectId.value);
      taskActionError.value = "任务刚被其他人更新，看板已刷新，请重新确认状态。";
      return;
    }
    taskActionError.value = errorText(failure);
  } finally {
    movingTaskIds.delete(task.id);
  }
}

async function restoreSession() {
  clearFeedback();
  const stored = readStoredSession();
  if (!stored) {
    session.value = null;
    phase.value = "signedOut";
    return;
  }

  session.value = stored;
  phase.value = "restoring";
  try {
    const user = await fetchCurrentUser(stored.token);
    session.value = { ...stored, user };
    phase.value = "authenticated";
    await loadProjects();
    void loadNotificationCount();
  } catch (failure) {
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    error.value = errorText(failure);
    phase.value = "restoreFailed";
  }
}

async function submitLogin() {
  clearFeedback();
  busy.value = true;
  try {
    const result = await signIn(loginForm.username.trim(), loginForm.password, loginForm.rememberMe);
    if (!result?.token || !result?.user) {
      throw new Error("服务器返回的登录状态无效。");
    }
    session.value = result;
    phase.value = "authenticated";
    resetWorkspace();
    if (!storeSession(result, loginForm.rememberMe)) {
      noticeType.value = "warning";
      notice.value = "浏览器无法保存会话；刷新页面后需要重新登录。";
    }
    loginForm.password = "";
    await loadProjects();
    void loadNotificationCount();
  } catch (failure) {
    error.value = errorText(failure);
  } finally {
    busy.value = false;
  }
}

async function submitLogout() {
  if (!session.value?.token) return;
  clearFeedback();
  busy.value = true;
  try {
    await signOut(session.value.token);
    clearStoredSession();
    session.value = null;
    resetWorkspace();
    phase.value = "signedOut";
    noticeType.value = "success";
    notice.value = "已安全退出。";
  } catch (failure) {
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
    } else {
      error.value = errorText(failure);
    }
  } finally {
    busy.value = false;
  }
}

async function confirmSessionForPasswordFailure(token) {
  try {
    const user = await fetchCurrentUser(token);
    if (session.value) session.value = { ...session.value, user };
    return true;
  } catch (failure) {
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return false;
    }
    error.value = errorText(failure);
    return false;
  }
}

async function submitPasswordChange() {
  if (!session.value?.token) return;
  clearFeedback();
  busy.value = true;
  try {
    await updatePassword(
      session.value.token,
      passwordForm.currentPassword,
      passwordForm.newPassword,
    );
    const username = session.value.user.username;
    clearStoredSession();
    session.value = null;
    resetWorkspace();
    loginForm.username = username;
    loginForm.password = "";
    passwordForm.currentPassword = "";
    passwordForm.newPassword = "";
    phase.value = "signedOut";
    noticeType.value = "success";
    notice.value = "密码已更新，请使用新密码重新登录。";
  } catch (failure) {
    if (failure instanceof ApiError && failure.status === 401) {
      const tokenStillValid = await confirmSessionForPasswordFailure(session.value.token);
      if (tokenStillValid) error.value = "当前密码不正确，请重新输入。";
    } else {
      error.value = errorText(failure);
    }
  } finally {
    busy.value = false;
  }
}

onMounted(restoreSession);
</script>

<template>
  <div class="app-frame">
    <header class="topbar">
      <a class="brand" href="/" aria-label="TaskFlow 首页">
        <span class="brand-mark" aria-hidden="true">TF</span>
        <span>TaskFlow</span>
      </a>
      <template v-if="phase === 'authenticated' && !session?.user?.mustChangePassword">
        <div class="topbar-account">
          <el-button
            v-if="session?.user?.role === 'ADMIN'"
            class="admin-nav-button"
            text
            @click="activeView = activeView === 'admin' ? 'workspace' : 'admin'"
          >
            {{ activeView === "admin" ? "工作区" : "管理后台" }}
          </el-button>
          <el-button
            v-if="activeView === 'workspace'"
            class="notification-button"
            text
            :aria-label="`通知中心，${notificationUnreadCount} 条未读`"
            @click="openNotificationCenter"
          >
            <span>通知</span>
            <span
              v-if="notificationUnreadCount > 0"
              class="notification-unread-count"
              :aria-label="`${notificationUnreadCount} 条未读`"
            >
              {{ notificationUnreadCount > 99 ? "99+" : notificationUnreadCount }}
            </span>
          </el-button>
          <span class="account-avatar" aria-hidden="true">{{ initials }}</span>
          <span class="account-name">{{ displayName }}</span>
          <el-button
            class="logout-button"
            text
            :loading="busy"
            :disabled="busy"
            @click="submitLogout"
          >
            退出
          </el-button>
        </div>
      </template>
      <span v-else class="service-label"><span class="service-dot"></span>工作区</span>
    </header>

    <main v-if="phase === 'restoring'" class="auth-main" aria-live="polite">
      <section class="auth-panel">
        <div class="panel-heading">
          <p class="eyebrow">TASKFLOW</p>
          <h1>正在恢复登录状态</h1>
        </div>
        <el-skeleton :rows="2" animated />
      </section>
    </main>

    <main v-else-if="phase === 'restoreFailed'" class="auth-main">
      <section class="auth-panel" aria-labelledby="restore-title">
        <div class="panel-heading">
          <p class="eyebrow">SESSION</p>
          <h1 id="restore-title">暂时无法恢复会话</h1>
        </div>
        <el-alert :title="feedback" type="error" :closable="false" show-icon />
        <el-button class="primary-action" type="primary" @click="restoreSession">
          重新检查
        </el-button>
      </section>
    </main>

    <main v-else-if="phase === 'signedOut'" class="auth-main">
      <section class="auth-panel" aria-labelledby="login-title">
        <div class="panel-heading">
          <p class="eyebrow">ACCOUNT</p>
          <h1 id="login-title">登录 TaskFlow</h1>
        </div>
        <el-alert
          v-if="feedback"
          class="feedback"
          :title="feedback"
          :type="feedbackType"
          :closable="false"
          show-icon
        />
        <form class="auth-form" @submit.prevent="submitLogin">
          <label class="field-label" for="username">用户名</label>
          <el-input
            id="username"
            v-model="loginForm.username"
            name="username"
            autocomplete="username"
            placeholder="输入用户名"
            required
            :disabled="busy"
          />
          <label class="field-label" for="password">密码</label>
          <el-input
            id="password"
            v-model="loginForm.password"
            name="password"
            type="password"
            autocomplete="current-password"
            show-password
            placeholder="输入密码"
            required
            :disabled="busy"
            @keyup.enter="submitLogin"
          />
          <div class="form-options">
            <el-checkbox v-model="loginForm.rememberMe" :disabled="busy">
              记住我 7 天
            </el-checkbox>
          </div>
          <el-button
            class="primary-action"
            type="primary"
            native-type="submit"
            :loading="busy"
          >
            登录
          </el-button>
        </form>
      </section>
    </main>

    <main v-else-if="session?.user?.mustChangePassword" class="auth-main">
      <section class="auth-panel" aria-labelledby="account-title">
        <div class="panel-heading">
          <p class="eyebrow">SECURITY</p>
          <h1 id="account-title">更新初始密码</h1>
          <p class="panel-description">为 {{ displayName }} 设置新的登录密码。</p>
        </div>
        <el-alert
          v-if="feedback"
          class="feedback"
          :title="feedback"
          :type="feedbackType"
          :closable="false"
          show-icon
        />
        <form class="auth-form" @submit.prevent="submitPasswordChange">
          <label class="field-label" for="current-password">当前密码</label>
          <el-input
            id="current-password"
            v-model="passwordForm.currentPassword"
            type="password"
            autocomplete="current-password"
            show-password
            required
            :disabled="busy"
          />
          <label class="field-label" for="new-password">新密码</label>
          <el-input
            id="new-password"
            v-model="passwordForm.newPassword"
            type="password"
            autocomplete="new-password"
            show-password
            required
            :disabled="busy"
          />
          <el-button
            class="primary-action"
            type="primary"
            native-type="submit"
            :loading="busy"
          >
            更新密码
          </el-button>
        </form>
      </section>
    </main>

    <main
      v-else-if="activeView === 'admin' && session?.user?.role === 'ADMIN'"
      class="admin-main"
    >
      <AdminPanel
        :token="session.token"
        :current-user-id="Number(session.user.id)"
        @back="activeView = 'workspace'"
        @session-expired="expireSession"
      />
    </main>
    <main v-else class="workspace-main">
      <div class="workspace-layout">
        <aside class="project-panel" aria-labelledby="projects-title">
          <div class="project-panel-heading">
            <div>
              <p class="eyebrow">WORKSPACE</p>
              <h1 id="projects-title">项目</h1>
            </div>
            <span v-if="!projectsLoading" class="project-count">{{ projects.length }}</span>
          </div>
          <el-radio-group
            class="project-status-toggle"
            :model-value="projectStatus"
            aria-label="项目状态"
            @change="selectProjectStatus"
          >
            <el-radio-button value="ACTIVE">进行中</el-radio-button>
            <el-radio-button value="ARCHIVED">已归档</el-radio-button>
          </el-radio-group>

          <div v-if="projectsLoading" class="project-loading" aria-live="polite">
            <el-skeleton :rows="5" animated />
          </div>
          <div v-else-if="projectsError" class="inline-state">
            <el-alert :title="projectsError" type="error" :closable="false" show-icon />
            <el-button text type="primary" @click="loadProjects">重试</el-button>
          </div>
          <div v-else-if="projects.length === 0" class="inline-state empty-projects">
            <span class="empty-mark" aria-hidden="true">—</span>
            <p>{{ projectStatus === "ACTIVE" ? "暂无进行中的项目" : "暂无归档项目" }}</p>
          </div>
          <nav v-else class="project-list" aria-label="项目列表">
            <button
              v-for="project in projects"
              :key="project.id"
              class="project-row"
              :class="{ selected: Number(project.id) === Number(selectedProjectId) }"
              :aria-current="Number(project.id) === Number(selectedProjectId) ? 'page' : undefined"
              @click="selectProject(project)"
            >
              <span
                class="project-swatch"
                :style="{ backgroundColor: project.color || '#4F7CAC' }"
                aria-hidden="true"
              ></span>
              <span class="project-row-copy">
                <span class="project-row-name">{{ project.name }}</span>
                <span class="project-row-meta">{{ project.memberCount }} 位成员</span>
              </span>
              <span v-if="project.status === 'ARCHIVED'" class="project-row-state">归档</span>
            </button>
          </nav>
        </aside>

        <section class="board-panel" aria-labelledby="board-title">
          <template v-if="currentProject">
            <header class="board-heading">
              <div class="board-title-group">
                <p class="eyebrow">PROJECT BOARD</p>
                <div class="board-title-line">
                  <h1 id="board-title">{{ currentProject.name }}</h1>
                  <el-tag
                    size="small"
                    :type="currentProject.status === 'ARCHIVED' ? 'info' : 'success'"
                  >
                    {{ currentProject.status === "ARCHIVED" ? "只读归档" : "进行中" }}
                  </el-tag>
                  <span
                    v-if="realtimeStatusText"
                    class="realtime-status"
                    :data-state="realtimeState"
                    aria-live="polite"
                  >
                    {{ realtimeStatusText }}
                  </span>
                </div>
                <p v-if="currentProject.description" class="project-description">
                  {{ currentProject.description }}
                </p>
              </div>
              <el-button
                class="refresh-button"
                aria-label="刷新看板"
                title="刷新看板"
                :loading="boardLoading"
                :disabled="boardLoading"
                @click="loadBoard(selectedProjectId)"
              >
                刷新
              </el-button>
            </header>

            <el-alert
              v-if="taskActionError"
              class="task-feedback"
              :title="taskActionError"
              type="warning"
              :closable="true"
              show-icon
              @close="taskActionError = ''"
            />

            <div v-if="boardLoading" class="board-loading" aria-live="polite">
              <el-skeleton :rows="5" animated />
              <el-skeleton :rows="5" animated />
              <el-skeleton :rows="5" animated />
            </div>
            <div v-else-if="boardError" class="board-error">
              <el-empty :description="boardError">
                <el-button type="primary" @click="loadBoard(selectedProjectId)">重试</el-button>
              </el-empty>
            </div>
            <div v-else-if="board" class="board-scroll">
              <div class="board-columns">
                <section
                  v-for="column in boardColumns"
                  :key="column.status"
                  class="board-column"
                  :class="`column-${column.status.toLowerCase()}`"
                  :aria-labelledby="`column-${column.status}`"
                >
                  <header class="column-heading">
                    <h2 :id="`column-${column.status}`">{{ statusLabel(column.status) }}</h2>
                    <span class="column-count">{{ column.count }}</span>
                  </header>
                  <div v-if="column.tasks.length" class="task-list">
                    <article
                      v-for="task in column.tasks"
                      :key="task.id"
                      class="task-card"
                      :data-task-id="task.id"
                      :class="{ 'notification-target': Number(task.id) === Number(highlightedTaskId) }"
                    >
                      <div class="task-card-heading">
                        <h3>{{ task.title }}</h3>
                        <el-tag
                          size="small"
                          :type="task.priority === 'HIGH' ? 'danger' : task.priority === 'MEDIUM' ? 'warning' : 'info'"
                        >
                          {{ task.priority === "HIGH" ? "高" : task.priority === "LOW" ? "低" : "中" }}
                        </el-tag>
                      </div>
                      <p v-if="task.description" class="task-description">{{ task.description }}</p>
                      <div class="task-card-meta">
                        <span v-if="task.dueAt" class="task-due">截止 {{ task.dueAt }}</span>
                        <span class="task-version">v{{ task.version }}</span>
                      </div>
                      <div v-if="task.assignees?.length" class="task-assignees">
                        <el-tag
                          v-for="assignee in task.assignees"
                          :key="assignee.userId"
                          size="small"
                          effect="plain"
                        >
                          {{ assignee.nickname || assignee.username }}
                        </el-tag>
                      </div>
                      <div class="task-card-actions">
                        <el-button
                          text
                          size="small"
                          :aria-label="`查看任务评论：${task.title}`"
                          @click="openTaskComments(task)"
                        >
                          评论
                        </el-button>
                      </div>
                      <div class="task-status-control">
                        <span class="task-status-label">状态</span>
                        <el-select
                          :model-value="task.status"
                          :aria-label="`更改任务状态：${task.title}`"
                          :disabled="!canMoveTask(task) || movingTaskIds.has(task.id)"
                          :loading="movingTaskIds.has(task.id)"
                          @change="moveTask(task, $event)"
                        >
                          <el-option
                            v-for="option in statusOptions"
                            :key="option.value"
                            :label="option.label"
                            :value="option.value"
                          />
                        </el-select>
                      </div>
                    </article>
                  </div>
                  <div v-else class="column-empty">
                    <span aria-hidden="true">—</span>
                    <p>暂无任务</p>
                  </div>
                </section>
              </div>
            </div>
          </template>
          <div v-else-if="projectsLoading" class="board-placeholder">
            <el-skeleton :rows="4" animated />
          </div>
          <el-empty
            v-else-if="!projectsError"
            class="no-project-selected"
            :description="projectStatus === 'ACTIVE' ? '选择一个项目开始查看看板' : '选择一个归档项目查看历史任务'"
          />
        </section>
      </div>
      <el-dialog
        v-model="commentsVisible"
        class="comment-dialog"
        :title="commentTask ? `${commentTask.title} · 评论` : '任务评论'"
        width="min(680px, calc(100vw - 32px))"
        destroy-on-close
        @close="closeTaskComments"
      >
        <p v-if="currentProject" class="comment-context">
          {{ currentProject.name }}
          <span v-if="currentProject.status === 'ARCHIVED'"> · 只读归档</span>
        </p>
        <el-alert
          v-if="commentsError"
          class="comment-feedback"
          :title="commentsError"
          type="warning"
          :closable="true"
          show-icon
          @close="commentsError = ''"
        />
        <div v-if="commentsLoading" class="comment-loading" aria-live="polite">
          <el-skeleton :rows="3" animated />
        </div>
        <el-empty
          v-else-if="comments.length === 0 && !commentsError"
          description="还没有评论"
        />
        <ol v-else-if="comments.length" class="comment-list" aria-label="任务评论列表">
          <li v-for="comment in comments" :key="comment.id" class="comment-item">
            <div class="comment-heading">
              <div class="comment-author-line">
                <strong class="comment-author">{{ comment.nickname || comment.username }}</strong>
                <time class="comment-time" :datetime="comment.createdAt">
                  {{ formatCommentTime(comment.createdAt) }}
                </time>
                <span v-if="comment.editedAt" class="comment-edited">已编辑</span>
              </div>
              <div v-if="canEditComment(comment) || canDeleteComment(comment)" class="comment-actions">
                <el-button
                  v-if="canEditComment(comment)"
                  text
                  size="small"
                  :disabled="commentsSaving || deletingCommentIds.size > 0"
                  @click="beginCommentEdit(comment)"
                >
                  编辑
                </el-button>
                <el-button
                  v-if="canDeleteComment(comment)"
                  text
                  size="small"
                  type="danger"
                  :loading="deletingCommentIds.has(comment.id)"
                  :disabled="commentsSaving || deletingCommentIds.size > 0"
                  @click="confirmCommentDelete(comment)"
                >
                  删除
                </el-button>
              </div>
            </div>
            <p class="comment-content">{{ comment.content }}</p>
          </li>
        </ol>
        <el-pagination
          v-if="commentsTotal > commentPageSize"
          class="comment-pagination"
          :current-page="commentsPage"
          :page-size="commentPageSize"
          :total="commentsTotal"
          layout="prev, pager, next"
          @current-change="loadTaskComments"
        />
        <form v-if="canWriteComment()" class="comment-composer" @submit.prevent="submitTaskComment">
          <label class="field-label" for="comment-draft">
            {{ editingCommentId ? "编辑评论" : "添加评论" }}
          </label>
          <el-input
            id="comment-draft"
            v-model="commentDraft"
            type="textarea"
            :autosize="{ minRows: 2, maxRows: 5 }"
            aria-label="评论内容"
            :disabled="commentsSaving || deletingCommentIds.size > 0"
          />
          <div class="comment-composer-actions">
            <span class="comment-count" :class="{ over: commentDraftLength > 500 }">
              {{ commentDraftLength }} / 500
            </span>
            <el-button
              v-if="editingCommentId"
              text
              :disabled="commentsSaving"
              @click="cancelCommentEdit"
            >
              取消编辑
            </el-button>
            <el-button
              type="primary"
              native-type="submit"
              :loading="commentsSaving"
              :disabled="commentDraftLength < 1 || commentDraftLength > 500 || deletingCommentIds.size > 0"
            >
              {{ editingCommentId ? "保存修改" : "发布评论" }}
            </el-button>
          </div>
        </form>
        <p v-else class="comment-readonly-note">归档项目仅可查看评论。</p>
      </el-dialog>
      <el-dialog
        v-model="notificationsVisible"
        class="notification-dialog"
        title="通知中心"
        width="min(560px, calc(100vw - 32px))"
        destroy-on-close
        @close="closeNotificationCenter"
      >
        <div class="notification-toolbar">
          <el-radio-group
            :model-value="notificationReadFilter"
            aria-label="通知筛选"
            @change="setNotificationReadFilter"
          >
            <el-radio-button value="all">全部</el-radio-button>
            <el-radio-button value="unread">未读</el-radio-button>
            <el-radio-button value="read">已读</el-radio-button>
          </el-radio-group>
          <el-button
            v-if="notificationUnreadCount > 0"
            text
            :loading="notificationMarkAllBusy"
            :disabled="notificationMarkAllBusy || readingNotificationIds.size > 0"
            @click="markAllNotificationsAsRead"
          >
            全部已读
          </el-button>
        </div>
        <el-alert
          v-if="notificationError"
          class="notification-feedback"
          :title="notificationError"
          type="warning"
          :closable="true"
          show-icon
          @close="notificationError = ''"
        />
        <div v-if="notificationsLoading" class="notification-loading" aria-live="polite">
          <el-skeleton :rows="4" animated />
        </div>
        <el-empty
          v-else-if="notifications.length === 0 && !notificationError"
          description="暂无通知"
        />
        <ul v-else-if="notifications.length" class="notification-list" aria-label="通知列表">
          <li
            v-for="notification in notifications"
            :key="notification.id"
            class="notification-item"
            :class="{ unread: !notification.isRead }"
          >
            <div class="notification-copy">
              <span v-if="!notification.isRead" class="notification-unread-mark" aria-label="未读"></span>
              <p class="notification-content">{{ notification.content }}</p>
              <time class="notification-time" :datetime="notification.createdAt">
                {{ formatCommentTime(notification.createdAt) }}
              </time>
            </div>
            <div class="notification-actions">
              <el-button
                text
                type="primary"
                size="small"
                :disabled="notificationMarkAllBusy || readingNotificationIds.size > 0"
                @click="openNotificationTarget(notification)"
              >
                {{ notification.taskId ? "打开任务" : "打开项目" }}
              </el-button>
              <el-button
                v-if="!notification.isRead"
                text
                size="small"
                :loading="readingNotificationIds.has(notification.id)"
                :disabled="notificationMarkAllBusy || readingNotificationIds.size > 0"
                @click="markOneNotificationRead(notification)"
              >
                标为已读
              </el-button>
            </div>
          </li>
        </ul>
        <el-pagination
          v-if="notificationTotal > notificationPageSize"
          class="notification-pagination"
          :current-page="notificationPage"
          :page-size="notificationPageSize"
          :total="notificationTotal"
          layout="prev, pager, next"
          @current-change="loadNotifications"
        />
      </el-dialog>
    </main>

    <footer class="page-footer">
      <span>TaskFlow</span>
      <span class="footer-mark" aria-hidden="true">●</span>
      <span>{{ phase === "authenticated" ? "团队项目" : "账号验证" }}</span>
    </footer>
  </div>
</template>
