<script setup>
import { computed, onMounted, ref } from "vue";
import {
  MobileApiError,
  checkBackend as checkBackendApi,
  fetchAssignedTasks,
  fetchCurrentUser,
  fetchNotificationUnreadCount,
  fetchNotifications,
  fetchProjectBoard,
  fetchReadableProjects,
  normalizeBackendUrl,
  readSessionContext,
  parseTaskId,
  priorityLabel,
  markAllNotificationsRead,
  markNotificationRead,
  signIn,
  signOut,
  statusLabel,
} from "../../common/api.js";
import {
  clearProjectRealtime,
  configureProjectRealtime,
  mergeAssignedTaskSnapshot,
  mergeRealtimeSnapshot,
  toWebSocketUrl,
} from "../../common/realtime.js";
import {
  canUpdateTaskStatus,
  createTaskDetailRequestGuard,
} from "../../common/task-detail.js";

const backendUrl = ref(uni.getStorageSync("taskflowBackendUrl") || "");
const backendDraft = ref(backendUrl.value);
const username = ref("");
const password = ref("");
const token = ref("");
const user = ref(null);
const activeTab = ref("tasks");
const projects = ref([]);
const selectedProjectId = ref(null);
const board = ref(null);
const myTasks = ref([]);
const taskFilter = ref("ALL");
const busy = ref(false);
const checking = ref(false);
const tasksLoading = ref(false);
const boardLoading = ref(false);
const projectsError = ref("");
const tasksError = ref("");
const boardError = ref("");
const errorMessage = ref("");
const notice = ref("");
const healthMessage = ref("");
const notificationVisible = ref(false);
const notifications = ref([]);
const notificationPage = ref(1);
const notificationTotal = ref(0);
const notificationFilter = ref("all");
const notificationUnreadCount = ref(0);
const notificationLoading = ref(false);
const notificationError = ref("");
const notificationMutationBusy = ref(false);
const notificationPageSize = 20;
const notificationRequestGuard = createTaskDetailRequestGuard();
const notificationCountGuard = createTaskDetailRequestGuard();
const notificationMutationGuard = createTaskDetailRequestGuard();
const realtimeState = ref("idle");
let realtimeSnapshotSequence = 0;
let boardLoadSequence = 0;
let tasksLoadSequence = 0;
let projectsLoadSequence = 0;
const eventVersions = new Map();

const tabs = [
  { value: "tasks", label: "我的任务" },
  { value: "board", label: "项目看板" },
  { value: "settings", label: "连接设置" },
];
const taskFilters = [
  { value: "ALL", label: "全部" },
  { value: "TODO", label: "待处理" },
  { value: "DOING", label: "进行中" },
];
const realtimeLabels = {
  idle: "离线",
  connecting: "连接中",
  authenticating: "认证中",
  subscribing: "订阅中",
  syncing: "同步中",
  connected: "实时在线",
  reconnecting: "重连中",
  error: "连接异常",
};
const boardColumns = computed(() => board.value?.columns ?? []);
const selectedProject = computed(() =>
  projects.value.find((project) => Number(project.id) === Number(selectedProjectId.value)) ?? null);
const selectedProjectIndex = computed(() =>
  Math.max(0, projects.value.findIndex((project) =>
    Number(project.id) === Number(selectedProjectId.value))));
const filteredTasks = computed(() =>
  taskFilter.value === "ALL"
    ? myTasks.value
    : myTasks.value.filter((task) => task.status === taskFilter.value));
const isAuthenticated = computed(() => Boolean(token.value && user.value));

function apiMessage(failure) {
  if (failure instanceof MobileApiError) {
    if (failure.code === "INVALID_BACKEND_URL") return failure.message;
    if (failure.code === "NETWORK_ERROR") return "无法连接电脑端服务，请检查地址和局域网。";
    if (failure.code === "UNAUTHENTICATED") return "登录状态已失效，请重新登录。";
    if (failure.code === "MUST_CHANGE_PASSWORD") return "请先在 Web 端完成首次密码修改。";
    if (failure.code === "FORBIDDEN") return "当前账号无权查看此内容。";
    if (failure.code === "NOT_FOUND") return "项目或任务已不存在，请刷新后重试。";
    if (failure.code === "DATABASE_UNAVAILABLE") return "电脑端数据库暂时不可用。";
    if (failure.code === "INVALID_RESPONSE") return "电脑端返回的数据格式异常。";
  }
  return failure?.message || "请求未能完成，请稍后重试。";
}

function clearRealtime() {
  realtimeSnapshotSequence += 1;
  eventVersions.clear();
  clearProjectRealtime();
  realtimeState.value = "idle";
}

function clearWorkspace() {
  clearRealtime();
  closeNotifications();
  notificationUnreadCount.value = 0;
  projectsLoadSequence += 1;
  boardLoadSequence += 1;
  tasksLoadSequence += 1;
  boardLoading.value = false;
  tasksLoading.value = false;
  projects.value = [];
  selectedProjectId.value = null;
  board.value = null;
  myTasks.value = [];
  projectsError.value = "";
  tasksError.value = "";
  boardError.value = "";
}

function clearSession() {
  token.value = "";
  user.value = null;
  backendDraft.value = backendUrl.value;
  activeTab.value = "tasks";
  uni.removeStorageSync("taskflowMobileSession");
  clearWorkspace();
}

function handleAuthFailure(failure) {
  if (failure instanceof MobileApiError && failure.status === 401) {
    clearSession();
    errorMessage.value = "登录状态已失效，请重新登录。";
    activeTab.value = "tasks";
    return true;
  }
  return false;
}

function useBackend(normalized) {
  uni.setStorageSync("taskflowBackendUrl", normalized);
  backendUrl.value = normalized;
  backendDraft.value = normalized;
}

async function saveAndCheckBackend() {
  if (checking.value || busy.value) return;
  errorMessage.value = "";
  notice.value = "";
  healthMessage.value = "";
  checking.value = true;
  try {
    const normalized = normalizeBackendUrl(backendDraft.value);
    if (token.value && backendUrl.value !== normalized) {
      const previousUrl = backendUrl.value;
      const previousToken = token.value;
      clearSession();
      try {
        await signOut(previousUrl, previousToken);
      } catch {
        notice.value = "已清除本机登录，未能确认原服务器已注销。";
      }
    }
    useBackend(normalized);
    const health = await checkBackendApi(normalized);
    healthMessage.value = health?.database === "UP"
      ? "电脑端和数据库已连接"
      : `电脑端可达，数据库状态：${health?.database ?? "未知"}`;
  } catch (failure) {
    errorMessage.value = apiMessage(failure);
  } finally {
    checking.value = false;
  }
}

async function fetchRealtimeSnapshot() {
  const context = {
    sequence: ++realtimeSnapshotSequence,
    backendUrl: backendUrl.value,
    token: token.value,
    projectId: Number(selectedProjectId.value),
    userId: Number(user.value?.id),
    projectName: selectedProject.value?.name || "",
    projects: [...projects.value],
  };
  const [freshBoard, freshTasks] = await Promise.all([
    fetchProjectBoard(context.backendUrl, context.token, context.projectId),
    fetchAssignedTasks(
      context.backendUrl,
      context.token,
      context.userId,
      context.projects,
    ),
  ]);
  return { ...context, board: freshBoard, tasks: freshTasks };
}

function applyRealtimeSnapshot(snapshot) {
  if (snapshot.sequence !== realtimeSnapshotSequence
      || snapshot.backendUrl !== backendUrl.value
      || snapshot.token !== token.value
      || Number(snapshot.projectId) !== Number(selectedProjectId.value)
      || Number(snapshot.userId) !== Number(user.value?.id)) {
    return;
  }
  boardLoadSequence += 1;
  tasksLoadSequence += 1;
  boardLoading.value = false;
  tasksLoading.value = false;
  const merged = mergeRealtimeSnapshot(
    { board: board.value, tasks: myTasks.value },
    { board: snapshot.board, tasks: snapshot.tasks },
    {
      userId: snapshot.userId,
      projectName: selectedProject.value?.name || snapshot.projectName,
      eventVersions,
    },
  );
  board.value = merged.board;
  myTasks.value = merged.tasks;
  boardError.value = "";
  tasksError.value = "";
}

function configureRealtime() {
  if (!isAuthenticated.value || !selectedProject.value || !backendUrl.value) {
    clearRealtime();
    return;
  }
  const projectId = Number(selectedProjectId.value);
  configureProjectRealtime({
    url: toWebSocketUrl(backendUrl.value),
    token: token.value,
    projectId,
    fetchSnapshot: fetchRealtimeSnapshot,
    onSnapshot: applyRealtimeSnapshot,
    onTaskMoved(message) {
      const data = message.data;
      const key = `${Number(message.projectId)}:${Number(data.taskId)}`;
      const oldEvent = eventVersions.get(key);
      if (!oldEvent || Number(data.version) > Number(oldEvent.version)) {
        eventVersions.set(key, {
          version: Number(data.version),
          status: data.status,
          sortOrder: Number(data.sortOrder),
        });
      }
    },
    onState(state) {
      realtimeState.value = state;
    },
    onFailure(failure) {
      if (failure instanceof MobileApiError && failure.status === 401) {
        handleAuthFailure(failure);
        return;
      }
      if (failure?.code === "UNAUTHENTICATED" || failure?.code === "AUTH_REQUIRED") {
        clearSession();
        errorMessage.value = "登录状态已失效，请重新登录。";
      } else if (failure?.code === "NOT_AUTHORIZED") {
        errorMessage.value = "当前账号已无权访问此项目，请刷新项目列表。";
      }
    },
  });
}

async function loadBoard(projectId) {
  if (!projectId || !token.value) {
    board.value = null;
    return;
  }
  const requestUrl = backendUrl.value;
  const requestToken = token.value;
  const requestProjectId = Number(projectId);
  const requestSequence = ++boardLoadSequence;
  boardLoading.value = true;
  boardError.value = "";
  try {
    const snapshot = await fetchProjectBoard(requestUrl, requestToken, requestProjectId);
    if (requestSequence !== boardLoadSequence
        || requestUrl !== backendUrl.value
        || requestToken !== token.value
        || requestProjectId !== Number(selectedProjectId.value)) {
      return;
    }
    const merged = mergeRealtimeSnapshot(
      { board: board.value, tasks: myTasks.value },
      { board: snapshot, tasks: myTasks.value },
      {
        userId: user.value?.id,
        projectName: selectedProject.value?.name || "",
        eventVersions,
      },
    );
    board.value = merged.board;
    myTasks.value = merged.tasks;
  } catch (failure) {
    if (requestSequence !== boardLoadSequence) return;
    if (handleAuthFailure(failure)) return;
    board.value = null;
    boardError.value = apiMessage(failure);
  } finally {
    if (requestSequence === boardLoadSequence) boardLoading.value = false;
  }
}

async function loadTasks(projectList = projects.value) {
  if (!token.value || !user.value?.id) {
    myTasks.value = [];
    return;
  }
  const requestUrl = backendUrl.value;
  const requestToken = token.value;
  const requestUserId = Number(user.value.id);
  const requestProjects = [...projectList];
  const requestSequence = ++tasksLoadSequence;
  tasksLoading.value = true;
  tasksError.value = "";
  try {
    const snapshot = await fetchAssignedTasks(
      requestUrl,
      requestToken,
      requestUserId,
      requestProjects,
    );
    if (requestSequence !== tasksLoadSequence
        || requestUrl !== backendUrl.value
        || requestToken !== token.value
        || requestUserId !== Number(user.value?.id)) {
      return;
    }
    myTasks.value = mergeAssignedTaskSnapshot(myTasks.value, snapshot, eventVersions);
  } catch (failure) {
    if (requestSequence !== tasksLoadSequence) return;
    if (handleAuthFailure(failure)) return;
    myTasks.value = [];
    tasksError.value = apiMessage(failure);
  } finally {
    if (requestSequence === tasksLoadSequence) tasksLoading.value = false;
  }
}

async function loadProjectsAndWork() {
  if (!token.value) return;
  const sequence = ++projectsLoadSequence;
  projectsError.value = "";
  try {
    const result = await fetchReadableProjects(backendUrl.value, token.value);
    if (sequence !== projectsLoadSequence) return;
    projects.value = result;
    const retained = result.find((project) =>
      Number(project.id) === Number(selectedProjectId.value));
    const nextProject = retained ?? result[0] ?? null;
    selectedProjectId.value = nextProject ? Number(nextProject.id) : null;
    configureRealtime();
    if (!nextProject) {
      board.value = null;
      boardError.value = "";
    }
    await Promise.all([
      loadTasks(result),
      nextProject ? loadBoard(nextProject.id) : Promise.resolve(),
    ]);
  } catch (failure) {
    if (sequence !== projectsLoadSequence) return;
    if (handleAuthFailure(failure)) return;
    projects.value = [];
    selectedProjectId.value = null;
    board.value = null;
    clearRealtime();
    projectsError.value = apiMessage(failure);
  }
}

async function checkCurrentSession() {
  const saved = readSessionContext();
  if (!saved) {
    uni.removeStorageSync("taskflowMobileSession");
    return;
  }
  busy.value = true;
  try {
    backendUrl.value = saved.backendUrl;
    backendDraft.value = saved.backendUrl;
    token.value = saved.token;
    user.value = await fetchCurrentUser(backendUrl.value, token.value);
    await loadProjectsAndWork();
    void loadNotificationCount();
  } catch (failure) {
    if (!handleAuthFailure(failure)) {
      clearSession();
      errorMessage.value = apiMessage(failure);
    }
  } finally {
    busy.value = false;
  }
}

async function submitLogin() {
  if (busy.value || checking.value || token.value) return;
  errorMessage.value = "";
  notice.value = "";
  busy.value = true;
  try {
    const normalized = normalizeBackendUrl(backendDraft.value);
    useBackend(normalized);
    const result = await signIn(normalized, username.value.trim(), password.value);
    if (!result?.token || !result?.user?.id) {
      throw new MobileApiError(200, "INVALID_RESPONSE", "登录响应缺少用户或会话信息。");
    }
    if (result.user.mustChangePassword) {
      throw new MobileApiError(403, "MUST_CHANGE_PASSWORD", "请先在 Web 端完成首次密码修改。");
    }
    uni.setStorageSync("taskflowMobileSession", { token: result.token, backendUrl: normalized });
    token.value = result.token;
    user.value = result.user;
    password.value = "";
    await loadProjectsAndWork();
    void loadNotificationCount();
  } catch (failure) {
    errorMessage.value = apiMessage(failure);
  } finally {
    busy.value = false;
  }
}

async function submitLogout() {
  if (busy.value || checking.value || !token.value) return;
  busy.value = true;
  errorMessage.value = "";
  clearRealtime();
  try {
    await signOut(backendUrl.value, token.value);
    clearSession();
    notice.value = "已安全退出。";
  } catch (failure) {
    if (failure instanceof MobileApiError && failure.status === 401) {
      clearSession();
      notice.value = "登录状态已失效。";
    } else {
      errorMessage.value = apiMessage(failure);
      configureRealtime();
    }
  } finally {
    busy.value = false;
  }
}

async function selectTab(nextTab) {
  activeTab.value = nextTab;
  errorMessage.value = "";
  if (nextTab === "board" && selectedProjectId.value && !board.value) {
    await loadBoard(selectedProjectId.value);
  }
}

function selectProject(event) {
  return showProjectBoard(projects.value[Number(event.detail.value)]);
}

async function showProjectBoard(project) {
  if (!project) return;
  if (Number(project.id) !== selectedProjectId.value) board.value = null;
  selectedProjectId.value = Number(project.id);
  configureRealtime();
  await loadBoard(project.id);
}

function retryCurrentTab() {
  if (activeTab.value === "board") return loadBoard(selectedProjectId.value);
  if (activeTab.value === "tasks") return loadTasks();
  return loadProjectsAndWork();
}

async function loadNotificationCount() {
  if (!token.value || !isAuthenticated.value) return;
  const context = {
    backendUrl: backendUrl.value,
    token: token.value,
  };
  const request = notificationCountGuard.begin(context);
  try {
    const count = await fetchNotificationUnreadCount(context.backendUrl, context.token);
    if (notificationCountGuard.isCurrent(request, {
      backendUrl: backendUrl.value,
      token: token.value,
    })) {
      notificationUnreadCount.value = count;
    }
  } catch (failure) {
    if (notificationCountGuard.isCurrent(request, {
      backendUrl: backendUrl.value,
      token: token.value,
    }) && failure instanceof MobileApiError && failure.status === 401) {
      handleAuthFailure(failure);
    }
  }
}

async function loadNotifications(page = notificationPage.value) {
  if (!notificationVisible.value || !token.value) return;
  const context = {
    backendUrl: backendUrl.value,
    token: token.value,
  };
  const request = notificationRequestGuard.begin(context);
  notificationLoading.value = true;
  notificationError.value = "";
  try {
    const result = await fetchNotifications(
      context.backendUrl,
      context.token,
      page,
      notificationPageSize,
      notificationFilter.value,
    );
    if (!notificationRequestGuard.isCurrent(request, {
      backendUrl: backendUrl.value,
      token: token.value,
    }) || !notificationVisible.value) return;
    notifications.value = result.items;
    notificationPage.value = result.page;
    notificationTotal.value = result.total;
  } catch (failure) {
    if (!notificationRequestGuard.isCurrent(request, {
      backendUrl: backendUrl.value,
      token: token.value,
    }) || !notificationVisible.value) return;
    if (failure instanceof MobileApiError && failure.status === 401) {
      handleAuthFailure(failure);
      return;
    }
    notificationError.value = failure?.message || "通知加载失败，请稍后重试。";
  } finally {
    if (notificationRequestGuard.isLatest(request)) notificationLoading.value = false;
  }
}

async function openNotifications() {
  notificationVisible.value = true;
  notificationFilter.value = "all";
  notificationPage.value = 1;
  await Promise.all([loadNotifications(1), loadNotificationCount()]);
}

function closeNotifications() {
  notificationVisible.value = false;
  notificationRequestGuard.invalidate();
  notificationCountGuard.invalidate();
  notificationMutationGuard.invalidate();
  notificationLoading.value = false;
  notifications.value = [];
  notificationPage.value = 1;
  notificationTotal.value = 0;
  notificationError.value = "";
  notificationMutationBusy.value = false;
}

async function markOneNotification(notification) {
  if (notification?.isRead || notificationMutationBusy.value || !token.value) return;
  const context = { backendUrl: backendUrl.value, token: token.value };
  const request = notificationMutationGuard.begin(context);
  notificationMutationBusy.value = true;
  try {
    await markNotificationRead(context.backendUrl, context.token, notification.id);
    if (!notificationMutationGuard.isCurrent(request, {
      backendUrl: backendUrl.value,
      token: token.value,
    })) return;
    notifications.value = notifications.value.map((item) =>
      item.id === notification.id ? { ...item, isRead: true } : item);
    notificationCountGuard.invalidate();
    notificationUnreadCount.value = Math.max(0, notificationUnreadCount.value - 1);
    if (notificationFilter.value === "unread") await loadNotifications(1);
  } catch (failure) {
    if (!notificationMutationGuard.isLatest(request)) return;
    if (failure instanceof MobileApiError && failure.status === 401) handleAuthFailure(failure);
    else notificationError.value = failure?.message || "通知已读操作失败。";
  } finally {
    if (notificationMutationGuard.isLatest(request)) notificationMutationBusy.value = false;
  }
}

async function markAllNotificationRead() {
  if (notificationMutationBusy.value || !token.value || notificationUnreadCount.value === 0) return;
  const context = { backendUrl: backendUrl.value, token: token.value };
  const request = notificationMutationGuard.begin(context);
  notificationMutationBusy.value = true;
  try {
    await markAllNotificationsRead(context.backendUrl, context.token);
    if (!notificationMutationGuard.isCurrent(request, {
      backendUrl: backendUrl.value,
      token: token.value,
    })) return;
    notificationCountGuard.invalidate();
    notificationUnreadCount.value = 0;
    notifications.value = notifications.value.map((item) => ({ ...item, isRead: true }));
    if (notificationFilter.value === "unread") await loadNotifications(1);
  } catch (failure) {
    if (!notificationMutationGuard.isLatest(request)) return;
    if (failure instanceof MobileApiError && failure.status === 401) handleAuthFailure(failure);
    else notificationError.value = failure?.message || "全部已读操作失败。";
  } finally {
    if (notificationMutationGuard.isLatest(request)) notificationMutationBusy.value = false;
  }
}

async function changeNotificationFilter(filter) {
  if (filter === notificationFilter.value) return;
  notificationFilter.value = filter;
  await loadNotifications(1);
}

async function openNotificationTarget(notification) {
  const sessionToken = token.value;
  const selected = selectedProjectId.value;
  await markOneNotification(notification);
  if (!notification?.projectId || !sessionToken || sessionToken !== token.value
      || !notificationVisible.value || selected !== selectedProjectId.value) return;
  const project = projects.value.find((item) => Number(item.id) === Number(notification.projectId));
  if (!project) {
    notice.value = "通知目标项目当前不可见或已删除。";
    return;
  }
  activeTab.value = "board";
  closeNotifications();
  await showProjectBoard(project);
  if (sessionToken !== token.value || Number(project.id) !== selectedProjectId.value
      || activeTab.value !== "board" || !board.value) return;
  if (notification.taskId) {
    const target = board.value?.columns?.flatMap((column) => column.tasks || [])
      .find((task) => Number(task.id) === Number(notification.taskId));
    if (target) openTaskDetail(target);
    else notice.value = "通知目标任务当前不可见或已删除。";
  }
}

function openTaskDetail(value) {
  const task = value && typeof value === "object" ? value : null;
  const taskId = parseTaskId(task?.id ?? value);
  if (taskId === null) return;
  const project = projects.value.find((item) =>
    Number(item.id) === Number(task?.projectId));
  uni.navigateTo({
    url: `/pages/task/detail?taskId=${taskId}`,
    events: {
      "task-detail-session-expired": () => {
        handleAuthFailure(new MobileApiError(401, "UNAUTHENTICATED", "登录状态已失效。"));
      },
      "task-detail-task-updated": () => {
        void loadTasks(projects.value);
        if (board.value && selectedProjectId.value) {
          void loadBoard(selectedProjectId.value);
        }
      },
    },
    success(result) {
      result?.eventChannel?.emit("task-detail-open-context", {
        projectStatus: project?.status ?? null,
        projectId: project?.id ?? task?.projectId ?? null,
        canMoveStatus: canUpdateTaskStatus(project, task, user.value?.id),
        currentUserId: user.value?.id ?? null,
        projectOwnerId: project?.owner?.id ?? null,
      });
    },
  });
}

onMounted(checkCurrentSession);
</script>

<template>
  <view class="mobile-page">
    <view class="topbar">
      <view class="brand">
        <view class="brand-mark" aria-hidden="true">TF</view>
        <view>
          <text class="brand-name">TaskFlow</text>
          <text class="brand-caption">团队工作区</text>
        </view>
      </view>
      <button
        v-if="isAuthenticated"
        class="text-button notification-trigger"
        :disabled="notificationMutationBusy"
        @tap="openNotifications"
      >
        通知<span v-if="notificationUnreadCount > 0" class="notification-badge">
          {{ notificationUnreadCount > 99 ? "99+" : notificationUnreadCount }}
        </span>
      </button>
      <button
        v-if="isAuthenticated"
        class="text-button"
        :disabled="busy || checking"
        @tap="submitLogout"
      >
        {{ busy ? "退出中" : "退出" }}
      </button>
    </view>

    <view v-if="isAuthenticated" class="account-row">
      <view class="user-avatar" aria-hidden="true">{{ Array.from(user.nickname || user.username || "T")[0] }}</view>
      <view class="user-details">
        <text class="user-name">{{ user.nickname || user.username }}</text>
        <text class="user-handle">{{ user.username }}</text>
      </view>
      <view class="connection-indicator" :class="`connection-${realtimeState}`">
        <text></text>{{ realtimeLabels[realtimeState] || "离线" }}
      </view>
    </view>

    <view v-if="isAuthenticated && notificationVisible" class="notification-panel">
      <view class="notification-panel-heading">
        <text class="section-title">通知中心</text>
        <view class="notification-panel-actions">
          <button
            class="small-action"
            :disabled="notificationMutationBusy || notificationUnreadCount === 0"
            @tap="markAllNotificationRead"
          >
            全部已读
          </button>
          <button class="small-action" @tap="closeNotifications">关闭</button>
        </view>
      </view>
      <view class="notification-filters">
        <button
          v-for="filter in [{ value: 'all', label: '全部' }, { value: 'unread', label: '未读' }, { value: 'read', label: '已读' }]"
          :key="filter.value"
          class="filter-button"
          :class="{ selected: notificationFilter === filter.value }"
          @tap="changeNotificationFilter(filter.value)"
        >
          {{ filter.label }}
        </button>
      </view>
      <view v-if="notificationLoading" class="notification-state">正在加载通知</view>
      <view v-else-if="notificationError" class="notification-state notification-error" role="alert">
        <text>{{ notificationError }}</text>
        <button class="checklist-action" @tap="loadNotifications(notificationPage)">重试</button>
      </view>
      <view v-else-if="notifications.length === 0" class="notification-state">暂无通知</view>
      <view v-else class="notification-list">
        <view
          v-for="notification in notifications"
          :key="notification.id"
          class="notification-item"
          :class="{ 'notification-item-unread': !notification.isRead }"
        >
          <view class="notification-copy">
            <text class="notification-text">{{ notification.content }}</text>
            <text class="notification-time">{{ notification.createdAt.replace("T", " ").slice(0, 16) }}</text>
          </view>
          <view class="notification-actions">
            <button
              v-if="!notification.isRead"
              class="checklist-action"
              :disabled="notificationMutationBusy"
              @tap="markOneNotification(notification)"
            >
              已读
            </button>
            <button
              class="checklist-action checklist-action-primary"
              :disabled="notificationMutationBusy"
              @tap="openNotificationTarget(notification)"
            >
              {{ notification.taskId ? "打开任务" : "打开项目" }}
            </button>
          </view>
        </view>
      </view>
      <view v-if="notificationTotal > notificationPageSize" class="notification-pagination">
        <button
          class="checklist-action"
          :disabled="notificationLoading || notificationPage <= 1"
          @tap="loadNotifications(notificationPage - 1)"
        >
          上一页
        </button>
        <text class="comment-page-label">
          第 {{ notificationPage }} / {{ Math.ceil(notificationTotal / notificationPageSize) }} 页
        </text>
        <button
          class="checklist-action"
          :disabled="notificationLoading || notificationPage >= Math.ceil(notificationTotal / notificationPageSize)"
          @tap="loadNotifications(notificationPage + 1)"
        >
          下一页
        </button>
      </view>
    </view>

    <view v-if="errorMessage" class="feedback feedback-error" role="alert">
      <text>{{ errorMessage }}</text>
    </view>
    <view v-else-if="notice" class="feedback feedback-info" role="status">
      <text>{{ notice }}</text>
    </view>

    <view v-if="!isAuthenticated" class="login-view">
      <view class="section-heading">
        <text class="eyebrow">ACCOUNT</text>
        <text class="page-title">登录 TaskFlow</text>
      </view>
      <view class="field-group">
        <text class="field-label">用户名</text>
        <input
          v-model="username"
          class="text-input"
          type="text"
          autocomplete="username"
          placeholder="输入用户名"
          confirm-type="next"
        />
      </view>
      <view class="field-group">
        <text class="field-label">密码</text>
        <input
          v-model="password"
          class="text-input"
          type="text"
          password
          autocomplete="current-password"
          placeholder="输入密码"
          confirm-type="done"
          @confirm="submitLogin"
        />
      </view>
      <button class="primary-button" :disabled="busy || checking" @tap="submitLogin">
        {{ busy ? "登录中" : "登录" }}
      </button>
      <view class="connection-panel">
        <view class="connection-heading">
          <text class="section-title">电脑端地址</text>
          <text class="connection-help">使用电脑的局域网 IPv4 地址</text>
        </view>
        <input
          v-model="backendDraft"
          :disabled="checking || busy"
          class="text-input address-input"
          type="url"
          placeholder="http://192.168.1.20:8080"
          confirm-type="done"
        />
        <button class="secondary-button" :disabled="checking || busy" @tap="saveAndCheckBackend">
          {{ checking ? "检查中" : "保存并检查连接" }}
        </button>
        <text v-if="healthMessage" class="health-message">{{ healthMessage }}</text>
      </view>
    </view>

    <view v-else class="workspace-view">
      <view class="section-nav" role="tablist" aria-label="工作区">
        <button
          v-for="tab in tabs"
          :key="tab.value"
          class="nav-item"
          :class="{ active: activeTab === tab.value }"
          :aria-selected="activeTab === tab.value"
          role="tab"
          @tap="selectTab(tab.value)"
        >
          {{ tab.label }}
        </button>
      </view>

      <view v-if="activeTab === 'tasks'" class="content-section">
        <view class="content-heading">
          <view>
            <text class="eyebrow">ASSIGNED TO ME</text>
            <text class="page-title">我的任务</text>
          </view>
          <button class="small-action" :disabled="tasksLoading" @tap="retryCurrentTab">
            {{ tasksLoading ? "刷新中" : "刷新" }}
          </button>
        </view>
        <view v-if="tasksLoading" class="loading-state">
          <view v-for="index in 3" :key="index" class="skeleton-row"></view>
          <text>正在加载任务</text>
        </view>
        <view v-else-if="tasksError" class="empty-state error-state">
          <text class="state-mark">!</text>
          <text class="state-title">暂时无法加载任务</text>
          <text class="state-copy">{{ tasksError }}</text>
          <button class="secondary-button" @tap="retryCurrentTab">重试</button>
        </view>
        <view v-else-if="myTasks.length === 0" class="empty-state">
          <text class="state-mark">—</text>
          <text class="state-title">暂无分配给你的任务</text>
        </view>
        <view v-else>
          <scroll-view class="filter-strip" scroll-x>
            <view class="filter-items">
              <button
                v-for="filter in taskFilters"
                :key="filter.value"
                class="filter-button"
                :class="{ selected: taskFilter === filter.value }"
                @tap="taskFilter = filter.value"
              >
                {{ filter.label }}
              </button>
            </view>
          </scroll-view>
          <view v-if="filteredTasks.length" class="task-list">
            <view v-for="task in filteredTasks" :key="`${task.projectId}-${task.id}`" class="task-card">
              <view class="task-card-top">
                <text class="project-name">{{ task.projectName }}</text>
                <text class="status-label" :class="`status-${task.status.toLowerCase()}`">
                  {{ statusLabel(task.status) }}
                </text>
              </view>
              <text class="task-title">{{ task.title }}</text>
              <text v-if="task.description" class="task-description">{{ task.description }}</text>
              <view class="task-card-bottom">
                <text class="priority-label" :class="`priority-${String(task.priority || 'MEDIUM').toLowerCase()}`">
                  {{ priorityLabel(task.priority) }}优先级
                </text>
                <text v-if="task.dueAt" class="due-label">截止 {{ task.dueAt }}</text>
                <button class="small-action task-detail-action" @tap="openTaskDetail(task)">
                  详情
                </button>
              </view>
            </view>
          </view>
          <view v-else class="empty-state compact-empty">
            <text class="state-title">当前状态没有任务</text>
          </view>
        </view>
      </view>

      <view v-else-if="activeTab === 'board'" class="content-section">
        <view class="content-heading">
          <view>
            <text class="eyebrow">PROJECT BOARD</text>
            <text class="page-title">项目看板</text>
          </view>
          <button class="small-action" :disabled="boardLoading" @tap="retryCurrentTab">
            {{ boardLoading ? "刷新中" : "刷新" }}
          </button>
        </view>
        <picker
          v-if="projects.length"
          mode="selector"
          :range="projects"
          range-key="name"
          :value="selectedProjectIndex"
          @change="selectProject"
        >
          <view class="project-picker">
            <view>
              <text class="picker-label">当前项目</text>
              <text class="picker-value">{{ selectedProject?.name || "选择项目" }}</text>
            </view>
            <text class="picker-arrow" aria-hidden="true">⌄</text>
          </view>
        </picker>
        <view v-if="boardLoading || projectsError" class="empty-state">
          <text class="state-mark">{{ boardLoading ? "…" : "!" }}</text>
          <text class="state-title">{{ boardLoading ? "正在加载看板" : "暂时无法加载项目" }}</text>
          <text v-if="projectsError" class="state-copy">{{ projectsError }}</text>
          <button v-if="projectsError" class="secondary-button" @tap="retryCurrentTab">重试</button>
        </view>
        <view v-else-if="!projects.length" class="empty-state">
          <text class="state-mark">—</text>
          <text class="state-title">暂无进行中的项目</text>
        </view>
        <view v-else-if="boardError" class="empty-state error-state">
          <text class="state-mark">!</text>
          <text class="state-title">暂时无法加载看板</text>
          <text class="state-copy">{{ boardError }}</text>
          <button class="secondary-button" @tap="retryCurrentTab">重试</button>
        </view>
        <view v-else-if="board" class="board-list">
          <view
            v-for="column in boardColumns"
            :key="column.status"
            class="board-column"
            :class="`column-${column.status.toLowerCase()}`"
          >
            <view class="column-heading">
              <text class="column-title">{{ statusLabel(column.status) }}</text>
              <text class="column-count">{{ column.count }}</text>
            </view>
            <view v-if="column.tasks.length" class="column-tasks">
              <view v-for="task in column.tasks" :key="task.id" class="task-card board-task">
                <view class="task-card-top">
                  <text class="priority-label" :class="`priority-${String(task.priority || 'MEDIUM').toLowerCase()}`">
                    {{ priorityLabel(task.priority) }}优先级
                  </text>
                  <text v-if="task.dueAt" class="due-label">{{ task.dueAt }}</text>
                </view>
                <text class="task-title">{{ task.title }}</text>
                <text v-if="task.description" class="task-description">{{ task.description }}</text>
                <view v-if="task.assignees?.length" class="assignee-list">
                  <text v-for="assignee in task.assignees" :key="assignee.userId" class="assignee-name">
                    {{ assignee.nickname || assignee.username }}
                  </text>
                </view>
                <button class="small-action task-detail-action" @tap="openTaskDetail(task)">
                  详情
                </button>
              </view>
            </view>
            <view v-else class="column-empty">暂无任务</view>
          </view>
        </view>
      </view>

      <view v-else class="content-section settings-section">
        <view class="content-heading">
          <view>
            <text class="eyebrow">NETWORK</text>
            <text class="page-title">连接设置</text>
          </view>
        </view>
        <view class="connection-panel">
          <view class="connection-heading">
            <text class="section-title">电脑端地址</text>
            <text class="connection-help">地址只保存在本机，不会写入项目文件</text>
          </view>
          <input
            v-model="backendDraft"
            :disabled="checking || busy"
            class="text-input address-input"
            type="url"
            placeholder="http://192.168.1.20:8080"
            confirm-type="done"
          />
          <button class="secondary-button" :disabled="checking || busy" @tap="saveAndCheckBackend">
            {{ checking ? "检查中" : "保存并检查连接" }}
          </button>
          <text v-if="healthMessage" class="health-message">{{ healthMessage }}</text>
        </view>
        <view class="settings-row">
          <text>当前服务</text>
          <text class="settings-value">{{ backendUrl || "尚未设置" }}</text>
        </view>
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

.mobile-page {
  width: min(100%, 760px);
  min-height: 100vh;
  margin: 0 auto;
  padding: 18px 16px 36px;
}

.topbar {
  display: flex;
  min-height: 48px;
  align-items: center;
  justify-content: space-between;
}

.brand {
  display: flex;
  align-items: center;
  gap: 10px;
}

.brand-mark {
  display: flex;
  width: 36px;
  height: 36px;
  align-items: center;
  justify-content: center;
  border-radius: 8px;
  background: #17695f;
  color: #fff;
  font-size: 11px;
  font-weight: 700;
}

.brand-name,
.brand-caption {
  display: block;
}

.brand-name {
  color: #25302e;
  font-size: 15px;
  font-weight: 700;
}

.brand-caption {
  margin-top: 2px;
  color: #71807a;
  font-size: 10px;
}

.text-button {
  min-width: 48px;
  min-height: 32px;
  margin: 0;
  padding: 0 7px;
  border: 0;
  background: transparent;
  color: #586660;
  font-size: 12px;
  line-height: 32px;
}

.text-button::after,
.primary-button::after,
.secondary-button::after,
.small-action::after,
.nav-item::after,
.filter-button::after {
  border: 0;
}

.account-row {
  display: flex;
  min-height: 60px;
  align-items: center;
  gap: 10px;
  margin: 14px 0 10px;
  padding: 10px 0;
  border-top: 1px solid #e1e7e4;
  border-bottom: 1px solid #e1e7e4;
}

.notification-trigger {
  position: relative;
}

.notification-badge {
  display: inline-flex;
  min-width: 16px;
  height: 16px;
  align-items: center;
  justify-content: center;
  margin-left: 4px;
  padding: 0 4px;
  border-radius: 8px;
  background: #b65d50;
  color: #fff;
  font-size: 9px;
  line-height: 16px;
}

.notification-panel {
  margin: 10px 0 14px;
  padding: 12px;
  border: 1px solid #dfe7e3;
  border-radius: 6px;
  background: #fff;
}

.notification-panel-heading,
.notification-panel-actions,
.notification-filters,
.notification-actions,
.notification-pagination {
  display: flex;
  align-items: center;
  gap: 6px;
}

.notification-panel-heading {
  justify-content: space-between;
  margin-bottom: 8px;
}

.notification-filters {
  margin-bottom: 8px;
  overflow-x: auto;
}

.notification-state {
  display: flex;
  align-items: center;
  justify-content: space-between;
  min-height: 64px;
  color: #718079;
  font-size: 11px;
}

.notification-error {
  align-items: flex-start;
  color: #8a3e35;
}

.notification-list {
  display: flex;
  flex-direction: column;
}

.notification-item {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 8px;
  padding: 9px 0;
  border-bottom: 1px solid #edf0ee;
}

.notification-item-unread {
  border-left: 3px solid #17695f;
  padding-left: 7px;
}

.notification-copy {
  display: flex;
  min-width: 0;
  flex: 1;
  flex-direction: column;
  gap: 4px;
}

.notification-text {
  overflow-wrap: anywhere;
  color: #36423d;
  font-size: 11px;
  line-height: 1.5;
}

.notification-time {
  color: #87918b;
  font-size: 9px;
}

.notification-actions {
  flex: 0 0 auto;
  flex-direction: column;
  align-items: flex-end;
}

.notification-pagination {
  justify-content: center;
  padding-top: 9px;
}

.user-avatar {
  display: flex;
  width: 36px;
  height: 36px;
  flex: 0 0 36px;
  align-items: center;
  justify-content: center;
  border-radius: 8px;
  background: #e0ece8;
  color: #145e54;
  font-size: 13px;
  font-weight: 700;
}

.user-details {
  display: flex;
  min-width: 0;
  flex: 1;
  flex-direction: column;
  gap: 3px;
}

.user-name,
.user-handle {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.user-name {
  color: #2d3935;
  font-size: 13px;
  font-weight: 600;
}

.user-handle {
  color: #74817b;
  font-size: 10px;
}

.connection-indicator {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  color: #527064;
  font-size: 10px;
}

.connection-indicator text {
  width: 7px;
  height: 7px;
  border-radius: 50%;
  background: #49a47a;
}

.connection-indicator.connection-reconnecting,
.connection-indicator.connection-error {
  color: #96554a;
}

.connection-indicator.connection-reconnecting text,
.connection-indicator.connection-error text {
  background: #b86d5f;
}

.feedback {
  margin: 12px 0;
  padding: 10px 11px;
  border-radius: 6px;
  font-size: 12px;
  line-height: 1.5;
}

.feedback-error {
  border: 1px solid #ecc9c4;
  background: #fff1ef;
  color: #8a3e35;
}

.feedback-info {
  border: 1px solid #c8ddd3;
  background: #edf6f1;
  color: #37634f;
}

.login-view {
  max-width: 440px;
  margin: 24px auto 0;
}

.section-heading {
  display: flex;
  flex-direction: column;
  gap: 6px;
  margin-bottom: 22px;
}

.eyebrow {
  color: #668078;
  font-size: 10px;
  font-weight: 700;
}

.page-title {
  display: block;
  overflow-wrap: anywhere;
  color: #20282d;
  font-size: 21px;
  font-weight: 700;
  line-height: 1.35;
}

.field-group {
  margin: 0 0 15px;
}

.field-label {
  display: block;
  margin-bottom: 7px;
  color: #35413d;
  font-size: 12px;
  font-weight: 600;
}

.text-input {
  display: block;
  width: 100%;
  height: 42px;
  padding: 0 11px;
  border: 1px solid #d2ddda;
  border-radius: 6px;
  background: #fff;
  color: #26312e;
  font-size: 13px;
  line-height: 42px;
}

.text-input::placeholder {
  color: #98a39f;
}

.primary-button,
.secondary-button {
  width: 100%;
  min-height: 42px;
  margin: 0;
  border-radius: 6px;
  font-size: 13px;
  font-weight: 600;
  line-height: 42px;
}

.primary-button {
  background: #17695f;
  color: #fff;
}

.primary-button[disabled],
.secondary-button[disabled] {
  opacity: 0.55;
}

.secondary-button {
  border: 1px solid #d1ddda;
  background: #fff;
  color: #35534a;
}

.connection-panel {
  margin-top: 20px;
  padding: 14px;
  border: 1px solid #dce4e1;
  border-radius: 7px;
  background: #fff;
}

.connection-heading {
  display: flex;
  flex-direction: column;
  gap: 4px;
  margin-bottom: 10px;
}

.section-title {
  color: #34413c;
  font-size: 13px;
  font-weight: 650;
}

.connection-help {
  color: #74817b;
  font-size: 11px;
  line-height: 1.45;
}

.address-input {
  margin-bottom: 10px;
}

.health-message {
  display: block;
  margin-top: 8px;
  color: #46725d;
  font-size: 11px;
}

.workspace-view {
  margin-top: 14px;
}

.section-nav {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 3px;
  padding: 3px;
  border: 1px solid #dfe6e3;
  border-radius: 7px;
  background: #e9efed;
}

.nav-item {
  min-width: 0;
  min-height: 36px;
  margin: 0;
  padding: 0 6px;
  border-radius: 5px;
  background: transparent;
  color: #65736d;
  font-size: 11px;
  line-height: 36px;
}

.nav-item.active {
  background: #fff;
  color: #1d5f54;
  font-weight: 650;
  box-shadow: 0 1px 3px rgb(31 51 45 / 9%);
}

.content-section {
  min-width: 0;
  padding-top: 18px;
}

.content-heading {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  margin-bottom: 14px;
}

.content-heading .eyebrow {
  display: block;
  margin-bottom: 3px;
}

.small-action {
  min-width: 55px;
  min-height: 32px;
  margin: 0;
  padding: 0 8px;
  border: 1px solid #d5dfdc;
  border-radius: 5px;
  background: #fff;
  color: #486057;
  font-size: 11px;
  line-height: 30px;
}

.task-detail-action {
  width: auto;
  min-width: 42px;
  min-height: 28px;
  margin-top: 8px;
  padding: 0 7px;
  font-size: 10px;
  line-height: 26px;
}

.filter-strip {
  width: 100%;
  margin-bottom: 10px;
  white-space: nowrap;
}

.filter-items {
  display: inline-flex;
  gap: 6px;
  padding: 1px 0 5px;
}

.filter-button {
  min-width: 58px;
  height: 30px;
  margin: 0;
  padding: 0 10px;
  border: 1px solid #d5dfdc;
  border-radius: 5px;
  background: #fff;
  color: #65736d;
  font-size: 11px;
  line-height: 28px;
}

.filter-button.selected {
  border-color: #17695f;
  background: #17695f;
  color: #fff;
}

.task-list {
  display: flex;
  flex-direction: column;
  gap: 9px;
}

.task-card {
  min-width: 0;
  padding: 12px;
  border: 1px solid #dfe6e3;
  border-radius: 7px;
  background: #fff;
}

.task-card-top,
.task-card-bottom {
  display: flex;
  min-width: 0;
  align-items: center;
  justify-content: space-between;
  gap: 9px;
}

.project-name,
.status-label,
.priority-label,
.due-label {
  font-size: 10px;
  line-height: 1.5;
}

.project-name {
  min-width: 0;
  overflow: hidden;
  color: #74817b;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.status-label {
  flex: 0 0 auto;
  padding: 2px 6px;
  border-radius: 4px;
  background: #e9eff0;
  color: #4d6470;
}

.status-doing {
  background: #e7edf5;
  color: #486882;
}

.status-done {
  background: #f3eee3;
  color: #866b3b;
}

.task-title {
  display: block;
  overflow-wrap: anywhere;
  margin-top: 8px;
  color: #293632;
  font-size: 14px;
  font-weight: 650;
  line-height: 1.45;
}

.task-description {
  display: block;
  overflow-wrap: anywhere;
  margin-top: 5px;
  color: #66746e;
  font-size: 11px;
  line-height: 1.5;
  white-space: pre-wrap;
}

.task-card-bottom {
  flex-wrap: wrap;
  margin-top: 10px;
}

.priority-label {
  color: #64746d;
}

.priority-high {
  color: #a14e42;
}

.priority-medium {
  color: #8a6a35;
}

.priority-low {
  color: #64746d;
}

.due-label {
  color: #697770;
}

.empty-state {
  display: flex;
  min-height: 180px;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 8px;
  padding: 22px 10px;
  color: #76837d;
  text-align: center;
}

.state-mark {
  display: flex;
  width: 34px;
  height: 34px;
  align-items: center;
  justify-content: center;
  border: 1px dashed #c5d0cc;
  border-radius: 7px;
  color: #6b7972;
  font-size: 17px;
}

.state-title {
  color: #47554f;
  font-size: 12px;
  font-weight: 600;
}

.state-copy {
  max-width: 300px;
  color: #7a8580;
  font-size: 11px;
  line-height: 1.5;
}

.error-state .state-mark {
  border-color: #d7a49a;
  color: #9a5147;
}

.error-state .secondary-button {
  max-width: 160px;
  margin-top: 4px;
}

.compact-empty {
  min-height: 90px;
}

.loading-state {
  display: flex;
  flex-direction: column;
  gap: 10px;
  color: #718079;
  font-size: 11px;
}

.skeleton-row {
  height: 68px;
  border-radius: 7px;
  background: #e6ece9;
}

.project-picker {
  display: flex;
  min-height: 54px;
  align-items: center;
  justify-content: space-between;
  padding: 8px 12px;
  border: 1px solid #dce4e1;
  border-radius: 6px;
  background: #fff;
}

.picker-label,
.picker-value {
  display: block;
}

.picker-label {
  margin-bottom: 3px;
  color: #77837d;
  font-size: 10px;
}

.picker-value {
  color: #2e3b36;
  font-size: 13px;
  font-weight: 600;
}

.picker-arrow {
  color: #65736d;
  font-size: 16px;
}

.board-list {
  display: flex;
  flex-direction: column;
  gap: 11px;
  margin-top: 12px;
}

.board-column {
  overflow: hidden;
  border: 1px solid #dfe6e3;
  border-top: 3px solid #7ba99e;
  border-radius: 7px;
  background: #edf3f1;
}

.column-doing {
  border-top-color: #7898b1;
  background: #edf1f5;
}

.column-done {
  border-top-color: #c29a62;
  background: #f3f1eb;
}

.column-heading {
  display: flex;
  min-height: 40px;
  align-items: center;
  justify-content: space-between;
  padding: 0 11px;
}

.column-title {
  color: #37433e;
  font-size: 12px;
  font-weight: 650;
}

.column-count {
  display: flex;
  min-width: 22px;
  height: 22px;
  align-items: center;
  justify-content: center;
  border-radius: 6px;
  background: rgb(255 255 255 / 78%);
  color: #55645d;
  font-size: 10px;
}

.column-tasks {
  display: flex;
  flex-direction: column;
  gap: 7px;
  padding: 0 7px 7px;
}

.board-task {
  padding: 10px;
}

.assignee-list {
  display: flex;
  flex-wrap: wrap;
  gap: 5px;
  margin-top: 8px;
}

.assignee-name {
  max-width: 100%;
  overflow: hidden;
  padding: 3px 6px;
  border: 1px solid #e0e7e4;
  border-radius: 4px;
  background: #f7f9f8;
  color: #56655e;
  font-size: 10px;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.column-empty {
  padding: 12px;
  color: #88938e;
  font-size: 11px;
  text-align: center;
}

.settings-section .connection-panel {
  margin-top: 0;
}

.settings-row {
  display: flex;
  justify-content: space-between;
  gap: 12px;
  margin-top: 13px;
  padding: 12px 0;
  border-bottom: 1px solid #e1e7e4;
  color: #738079;
  font-size: 11px;
}

.settings-value {
  min-width: 0;
  overflow-wrap: anywhere;
  color: #3d4b45;
  text-align: right;
}
</style>
