<script setup>
import { computed, ref } from "vue";
import { onLoad, onUnload } from "@dcloudio/uni-app";
import {
  MobileApiError,
  createTaskChecklistItem,
  createTaskComment,
  deleteTaskComment,
  deleteTaskChecklistItem,
  fetchTaskComments,
  fetchTaskChecklist,
  fetchTaskDetail,
  readSessionContext,
  parseTaskId,
  normalizeTaskCommentContent,
  priorityLabel,
  searchProjectMembers,
  statusLabel,
  updateTaskAssignees,
  updateTaskFields,
  updateTaskComment,
  updateTaskChecklistItem,
  updateTaskStatus,
} from "../../common/api.js";
import {
  canEditTaskFields,
  canReplaceTaskAssignees,
  canDeleteTaskComment,
  canEditTaskComment,
  canWriteTaskComment,
  commentErrorMessage,
  createTaskDetailRequestGuard,
  createTaskWriteGate,
  checklistErrorMessage,
  taskDetailErrorMessage,
} from "../../common/task-detail.js";
import { createHoldTimer, installTouchJelly, safeVibrate } from "../../common/motion.js";

const taskId = ref(null);
const task = ref(null);
const loading = ref(false);
const errorMessage = ref("");
const canRetry = ref(false);
const selectedStatus = ref("");
const taskWriteBusy = ref(false);
const savingStatus = taskWriteBusy;
const statusFeedback = ref("");
const checklistItems = ref([]);
const checklistTaskVersion = ref(0);
const checklistLoading = ref(false);
const checklistError = ref("");
const checklistFeedback = ref("");
const checklistDraft = ref("");
const editingChecklistItemId = ref(null);
const editingChecklistContent = ref("");
const comments = ref([]);
const commentsPage = ref(1);
const commentsTotal = ref(0);
const commentsLoading = ref(false);
const commentsError = ref("");
const commentsFeedback = ref("");
const commentDraft = ref("");
const editingCommentId = ref(null);
const editingCommentContent = ref("");
const commentMutationBusy = ref(false);
const commentPageSize = 20;
const fieldsEditing = ref(false);
const fieldsSaving = ref(false);
const fieldsFeedback = ref("");
const fieldDraft = ref({
  title: "",
  description: "",
  priority: "MEDIUM",
  dueAt: "",
  dueHasTime: false,
});
const assigneesEditing = ref(false);
const assigneesSaving = ref(false);
const assigneesFeedback = ref("");
const assigneeDraftIds = ref([]);
const memberQuery = ref("");
const memberResults = ref([]);
const memberSearchLoading = ref(false);
const memberSearchError = ref("");
const memberSearchGuard = createTaskDetailRequestGuard();
const statusContext = ref({
  ready: false,
  projectStatus: null,
  canMoveStatus: false,
  currentUserId: null,
  projectOwnerId: null,
  projectId: null,
});
const requestGuard = createTaskDetailRequestGuard();
const checklistRequestGuard = createTaskDetailRequestGuard();
const commentsRequestGuard = createTaskDetailRequestGuard();
const commentMutationGuard = createTaskDetailRequestGuard();
const taskWriteRequestGuard = createTaskDetailRequestGuard();
const taskWriteGate = createTaskWriteGate();
let eventChannel = null;
const statusChoices = [
  { value: "TODO", label: "待处理" },
  { value: "DOING", label: "进行中" },
  { value: "DONE", label: "已完成" },
];

const assigneeNames = computed(() => {
  if (!task.value?.assignees?.length) return ["待指派"];
  return task.value.assignees.map((assignee) => assignee.nickname || assignee.username);
});
const canEditStatus = computed(() =>
  statusContext.value.ready
  && statusContext.value.projectStatus === "ACTIVE"
  && statusContext.value.canMoveStatus);
const canEditChecklist = computed(() => canEditStatus.value);
const canEditFields = computed(() =>
  statusContext.value.ready
  && canEditTaskFields(
    { status: statusContext.value.projectStatus, owner: { id: statusContext.value.projectOwnerId } },
    task.value,
    statusContext.value.currentUserId,
  ));
const canReplaceAssigneeSet = computed(() =>
  statusContext.value.ready
  && canReplaceTaskAssignees(
    { status: statusContext.value.projectStatus, owner: { id: statusContext.value.projectOwnerId } },
    task.value,
    statusContext.value.currentUserId,
  ));
const canWriteComments = computed(() =>
  statusContext.value.ready
  && canWriteTaskComment(statusContext.value.projectStatus));
const commentDraftLength = computed(() => {
  try {
    return Array.from(normalizeTaskCommentContent(commentDraft.value)).length;
  } catch {
    return Array.from(commentDraft.value.normalize("NFC")).length;
  }
});
const commentDraftValid = computed(() => {
  try {
    normalizeTaskCommentContent(commentDraft.value);
    return true;
  } catch {
    return false;
  }
});
const editingCommentValid = computed(() => {
  try {
    normalizeTaskCommentContent(editingCommentContent.value);
    return true;
  } catch {
    return false;
  }
});

// ===== Liquid Glass 原型视觉辅助（纯展示函数） =====
const AVATAR_CLASSES = ["av-blue", "av-green", "av-orange", "av-purple", "av-cyan"];
const doneChecklistCount = computed(() => checklistItems.value.filter((item) => item.isDone).length);
const assigneeAvatars = computed(() => (task.value?.assignees || []).slice(0, 4).map((assignee) => ({
  key: assignee.userId,
  initial: avatarText(assignee.nickname || assignee.username),
  cls: avatarClass(assignee.userId),
})));

function avatarText(name) {
  const trimmed = String(name || "T").trim();
  const first = Array.from(trimmed)[0] || "T";
  return /[a-z]/i.test(first) ? first.toUpperCase() : first;
}

function avatarClass(seed) {
  const text = String(seed ?? "");
  let hash = 0;
  for (let index = 0; index < text.length; index += 1) {
    hash = (hash * 31 + text.charCodeAt(index)) >>> 0;
  }
  return AVATAR_CLASSES[hash % AVATAR_CLASSES.length];
}

function priorityTone(priority) {
  return ({ HIGH: "prio-high", URGENT: "prio-urgent", MEDIUM: "prio-mid", LOW: "prio-low" })[priority]
    || "prio-mid";
}

function priorityShort(priority) {
  return ({ HIGH: "高", URGENT: "紧急", MEDIUM: "中", LOW: "低" })[priority] || "中";
}

function dueDayOffset(value) {
  if (!value?.dueAt) return null;
  const [year, month, day] = String(value.dueAt).slice(0, 10).split("-").map(Number);
  if (!year || !month || !day) return null;
  const now = new Date();
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
  return Math.round((new Date(year, month - 1, day).getTime() - today) / 86_400_000);
}

function dueDisplayText(value) {
  if (!value?.dueAt) return "未设置";
  const raw = String(value.dueAt);
  const [year, month, day] = raw.slice(0, 10).split("-").map(Number);
  const time = value.dueHasTime && raw.length >= 16 ? ` ${raw.slice(11, 16)}` : "";
  if (!year || !month || !day) return raw.replace("T", " ").slice(0, 16);
  const offset = dueDayOffset(value);
  if (value.status !== "DONE" && offset !== null && offset < 0) {
    return `${month}月${day}日${time} · 逾期 ${Math.abs(offset)} 天`;
  }
  if (value.status !== "DONE" && offset === 0) return `今天${time}`;
  return `${month}月${day}日${time}`;
}

function dueTagClass(value) {
  if (!value?.dueAt) return "tag-info";
  const offset = dueDayOffset(value);
  if (value.status !== "DONE" && offset !== null && offset < 0) return "tag-danger";
  if (value.status !== "DONE" && offset === 0) return "tag-warning";
  return "";
}

function goBack() {
  uni.navigateBack({
    delta: 1,
    fail: () => uni.reLaunch({ url: "/pages/index/index" }),
  });
}

function notifySessionExpired() {
  if (!eventChannel) return;
  eventChannel.emit("task-detail-session-expired");
  uni.navigateBack({ delta: 1 });
}

async function loadDetail() {
  task.value = null;
  checklistItems.value = [];
  checklistTaskVersion.value = 0;
  checklistError.value = "";
  checklistFeedback.value = "";
  checklistRequestGuard.invalidate();
  commentsRequestGuard.invalidate();
  comments.value = [];
  commentsPage.value = 1;
  commentsTotal.value = 0;
  commentsError.value = "";
  commentsFeedback.value = "";
  commentDraft.value = "";
  editingCommentId.value = null;
  editingCommentContent.value = "";
  errorMessage.value = "";
  canRetry.value = false;
  if (taskId.value === null) {
    errorMessage.value = "任务链接无效，请返回任务列表重新打开。";
    return;
  }
  const context = readSessionContext();
  if (!context) {
    errorMessage.value = "登录状态或电脑端地址无效，请返回工作区重新连接。";
    notifySessionExpired();
    return;
  }

  const request = requestGuard.begin(context);
  loading.value = true;
  try {
    const result = await fetchTaskDetail(context.backendUrl, context.token, taskId.value);
    if (!requestGuard.isCurrent(request, readSessionContext())) return;
    task.value = result;
    selectedStatus.value = result.status;
    fieldDraft.value = {
      title: result.title,
      description: result.description,
      priority: result.priority,
      dueAt: result.dueAt || "",
      dueHasTime: result.dueHasTime,
    };
    assigneeDraftIds.value = result.assignees.map((assignee) => Number(assignee.userId));
    await loadChecklist();
    await loadComments(1);
  } catch (failure) {
    if (!requestGuard.isCurrent(request, readSessionContext())) return;
    if (failure instanceof MobileApiError && failure.status === 401) {
      errorMessage.value = "登录状态已失效，正在返回登录页。";
      notifySessionExpired();
      return;
    }
    errorMessage.value = taskDetailErrorMessage(failure);
    canRetry.value = failure?.code !== "NOT_FOUND" && failure?.code !== "INVALID_TASK_ID";
  } finally {
    if (requestGuard.isCurrent(request, readSessionContext())) {
      loading.value = false;
    } else if (requestGuard.isLatest(request)) {
      task.value = null;
      loading.value = false;
      errorMessage.value = "登录状态或电脑端地址已更改，请返回后重新打开任务。";
      canRetry.value = false;
    }
  }
}

async function loadChecklist() {
  if (taskId.value === null) return;
  const context = readSessionContext();
  if (!context) {
    checklistError.value = "登录状态或电脑端地址无效，请返回工作区重新连接。";
    return;
  }
  const request = checklistRequestGuard.begin(context);
  const requestedTaskId = taskId.value;
  checklistLoading.value = true;
  checklistError.value = "";
  try {
    const result = await fetchTaskChecklist(
      context.backendUrl,
      context.token,
      requestedTaskId,
    );
    if (!checklistRequestGuard.isCurrent(request, readSessionContext())
        || taskId.value !== requestedTaskId
        || !task.value
        || task.value.id !== requestedTaskId) {
      return;
    }
    const knownVersion = Math.max(task.value.version, checklistTaskVersion.value);
    if (result.taskVersion < knownVersion) return;
    checklistItems.value = result.items;
    checklistTaskVersion.value = result.taskVersion;
    if (result.taskVersion > task.value.version) {
      task.value = { ...task.value, version: result.taskVersion };
    }
  } catch (failure) {
    if (!checklistRequestGuard.isCurrent(request, readSessionContext())) return;
    if (failure instanceof MobileApiError && failure.status === 401) {
      checklistError.value = "登录状态已失效，正在返回登录页。";
      notifySessionExpired();
      return;
    }
    checklistError.value = checklistErrorMessage(failure);
  } finally {
    if (checklistRequestGuard.isCurrent(request, readSessionContext())) {
      checklistLoading.value = false;
    } else if (checklistRequestGuard.isLatest(request)) {
      checklistItems.value = [];
      checklistLoading.value = false;
      checklistError.value = "登录状态或电脑端地址已更改，请返回后重新打开任务。";
    }
  }
}

async function loadComments(page = commentsPage.value) {
  if (taskId.value === null || !task.value) return;
  const context = readSessionContext();
  if (!context) {
    commentsError.value = "登录状态或电脑端地址无效，请返回工作区重新连接。";
    return;
  }
  const request = commentsRequestGuard.begin(context);
  const requestedTaskId = taskId.value;
  commentsLoading.value = true;
  commentsError.value = "";
  try {
    const result = await fetchTaskComments(
      context.backendUrl,
      context.token,
      requestedTaskId,
      page,
      commentPageSize,
    );
    if (!commentsRequestGuard.isCurrent(request, readSessionContext())
        || taskId.value !== requestedTaskId
        || task.value?.id !== requestedTaskId) {
      return;
    }
    comments.value = result.items;
    commentsPage.value = result.page;
    commentsTotal.value = result.total;
  } catch (failure) {
    if (!commentsRequestGuard.isCurrent(request, readSessionContext())) return;
    if (failure instanceof MobileApiError && failure.status === 401) {
      commentsError.value = "登录状态已失效，正在返回登录页。";
      notifySessionExpired();
      return;
    }
    commentsError.value = commentErrorMessage(failure);
  } finally {
    if (commentsRequestGuard.isCurrent(request, readSessionContext())) {
      commentsLoading.value = false;
    } else if (commentsRequestGuard.isLatest(request)) {
      comments.value = [];
      commentsLoading.value = false;
      commentsError.value = "登录状态或电脑端地址已更改，请返回后重新打开任务。";
    }
  }
}

async function saveStatus() {
  if (!task.value || !canEditStatus.value) return;
  if (selectedStatus.value === task.value.status) return;
  const context = readSessionContext();
  if (!context) {
    errorMessage.value = "登录状态或电脑端地址无效，请返回工作区重新连接。";
    notifySessionExpired();
    return;
  }
  if (!taskWriteGate.tryStart()) return;

  const request = taskWriteRequestGuard.begin(context);
  taskWriteBusy.value = true;
  statusFeedback.value = "";
  try {
    const updated = await updateTaskStatus(
      context.backendUrl,
      context.token,
      task.value.id,
      selectedStatus.value,
      task.value.sortOrder,
      task.value.version,
    );
    if (!taskWriteRequestGuard.isCurrent(request, readSessionContext())) return;
    task.value = updated;
    selectedStatus.value = updated.status;
    statusFeedback.value = "任务状态已更新。";
    eventChannel?.emit("task-detail-task-updated", {
      id: updated.id,
      projectId: updated.projectId,
    });
  } catch (failure) {
    if (!taskWriteRequestGuard.isCurrent(request, readSessionContext())) return;
    if (failure instanceof MobileApiError && failure.status === 401) {
      errorMessage.value = "登录状态已失效，正在返回登录页。";
      notifySessionExpired();
      return;
    }
    if (failure instanceof MobileApiError && failure.code === "VERSION_CONFLICT") {
      await loadDetail();
      if (taskWriteRequestGuard.isCurrent(request, readSessionContext())) {
        statusFeedback.value = task.value
          ? "任务刚被其他成员更新，详情已刷新，请重新确认状态。"
          : "任务刚被更新，详情刷新失败，请稍后重试。";
      }
      return;
    }
    if (failure instanceof MobileApiError && failure.code === "PROJECT_READ_ONLY") {
      statusContext.value = {
        ...statusContext.value,
        projectStatus: "ARCHIVED",
        canMoveStatus: false,
      };
    } else if (failure instanceof MobileApiError && failure.code === "FORBIDDEN") {
      statusContext.value = {
        ...statusContext.value,
        canMoveStatus: false,
      };
    }
    statusFeedback.value = taskDetailErrorMessage(failure);
  } finally {
    if (taskWriteRequestGuard.isLatest(request)) {
      taskWriteGate.finish();
      taskWriteBusy.value = false;
    }
  }
}

async function runChecklistWrite(work, apply) {
  if (!task.value || !canEditChecklist.value) return;
  const context = readSessionContext();
  if (!context) {
    checklistFeedback.value = "登录状态或电脑端地址无效，请返回工作区重新连接。";
    notifySessionExpired();
    return;
  }
  if (!taskWriteGate.tryStart()) return;
  const request = taskWriteRequestGuard.begin(context);
  taskWriteBusy.value = true;
  checklistFeedback.value = "";
  try {
    const result = await work(context);
    if (!taskWriteRequestGuard.isCurrent(request, readSessionContext())) return;
    if (result.taskVersion !== task.value.version + 1) {
      throw new MobileApiError(200, "INVALID_RESPONSE", "任务清单版本响应异常。");
    }
    task.value = { ...task.value, version: result.taskVersion };
    checklistTaskVersion.value = result.taskVersion;
    apply(result);
    checklistFeedback.value = "任务清单已更新。";
    eventChannel?.emit("task-detail-task-updated", {
      id: task.value.id,
      projectId: task.value.projectId,
    });
  } catch (failure) {
    if (!taskWriteRequestGuard.isCurrent(request, readSessionContext())) return;
    if (failure instanceof MobileApiError && failure.status === 401) {
      checklistFeedback.value = "登录状态已失效，正在返回登录页。";
      notifySessionExpired();
      return;
    }
    if (failure instanceof MobileApiError && failure.code === "VERSION_CONFLICT") {
      await loadDetail();
      if (taskWriteRequestGuard.isCurrent(request, readSessionContext())) {
        checklistFeedback.value = task.value
          ? "任务刚被其他成员更新，数据已刷新，请重新确认操作。"
          : "任务刚被更新，数据刷新失败，请稍后重试。";
      }
      return;
    }
    if (failure instanceof MobileApiError && failure.code === "PROJECT_READ_ONLY") {
      statusContext.value = {
        ...statusContext.value,
        projectStatus: "ARCHIVED",
        canMoveStatus: false,
      };
    } else if (failure instanceof MobileApiError && failure.code === "FORBIDDEN") {
      statusContext.value = { ...statusContext.value, canMoveStatus: false };
    }
    checklistFeedback.value = checklistErrorMessage(failure);
  } finally {
    if (taskWriteRequestGuard.isLatest(request)) {
      taskWriteGate.finish();
      taskWriteBusy.value = false;
    }
  }
}

function sortedChecklist(items) {
  return [...items].sort((first, second) =>
    first.sortOrder - second.sortOrder || first.id - second.id);
}

async function addChecklistItem() {
  if (checklistItems.value.length >= 20) {
    checklistFeedback.value = "每个任务最多添加 20 项清单。";
    return;
  }
  await runChecklistWrite(
    (context) => createTaskChecklistItem(
      context.backendUrl,
      context.token,
      task.value.id,
      checklistDraft.value,
      task.value.version,
    ),
    (result) => {
      checklistItems.value = sortedChecklist([...checklistItems.value, result.item]);
      checklistDraft.value = "";
      editingChecklistItemId.value = null;
    },
  );
}

function beginChecklistEdit(item) {
  if (!canEditChecklist.value || taskWriteBusy.value) return;
  editingChecklistItemId.value = item.id;
  editingChecklistContent.value = item.content;
  checklistFeedback.value = "";
}

function cancelChecklistEdit() {
  editingChecklistItemId.value = null;
  editingChecklistContent.value = "";
}

async function saveChecklistEdit(item) {
  await runChecklistWrite(
    (context) => updateTaskChecklistItem(
      context.backendUrl,
      context.token,
      task.value.id,
      item.id,
      {
        content: editingChecklistContent.value,
        isDone: item.isDone,
        sortOrder: item.sortOrder,
        version: task.value.version,
      },
    ),
    (result) => {
      checklistItems.value = checklistItems.value.map((current) =>
        current.id === item.id ? result.item : current);
      cancelChecklistEdit();
    },
  );
}

async function toggleChecklistItem(item, event) {
  const isDone = event?.detail?.value === true;
  await runChecklistWrite(
    (context) => updateTaskChecklistItem(
      context.backendUrl,
      context.token,
      task.value.id,
      item.id,
      {
        content: item.content,
        isDone,
        sortOrder: item.sortOrder,
        version: task.value.version,
      },
    ),
    (result) => {
      checklistItems.value = checklistItems.value.map((current) =>
        current.id === item.id ? result.item : current);
    },
  );
}

async function deleteChecklistItem(item) {
  await runChecklistWrite(
    (context) => deleteTaskChecklistItem(
      context.backendUrl,
      context.token,
      task.value.id,
      item.id,
      task.value.version,
    ),
    () => {
      checklistItems.value = checklistItems.value.filter((current) =>
        current.id !== item.id);
      if (editingChecklistItemId.value === item.id) cancelChecklistEdit();
    },
  );
}

// ===== FeelCurve 同源长按蓄力删除（替代 uni.showModal 二次确认弹窗） =====
const HOLD_DELETE_MS = 1300;
const holdActiveKey = ref("");
const holdRatio = ref(0);
let holdAction = null;
let holdStartX = 0;
let holdStartY = 0;
let lastTouchAt = 0;
let holdHintTimer = null;

function pushFeedback(targetRef, text) {
  targetRef.value = "";
  clearTimeout(holdHintTimer);
  holdHintTimer = setTimeout(() => { targetRef.value = text; }, 20);
}

const holdTimer = createHoldTimer({
  holdMs: HOLD_DELETE_MS,
  onProgress(key, ratio) {
    if (holdActiveKey.value === key) holdRatio.value = ratio;
  },
  onComplete(key) {
    const run = holdAction;
    holdAction = null;
    holdActiveKey.value = "";
    holdRatio.value = 0;
    safeVibrate();
    if (typeof run === "function") run();
  },
});

function holdTouchPoint(event) {
  return event?.touches?.[0] || event?.changedTouches?.[0] || event || null;
}

function beginHoldBase(key, run, event) {
  if (holdTimer.isActive()) return;
  const point = holdTouchPoint(event);
  holdStartX = Number(point?.clientX) || 0;
  holdStartY = Number(point?.clientY) || 0;
  if (event?.type?.startsWith("touch")) lastTouchAt = Date.now();
  holdAction = run;
  holdActiveKey.value = key;
  holdRatio.value = 0;
  safeVibrate();
  holdTimer.start(key);
}

function beginHoldChecklist(item, event) {
  if (!canEditChecklist.value || taskWriteBusy.value) return;
  beginHoldBase(`cl:${item.id}`, () => { void deleteChecklistItem(item); }, event);
}

function beginHoldComment(comment, event) {
  if (!canDeleteComment(comment) || commentMutationBusy.value) return;
  beginHoldBase(`cm:${comment.id}`, () => { void deleteComment(comment); }, event);
}

function moveHold(event) {
  if (!holdActiveKey.value) return;
  const point = holdTouchPoint(event);
  if (!point) return;
  const dx = (Number(point.clientX) || 0) - holdStartX;
  const dy = (Number(point.clientY) || 0) - holdStartY;
  // 手指滑出超过 14px 自动取消蓄力，避免边滚动边误删
  if (Math.hypot(dx, dy) > 14) cancelHoldSilent();
}

function cancelHoldSilent() {
  holdAction = null;
  holdTimer.cancel(false);
  holdActiveKey.value = "";
  holdRatio.value = 0;
}

function endHold(event) {
  if (event?.type?.startsWith("touch")) lastTouchAt = Date.now();
  if (!holdActiveKey.value) return;
  const key = holdActiveKey.value;
  const ratio = holdRatio.value;
  const isChecklist = key.startsWith("cl:");
  cancelHoldSilent();
  if (ratio >= 1) return; // 已触发完成
  const tip = ratio < 0.12
    ? "长按删除按钮约 1.3 秒蓄满进度即可删除，轻点不会误删。"
    : "未蓄满进度，已取消本次删除。";
  pushFeedback(isChecklist ? checklistFeedback : commentsFeedback, tip);
}

function leaveHoldMouse(event) {
  if (Date.now() - lastTouchAt < 650) return; // 忽略触屏合成的 mouse 事件
  if (holdTimer.isActive()) endHold(event);
}

function toggleDueHasTime() {
  fieldDraft.value = { ...fieldDraft.value, dueHasTime: !fieldDraft.value.dueHasTime };
  safeVibrate();
}

function canEditComment(comment) {
  return statusContext.value.ready
    && canEditTaskComment(
      comment,
      statusContext.value.currentUserId,
      statusContext.value.projectStatus,
    );
}

function canDeleteComment(comment) {
  return statusContext.value.ready
    && canDeleteTaskComment(
      comment,
      statusContext.value.currentUserId,
      statusContext.value.projectOwnerId,
      statusContext.value.projectStatus,
    );
}

function beginCommentEdit(comment) {
  if (!canEditComment(comment) || commentMutationBusy.value) return;
  editingCommentId.value = comment.id;
  editingCommentContent.value = comment.content;
  commentsFeedback.value = "";
}

function cancelCommentEdit() {
  editingCommentId.value = null;
  editingCommentContent.value = "";
}

async function runCommentMutation(work, apply) {
  if (commentMutationBusy.value || !canWriteComments.value || !task.value) return;
  const context = readSessionContext();
  if (!context) {
    commentsFeedback.value = "登录状态或电脑端地址无效，请返回工作区重新连接。";
    notifySessionExpired();
    return;
  }
  const request = commentMutationGuard.begin(context);
  const requestedTaskId = task.value.id;
  commentMutationBusy.value = true;
  commentsFeedback.value = "";
  try {
    const result = await work(context, requestedTaskId);
    if (!commentMutationGuard.isCurrent(request, readSessionContext())
        || task.value?.id !== requestedTaskId) {
      return;
    }
    await apply(result);
  } catch (failure) {
    if (!commentMutationGuard.isCurrent(request, readSessionContext())) return;
    if (failure instanceof MobileApiError && failure.status === 401) {
      commentsFeedback.value = "登录状态已失效，正在返回登录页。";
      notifySessionExpired();
      return;
    }
    if (failure instanceof MobileApiError && failure.code === "PROJECT_READ_ONLY") {
      statusContext.value = { ...statusContext.value, projectStatus: "ARCHIVED" };
    }
    commentsFeedback.value = commentErrorMessage(failure);
  } finally {
    if (commentMutationGuard.isLatest(request)) commentMutationBusy.value = false;
  }
}

async function submitComment() {
  if (!commentDraftValid.value || !canWriteComments.value) return;
  await runCommentMutation(
    (context, currentTaskId) => createTaskComment(
      context.backendUrl,
      context.token,
      currentTaskId,
      commentDraft.value,
    ),
    async () => {
      commentDraft.value = "";
      commentsTotal.value += 1;
      const lastPage = Math.max(1, Math.ceil(commentsTotal.value / commentPageSize));
      await loadComments(lastPage);
      commentsFeedback.value = "评论已发布。";
    },
  );
}

async function saveCommentEdit(comment) {
  await runCommentMutation(
    (context, currentTaskId) => updateTaskComment(
      context.backendUrl,
      context.token,
      currentTaskId,
      comment.id,
      editingCommentContent.value,
    ),
    (updated) => {
      comments.value = comments.value.map((current) =>
        current.id === comment.id ? updated : current);
      cancelCommentEdit();
      commentsFeedback.value = "评论已更新。";
    },
  );
}

async function deleteComment(comment) {
  await runCommentMutation(
    (context, currentTaskId) => deleteTaskComment(
      context.backendUrl,
      context.token,
      currentTaskId,
      comment.id,
    ),
    async () => {
      commentsTotal.value = Math.max(0, commentsTotal.value - 1);
      if (editingCommentId.value === comment.id) cancelCommentEdit();
      const lastPage = Math.max(1, Math.ceil(commentsTotal.value / commentPageSize));
      await loadComments(Math.min(commentsPage.value, lastPage));
      commentsFeedback.value = "评论已删除。";
    },
  );
}

function beginFieldEdit() {
  if (!canEditFields.value || fieldsSaving.value || !task.value) return;
  fieldDraft.value = {
    title: task.value.title,
    description: task.value.description,
    priority: task.value.priority,
    dueAt: task.value.dueAt || "",
    dueHasTime: task.value.dueHasTime,
  };
  fieldsFeedback.value = "";
  fieldsEditing.value = true;
}

function cancelFieldEdit() {
  fieldsEditing.value = false;
  fieldsFeedback.value = "";
}

async function saveFields() {
  if (!fieldsEditing.value || fieldsSaving.value || !canEditFields.value || !task.value) return;
  const context = readSessionContext();
  if (!context) {
    fieldsFeedback.value = "登录状态或电脑端地址无效，请返回工作区重新连接。";
    notifySessionExpired();
    return;
  }
  const request = taskWriteRequestGuard.begin(context);
  fieldsSaving.value = true;
  fieldsFeedback.value = "";
  try {
    const updated = await updateTaskFields(
      context.backendUrl,
      context.token,
      task.value.id,
      { ...fieldDraft.value, version: task.value.version },
    );
    if (!taskWriteRequestGuard.isCurrent(request, readSessionContext())) return;
    task.value = updated;
    fieldDraft.value = {
      title: updated.title,
      description: updated.description,
      priority: updated.priority,
      dueAt: updated.dueAt || "",
      dueHasTime: updated.dueHasTime,
    };
    fieldsEditing.value = false;
    fieldsFeedback.value = "任务字段已更新。";
    eventChannel?.emit("task-detail-task-updated", {
      id: updated.id,
      projectId: updated.projectId,
    });
  } catch (failure) {
    if (!taskWriteRequestGuard.isCurrent(request, readSessionContext())) return;
    if (failure instanceof MobileApiError && failure.status === 401) {
      notifySessionExpired();
      return;
    }
    if (failure instanceof MobileApiError && failure.code === "VERSION_CONFLICT") {
      await loadDetail();
      fieldsFeedback.value = "任务刚被其他成员更新，详情已刷新，请重新确认后再保存。";
      return;
    }
    if (failure instanceof MobileApiError
        && (failure.code === "PROJECT_READ_ONLY" || failure.code === "FORBIDDEN")) {
      statusContext.value = {
        ...statusContext.value,
        projectStatus: failure.code === "PROJECT_READ_ONLY"
          ? "ARCHIVED"
          : statusContext.value.projectStatus,
      };
    }
    fieldsFeedback.value = taskDetailErrorMessage(failure);
  } finally {
    if (taskWriteRequestGuard.isLatest(request)) fieldsSaving.value = false;
  }
}

function beginAssigneeEdit() {
  if (!canReplaceAssigneeSet.value || assigneesSaving.value || !task.value) return;
  assigneeDraftIds.value = task.value.assignees.map((assignee) => Number(assignee.userId));
  memberQuery.value = "";
  memberResults.value = [];
  memberSearchError.value = "";
  assigneesFeedback.value = "";
  assigneesEditing.value = true;
}

function cancelAssigneeEdit() {
  assigneesEditing.value = false;
  memberQuery.value = "";
  memberResults.value = [];
  memberSearchError.value = "";
}

function toggleAssignee(userId) {
  const normalizedId = Number(userId);
  if (!Number.isSafeInteger(normalizedId) || normalizedId <= 0) return;
  if (assigneeDraftIds.value.includes(normalizedId)) {
    assigneeDraftIds.value = assigneeDraftIds.value.filter((id) => id !== normalizedId);
  } else if (assigneeDraftIds.value.length < 5) {
    assigneeDraftIds.value = [...assigneeDraftIds.value, normalizedId];
  } else {
    assigneesFeedback.value = "任务最多设置 5 名负责人。";
  }
}

async function searchMembers() {
  if (!assigneesEditing.value || !statusContext.value.projectId) return;
  const query = memberQuery.value;
  if (!query.trim()) {
    memberResults.value = [];
    memberSearchError.value = "";
    return;
  }
  const context = readSessionContext();
  if (!context) {
    memberSearchError.value = "登录状态或电脑端地址无效。";
    return;
  }
  const request = memberSearchGuard.begin(context);
  memberSearchLoading.value = true;
  memberSearchError.value = "";
  try {
    const results = await searchProjectMembers(
      context.backendUrl,
      context.token,
      statusContext.value.projectId,
      query,
    );
    if (!memberSearchGuard.isCurrent(request, readSessionContext())) return;
    memberResults.value = results;
  } catch (failure) {
    if (!memberSearchGuard.isCurrent(request, readSessionContext())) return;
    memberSearchError.value = taskDetailErrorMessage(failure);
  } finally {
    if (memberSearchGuard.isLatest(request)) memberSearchLoading.value = false;
  }
}

async function saveAssignees() {
  if (!assigneesEditing.value || assigneesSaving.value || !canReplaceAssigneeSet.value || !task.value) return;
  const context = readSessionContext();
  if (!context) {
    assigneesFeedback.value = "登录状态或电脑端地址无效，请返回工作区重新连接。";
    notifySessionExpired();
    return;
  }
  const request = taskWriteRequestGuard.begin(context);
  assigneesSaving.value = true;
  assigneesFeedback.value = "";
  try {
    const updated = await updateTaskAssignees(
      context.backendUrl,
      context.token,
      task.value.id,
      assigneeDraftIds.value,
      task.value.version,
    );
    if (!taskWriteRequestGuard.isCurrent(request, readSessionContext())) return;
    task.value = updated;
    assigneeDraftIds.value = updated.assignees.map((assignee) => Number(assignee.userId));
    assigneesEditing.value = false;
    assigneesFeedback.value = "任务负责人已更新。";
    eventChannel?.emit("task-detail-task-updated", {
      id: updated.id,
      projectId: updated.projectId,
    });
  } catch (failure) {
    if (!taskWriteRequestGuard.isCurrent(request, readSessionContext())) return;
    if (failure instanceof MobileApiError && failure.status === 401) {
      notifySessionExpired();
      return;
    }
    if (failure instanceof MobileApiError && failure.code === "VERSION_CONFLICT") {
      await loadDetail();
      assigneesFeedback.value = "任务刚被其他成员更新，详情已刷新，请重新确认后再保存。";
      return;
    }
    assigneesFeedback.value = taskDetailErrorMessage(failure);
  } finally {
    if (taskWriteRequestGuard.isLatest(request)) assigneesSaving.value = false;
  }
}

const statusSegIndex = computed(() => {
  const index = statusChoices.findIndex((choice) => choice.value === selectedStatus.value);
  return index < 0 ? 0 : index;
});

let jellyCleanup = null;

function formatCommentTime(value) {
  return typeof value === "string" ? value.replace("T", " ").slice(0, 16) : "";
}

function selectStatus(value) {
  if (canEditStatus.value && !savingStatus.value) {
    selectedStatus.value = value;
    statusFeedback.value = "";
  }
}

function formatDueAt(value) {
  return value ? value.replace("T", " ") : "未设置";
}

onLoad((options) => {
  taskId.value = parseTaskId(options?.taskId);
  const pages = getCurrentPages();
  eventChannel = pages[pages.length - 1]?.getOpenerEventChannel?.() ?? null;
  eventChannel?.on("task-detail-open-context", (context) => {
    statusContext.value = {
      ready: true,
      projectStatus: context?.projectStatus ?? null,
      canMoveStatus: context?.canMoveStatus === true,
      currentUserId: Number.isSafeInteger(Number(context?.currentUserId))
        ? Number(context.currentUserId)
        : null,
      projectOwnerId: Number.isSafeInteger(Number(context?.projectOwnerId))
        ? Number(context.projectOwnerId)
        : null,
      projectId: parseTaskId(context?.projectId),
    };
  });
  jellyCleanup = installTouchJelly();
  void loadDetail();
});

onUnload(() => {
  requestGuard.invalidate();
  checklistRequestGuard.invalidate();
  commentsRequestGuard.invalidate();
  commentMutationGuard.invalidate();
  memberSearchGuard.invalidate();
  taskWriteRequestGuard.invalidate();
  holdTimer.dispose();
  clearTimeout(holdHintTimer);
  if (typeof jellyCleanup === "function") jellyCleanup();
});
</script>

<template>
  <view class="detail-page">
    <view class="aurora-bg" aria-hidden="true"></view>

    <!-- #ifdef H5 -->
    <view class="d-navbar">
      <view class="d-navbar-inner">
        <button class="nav-back" @tap="goBack">
          <text class="nav-back-icon">‹</text><text>返回</text>
        </button>
        <text class="nav-title">任务详情</text>
        <view class="nav-side"></view>
      </view>
    </view>
    <!-- #endif -->

    <view class="d-body">
      <view v-if="loading" class="state-skeleton-wrap" aria-label="正在加载任务详情">
        <view class="sk-bar sk-w-60 sk-shimmer detail-skeleton sk-title-bar"></view>
        <view class="sk-seg-bar sk-shimmer detail-skeleton"></view>
        <view class="glass-card d-sec sk-detail-card">
          <view class="sk-bar sk-w-80 sk-shimmer detail-skeleton"></view>
          <view class="sk-bar sk-w-65 sk-shimmer detail-skeleton"></view>
          <view class="sk-bar sk-w-45 sk-shimmer detail-skeleton"></view>
          <view class="sk-bar sk-w-70 sk-shimmer detail-skeleton"></view>
        </view>
        <view class="glass-card d-sec sk-detail-card">
          <view class="sk-bar sk-w-35 sk-shimmer detail-skeleton"></view>
          <view class="sk-bar sk-w-100 sk-shimmer detail-skeleton"></view>
          <view class="sk-bar sk-w-85 sk-shimmer detail-skeleton"></view>
        </view>
      </view>
      <view v-else-if="errorMessage" class="glass-card d-sec state-card" role="alert">
        <text class="state-title">暂时无法显示任务</text>
        <text class="state-copy">{{ errorMessage }}</text>
        <button v-if="canRetry" class="btn-outline btn-inline" @tap="loadDetail">重试</button>
      </view>

      <view v-else-if="task" class="detail-content">
        <text class="d-title-edit">{{ task.title }}</text>

        <!-- 状态分段（原型 .seg） -->
        <view v-if="canEditStatus" class="status-editor">
          <view class="seg status-segments" role="tablist" aria-label="任务状态">
            <view class="status-seg-pill" :style="{ transform: `translateX(${statusSegIndex * 100}%)` }"></view>
            <button
              v-for="choice in statusChoices"
              :key="choice.value"
              class="status-choice"
              :class="{ 'is-on status-choice-selected': selectedStatus === choice.value }"
              :disabled="savingStatus"
              @tap="selectStatus(choice.value)"
            >
              {{ choice.value === 'TODO' ? '待办' : choice.label }}
            </button>
          </view>
          <button
            v-if="selectedStatus !== task.status"
            class="btn-primary status-save-button"
            :disabled="savingStatus"
            @tap="saveStatus"
          >
            {{ savingStatus ? "保存中…" : "更新为「" + (selectedStatus === "DOING" ? "进行中" : selectedStatus === "DONE" ? "已完成" : "待办") + "」" }}
          </button>
        </view>
        <view v-else class="glass-card d-sec readonly-status">
          <view class="d-field readonly-field">
            <text class="d-label">任务状态</text>
            <text class="status-pill" :class="task.status === 'DOING' ? 'sp-doing' : task.status === 'DONE' ? 'sp-done' : 'sp-todo'">
              {{ task.status === 'TODO' ? '待办' : statusLabel(task.status) }}
            </text>
          </view>
          <text v-if="statusContext.ready" class="d-muted-note">
            {{ statusContext.projectStatus === "ARCHIVED" ? "项目已归档，任务为只读状态。" : "仅项目负责人或任务负责人可以更新任务状态。" }}
          </text>
          <text v-else class="d-muted-note">返回任务列表重新进入可确认编辑权限。</text>
        </view>
        <text v-if="statusFeedback" class="d-feedback" role="status">{{ statusFeedback }}</text>

        <!-- 属性字段玻璃卡（原型 .glass-card.d-sec .d-field） -->
        <view class="glass-card d-sec fields-card">
          <view
            class="d-field"
            :class="{ 'd-field-clickable': canReplaceAssigneeSet && !assigneesEditing }"
            @tap="canReplaceAssigneeSet && !assigneesEditing && beginAssigneeEdit()"
          >
            <text class="d-label">负责人</text>
            <view class="d-val">
              <view v-if="assigneeAvatars.length" class="avatar-stack">
                <text v-for="item in assigneeAvatars" :key="item.key" class="avatar" :class="item.cls">{{ item.initial }}</text>
              </view>
              <text class="d-val-text">{{ assigneeNames.join('、') }}</text>
              <text v-if="canReplaceAssigneeSet" class="chev">›</text>
            </view>
          </view>
          <view
            class="d-field"
            :class="{ 'd-field-clickable': canEditFields && !fieldsEditing }"
            @tap="canEditFields && !fieldsEditing && beginFieldEdit()"
          >
            <text class="d-label">截止时间</text>
            <view class="d-val">
              <text class="tag" :class="dueTagClass(task)">{{ dueDisplayText(task) }}</text>
              <text v-if="canEditFields" class="chev">›</text>
            </view>
          </view>
          <view
            class="d-field"
            :class="{ 'd-field-clickable': canEditFields && !fieldsEditing }"
            @tap="canEditFields && !fieldsEditing && beginFieldEdit()"
          >
            <text class="d-label">优先级</text>
            <view class="d-val">
              <text class="prio" :class="priorityTone(task.priority)">
                <text class="p-dot"></text>{{ priorityShort(task.priority) }}
              </text>
              <text v-if="canEditFields" class="chev">›</text>
            </view>
          </view>
          <view class="d-field">
            <text class="d-label">所属状态</text>
            <view class="d-val">
              <text class="tag" :class="statusContext.projectStatus === 'ARCHIVED' ? 'tag-warning' : 'tag-success'">
                {{ statusContext.projectStatus === 'ARCHIVED' ? '项目已归档' : '项目进行中' }}
              </text>
              <text class="d-muted-inline">{{ canEditFields ? '可编辑' : '仅查看' }}</text>
            </view>
          </view>
        </view>

        <!-- 负责人编辑卡 -->
        <view v-if="assigneesEditing" class="glass-card d-sec">
          <view class="sec-head-row">
            <text class="d-sec-title">选择负责人 · {{ assigneeDraftIds.length }}/5</text>
          </view>
          <view class="search-row">
            <input
              v-model="memberQuery"
              class="input search-input"
              placeholder="搜索项目成员昵称或用户名"
              confirm-type="search"
              @confirm="searchMembers"
            />
            <button class="pill-btn pill-btn-ghost" :disabled="memberSearchLoading" @tap="searchMembers">
              {{ memberSearchLoading ? "搜索中" : "搜索" }}
            </button>
          </view>
          <text v-if="memberSearchError" class="d-feedback">{{ memberSearchError }}</text>
          <view
            v-for="member in memberResults"
            :key="member.id"
            class="member-result"
            @tap="toggleAssignee(member.id)"
          >
            <text class="member-name">{{ member.nickname || member.username }}</text>
            <view class="tf-check" :class="{ 'tf-check-on': assigneeDraftIds.includes(Number(member.id)) }">
              <text v-if="assigneeDraftIds.includes(Number(member.id))" class="tf-check-mark">✓</text>
            </view>
          </view>
          <view class="edit-actions">
            <button class="pill-btn" :disabled="assigneesSaving" @tap="saveAssignees">
              {{ assigneesSaving ? "保存中…" : "保存负责人" }}
            </button>
            <button class="pill-btn pill-btn-ghost" :disabled="assigneesSaving" @tap="cancelAssigneeEdit">取消</button>
          </view>
          <text v-if="assigneesFeedback" class="d-feedback" role="status">{{ assigneesFeedback }}</text>
        </view>
        <text v-else-if="assigneesFeedback" class="d-feedback" role="status">{{ assigneesFeedback }}</text>

        <!-- 描述玻璃卡 -->
        <view class="glass-card d-sec">
          <view class="sec-head-row">
            <text class="d-sec-title">描述</text>
            <button v-if="canEditFields && !fieldsEditing" class="text-action" @tap="beginFieldEdit">编辑</button>
          </view>
          <view v-if="fieldsEditing" class="field-editor">
            <text class="field-caption">任务标题</text>
            <input v-model="fieldDraft.title" class="input" maxlength="100" placeholder="任务标题" />
            <text class="field-caption">描述内容</text>
            <textarea
              v-model="fieldDraft.description"
              class="input field-textarea"
              maxlength="2000"
              placeholder="补充背景、目标与验收要点…"
              auto-height
            />
            <text class="field-caption">优先级</text>
            <picker
              mode="selector"
              :range="[{ value: 'LOW', label: '低' }, { value: 'MEDIUM', label: '中' }, { value: 'HIGH', label: '高' }]"
              range-key="label"
              :value="fieldDraft.priority === 'LOW' ? 0 : fieldDraft.priority === 'HIGH' ? 2 : 1"
              @change="fieldDraft.priority = ['LOW', 'MEDIUM', 'HIGH'][Number($event.detail.value)]"
            >
              <view class="field-picker">
                <text>当前优先级：{{ priorityLabel(fieldDraft.priority) }}</text>
                <text class="chev">›</text>
              </view>
            </picker>
            <text class="field-caption">截止时间（格式 YYYY-MM-DD 或 YYYY-MM-DD HH:mm 对应的 T 格式）</text>
            <view class="field-due-row">
              <input v-model="fieldDraft.dueAt" class="input due-input" placeholder="如 2026-12-31T18:00" />
            </view>
            <view class="switch-row">
              <text class="switch-label">精确到具体时间</text>
              <view
                class="tf-switch"
                :class="{ 'tf-switch-on': fieldDraft.dueHasTime }"
                role="switch"
                :aria-checked="fieldDraft.dueHasTime"
                @tap="toggleDueHasTime"
              >
                <view class="tf-switch-thumb"></view>
              </view>
            </view>
            <view class="edit-actions">
              <button class="pill-btn" :disabled="fieldsSaving" @tap="saveFields">
                {{ fieldsSaving ? "保存中…" : "保存" }}
              </button>
              <button class="pill-btn pill-btn-ghost" :disabled="fieldsSaving" @tap="cancelFieldEdit">取消</button>
            </view>
          </view>
          <text v-else class="d-desc-text">{{ task.description || "暂无描述" }}</text>
          <text v-if="fieldsFeedback" class="d-feedback" role="status">{{ fieldsFeedback }}</text>
        </view>

        <!-- 子任务清单玻璃卡 -->
        <view class="glass-card d-sec">
          <view class="sec-head-row">
            <text class="d-sec-title">子任务 · {{ doneChecklistCount }}/{{ checklistItems.length }}</text>
          </view>
          <view v-if="checklistLoading" class="sk-mini-list" aria-label="正在加载子任务">
            <view class="sk-bar sk-w-85 sk-shimmer detail-skeleton"></view>
            <view class="sk-bar sk-w-60 sk-shimmer detail-skeleton"></view>
          </view>
          <view v-else-if="checklistError" class="d-muted-state" role="alert">
            <text>{{ checklistError }}</text>
            <button class="mini-btn" @tap="loadChecklist">重试</button>
          </view>
          <view v-else class="checklist-content">
            <view v-if="checklistItems.length === 0" class="d-muted-state">暂无子任务</view>
            <view v-for="item in checklistItems" :key="item.id" class="check-item">
              <view class="check-row-top">
                <view
                  class="tf-check"
                  :class="{ 'tf-check-on': item.isDone, 'tf-check-disabled': !canEditChecklist || taskWriteBusy }"
                  role="checkbox"
                  :aria-checked="item.isDone"
                  @tap="canEditChecklist && !taskWriteBusy && toggleChecklistItem(item, { detail: { value: !item.isDone } })"
                >
                  <text v-if="item.isDone" class="tf-check-mark">✓</text>
                </view>

                <view v-if="editingChecklistItemId === item.id" class="check-edit-box">
                  <input v-model="editingChecklistContent" class="input" :disabled="taskWriteBusy" confirm-type="done" @confirm="saveChecklistEdit(item)" />
                  <view class="mini-actions edit-sub-actions">
                    <button class="mini-btn mini-btn-primary" :disabled="taskWriteBusy" @tap="saveChecklistEdit(item)">保存</button>
                    <button class="mini-btn" :disabled="taskWriteBusy" @tap="cancelChecklistEdit">取消</button>
                  </view>
                </view>
                <text
                  v-else
                  class="check-text"
                  :class="{ 'check-done': item.isDone }"
                  @tap="canEditChecklist && !taskWriteBusy && toggleChecklistItem(item, { detail: { value: !item.isDone } })"
                >{{ item.content }}</text>

                <view v-if="canEditChecklist && editingChecklistItemId !== item.id" class="mini-actions">
                  <button class="mini-btn" :disabled="taskWriteBusy" @tap="beginChecklistEdit(item)">编辑</button>
                  <view
                    class="hold-btn"
                    :class="{ 'hold-btn-active': holdActiveKey === 'cl:' + item.id, 'hold-btn-disabled': taskWriteBusy }"
                    role="button"
                    aria-label="长按删除子任务"
                    @touchstart="beginHoldChecklist(item, $event)"
                    @touchmove="moveHold"
                    @touchend="endHold"
                    @touchcancel="endHold"
                    @mousedown="beginHoldChecklist(item, $event)"
                    @mouseup="endHold"
                    @mouseleave="leaveHoldMouse"
                  >
                    <view class="hold-fill" :style="{ transform: `scaleX(${holdActiveKey === 'cl:' + item.id ? holdRatio : 0})` }"></view>
                    <text class="hold-label">{{ holdActiveKey === 'cl:' + item.id ? '松开取消' : '长按删除' }}</text>
                  </view>
                </view>
              </view>
            </view>

            <view v-if="canEditChecklist" class="pill-input-row checklist-add">
              <input
                v-model="checklistDraft"
                class="pill-input"
                placeholder="添加子任务，回车创建"
                :disabled="taskWriteBusy || checklistItems.length >= 20"
                confirm-type="done"
                @confirm="addChecklistItem"
              />
              <button
                class="pill-btn"
                :disabled="taskWriteBusy || checklistItems.length >= 20"
                @tap="addChecklistItem"
              >添加</button>
            </view>
            <text v-else class="d-muted-note checklist-note">
              {{ statusContext.projectStatus === "ARCHIVED" ? "项目已归档，子任务为只读状态。" : "仅项目负责人或任务负责人可以修改子任务。" }}
            </text>
            <text v-if="checklistFeedback" class="d-feedback" role="status">{{ checklistFeedback }}</text>
          </view>
        </view>

        <!-- 评论玻璃卡（原型头像 + 气泡） -->
        <view class="glass-card d-sec">
          <view class="sec-head-row">
            <text class="d-sec-title">评论 · {{ commentsTotal }} · 支持 @成员</text>
          </view>
          <view v-if="commentsLoading" class="sk-mini-list" aria-label="正在加载评论">
            <view class="sk-bar sk-w-90 sk-shimmer detail-skeleton"></view>
            <view class="sk-bar sk-w-70 sk-shimmer detail-skeleton"></view>
          </view>
          <view v-else-if="commentsError" class="d-muted-state" role="alert">
            <text>{{ commentsError }}</text>
            <button class="mini-btn" @tap="loadComments(commentsPage)">重试</button>
          </view>
          <view v-else class="comment-content">
            <view v-if="comments.length === 0" class="d-muted-state">暂无评论</view>
            <view v-for="comment in comments" :key="comment.id" class="comment">
              <text class="avatar" :class="avatarClass(comment.userId || comment.id)">
                {{ avatarText(comment.nickname || comment.username) }}
              </text>
              <view class="c-body">
                <view class="c-head">
                  <text class="c-author">{{ comment.nickname || comment.username }}</text>
                  <text class="c-time">{{ formatCommentTime(comment.createdAt) }}{{ comment.editedAt ? ' · 已编辑' : '' }}</text>
                  <view v-if="editingCommentId !== comment.id && (canEditComment(comment) || canDeleteComment(comment))" class="c-ops">
                    <text v-if="canEditComment(comment)" class="c-op" @tap="beginCommentEdit(comment)">编辑</text>
                    <view
                      v-if="canDeleteComment(comment)"
                      class="hold-btn hold-btn-sm"
                      :class="{ 'hold-btn-active': holdActiveKey === 'cm:' + comment.id }"
                      role="button"
                      aria-label="长按删除评论"
                      @touchstart="beginHoldComment(comment, $event)"
                      @touchmove="moveHold"
                      @touchend="endHold"
                      @touchcancel="endHold"
                      @mousedown="beginHoldComment(comment, $event)"
                      @mouseup="endHold"
                      @mouseleave="leaveHoldMouse"
                    >
                      <view class="hold-fill" :style="{ transform: `scaleX(${holdActiveKey === 'cm:' + comment.id ? holdRatio : 0})` }"></view>
                      <text class="hold-label">{{ holdActiveKey === 'cm:' + comment.id ? '松开取消' : '长按删除' }}</text>
                    </view>
                  </view>
                </view>
                <view v-if="editingCommentId === comment.id" class="comment-edit">
                  <textarea
                    v-model="editingCommentContent"
                    class="input field-textarea"
                    :disabled="commentMutationBusy"
                    maxlength="500"
                    auto-height
                  />
                  <view class="mini-actions edit-sub-actions">
                    <button
                      class="mini-btn mini-btn-primary"
                      :disabled="commentMutationBusy || !editingCommentValid"
                      @tap="saveCommentEdit(comment)"
                    >保存</button>
                    <button class="mini-btn" :disabled="commentMutationBusy" @tap="cancelCommentEdit">取消</button>
                  </view>
                </view>
                <view v-else class="c-text">{{ comment.content }}</view>
              </view>
            </view>

            <view v-if="commentsTotal > commentPageSize" class="pager-bar">
              <button
                class="mini-btn"
                :disabled="commentMutationBusy || commentsLoading || commentsPage <= 1"
                @tap="loadComments(commentsPage - 1)"
              >上一页</button>
              <text class="pager-label">第 {{ commentsPage }} / {{ Math.ceil(commentsTotal / commentPageSize) }} 页</text>
              <button
                class="mini-btn"
                :disabled="commentMutationBusy || commentsLoading || commentsPage >= Math.ceil(commentsTotal / commentPageSize)"
                @tap="loadComments(commentsPage + 1)"
              >下一页</button>
            </view>

            <view v-if="canWriteComments" class="comment-composer">
              <view class="comment-input-row">
                <textarea
                  v-model="commentDraft"
                  class="comment-pill-input"
                  placeholder="评论，@ 选择成员…"
                  :disabled="commentMutationBusy"
                  maxlength="500"
                  auto-height
                />
                <button
                  class="pill-btn send-btn"
                  :disabled="commentMutationBusy || !commentDraftValid"
                  @tap="submitComment"
                >{{ commentMutationBusy ? "发送中" : "发送" }}</button>
              </view>
              <text v-if="commentDraftLength > 0" class="composer-count">{{ commentDraftLength }}/500</text>
            </view>
            <text v-else class="d-muted-note checklist-note">
              {{ statusContext.projectStatus === "ARCHIVED" ? "项目已归档，评论为只读状态。" : "当前项目状态不允许发布评论。" }}
            </text>
            <text v-if="commentsFeedback" class="d-feedback" role="status">{{ commentsFeedback }}</text>
          </view>
        </view>

        <text class="d-foot">TaskFlow · 与电脑端同一套 Liquid Glass 体验\n移动端可编辑：标题 / 截止 / 优先级 / 负责人</text>
      </view>
    </view>
  </view>
</template>

<style lang="scss">
page {
  min-height: 100%;
  background: #F6F7F9;
  color: #1D1D1F;
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", "PingFang SC", "Noto Sans SC", "Microsoft YaHei", sans-serif;
  -webkit-font-smoothing: antialiased;
}

/* 测试契约：首条 .detail-page 规则须含 box-sizing: border-box; 与 width: min(100%, 760px); */
.detail-page {
  box-sizing: border-box;
  width: min(100%, 760px);
  --primary: #007AFF;
  --success: #34C759;
  --warning: #FF9500;
  --danger: #FF3B30;
  --text-main: #1D1D1F;
  --text-regular: #424245;
  --text-secondary: #6E6E73;
  --text-placeholder: #86868B;
  --border: rgba(0, 0, 0, .08);
  --noise: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='160' height='160'%3E%3Cfilter id='n'%3E%3CfeTurbulence type='fractalNoise' baseFrequency='0.9' numOctaves='2' stitchTiles='stitch'/%3E%3CfeColorMatrix type='saturate' values='0'/%3E%3C/filter%3E%3Crect width='160' height='160' filter='url(%23n)' opacity='0.05'/%3E%3C/svg%3E");
  --glass: var(--noise), linear-gradient(135deg, rgba(255, 255, 255, .82), rgba(255, 255, 255, .64));
  --glass-strong: var(--noise), linear-gradient(135deg, rgba(255, 255, 255, .9), rgba(255, 255, 255, .74));
  --glass-border: rgba(255, 255, 255, .7);
  --blur: blur(28px) saturate(1.8);
  --shadow: 0 8px 32px rgba(31, 38, 61, .09), inset 0 1px 0 rgba(255, 255, 255, .85);
  --ease: cubic-bezier(.32, .72, .35, 1);
  position: relative;
  isolation: isolate;
  margin: 0 auto;
  padding: 0;
  min-height: 100vh;
  background: transparent;
  color: var(--text-main);
  font-size: 14px;
}

.aurora-bg {
  position: fixed;
  inset: 0;
  z-index: -1;
  pointer-events: none;
  background: #F6F7F9 url("/static/bg/white-soft-mobile.jpg") no-repeat center center;
  background-size: cover;
}

.detail-page button,
.detail-page uni-button {
  box-sizing: border-box;
  margin: 0;
  padding: 0;
  border: none;
  background: transparent;
  background-image: none;
  line-height: 1.4;
  font-family: inherit;
  font-size: 14px;
  color: var(--text-main);
  text-align: center;
  box-shadow: none;
}
.detail-page button::after,
.detail-page uni-button::after {
  border: 0 !important;
  content: none !important;
}
.detail-page button[disabled],
.detail-page uni-button[disabled] { opacity: .45; }

/* 原型毛玻璃导航条（H5） */
.d-navbar {
  position: sticky;
  top: 0;
  z-index: 90;
  background: var(--glass);
  backdrop-filter: var(--blur);
  -webkit-backdrop-filter: var(--blur);
  border-bottom: 1px solid rgba(255, 255, 255, .7);
  box-shadow: 0 4px 20px rgba(31, 38, 61, .05);
  padding-top: max(var(--status-bar-height, 0px), env(safe-area-inset-top, 0px));
}
.d-navbar-inner {
  position: relative;
  height: 48px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 0 14px;
}
.d-navbar .nav-back {
  display: flex !important;
  align-items: center;
  gap: 1px;
  color: var(--primary) !important;
  font-size: 16px !important;
  padding: 6px 8px 6px 0 !important;
  min-width: 76px;
  text-align: left !important;
  z-index: 2;
}
.nav-back-icon { font-size: 27px; line-height: 1; margin-top: -2px; font-weight: 400; }
.d-navbar .nav-title {
  position: absolute;
  left: 50%;
  transform: translateX(-50%);
  font-size: 16px;
  font-weight: 600;
  color: var(--text-main);
}
.nav-side { width: 76px; }

.d-body {
  position: relative;
  z-index: 1;
  padding: 18px 16px calc(36px + env(safe-area-inset-bottom, 0px));
}

.glass-card {
  background: var(--glass);
  backdrop-filter: var(--blur);
  -webkit-backdrop-filter: var(--blur);
  border: 1px solid var(--glass-border);
  border-radius: 16px;
  box-shadow: var(--shadow);
}

.d-title-edit {
  display: block;
  font-size: 20px;
  font-weight: 700;
  line-height: 1.4;
  letter-spacing: -.2px;
  margin: 2px 2px 14px;
  color: var(--text-main);
  word-break: break-word;
}

/* 胶囊分段（共享白色胶囊滑块） */
.seg {
  position: relative;
  display: flex;
  align-items: center;
  background: rgba(118, 118, 128, .12);
  border: 1px solid rgba(255, 255, 255, .5);
  border-radius: 999px;
  padding: 3px;
  margin-bottom: 12px;
  box-sizing: border-box;
}
.status-seg-pill {
  position: absolute;
  top: 3px;
  bottom: 3px;
  left: 3px;
  width: calc((100% - 6px) / 3);
  border-radius: 999px;
  background: #fff;
  box-shadow: 0 2px 8px rgba(29, 29, 31, .12), inset 0 1px 0 rgba(255, 255, 255, .95);
  z-index: 0;
  pointer-events: none;
  transition: transform .28s cubic-bezier(.22, 1.18, .36, 1);
  will-change: transform;
}
.status-segments .status-choice {
  position: relative;
  z-index: 1;
  flex: 1;
  min-width: 0;
  padding: 8px 4px !important;
  font-size: 13px !important;
  font-weight: 500;
  color: var(--text-regular) !important;
  border-radius: 999px;
  white-space: nowrap;
  background: transparent !important;
  box-shadow: none !important;
  transition: color .2s ease;
}
.status-segments .status-choice.is-on,
.status-segments .status-choice.status-choice-selected {
  background: transparent !important;
  color: var(--text-main) !important;
  font-weight: 600 !important;
  box-shadow: none !important;
}

.btn-primary,
.detail-page .btn-primary {
  display: flex;
  align-items: center;
  justify-content: center;
  width: 100%;
  padding: 11px 18px !important;
  border-radius: 999px;
  background: linear-gradient(180deg, #0A84FF, #007AFF) !important;
  color: #fff !important;
  font-size: 14px !important;
  font-weight: 600;
  box-shadow: 0 6px 18px rgba(0, 122, 255, .3), inset 0 1px 0 rgba(255, 255, 255, .4);
}
.detail-page .status-save-button { margin-bottom: 14px; font-size: 13px !important; padding: 9px 16px !important; }
.detail-page .status-save-button[disabled] {
  background: rgba(118, 118, 128, .1) !important;
  color: var(--text-placeholder) !important;
  box-shadow: none;
  opacity: 1;
}

.readonly-status { padding: 10px 16px; margin-bottom: 12px; }
.readonly-field { border-bottom: none; }

/* 区块卡片 */
.d-sec { padding: 15px 16px; margin-bottom: 13px; }
.sec-head-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin-bottom: 10px;
}
.d-sec-title { font-size: 13px; font-weight: 700; color: var(--text-secondary); }
.d-muted-inline { font-size: 11.5px; color: var(--text-placeholder); }
.d-muted-note { display: block; font-size: 12px; color: var(--text-secondary); line-height: 1.5; margin-top: 8px; }
.checklist-note { margin-top: 8px; font-size: 11.5px; color: var(--text-placeholder); }
.d-muted-state {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 10px;
  padding: 10px 0;
  font-size: 12.5px;
  color: var(--text-placeholder);
}
.text-action { color: var(--primary) !important; font-size: 12.5px !important; font-weight: 500; padding: 2px 2px 2px 12px !important; }
.chev { color: var(--text-placeholder); font-size: 15px; line-height: 1; }

/* .d-field 属性行 */
.d-field {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  padding: 11px 0;
  border-bottom: 1px solid rgba(0, 0, 0, .05);
}
.d-field:first-child { padding-top: 2px; }
.d-field:last-child { border-bottom: none; padding-bottom: 2px; }
.d-field-clickable:active { opacity: .65; }
.d-label { color: var(--text-secondary); font-size: 13px; flex: none; }
.d-val { display: flex; align-items: center; gap: 7px; min-width: 0; justify-content: flex-end; flex-wrap: wrap; }
.d-val-text {
  font-size: 12.5px;
  font-weight: 500;
  color: var(--text-main);
  max-width: 150px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.tag {
  display: inline-flex;
  align-items: center;
  font-size: 11px;
  font-weight: 500;
  line-height: 1.2;
  padding: 5px 10px;
  border-radius: 999px;
  background: rgba(0, 122, 255, .12);
  color: #007AFF;
  border: 1px solid rgba(255, 255, 255, .5);
  white-space: nowrap;
  box-sizing: border-box;
}
.tag-warning { background: rgba(255, 149, 0, .15) !important; color: #E68600 !important; }
.tag-danger { background: rgba(255, 59, 48, .13) !important; color: #FF3B30 !important; }
.tag-info { background: rgba(142, 142, 147, .15) !important; color: #6E6E73 !important; }
.tag-success { background: rgba(52, 199, 89, .14) !important; color: #28A745 !important; }

.prio { display: inline-flex; align-items: center; gap: 5px; font-size: 12px; font-weight: 600; white-space: nowrap; }
.p-dot { display: inline-block; width: 10px; height: 10px; border-radius: 50%; background: currentColor; }
.prio-urgent { color: #FF3B30; }
.prio-high { color: #FF3B30; }
.prio-mid { color: #FF9500; }
.prio-low { color: #8E8E93; }

.status-pill { font-size: 11px; font-weight: 600; border-radius: 999px; padding: 5px 10px; }
.sp-todo { background: rgba(142, 142, 147, .15); color: #6E6E73 !important; }
.sp-doing { background: rgba(0, 122, 255, .12); color: #007AFF !important; }
.sp-done { background: rgba(52, 199, 89, .14); color: #28A745 !important; }

/* 头像 */
.avatar {
  display: inline-flex !important;
  align-items: center;
  justify-content: center;
  width: 28px;
  height: 28px;
  border-radius: 50%;
  color: #fff !important;
  font-size: 12.5px !important;
  font-weight: 500;
  flex: none;
  line-height: 1;
  box-shadow: inset 0 1px 0 rgba(255, 255, 255, .35), 0 2px 6px rgba(31, 38, 61, .14);
  box-sizing: border-box;
}
.av-blue { background: linear-gradient(160deg, #0A84FF, #007AFF); }
.av-green { background: linear-gradient(160deg, #30D158, #34C759); }
.av-orange { background: linear-gradient(160deg, #FF9F0A, #FF9500); }
.av-purple { background: linear-gradient(160deg, #BF5AF2, #AF52DE); }
.av-cyan { background: linear-gradient(160deg, #64D2FF, #32ADE6); }
.avatar-stack { display: inline-flex; align-items: center; flex: none; }
.avatar-stack .avatar { width: 26px; height: 26px; font-size: 12px !important; border: 2px solid rgba(255, 255, 255, .92); margin-left: -8px; }
.avatar-stack .avatar:first-child { margin-left: 0; }

/* 描述 */
.d-desc-text {
  display: block;
  font-size: 13.5px;
  line-height: 1.68;
  color: var(--text-regular);
  word-break: break-word;
  white-space: pre-wrap;
}
.input {
  width: 100%;
  border: 1px solid var(--border) !important;
  border-radius: 12px;
  padding: 10px 13px !important;
  background: rgba(255, 255, 255, .72) !important;
  font-size: 14px !important;
  color: var(--text-main) !important;
  box-sizing: border-box;
  min-height: 44px;
  line-height: 1.4;
  text-align: left !important;
}
.detail-page input.input { height: 44px; }
.field-textarea { min-height: 76px !important; margin-bottom: 10px; }
.field-caption { display: block; font-size: 12px; color: var(--text-secondary); margin: 10px 0 6px; }
.field-picker {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 11px 13px;
  border-radius: 12px;
  background: rgba(255, 255, 255, .72);
  border: 1px solid var(--border);
  font-size: 13.5px;
  color: var(--text-main);
  box-sizing: border-box;
}
.switch-row { display: flex; align-items: center; justify-content: space-between; padding: 10px 2px 4px; }
.switch-label { font-size: 13px; color: var(--text-regular); }
/* 液态拉伸回弹开关（iOS 形变手感） */
.tf-switch {
  position: relative;
  width: 50px;
  height: 30px;
  border-radius: 999px;
  background: rgba(120, 120, 128, .22);
  transition: background .26s cubic-bezier(.2, .8, .2, 1);
  box-sizing: border-box;
  flex: none;
}
.tf-switch-on { background: #34C759; }
.tf-switch-thumb {
  position: absolute;
  top: 2px;
  left: 2px;
  width: 26px;
  height: 26px;
  border-radius: 999px;
  background: #fff;
  box-shadow: 0 2px 6px rgba(0, 0, 0, .2), 0 0.5px 1.5px rgba(0, 0, 0, .12), inset 0 1px 0 rgba(255, 255, 255, .95);
  transition:
    transform .3s cubic-bezier(.22, 1.24, .36, 1),
    width .2s cubic-bezier(.2, .8, .2, 1);
}
.tf-switch-on .tf-switch-thumb { transform: translateX(20px); }
.tf-switch:active .tf-switch-thumb { width: 30px; }
.tf-switch.tf-switch-on:active .tf-switch-thumb { transform: translateX(16px); }

/* 子任务勾选 */
.check-item { padding: 8px 0; border-bottom: 1px solid rgba(0, 0, 0, .035); }
.check-item:last-of-type { border-bottom: none; }
.check-row-top { display: flex; align-items: center; gap: 10px; }
.tf-check {
  width: 20px;
  height: 20px;
  border-radius: 5px;
  border: 1.5px solid #C7C7CC;
  background: rgba(255, 255, 255, .85);
  display: inline-flex;
  align-items: center;
  justify-content: center;
  flex: none;
  box-sizing: border-box;
  transition: background .18s var(--ease), border-color .18s var(--ease);
}
.tf-check-on { background: #007AFF; border-color: #007AFF; }
.tf-check-mark { color: #fff !important; font-size: 13px; font-weight: 700; line-height: 1; margin-top: -1px; }
.tf-check-disabled { opacity: .85; }
.check-text {
  flex: 1;
  min-width: 0;
  font-size: 14px;
  line-height: 1.45;
  color: var(--text-main);
  word-break: break-word;
}
.check-done { color: #86868B !important; text-decoration: line-through; }
.check-edit-box { flex: 1; min-width: 0; }
.edit-sub-actions { justify-content: flex-start !important; margin-top: 6px; }

/* 评论气泡 */
.comment { display: flex; align-items: flex-start; gap: 9px; margin-bottom: 14px; }
.c-body { flex: 1; min-width: 0; }
.c-head { display: flex; align-items: center; flex-wrap: wrap; gap: 4px 7px; margin-bottom: 5px; }
.c-author { font-size: 12.5px; font-weight: 700; color: var(--text-main); }
.c-time { font-size: 11px; color: var(--text-secondary); }
.c-ops { margin-left: auto; display: flex; gap: 10px; }
.c-op { font-size: 11px; color: var(--primary); }
.c-op-danger { color: #FF3B30; }
.c-text {
  font-size: 13px;
  line-height: 1.58;
  color: var(--text-main);
  background: rgba(255, 255, 255, .66);
  border: 1px solid rgba(255, 255, 255, .78);
  border-radius: 14px;
  border-top-left-radius: 4px;
  padding: 9px 12px;
  word-break: break-word;
  white-space: pre-wrap;
  box-shadow: 0 2px 8px rgba(31, 38, 61, .04);
}
.comment-input-row { display: flex; align-items: center; gap: 8px; margin-top: 6px; }
.comment-pill-input {
  flex: 1;
  min-width: 0;
  min-height: 40px;
  border: 1px solid var(--border) !important;
  border-radius: 20px;
  padding: 9px 14px !important;
  font-size: 13px !important;
  background: rgba(255, 255, 255, .72) !important;
  color: var(--text-main) !important;
  box-sizing: border-box;
  line-height: 1.4;
  text-align: left !important;
}
.composer-count { display: block; text-align: right; font-size: 10.5px; color: var(--text-placeholder); margin-top: 4px; }

/* 按钮与输入条 */
.pill-btn,
.detail-page .pill-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  padding: 0 16px !important;
  min-height: 40px;
  border-radius: 999px;
  background: linear-gradient(180deg, #0A84FF, #007AFF) !important;
  color: #fff !important;
  font-size: 13px !important;
  font-weight: 600;
  line-height: 1 !important;
  white-space: nowrap;
  flex: none;
  height: 40px;
  box-shadow: 0 4px 12px rgba(0, 122, 255, .22);
}
.detail-page .pill-btn-ghost {
  background: rgba(255, 255, 255, .72) !important;
  color: var(--text-regular) !important;
  border: 1px solid var(--border) !important;
  box-shadow: none;
}
.send-btn { height: 38px; min-height: 38px; padding: 0 18px !important; }
.check-item .mini-actions .mini-btn {
  background: transparent !important;
  border: none !important;
  padding: 5px 5px !important;
  font-size: 12px !important;
}
.pill-input-row { display: flex; align-items: center; gap: 8px; margin-top: 10px; }
.pill-input {
  flex: 1;
  min-width: 0;
  height: 40px;
  border: 1px solid var(--border) !important;
  border-radius: 999px;
  padding: 0 14px !important;
  font-size: 13px !important;
  background: rgba(255, 255, 255, .72) !important;
  color: var(--text-main) !important;
  box-sizing: border-box;
  text-align: left !important;
}
.search-row { display: flex; gap: 8px; align-items: center; margin-bottom: 8px; }
.search-input { flex: 1; }
.edit-actions { display: flex; align-items: center; gap: 10px; margin-top: 14px; }

.mini-actions { display: flex; align-items: center; gap: 6px; flex: none; }
.mini-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  padding: 4px 10px !important;
  border-radius: 999px;
  font-size: 11px !important;
  font-weight: 500;
  background: rgba(255, 255, 255, .78) !important;
  color: var(--text-secondary) !important;
  border: 1px solid rgba(0, 0, 0, .07) !important;
  line-height: 1.3;
}
.mini-btn-primary { color: var(--primary) !important; background: rgba(0, 122, 255, .1) !important; border-color: rgba(0, 122, 255, .2) !important; }
.mini-btn-danger { color: #FF3B30 !important; background: rgba(255, 59, 48, .07) !important; border-color: rgba(255, 59, 48, .14) !important; }

.btn-outline {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  padding: 8px 22px !important;
  border-radius: 999px !important;
  background: rgba(255, 255, 255, .7) !important;
  border: 1px solid rgba(0, 122, 255, .3) !important;
  color: var(--primary) !important;
  font-size: 13px !important;
  font-weight: 600;
}
.btn-inline { margin-top: 6px; }

.member-result {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 10px 4px;
  border-bottom: 1px solid rgba(0, 0, 0, .04);
}
.member-name { font-size: 13.5px; color: var(--text-main); }

.state-card { display: flex; flex-direction: column; align-items: center; text-align: center; gap: 10px; padding: 28px 20px; margin-top: 12px; }
.state-title { font-size: 15px; font-weight: 600; }
.state-copy { font-size: 12.5px; color: var(--text-secondary); line-height: 1.55; }
.detail-skeleton {
  position: relative;
  overflow: hidden;
  width: 100%;
  height: 14px;
  border-radius: 7px;
  background: rgba(120, 120, 128, .12) !important;
}
.detail-skeleton::after {
  content: "";
  position: absolute;
  inset: 0;
  transform: translateX(-100%);
  background: linear-gradient(90deg, rgba(255, 255, 255, 0) 0%, rgba(255, 255, 255, .8) 50%, rgba(255, 255, 255, 0) 100%);
  animation: fc-d-shimmer 1.4s ease-in-out infinite;
}
@keyframes fc-d-shimmer {
  from { transform: translateX(-100%); }
  to { transform: translateX(100%); }
}

/* FeelCurve 长按蓄力删除胶囊 */
.hold-btn {
  position: relative;
  overflow: hidden;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  min-width: 68px;
  height: 26px;
  padding: 0 9px;
  border-radius: 999px;
  background: rgba(255, 59, 48, .08);
  border: 1px solid rgba(255, 59, 48, .18);
  box-sizing: border-box;
  flex: none;
  user-select: none;
  touch-action: none;
  transition: background-color .2s ease, box-shadow .2s ease, transform .22s cubic-bezier(.2, .8, .2, 1);
}
.hold-btn-sm {
  min-width: 58px;
  height: 21px;
  padding: 0 7px;
  border-color: rgba(255, 59, 48, .14);
}
.hold-fill {
  position: absolute;
  inset: 0;
  transform-origin: left center;
  transform: scaleX(0);
  background: linear-gradient(90deg, rgba(255, 59, 48, .25), rgba(255, 59, 48, .38));
  pointer-events: none;
  transition: transform 50ms linear;
}
.hold-label {
  position: relative;
  z-index: 1;
  font-size: 11px !important;
  line-height: 1;
  color: #FF3B30 !important;
  font-weight: 500;
  white-space: nowrap;
  pointer-events: none;
}
.hold-btn-sm .hold-label { font-size: 10px !important; }
.hold-btn-active {
  background: rgba(255, 59, 48, .14);
  border-color: rgba(255, 59, 48, .42);
  box-shadow: 0 0 0 3px rgba(255, 59, 48, .1);
  transform: scale(.96);
}
.hold-btn-active .hold-label { font-weight: 700; }
.hold-btn-disabled { opacity: .45; }

/* 骨架组合布局 */
.sk-bar { border-radius: 7px; }
.sk-w-35 { width: 35%; }
.sk-w-45 { width: 45%; }
.sk-w-60 { width: 60%; }
.sk-w-65 { width: 65%; }
.sk-w-70 { width: 70%; }
.sk-w-80 { width: 80%; }
.sk-w-85 { width: 85%; }
.sk-w-90 { width: 90%; }
.sk-w-100 { width: 100%; }
.state-skeleton-wrap { padding-top: 8px; }
.sk-title-bar { height: 22px !important; border-radius: 9px !important; margin: 4px 0 14px; }
.sk-seg-bar { height: 40px !important; border-radius: 999px !important; margin-bottom: 14px; }
.sk-detail-card { display: flex; flex-direction: column; gap: 14px; }
.sk-mini-list { display: flex; flex-direction: column; gap: 10px; padding: 8px 0 12px; }

/* 勾选打勾弹簧与反馈弹出 */
.tf-check-on .tf-check-mark {
  animation: fc-check-pop .28s cubic-bezier(.22, 1.4, .36, 1) both;
}
@keyframes fc-check-pop {
  0% { transform: scale(.4) rotate(-18deg); opacity: 0; }
  65% { transform: scale(1.24) rotate(4deg); opacity: 1; }
  100% { transform: scale(1) rotate(0); opacity: 1; }
}
.d-feedback {
  animation: fc-d-fb .24s cubic-bezier(.2, .8, .2, 1) backwards;
}
@keyframes fc-d-fb {
  from { opacity: 0; transform: translate3d(0, -5px, 0) scale(.98); }
  to { opacity: 1; transform: translate3d(0, 0, 0) scale(1); }
}

/* 详情页内容错落上浮入场（fill-mode: backwards 不锁死后续交互 transform） */
.d-title-edit, .status-editor, .readonly-status, .detail-content .d-sec {
  animation: fc-d-rise .28s cubic-bezier(.2, .8, .2, 1) backwards;
}
.detail-content .d-sec:nth-child(3) { animation-delay: 24ms; }
.detail-content .d-sec:nth-child(4) { animation-delay: 48ms; }
.detail-content .d-sec:nth-child(5) { animation-delay: 72ms; }
.detail-content .d-sec:nth-child(6) { animation-delay: 96ms; }
.detail-content .d-sec:nth-child(n+7) { animation-delay: 120ms; }
@keyframes fc-d-rise {
  from { opacity: 0; transform: translate3d(0, 8px, 0); }
  to { opacity: 1; transform: translate3d(0, 0, 0); }
}

@media (prefers-reduced-motion: reduce) {
  .detail-skeleton::after, .tf-check-on .tf-check-mark, .d-feedback,
  .d-title-edit, .status-editor, .readonly-status, .detail-content .d-sec {
    animation: none !important;
  }
}

.d-feedback {
  display: block;
  margin: 2px 0 12px;
  font-size: 12px;
  line-height: 1.5;
  color: var(--primary);
  background: rgba(0, 122, 255, .08);
  border-radius: 10px;
  padding: 8px 12px;
}
.pager-bar { display: flex; align-items: center; justify-content: center; gap: 12px; padding: 10px 0; }
.pager-label { font-size: 12px; color: var(--text-secondary); }
.d-foot {
  display: block;
  text-align: center;
  font-size: 11px;
  color: var(--text-placeholder);
  line-height: 1.75;
  padding: 6px 0 12px;
  white-space: pre-line;
}
</style>
