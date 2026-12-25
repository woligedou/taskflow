<script setup>
// FeelCurve submit-button 三段变形：同源状态机与时长
// idle -> shrinking(300ms 标签收起) -> loading(由真实接口 Promise / loading prop 驱动) -> success / error(驻留 900ms 回 idle)
// 关键适配：
// 1) 接真实接口，绝不固定 760ms 假成功——loading 未结束就保持虚线环（仅设最短展示 minLoadMs 防一闪而过）；
// 2) 宽度在点击/加载开始时锁死为当前实测宽度，动画期间不撑开不缩窄，结束后释放；
// 3) 动画期间不设原生 disabled（保留键盘焦点），用 click/keydown preventDefault + aria-disabled 防连点；
//    外层 form 回车重复提交由原有 submitXxx 内的 busy ref 防重兜底；
// 4) reduced-motion 下不旋转、不缩放，直接以静态颜色/图标呈现状态。
import { computed, onBeforeUnmount, onMounted, ref, useSlots, watch } from "vue";
import { onReducedMotionChange, prefersReducedMotion } from "./motion-core.js";

const props = defineProps({
  loading: { type: Boolean, default: false },
  disabled: { type: Boolean, default: false },
  error: { type: String, default: "" },
  nativeType: { type: String, default: "submit" },
  variant: { type: String, default: "primary" }, // primary | plain
  size: { type: String, default: "default" }, // default | large | small
  block: { type: Boolean, default: false },
  minLoadMs: { type: Number, default: 560 },
  shrinkMs: { type: Number, default: 300 },
  checkMs: { type: Number, default: 280 },
  bounceMs: { type: Number, default: 460 },
  holdMs: { type: Number, default: 900 },
  label: { type: String, default: "" },
});

const emit = defineEmits(["click", "state-change"]);
const slots = useSlots();

const btnRef = ref(null);
const phase = ref("idle"); // idle | shrinking | loading | success | error
const lockWidth = ref(null);
const reduceMotion = ref(prefersReducedMotion());

let shrinkTimer = 0;
let finishTimer = 0;
let resetTimer = 0;
let runToken = 0;
let loadStartAt = 0;
let finishedWhileShrinking = false;

const busyPhase = computed(() => phase.value === "shrinking" || phase.value === "loading");
const isReduced = computed(() => reduceMotion.value);

const statusText = computed(() => {
  if (phase.value === "loading" || phase.value === "shrinking") return "正在处理，请稍候";
  if (phase.value === "success") return "已完成";
  if (phase.value === "error") return "未能完成，请查看提示";
  return "";
});

const styleVars = computed(() => ({
  "--sb-shrink": `${props.shrinkMs}ms`,
  "--sb-check": `${props.checkMs}ms`,
  "--sb-bounce": `${props.bounceMs}ms`,
  ...(lockWidth.value !== null ? { width: `${lockWidth.value}px`, minWidth: `${lockWidth.value}px` } : {}),
}));

function clearTimers() {
  clearTimeout(shrinkTimer);
  clearTimeout(finishTimer);
  clearTimeout(resetTimer);
  shrinkTimer = 0;
  finishTimer = 0;
  resetTimer = 0;
}

function lockCurrentWidth() {
  const el = btnRef.value;
  if (el) lockWidth.value = Math.round(el.getBoundingClientRect().width);
}

function finish() {
  if (!props.loading && phase.value !== "idle" && phase.value !== "success" && phase.value !== "error") {
    phase.value = props.error ? "error" : "success";
    resetTimer = setTimeout(() => {
      lockWidth.value = null;
      phase.value = props.loading ? "loading" : "idle";
    }, props.holdMs);
  }
}

function onLoadingStart() {
  clearTimers();
  const token = ++runToken;
  lockCurrentWidth();
  finishedWhileShrinking = false;
  loadStartAt = performance.now();

  if (reduceMotion.value) {
    phase.value = "loading";
    return;
  }
  phase.value = "shrinking";
  shrinkTimer = setTimeout(() => {
    if (token !== runToken) return;
    phase.value = "loading";
    if (finishedWhileShrinking) finish();
  }, props.shrinkMs);
}

watch(() => props.loading, (next, prev) => {
  if (next && !prev) {
    onLoadingStart();
  } else if (!next && prev) {
    const token = runToken;
    if (phase.value === "idle" || phase.value === "success" || phase.value === "error") return;
    const elapsed = performance.now() - loadStartAt;
    const wait = reduceMotion.value ? 0 : Math.max(0, props.minLoadMs - elapsed);
    clearTimeout(finishTimer);
    finishTimer = setTimeout(() => {
      if (token !== runToken) return;
      finishedWhileShrinking = false;
      if (phase.value === "shrinking") {
        // 极快返回：仍在收起期，等进入 loading 后立刻给终态（不再多等）
        finishedWhileShrinking = true;
        if (reduceMotion.value) finish();
        return;
      }
      finish();
    }, wait);
  }
}, { immediate: true });

watch(phase, (val) => {
  emit("state-change", val);
});

watch(() => props.error, (val) => {
  // 已处于结果展示期时若错误被外部主动关闭，不强行翻转状态，交给 hold 结束复位
  if (phase.value === "error" && !val) return;
});

function guardEvent(event) {
  if (phase.value !== "idle" || props.disabled) {
    event.preventDefault();
    event.stopPropagation();
    return false;
  }
  return true;
}

function onClick(event) {
  if (!guardEvent(event)) return;
  emit("click", event);
}

function onKeyDown(event) {
  if (event.key !== "Enter" && event.key !== " ") return;
  if (phase.value !== "idle") {
    event.preventDefault();
    event.stopPropagation();
  }
}

let disposeMq = () => {};
onMounted(() => {
  disposeMq = onReducedMotionChange((matches) => {
    reduceMotion.value = matches;
    if (matches && (phase.value === "loading" || phase.value === "shrinking")) {
      clearTimeout(shrinkTimer);
      phase.value = "loading";
      if (!props.loading) finish();
    }
  });
});

onBeforeUnmount(() => {
  runToken += 1;
  clearTimers();
  disposeMq();
});
</script>

<template>
  <button
    ref="btnRef"
    :type="nativeType"
    class="fc-submit"
    :class="[
      `fc-submit--${variant}`,
      `fc-submit--${size}`,
      `is-${phase}`,
      { 'fc-submit--block': block, 'is-disabled': disabled, 'is-reduced': isReduced },
    ]"
    :style="styleVars"
    :disabled="disabled"
    :aria-disabled="phase !== 'idle' || disabled ? 'true' : undefined"
    :aria-busy="busyPhase ? 'true' : undefined"
    @click="onClick"
    @keydown="onKeyDown"
  >
    <span class="fc-sb-bg" aria-hidden="true"></span>
    <span class="fc-sb-label" :aria-hidden="phase !== 'idle' ? 'true' : undefined">
      <slot>{{ label }}</slot>
    </span>
    <span class="fc-sb-indicator" aria-hidden="true">
      <!-- loading 虚线环 -->
      <svg v-if="phase === 'loading'" class="fc-sb-ring" viewBox="0 0 28 28" width="24" height="24">
        <circle cx="14" cy="14" r="9.5" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-dasharray="3.4 6.6" />
      </svg>
      <!-- success 对勾 -->
      <svg v-else-if="phase === 'success'" class="fc-sb-check-svg" viewBox="0 0 24 24" width="22" height="22">
        <path class="fc-sb-check-path" d="M5 12.5l4.5 4.5L19 7.5" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" pathLength="1" />
      </svg>
      <!-- error 红叉 -->
      <svg v-else-if="phase === 'error'" class="fc-sb-cross-svg" viewBox="0 0 24 24" width="20" height="20">
        <path class="fc-sb-cross-path" d="M6 6l12 12M18 6L6 18" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" pathLength="1" />
      </svg>
    </span>
    <span class="fc-sb-sr" aria-live="polite">{{ statusText }}</span>
  </button>
</template>

<style scoped>
.fc-submit {
  position: relative;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 0;
  box-sizing: border-box;
  border: 0;
  border-radius: 999px;
  padding: 0 20px;
  min-height: 36px;
  font-size: 13px;
  font-weight: 600;
  font-family: inherit;
  letter-spacing: 0.01em;
  cursor: pointer;
  white-space: nowrap;
  overflow: hidden;
  -webkit-tap-highlight-color: transparent;
  outline: none;
  background: linear-gradient(180deg, #0a84ff 0%, #007aff 100%);
  color: #ffffff;
  box-shadow:
    0 4px 14px rgba(0, 122, 255, 0.24),
    inset 0 1px 0 rgba(255, 255, 255, 0.32),
    inset 0 -2px 0 rgba(0, 70, 160, 0.16);
  transition:
    background-color 280ms cubic-bezier(0.2, 0.8, 0.2, 1),
    box-shadow 280ms cubic-bezier(0.2, 0.8, 0.2, 1),
    color 280ms ease,
    filter 180ms ease;
  -webkit-user-select: none;
  user-select: none;
}

.fc-submit--large {
  min-height: 48px;
  font-size: 15px;
  padding: 0 26px;
  letter-spacing: 0.04em;
}

.fc-submit--small {
  min-height: 32px;
  font-size: 12px;
  padding: 0 14px;
}

.fc-submit--block {
  width: 100%;
  display: flex;
}

.fc-submit--plain {
  background: rgba(255, 255, 255, 0.88);
  color: var(--ink, #1d1d1f);
  box-shadow:
    0 2px 8px rgba(29, 29, 31, 0.06),
    inset 0 0 0 1px rgba(0, 0, 0, 0.08),
    inset 0 1px 0 rgba(255, 255, 255, 0.9);
}

.fc-submit:hover:not(.is-disabled):not(.is-loading):not(.is-shrinking) {
  filter: brightness(1.04);
}

.fc-submit:active:not(.is-disabled) {
  filter: brightness(0.97);
}

.fc-submit:focus-visible {
  outline: 2px solid rgba(0, 122, 255, 0.55);
  outline-offset: 3px;
}

.fc-submit.is-disabled {
  opacity: 0.5;
  cursor: not-allowed;
  filter: none;
}

/* 背景层：成功转苹果绿、失败转柔和红 */
.fc-sb-bg {
  position: absolute;
  inset: 0;
  border-radius: inherit;
  pointer-events: none;
  background: transparent;
  transition: background-color 280ms ease, box-shadow 280ms ease;
  z-index: 0;
}

.fc-sb-label {
  position: relative;
  z-index: 2;
  display: inline-block;
  transform-origin: 50% 50%;
  transition: opacity var(--sb-shrink, 300ms) cubic-bezier(0.2, 0.8, 0.2, 1),
    transform var(--sb-shrink, 300ms) cubic-bezier(0.2, 0.8, 0.2, 1);
}

.fc-sb-indicator {
  position: absolute;
  inset: 0;
  z-index: 3;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  pointer-events: none;
}

/* 收起阶段：标签 scale 1 -> 0.82 透明 */
.fc-submit.is-shrinking .fc-sb-label,
.fc-submit.is-loading .fc-sb-label,
.fc-submit.is-success .fc-sb-label,
.fc-submit.is-error .fc-sb-label {
  opacity: 0;
  transform: scale(0.82);
}

/* 加载虚线环：svg 入场淡入，circle 负责旋转与呼吸，避免 transform 动画互相覆盖 */
.fc-sb-ring {
  animation: fc-sb-fade-in 160ms ease-out both;
  color: currentColor;
}

.fc-sb-ring circle {
  transform-box: view-box;
  transform-origin: 50% 50%;
  animation: fc-sb-spin 900ms linear infinite, fc-sb-breathe 1500ms ease-in-out infinite;
}

.fc-submit.is-success {
  background: rgba(52, 199, 89, 0.15);
  color: #1c9a3e;
  box-shadow:
    0 0 0 1px rgba(52, 199, 89, 0.45),
    0 6px 18px rgba(52, 199, 89, 0.16),
    inset 0 1px 0 rgba(255, 255, 255, 0.7);
  animation: fc-sb-pop var(--sb-bounce, 460ms) cubic-bezier(0.2, 0.8, 0.2, 1);
}

.fc-submit.is-error {
  background: rgba(255, 59, 48, 0.13);
  color: #d70015;
  box-shadow:
    0 0 0 1px rgba(255, 59, 48, 0.4),
    0 6px 18px rgba(255, 59, 48, 0.12),
    inset 0 1px 0 rgba(255, 255, 255, 0.7);
  animation: fc-sb-shake 360ms cubic-bezier(0.2, 0.8, 0.2, 1);
}

.fc-sb-check-path,
.fc-sb-cross-path {
  stroke-dasharray: 1;
  stroke-dashoffset: 0;
  animation: fc-sb-draw var(--sb-check, 280ms) cubic-bezier(0.2, 0.8, 0.2, 1) both;
}

.fc-sb-sr {
  position: absolute;
  width: 1px;
  height: 1px;
  overflow: hidden;
  clip: rect(0 0 0 0);
  white-space: nowrap;
}

@keyframes fc-sb-fade-in {
  from { opacity: 0; }
  to { opacity: 1; }
}

@keyframes fc-sb-spin {
  from { transform: rotate(0deg); }
  to { transform: rotate(360deg); }
}

@keyframes fc-sb-breathe {
  0%, 100% { opacity: 1; }
  50% { opacity: 0.62; }
}

@keyframes fc-sb-draw {
  from { stroke-dashoffset: 1; }
  to { stroke-dashoffset: 0; }
}

@keyframes fc-sb-pop {
  0% { transform: scale(1); }
  35% { transform: scale(1.05); }
  100% { transform: scale(1); }
}

@keyframes fc-sb-shake {
  0%, 100% { transform: translate3d(0, 0, 0); }
  25% { transform: translate3d(-3px, 0, 0); }
  75% { transform: translate3d(3px, 0, 0); }
}

@media (prefers-reduced-motion: reduce) {
  .fc-submit {
    transition-duration: 120ms !important;
  }
  .fc-submit.is-success,
  .fc-submit.is-error,
  .fc-submit.is-reduced.is-success,
  .fc-submit.is-reduced.is-error {
    animation: none !important;
  }
  .fc-sb-ring,
  .fc-sb-ring circle {
    animation: none !important;
  }
  .fc-sb-check-path,
  .fc-sb-cross-path {
    animation: none !important;
  }
}

.fc-submit.is-reduced.is-success,
.fc-submit.is-reduced.is-error {
  animation: none !important;
}
.fc-submit.is-reduced .fc-sb-ring,
.fc-submit.is-reduced .fc-sb-ring circle {
  animation: none !important;
}
.fc-submit.is-reduced .fc-sb-check-path,
.fc-submit.is-reduced .fc-sb-cross-path {
  animation: none !important;
}
</style>
