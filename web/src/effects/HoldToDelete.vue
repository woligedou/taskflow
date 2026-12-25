<script setup>
// FeelCurve hold-to-delete 同源长按确认删除
// - holdMs=1500 线性 rAF 计时，直接写 stroke-dashoffset（pathLength=100）与底色 scaleX，不走响应式每帧更新；
// - 松手 / 移出 / pointercancel / keyup / Esc 调 cancel()，按剩余比例在 resetMs=180ms 内退回；
// - 再次按住从当前剩余比例继续；完成帧只触发一次 confirm；
// - 键盘 Space/Enter 按住计时、keyup 取消、阻止 click 触发；Esc 作废；
// - reduced-motion 下只压缩视觉回退过渡，绝不缩短 1.5s 安全计时；
// - 卸载清理 rAF、timer 和 window 监听。
import { computed, onBeforeUnmount, onMounted, ref } from "vue";
import { onReducedMotionChange, prefersReducedMotion } from "./motion-core.js";

const props = defineProps({
  holdMs: { type: Number, default: 1500 },
  resetMs: { type: Number, default: 180 },
  ringWidth: { type: Number, default: 2.5 },
  busy: { type: Boolean, default: false },
  disabled: { type: Boolean, default: false },
  label: { type: String, default: "删除" },
  holdingLabel: { type: String, default: "松手取消" },
  doneLabel: { type: String, default: "已删除" },
});

const emit = defineEmits(["confirm"]);

const btnRef = ref(null);
const ringRectRef = ref(null);
const fillRef = ref(null);

// SVG viewBox 跟随按钮实测像素尺寸，保证胶囊描边永远等宽不变形
const viewW = ref(76);
const viewH = ref(30);
const holding = ref(false);
const completed = ref(false);
const reduceMotion = ref(prefersReducedMotion());

let rafId = 0;
let startAt = 0;
let progress = 0; // 0..1
let activePointerId = null;
let resetTimer = 0;
let doneResetTimer = 0;
let keyboardHolding = false;
let disposed = false;

const displayLabel = computed(() => {
  if (props.busy) return "删除中";
  if (completed.value) return props.doneLabel;
  if (holding.value) return props.holdingLabel;
  return props.label;
});

const pad = 4;
const rectW = computed(() => Math.max(12, viewW.value - pad * 2));
const rectH = computed(() => Math.max(10, viewH.value - pad * 2));
const rectRx = computed(() => rectH.value / 2);

function writeProgress(p, withTransition = false) {
  progress = Math.max(0, Math.min(1, p));
  const offset = (100 - progress * 100).toFixed(3);
  if (ringRectRef.value) {
    ringRectRef.value.style.transition = withTransition && !reduceMotion.value
      ? `stroke-dashoffset ${props.resetMs}ms cubic-bezier(0.2, 0.8, 0.2, 1)`
      : "none";
    ringRectRef.value.style.strokeDashoffset = offset;
  }
  if (fillRef.value) {
    fillRef.value.style.transition = withTransition && !reduceMotion.value
      ? `transform ${props.resetMs}ms cubic-bezier(0.2, 0.8, 0.2, 1)`
      : "none";
    fillRef.value.style.transform = `scaleX(${progress.toFixed(4)})`;
  }
}

function clearReset() {
  clearTimeout(resetTimer);
  resetTimer = 0;
}

function tick(now) {
  if (disposed || !holding.value) return;
  const elapsed = now - startAt;
  const p = elapsed / props.holdMs;
  if (p >= 1) {
    progress = 1;
    writeProgress(1, false);
    holding.value = false;
    completed.value = true;
    cleanupGlobalListeners();
    emit("confirm");
    clearTimeout(doneResetTimer);
    doneResetTimer = setTimeout(() => {
      // 若父组件刷新后该条仍在（例如网络失败保留），允许再次长按
      if (!props.busy) {
        completed.value = false;
        writeProgress(0, true);
      }
    }, 1200);
    return;
  }
  writeProgress(p, false);
  rafId = requestAnimationFrame(tick);
}

function startHold() {
  if (disposed || props.disabled || props.busy || holding.value) return;
  clearReset();
  clearTimeout(doneResetTimer);
  completed.value = false;
  holding.value = true;
  // 从当前进度继续（初次为 0）
  startAt = performance.now() - progress * props.holdMs;
  writeProgress(progress, false);
  cancelAnimationFrame(rafId);
  rafId = requestAnimationFrame(tick);
  bindGlobalListeners();
}

function cancelHold() {
  if (!holding.value) return;
  holding.value = false;
  cancelAnimationFrame(rafId);
  rafId = 0;
  keyboardHolding = false;
  activePointerId = null;
  cleanupGlobalListeners();
  writeProgress(0, true);
  clearReset();
  resetTimer = setTimeout(() => {
    writeProgress(0, false);
  }, reduceMotion.value ? 0 : props.resetMs + 40);
}

function measure() {
  const el = btnRef.value;
  if (!el) return;
  const r = el.getBoundingClientRect();
  if (r.width > 0) viewW.value = r.width;
  if (r.height > 0) viewH.value = r.height;
}

function onPointerDown(event) {
  if (event.button !== undefined && event.button !== 0) return;
  measure();
  activePointerId = event.pointerId;
  startHold();
}

function onPointerMove(event) {
  if (!holding.value || activePointerId !== event.pointerId) return;
  const el = btnRef.value;
  if (!el) return;
  const r = el.getBoundingClientRect();
  const margin = 10; // 允许 10px 抖动容差，滑出 10px 以外立即取消
  if (
    event.clientX < r.left - margin ||
    event.clientX > r.right + margin ||
    event.clientY < r.top - margin ||
    event.clientY > r.bottom + margin
  ) {
    cancelHold();
  }
}

function onPointerUpOrCancel(event) {
  if (activePointerId !== null && event.pointerId !== undefined && event.pointerId !== activePointerId) return;
  cancelHold();
}

function onPointerLeave() {
  // 鼠标移出按钮即取消（安全）
  if (activePointerId !== null) cancelHold();
}

function onKeyDown(event) {
  if (event.key === "Escape") {
    if (holding.value) {
      event.preventDefault();
      cancelHold();
    }
    return;
  }
  if (event.key !== " " && event.key !== "Enter") return;
  // 阻止 Space/Enter 默认触发 click（删除只由长按完成触发）
  event.preventDefault();
  if (event.repeat || keyboardHolding) return;
  keyboardHolding = true;
  startHold();
}

function onKeyUp(event) {
  if (event.key !== " " && event.key !== "Enter") return;
  if (keyboardHolding) {
    event.preventDefault();
    cancelHold();
  }
}

function onClick(event) {
  // 任何时候单击都不执行删除
  event.preventDefault();
  event.stopPropagation();
}

function onWindowBlur() {
  if (holding.value) cancelHold();
}

function bindGlobalListeners() {
  window.addEventListener("pointerup", onPointerUpOrCancel, { passive: true });
  window.addEventListener("pointercancel", onPointerUpOrCancel, { passive: true });
  window.addEventListener("pointermove", onPointerMove, { passive: true });
  window.addEventListener("keydown", onGlobalEsc);
  window.addEventListener("blur", onWindowBlur);
}

function cleanupGlobalListeners() {
  window.removeEventListener("pointerup", onPointerUpOrCancel);
  window.removeEventListener("pointercancel", onPointerUpOrCancel);
  window.removeEventListener("pointermove", onPointerMove);
  window.removeEventListener("keydown", onGlobalEsc);
  window.removeEventListener("blur", onWindowBlur);
}

function onGlobalEsc(event) {
  if (event.key === "Escape" && holding.value) {
    event.preventDefault();
    cancelHold();
  }
}

let resizeObserver = null;
let disposeMq = () => {};

onMounted(() => {
  measure();
  requestAnimationFrame(measure);
  if (typeof ResizeObserver !== "undefined" && btnRef.value) {
    resizeObserver = new ResizeObserver(measure);
    resizeObserver.observe(btnRef.value);
  }
  disposeMq = onReducedMotionChange((matches) => {
    reduceMotion.value = matches;
  });
});

onBeforeUnmount(() => {
  disposed = true;
  holding.value = false;
  cancelAnimationFrame(rafId);
  clearReset();
  clearTimeout(doneResetTimer);
  cleanupGlobalListeners();
  resizeObserver?.disconnect();
  disposeMq();
});
</script>

<template>
  <button
    ref="btnRef"
    type="button"
    class="fc-hold-delete"
    :class="{
      'is-holding': holding,
      'is-done': completed || busy,
      'is-disabled': disabled || busy,
    }"
    :style="{ '--fc-hd-ring-w': `${ringWidth}px` }"
    :disabled="disabled || busy"
    :aria-label="`长按 ${holdMs / 1000} 秒确认${label}，松手取消`"
    :aria-busy="holding || busy ? 'true' : undefined"
    title="按住 1.5 秒确认删除，松手取消"
    data-fc-no-physics
    @pointerdown="onPointerDown"
    @pointerleave="onPointerLeave"
    @pointercancel="onPointerUpOrCancel"
    @keydown="onKeyDown"
    @keyup="onKeyUp"
    @click="onClick"
    @contextmenu.prevent
  >
    <span ref="fillRef" class="fc-hd-fill" aria-hidden="true"></span>
    <span class="fc-hd-label">{{ displayLabel }}</span>
    <svg
      class="fc-hd-ring"
      :width="viewW"
      :height="viewH"
      :viewBox="`0 0 ${viewW} ${viewH}`"
      aria-hidden="true"
    >
      <rect
        ref="ringRectRef"
        :x="pad"
        :y="pad"
        :width="rectW"
        :height="rectH"
        :rx="rectRx"
        fill="none"
        stroke="currentColor"
        :stroke-width="ringWidth"
        pathLength="100"
        stroke-dasharray="100"
        stroke-dashoffset="100"
      />
    </svg>
  </button>
</template>

<style scoped>
.fc-hold-delete {
  position: relative;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  box-sizing: border-box;
  height: 28px;
  min-height: 28px;
  padding: 0 11px;
  border: 0;
  border-radius: 999px;
  background: rgba(255, 59, 48, 0.07);
  color: #d70015;
  font-size: 12px;
  font-weight: 500;
  font-family: inherit;
  cursor: pointer;
  -webkit-tap-highlight-color: transparent;
  touch-action: none;
  user-select: none;
  -webkit-user-select: none;
  transition: background-color 180ms ease, color 180ms ease, transform 180ms ease;
  outline: none;
}

.fc-hold-delete:hover:not(.is-disabled) {
  background: rgba(255, 59, 48, 0.12);
}

.fc-hold-delete:focus-visible {
  outline: 2px solid rgba(255, 59, 48, 0.5);
  outline-offset: 3px;
}

.fc-hold-delete.is-holding {
  background: rgba(255, 59, 48, 0.14);
}

.fc-hold-delete.is-done {
  background: rgba(52, 199, 89, 0.16);
  color: #1c9a3e;
  cursor: default;
}

.fc-hold-delete.is-disabled:not(.is-done) {
  opacity: 0.45;
  cursor: not-allowed;
}

.fc-hd-fill {
  position: absolute;
  inset: 0;
  border-radius: inherit;
  background: rgba(255, 59, 48, 0.22);
  transform: scaleX(0);
  transform-origin: 0 50%;
  pointer-events: none;
  z-index: 1;
}

.fc-hd-label {
  position: relative;
  z-index: 2;
  pointer-events: none;
  white-space: nowrap;
  font-variant-numeric: tabular-nums;
}

.fc-hd-ring {
  position: absolute;
  inset: 0;
  margin: auto;
  pointer-events: none;
  overflow: visible;
  z-index: 3;
}

.fc-hd-ring rect {
  transition: none;
}
</style>
