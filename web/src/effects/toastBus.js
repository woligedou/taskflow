// 轻量 Toast 事件总线（模块级单例）：任何组件或纯函数模块都能直接 pushToast，无需层层传 prop。
// 参数与行为同源 FeelCurve toast-exit（ToastStack）：
// - maxVisible 默认 3；相同文案去重（已存在同文案时刷新排序到末尾而不堆叠重复项）；
// - 槽位固定，退出项保留原槽位（exiting=true）直到动画结束才真正移除，其余槽位不重排；
// - 退出时冻结文案快照，防止外部数据清空后飞出框变空白。

import { reactive } from "vue";

export const TOAST_DEFAULTS = {
  maxVisible: 3,
  enterMs: 220,
  exitMs: 190,
  height: 44,
  gap: 8,
  inset: 24,
  width: 280,
  timeout: 2600,
};

export const toastState = reactive({
  items: [],
  ...TOAST_DEFAULTS,
});

let seed = 0;
const timers = new Map();

function clearItemTimers(id) {
  const entry = timers.get(id);
  if (entry) {
    clearTimeout(entry.stayTimer);
    clearTimeout(entry.exitTimer);
    clearTimeout(entry.guardTimer);
    timers.delete(id);
  }
}

function beginExit(id, immediate = false) {
  const item = toastState.items.find((entry) => entry.id === id);
  if (!item || item.exiting) return;
  item.exiting = true;
  item.frozenMessage = item.message; // 退出期间冻结文案快照
  const entry = timers.get(id) || {};
  clearTimeout(entry.stayTimer);
  entry.exitTimer = setTimeout(() => finalizeExit(id), immediate ? 0 : toastState.exitMs);
  entry.guardTimer = setTimeout(() => finalizeExit(id), toastState.exitMs + 400);
  timers.set(id, entry);
}

function finalizeExit(id) {
  clearItemTimers(id);
  const index = toastState.items.findIndex((entry) => entry.id === id);
  if (index !== -1) toastState.items.splice(index, 1);
}

function activeList() {
  return toastState.items.filter((item) => !item.exiting);
}

export function pushToast(message, options = {}) {
  const text = String(message ?? "").trim();
  if (!text) return null;
  const kind = typeof options === "string" ? options : (options.kind || "success");
  const duration = typeof options === "object" && Number.isFinite(options.timeout)
    ? options.timeout
    : toastState.timeout;

  // 同文案去重：若活跃项中已有同文案，重置其停留计时并置顶更新，不重复堆叠
  const existing = activeList().find((item) => item.message === text);
  if (existing) {
    const oldIndex = toastState.items.findIndex((item) => item.id === existing.id);
    if (oldIndex !== -1) toastState.items.splice(oldIndex, 1);
    existing.slot = null;
    toastState.items.push(existing);
    reassignSlots();
    const entry = timers.get(existing.id) || {};
    clearTimeout(entry.stayTimer);
    entry.stayTimer = setTimeout(() => beginExit(existing.id), duration);
    timers.set(existing.id, entry);
    return existing.id;
  }

  // 槽位已满（含正在退出的保留槽位不超过 maxVisible + 少量缓冲）时，最早一条非退出项让位退场
  const active = activeList();
  if (active.length >= toastState.maxVisible) {
    beginExit(active[0].id);
  }

  const id = ++seed;
  toastState.items.push({
    id,
    message: text,
    frozenMessage: text,
    kind: ["success", "error", "warning", "info"].includes(kind) ? kind : "info",
    actionText: typeof options === "object" ? options.actionText || "" : "",
    onAction: typeof options === "object" ? options.onAction : null,
    slot: null,
    exiting: false,
  });
  reassignSlots();

  const entry = { stayTimer: null, exitTimer: null, guardTimer: null };
  if (duration > 0) entry.stayTimer = setTimeout(() => beginExit(id), duration);
  timers.set(id, entry);
  return id;
}

// 槽位固定分配：已分配槽位的不变；只在 0..maxVisible-1 内分配最小空闲槽位。
// 若极端连点导致槽位全被（含正在退出的）占用，则让最早一条退场并立即释放其槽位，绝不重叠出界。
function reassignSlots() {
  const cap = Math.max(1, toastState.maxVisible);
  const used = new Set(toastState.items.filter((i) => i.slot !== null && i.slot < cap).map((i) => i.slot));
  for (const item of toastState.items) {
    if (item.slot !== null && item.slot < cap) continue;
    let candidate = 0;
    while (candidate < cap && used.has(candidate)) candidate += 1;
    if (candidate >= cap) {
      // 找一个正在退出的槽位立即回收；没有再让最早的一条立即退场回收
      let victim = toastState.items.find((i) => i.exiting);
      if (!victim) {
        victim = toastState.items.find((i) => !i.exiting);
        if (victim) {
          // 先标退出避免后续重复选中
          victim.exiting = true;
        }
      }
      if (victim) {
        finalizeExit(victim.id);
        candidate = Number.isInteger(victim.slot) && victim.slot < cap ? victim.slot : 0;
      } else {
        candidate = 0;
      }
    }
    item.slot = candidate;
    used.add(candidate);
  }
}

export function dismissToast(id, immediate = false) {
  beginExit(id, immediate);
}

export function toastNotifyComplete(id) {
  // 动画结束回调（来自 ToastStack 内 animationend）：确保对应槽位释放
  finalizeExit(id);
}

export function clearAllToasts() {
  for (const id of Array.from(timers.keys())) clearItemTimers(id);
  toastState.items.splice(0, toastState.items.length);
}
