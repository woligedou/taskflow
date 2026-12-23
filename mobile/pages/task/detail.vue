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

function confirmDeleteChecklistItem(item) {
  uni.showModal({
    title: "删除清单项目",
    content: `确定删除“${item.content}”吗？`,
    success(result) {
      if (result.confirm) void deleteChecklistItem(item);
    },
  });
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

function confirmDeleteComment(comment) {
  uni.showModal({
    title: "删除评论",
    content: "确定删除这条评论吗？",
    success(result) {
      if (result.confirm) void deleteComment(comment);
    },
  });
}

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
  void loadDetail();
});

onUnload(() => {
  requestGuard.invalidate();
  checklistRequestGuard.invalidate();
  commentsRequestGuard.invalidate();
  commentMutationGuard.invalidate();
  memberSearchGuard.invalidate();
  taskWriteRequestGuard.invalidate();
});
</script>

<template>
  <view class="detail-page">
    <view class="detail-heading">
      <text class="detail-eyebrow">TASK</text>
      <text class="detail-title">{{ task?.title || "任务详情" }}</text>
    </view>

    <view v-if="loading" class="detail-state">
      <view class="detail-skeleton"></view>
      <view class="detail-skeleton detail-skeleton-short"></view>
      <text>正在加载任务详情</text>
    </view>
    <view v-else-if="errorMessage" class="detail-state detail-error" role="alert">
      <text class="detail-state-title">暂时无法显示任务</text>
      <text class="detail-state-copy">{{ errorMessage }}</text>
      <button v-if="canRetry" class="retry-button" @tap="loadDetail">重试</button>
    </view>
    <view v-else-if="task" class="detail-content">
      <view class="detail-status-row">
        <text class="detail-status-label" :class="`detail-status-${task.status.toLowerCase()}`">
          {{ statusLabel(task.status) }}
        </text>
        <text class="detail-priority-label" :class="`detail-priority-${task.priority.toLowerCase()}`">
          {{ priorityLabel(task.priority) }}优先级
        </text>
      </view>

      <view class="detail-section">
        <text class="detail-label">任务状态</text>
        <view v-if="canEditStatus" class="status-editor">
          <view class="status-segments">
            <button
              v-for="choice in statusChoices"
              :key="choice.value"
              class="status-choice"
              :class="{ 'status-choice-selected': selectedStatus === choice.value }"
              :disabled="savingStatus"
              @tap="selectStatus(choice.value)"
            >
              {{ choice.label }}
            </button>
          </view>
          <button
            class="status-save-button"
            :disabled="savingStatus || selectedStatus === task.status"
            @tap="saveStatus"
          >
            {{ savingStatus ? "保存中" : "更新状态" }}
          </button>
        </view>
        <text v-else-if="statusContext.ready" class="detail-value">
          {{ statusContext.projectStatus === "ARCHIVED"
            ? "项目已归档，任务为只读状态。"
            : "仅项目负责人或任务负责人可以更新任务状态。" }}
        </text>
        <text v-else class="detail-value">无法确认当前项目权限，请返回任务列表重新打开。</text>
        <text v-if="statusFeedback" class="detail-feedback" role="status">
          {{ statusFeedback }}
        </text>
      </view>

      <view class="detail-section">
        <text class="detail-label">描述</text>
        <view v-if="fieldsEditing" class="field-editor">
          <input v-model="fieldDraft.title" class="field-input" maxlength="100" placeholder="任务标题" />
          <textarea
            v-model="fieldDraft.description"
            class="field-input field-textarea"
            maxlength="2000"
            placeholder="任务描述"
            auto-height
          />
          <picker
            mode="selector"
            :range="[{ value: 'LOW', label: '低' }, { value: 'MEDIUM', label: '中' }, { value: 'HIGH', label: '高' }]"
            range-key="label"
            :value="fieldDraft.priority === 'LOW' ? 0 : fieldDraft.priority === 'HIGH' ? 2 : 1"
            @change="fieldDraft.priority = ['LOW', 'MEDIUM', 'HIGH'][Number($event.detail.value)]"
          >
            <view class="field-picker">优先级：{{ priorityLabel(fieldDraft.priority) }}</view>
          </picker>
          <view class="field-due-row">
            <input v-model="fieldDraft.dueAt" class="field-input" placeholder="YYYY-MM-DD 或 YYYY-MM-DDTHH:mm" />
            <switch
              :checked="fieldDraft.dueHasTime"
              color="#426e5c"
              @change="fieldDraft.dueHasTime = $event.detail.value === true"
            />
          </view>
          <view class="checklist-actions">
            <button class="checklist-action checklist-action-primary" :disabled="fieldsSaving" @tap="saveFields">
              {{ fieldsSaving ? "保存中" : "保存" }}
            </button>
            <button class="checklist-action" :disabled="fieldsSaving" @tap="cancelFieldEdit">取消</button>
          </view>
        </view>
        <view v-else class="field-display">
          <text class="detail-description">{{ task.description || "暂无描述" }}</text>
          <button v-if="canEditFields" class="checklist-action" @tap="beginFieldEdit">编辑字段</button>
        </view>
        <text v-if="fieldsFeedback" class="detail-feedback" role="status">{{ fieldsFeedback }}</text>
      </view>

      <view class="detail-section">
        <view class="checklist-heading">
          <text class="detail-label">任务清单</text>
          <text class="checklist-count">{{ checklistItems.length }}/20</text>
        </view>
        <view v-if="checklistLoading" class="checklist-state">正在加载任务清单</view>
        <view v-else-if="checklistError" class="checklist-state checklist-error" role="alert">
          <text>{{ checklistError }}</text>
          <button class="checklist-action" @tap="loadChecklist">重试</button>
        </view>
        <view v-else class="checklist-content">
          <view v-if="checklistItems.length === 0" class="checklist-state">
            暂无清单项目
          </view>
          <view v-for="item in checklistItems" :key="item.id" class="checklist-item">
            <view class="checklist-item-main">
              <switch
                v-if="canEditChecklist"
                :checked="item.isDone"
                :disabled="taskWriteBusy"
                color="#426e5c"
                @change="toggleChecklistItem(item, $event)"
              />
              <text v-else class="checklist-read-status">
                {{ item.isDone ? "已完成" : "待完成" }}
              </text>
              <view v-if="editingChecklistItemId === item.id" class="checklist-edit">
                <input
                  v-model="editingChecklistContent"
                  class="checklist-input"
                  :disabled="taskWriteBusy"
                  confirm-type="done"
                />
                <view class="checklist-actions">
                  <button
                    class="checklist-action checklist-action-primary"
                    :disabled="taskWriteBusy"
                    @tap="saveChecklistEdit(item)"
                  >
                    保存
                  </button>
                  <button
                    class="checklist-action"
                    :disabled="taskWriteBusy"
                    @tap="cancelChecklistEdit"
                  >
                    取消
                  </button>
                </view>
              </view>
              <text
                v-else
                class="checklist-item-text"
                :class="{ 'checklist-item-done': item.isDone }"
              >
                {{ item.content }}
              </text>
            </view>
            <view v-if="canEditChecklist && editingChecklistItemId !== item.id" class="checklist-actions">
              <button
                class="checklist-action"
                :disabled="taskWriteBusy"
                @tap="beginChecklistEdit(item)"
              >
                编辑
              </button>
              <button
                class="checklist-action checklist-action-danger"
                :disabled="taskWriteBusy"
                @tap="confirmDeleteChecklistItem(item)"
              >
                删除
              </button>
            </view>
          </view>
          <view v-if="canEditChecklist" class="checklist-add">
            <input
              v-model="checklistDraft"
              class="checklist-input"
              placeholder="添加清单项目"
              :disabled="taskWriteBusy || checklistItems.length >= 20"
              confirm-type="done"
              @confirm="addChecklistItem"
            />
            <button
              class="checklist-action checklist-action-primary"
              :disabled="taskWriteBusy || checklistItems.length >= 20"
              @tap="addChecklistItem"
            >
              添加
            </button>
          </view>
          <text v-else class="checklist-readonly">
            {{ statusContext.projectStatus === "ARCHIVED"
              ? "项目已归档，清单为只读状态。"
              : "仅项目负责人或任务负责人可以修改清单。" }}
          </text>
          <text v-if="checklistFeedback" class="detail-feedback" role="status">
            {{ checklistFeedback }}
          </text>
        </view>
      </view>

      <view class="detail-section">
        <view class="checklist-heading">
          <text class="detail-label">任务评论</text>
          <text class="checklist-count">{{ commentsTotal }}</text>
        </view>
        <view v-if="commentsLoading" class="comment-state">正在加载评论</view>
        <view v-else-if="commentsError" class="comment-state comment-error" role="alert">
          <text>{{ commentsError }}</text>
          <button class="checklist-action" @tap="loadComments(commentsPage)">重试</button>
        </view>
        <view v-else class="comment-content">
          <view v-if="comments.length === 0" class="comment-state">暂无评论</view>
          <view v-for="comment in comments" :key="comment.id" class="comment-item">
            <view class="comment-item-heading">
              <text class="comment-author">{{ comment.nickname || comment.username }}</text>
              <text class="comment-time">{{ formatCommentTime(comment.createdAt) }}</text>
              <text v-if="comment.editedAt" class="comment-edited">已编辑</text>
            </view>
            <view v-if="editingCommentId === comment.id" class="comment-edit">
              <textarea
                v-model="editingCommentContent"
                class="comment-input comment-input-area"
                :disabled="commentMutationBusy"
                maxlength="500"
                auto-height
              />
              <view class="comment-actions">
                <button
                  class="checklist-action checklist-action-primary"
                  :disabled="commentMutationBusy || !editingCommentValid"
                  @tap="saveCommentEdit(comment)"
                >
                  保存
                </button>
                <button
                  class="checklist-action"
                  :disabled="commentMutationBusy"
                  @tap="cancelCommentEdit"
                >
                  取消
                </button>
              </view>
            </view>
            <text v-else class="comment-text">{{ comment.content }}</text>
            <view v-if="editingCommentId !== comment.id && (canEditComment(comment) || canDeleteComment(comment))" class="comment-actions">
              <button
                v-if="canEditComment(comment)"
                class="checklist-action"
                :disabled="commentMutationBusy"
                @tap="beginCommentEdit(comment)"
              >
                编辑
              </button>
              <button
                v-if="canDeleteComment(comment)"
                class="checklist-action checklist-action-danger"
                :disabled="commentMutationBusy"
                @tap="confirmDeleteComment(comment)"
              >
                删除
              </button>
            </view>
          </view>
          <view v-if="commentsTotal > commentPageSize" class="comment-pagination">
            <button
              class="checklist-action"
              :disabled="commentMutationBusy || commentsLoading || commentsPage <= 1"
              @tap="loadComments(commentsPage - 1)"
            >
              上一页
            </button>
            <text class="comment-page-label">
              第 {{ commentsPage }} / {{ Math.ceil(commentsTotal / commentPageSize) }} 页
            </text>
            <button
              class="checklist-action"
              :disabled="commentMutationBusy || commentsLoading || commentsPage >= Math.ceil(commentsTotal / commentPageSize)"
              @tap="loadComments(commentsPage + 1)"
            >
              下一页
            </button>
          </view>
          <view v-if="canWriteComments" class="comment-composer">
            <textarea
              v-model="commentDraft"
              class="comment-input comment-input-area"
              placeholder="添加评论，可使用 @用户名"
              :disabled="commentMutationBusy"
              maxlength="500"
              auto-height
            />
            <view class="comment-composer-footer">
              <text class="comment-count">{{ commentDraftLength }}/500</text>
              <button
                class="checklist-action checklist-action-primary"
                :disabled="commentMutationBusy || !commentDraftValid"
                @tap="submitComment"
              >
                {{ commentMutationBusy ? "提交中" : "发布" }}
              </button>
            </view>
          </view>
          <text v-else class="checklist-readonly">
            {{ statusContext.projectStatus === "ARCHIVED"
              ? "项目已归档，评论为只读状态。"
              : "当前项目状态不允许发布评论。" }}
          </text>
          <text v-if="commentsFeedback" class="detail-feedback" role="status">
            {{ commentsFeedback }}
          </text>
        </view>
      </view>

      <view class="detail-section">
        <text class="detail-label">{{ task.dueHasTime ? "截止时间" : "截止日期" }}</text>
        <text class="detail-value">{{ formatDueAt(task.dueAt) }}</text>
      </view>

      <view class="detail-section">
        <text class="detail-label">负责人</text>
        <view class="detail-assignees">
          <text v-for="(name, index) in assigneeNames" :key="`${name}-${index}`" class="detail-assignee-name">
            {{ name }}
          </text>
        </view>
        <view v-if="assigneesEditing" class="assignee-editor">
          <input
            v-model="memberQuery"
            class="field-input"
            placeholder="搜索项目成员"
            confirm-type="search"
            @confirm="searchMembers"
          />
          <button class="checklist-action" :disabled="memberSearchLoading" @tap="searchMembers">
            {{ memberSearchLoading ? "搜索中" : "搜索" }}
          </button>
          <text v-if="memberSearchError" class="detail-feedback">{{ memberSearchError }}</text>
          <view v-for="member in memberResults" :key="member.id" class="member-result" @tap="toggleAssignee(member.id)">
            <text>{{ member.nickname || member.username }}</text>
            <text>{{ assigneeDraftIds.includes(Number(member.id)) ? "已选择" : "选择" }}</text>
          </view>
          <text class="detail-feedback">已选 {{ assigneeDraftIds.length }}/5</text>
          <view class="checklist-actions">
            <button class="checklist-action checklist-action-primary" :disabled="assigneesSaving" @tap="saveAssignees">
              {{ assigneesSaving ? "保存中" : "保存负责人" }}
            </button>
            <button class="checklist-action" :disabled="assigneesSaving" @tap="cancelAssigneeEdit">取消</button>
          </view>
        </view>
        <button v-else-if="canReplaceAssigneeSet" class="checklist-action" @tap="beginAssigneeEdit">
          编辑负责人
        </button>
        <text v-if="assigneesFeedback" class="detail-feedback" role="status">{{ assigneesFeedback }}</text>
      </view>
    </view>
  </view>
</template>

<style lang="scss">
page {
  min-height: 100%;
  background: #f4f6f5;
  color: #20282d;
  font-family: "Microsoft YaHei", sans-serif;
}

.detail-page {
  width: min(100%, 760px);
  min-height: 100vh;
  margin: 0 auto;
  padding: 18px 16px 36px;
}

.detail-heading {
  display: flex;
  flex-direction: column;
  gap: 5px;
  margin-bottom: 18px;
}

.detail-eyebrow {
  color: #668078;
  font-size: 10px;
  font-weight: 700;
}

.detail-title {
  display: block;
  overflow-wrap: anywhere;
  color: #20282d;
  font-size: 20px;
  font-weight: 700;
  line-height: 1.35;
}

.detail-state {
  display: flex;
  min-height: 180px;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 9px;
  color: #718079;
  font-size: 12px;
  text-align: center;
}

.detail-skeleton {
  width: 100%;
  height: 72px;
  border-radius: 6px;
  background: #e6ece9;
}

.detail-skeleton-short {
  width: 72%;
  align-self: flex-start;
}

.detail-error {
  padding: 18px 12px;
}

.detail-state-title {
  color: #47554f;
  font-size: 13px;
  font-weight: 650;
}

.detail-state-copy {
  max-width: 320px;
  color: #7a8580;
  font-size: 11px;
  line-height: 1.5;
}

.retry-button {
  width: auto;
  min-width: 72px;
  min-height: 34px;
  margin-top: 4px;
  padding: 0 12px;
  border: 1px solid #d1ddda;
  border-radius: 5px;
  background: #fff;
  color: #35534a;
  font-size: 12px;
  line-height: 32px;
}

.detail-status-row {
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 11px 0;
  border-top: 1px solid #dfe6e3;
  border-bottom: 1px solid #dfe6e3;
}

.detail-status-label,
.detail-priority-label {
  font-size: 11px;
  line-height: 1.5;
}

.detail-status-label {
  padding: 3px 7px;
  border-radius: 4px;
  background: #e9eff0;
  color: #4d6470;
}

.detail-status-doing {
  background: #e7edf5;
  color: #486882;
}

.detail-status-done {
  background: #f3eee3;
  color: #866b3b;
}

.detail-priority-label {
  color: #64746d;
}

.detail-priority-high {
  color: #a14e42;
}

.detail-priority-medium {
  color: #8a6a35;
}

.status-editor {
  display: flex;
  flex-direction: column;
  align-items: flex-start;
  gap: 8px;
}

.status-segments {
  display: grid;
  width: 100%;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 6px;
}

.status-choice {
  min-width: 0;
  min-height: 34px;
  margin: 0;
  padding: 0 5px;
  border: 1px solid #d7e0dc;
  border-radius: 4px;
  background: #fff;
  color: #53645c;
  font-size: 11px;
  line-height: 32px;
}

.status-choice-selected {
  border-color: #587c6d;
  background: #e8f0ec;
  color: #2e5948;
  font-weight: 650;
}

.status-save-button {
  min-width: 84px;
  min-height: 34px;
  margin: 0;
  padding: 0 12px;
  border: 1px solid #426e5c;
  border-radius: 4px;
  background: #426e5c;
  color: #fff;
  font-size: 12px;
  line-height: 32px;
}

.status-save-button[disabled],
.status-choice[disabled] {
  opacity: 0.55;
}

.detail-feedback {
  color: #547063;
  font-size: 11px;
  line-height: 1.5;
}

.detail-section {
  display: flex;
  flex-direction: column;
  gap: 7px;
  padding: 14px 0;
  border-bottom: 1px solid #e1e7e4;
}

.detail-label {
  color: #738079;
  font-size: 11px;
  font-weight: 600;
}

.detail-value,
.detail-description {
  overflow-wrap: anywhere;
  color: #36423d;
  font-size: 13px;
  line-height: 1.55;
}

.detail-description {
  white-space: pre-wrap;
}

.field-display {
  display: flex;
  flex-direction: column;
  gap: 8px;
}

.field-editor,
.assignee-editor {
  display: flex;
  flex-direction: column;
  gap: 8px;
}

.field-input {
  box-sizing: border-box;
  width: 100%;
  min-height: 34px;
  padding: 7px 8px;
  border: 1px solid #d7e0dc;
  border-radius: 4px;
  background: #fff;
  color: #36423d;
  font-size: 12px;
  line-height: 1.5;
}

.field-textarea {
  min-height: 74px;
}

.field-picker {
  min-height: 34px;
  padding: 8px;
  border: 1px solid #d7e0dc;
  border-radius: 4px;
  color: #53645c;
  font-size: 12px;
  line-height: 18px;
}

.field-due-row {
  display: flex;
  align-items: center;
  gap: 8px;
}

.field-due-row .field-input {
  flex: 1;
}

.member-result {
  display: flex;
  align-items: center;
  justify-content: space-between;
  min-height: 34px;
  padding: 0 8px;
  border: 1px solid #e0e7e4;
  border-radius: 4px;
  color: #465951;
  font-size: 11px;
}

.checklist-heading {
  display: flex;
  align-items: center;
  justify-content: space-between;
}

.checklist-count {
  color: #718079;
  font-size: 10px;
}

.checklist-content {
  display: flex;
  flex-direction: column;
  gap: 8px;
}

.checklist-state {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  color: #718079;
  font-size: 11px;
  line-height: 1.5;
}

.checklist-error {
  align-items: flex-start;
}

.checklist-item {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  min-width: 0;
  padding: 7px 0;
  border-bottom: 1px solid #edf0ee;
}

.checklist-item-main {
  display: flex;
  align-items: center;
  gap: 7px;
  min-width: 0;
  flex: 1;
}

.checklist-read-status {
  flex: 0 0 auto;
  color: #738079;
  font-size: 10px;
}

.checklist-item-text {
  min-width: 0;
  overflow-wrap: anywhere;
  color: #36423d;
  font-size: 12px;
  line-height: 1.5;
}

.checklist-item-done {
  color: #87918b;
  text-decoration: line-through;
}

.checklist-edit,
.checklist-add {
  display: flex;
  align-items: center;
  gap: 6px;
  min-width: 0;
  flex: 1;
}

.checklist-input {
  min-width: 0;
  flex: 1;
  height: 34px;
  padding: 0 8px;
  border: 1px solid #d7e0dc;
  border-radius: 4px;
  background: #fff;
  color: #36423d;
  font-size: 12px;
  line-height: 32px;
}

.checklist-add {
  margin-top: 4px;
}

.checklist-actions {
  display: flex;
  flex: 0 0 auto;
  gap: 5px;
}

.checklist-action {
  min-width: 40px;
  min-height: 30px;
  margin: 0;
  padding: 0 7px;
  border: 1px solid #d7e0dc;
  border-radius: 4px;
  background: #fff;
  color: #53645c;
  font-size: 10px;
  line-height: 28px;
}

.checklist-action-primary {
  border-color: #426e5c;
  background: #426e5c;
  color: #fff;
}

.checklist-action-danger {
  color: #a14e42;
}

.checklist-action[disabled] {
  opacity: 0.55;
}

.checklist-readonly {
  color: #738079;
  font-size: 11px;
  line-height: 1.5;
}

.comment-content {
  display: flex;
  flex-direction: column;
  gap: 9px;
}

.comment-state {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  color: #718079;
  font-size: 11px;
  line-height: 1.5;
}

.comment-error {
  align-items: flex-start;
}

.comment-item {
  padding: 8px 0;
  border-bottom: 1px solid #edf0ee;
}

.comment-item-heading {
  display: flex;
  align-items: center;
  gap: 7px;
  margin-bottom: 4px;
}

.comment-author {
  color: #465951;
  font-size: 11px;
  font-weight: 650;
}

.comment-time,
.comment-edited,
.comment-count,
.comment-page-label {
  color: #87918b;
  font-size: 10px;
}

.comment-text {
  display: block;
  overflow-wrap: anywhere;
  white-space: pre-wrap;
  color: #36423d;
  font-size: 12px;
  line-height: 1.55;
}

.comment-actions,
.comment-pagination,
.comment-composer-footer {
  display: flex;
  align-items: center;
  gap: 6px;
}

.comment-actions {
  justify-content: flex-end;
  margin-top: 5px;
}

.comment-pagination {
  justify-content: center;
  padding: 5px 0;
}

.comment-page-label {
  min-width: 80px;
  text-align: center;
}

.comment-composer {
  display: flex;
  flex-direction: column;
  gap: 6px;
  margin-top: 4px;
}

.comment-composer-footer {
  justify-content: space-between;
}

.comment-input {
  box-sizing: border-box;
  width: 100%;
  min-height: 34px;
  padding: 7px 8px;
  border: 1px solid #d7e0dc;
  border-radius: 4px;
  background: #fff;
  color: #36423d;
  font-size: 12px;
  line-height: 1.5;
}

.comment-input-area {
  min-height: 64px;
}

.detail-assignees {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
}

.detail-assignee-name {
  max-width: 100%;
  overflow: hidden;
  padding: 4px 7px;
  border: 1px solid #e0e7e4;
  border-radius: 4px;
  background: #f7f9f8;
  color: #56655e;
  font-size: 11px;
  text-overflow: ellipsis;
  white-space: nowrap;
}
</style>
