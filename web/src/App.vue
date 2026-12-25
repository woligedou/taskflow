<script setup>
import { computed, nextTick, onMounted, onUnmounted, reactive, ref, watch } from "vue";
import { Bell, Check, Grid, MagicStick, Plus, Refresh, SwitchButton, User } from "@element-plus/icons-vue";
import localLogo from "../../assets/taskflow-logo.jpg";
import AdminPanel from "./AdminPanel.vue";
import ToastStack from "./effects/ToastStack.vue";
import SubmitButton from "./effects/SubmitButton.vue";
import HoldToDelete from "./effects/HoldToDelete.vue";
import SkeletonShimmer from "./effects/SkeletonShimmer.vue";
import AnimatedNumber from "./effects/AnimatedNumber.vue";
import DigitRoller from "./effects/DigitRoller.vue";
import StaggeredText from "./effects/StaggeredText.vue";
import { playStaggerList } from "./effects/staggerList.js";
import { pushToast } from "./effects/toastBus.js";
import QRCode from "qrcode";
import {
  ApiError,
  clearStoredSession,
  fetchCurrentUser,
  readStoredSession,
  registerAccount,
  signIn,
  signOut,
  storeSession,
  updatePassword,
} from "./auth.js";
import {
  applyTaskMovedEvent,
  applyTaskUpdate,
  addProjectMember,
  askAi,
  createProject,
  createTask,
  createTaskComment,
  deleteTaskComment,
  fetchTaskComments,
  fetchBoard,
  fetchNotificationUnreadCount,
  fetchNotifications,
  fetchProjectMembers,
  fetchProjects,
  markAllNotificationsRead,
  markNotificationRead,
  mergeBoardSnapshot,
  nextSortOrder,
  statusLabel,
  updateTaskComment,
  updateTaskStatus,
  fetchAccessInfo,
} from "./workspace.js";
import {
  ACCESS_QR_REFRESH_MS,
  accessCountdownSeconds,
  formatAccessCandidateLabel,
  formatAccessClock,
  pickAccessUrl,
} from "./access-qr.js";
import { createProjectRealtimeClient } from "./realtime.js";

const phase = ref("restoring");
const session = ref(null);
const activeView = ref("workspace");
const page = ref("my");
const accessUrl = ref("");
const accessQr = ref("");
const accessCandidates = ref([]);
const accessSelectedIp = ref("");
const accessCountdown = ref(ACCESS_QR_REFRESH_MS / 1000);
const accessUpdating = ref(false);
const accessUpdatedAt = ref("");
const accessHint = ref("正在获取电脑局域网地址…");
let accessQrTimer = null;
let accessNextRefreshAt = Date.now() + ACCESS_QR_REFRESH_MS;

const accessStatusText = computed(() => {
  const parts = [`每 30 秒自动刷新 · ${accessCountdown.value}s 后刷新`];
  if (accessUpdatedAt.value) parts.push(`更新于 ${accessUpdatedAt.value}`);
  return parts.join(" · ");
});

function resetAccessCountdown() {
  accessNextRefreshAt = Date.now() + ACCESS_QR_REFRESH_MS;
  accessCountdown.value = ACCESS_QR_REFRESH_MS / 1000;
}

async function renderAccessQrImage() {
  const target = accessUrl.value;
  if (!target) {
    accessQr.value = "";
    return;
  }
  try {
    accessQr.value = await QRCode.toDataURL(target, {
      width: 240,
      margin: 1,
      color: { dark: "#1D1D1F", light: "#FFFFFF" },
    });
  } catch {
    accessQr.value = "";
  }
}

async function refreshAccessQr({ forceIp = "" } = {}) {
  if (accessUpdating.value) return;
  accessUpdating.value = true;
  try {
    const info = await fetchAccessInfo(session.value?.token);
    const list = Array.isArray(info?.candidates) ? info.candidates : [];
    accessCandidates.value = list;
    const picked = pickAccessUrl(info, forceIp || accessSelectedIp.value);
    accessSelectedIp.value = picked.ip;
    accessUrl.value = picked.url;
    accessUpdatedAt.value = formatAccessClock(Date.now());
    if (picked.url) {
      accessHint.value = list.length > 1
        ? "手机连同一 Wi-Fi 或电脑移动热点后扫码即可自动连接；若手机所在的网络不同，可在下方切换地址。"
        : "手机与电脑连接同一 Wi-Fi 后扫码即可自动连接（或在电脑开启移动热点后切换热点地址）。";
    } else {
      accessHint.value = "暂未检测到电脑局域网 IPv4，请确认电脑已连接 Wi-Fi 或开启移动热点，再点「立即刷新」。";
    }
    await renderAccessQrImage();
  } catch {
    if (!accessUrl.value) accessHint.value = "获取电脑局域网地址失败，请点「立即刷新」重试。";
  } finally {
    accessUpdating.value = false;
    resetAccessCountdown();
  }
}

function selectAccessIp(ip) {
  accessSelectedIp.value = ip;
  void refreshAccessQr({ forceIp: ip });
}

function tickAccessQrCountdown() {
  const now = Date.now();
  accessCountdown.value = accessCountdownSeconds(accessNextRefreshAt, now);
  if (now >= accessNextRefreshAt) void refreshAccessQr();
}

function handleAccessVisibility() {
  if (typeof document === "undefined" || document.visibilityState !== "visible") return;
  if (Date.now() >= accessNextRefreshAt) void refreshAccessQr();
  else accessCountdown.value = accessCountdownSeconds(accessNextRefreshAt);
}
const routeDirection = ref(1);
const navOrder = ["my", "projects", "board", "settings", "notifications", "ai", "profile", "admin"];
const navIndicator = ref({ opacity: 0 });
let entranceAnimations = [];
let lastNavTop = null;
let lastNavViewportW = 0;
let navSnapFrame = 0;
let createTaskSuccessTimer = 0;
let createProjectSuccessTimer = 0;

function updateNavIndicator(snap = false) {
  const active = document.querySelector('.shell-nav-item.active');
  const indicator = document.querySelector('.nav-indicator');
  if (!active) {
    navIndicator.value = { opacity: 0 };
    lastNavTop = null;
    return;
  }
  const nextTop = active.offsetTop;
  const nextHeight = active.offsetHeight;
  const nextValue = { transform: `translate3d(0,${nextTop}px,0)`, height: `${nextHeight}px`, opacity: 1 };
  const shouldSnap = snap || lastNavTop === null || window.innerWidth !== lastNavViewportW;
  lastNavViewportW = window.innerWidth;
  lastNavTop = nextTop;
  if (shouldSnap && indicator) {
    indicator.classList.add('fc-no-transition');
    navIndicator.value = nextValue;
    void indicator.offsetHeight;
    cancelAnimationFrame(navSnapFrame);
    navSnapFrame = requestAnimationFrame(() => indicator.classList.remove('fc-no-transition'));
    return;
  }
  navIndicator.value = nextValue;
}

function animatePageContent(element) {
  entranceAnimations.forEach((animation) => animation.cancel());
  entranceAnimations = [];
  updateNavIndicator();
  // 借 FeelCurve stagger-list 同源参数：320ms / 30ms 错峰 / 12px 上浮，替代旧 600ms+65ms 慢节奏
  entranceAnimations = playStaggerList(element, undefined, { duration: 320, stagger: 28, rise: 12, cap: 8 });
}

// 异步数据返回、骨架屏退场后，对刚挂载的真实列表再播一次轻量错落入场，衔接骨架流光
function animateLoadedList(selector) {
  void nextTick(() => {
    requestAnimationFrame(() => {
      const stage = document.querySelector('.route-stage');
      if (stage) playStaggerList(stage, selector, { duration: 300, stagger: 24, rise: 10, cap: 8 });
    });
  });
}

// 提交按钮绿勾状态回调：看到真实 success 后再驻留 680ms 自动关弹窗
function onCreateTaskButtonState(state) {
  if (state !== 'success') return;
  clearTimeout(createTaskSuccessTimer);
  createTaskSuccessTimer = window.setTimeout(() => {
    createTaskSuccessTimer = 0;
    if (createTaskVisible.value) closeCreateTask();
  }, 680);
}
function onCreateProjectButtonState(state) {
  if (state !== 'success') return;
  clearTimeout(createProjectSuccessTimer);
  createProjectSuccessTimer = window.setTimeout(() => {
    createProjectSuccessTimer = 0;
    if (createProjectVisible.value) createProjectVisible.value = false;
  }, 680);
}
/* 整页贯穿过渡：过渡期裁剪主区，避免满屏位移触发滚动条闪现 */
function clipStage() { document.querySelector('.workspace-main')?.classList.add('is-animating'); }
function unclipStage() { document.querySelector('.workspace-main')?.classList.remove('is-animating'); }
/* 滚轮分区切页：区内能滚就滚、滚不动即翻页；区外直接翻页；弹层打开不接管；阈值 40、无冷却 */
let wheelAcc = 0, wheelTimer = null;
function wheelOrder() {
  return navOrder.filter((p) => {
    if (p === 'admin') return session.value?.user?.role === 'ADMIN';
    if (p === 'board' || p === 'settings') return !!selectedProjectId.value;
    return true;
  });
}
function overlayOpen() {
  return !!taskDrawer.value || commentsVisible.value
    || createProjectVisible.value || createTaskVisible.value || addProjectMemberVisible.value;
}
function handleWheel(e) {
  if (!workspaceVisible.value || overlayOpen()) return;
  const dy = e.deltaY; if (!dy) return;
  const stage = document.querySelector('.route-stage');
  if (stage && stage.contains(e.target)) {
    let scroller = null, node = e.target;
    while (node && node !== stage) {
      const oy = getComputedStyle(node).overflowY;
      if ((oy === 'auto' || oy === 'scroll') && node.scrollHeight > node.clientHeight + 2) { scroller = node; break; }
      node = node.parentElement;
    }
    let atTop, atBottom;
    if (scroller) {
      atTop = scroller.scrollTop <= 2;
      atBottom = scroller.scrollTop + scroller.clientHeight >= scroller.scrollHeight - 2;
    } else {
      const doc = document.documentElement;
      atTop = window.scrollY <= 2;
      atBottom = window.innerHeight + window.scrollY >= doc.scrollHeight - 2;
    }
    if ((dy > 0 && !atBottom) || (dy < 0 && !atTop)) { wheelAcc = 0; return; }
  }
  const order = wheelOrder();
  const idx = order.indexOf(page.value); if (idx < 0) return;
  wheelAcc += dy;
  clearTimeout(wheelTimer); wheelTimer = setTimeout(() => { wheelAcc = 0; }, 200);
  if (Math.abs(wheelAcc) < 40) return;
  const nextIdx = idx + (wheelAcc > 0 ? 1 : -1);
  wheelAcc = 0;
  if (nextIdx < 0 || nextIdx >= order.length) return;
  navigateTo(order[nextIdx]);
}
const myTaskMode = ref("assigned");
const myTasks = ref([]);
const myTasksLoading = ref(false);
const myTasksError = ref("");
const movingMyTaskIds = reactive(new Set());
const myTaskUndo = ref(null);
let myTaskUndoTimer = null;
const taskDrawer = ref(null);
const busy = ref(false);
const error = ref("");
const notice = ref("");
const noticeType = ref("success");
const registering = ref(false);
const loginForm = reactive({
  username: "", nickname: "", password: "", confirmPassword: "", rememberMe: false,
});
const passwordForm = reactive({ currentPassword: "", newPassword: "" });

const projectStatus = ref("ACTIVE");
const projects = ref([]);
const projectsLoading = ref(false);
const projectsError = ref("");
const selectedProjectId = ref(null);
const createProjectVisible = ref(false);
const createProjectBusy = ref(false);
const createProjectError = ref("");
const createProjectDraft = reactive({ name: "", description: "", color: "#007AFF" });
const addProjectMemberVisible = ref(false);
const addProjectMemberBusy = ref(false);
const addProjectMemberError = ref("");
const addProjectMemberNotice = ref("");
const addProjectMemberUsername = ref("");
const createTaskVisible = ref(false);
const createTaskBusy = ref(false);
const createTaskMembersLoading = ref(false);
const createTaskError = ref("");
const createTaskMembers = ref([]);
const createTaskDraft = reactive({
  title: "",
  description: "",
  priority: "MEDIUM",
  assigneeUserIds: [],
});
const projectColorOptions = [
  { value: "#007AFF", label: "蓝色" },
  { value: "#AF52DE", label: "紫色" },
  { value: "#FF9500", label: "橙色" },
  { value: "#FF3B30", label: "红色" },
  { value: "#34C759", label: "绿色" },
  { value: "#32ADE6", label: "青色" },
];
const projectWhitespaceEdges = /^[\u0009-\u000d\u001c-\u0020\u1680\u2000-\u2006\u2008-\u200a\u2028\u2029\u205f\u3000]+|[\u0009-\u000d\u001c-\u0020\u1680\u2000-\u2006\u2008-\u200a\u2028\u2029\u205f\u3000]+$/gu;
const projectControlCharacters = /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/u;
const taskDescriptionControlCharacters = /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/u;
const projectUsernameWhitespace = /[\u0009-\u000d\u001c-\u0020\u1680\u2000-\u2006\u2008-\u200a\u2028\u2029\u205f\u3000]/u;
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
const aiQuestion = ref("");
const aiAnswer = ref("");
const aiModel = ref("");
const aiBusy = ref(false);
const aiError = ref("");
const aiRequestId = ref(0);
const aiSamples = [
  { label: "三天冲刺安排", text: "下周要交课程设计报告和演示，请帮我列一个三天的冲刺安排，每天一个重点，一句话即可。" },
  { label: "任务拆解方法", text: "如何把课程设计项目拆成一周内可完成的具体任务？请给出简洁步骤。" },
  { label: "三人小组分工", text: "三个人一组做 Web 课程项目，前端、后端和测试怎么分工比较合理？" },
];
let projectRequestId = 0;
let createProjectRequestId = 0;
let addProjectMemberRequestId = 0;
let createTaskRequestId = 0;
let boardRequestId = 0;
let myTasksRequestId = 0;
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
const workspaceVisible = computed(() =>
  phase.value === "authenticated" && !session.value?.user?.mustChangePassword);
const hostedLogo = "https://media.doubao.com/space/api/box/stream/download/all_by_mount_point/QeCob39eBoc1rQxo5zyc9AQcnec";
function useLocalLogo(event) {
  event.target.onerror = null;
  event.target.src = localLogo;
}
const currentProject = computed(() =>
  projects.value.find((project) => Number(project.id) === Number(selectedProjectId.value)) ?? null);
const boardColumns = computed(() => board.value?.columns ?? []);
const currentUserId = computed(() => Number(session.value?.user?.id));
const visibleMyTasks = computed(() => myTasks.value.filter((task) =>
  myTaskMode.value === "assigned"
    ? task.assignees?.some((assignee) => Number(assignee.userId) === currentUserId.value)
    : Number(task.creatorId) === currentUserId.value));
const groupedMyTasks = computed(() => {
  const now = new Date();
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const day = 86_400_000;
  const groups = [
    { key: "overdue", title: "已逾期", items: [] },
    { key: "today", title: "今天到期", items: [] },
    { key: "week", title: "本周", items: [] },
    { key: "later", title: "以后 · 无截止", items: [] },
    { key: "done", title: "已完成", items: [] },
  ];
  for (const task of visibleMyTasks.value) {
    if (task.status === "DONE") {
      groups[4].items.push(task);
      continue;
    }
    const due = task.dueAt ? new Date(`${task.dueAt.slice(0, 10)}T00:00:00`) : null;
    const offset = due && !Number.isNaN(due.valueOf()) ? Math.floor((due - today) / day) : null;
    const index = offset === null || offset > 7 ? 3 : offset < 0 ? 0 : offset === 0 ? 1 : 2;
    groups[index].items.push(task);
  }
  return groups.filter((group) => group.items.length);
});
const routePages = new Set(["my", "projects", "board", "settings", "notifications", "ai", "profile", "admin"]);
function navigateTo(nextPage) {
  if (!routePages.has(nextPage)
      || (nextPage === "admin" && session.value?.user?.role !== "ADMIN")) return;
  if (nextPage !== 'notifications' && notificationsVisible.value) closeNotificationCenter();
  if (nextPage !== page.value) routeDirection.value = navOrder.indexOf(nextPage) >= navOrder.indexOf(page.value) ? 1 : -1;
  page.value = nextPage;
  void nextTick(updateNavIndicator);
  activeView.value = nextPage === "admin" ? "admin" : "workspace";
  const hash = `#/${nextPage}`;
  if (window.location.hash !== hash) window.location.hash = hash;
  if (nextPage === "my") void loadMyTasks();
  if (nextPage === "notifications" && !notificationsVisible.value) void openNotificationCenter();
}
function syncRoute() {
  const nextPage = window.location.hash.replace(/^#\//u, "");
  if (nextPage !== 'notifications' && notificationsVisible.value) closeNotificationCenter();
  if (!routePages.has(nextPage)
      || (nextPage === "admin" && session.value?.user?.role !== "ADMIN")) {
    if (phase.value === "authenticated") navigateTo("my");
    return;
  }
  if (nextPage !== page.value) routeDirection.value = navOrder.indexOf(nextPage) >= navOrder.indexOf(page.value) ? 1 : -1;
  page.value = nextPage;
  void nextTick(updateNavIndicator);
  activeView.value = nextPage === "admin" ? "admin" : "workspace";
  if (nextPage === "my" && phase.value === "authenticated") void loadMyTasks();
  if (nextPage === "notifications" && !notificationsVisible.value) void openNotificationCenter();
}
function handleNotificationDialogClose() {
  closeNotificationCenter();
  if (page.value === "notifications" && phase.value === "authenticated") navigateTo("my");
}
const canAddProjectMember = computed(() =>
  currentProject.value?.status === "ACTIVE"
    && Number(currentProject.value.owner?.id) === currentUserId.value);
const createProjectNameLength = computed(() =>
  Array.from(createProjectDraft.name.replace(projectWhitespaceEdges, "").normalize("NFC")).length);
const createProjectDescriptionLength = computed(() =>
  Array.from(createProjectDraft.description.replace(projectWhitespaceEdges, "").normalize("NFC")).length);
const createProjectValidationError = computed(() => {
  const name = createProjectDraft.name.replace(projectWhitespaceEdges, "").normalize("NFC");
  const description = createProjectDraft.description.replace(projectWhitespaceEdges, "").normalize("NFC");
  if (!name) return "";
  if (createProjectNameLength.value > 30) return "项目名称不能超过 30 个字符。";
  if (projectControlCharacters.test(name)) return "项目名称不能包含控制字符。";
  if (createProjectDescriptionLength.value > 2000) return "项目描述不能超过 2000 个字符。";
  if (projectControlCharacters.test(description)) return "项目描述包含不支持的控制字符。";
  return "";
});
const normalizedAddProjectMemberUsername = computed(() =>
  addProjectMemberUsername.value.replace(projectWhitespaceEdges, "").normalize("NFC"));
const addProjectMemberUsernameLength = computed(() =>
  Array.from(normalizedAddProjectMemberUsername.value).length);
const addProjectMemberValidationError = computed(() => {
  const username = normalizedAddProjectMemberUsername.value;
  if (!username) return addProjectMemberUsername.value ? "请输入用户名。" : "";
  if (addProjectMemberUsernameLength.value > 64) return "用户名不能超过 64 个字符。";
  if (projectControlCharacters.test(username) || projectUsernameWhitespace.test(username)) {
    return "用户名不能包含空白或控制字符。";
  }
  return "";
});
const normalizedCreateTaskTitle = computed(() =>
  createTaskDraft.title.replace(projectWhitespaceEdges, "").normalize("NFC"));
const createTaskTitleLength = computed(() => Array.from(normalizedCreateTaskTitle.value).length);
const createTaskDescriptionLength = computed(() => Array.from(createTaskDraft.description.normalize("NFC")).length);
const createTaskValidationError = computed(() => {
  const title = normalizedCreateTaskTitle.value;
  const description = createTaskDraft.description.normalize("NFC");
  if (!title) return createTaskDraft.title ? "请输入任务标题。" : "";
  if (createTaskTitleLength.value > 100) return "任务标题不能超过 100 个字符。";
  if (projectControlCharacters.test(title)) return "任务标题不能包含控制字符。";
  if (createTaskDescriptionLength.value > 2000) return "任务描述不能超过 2000 个字符。";
  if (taskDescriptionControlCharacters.test(description)) {
    return "任务描述包含不支持的控制字符。";
  }
  if (createTaskDraft.assigneeUserIds.length > 5) return "每项任务最多可分派给 5 位成员。";
  const memberIds = new Set(createTaskMembers.value.map((member) => Number(member.userId)));
  if (createTaskDraft.assigneeUserIds.some((id) => !memberIds.has(Number(id)))) {
    return "请选择当前项目中的成员。";
  }
  return "";
});
const commentDraftLength = computed(() =>
  Array.from(commentDraft.value.normalize("NFC").trim()).length);
const aiQuestionLength = computed(() =>
  Array.from(aiQuestion.value.replace(projectWhitespaceEdges, "").normalize("NFC")).length);
const aiQuestionValidationError = computed(() => {
  const question = aiQuestion.value.replace(projectWhitespaceEdges, "").normalize("NFC");
  if (!question) return aiQuestion.value ? "请输入任务协作问题。" : "";
  if (aiQuestionLength.value > 2_000) return "问题不能超过 2000 个字符。";
  if (projectControlCharacters.test(question)) return "问题不能包含控制字符。";
  return "";
});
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
const taskPriorityOptions = [
  { value: "LOW", label: "低" },
  { value: "MEDIUM", label: "中" },
  { value: "HIGH", label: "高" },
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

function projectMemberErrorText(failure) {
  if (!(failure instanceof ApiError)) return errorText(failure);
  if (failure.code === "DUPLICATE") return "该用户已是项目成员。";
  if (failure.code === "NOT_FOUND") {
    return "无法添加该用户，请检查用户名和项目负责人权限。";
  }
  if (failure.code === "PROJECT_READ_ONLY") return "归档项目不能添加成员。";
  if (failure.code === "VALIDATION_ERROR") return "请输入有效用户名（1 到 64 个字符）。";
  if (failure.status === 403 || failure.code === "FORBIDDEN") {
    return "只有项目负责人可以添加成员。";
  }
  return errorText(failure);
}

function taskCreationErrorText(failure) {
  if (!(failure instanceof ApiError)) return errorText(failure);
  if (failure.code === "INVALID_REQUEST" || failure.code === "VALIDATION_ERROR") {
    return "任务标题、描述或负责人列表不符合要求。";
  }
  if (failure.code === "PROJECT_READ_ONLY") return "归档项目不能创建任务。";
  if (failure.status === 403 || failure.code === "FORBIDDEN") {
    return "当前账号没有在此项目创建任务的权限。";
  }
  if (failure.status === 404 || failure.code === "NOT_FOUND") {
    return "项目或受派成员当前不可用，请刷新项目后重试。";
  }
  return errorText(failure);
}

function aiErrorText(failure) {
  if (failure instanceof ApiError) {
    if (failure.code === "AI_UNAVAILABLE") return "AI 助手尚未配置，请联系部署者。";
    if (failure.code === "AI_TIMEOUT") return "AI 助手响应超时，请稍后重试。";
    if (failure.code === "AI_UPSTREAM_ERROR") return "AI 服务暂时无法响应，请稍后重试。";
    if (failure.code === "VALIDATION_ERROR" || failure.code === "INVALID_REQUEST") {
      return "问题需为 1 到 2000 个字符，且不能包含控制字符。";
    }
  }
  return errorText(failure);
}

function resetCreateProjectDraft() {
  clearTimeout(createProjectSuccessTimer);
  createProjectDraft.name = "";
  createProjectDraft.description = "";
  createProjectDraft.color = projectColorOptions[0].value;
  createProjectError.value = "";
}

function resetAddProjectMemberDraft() {
  addProjectMemberUsername.value = "";
  addProjectMemberError.value = "";
  addProjectMemberNotice.value = "";
}

function resetCreateTaskDraft() {
  createTaskDraft.title = "";
  createTaskDraft.description = "";
  createTaskDraft.priority = "MEDIUM";
  createTaskDraft.assigneeUserIds = [];
  createTaskMembers.value = [];
  createTaskError.value = "";
}

function resetAiAssistant() {
  aiRequestId.value += 1;
  aiQuestion.value = "";
  aiAnswer.value = "";
  aiModel.value = "";
  aiBusy.value = false;
  aiError.value = "";
}

function useAiSample(text) {
  if (aiBusy.value) return;
  aiQuestion.value = text;
  aiError.value = "";
  nextTick(() => document.getElementById("ai-question-page")?.focus());
}

async function submitAiQuestion() {
  if (aiBusy.value || !session.value?.token || aiQuestionValidationError.value) return;
  const token = session.value.token;
  const requestId = ++aiRequestId.value;
  const question = aiQuestion.value.replace(projectWhitespaceEdges, "").normalize("NFC");
  aiBusy.value = true;
  aiError.value = "";
  aiAnswer.value = "";
  aiModel.value = "";
  try {
    const result = await askAi(token, question);
    if (requestId !== aiRequestId.value
        || phase.value !== "authenticated"
        || session.value?.token !== token) return;
    aiAnswer.value = result.answer;
    aiModel.value = result.model;
  } catch (failure) {
    if (requestId !== aiRequestId.value
        || phase.value !== "authenticated"
        || session.value?.token !== token) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    aiError.value = aiErrorText(failure);
  } finally {
    if (requestId === aiRequestId.value) aiBusy.value = false;
  }
}

function closeAddProjectMember() {
  addProjectMemberRequestId += 1;
  addProjectMemberVisible.value = false;
  addProjectMemberBusy.value = false;
  resetAddProjectMemberDraft();
}

function closeCreateTask() {
  clearTimeout(createTaskSuccessTimer);
  createTaskSuccessTimer = 0;
  createTaskRequestId += 1;
  createTaskVisible.value = false;
  createTaskBusy.value = false;
  createTaskMembersLoading.value = false;
  resetCreateTaskDraft();
}

function openAddProjectMember() {
  if (!session.value?.token || !canAddProjectMember.value || addProjectMemberBusy.value) return;
  resetAddProjectMemberDraft();
  addProjectMemberVisible.value = true;
}

function isCurrentCreateTaskRequest(requestId, token, userId, projectId) {
  return requestId === createTaskRequestId
    && createTaskVisible.value
    && phase.value === "authenticated"
    && session.value?.token === token
    && Number(session.value?.user?.id) === userId
    && Number(selectedProjectId.value) === projectId
    && currentProject.value?.status === "ACTIVE";
}

async function openCreateTask() {
  const projectId = Number(selectedProjectId.value);
  const token = session.value?.token;
  const userId = Number(session.value?.user?.id);
  if (!token || !projectId || currentProject.value?.status !== "ACTIVE" || createTaskBusy.value) return;

  resetCreateTaskDraft();
  createTaskVisible.value = true;
  createTaskMembersLoading.value = true;
  const requestId = ++createTaskRequestId;
  try {
    const members = await fetchProjectMembers(token, projectId);
    if (!isCurrentCreateTaskRequest(requestId, token, userId, projectId)) return;
    if (!members.some((member) => Number(member.userId) === userId)) {
      throw new ApiError(200, "INVALID_RESPONSE", "当前账号不在项目成员列表中，请刷新项目后重试。");
    }
    createTaskMembers.value = members;
  } catch (failure) {
    if (!isCurrentCreateTaskRequest(requestId, token, userId, projectId)) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    createTaskError.value = taskCreationErrorText(failure);
  } finally {
    if (isCurrentCreateTaskRequest(requestId, token, userId, projectId)) {
      createTaskMembersLoading.value = false;
    }
  }
}

async function submitCreateTask() {
  const projectId = Number(selectedProjectId.value);
  const token = session.value?.token;
  const userId = Number(session.value?.user?.id);
  if (createTaskBusy.value
      || createTaskMembersLoading.value
      || createTaskValidationError.value
      || !normalizedCreateTaskTitle.value
      || !token
      || currentProject.value?.status !== "ACTIVE") return;

  const requestId = ++createTaskRequestId;
  createTaskBusy.value = true;
  createTaskError.value = "";
  try {
    await createTask(token, projectId, { ...createTaskDraft });
    if (!isCurrentCreateTaskRequest(requestId, token, userId, projectId)) return;
    pushToast("任务已创建，状态为待处理。", { kind: "success" });
    await loadBoard(projectId);
  } catch (failure) {
    if (!isCurrentCreateTaskRequest(requestId, token, userId, projectId)) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    createTaskError.value = taskCreationErrorText(failure);
  } finally {
    if (isCurrentCreateTaskRequest(requestId, token, userId, projectId)) {
      createTaskBusy.value = false;
    }
  }
}

function isCurrentAddProjectMemberRequest(requestId, token, userId, projectId) {
  return requestId === addProjectMemberRequestId
    && addProjectMemberVisible.value
    && phase.value === "authenticated"
    && session.value?.token === token
    && Number(session.value?.user?.id) === userId
    && Number(selectedProjectId.value) === projectId
    && canAddProjectMember.value;
}

async function submitAddProjectMember() {
  if (addProjectMemberBusy.value
      || !canAddProjectMember.value
      || addProjectMemberValidationError.value
      || !normalizedAddProjectMemberUsername.value
      || !session.value?.token) return;

  const token = session.value.token;
  const userId = Number(session.value.user?.id);
  const projectId = Number(selectedProjectId.value);
  const requestId = ++addProjectMemberRequestId;
  addProjectMemberBusy.value = true;
  addProjectMemberError.value = "";
  addProjectMemberNotice.value = "";

  try {
    const member = await addProjectMember(token, projectId, addProjectMemberUsername.value);
    if (!isCurrentAddProjectMemberRequest(requestId, token, userId, projectId)) return;
    projects.value = projects.value.map((project) => Number(project.id) === projectId
      ? { ...project, memberCount: Number(project.memberCount) + 1 }
      : project);
    addProjectMemberNotice.value = `${member.nickname || member.username} 已加入项目。`;
  } catch (failure) {
    if (!isCurrentAddProjectMemberRequest(requestId, token, userId, projectId)) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    addProjectMemberError.value = projectMemberErrorText(failure);
  } finally {
    if (isCurrentAddProjectMemberRequest(requestId, token, userId, projectId)) {
      addProjectMemberBusy.value = false;
    }
  }
}

function openCreateProject() {
  if (!session.value?.token || createProjectBusy.value) return;
  resetCreateProjectDraft();
  createProjectVisible.value = true;
}

function isCurrentCreateProjectRequest(requestId, token, userId) {
  return requestId === createProjectRequestId
    && phase.value === "authenticated"
    && session.value?.token === token
    && Number(session.value?.user?.id) === userId;
}

async function submitCreateProject() {
  if (createProjectBusy.value || !session.value?.token) return;
  const token = session.value.token;
  const userId = Number(session.value.user?.id);
  const requestId = ++createProjectRequestId;
  createProjectBusy.value = true;
  createProjectError.value = "";

  try {
    const created = await createProject(token, { ...createProjectDraft });
    if (!isCurrentCreateProjectRequest(requestId, token, userId)) return;

    projectRequestId += 1;
    boardRequestId += 1;
    projectsLoading.value = false;
    boardLoading.value = false;
    closeTaskComments();
    stopProjectRealtime();
    movingTaskIds.clear();
    projectStatus.value = "ACTIVE";
    projects.value = [
      created,
      ...projects.value.filter((project) => Number(project.id) !== Number(created.id)),
    ].slice(0, 100);
    projectsError.value = "";
    selectedProjectId.value = Number(created.id);
    board.value = null;
    boardError.value = "";
    taskActionError.value = "";
    highlightedTaskId.value = null;
    createProjectBusy.value = false;
    pushToast("项目已创建。", { kind: "success" });
    void loadBoard(created.id);
  } catch (failure) {
    if (!isCurrentCreateProjectRequest(requestId, token, userId)) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    createProjectError.value = failure instanceof ApiError
      && failure.code === "VALIDATION_ERROR"
      ? "项目名称需为 1 到 30 个字符，描述不超过 2000 个字符。"
      : errorText(failure);
  } finally {
    if (isCurrentCreateProjectRequest(requestId, token, userId)) {
      createProjectBusy.value = false;
    }
  }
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
  // 由长按确认按钮 HoldToDelete 在长按满阈值后触发，不再弹出二次确认框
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
    pushToast("评论已删除。", { kind: "info" });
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
  if (page.value !== "notifications") navigateTo("notifications");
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
    closeAddProjectMember();
    closeCreateTask();
    stopProjectRealtime();
    projectStatus.value = targetStatus;
    projects.value = targetProjects;
    selectedProjectId.value = Number(targetProject.id);
    navigateTo("board");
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
  closeAddProjectMember();
  closeCreateTask();
  closeNotificationCenter();
  resetAiAssistant();
  notificationUnreadCount.value = 0;
  myTasksRequestId += 1;
  if (myTaskUndoTimer !== null) window.clearTimeout(myTaskUndoTimer);
  myTaskUndoTimer = null;
  myTaskUndo.value = null;
  myTasksLoading.value = false;
  myTasksError.value = "";
  myTasks.value = [];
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
  createProjectRequestId += 1;
  createProjectVisible.value = false;
  createProjectBusy.value = false;
  resetCreateProjectDraft();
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

async function loadMyTasks() {
  if (!session.value?.token) return;
  const token = session.value.token;
  const userId = currentUserId.value;
  const requestId = ++myTasksRequestId;
  myTasksLoading.value = true;
  myTasksError.value = "";
  try {
    const projectList = [
      ...await fetchProjects(token, "ACTIVE"),
      ...await fetchProjects(token, "ARCHIVED"),
    ];
    const tasks = [];
    let nextProject = 0;
    async function loadWorker() {
      while (nextProject < projectList.length) {
        const project = projectList[nextProject++];
        const snapshot = await fetchBoard(token, Number(project.id));
        for (const column of snapshot.columns) {
          for (const task of column.tasks) {
            if (task.assignees?.some((assignee) => Number(assignee.userId) === userId)
                || Number(task.creatorId) === userId) {
              tasks.push({ ...task, projectName: project.name, projectStatus: project.status });
            }
          }
        }
      }
    }
    await Promise.all(Array.from({ length: Math.min(4, projectList.length) }, loadWorker));
    if (requestId === myTasksRequestId
        && session.value?.token === token
        && currentUserId.value === userId) myTasks.value = tasks;
  } catch (failure) {
    if (requestId === myTasksRequestId
        && session.value?.token === token
        && currentUserId.value === userId) myTasksError.value = errorText(failure);
  } finally {
    if (requestId === myTasksRequestId
        && session.value?.token === token
        && currentUserId.value === userId) myTasksLoading.value = false;
  }
}

async function moveMyTask(task, nextStatus) {
  if (!task || task.projectStatus === "ARCHIVED"
      || nextStatus === task.status || movingMyTaskIds.has(task.id)) return false;
  const token = session.value?.token;
  if (!token) return false;
  movingMyTaskIds.add(task.id);
  myTasksError.value = "";
  try {
    const snapshot = await fetchBoard(token, Number(task.projectId));
    const destination = snapshot.columns.find((column) => column.status === nextStatus);
    if (!destination) throw new Error("目标状态不存在，请刷新任务后重试。");
    const updated = await updateTaskStatus(token, task.id, nextStatus, nextSortOrder(destination), task.version);
    if (session.value?.token !== token) return;
    myTasks.value = myTasks.value.map((item) => item.id === task.id ? { ...item, ...updated } : item);
    if (taskDrawer.value?.id === task.id) taskDrawer.value = { ...taskDrawer.value, ...updated };
    if (Number(selectedProjectId.value) === Number(task.projectId) && board.value) {
      board.value = applyTaskUpdate(board.value, updated);
    }
    myTaskUndo.value = { before: task, after: updated };
    if (myTaskUndoTimer !== null) window.clearTimeout(myTaskUndoTimer);
    myTaskUndoTimer = window.setTimeout(() => { myTaskUndo.value = null; }, 5000);
    return true;
  } catch (failure) {
    if (session.value?.token === token) myTasksError.value = errorText(failure);
    return false;
  } finally {
    movingMyTaskIds.delete(task.id);
  }
}

async function undoMyTaskMove() {
  const action = myTaskUndo.value;
  if (!action || movingMyTaskIds.has(action.after.id)) return;
  if (await moveMyTask(action.after, action.before.status)) {
    if (myTaskUndoTimer !== null) window.clearTimeout(myTaskUndoTimer);
    myTaskUndoTimer = null;
    myTaskUndo.value = null;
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
  closeAddProjectMember();
  closeCreateTask();
  stopProjectRealtime();
  selectedProjectId.value = Number(project.id);
  board.value = null;
  await loadBoard(project.id);
}

async function selectProjectStatus(status) {
  if (status === projectStatus.value) return;
  closeTaskComments();
  closeAddProjectMember();
  closeCreateTask();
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

  const token = session.value?.token;
  const projectId = Number(selectedProjectId.value);
  movingTaskIds.add(task.id);
  taskActionError.value = "";
  try {
    const updatedTask = await updateTaskStatus(
      token,
      task.id,
      nextStatus,
      nextSortOrder(destination),
      task.version,
    );
    if (session.value?.token !== token || Number(selectedProjectId.value) !== projectId
        || Number(board.value?.projectId) !== projectId) return;
    board.value = applyTaskUpdate(board.value, updatedTask);
  } catch (failure) {
    if (session.value?.token !== token || Number(selectedProjectId.value) !== projectId) return;
    if (failure instanceof ApiError && failure.status === 401) {
      expireSession();
      return;
    }
    if (failure instanceof ApiError && failure.code === "VERSION_CONFLICT") {
      await loadBoard(projectId);
      if (session.value?.token === token && Number(selectedProjectId.value) === projectId) {
        taskActionError.value = "任务刚被其他人更新，看板已刷新，请重新确认状态。";
      }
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

function setRegistrationMode(enabled) {
  clearFeedback();
  registering.value = enabled;
  loginForm.nickname = "";
  loginForm.password = "";
  loginForm.confirmPassword = "";
  loginForm.rememberMe = false;
}

async function submitLogin() {
  if (busy.value || phase.value !== "signedOut") return;
  clearFeedback();
  busy.value = true;
  const password = loginForm.password;
  let accountCreated = false;
  try {
    if (registering.value) {
      const user = await registerAccount(loginForm);
      accountCreated = true;
      loginForm.username = user.username;
      setRegistrationMode(false);
    }
    const result = await signIn(loginForm.username, password, loginForm.rememberMe);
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
    syncRoute();
    void loadNotificationCount();
  } catch (failure) {
    if (accountCreated) {
      error.value = `账号已创建，自动登录未完成，请重新登录。${errorText(failure)}`;
    } else if (registering.value && failure.code === "DUPLICATE") {
      error.value = "该用户名已被使用，请换一个用户名。";
    } else if (registering.value && failure.code === "VALIDATION_ERROR") {
      error.value = "注册信息不符合要求，请检查用户名、昵称和密码。";
    } else {
      error.value = errorText(failure);
    }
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

watch(myTasksLoading, (now, prev) => {
  if (prev && !now && !myTasksError.value) animateLoadedList('.my-task-group h2, .my-task-row');
});
watch(projectsLoading, (now, prev) => {
  if (prev && !now && !projectsError.value) animateLoadedList('.project-index-row');
});
watch(boardLoading, (now, prev) => {
  if (prev && !now && !boardError.value) animateLoadedList('.column-heading, .task-card');
});
watch(notificationsLoading, (now, prev) => {
  if (prev && !now && !notificationError.value) animateLoadedList('.notification-item');
});
watch(aiAnswer, (val) => {
  if (val) animateLoadedList('.ai-assistant-answer');
});

onMounted(() => {
  window.addEventListener("hashchange", syncRoute);
  window.addEventListener("resize", handleNavResize);
  window.addEventListener("wheel", handleWheel, { passive: true });
  void nextTick(() => updateNavIndicator(true));
  void refreshAccessQr();
  accessQrTimer = setInterval(tickAccessQrCountdown, 1000);
  document.addEventListener("visibilitychange", handleAccessVisibility);
  void restoreSession().then(syncRoute);
});
function handleNavResize() {
  updateNavIndicator(true);
}
onUnmounted(() => {
  window.removeEventListener('hashchange', syncRoute);
  window.removeEventListener('resize', handleNavResize);
  window.removeEventListener('wheel', handleWheel);
  clearTimeout(wheelTimer);
  clearTimeout(createTaskSuccessTimer);
  clearTimeout(createProjectSuccessTimer);
  clearInterval(accessQrTimer);
  document.removeEventListener("visibilitychange", handleAccessVisibility);
  cancelAnimationFrame(navSnapFrame);
  entranceAnimations.forEach((animation) => animation.cancel());
});
</script>

<template>
  <div class="app-frame" :class="{ 'is-workspace': workspaceVisible }">
    <video class="app-soft-bg-video" autoplay loop muted playsinline preload="auto"
      poster="/bg/white-soft-poster.jpg" aria-hidden="true">
      <source src="/bg/white-soft-flow.mp4" type="video/mp4" />
    </video>
    <ToastStack />
    <aside v-if="workspaceVisible" class="sidenav" aria-label="工作区导航">
      <a class="brand" href="#/my" @click.prevent="navigateTo('my')">
        <img class="brand-logo" :src="hostedLogo" alt="TaskFlow" @error="useLocalLogo" />
        <span>TaskFlow</span>
      </a>
      <nav class="shell-nav">
        <span class="nav-indicator" :style="navIndicator" aria-hidden="true"></span>
        <p class="nav-section">工作空间</p>
        <button class="shell-nav-item" :class="{ active: page === 'my' }"
          :aria-current="page === 'my' ? 'page' : undefined" @click="navigateTo('my')">
          <el-icon><Grid /></el-icon><span>我的任务</span>
        </button>
        <button class="shell-nav-item" :class="{ active: page === 'projects' }" @click="navigateTo('projects')">
          <el-icon><User /></el-icon><span>项目</span>
        </button>
        <button class="shell-nav-item" :class="{ active: page === 'board' }" @click="navigateTo('board')">
          <el-icon><Grid /></el-icon><span>项目看板</span>
        </button>
        <button class="shell-nav-item" :class="{ active: page === 'settings' }" @click="navigateTo('settings')">
          <el-icon><User /></el-icon><span>项目设置</span>
        </button>
        <button class="shell-nav-item" :class="{ active: page === 'notifications' }" @click="navigateTo('notifications')">
          <el-icon><Bell /></el-icon><span>通知中心</span>
          <span v-if="notificationUnreadCount" class="notification-unread-count"><DigitRoller :value="notificationUnreadCount > 99 ? 99 : notificationUnreadCount" :duration="520" :stagger="45" /><span v-if="notificationUnreadCount > 99" class="fc-badge-plus">+</span></span>
        </button>
        <button class="shell-nav-item" :class="{ active: page === 'ai' }" @click="navigateTo('ai')">
          <el-icon><MagicStick /></el-icon><span>AI 协作问答</span>
        </button>
        <button class="shell-nav-item" :class="{ active: page === 'profile' }" @click="navigateTo('profile')">
          <el-icon><User /></el-icon><span>个人中心</span>
        </button>
        <template v-if="session?.user?.role === 'ADMIN'">
          <p class="nav-section">管理</p>
          <button class="shell-nav-item" :class="{ active: page === 'admin' }"
            :aria-current="page === 'admin' ? 'page' : undefined" @click="navigateTo('admin')">
            <el-icon><User /></el-icon><span>管理后台</span>
          </button>
        </template>
      </nav>
      <button class="sidenav-account" @click="navigateTo('profile')"><span class="account-avatar">{{ initials }}</span><span class="account-name">{{ displayName }}</span></button>
    </aside>
    <header class="topbar">
      <span v-if="workspaceVisible" class="page-title fc-topbar-title"><StaggeredText
        :key="page"
        :text="({ my: '我的任务', projects: '项目', board: '项目看板', settings: '项目设置',
          notifications: '通知中心', ai: 'AI 协作问答', profile: '个人中心', admin: '管理后台' })[page]"
        :stagger="38"
        :duration="440"
        :rise="12"
        :blur="3"
      /></span>
      <a v-if="!workspaceVisible" class="brand" href="/" aria-label="TaskFlow 首页"><img class="brand-logo" :src="hostedLogo" alt="" @error="useLocalLogo" /><span>TaskFlow</span></a>
      <template v-if="phase === 'authenticated' && !session?.user?.mustChangePassword">
        <div class="topbar-account">
          <el-button
            v-if="session?.user?.role === 'ADMIN'"
            class="admin-nav-button"
            text
            @click="navigateTo(page === 'admin' ? 'my' : 'admin')"
          >
            {{ page === "admin" ? "工作区" : "管理后台" }}
          </el-button>
          <el-button
            v-if="activeView === 'workspace'"
            class="notification-button"
            text
            :aria-label="`通知中心，${notificationUnreadCount} 条未读`"
            @click="navigateTo('notifications')"
          >
            <el-icon><Bell /></el-icon>
            <span
              v-if="notificationUnreadCount > 0"
              class="notification-unread-count"
              :aria-label="`${notificationUnreadCount} 条未读`"
            >
              <DigitRoller :value="notificationUnreadCount > 99 ? 99 : notificationUnreadCount" :duration="480" :stagger="40" /><span v-if="notificationUnreadCount > 99" class="fc-badge-plus">+</span>
            </span>
          </el-button>
          <span class="account-avatar" aria-hidden="true">{{ initials }}</span>
          <span class="account-name">{{ displayName }}</span>
          <el-button
            class="logout-button"
            text
            :loading="busy"
            :disabled="busy"
            aria-label="退出登录"
            title="退出登录"
            @click="submitLogout"
          >
            <el-icon><SwitchButton /></el-icon>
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
          <SkeletonShimmer variant="inline" :rows="2" />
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
      <section class="auth-panel" :class="{ 'is-registering': registering }" aria-labelledby="login-title">
        <div class="panel-heading">
          <div class="login-logo"><img :src="hostedLogo" alt="" @error="useLocalLogo" /><strong>TaskFlow</strong></div>
          <h1 id="login-title">{{ registering ? "创建你的账号" : "欢迎回来" }}</h1>
          <p class="auth-subtitle">{{ registering ? "注册后即可进入团队工作区" : "登录并继续管理团队任务" }}</p>
          <p v-if="registering" class="auth-register-note">创建个人账号后，你可以加入团队项目并与成员协作。</p>
        </div>
        <div v-pill-glider class="auth-mode-switch" role="tablist" aria-label="账号操作">
          <button type="button" role="tab" :aria-selected="!registering" :class="{ active: !registering }" :disabled="busy" @click="setRegistrationMode(false)">登录</button>
          <button type="button" role="tab" :aria-selected="registering" :class="{ active: registering }" :disabled="busy" @click="setRegistrationMode(true)">注册账号</button>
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
          <template v-if="registering">
            <label class="field-label" for="nickname">昵称</label>
            <el-input
              id="nickname"
              v-model="loginForm.nickname"
              name="nickname"
              autocomplete="nickname"
              placeholder="输入昵称"
              required
              :disabled="busy"
            />
          </template>
          <label class="field-label" for="password">密码</label>
          <el-input
            :key="registering ? 'new-password' : 'current-password'"
            id="password"
            v-model="loginForm.password"
            name="password"
            type="password"
            :autocomplete="registering ? 'new-password' : 'current-password'"
            show-password
            :placeholder="registering ? '至少 8 个字符' : '输入密码'"
            required
            :disabled="busy"
          />
          <template v-if="registering">
            <label class="field-label" for="confirm-password">确认密码</label>
            <el-input
              id="confirm-password"
              v-model="loginForm.confirmPassword"
              name="confirm-password"
              type="password"
              autocomplete="new-password"
              show-password
              placeholder="再次输入密码"
              required
              :disabled="busy"
            />
          </template>
          <div v-else class="form-options">
            <el-checkbox v-model="loginForm.rememberMe" :disabled="busy">
              记住我 7 天
            </el-checkbox>
          </div>
          <SubmitButton
            class="primary-action"
            block
            data-fc-magnetic
            native-type="submit"
            :loading="busy"
            :error="error"
          >
            {{ registering ? "注册并登录" : "登录" }}
          </SubmitButton>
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
          <SubmitButton
            class="primary-action"
            native-type="submit"
            :loading="busy"
            :error="error"
          >
            更新密码
          </SubmitButton>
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
        @back="navigateTo('my')"
        @session-expired="expireSession"
      />
    </main>
    <main v-else class="workspace-main">
      <Transition name="route" mode="out-in" appear @enter="animatePageContent" @before-leave="clipStage" @after-enter="unclipStage">
      <div :key="page" class="route-stage" :style="{ '--route-dir': routeDirection }">
      <section v-if="page === 'my'" class="my-tasks-page">
        <div class="page-section-heading">
          <div><p class="section-kicker">个人工作台</p><h1>我的任务</h1></div>
          <el-button :icon="Refresh" circle aria-label="刷新任务" title="刷新任务" :loading="myTasksLoading" @click="loadMyTasks" />
        </div>
        <div class="task-summary-strip">
          <span><strong><AnimatedNumber :value="visibleMyTasks.filter(task => task.status !== 'DONE').length" :duration="420" /></strong> 未完成</span>
          <span><i class="summary-dot doing"></i><strong><AnimatedNumber :value="visibleMyTasks.filter(task => task.status === 'DOING').length" :duration="420" /></strong> 进行中</span>
          <span><i class="summary-dot done"></i><strong><AnimatedNumber :value="visibleMyTasks.filter(task => task.status === 'DONE').length" :duration="420" /></strong> 已完成</span>
        </div>
        <el-radio-group v-model="myTaskMode" v-pill-glider class="page-segment">
          <el-radio-button value="assigned">我负责的</el-radio-button>
          <el-radio-button value="created">我创建的</el-radio-button>
        </el-radio-group>
        <SkeletonShimmer v-if="myTasksLoading" variant="task-rows" :rows="5" />
        <el-alert v-else-if="myTasksError" :title="myTasksError" type="error" :closable="false" show-icon />
        <el-empty v-else-if="visibleMyTasks.length === 0" description="暂无相关任务" />
        <div v-else class="my-task-list">
          <section v-for="group in groupedMyTasks" :key="group.key" class="my-task-group">
            <h2 :class="`group-${group.key}`">{{ group.title }} <span>{{ group.items.length }}</span></h2>
            <button v-for="task in group.items" :key="`${task.projectId}-${task.id}`" v-spotlight="{ tilt: 0, intensity: 0.75, size: 260 }" class="my-task-row" @click="taskDrawer = task">
              <span class="my-task-status" :class="`is-${task.status.toLowerCase()}`"></span>
              <span class="my-task-copy"><strong>{{ task.title }}</strong><small>{{ task.projectName }}</small></span>
              <span class="task-priority" :class="`priority-${task.priority.toLowerCase()}`">{{ ({HIGH:'高优先级',MEDIUM:'中优先级',LOW:'低优先级'})[task.priority] }}</span>
              <time class="task-due">{{ task.dueAt ? task.dueAt.slice(0, 10).replaceAll('-', '/') : '无截止日期' }}</time>
              <el-tag round>{{ statusLabel(task.status) }}</el-tag>
            </button>
          </section>
        </div>
        <Transition name="undo-fade">
          <div v-if="myTaskUndo" class="undo-toast" role="status">
            <span>已移到 {{ statusLabel(myTaskUndo.after.status) }}</span>
            <el-button text type="primary" :disabled="movingMyTaskIds.has(myTaskUndo.after.id)" @click="undoMyTaskMove">撤销</el-button>
          </div>
        </Transition>
      </section>
      <section v-else-if="page === 'projects'" class="projects-index">
        <div class="page-section-heading"><div><p class="section-kicker">团队空间</p><h1>项目</h1></div>
          <el-button class="task-create-button" type="primary" :icon="Plus" data-fc-magnetic @click="openCreateProject">新建项目</el-button>
        </div>
        <el-radio-group :model-value="projectStatus" v-pill-glider class="page-segment" @change="selectProjectStatus">
          <el-radio-button value="ACTIVE">进行中</el-radio-button>
          <el-radio-button value="ARCHIVED">已归档</el-radio-button>
        </el-radio-group>
        <SkeletonShimmer v-if="projectsLoading" variant="cards" :rows="6" />
        <el-alert v-else-if="projectsError" :title="projectsError" type="error" :closable="false" show-icon />
        <el-empty v-else-if="projects.length === 0" description="暂无项目" />
        <div v-else class="projects-index-grid">
          <button v-for="project in projects" :key="project.id" v-spotlight="{ tilt: 3.2, intensity: 1, size: 260 }" class="project-index-row" @click="selectProject(project); navigateTo('board')">
            <span class="project-card-top"><span class="project-index-swatch" :style="{ backgroundColor: project.color || '#007AFF' }"><el-icon><Grid /></el-icon></span><span class="project-card-state">{{ project.status === 'ACTIVE' ? '进行中' : '已归档' }}</span></span>
            <span class="project-card-copy"><strong>{{ project.name }}</strong><small>{{ project.description || '暂无项目描述' }}</small></span>
            <span class="project-card-bottom"><span class="project-member-mark">{{ Array.from(project.owner?.nickname || project.owner?.username || '团')[0] }}</span><span>{{ project.memberCount }} 位成员</span><span class="project-card-link">进入项目 →</span></span>
          </button>
        </div>
      </section>
      <section v-else-if="page === 'profile'" class="profile-page">
        <div class="page-section-heading"><h1>个人中心</h1></div>
        <el-alert v-if="feedback" :title="feedback" :type="feedbackType" :closable="false" show-icon />
        <div class="profile-panel">
          <div class="profile-block">
            <h3>个人资料</h3>
            <div class="profile-summary"><span class="account-avatar">{{ initials }}</span><div><strong>{{ displayName }}</strong><small>@{{ session.user.username }}</small></div></div>
          </div>
          <div class="profile-divider" role="separator"></div>
          <div class="profile-block profile-qr-block">
            <div class="access-qr-heading">
              <h3>手机扫码访问</h3>
              <span class="access-qr-badge">30 秒自动刷新</span>
            </div>
            <div class="profile-qr">
              <img v-if="accessQr" :key="accessUrl || 'qr'" :src="accessQr" alt="电脑局域网访问二维码" width="160" height="160" />
              <div v-else class="profile-qr-placeholder">正在生成局域网二维码…</div>
              <div class="profile-qr-meta">
                <strong>{{ accessUrl || "等待电脑局域网地址" }}</strong>
                <p class="access-countdown">{{ accessStatusText }}</p>
                <el-select
                  v-if="accessCandidates.length > 1"
                  class="access-ip-select"
                  size="small"
                  aria-label="选择二维码局域网地址"
                  :model-value="accessSelectedIp"
                  @change="selectAccessIp"
                >
                  <el-option
                    v-for="item in accessCandidates"
                    :key="item.ip"
                    :label="formatAccessCandidateLabel(item)"
                    :value="item.ip"
                  />
                </el-select>
                <button class="access-refresh-btn" type="button" :disabled="accessUpdating" @click="refreshAccessQr()">
                  <el-icon><Refresh /></el-icon>
                  <span>{{ accessUpdating ? "正在刷新…" : "立即刷新" }}</span>
                </button>
                <p class="profile-note">{{ accessHint }}</p>
              </div>
            </div>
          </div>
          <div class="profile-divider" role="separator"></div>
          <form class="profile-password-form" @submit.prevent="submitPasswordChange">
            <h3>修改密码</h3>
            <label class="field-label" for="profile-current-password">当前密码</label>
            <el-input id="profile-current-password" v-model="passwordForm.currentPassword" type="password" show-password autocomplete="current-password" required />
            <label class="field-label" for="profile-new-password">新密码</label>
            <el-input id="profile-new-password" v-model="passwordForm.newPassword" type="password" show-password autocomplete="new-password" required />
            <SubmitButton class="primary-action" native-type="submit" :loading="busy" :error="error">更新密码</SubmitButton>
            <p class="profile-note">修改后其他设备将失效，需重新登录。</p>
          </form>
          <div class="profile-divider" role="separator"></div>
          <div class="profile-block">
            <button class="profile-logout" type="button" :disabled="busy" @click="submitLogout">退出登录</button>
          </div>
        </div>
      </section>
      <section v-else-if="page === 'settings'" class="profile-page">
        <div class="page-section-heading"><h1>项目设置</h1></div>
        <el-select :model-value="selectedProjectId" aria-label="选择项目" placeholder="选择项目"
          @change="selectProject(projects.find((project) => Number(project.id) === Number($event)))">
          <el-option v-for="project in projects" :key="project.id" :label="project.name" :value="project.id" />
        </el-select>
        <el-empty v-if="!currentProject" description="请选择项目查看基本信息" />
        <dl v-else class="project-settings-list"><dt>项目名称</dt><dd>{{ currentProject.name }}</dd><dt>项目描述</dt><dd>{{ currentProject.description || "暂无描述" }}</dd><dt>状态</dt><dd>{{ currentProject.status === "ACTIVE" ? "进行中" : "已归档" }}</dd><dt>成员数</dt><dd>{{ currentProject.memberCount }}</dd></dl>
      </section>
      <section v-else-if="page === 'ai'" class="ai-page">
        <div class="page-section-heading"><h1>AI 协作问答</h1></div>
        <section class="ai-assistant" aria-labelledby="ai-assistant-page-title">
          <div class="ai-assistant-heading"><h2 id="ai-assistant-page-title">任务协作助手</h2><span class="ai-assistant-meta">单轮问答</span></div>
          <form class="ai-assistant-form" @submit.prevent="submitAiQuestion">
            <label class="visually-hidden" for="ai-question-page">任务协作问题</label>
            <el-input id="ai-question-page" v-model="aiQuestion" type="textarea" :rows="3" maxlength="2000" placeholder="输入任务拆解、优先级或协作问题" :disabled="aiBusy" />
            <div class="ai-assistant-form-footer"><span class="ai-assistant-hint">{{ aiQuestionLength }} / 2000</span><SubmitButton class="task-create-button" variant="primary" native-type="submit" :loading="aiBusy" :error="aiError" :disabled="!aiQuestionLength || Boolean(aiQuestionValidationError)">提问</SubmitButton></div>
            <p v-if="aiQuestionValidationError" class="ai-assistant-error" role="status">{{ aiQuestionValidationError }}</p>
          </form>
          <div v-if="!aiAnswer && !aiError" class="ai-page-intro">
            <p class="ai-page-intro-text">不知道从哪里问起？点下面的示例自动填入问题，或直接在下方输入你的协作问题。</p>
            <div class="ai-chip-row">
              <button v-for="sample in aiSamples" :key="sample.label" type="button" class="ai-chip" :disabled="aiBusy" @click="useAiSample(sample.text)">{{ sample.label }}</button>
            </div>
          </div>
          <el-alert v-if="aiError" class="ai-assistant-feedback" :title="aiError" type="warning" :closable="false" show-icon />
          <div v-if="aiAnswer" class="ai-assistant-answer" aria-live="polite"><div class="ai-assistant-answer-heading"><span>回答</span><span v-if="aiModel">模型 {{ aiModel }}</span></div><p>{{ aiAnswer }}</p></div>
        </section>
      </section>
      <section v-else-if="page === 'notifications'" class="notifications-page" aria-labelledby="notifications-title">
        <div class="page-section-heading"><h1 id="notifications-title">通知中心</h1></div>
        <div class="notification-toolbar">
          <el-radio-group
            v-pill-glider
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
          <SkeletonShimmer variant="task-rows" :rows="4" />
        </div>
        <el-empty
          v-else-if="notifications.length === 0 && !notificationError"
          description="暂无通知"
        />
        <ul v-else-if="notifications.length" class="notification-list" aria-label="通知列表">
          <li
            v-for="notification in notifications"
            :key="notification.id"
            v-spotlight="{ tilt: 0, intensity: 0.6, size: 280 }"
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
      </section>
      <div v-else-if="page === 'board'" class="workspace-layout">
        <div class="board-project-switch"><el-select :model-value="selectedProjectId" aria-label="当前项目" placeholder="选择项目" @change="selectProject(projects.find(project => Number(project.id) === Number($event)))"><el-option v-for="project in projects" :key="project.id" :label="project.name" :value="project.id" /></el-select><div><el-button :icon="Plus" @click="openCreateProject">新建项目</el-button><el-button :icon="User" :disabled="!canAddProjectMember || addProjectMemberBusy" @click="openAddProjectMember">添加成员</el-button></div></div>
        <aside class="project-panel" aria-labelledby="projects-title">
          <div class="project-panel-heading">
            <div>
              <h1 id="projects-title">项目</h1>
            </div>
            <div class="project-panel-actions">
              <span v-if="!projectsLoading" class="project-count">{{ projects.length }}</span>
              <el-tooltip content="创建项目" placement="top">
                <el-button
                  class="project-create-button"
                  aria-label="创建项目"
                  :disabled="createProjectBusy"
                  @click="openCreateProject"
                >
                  <el-icon aria-hidden="true"><Plus /></el-icon>
                  <span>新建</span>
                </el-button>
              </el-tooltip>
              <el-tooltip
                v-if="currentProject?.status === 'ACTIVE'"
                :content="addProjectMemberBusy
                  ? '正在添加'
                  : canAddProjectMember
                    ? '添加成员'
                    : '仅项目负责人可以添加成员'"
                placement="top"
              >
                <span class="project-action-tooltip-target">
                  <el-button
                    class="project-create-button project-member-button"
                    aria-label="添加成员"
                    :title="canAddProjectMember ? '添加成员' : '仅项目负责人可以添加成员'"
                    :disabled="!canAddProjectMember || addProjectMemberBusy"
                    @click="openAddProjectMember"
                  >
                    <el-icon aria-hidden="true"><User /></el-icon>
                    <span>成员</span>
                  </el-button>
                </span>
              </el-tooltip>
            </div>
          </div>
          <el-radio-group
            v-pill-glider
            class="project-status-toggle"
            :model-value="projectStatus"
            aria-label="项目状态"
            @change="selectProjectStatus"
          >
            <el-radio-button value="ACTIVE">进行中</el-radio-button>
            <el-radio-button value="ARCHIVED">已归档</el-radio-button>
          </el-radio-group>

          <div v-if="projectsLoading" class="project-loading" aria-live="polite">
            <SkeletonShimmer variant="rows" :rows="5" />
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

        <section v-if="page === 'board' && selectedProjectId" class="board-panel" aria-labelledby="board-title">
          <template v-if="currentProject">
            <header class="board-heading">
              <div class="board-title-group">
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
              <div class="board-heading-actions">
                <el-button
                  v-if="currentProject.status === 'ACTIVE'"
                  class="task-create-button"
                  aria-label="新建任务"
                  type="primary"
                  data-fc-magnetic
                  :disabled="boardLoading"
                  @click="openCreateTask"
                >
                  <el-icon aria-hidden="true"><Plus /></el-icon>
                  <span>新建任务</span>
                </el-button>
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
              </div>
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

            <details class="ai-assistant board-assistant">
              <summary>任务协作助手</summary>
              <div class="ai-assistant-heading">
                <div>
                  <p class="eyebrow">TASK ASSISTANT</p>
                  <h2 id="ai-assistant-title">任务协作助手</h2>
                </div>
                <span class="ai-assistant-meta">单轮问答</span>
              </div>
              <form class="ai-assistant-form" @submit.prevent="submitAiQuestion">
                <label class="visually-hidden" for="ai-question">任务协作问题</label>
                <el-input
                  id="ai-question"
                  v-model="aiQuestion"
                  type="textarea"
                  :autosize="{ minRows: 2, maxRows: 5 }"
                  maxlength="2000"
                  placeholder="例如：如何把这个项目拆成今天可以完成的三项任务？"
                  :disabled="aiBusy"
                  aria-describedby="ai-question-hint"
                />
                <div class="ai-assistant-form-footer">
                  <span id="ai-question-hint" class="ai-assistant-hint">
                    {{ aiQuestionLength }} / 2000
                  </span>
                  <SubmitButton
                    variant="primary"
                    native-type="submit"
                    :loading="aiBusy"
                    :error="aiError"
                    :disabled="!aiQuestionLength || Boolean(aiQuestionValidationError)"
                  >
                    询问
                  </SubmitButton>
                </div>
              </form>
              <p v-if="aiQuestionValidationError" class="ai-assistant-error" role="status">
                {{ aiQuestionValidationError }}
              </p>
              <el-alert
                v-if="aiError"
                class="ai-assistant-feedback"
                :title="aiError"
                type="warning"
                :closable="false"
                show-icon
              />
              <div v-if="aiAnswer" class="ai-assistant-answer" aria-live="polite">
                <div class="ai-assistant-answer-heading">
                  <span>回答</span>
                  <span v-if="aiModel">模型 {{ aiModel }}</span>
                </div>
                <p>{{ aiAnswer }}</p>
              </div>
            </details>

            <div v-if="boardLoading" class="board-skeleton-host" aria-live="polite">
              <SkeletonShimmer variant="board" />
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
                    <span class="column-count"><AnimatedNumber :value="column.count" :duration="380" :animate-on-mount="true" /></span>
                  </header>
                  <div v-if="column.tasks.length" class="task-list">
                    <article
                      v-for="task in column.tasks"
                      :key="task.id"
                      v-spotlight="{ tilt: 0, intensity: 0.7, size: 240 }"
                      class="task-card"
                      :data-task-id="task.id"
                      :class="{ 'notification-target': Number(task.id) === Number(highlightedTaskId) }"
                    >
                      <div class="task-card-heading">
                        <button class="task-title-link" @click="taskDrawer = { ...task, projectName: currentProject.name, projectStatus: currentProject.status }">{{ task.title }}</button>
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
            <SkeletonShimmer variant="board" />
          </div>
          <el-empty
            v-else-if="!projectsError"
            class="no-project-selected"
            :description="projectStatus === 'ACTIVE' ? '选择一个项目开始查看看板' : '选择一个归档项目查看历史任务'"
          />
        </section>
      </div>
      </div>
      </Transition>
      <Transition name="drawer">
      <div v-if="taskDrawer" class="drawer-overlay" @click.self="taskDrawer = null">
        <section class="task-drawer" role="dialog" aria-modal="true" aria-labelledby="task-drawer-title">
          <header class="task-drawer-heading"><el-button circle aria-label="关闭任务详情" title="关闭" @click="taskDrawer = null">×</el-button><span>任务详情</span></header>
          <div class="task-drawer-body">
            <el-tag round>{{ statusLabel(taskDrawer.status) }}</el-tag>
            <h2 id="task-drawer-title">{{ taskDrawer.title }}</h2>
            <p>{{ taskDrawer.description || "暂无描述" }}</p>
            <dl><dt>所属项目</dt><dd>{{ taskDrawer.projectName || currentProject?.name || "项目" }}</dd><dt>优先级</dt><dd>{{ taskDrawer.priority }}</dd><dt>截止时间</dt><dd>{{ taskDrawer.dueAt || "未设置" }}</dd><dt>版本</dt><dd>v{{ taskDrawer.version }}</dd></dl>
            <label class="field-label" :for="`drawer-status-${taskDrawer.id}`">任务状态</label>
            <el-select :id="`drawer-status-${taskDrawer.id}`" :model-value="taskDrawer.status" aria-label="任务状态"
              :disabled="taskDrawer.projectStatus === 'ARCHIVED' || movingMyTaskIds.has(taskDrawer.id)" @change="moveMyTask(taskDrawer, $event)">
              <el-option v-for="option in statusOptions" :key="option.value" :label="option.label" :value="option.value" />
            </el-select>
            <el-button v-if="currentProject && Number(taskDrawer.projectId) === Number(currentProject.id)" @click="openTaskComments(taskDrawer)">查看评论</el-button>
          </div>
        </section>
      </div>
      </Transition>
      <el-dialog
        v-model="createProjectVisible"
        class="create-project-dialog"
        title="创建项目"
        width="min(480px, calc(100vw - 24px))"
        :close-on-click-modal="!createProjectBusy"
        :close-on-press-escape="!createProjectBusy"
        :show-close="!createProjectBusy"
        destroy-on-close
        @closed="resetCreateProjectDraft"
      >
        <el-alert
          v-if="createProjectError"
          class="create-project-feedback"
          :title="createProjectError"
          type="error"
          :closable="true"
          show-icon
          @close="createProjectError = ''"
        />
        <form class="project-form" @submit.prevent="submitCreateProject">
          <label class="field-label" for="project-name">项目名称</label>
          <el-input
            id="project-name"
            v-model="createProjectDraft.name"
            autocomplete="off"
            maxlength="60"
            required
            :disabled="createProjectBusy"
            aria-describedby="project-name-hint"
          />
          <div class="project-field-meta">
            <span id="project-name-hint">必填，最多 30 个字符</span>
            <span :class="{ over: createProjectNameLength > 30 }">
              {{ createProjectNameLength }} / 30
            </span>
          </div>

          <label class="field-label" for="project-description">项目描述</label>
          <el-input
            id="project-description"
            v-model="createProjectDraft.description"
            type="textarea"
            :autosize="{ minRows: 3, maxRows: 6 }"
            maxlength="4000"
            :disabled="createProjectBusy"
            aria-describedby="project-description-hint"
          />
          <div class="project-field-meta">
            <span id="project-description-hint">选填</span>
            <span :class="{ over: createProjectDescriptionLength > 2000 }">
              {{ createProjectDescriptionLength }} / 2000
            </span>
          </div>

          <fieldset class="project-color-fieldset" :disabled="createProjectBusy">
            <legend class="field-label">项目颜色</legend>
            <div class="project-color-options" role="radiogroup" aria-label="项目颜色">
              <label
                v-for="option in projectColorOptions"
                :key="option.value"
                class="project-color-option"
                :class="{ selected: createProjectDraft.color === option.value }"
              >
                <input
                  v-model="createProjectDraft.color"
                  type="radio"
                  name="project-color"
                  :value="option.value"
                  :aria-label="option.label"
                />
                <span class="project-color-swatch" :style="{ backgroundColor: option.value }">
                  <el-icon v-if="createProjectDraft.color === option.value" aria-hidden="true">
                    <Check />
                  </el-icon>
                </span>
                <span class="visually-hidden">{{ option.label }}</span>
              </label>
            </div>
          </fieldset>
          <p v-if="createProjectValidationError" class="project-validation-message" role="status">
            {{ createProjectValidationError }}
          </p>
          <div class="project-form-actions">
            <el-button :disabled="createProjectBusy" @click="createProjectVisible = false">
              取消
            </el-button>
            <SubmitButton
              native-type="submit"
              :loading="createProjectBusy"
              :error="createProjectError"
              :disabled="Boolean(createProjectValidationError)"
              @state-change="onCreateProjectButtonState"
            >
              创建项目
            </SubmitButton>
          </div>
        </form>
      </el-dialog>
      <el-dialog
        v-model="addProjectMemberVisible"
        class="project-member-dialog"
        title="添加项目成员"
        width="min(440px, calc(100vw - 24px))"
        :close-on-click-modal="!addProjectMemberBusy"
        :close-on-press-escape="!addProjectMemberBusy"
        :show-close="!addProjectMemberBusy"
        destroy-on-close
        @close="closeAddProjectMember"
        @closed="resetAddProjectMemberDraft"
      >
        <p v-if="currentProject" class="project-member-context">{{ currentProject.name }}</p>
        <el-alert
          v-if="addProjectMemberError"
          class="project-member-feedback"
          :title="addProjectMemberError"
          type="error"
          :closable="true"
          show-icon
          @close="addProjectMemberError = ''"
        />
        <el-alert
          v-if="addProjectMemberNotice"
          class="project-member-feedback"
          :title="addProjectMemberNotice"
          type="success"
          :closable="true"
          show-icon
          @close="addProjectMemberNotice = ''"
        />
        <form class="project-member-form" @submit.prevent="submitAddProjectMember">
          <label class="field-label" for="project-member-username">成员用户名</label>
          <el-input
            id="project-member-username"
            v-model="addProjectMemberUsername"
            autocomplete="off"
            required
            :disabled="addProjectMemberBusy"
            aria-describedby="project-member-username-hint"
          />
          <div class="project-field-meta">
            <span id="project-member-username-hint">用户名</span>
            <span :class="{ over: addProjectMemberUsernameLength > 64 }">
              {{ addProjectMemberUsernameLength }} / 64
            </span>
          </div>
          <p
            v-if="addProjectMemberValidationError"
            class="project-validation-message"
            role="status"
          >
            {{ addProjectMemberValidationError }}
          </p>
          <div class="project-form-actions">
            <el-button :disabled="addProjectMemberBusy" @click="closeAddProjectMember">
              取消
            </el-button>
            <SubmitButton
              native-type="submit"
              :loading="addProjectMemberBusy"
              :error="addProjectMemberError"
              :disabled="!canAddProjectMember
                || !normalizedAddProjectMemberUsername
                || Boolean(addProjectMemberValidationError)"
            >
              添加成员
            </SubmitButton>
          </div>
        </form>
      </el-dialog>
      <el-dialog
        v-model="createTaskVisible"
        class="create-task-dialog"
        title="新建任务"
        width="min(520px, calc(100vw - 24px))"
        :close-on-click-modal="!createTaskBusy"
        :close-on-press-escape="!createTaskBusy"
        :show-close="!createTaskBusy"
        destroy-on-close
        @close="closeCreateTask"
      >
        <p v-if="currentProject" class="project-member-context">{{ currentProject.name }}</p>
        <el-alert
          v-if="createTaskError"
          class="create-task-feedback"
          :title="createTaskError"
          type="error"
          :closable="true"
          show-icon
          @close="createTaskError = ''"
        />
        <div v-if="createTaskMembersLoading" class="create-task-members-loading" aria-live="polite">
          <SkeletonShimmer variant="rows" :rows="2" />
        </div>
        <form v-else class="project-form task-create-form" @submit.prevent="submitCreateTask">
          <label class="field-label" for="task-title">任务标题</label>
          <el-input
            id="task-title"
            v-model="createTaskDraft.title"
            autocomplete="off"
            required
            :disabled="createTaskBusy || createTaskMembers.length === 0"
            aria-describedby="task-title-hint"
          />
          <div class="project-field-meta">
            <span id="task-title-hint">必填，最多 100 个字符</span>
            <span :class="{ over: createTaskTitleLength > 100 }">
              {{ createTaskTitleLength }} / 100
            </span>
          </div>

          <label class="field-label" for="task-description">任务描述</label>
          <el-input
            id="task-description"
            v-model="createTaskDraft.description"
            type="textarea"
            :autosize="{ minRows: 3, maxRows: 6 }"
            :disabled="createTaskBusy || createTaskMembers.length === 0"
            aria-describedby="task-description-hint"
          />
          <div class="project-field-meta">
            <span id="task-description-hint">选填</span>
            <span :class="{ over: createTaskDescriptionLength > 2000 }">
              {{ createTaskDescriptionLength }} / 2000
            </span>
          </div>

          <label class="field-label" for="task-priority">优先级</label>
          <el-select
            id="task-priority"
            v-model="createTaskDraft.priority"
            :disabled="createTaskBusy || createTaskMembers.length === 0"
          >
            <el-option
              v-for="option in taskPriorityOptions"
              :key="option.value"
              :label="option.label"
              :value="option.value"
            />
          </el-select>

          <label class="field-label" for="task-assignees">负责人</label>
          <el-select
            id="task-assignees"
            v-model="createTaskDraft.assigneeUserIds"
            multiple
            collapse-tags
            :max-collapse-tags="2"
            :multiple-limit="5"
            :loading="createTaskMembersLoading"
            :disabled="createTaskBusy || createTaskMembers.length === 0"
            placeholder="选择项目成员"
            aria-label="选择任务负责人"
          >
            <el-option
              v-for="member in createTaskMembers"
              :key="member.userId"
              :label="member.nickname || member.username"
              :value="Number(member.userId)"
            />
          </el-select>
          <p class="task-create-note">新任务默认进入“待处理”，最多分派给 5 位项目成员。</p>
          <p v-if="createTaskValidationError" class="project-validation-message" role="status">
            {{ createTaskValidationError }}
          </p>
          <div class="project-form-actions">
            <el-button :disabled="createTaskBusy" @click="closeCreateTask">
              取消
            </el-button>
            <SubmitButton
              native-type="submit"
              :loading="createTaskBusy"
              :error="createTaskError"
              :disabled="createTaskMembersLoading
                || createTaskMembers.length === 0
                || !normalizedCreateTaskTitle
                || Boolean(createTaskValidationError)"
              @state-change="onCreateTaskButtonState"
            >
              创建任务
            </SubmitButton>
          </div>
        </form>
      </el-dialog>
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
          <SkeletonShimmer variant="comments" :rows="3" />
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
                <HoldToDelete
                  v-if="canDeleteComment(comment)"
                  :busy="deletingCommentIds.has(comment.id)"
                  :disabled="commentsSaving || deletingCommentIds.size > 0"
                  label="删除"
                  @confirm="confirmCommentDelete(comment)"
                />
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
            <SubmitButton
              native-type="submit"
              :loading="commentsSaving"
              :error="commentsError"
              :disabled="commentDraftLength < 1 || commentDraftLength > 500 || deletingCommentIds.size > 0"
            >
              {{ editingCommentId ? "保存修改" : "发布评论" }}
            </SubmitButton>
          </div>
        </form>
        <p v-else class="comment-readonly-note">归档项目仅可查看评论。</p>
      </el-dialog>
    </main>

    <nav v-if="workspaceVisible" class="compact-navigation" aria-label="页面导航">
      <button v-for="item in [{id:'my',name:'任务',icon:Check},{id:'projects',name:'项目',icon:Grid},{id:'board',name:'看板',icon:Grid},{id:'ai',name:'AI',icon:MagicStick},{id:'profile',name:'我的',icon:User}]" :key="item.id" :class="{active:page === item.id}" @click="navigateTo(item.id)"><el-icon><component :is="item.icon" /></el-icon><span>{{ item.name }}</span></button>
    </nav>
    <footer class="page-footer">
      <span>TaskFlow</span>
      <span class="footer-mark" aria-hidden="true">●</span>
      <span>{{ phase === "authenticated" ? "团队项目" : "账号验证" }}</span>
    </footer>
  </div>
</template>
