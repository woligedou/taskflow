<script setup>
// FeelCurve toast-exit 同源 ToastStack（苹果白玻璃材质映射）
// 固定槽位不重排 · 同文案去重 · 退出冻结文案快照 · animationend 后卸载（带 400ms 兜底已在总线内）
import { toastState, dismissToast, toastNotifyComplete } from "./toastBus";

function cardStyle(item) {
  const step = toastState.height + toastState.gap;
  const bottom = toastState.inset + (Number.isInteger(item.slot) ? item.slot : 0) * step;
  return {
    bottom: `${bottom}px`,
    right: `${toastState.inset}px`,
    width: `${toastState.width}px`,
    height: `${toastState.height}px`,
    "--fc-toast-in-ms": `${toastState.enterMs}ms`,
    "--fc-toast-exit-ms": `${toastState.exitMs}ms`,
  };
}

function onAnimationEnd(item, event) {
  if (event.target !== event.currentTarget) return;
  if (item.exiting) {
    toastNotifyComplete(item.id);
  }
}
</script>

<template>
  <div
    class="fc-toast-viewport"
    role="region"
    aria-label="操作反馈提示"
    aria-live="polite"
    :style="{ '--fc-toast-width': `${toastState.width}px`, right: `${toastState.inset}px`, bottom: `${toastState.inset}px` }"
  >
    <div
      v-for="item in toastState.items"
      :key="item.id"
      class="fc-toast-card"
      :class="[`is-${item.kind}`, { 'is-exiting': item.exiting }]"
      :style="cardStyle(item)"
      :role="item.kind === 'error' ? 'alert' : 'status'"
      @animationend="onAnimationEnd(item, $event)"
    >
      <span class="fc-toast-dot" aria-hidden="true"></span>
      <span class="fc-toast-text">{{ item.exiting ? item.frozenMessage : item.message }}</span>
      <button
        v-if="!item.exiting"
        type="button"
        class="fc-toast-close"
        aria-label="关闭提示"
        @click="dismissToast(item.id)"
      >×</button>
    </div>
  </div>
</template>

<style scoped>
.fc-toast-viewport {
  position: fixed;
  width: var(--fc-toast-width, 280px);
  height: 0;
  z-index: 5200;
  pointer-events: none;
}

.fc-toast-card {
  position: fixed;
  display: flex;
  align-items: center;
  gap: 9px;
  padding: 4px 10px 4px 14px;
  box-sizing: border-box;
  border-radius: 12px;
  background: rgba(255, 255, 255, 0.92);
  -webkit-backdrop-filter: blur(22px) saturate(180%);
  backdrop-filter: blur(22px) saturate(180%);
  border: 1px solid rgba(255, 255, 255, 0.85);
  box-shadow: 0 12px 32px rgba(0, 0, 0, 0.11), 0 2px 6px rgba(0, 0, 0, 0.05), 0 0 0 1px rgba(0, 0, 0, 0.03);
  color: var(--ink, #1d1d1f);
  pointer-events: auto;
  animation: fc-toast-in var(--fc-toast-in-ms, 220ms) cubic-bezier(0.16, 1, 0.3, 1) both;
  transition: bottom 180ms cubic-bezier(0.2, 0.8, 0.2, 1);
  will-change: transform, opacity;
}

.fc-toast-card.is-exiting {
  pointer-events: none;
  animation: fc-toast-out var(--fc-toast-exit-ms, 190ms) cubic-bezier(0.4, 0, 1, 1) both !important;
}

.fc-toast-dot {
  flex: 0 0 auto;
  width: 8px;
  height: 8px;
  border-radius: 50%;
  background: #007aff;
  box-shadow: 0 0 0 4px rgba(0, 122, 255, 0.13);
}

.fc-toast-card.is-success .fc-toast-dot {
  background: #34c759;
  box-shadow: 0 0 0 4px rgba(52, 199, 89, 0.14);
}

.fc-toast-card.is-error .fc-toast-dot {
  background: #ff3b30;
  box-shadow: 0 0 0 4px rgba(255, 59, 48, 0.14);
}

.fc-toast-card.is-warning .fc-toast-dot {
  background: #ff9500;
  box-shadow: 0 0 0 4px rgba(255, 149, 0, 0.14);
}

.fc-toast-text {
  flex: 1;
  min-width: 0;
  font-size: 12.5px;
  font-weight: 500;
  line-height: 16px;
  color: var(--ink, #1d1d1f);
  display: -webkit-box;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
  overflow: hidden;
  word-break: break-word;
}

.fc-toast-close {
  flex: 0 0 auto;
  width: 22px;
  min-width: 22px;
  height: 22px;
  min-height: 22px;
  padding: 0;
  margin-left: 2px;
  border: 0;
  border-radius: 50%;
  background: rgba(120, 120, 128, 0.12);
  color: var(--ink-secondary, #6e6e73);
  font-size: 14px;
  line-height: 1;
  cursor: pointer;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  transition: background-color 150ms ease, color 150ms ease;
}

.fc-toast-close:hover {
  background: rgba(120, 120, 128, 0.22);
  color: var(--ink, #1d1d1f);
}

@keyframes fc-toast-in {
  from {
    opacity: 0;
    transform: translate3d(-16px, 0, 0);
  }
  to {
    opacity: 1;
    transform: translate3d(0, 0, 0);
  }
}

@keyframes fc-toast-out {
  from {
    opacity: 1;
    transform: translate3d(0, 0, 0);
  }
  to {
    opacity: 0;
    transform: translate3d(16px, 0, 0);
  }
}

@media (prefers-reduced-motion: reduce) {
  .fc-toast-card {
    animation-duration: 1ms !important;
    transition: none !important;
  }
}
</style>
