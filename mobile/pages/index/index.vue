<script setup>
import { computed, onMounted, onUnmounted, ref, watch } from "vue";
import {
  MobileApiError,
  checkBackend as checkBackendApi,
  fetchAssignedTasks,
  fetchCurrentUser,
  fetchNotificationUnreadCount,
  fetchNotifications,
  fetchProjectBoard,
  fetchReadableProjects,
  extractBackendOrigin,
  normalizeBackendUrl,
  readSessionContext,
  parseTaskId,
  priorityLabel,
  markAllNotificationsRead,
  markNotificationRead,
  signIn,
  signOut,
  statusLabel,
  updateTaskStatus,
  createTask,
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
import { installTouchJelly, safeVibrate } from "../../common/motion.js";
import {
  cameraDeniedMessage,
  isScanCancel,
  openAppSettings,
  requestCameraPermission,
} from "../../common/scan-permission.js";

const backendUrl = ref(uni.getStorageSync("taskflowBackendUrl") || "");
const backendDraft = ref(backendUrl.value);
const username = ref("");
const password = ref("");
const token = ref("");
const user = ref(null);
const activeTab = ref("tasks");
const boardPushed = ref(false);
const projectFilter = ref("ACTIVE");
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
  { value: "tasks", label: "我的任务", icon: "/static/icons/tab-tasks.svg", iconActive: "/static/icons/tab-tasks-active.svg" },
  { value: "projects", label: "项目", icon: "/static/icons/tab-projects.svg", iconActive: "/static/icons/tab-projects-active.svg" },
  { value: "notifications", label: "通知", icon: "/static/icons/tab-notifications.svg", iconActive: "/static/icons/tab-notifications-active.svg" },
  { value: "profile", label: "我的", icon: "/static/icons/tab-profile.svg", iconActive: "/static/icons/tab-profile-active.svg" },
];
const visibleProjects = computed(() =>
  projects.value.filter((project) => project.status === projectFilter.value));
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

/* ===== 看板分段切列（滑动白 pill + 单列显示） ===== */
const STATUS_FLOW = ["TODO", "DOING", "DONE"];
const curCol = ref("TODO");
const boardSegs = [
  { value: "TODO", label: "待办" },
  { value: "DOING", label: "进行中" },
  { value: "DONE", label: "已完成" },
];
const segIndex = computed(() => Math.max(0, STATUS_FLOW.indexOf(curCol.value)));
const colDir = ref(1);
const activeColumn = computed(() =>
  boardColumns.value.find((column) => column.status === curCol.value) ?? boardColumns.value[0] ?? null);
function colCount(status) {
  return boardColumns.value.find((column) => column.status === status)?.count ?? 0;
}
function switchCol(status) {
  const nextIndex = STATUS_FLOW.indexOf(status);
  if (nextIndex >= 0 && nextIndex !== segIndex.value) {
    colDir.value = nextIndex > segIndex.value ? 1 : -1;
  }
  curCol.value = status;
}

/* ===== 卡片左右滑改状态 + 5s 撤销 ===== */
const swipeId = ref(null);
const swipeDx = ref(0);
const boardUndo = ref(null);
let boardUndoTimer = null;
let swipeSX = 0, swipeSY = 0, swipeHoriz = null, swipeMoved = false;
function swipeStart(task, event) {
  swipeId.value = task.id;
  swipeSX = event.touches[0].clientX; swipeSY = event.touches[0].clientY;
  swipeDx.value = 0; swipeHoriz = null; swipeMoved = false;
}
function swipeMove(event) {
  if (swipeId.value == null) return;
  const mx = event.touches[0].clientX - swipeSX, my = event.touches[0].clientY - swipeSY;
  if (swipeHoriz === null && (Math.abs(mx) > 8 || Math.abs(my) > 8)) swipeHoriz = Math.abs(mx) > Math.abs(my);
  if (!swipeHoriz) return;
  swipeMoved = true; swipeDx.value = mx;
}
function swipeEnd(task) {
  if (swipeId.value == null) return;
  const dx = swipeDx.value;
  swipeId.value = null; swipeDx.value = 0;
  if (swipeHoriz && swipeMoved && Math.abs(dx) > 90) swipeChangeStatus(task, dx < 0 ? 1 : -1);
  if (swipeHoriz && swipeMoved) lastSwipeEndedAt = Date.now();
  swipeHoriz = null;
}
async function swipeChangeStatus(task, dir) {
  if (!selectedProject.value || selectedProject.value.status !== "ACTIVE") { notice.value = "已归档项目不可修改"; return; }
  const next = STATUS_FLOW[STATUS_FLOW.indexOf(task.status) + dir];
  if (!next) return;
  const version = Number(task.version);
  if (!Number.isSafeInteger(version) || version < 1) { notice.value = "任务数据缺少版本，请刷新看板"; return; }
  const targetCol = board.value?.columns?.find((column) => column.status === next);
  const sortOrder = Math.max(0, ...(targetCol?.tasks || []).map((t) => Number(t.sortOrder) || 0)) + 1024;
  const fromStatus = task.status, fromSortOrder = Number(task.sortOrder) || 0;
  try {
    const updated = await updateTaskStatus(backendUrl.value, token.value, task.id, next, sortOrder, version);
    boardUndo.value = { taskId: task.id, fromStatus, fromSortOrder, version: updated.version, label: statusLabel(next) };
    clearTimeout(boardUndoTimer);
    boardUndoTimer = setTimeout(() => { boardUndo.value = null; }, 5000);
    await loadBoard(selectedProjectId.value);
  } catch (failure) {
    notice.value = apiMessage(failure);
    await loadBoard(selectedProjectId.value);
  }
}
async function undoBoardMove() {
  const undo = boardUndo.value;
  if (!undo) return;
  boardUndo.value = null; clearTimeout(boardUndoTimer);
  try {
    await updateTaskStatus(backendUrl.value, token.value, undo.taskId, undo.fromStatus, undo.fromSortOrder, undo.version);
    await loadBoard(selectedProjectId.value);
  } catch (failure) { notice.value = apiMessage(failure); }
}

/* ===== 底部固定快速添加（负责人默认自己） ===== */
const quickDraft = ref("");
const quickBusy = ref(false);
async function submitQuickAdd() {
  const title = quickDraft.value.trim();
  if (!title || quickBusy.value || !selectedProjectId.value) return;
  quickBusy.value = true;
  try {
    await createTask(backendUrl.value, token.value, selectedProjectId.value,
      { title, assigneeUserIds: [Number(user.value.id)] });
    quickDraft.value = "";
    await loadBoard(selectedProjectId.value);
  } catch (failure) { notice.value = apiMessage(failure); }
  finally { quickBusy.value = false; }
}

/* ===== 我的任务按截止分组（逾期/今天/本周/以后） ===== */
const groupedTasks = computed(() => {
  const now = new Date();
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const day = 86_400_000;
  const groups = [
    { key: "overdue", title: "已逾期", items: [] },
    { key: "today", title: "今天到期", items: [] },
    { key: "week", title: "本周", items: [] },
    { key: "later", title: "以后 · 无截止", items: [] },
  ];
  for (const task of filteredTasks.value) {
    const due = task.dueAt ? new Date(`${String(task.dueAt).slice(0, 10)}T00:00:00`) : null;
    const offset = due && !Number.isNaN(due.valueOf()) ? Math.floor((due - today) / day) : null;
    const index = offset === null || offset > 7 ? 3 : offset < 0 ? 0 : offset === 0 ? 1 : 2;
    groups[index].items.push(task);
  }
  return groups.filter((group) => group.items.length);
});

/* ===== 页面级左右划：Tab 互切 / 看板列互切（卡片上起手仍改状态） ===== */
const TAB_FLOW = ["tasks", "projects", "notifications", "profile"];
const tabDir = ref(1);
const tabAnimKey = computed(() => `${activeTab.value}${boardPushed.value ? "-board" : ""}`);
let pageSX = 0, pageSY = 0, pageDx = 0, pageHoriz = null, pageActive = false;
function pageTouchStart(event) {
  if (swipeId.value != null) return;
  pageActive = true;
  pageSX = event.touches[0].clientX; pageSY = event.touches[0].clientY;
  pageDx = 0; pageHoriz = null;
}
function pageTouchMove(event) {
  if (!pageActive) return;
  const mx = event.touches[0].clientX - pageSX, my = event.touches[0].clientY - pageSY;
  if (pageHoriz === null && (Math.abs(mx) > 10 || Math.abs(my) > 10)) pageHoriz = Math.abs(mx) > Math.abs(my);
  if (pageHoriz) pageDx = mx;
}
function pageTouchEnd() {
  if (!pageActive) return;
  pageActive = false;
  if (!pageHoriz || Math.abs(pageDx) < 70) { pageDx = 0; return; }
  const dir = pageDx < 0 ? 1 : -1; pageDx = 0;
  if (boardPushed.value) {
    const n = STATUS_FLOW.indexOf(curCol.value) + dir;
    if (n >= 0 && n < STATUS_FLOW.length) switchCol(STATUS_FLOW[n]);
    return;
  }
  const n = TAB_FLOW.indexOf(activeTab.value) + dir;
  if (n < 0 || n >= TAB_FLOW.length) return;
  tabDir.value = dir;
  void selectTab(TAB_FLOW[n]);
}

// ===== Liquid Glass 原型视觉辅助（纯展示函数，不伪造任何业务数据） =====
const AVATAR_CLASSES = ["av-blue", "av-green", "av-orange", "av-purple", "av-cyan"];
let lastSwipeEndedAt = 0;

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

function projectColor(projectId) {
  const found = projects.value.find((item) => Number(item.id) === Number(projectId));
  return found?.color || "#007AFF";
}

function myProjectOpenCount(projectId) {
  return myTasks.value.filter(
    (item) => Number(item.projectId) === Number(projectId) && item.status !== "DONE",
  ).length;
}

function priorityTone(priority) {
  return ({ HIGH: "prio-high", URGENT: "prio-urgent", MEDIUM: "prio-mid", LOW: "prio-low" })[priority]
    || "prio-mid";
}

function priorityShort(priority) {
  return ({ HIGH: "高", URGENT: "紧急", MEDIUM: "中", LOW: "低" })[priority] || "中";
}

function dueInfo(value) {
  if (!value?.dueAt) return { text: "无截止", cls: "due-none" };
  const raw = String(value.dueAt);
  const [year, month, day] = raw.slice(0, 10).split("-").map(Number);
  if (!year || !month || !day) return { text: raw.replace("T", " ").slice(0, 16), cls: "" };
  const now = new Date();
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
  const dueDay = new Date(year, month - 1, day).getTime();
  const offset = Math.round((dueDay - today) / 86_400_000);
  const timePart = raw.length >= 16 ? raw.slice(11, 16) : "";
  if (value.status !== "DONE" && offset < 0) return { text: `逾期 ${Math.abs(offset)} 天`, cls: "due-over" };
  if (value.status !== "DONE" && offset === 0) {
    return { text: value.dueHasTime && timePart ? `今天 ${timePart}` : "今天到期", cls: "due-soon" };
  }
  if (value.status !== "DONE" && offset > 0 && offset <= 7) return { text: `还剩 ${offset} 天`, cls: "" };
  return { text: `${month}月${day}日`, cls: value.status === "DONE" ? "due-none" : "" };
}

function statusPill(taskStatus) {
  if (taskStatus === "DOING") return { text: "进行中", cls: "sp-doing" };
  if (taskStatus === "DONE") return { text: "已完成", cls: "sp-done" };
  return { text: "待办", cls: "sp-todo" };
}

function boardTag(value) {
  const info = dueInfo(value);
  if (info.cls === "due-over") return { text: "已逾期", cls: "tag-danger" };
  if (info.cls === "due-soon") return { text: "今天到期", cls: "tag-warning" };
  if (value?.dueAt) return { text: "限时任务", cls: "" };
  return { text: "普通任务", cls: "tag-info" };
}

function openBoardCard(value) {
  if (Date.now() - lastSwipeEndedAt < 320) return;
  openTaskDetail(value);
}

function openMyTaskCard(value) {
  openTaskDetail(value);
}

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

const scanningQr = ref(false);
async function scanBackendQr() {
  errorMessage.value = "";
  if (typeof uni === "undefined" || typeof uni.scanCode !== "function") {
    errorMessage.value = "当前环境不支持扫码，请在 App 端使用";
    return;
  }
  if (scanningQr.value) return;
  scanningQr.value = true;
  try {
    // 主动请求相机运行时权限（在 AndroidManifest 已声明 CAMERA 的前提下，首次点扫码必弹系统授权框）
    const perm = await requestCameraPermission();
    if (!perm.granted) {
      safeVibrate();
      errorMessage.value = cameraDeniedMessage(perm.permanentlyDenied);
      if (perm.permanentlyDenied && typeof uni.showModal === "function") {
        uni.showModal({
          title: "需要相机权限",
          content: "相机权限被设为不再询问，是否前往系统设置开启 TaskFlow 的相机权限？",
          confirmText: "去设置",
          cancelText: "暂不",
          success: (res) => {
            if (res.confirm) openAppSettings();
          },
        });
      }
      return;
    }
    await new Promise((resolve) => {
      let settled = false;
      const finish = () => {
        if (settled) return;
        settled = true;
        resolve();
      };
      try {
        uni.scanCode({
          scanType: ["qrCode"],
          success: async (res) => {
            try {
              const origin = extractBackendOrigin(String(res?.result || ""));
              if (!origin) {
                errorMessage.value = "二维码不是有效的电脑局域网地址，请扫描电脑端「个人中心 - 手机扫码访问」中的最新二维码。";
                return;
              }
              if (checking.value || busy.value) {
                errorMessage.value = "正在连接或保存电脑端地址，请稍候再扫码。";
                return;
              }
              backendDraft.value = origin;
              await saveAndCheckBackend();
              if (!errorMessage.value) {
                notice.value = `扫码成功，已自动获取并连接电脑端地址：${origin}`;
              }
            } catch (err) {
              errorMessage.value = apiMessage(err);
            } finally {
              finish();
            }
          },
          fail: (err) => {
            try {
              if (!isScanCancel(err)) { // 用户主动取消扫码不弹错误
                const msg = String(err?.errMsg || err?.message || "").trim();
                errorMessage.value = msg ? `扫码失败：${msg}` : "扫码失败，请检查相机权限后重试";
              }
            } finally {
              finish();
            }
          },
        });
      } catch (err) {
        errorMessage.value = `扫码启动失败：${String(err?.message || err || "未知错误")}`;
        finish();
      }
    });
  } finally {
    setTimeout(() => { scanningQr.value = false; }, 1200);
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
    triggerLoginShake();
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
  const fromIndex = TAB_FLOW.indexOf(activeTab.value);
  const toIndex = TAB_FLOW.indexOf(nextTab);
  if (fromIndex !== -1 && toIndex !== -1 && fromIndex !== toIndex) {
    tabDir.value = toIndex > fromIndex ? 1 : -1;
  }
  if (nextTab === "notifications") {
    if (boardPushed.value) clearRealtime();
    boardPushed.value = false;
    activeTab.value = nextTab;
    if (!notificationVisible.value) await openNotifications();
    return;
  }
  closeNotifications();
  if (nextTab !== "projects" && boardPushed.value) {
    clearRealtime();
    boardPushed.value = false;
  }
  activeTab.value = nextTab;
  errorMessage.value = "";
  if (nextTab === "projects" && boardPushed.value && selectedProjectId.value && !board.value) {
    await loadBoard(selectedProjectId.value);
  }
}

function selectProject(event) {
  return openProjectBoard(projects.value[Number(event.detail.value)]);
}

async function openProjectBoard(project) {
  activeTab.value = "projects";
  boardPushed.value = true;
  closeNotifications();
  return showProjectBoard(project);
}

function popProjectBoard() {
  boardPushed.value = false;
  board.value = null;
  boardError.value = "";
  clearRealtime();
}

async function showProjectBoard(project) {
  if (!project) return;
  activeTab.value = "projects";
  boardPushed.value = true;
  if (Number(project.id) !== selectedProjectId.value) board.value = null;
  selectedProjectId.value = Number(project.id);
  configureRealtime();
  await loadBoard(project.id);
}

function retryCurrentTab() {
  if (activeTab.value === "tasks") return loadTasks();
  if (activeTab.value === "projects" && boardPushed.value) return loadBoard(selectedProjectId.value);
  if (activeTab.value === "notifications") return loadNotifications(notificationPage.value);
  if (activeTab.value === "profile") return saveAndCheckBackend();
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
  activeTab.value = "notifications";
  boardPushed.value = false;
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
  closeNotifications();
  await showProjectBoard(project);
  if (sessionToken !== token.value || Number(project.id) !== selectedProjectId.value
      || activeTab.value !== "projects" || !boardPushed.value || !board.value) return;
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

// ===== FeelCurve 同源手感状态（纯响应式驱动，无顶层 DOM 访问） =====
const taskFilterIndex = computed(() => Math.max(0, taskFilters.findIndex((item) => item.value === taskFilter.value)));
const projectFilterIndex = computed(() => (projectFilter.value === "ARCHIVED" ? 1 : 0));
const notificationFilterIndex = computed(() => {
  const index = ["all", "unread", "read"].indexOf(notificationFilter.value);
  return index < 0 ? 0 : index;
});
const activeTabIndex = computed(() => Math.max(0, tabs.findIndex((item) => item.value === activeTab.value)));

const loginShaking = ref(false);
let loginShakeTimer = null;
function triggerLoginShake() {
  safeVibrate();
  loginShaking.value = false;
  setTimeout(() => { loginShaking.value = true; }, 20);
  clearTimeout(loginShakeTimer);
  loginShakeTimer = setTimeout(() => { loginShaking.value = false; }, 520);
  if (loginShakeTimer && typeof loginShakeTimer.unref === "function") loginShakeTimer.unref();
}

let noticeToastTimer = null;
watch(notice, (value) => {
  clearTimeout(noticeToastTimer);
  noticeToastTimer = null;
  if (value) {
    noticeToastTimer = setTimeout(() => {
      if (notice.value === value) notice.value = "";
    }, 2400);
    if (noticeToastTimer && typeof noticeToastTimer.unref === "function") noticeToastTimer.unref();
  }
});

let jellyCleanup = null;
onMounted(() => {
  jellyCleanup = installTouchJelly();
  void checkCurrentSession();
});
onUnmounted(() => {
  if (typeof jellyCleanup === "function") jellyCleanup();
  jellyCleanup = null;
  clearTimeout(noticeToastTimer);
  clearTimeout(loginShakeTimer);
});
</script>

<template>
  <view class="mobile-page">
    <view class="aurora-bg" aria-hidden="true"></view>

    <!-- 登录页 · 原型液态玻璃居中卡片 -->
    <view v-if="!isAuthenticated" class="login-view">
      <view class="login-box" :class="{ 'login-shaking': loginShaking }">
        <image class="logo-img" src="/static/taskflow-logo.jpg" mode="aspectFill" aria-label="TaskFlow" />
        <text class="login-title">TaskFlow</text>
        <text class="login-sub">轻量团队任务协作 · 让每个任务都有着落</text>
        <input
          v-model="username"
          class="input text-input"
          type="text"
          autocomplete="username"
          placeholder="用户名"
          confirm-type="next"
        />
        <input
          v-model="password"
          class="input text-input"
          type="text"
          password
          autocomplete="current-password"
          placeholder="密码"
          confirm-type="done"
          @confirm="submitLogin"
        />
        <button class="btn-primary primary-button" :disabled="busy || checking" @tap="submitLogin">
          {{ busy ? "登录中…" : "登 录" }}
        </button>
        <view v-if="errorMessage" class="login-feedback" role="alert">{{ errorMessage }}</view>
      </view>

      <view class="glass-card connection-panel">
        <view class="connection-heading">
          <view class="connection-title-row">
            <view class="m-ico m-ico-blue" aria-hidden="true">
              <image class="m-ico-img" src="/static/icons/link-white.svg" mode="aspectFit" />
            </view>
            <text class="connection-title">电脑端地址</text>
          </view>
          <text class="connection-help">填写电脑局域网 IP 与端口（如 http://192.168.1.20:8080）</text>
        </view>
        <input
          v-model="backendDraft"
          :disabled="checking || busy"
          class="input address-input"
          type="url"
          placeholder="http://192.168.1.20:8080"
          confirm-type="done"
        />
        <button class="btn-outline scan-btn" :disabled="checking || busy" @tap="scanBackendQr">
          扫码填写地址
        </button>
        <button class="btn-outline" :disabled="checking || busy" @tap="saveAndCheckBackend">
          {{ checking ? "正在检查…" : "保存并检查连接" }}
        </button>
        <text v-if="healthMessage" class="health-message">{{ healthMessage }}</text>
      </view>
    </view>

    <!-- 已登录工作区 -->
    <view v-else class="workspace-view" @touchstart="pageTouchStart" @touchmove="pageTouchMove" @touchend="pageTouchEnd">
      <view v-if="errorMessage" class="feedback feedback-error" role="alert">{{ errorMessage }}</view>

      <!-- 通知页（原型 .seg 胶囊分段 + 玻璃通知卡） -->
      <view v-if="activeTab === 'notifications' && notificationVisible" class="content-section tab-page" :style="{ '--tab-dir': tabDir }">
        <view class="big-title-row">
          <text class="big-title">通知</text>
          <button
            class="text-action"
            :disabled="notificationMutationBusy || notificationUnreadCount === 0"
            @tap="markAllNotificationRead"
          >
            全部已读
          </button>
        </view>
        <view class="seg notification-filters" role="tablist" aria-label="通知筛选">
          <view class="seg-pill" :style="{ transform: `translateX(${notificationFilterIndex * 100}%)` }"></view>
          <button
            v-for="filter in [{ value: 'all', label: '全部' }, { value: 'unread', label: notificationUnreadCount > 0 ? `未读 ${notificationUnreadCount}` : '未读' }, { value: 'read', label: '已读' }]"
            :key="filter.value"
            class="filter-button"
            :class="{ selected: notificationFilter === filter.value }"
            @tap="changeNotificationFilter(filter.value)"
          >
            {{ filter.label }}
          </button>
        </view>

        <view v-if="notificationLoading" class="notif-skeleton-list" aria-label="正在加载通知">
          <view v-for="n in 3" :key="n" class="glass-card notif-item sk-notif-card">
            <view class="sk-circle sk-shimmer"></view>
            <view class="sk-col">
              <view class="sk-bar sk-w-80 sk-shimmer"></view>
              <view class="sk-bar sk-w-45 sk-shimmer"></view>
            </view>
          </view>
        </view>
        <view v-else-if="notificationError" class="glass-card state-card" role="alert">
          <text class="state-copy">{{ notificationError }}</text>
          <button class="btn-outline btn-inline" @tap="loadNotifications(notificationPage)">重试</button>
        </view>
        <view v-else-if="notifications.length === 0" class="glass-card state-card">暂无通知</view>
        <view v-else class="notification-list">
          <view
            v-for="notification in notifications"
            :key="notification.id"
            class="glass-card notif-item notification-item"
            :class="{ unread: !notification.isRead }"
          >
            <view class="notif-main">
              <text class="avatar" :class="avatarClass(notification.actorId || notification.id)">
                {{ avatarText(notification.actorNickname || notification.content) }}
              </text>
              <view class="n-body">
                <text class="notification-text">{{ notification.content }}</text>
                <view class="n-foot">
                  <text class="n-time">{{ String(notification.createdAt || '').replace('T', ' ').slice(0, 16) }}</text>
                  <text v-if="!notification.isRead" class="n-dot"></text>
                </view>
              </view>
            </view>
            <view class="notification-actions">
              <button
                v-if="!notification.isRead"
                class="mini-btn"
                :disabled="notificationMutationBusy"
                @tap="markOneNotification(notification)"
              >
                标为已读
              </button>
              <button
                class="mini-btn mini-btn-primary"
                :disabled="notificationMutationBusy"
                @tap="openNotificationTarget(notification)"
              >
                {{ notification.taskId ? '打开任务 ›' : '打开项目 ›' }}
              </button>
            </view>
          </view>
        </view>

        <view v-if="notificationTotal > notificationPageSize" class="pager-bar">
          <button
            class="mini-btn"
            :disabled="notificationLoading || notificationPage <= 1"
            @tap="loadNotifications(notificationPage - 1)"
          >
            上一页
          </button>
          <text class="pager-label">第 {{ notificationPage }} / {{ Math.ceil(notificationTotal / notificationPageSize) }} 页</text>
          <button
            class="mini-btn"
            :disabled="notificationLoading || notificationPage >= Math.ceil(notificationTotal / notificationPageSize)"
            @tap="loadNotifications(notificationPage + 1)"
          >
            下一页
          </button>
        </view>
      </view>

      <view v-else class="tab-page" :key="tabAnimKey" :style="{ '--tab-dir': tabDir }">
        <!-- 我的任务 -->
        <view v-if="activeTab === 'tasks'" class="content-section">
          <view class="big-title-row">
            <text class="big-title">我的任务</text>
            <button class="text-action" :disabled="tasksLoading" @tap="retryCurrentTab">
              {{ tasksLoading ? "刷新中" : "刷新" }}
            </button>
          </view>

          <view class="seg task-filter-seg" role="tablist" aria-label="任务筛选">
            <view class="seg-pill" :style="{ transform: `translateX(${taskFilterIndex * 100}%)` }"></view>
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
          <text class="swipe-hint top-hint">空白处左右划切页 · 点卡片查看任务详情</text>

          <view v-if="tasksLoading" class="task-skeleton-list" aria-label="正在加载任务">
            <view v-for="n in 3" :key="n" class="glass-card sk-task-card">
              <view class="sk-bar sk-w-65 sk-shimmer"></view>
              <view class="sk-row-meta">
                <view class="sk-bar sk-pill sk-w-30 sk-shimmer"></view>
                <view class="sk-bar sk-pill sk-w-20 sk-shimmer"></view>
              </view>
            </view>
          </view>
          <view v-else-if="tasksError" class="glass-card state-card" role="alert">
            <text class="state-title">暂时无法加载任务</text>
            <text class="state-copy">{{ tasksError }}</text>
            <button class="btn-outline btn-inline" @tap="retryCurrentTab">重试</button>
          </view>
          <view v-else-if="myTasks.length === 0" class="glass-card state-card">
            <text class="state-title">暂无分配给你的任务</text>
            <text class="state-copy">在电脑端或项目看板中创建任务并指派给自己后，这里会实时出现。</text>
          </view>
          <view v-else-if="!filteredTasks.length" class="glass-card state-card compact-state">
            <text class="state-title">当前筛选条件下没有任务</text>
          </view>
          <view v-else class="task-list" :key="taskFilter">
            <view v-for="group in groupedTasks" :key="group.key" class="task-group" :class="`g-${group.key}`">
              <view class="group-head">
                <text class="g-dot"></text>
                <text class="group-title">{{ group.title }}</text>
                <text class="group-count">{{ group.items.length }}</text>
              </view>
              <view
                v-for="task in group.items"
                :key="`${task.projectId}-${task.id}`"
                class="m-task task-card"
                @tap="openMyTaskCard(task)"
              >
                <view class="t-top">
                  <text class="t-title">{{ task.title }}</text>
                  <text class="prio" :class="priorityTone(task.priority)">
                    <text class="p-dot"></text>{{ priorityShort(task.priority) }}
                  </text>
                </view>
                <view class="t-meta">
                  <view class="proj-chip">
                    <text class="chip-dot" :style="{ backgroundColor: projectColor(task.projectId) }"></text>
                    <text class="chip-text">{{ task.projectName }}</text>
                  </view>
                  <text class="due-text" :class="dueInfo(task).cls">{{ dueInfo(task).text }}</text>
                  <text class="status-pill" :class="statusPill(task.status).cls">{{ statusPill(task.status).text }}</text>
                </view>
              </view>
            </view>
            <text class="swipe-hint bottom-hint">共 {{ filteredTasks.length }} 项分配给我的未完成任务 · 与电脑端实时同步</text>
          </view>
        </view>

        <!-- 项目列表 -->
        <view v-else-if="activeTab === 'projects' && !boardPushed" class="content-section">
          <view class="big-title-row">
            <text class="big-title">项目</text>
            <button class="text-action" @tap="retryCurrentTab">刷新</button>
          </view>
          <view class="project-filter seg" role="tablist" aria-label="项目状态">
            <view class="seg-pill seg-pill-half" :style="{ transform: `translateX(${projectFilterIndex * 100}%)` }"></view>
            <button
              class="project-filter-btn"
              :class="{ selected: projectFilter === 'ACTIVE' }"
              role="tab"
              :aria-selected="projectFilter === 'ACTIVE'"
              @tap="projectFilter = 'ACTIVE'"
            >进行中</button>
            <button
              class="project-filter-btn"
              :class="{ selected: projectFilter === 'ARCHIVED' }"
              role="tab"
              :aria-selected="projectFilter === 'ARCHIVED'"
              @tap="projectFilter = 'ARCHIVED'"
            >已归档</button>
          </view>

          <view v-if="projectsError" class="glass-card state-card" role="alert">
            <text class="state-title">暂时无法加载项目</text>
            <text class="state-copy">{{ projectsError }}</text>
            <button class="btn-outline btn-inline" @tap="retryCurrentTab">重试</button>
          </view>
          <view v-else-if="!visibleProjects.length" class="glass-card state-card">
            <text class="state-title">{{ projectFilter === "ACTIVE" ? "暂无进行中的项目" : "暂无已归档项目" }}</text>
          </view>
          <view v-else class="project-list" :key="projectFilter">
            <view
              v-for="project in visibleProjects"
              :key="project.id"
              class="glass-card proj-card project-card"
              @tap="openProjectBoard(project)"
            >
              <view class="p-head">
                <text class="p-color-dot" :style="{ backgroundColor: project.color || '#007AFF' }"></text>
                <text class="p-name">{{ project.name }}</text>
                <text class="chev">›</text>
              </view>
              <text class="p-desc">{{ project.description ? `${project.description} · ` : '' }}负责人：{{ project.owner?.nickname || project.owner?.username || '未设置' }}</text>
              <view class="p-members">
                <view class="avatar-stack">
                  <text class="avatar" :class="avatarClass(project.owner?.id || project.id)">
                    {{ avatarText(project.owner?.nickname || project.owner?.username || project.name) }}
                  </text>
                </view>
                <text class="member-count">{{ project.memberCount }} 位成员</text>
                <text v-if="project.status === 'ARCHIVED'" class="tag tag-info">已归档</text>
              </view>
              <view class="p-foot">
                <text class="p-foot-left">{{ project.status === 'ARCHIVED' ? '项目已归档' : '项目进行中' }} · 点击查看项目看板</text>
                <text class="tag tag-warning">我的未完成 {{ myProjectOpenCount(project.id) }}</text>
              </view>
            </view>
          </view>
          <text class="swipe-hint bottom-hint">移动端仅查看成员 · 创建项目 / 成员管理请用网页端</text>
        </view>

        <!-- 项目看板（推入视图：原型玻璃导航条 + 胶囊滑块 + 玻璃看板卡） -->
        <view v-else-if="activeTab === 'projects' && boardPushed" class="content-section board-view">
          <view class="board-navbar">
            <button class="nav-back" @tap="popProjectBoard">
              <text class="nav-back-icon">‹</text><text>项目</text>
            </button>
            <text class="nav-title">{{ selectedProject?.name || "项目看板" }}</text>
            <button class="nav-act" :disabled="boardLoading" @tap="retryCurrentTab">
              {{ boardLoading ? "刷新中" : "刷新" }}
            </button>
          </view>

          <view class="board-body">
            <view v-if="boardLoading && !board" class="board-skeleton-list" aria-label="正在加载看板">
              <view v-for="n in 3" :key="n" class="glass-card sk-task-card">
                <view class="sk-row-meta sk-top-row">
                  <view class="sk-bar sk-pill sk-w-20 sk-shimmer"></view>
                  <view class="sk-bar sk-pill sk-w-16 sk-shimmer"></view>
                </view>
                <view class="sk-bar sk-w-90 sk-shimmer"></view>
                <view class="sk-bar sk-w-50 sk-shimmer"></view>
              </view>
            </view>
            <view v-else-if="boardError || projectsError" class="glass-card state-card" role="alert">
              <text class="state-title">暂时无法加载看板</text>
              <text class="state-copy">{{ boardError || projectsError }}</text>
              <button class="btn-outline btn-inline" @tap="retryCurrentTab">重试</button>
            </view>
            <view v-else class="board-pushed">
              <view class="board-seg" role="tablist" aria-label="看板列">
                <view class="board-seg-pill" :style="{ transform: `translateX(${segIndex * 100}%)` }"></view>
                <button
                  v-for="seg in boardSegs"
                  :key="seg.value"
                  class="board-seg-btn"
                  :class="{ on: curCol === seg.value }"
                  role="tab"
                  :aria-selected="curCol === seg.value"
                  @tap="switchCol(seg.value)"
                >
                  {{ seg.label === '待处理' ? '待办' : seg.label }}<text class="seg-n">{{ colCount(seg.value) }}</text>
                </button>
              </view>
              <text class="swipe-hint top-hint">卡片左滑推进 · 右滑回退 · 点卡片看详情</text>

              <view v-if="activeColumn && activeColumn.tasks.length" class="board-anim" :key="curCol" :style="{ '--col-dir': colDir }">
                <view v-for="(task, taskIdx) in activeColumn.tasks" :key="task.id" class="swipe-wrap" :style="{ '--i': taskIdx }">
                  <view class="swipe-action prev" :style="{ opacity: swipeId === task.id && swipeDx > 8 ? 1 : 0 }">← 回退</view>
                  <view class="swipe-action next" :style="{ opacity: swipeId === task.id && swipeDx < -8 ? 1 : 0 }">推进 →</view>
                  <view
                    class="kcard board-task"
                    :class="{ 'kcard-done': task.status === 'DONE' }"
                    :style="{ transform: swipeId === task.id ? `translateX(${swipeDx}px)` : '', transition: swipeId === task.id ? 'none' : '' }"
                    @touchstart="swipeStart(task, $event)"
                    @touchmove="swipeMove($event)"
                    @touchend="swipeEnd(task)"
                    @tap="openBoardCard(task)"
                  >
                    <view class="k-tags">
                      <text class="tag" :class="boardTag(task).cls">{{ boardTag(task).text }}</text>
                      <text class="prio" :class="priorityTone(task.priority)">
                        <text class="p-dot"></text>{{ priorityShort(task.priority) }}
                      </text>
                    </view>
                    <text class="k-title">{{ task.title }}</text>
                    <view class="k-meta">
                      <text class="due-text" :class="dueInfo(task).cls">{{ dueInfo(task).text }}</text>
                      <view v-if="task.assignees?.length" class="avatar-stack">
                        <text
                          v-for="assignee in task.assignees.slice(0, 3)"
                          :key="assignee.userId"
                          class="avatar"
                          :class="avatarClass(assignee.userId)"
                        >{{ avatarText(assignee.nickname || assignee.username) }}</text>
                      </view>
                      <text v-else class="unassigned-tag tag tag-info">待指派</text>
                    </view>
                  </view>
                </view>
              </view>
              <view v-else class="glass-card column-empty">该列暂无任务</view>
              <view class="board-bottom-space"></view>
            </view>
          </view>

          <view class="quick-add">
            <input
              v-model="quickDraft"
              class="quick-input"
              placeholder="快速添加任务，负责人默认自己"
              confirm-type="send"
              :disabled="quickBusy"
              @confirm="submitQuickAdd"
            />
            <button class="quick-plus" :disabled="quickBusy" @tap="submitQuickAdd">＋</button>
          </view>
          <view v-if="boardUndo" class="m-undo">
            已移到「{{ boardUndo.label }}」
            <text class="m-undo-link" @tap="undoBoardMove">撤销</text>
          </view>
        </view>

        <!-- 我的（原型 .profile-head + .menu-group + danger 行） -->
        <view v-else-if="activeTab === 'profile'" class="content-section profile-view">
          <view class="big-title-row">
            <text class="big-title">我的</text>
          </view>

          <view class="glass-card profile-head">
            <text class="avatar avatar-lg" :class="avatarClass(user?.id || user?.username)">
              {{ avatarText(user?.nickname || user?.username) }}
            </text>
            <view class="p-info">
              <text class="p-name">{{ user?.nickname || user?.username }}</text>
              <text class="p-sub">@{{ user?.username }}</text>
            </view>
            <view class="rt-pill" :class="{ 'rt-online': realtimeState === 'connected' }">
              <text class="rt-dot"></text>
              <text class="rt-text">{{ realtimeLabels[realtimeState] || "离线" }}</text>
            </view>
          </view>

          <view class="glass-card connection-panel">
            <view class="connection-heading">
              <view class="connection-title-row">
                <view class="m-ico m-ico-orange" aria-hidden="true">
                  <image class="m-ico-img" src="/static/icons/link-white.svg" mode="aspectFit" />
                </view>
                <text class="connection-title">电脑端地址</text>
              </view>
              <text class="connection-help">真机填写电脑局域网 IP；地址只保存在本机</text>
            </view>
            <input
              v-model="backendDraft"
              :disabled="checking || busy"
              class="input address-input"
              type="url"
              placeholder="http://192.168.1.20:8080"
              confirm-type="done"
            />
            <button class="btn-outline scan-btn" :disabled="checking || busy" @tap="scanBackendQr">
              扫码填写地址
            </button>
            <button class="btn-primary" :disabled="checking || busy" @tap="saveAndCheckBackend">
              {{ checking ? "正在检查…" : "保存并检查连接" }}
            </button>
            <text v-if="healthMessage" class="health-message">{{ healthMessage }}</text>
          </view>

          <view class="glass-card menu-group">
            <view class="menu-row">
              <view class="m-ico m-ico-blue"><image class="m-ico-img" src="/static/icons/user-white.svg" mode="aspectFit" /></view>
              <text class="m-label">当前账号</text>
              <text class="m-val">@{{ user?.username }}</text>
              <text class="chev">›</text>
            </view>
            <view class="menu-row">
              <view class="m-ico m-ico-green"><image class="m-ico-img" src="/static/icons/bolt-white.svg" mode="aspectFit" /></view>
              <text class="m-label">实时同步</text>
              <text class="m-val">{{ realtimeLabels[realtimeState] || "离线" }}</text>
              <text class="chev">›</text>
            </view>
            <view class="menu-row">
              <view class="m-ico m-ico-purple"><image class="m-ico-img" src="/static/icons/globe-white.svg" mode="aspectFit" /></view>
              <text class="m-label">当前服务</text>
              <text class="m-val m-val-url">{{ backendUrl || "尚未设置" }}</text>
            </view>
          </view>

          <view class="glass-card menu-group">
            <button class="menu-row danger logout-action" :disabled="busy || checking" @tap="submitLogout">
              {{ busy ? "退出中…" : "退出登录" }}
            </button>
          </view>
          <text class="ver">TaskFlow v0.1 · uni-app 液态玻璃移动端</text>
        </view>
      </view>

      <view v-if="!boardPushed" class="tabbar" role="tablist" aria-label="主导航">
        <view class="tabbar-glider" :style="{ transform: `translateX(${activeTabIndex * 100}%)` }"></view>
        <button
          v-for="tab in tabs"
          :key="tab.value"
          class="tabbar-item"
          :class="{ selected: activeTab === tab.value }"
          role="tab"
          :aria-selected="activeTab === tab.value"
          @tap="selectTab(tab.value)"
        >
          <image
            class="tabbar-icon"
            :src="activeTab === tab.value ? tab.iconActive : tab.icon"
            mode="aspectFit"
            aria-hidden="true"
          />
          <text class="tabbar-label">{{ tab.label }}</text>
          <text v-if="tab.value === 'notifications' && notificationUnreadCount > 0" :key="notificationUnreadCount" class="tabbar-badge">
            {{ notificationUnreadCount > 99 ? "99+" : notificationUnreadCount }}
          </text>
        </button>
      </view>
    </view>

    <!-- 悬浮玻璃 Toast（不挤占页面布局，2.4s 自动消散） -->
    <view v-if="notice" :key="notice" class="m-notice-toast" role="status">{{ notice }}</view>
  </view>
</template>

<style lang="scss">
/* ===== Liquid Glass 设计令牌 · 与网页端 v21 / 移动端原型同源 ===== */
page {
  min-height: 100%;
  background: #F6F7F9;
  color: #1D1D1F;
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", "PingFang SC", "Noto Sans SC", "Microsoft YaHei", sans-serif;
  -webkit-font-smoothing: antialiased;
}

.mobile-page {
  --primary: #007AFF;
  --primary-light: rgba(0, 122, 255, .12);
  --success: #34C759;
  --warning: #FF9500;
  --danger: #FF3B30;
  --info: #8E8E93;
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
  min-height: 100vh;
  padding-top: max(var(--status-bar-height, 0px), env(safe-area-inset-top, 0px));
  background: transparent;
  color: var(--text-main);
  font-size: 14px;
  overflow-x: hidden;
  box-sizing: border-box;
}

/* 定稿「纯净柔光白」固定背景层（原生竖屏白图，固定视口不随滚动拉伸） */
.aurora-bg {
  position: fixed;
  inset: 0;
  z-index: -1;
  pointer-events: none;
  background: #F6F7F9 url("/static/bg/white-soft-mobile.jpg") no-repeat center center;
  background-size: cover;
}
@keyframes tf-drift {
  0% { transform: translate(0, 0) scale(1); }
  50% { transform: translate(2.5%, -2%) scale(1.05); }
  100% { transform: translate(-2%, 2.5%) scale(1.02); }
}
@media (prefers-reduced-motion: reduce) {
  .aurora-bg { animation: none; }
}

/* 基础重置：彻底清除 uni-button 默认 200% 伪元素描边与默认背景 */
.mobile-page button,
.mobile-page uni-button {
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
.mobile-page button::after,
.mobile-page uni-button::after {
  border: 0 !important;
  content: none !important;
}
.mobile-page button[disabled],
.mobile-page uni-button[disabled] {
  opacity: .45;
}

.login-view,
.workspace-view {
  position: relative;
  z-index: 1;
}
.workspace-view {
  max-width: 760px;
  margin: 0 auto;
  padding: 18px 16px 118px;
  box-sizing: border-box;
}

/* 玻璃卡片通用 */
.glass-card {
  background: var(--glass);
  backdrop-filter: var(--blur);
  -webkit-backdrop-filter: var(--blur);
  border: 1px solid var(--glass-border);
  border-radius: 16px;
  box-shadow: var(--shadow);
}

/* 30px 大标题 */
.big-title-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin: 6px 2px 14px;
}
.big-title {
  font-size: 30px;
  line-height: 1.2;
  font-weight: 700;
  letter-spacing: -.5px;
  color: var(--text-main);
}
.text-action {
  color: var(--primary) !important;
  font-size: 14px !important;
  font-weight: 500;
  padding: 6px 4px 6px 12px !important;
  min-height: 30px;
}
.chev {
  color: var(--text-placeholder);
  font-size: 16px;
  line-height: 1;
  flex: none;
}

/* 胶囊分段器 .seg（共享白色胶囊滑块平滑跟随） */
.seg {
  position: relative;
  display: flex;
  align-items: center;
  background: rgba(118, 118, 128, .12);
  border: 1px solid rgba(255, 255, 255, .5);
  border-radius: 999px;
  padding: 3px;
  margin-bottom: 10px;
  box-sizing: border-box;
}
.seg-pill {
  position: absolute;
  top: 3px;
  bottom: 3px;
  left: 3px;
  width: calc((100% - 6px) / 3);
  border-radius: 999px;
  background: #fff;
  box-shadow: 0 2px 8px rgba(29, 29, 31, .12), inset 0 1px 0 rgba(255, 255, 255, .95);
  z-index: 0;
  transition: transform .28s cubic-bezier(.22, 1.18, .36, 1);
  will-change: transform;
  pointer-events: none;
}
.seg-pill-half {
  width: calc((100% - 6px) / 2);
}
.seg .filter-button,
.seg .project-filter-btn {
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
.seg .filter-button.selected,
.seg .project-filter-btn.selected {
  background: transparent !important;
  color: var(--text-main) !important;
  font-weight: 600 !important;
  box-shadow: none !important;
}
.seg .filter-button:active,
.seg .project-filter-btn:active {
  opacity: .72;
}

.swipe-hint {
  display: block;
  font-size: 11px;
  color: var(--text-placeholder);
  text-align: center;
  line-height: 1.5;
}
.top-hint { padding: 6px 0 10px; }
.bottom-hint { padding: 12px 0 4px; }

/* 标签 .tag */
.tag {
  display: inline-flex;
  align-items: center;
  font-size: 11px;
  font-weight: 500;
  line-height: 1;
  padding: 5px 9px;
  border-radius: 999px;
  background: rgba(0, 122, 255, .12);
  color: #007AFF;
  border: 1px solid rgba(255, 255, 255, .5);
  white-space: nowrap;
  box-sizing: border-box;
}
.tag-success { background: rgba(52, 199, 89, .14) !important; color: #28A745 !important; }
.tag-warning { background: rgba(255, 149, 0, .15) !important; color: #E68600 !important; }
.tag-danger { background: rgba(255, 59, 48, .13) !important; color: #FF3B30 !important; }
.tag-info { background: rgba(142, 142, 147, .15) !important; color: #6E6E73 !important; }

/* 渐变圆形头像 */
.avatar {
  display: inline-flex !important;
  align-items: center;
  justify-content: center;
  width: 26px;
  height: 26px;
  border-radius: 50%;
  color: #fff !important;
  font-size: 12px !important;
  font-weight: 500;
  flex: none;
  line-height: 1;
  box-shadow: inset 0 1px 0 rgba(255, 255, 255, .35), 0 2px 6px rgba(31, 38, 61, .15);
  box-sizing: border-box;
}
.avatar-lg { width: 64px; height: 64px; font-size: 26px !important; }
.av-blue { background: linear-gradient(160deg, #0A84FF, #007AFF); }
.av-green { background: linear-gradient(160deg, #30D158, #34C759); }
.av-orange { background: linear-gradient(160deg, #FF9F0A, #FF9500); }
.av-purple { background: linear-gradient(160deg, #BF5AF2, #AF52DE); }
.av-cyan { background: linear-gradient(160deg, #64D2FF, #32ADE6); }
.avatar-stack { display: inline-flex; align-items: center; flex: none; }
.avatar-stack .avatar { border: 2px solid rgba(255, 255, 255, .92); margin-left: -8px; }
.avatar-stack .avatar:first-child { margin-left: 0; }

/* 优先级 */
.prio {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-size: 11.5px !important;
  font-weight: 600;
  line-height: 1.2;
  flex: none;
  white-space: nowrap;
}
.p-dot {
  display: inline-block;
  width: 10px;
  height: 10px;
  border-radius: 50%;
  background: currentColor;
  box-shadow: inset 0 1px 2px rgba(255, 255, 255, .35);
}
.prio-urgent { color: #FF3B30 !important; }
.prio-high { color: #FF3B30 !important; }
.prio-mid { color: #FF9500 !important; }
.prio-low { color: #8E8E93 !important; }

/* 按钮 */
.btn-primary,
.mobile-page .btn-primary {
  display: flex;
  align-items: center;
  justify-content: center;
  width: 100%;
  padding: 13px 18px !important;
  border-radius: 999px;
  background: linear-gradient(180deg, #0A84FF, #007AFF) !important;
  color: #fff !important;
  font-size: 16px !important;
  font-weight: 600;
  letter-spacing: 1px;
  box-shadow: 0 6px 18px rgba(0, 122, 255, .35), inset 0 1px 0 rgba(255, 255, 255, .4);
  transition: transform .2s var(--ease), opacity .2s;
}
.mobile-page .btn-primary:active { transform: scale(.98); }
.mobile-page .btn-primary[disabled] {
  background: linear-gradient(180deg, #5EB0FF, #4A9EFF) !important;
  opacity: .7;
  color: #fff !important;
}
.btn-outline {
  display: flex;
  align-items: center;
  justify-content: center;
  width: 100%;
  padding: 10px 16px !important;
  border-radius: 999px !important;
  background: rgba(255, 255, 255, .65) !important;
  border: 1px solid rgba(0, 122, 255, .28) !important;
  color: var(--primary) !important;
  font-size: 13px !important;
  font-weight: 600;
}
.btn-inline { width: auto; display: inline-flex; padding: 8px 22px !important; margin-top: 6px; }

/* 输入框 */
.input {
  width: 100%;
  border: 1px solid var(--border) !important;
  border-radius: 12px;
  padding: 12px 14px !important;
  background: rgba(255, 255, 255, .68) !important;
  font-size: 15px !important;
  color: var(--text-main) !important;
  box-sizing: border-box;
  min-height: 46px;
  line-height: 1.35;
  text-align: left !important;
  box-shadow: inset 0 1px 0 rgba(255, 255, 255, .6);
}
.mobile-page input.input { height: 46px; }

/* 登录页 */
.login-view {
  max-width: 440px;
  margin: 0 auto;
  padding: 11vh 24px 48px;
  box-sizing: border-box;
}
.login-box { text-align: center; margin-bottom: 24px; }
.logo-img {
  width: 64px;
  height: 64px;
  border-radius: 17px;
  margin: 0 auto 14px;
  display: block;
  border: 1px solid rgba(255, 255, 255, .8);
  box-shadow: 0 10px 26px rgba(31, 38, 61, .18), inset 0 1px 0 rgba(255, 255, 255, .9);
}
.login-title {
  display: block;
  font-size: 28px;
  font-weight: 700;
  letter-spacing: -.5px;
  color: var(--text-main);
}
.login-sub {
  display: block;
  font-size: 13px;
  color: var(--text-secondary);
  margin: 8px 0 28px;
}
.login-box .text-input { margin-bottom: 13px; }
.login-feedback {
  margin-top: 14px;
  font-size: 12.5px;
  color: #FF3B30;
  background: rgba(255, 59, 48, .1);
  border-radius: 12px;
  padding: 9px 12px;
  line-height: 1.5;
}

/* 连接面板（玻璃卡 + 彩色图标徽章，绝无大胶囊灰壳） */
.connection-panel {
  padding: 16px 17px;
  margin-bottom: 14px;
}
.connection-heading { margin-bottom: 12px; }
.connection-title-row { display: flex; align-items: center; gap: 10px; }
.connection-title { font-size: 15px; font-weight: 600; color: var(--text-main); }
.connection-help {
  display: block;
  margin-top: 7px;
  font-size: 12px;
  color: var(--text-secondary);
  line-height: 1.45;
}
.address-input { margin-bottom: 12px !important; font-size: 14px !important; }
.scan-btn { margin-bottom: 10px; }
.health-message {
  display: block;
  margin-top: 10px;
  font-size: 12px;
  color: var(--text-secondary);
  text-align: center;
  line-height: 1.45;
}

.m-ico {
  width: 28px;
  height: 28px;
  border-radius: 8px;
  display: flex;
  align-items: center;
  justify-content: center;
  flex: none;
  color: #fff;
  box-shadow: inset 0 1px 0 rgba(255, 255, 255, .3), 0 2px 6px rgba(31, 38, 61, .12);
}
.m-ico-img { width: 16px; height: 16px; }
.m-ico-blue { background: linear-gradient(160deg, #0A84FF, #007AFF); }
.m-ico-green { background: linear-gradient(160deg, #30D158, #34C759); }
.m-ico-orange { background: linear-gradient(160deg, #FF9F0A, #FF9500); }
.m-ico-purple { background: linear-gradient(160deg, #BF5AF2, #AF52DE); }
.m-emoji { font-size: 14px; line-height: 1; }

/* 我的任务 */
.task-group { margin-bottom: 6px; }
.group-head {
  display: flex;
  align-items: center;
  gap: 8px;
  font-size: 13px;
  font-weight: 700;
  padding: 12px 4px 8px;
  color: var(--text-main);
}
.g-dot { width: 9px; height: 9px; border-radius: 50%; background: #007AFF; flex: none; }
.g-overdue .group-head { color: #FF3B30; }
.g-overdue .g-dot { background: #FF3B30; }
.g-today .group-head { color: #FF9500; }
.g-today .g-dot { background: #FF9500; }
.g-week .g-dot { background: #007AFF; }
.g-later .g-dot { background: #8E8E93; }
.group-title { font-size: 13px; font-weight: 700; }
.group-count {
  font-size: 11px;
  font-weight: 500;
  color: var(--text-secondary);
  background: rgba(255, 255, 255, .62);
  border-radius: 999px;
  padding: 2px 8px;
  line-height: 1.3;
  border: 1px solid rgba(255, 255, 255, .5);
}

.m-task {
  position: relative;
  display: flex;
  flex-direction: column;
  gap: 9px;
  padding: 14px 15px;
  margin-bottom: 12px;
  border-radius: 16px;
  background: var(--glass-strong);
  backdrop-filter: var(--blur);
  -webkit-backdrop-filter: var(--blur);
  border: 1px solid var(--glass-border);
  box-shadow: 0 4px 18px rgba(31, 38, 61, .07), inset 0 1px 0 rgba(255, 255, 255, .88);
  box-sizing: border-box;
  cursor: pointer;
  transition: transform .18s var(--ease), box-shadow .18s var(--ease);
}
.m-task:active { transform: scale(.985); }
.t-top { display: flex; align-items: center; gap: 10px; }
.t-title {
  font-size: 15.5px;
  font-weight: 600;
  flex: 1;
  min-width: 0;
  line-height: 1.38;
  letter-spacing: -.1px;
  color: var(--text-main);
  word-break: break-word;
}
.t-meta {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 6px 10px;
  font-size: 11.5px;
  color: var(--text-secondary);
}
.proj-chip {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-size: 11px;
  font-weight: 500;
  color: var(--text-regular);
  background: rgba(255, 255, 255, .68);
  border: 1px solid rgba(255, 255, 255, .75);
  border-radius: 999px;
  padding: 4px 9px;
  max-width: 52%;
  box-sizing: border-box;
}
.chip-dot { width: 7px; height: 7px; border-radius: 50%; flex: none; display: inline-block; }
.chip-text {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  font-size: 11px;
}
.due-text { font-size: 11.5px; color: var(--text-regular); white-space: nowrap; }
.due-over { color: #FF3B30 !important; font-weight: 600; }
.due-soon { color: #FF9500 !important; font-weight: 600; }
.due-none { color: var(--text-placeholder) !important; }
.status-pill {
  margin-left: auto;
  font-size: 10.5px !important;
  font-weight: 600;
  border-radius: 999px;
  padding: 4px 9px;
  flex: none;
  line-height: 1.2;
}
.sp-todo { background: rgba(142, 142, 147, .15); color: #6E6E73 !important; }
.sp-doing { background: rgba(0, 122, 255, .13); color: #007AFF !important; }
.sp-done { background: rgba(52, 199, 89, .15); color: #28A745 !important; }

/* 项目卡 */
.proj-card {
  padding: 17px;
  margin-bottom: 12px;
  cursor: pointer;
  transition: transform .2s var(--ease);
}
.proj-card:active { transform: scale(.985); }
.p-head { display: flex; align-items: center; gap: 9px; margin-bottom: 6px; }
.p-color-dot { width: 10px; height: 10px; border-radius: 50%; flex: none; }
.p-name { font-size: 16.5px; font-weight: 700; color: var(--text-main); flex: 1; min-width: 0; }
.p-desc {
  display: block;
  font-size: 12.5px;
  color: var(--text-secondary);
  line-height: 1.5;
  margin-bottom: 12px;
  word-break: break-word;
}
.p-members { display: flex; align-items: center; gap: 8px; margin-bottom: 12px; }
.member-count { font-size: 12px; color: var(--text-secondary); }
.p-members .tag { margin-left: auto; }
.p-foot {
  display: flex;
  justify-content: space-between;
  align-items: center;
  gap: 8px;
  padding-top: 11px;
  border-top: 1px solid rgba(0, 0, 0, .045);
}
.p-foot-left { font-size: 11.5px; color: var(--text-secondary); }

/* 看板推入页 */
.board-view { position: relative; }
.board-navbar {
  position: sticky;
  top: 0;
  z-index: 80;
  display: flex;
  align-items: center;
  justify-content: space-between;
  height: 50px;
  margin: -18px -16px 14px;
  padding: 0 12px;
  background: var(--glass);
  backdrop-filter: var(--blur);
  -webkit-backdrop-filter: var(--blur);
  border-bottom: 1px solid rgba(0, 0, 0, .05);
  box-sizing: border-box;
}
.nav-back {
  display: flex !important;
  align-items: center;
  gap: 1px;
  color: var(--primary) !important;
  font-size: 16px !important;
  padding: 6px 8px 6px 2px !important;
  min-width: 72px;
  text-align: left !important;
  z-index: 2;
}
.nav-back-icon { font-size: 26px; line-height: 1; margin-top: -2px; font-weight: 400; }
.nav-title {
  position: absolute;
  left: 50%;
  transform: translateX(-50%);
  max-width: 46%;
  font-size: 16px;
  font-weight: 600;
  color: var(--text-main);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  z-index: 1;
}
.nav-act {
  color: var(--primary) !important;
  font-size: 14px !important;
  font-weight: 500;
  padding: 6px 6px !important;
  min-width: 60px;
  text-align: right !important;
  z-index: 2;
}
.board-body { position: relative; }

.board-seg {
  position: relative;
  display: flex;
  background: rgba(118, 118, 128, .13);
  border: 1px solid rgba(255, 255, 255, .4);
  border-radius: 999px;
  padding: 3px;
  margin-bottom: 10px;
  box-sizing: border-box;
}
.board-seg-pill {
  position: absolute;
  top: 3px;
  bottom: 3px;
  left: 3px;
  width: calc((100% - 6px) / 3);
  border-radius: 999px;
  background: #fff;
  box-shadow: 0 2px 8px rgba(0, 0, 0, .14);
  z-index: 0;
  transition: transform .28s cubic-bezier(.22, 1.18, .36, 1);
  will-change: transform;
  pointer-events: none;
}
.board-seg .board-seg-btn {
  position: relative;
  z-index: 1;
  flex: 1;
  padding: 8px 2px !important;
  font-size: 13px !important;
  font-weight: 500;
  color: var(--text-regular) !important;
  border-radius: 999px;
  white-space: nowrap;
  background: transparent !important;
}
.board-seg .board-seg-btn.on { font-weight: 600; color: var(--text-main) !important; }
.seg-n { font-size: 11px !important; color: var(--text-secondary) !important; font-weight: 500; margin-left: 4px; }
.board-seg-btn.on .seg-n { color: var(--primary) !important; }

.swipe-wrap { position: relative; margin-bottom: 12px; border-radius: 14px; }
.swipe-action {
  position: absolute;
  inset: 0;
  display: flex;
  align-items: center;
  padding: 0 20px;
  font-size: 13px;
  font-weight: 600;
  color: #fff;
  border-radius: 14px;
  box-sizing: border-box;
}
.swipe-action.prev { background: linear-gradient(180deg, #30D158, #34C759); justify-content: flex-start; }
.swipe-action.next { background: linear-gradient(180deg, #0A84FF, #007AFF); justify-content: flex-end; }

.kcard {
  position: relative;
  z-index: 1;
  padding: 13px 15px;
  border-radius: 14px;
  background: var(--glass-strong);
  backdrop-filter: var(--blur);
  -webkit-backdrop-filter: var(--blur);
  border: 1px solid var(--glass-border);
  box-shadow: 0 4px 16px rgba(31, 38, 61, .08), inset 0 1px 0 rgba(255, 255, 255, .9);
  box-sizing: border-box;
  cursor: pointer;
  touch-action: pan-y;
}
.kcard-done { opacity: .86; }
.k-tags { display: flex; align-items: center; gap: 6px; margin-bottom: 8px; }
.k-tags .prio { margin-left: auto; }
.k-title {
  display: -webkit-box;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
  overflow: hidden;
  font-size: 14.5px;
  font-weight: 600;
  line-height: 1.4;
  margin-bottom: 10px;
  color: var(--text-main);
}
.k-meta {
  display: flex;
  align-items: center;
  gap: 10px;
  font-size: 11.5px;
  color: var(--text-secondary);
}
.k-meta .avatar-stack,
.k-meta .unassigned-tag { margin-left: auto; }
.column-empty {
  padding: 28px 16px;
  text-align: center;
  font-size: 13px;
  color: var(--text-secondary);
}
.board-bottom-space { height: 86px; }

.quick-add {
  position: fixed;
  left: 0;
  right: 0;
  bottom: 0;
  z-index: 110;
  display: flex;
  align-items: center;
  gap: 10px;
  height: 70px;
  padding: 0 16px calc(env(safe-area-inset-bottom, 0px));
  background: var(--glass-strong);
  backdrop-filter: var(--blur);
  -webkit-backdrop-filter: var(--blur);
  border-top: 1px solid rgba(255, 255, 255, .75);
  box-shadow: 0 -8px 24px rgba(31, 38, 61, .06);
  box-sizing: border-box;
}
.quick-input {
  text-align: left !important;
  flex: 1;
  min-width: 0;
  border: 1px solid var(--glass-border) !important;
  border-radius: 999px;
  height: 44px;
  padding: 0 16px !important;
  font-size: 13.5px !important;
  background: rgba(255, 255, 255, .78) !important;
  color: var(--text-main) !important;
  box-shadow: 0 4px 14px rgba(31, 38, 61, .05), inset 0 1px 0 rgba(255, 255, 255, .9);
  box-sizing: border-box;
}
.quick-plus,
.mobile-page .quick-plus {
  width: 44px !important;
  height: 44px !important;
  flex: none;
  border-radius: 50%;
  background: linear-gradient(180deg, #0A84FF, #007AFF) !important;
  color: #fff !important;
  font-size: 25px !important;
  font-weight: 400;
  line-height: 44px;
  padding: 0 0 3px !important;
  box-shadow: 0 6px 16px rgba(0, 122, 255, .4);
}
.m-undo {
  position: fixed;
  left: 50%;
  bottom: 84px;
  transform: translateX(-50%);
  z-index: 160;
  background: rgba(28, 28, 30, .86);
  backdrop-filter: blur(20px);
  -webkit-backdrop-filter: blur(20px);
  color: #fff;
  border: 1px solid rgba(255, 255, 255, .18);
  border-radius: 999px;
  padding: 10px 18px;
  font-size: 12.5px;
  white-space: nowrap;
  box-shadow: 0 8px 24px rgba(0, 0, 0, .2);
}
.m-undo-link { color: #0A84FF; font-weight: 600; margin-left: 12px; }

/* 我的页面 */
.profile-head {
  display: flex;
  align-items: center;
  gap: 14px;
  padding: 18px 16px;
  margin-bottom: 14px;
}
.p-info { flex: 1; min-width: 0; }
.p-info .p-name { display: block; font-size: 19px; font-weight: 700; margin-bottom: 0; }
.p-sub {
  display: block;
  font-size: 12px;
  color: var(--text-secondary);
  margin-top: 4px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.rt-pill {
  display: flex;
  align-items: center;
  gap: 5px;
  padding: 5px 9px;
  border-radius: 999px;
  background: rgba(142, 142, 147, .12);
  flex: none;
}
.rt-dot { width: 7px; height: 7px; border-radius: 50%; background: #8E8E93; }
.rt-text { font-size: 11px; color: var(--text-secondary); }
.rt-online { background: rgba(52, 199, 89, .14); }
.rt-online .rt-dot { background: #34C759; box-shadow: 0 0 0 3px rgba(52, 199, 89, .18); }
.rt-online .rt-text { color: #28A745; }

.menu-group { margin-bottom: 14px; overflow: hidden; }
.menu-row {
  display: flex;
  align-items: center;
  gap: 11px;
  padding: 14px 16px;
  font-size: 15px;
  border-bottom: 1px solid rgba(0, 0, 0, .05);
  box-sizing: border-box;
  min-height: 58px;
}
.menu-row:last-child { border-bottom: none; }
.m-label { font-size: 15px; color: var(--text-main); flex: none; }
.m-val {
  margin-left: auto;
  font-size: 12px;
  color: var(--text-placeholder);
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  max-width: 48%;
}
.m-val-url { max-width: 52%; }
.mobile-page .menu-row.danger,
.mobile-page button.menu-row.danger {
  display: flex;
  justify-content: center;
  align-items: center;
  width: 100%;
  color: #FF3B30 !important;
  font-size: 15.5px !important;
  font-weight: 500;
  background: transparent !important;
  border-radius: 16px;
  padding: 16px !important;
}

/* 通知页 */
.notif-item {
  padding: 13px 15px;
  margin-bottom: 10px;
}
.notif-item.unread {
  border-left: 3px solid var(--primary);
  background: linear-gradient(135deg, rgba(255, 255, 255, .92), rgba(232, 243, 255, .78));
}
.notif-main { display: flex; align-items: flex-start; gap: 10px; }
.n-body { flex: 1; min-width: 0; }
.notification-text {
  display: block;
  font-size: 13px;
  line-height: 1.55;
  color: var(--text-main);
  word-break: break-word;
}
.n-foot { display: flex; align-items: center; gap: 8px; margin-top: 6px; }
.n-time { font-size: 11px; color: var(--text-placeholder); }
.n-dot { width: 7px; height: 7px; border-radius: 50%; background: #FF3B30; }
.notification-actions {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  gap: 8px;
  margin-top: 10px;
  padding-top: 9px;
  border-top: 1px solid rgba(0, 0, 0, .04);
}
.mini-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  padding: 6px 13px !important;
  border-radius: 999px;
  font-size: 12px !important;
  font-weight: 500;
  background: rgba(255, 255, 255, .72) !important;
  color: var(--primary) !important;
  border: 1px solid rgba(0, 122, 255, .22) !important;
}
.mini-btn-primary {
  background: rgba(0, 122, 255, .12) !important;
  color: #007AFF !important;
  font-weight: 600 !important;
}
.pager-bar {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 12px;
  padding: 10px 0;
}
.pager-label { font-size: 12px; color: var(--text-secondary); }

/* 状态卡与提示 */
.state-card {
  padding: 22px 18px;
  margin-bottom: 12px;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 8px;
  text-align: center;
}
.state-title { font-size: 15px; font-weight: 600; color: var(--text-main); }
.state-copy { font-size: 12.5px; color: var(--text-secondary); line-height: 1.55; }
.skeleton-row {
  width: 100%;
  height: 14px;
  border-radius: 7px;
  background: rgba(120, 120, 128, .14);
  margin-bottom: 6px;
}
.skeleton-row:nth-child(2) { width: 82%; }
.skeleton-row:nth-child(3) { width: 64%; }
.feedback {
  padding: 10px 14px;
  margin-bottom: 12px;
  border-radius: 14px;
  font-size: 12.5px;
  line-height: 1.45;
  background: rgba(255, 255, 255, .8);
  border: 1px solid rgba(255, 255, 255, .75);
}
.feedback-error { color: #D70015; background: rgba(255, 59, 48, .1); }
.feedback-info { color: var(--primary); }

/* 悬浮玻璃 TabBar */
.tabbar {
  position: fixed;
  left: 10px;
  right: 10px;
  bottom: calc(18px + env(safe-area-inset-bottom, 0px));
  max-width: 440px;
  margin: 0 auto;
  height: 66px;
  background: var(--glass-strong);
  backdrop-filter: var(--blur);
  -webkit-backdrop-filter: var(--blur);
  border: 1px solid var(--glass-border);
  border-radius: 24px;
  box-shadow: 0 12px 32px rgba(31, 38, 61, .16), inset 0 1px 0 rgba(255, 255, 255, .92);
  display: flex;
  z-index: 150;
  box-sizing: border-box;
  padding: 0 4px;
}
.tabbar .tabbar-item {
  position: relative;
  flex: 1;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 3px;
  color: var(--text-placeholder) !important;
  border-radius: 20px;
  background: transparent !important;
  padding: 0 !important;
  transition: transform .15s var(--ease);
}
.tabbar .tabbar-item:active { transform: scale(.94); }
.tabbar-icon { width: 22px; height: 22px; display: block; }
.tabbar-label { font-size: 10.5px; line-height: 1.2; font-weight: 500; color: #86868B; }
.tabbar-item.selected .tabbar-label { color: #007AFF; font-weight: 600; }
.tabbar-badge {
  position: absolute;
  top: 6px;
  right: calc(50% - 24px);
  background: linear-gradient(180deg, #FF453A, #FF3B30);
  color: #fff;
  font-size: 10px;
  font-weight: 600;
  border-radius: 999px;
  padding: 1px 6px;
  line-height: 1.3;
  box-shadow: 0 2px 6px rgba(255, 59, 48, .4);
}

.ver {
  display: block;
  text-align: center;
  font-size: 11px;
  color: var(--text-placeholder);
  padding: 4px 0 8px;
}

/* ===== FeelCurve 手感层（轻位移快过渡 + 流光骨架 + 弹簧回弹） ===== */
:root {
  --fc-ease: cubic-bezier(.2, .8, .2, 1);
  --fc-spring: cubic-bezier(.22, 1.32, .36, 1);
}

/* 页面与列表方向性轻位移快过渡（替代纯透明硬切） */
.tab-page {
  position: relative;
  animation: fc-tab-in .22s cubic-bezier(.2, .8, .2, 1) backwards;
}
.board-anim {
  animation: fc-col-in .21s cubic-bezier(.2, .8, .2, 1) backwards;
}
@keyframes fc-tab-in {
  from { opacity: 0; transform: translate3d(calc(var(--tab-dir, 1) * 16px), 0, 0); }
  to { opacity: 1; transform: translate3d(0, 0, 0); }
}
@keyframes fc-col-in {
  from { opacity: 0; transform: translate3d(calc(var(--col-dir, 1) * 14px), 0, 0); }
  to { opacity: 1; transform: translate3d(0, 0, 0); }
}

/* 卡片错落入场（仅前 8 项错峰，长列表不积压） */
.m-task, .proj-card {
  animation: fc-rise .32s cubic-bezier(.2, .8, .2, 1) backwards;
}
.task-group:nth-child(1) .m-task:nth-child(2), .proj-card:nth-child(1) { animation-delay: 0ms; }
.task-group:nth-child(1) .m-task:nth-child(3), .proj-card:nth-child(2) { animation-delay: 26ms; }
.task-group:nth-child(1) .m-task:nth-child(4), .proj-card:nth-child(3) { animation-delay: 52ms; }
.task-group:nth-child(1) .m-task:nth-child(5), .proj-card:nth-child(4) { animation-delay: 78ms; }
.task-group:nth-child(1) .m-task:nth-child(6), .proj-card:nth-child(5) { animation-delay: 104ms; }
.task-group:nth-child(1) .m-task:nth-child(7), .proj-card:nth-child(6) { animation-delay: 130ms; }
.task-group:nth-child(1) .m-task:nth-child(8), .proj-card:nth-child(7) { animation-delay: 156ms; }
.task-group:nth-child(1) .m-task:nth-child(n+9), .proj-card:nth-child(n+8) { animation-delay: 180ms; }
.task-group:not(:first-child) .m-task { animation-delay: 80ms; }
.swipe-wrap {
  animation: fc-rise .28s cubic-bezier(.2, .8, .2, 1) backwards;
  animation-delay: calc(var(--i, 0) * 26ms);
}
.notification-item {
  animation: fc-rise .3s cubic-bezier(.2, .8, .2, 1) backwards;
}
.notification-item:nth-child(2) { animation-delay: 26ms; }
.notification-item:nth-child(3) { animation-delay: 52ms; }
.notification-item:nth-child(4) { animation-delay: 78ms; }
.notification-item:nth-child(5) { animation-delay: 104ms; }
.notification-item:nth-child(n+6) { animation-delay: 130ms; }
@keyframes fc-rise {
  from { opacity: 0; transform: translate3d(0, 10px, 0); }
  to { opacity: 1; transform: translate3d(0, 0, 0); }
}

/* 工作台进入与登录失败果冻抖动 */
.workspace-view {
  /* backwards 而非 both：动画结束后不锁定 transform 末帧，避免内部 position:fixed 的悬浮 TabBar/底部添加栏/撤销条/Toast 被锚定到容器底部 */
  animation: fc-workspace-in .36s cubic-bezier(.2, .8, .2, 1) backwards;
}
@keyframes fc-workspace-in {
  from { opacity: 0; transform: translate3d(0, 8px, 0) scale(.99); }
  to { opacity: 1; transform: translate3d(0, 0, 0) scale(1); }
}
.login-box { border-radius: 24px; }
.login-shaking {
  animation: fc-login-shake .46s cubic-bezier(.36, .07, .19, .97) both;
}
@keyframes fc-login-shake {
  0%, 100% { transform: translateX(0); }
  16% { transform: translateX(-10px) scale(.99); }
  32% { transform: translateX(8px) scale(1.01); }
  48% { transform: translateX(-6px); }
  64% { transform: translateX(5px); }
  80% { transform: translateX(-2px); }
}
.login-feedback {
  animation: fc-feedback-pop .24s cubic-bezier(.2, .8, .2, 1) both;
}
@keyframes fc-feedback-pop {
  from { opacity: 0; transform: translate3d(0, -6px, 0) scale(.98); }
  to { opacity: 1; transform: translate3d(0, 0, 0) scale(1); }
}

/* 悬浮玻璃 Toast（顶部安全区居中，滑入回弹） */
.m-notice-toast {
  position: fixed;
  top: calc(18px + env(safe-area-inset-top, 0px));
  left: 50%;
  z-index: 600;
  max-width: min(88vw, 420px);
  transform: translateX(-50%);
  padding: 10px 20px;
  border-radius: 999px;
  background: rgba(255, 255, 255, .88);
  backdrop-filter: blur(20px) saturate(1.6);
  -webkit-backdrop-filter: blur(20px) saturate(1.6);
  border: 1px solid rgba(255, 255, 255, .85);
  box-shadow: 0 10px 28px rgba(29, 29, 31, .14), inset 0 1px 0 rgba(255, 255, 255, .95);
  color: #1D1D1F;
  font-size: 12.5px;
  font-weight: 500;
  line-height: 1.45;
  text-align: center;
  box-sizing: border-box;
  animation: fc-toast-drop .26s cubic-bezier(.22, 1.25, .36, 1) both;
}
@keyframes fc-toast-drop {
  from { opacity: 0; transform: translate3d(-50%, -18px, 0) scale(.94); }
  to { opacity: 1; transform: translate3d(-50%, 0, 0) scale(1); }
}
.m-undo {
  animation: fc-undo-in .26s cubic-bezier(.22, 1.2, .36, 1) both;
}
@keyframes fc-undo-in {
  from { opacity: 0; transform: translate3d(-50%, 14px, 0) scale(.94); }
  to { opacity: 1; transform: translate3d(-50%, 0, 0) scale(1); }
}

/* 流光骨架屏（1.4s 扫光，替代静态灰块） */
.sk-shimmer {
  position: relative;
  overflow: hidden;
  background: rgba(120, 120, 128, .12) !important;
}
.sk-shimmer::after {
  content: "";
  position: absolute;
  inset: 0;
  transform: translateX(-100%);
  background: linear-gradient(90deg, rgba(255, 255, 255, 0) 0%, rgba(255, 255, 255, .78) 50%, rgba(255, 255, 255, 0) 100%);
  animation: fc-shimmer 1.4s ease-in-out infinite;
}
@keyframes fc-shimmer {
  from { transform: translateX(-100%); }
  to { transform: translateX(100%); }
}
.sk-bar { height: 13px; border-radius: 7px; }
.sk-pill { height: 20px; border-radius: 999px; }
.sk-w-16 { width: 16%; }
.sk-w-20 { width: 20%; }
.sk-w-30 { width: 30%; }
.sk-w-45 { width: 45%; }
.sk-w-50 { width: 50%; }
.sk-w-65 { width: 65%; }
.sk-w-80 { width: 80%; }
.sk-w-90 { width: 90%; }
.sk-circle { width: 32px; height: 32px; border-radius: 50%; flex: none; }
.sk-col { flex: 1; display: flex; flex-direction: column; gap: 9px; }
.sk-task-card { padding: 15px 16px; margin-bottom: 12px; display: flex; flex-direction: column; gap: 12px; }
.sk-row-meta { display: flex; align-items: center; gap: 10px; }
.sk-top-row { margin-bottom: 2px; }
.sk-notif-card { display: flex; align-items: center; gap: 12px; }

/* 底部 TabBar 共享胶囊滑块与图标弹跳 */
.tabbar-glider {
  position: absolute;
  top: 5px;
  bottom: 5px;
  left: 4px;
  width: calc((100% - 8px) / 4);
  border-radius: 20px;
  background: rgba(0, 122, 255, .10);
  border: 1px solid rgba(0, 122, 255, .08);
  box-sizing: border-box;
  z-index: 0;
  pointer-events: none;
  transition: transform .28s cubic-bezier(.22, 1.18, .36, 1);
  will-change: transform;
}
.tabbar .tabbar-item { z-index: 1; }
.tabbar .tabbar-item.selected .tabbar-icon {
  animation: fc-icon-pop .34s cubic-bezier(.22, 1.4, .36, 1);
}
@keyframes fc-icon-pop {
  0% { transform: scale(.78); }
  60% { transform: scale(1.18); }
  100% { transform: scale(1); }
}
.tabbar-badge {
  animation: fc-badge-pop .32s cubic-bezier(.22, 1.4, .36, 1) both;
}
@keyframes fc-badge-pop {
  0% { transform: scale(.5); }
  65% { transform: scale(1.22); }
  100% { transform: scale(1); }
}

/* 列表卡片去除多层 28px 实时模糊（保留半透明玻璃底色），保证低端机滚动帧率；模糊只留在导航/底栏/Toast chrome 层 */
.m-task, .kcard, .notif-item, .proj-card {
  backdrop-filter: none !important;
  -webkit-backdrop-filter: none !important;
}

@media (prefers-reduced-motion: reduce) {
  .tab-page, .board-anim, .m-task, .proj-card, .swipe-wrap, .notification-item,
  .workspace-view, .login-shaking, .login-feedback, .m-notice-toast, .m-undo,
  .tabbar .tabbar-item.selected .tabbar-icon, .tabbar-badge {
    animation: none !important;
  }
  .sk-shimmer::after { animation: none !important; display: none; }
}
</style>
