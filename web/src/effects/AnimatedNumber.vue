<script setup>
// FeelCurve animated-number 同源数字滚动
// 420ms · cubic-bezier(0.2, 0.8, 0.2, 1)（Newton 6 次迭代 ε=1e-6）· 千分位 en-US · tabular-nums
// 中途改目标从当前显示值改道重数 · NaN/非有限值原样显示 · reduced-motion 直接写终值 · 卸载 cancel rAF
import { computed, onBeforeUnmount, ref, watch } from "vue";
import { cubicBezierSolver, onReducedMotionChange, prefersReducedMotion } from "./motion-core.js";
import { onMounted } from "vue";

const props = defineProps({
  value: { type: Number, default: 0 },
  duration: { type: Number, default: 420 },
  decimals: { type: Number, default: 0 },
  separator: { type: Boolean, default: true },
  animateOnMount: { type: Boolean, default: false },
});

const ease = cubicBezierSolver(0.2, 0.8, 0.2, 1, { maxIterations: 6, epsilon: 1e-6 });

const displayValue = ref(Number.isFinite(props.value) ? props.value : props.value);
const mountedReady = ref(false);
const reduceMotion = ref(prefersReducedMotion());

let rafId = 0;
let startTime = 0;
let fromValue = 0;
let toValue = 0;
let currentAnimated = Number.isFinite(props.value) ? props.value : 0;

function format(val) {
  if (typeof val !== "number" || !Number.isFinite(val)) return String(val);
  const fixed = val.toFixed(Math.max(0, Math.min(4, props.decimals)));
  if (!props.separator) return fixed;
  const parts = fixed.split(".");
  parts[0] = parts[0].replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  return parts.join(".");
}

const text = computed(() => format(displayValue.value));

function animateTo(target) {
  cancelAnimationFrame(rafId);
  rafId = 0;
  if (!Number.isFinite(target) || reduceMotion.value || props.duration <= 0) {
    currentAnimated = target;
    displayValue.value = target;
    return;
  }
  fromValue = currentAnimated;
  toValue = target;
  startTime = 0;

  const step = (now) => {
    if (!startTime) startTime = now;
    const t = Math.min(1, (now - startTime) / props.duration);
    const eased = ease(t);
    const v = fromValue + (toValue - fromValue) * eased;
    currentAnimated = v;
    displayValue.value = v;
    if (t < 1) {
      rafId = requestAnimationFrame(step);
    } else {
      currentAnimated = toValue;
      displayValue.value = toValue;
      rafId = 0;
    }
  };
  rafId = requestAnimationFrame(step);
}

watch(() => props.value, (next, prev) => {
  if (!mountedReady.value && !props.animateOnMount) {
    currentAnimated = next;
    displayValue.value = next;
    return;
  }
  if (!props.animateOnMount && prev === undefined) {
    currentAnimated = next;
    displayValue.value = next;
    return;
  }
  animateTo(next);
});

onMounted(() => {
  mountedReady.value = true;
  if (props.animateOnMount && Number.isFinite(props.value) && props.value !== 0) {
    currentAnimated = 0;
    displayValue.value = 0;
    animateTo(props.value);
  }
});

const disposeMq = onReducedMotionChange((matches) => {
  reduceMotion.value = matches;
  if (matches && rafId) {
    cancelAnimationFrame(rafId);
    rafId = 0;
    currentAnimated = toValue;
    displayValue.value = toValue;
  }
});

onBeforeUnmount(() => {
  cancelAnimationFrame(rafId);
  disposeMq();
});
</script>

<template>
  <span class="fc-anim-number">{{ text }}</span>
</template>

<style scoped>
.fc-anim-number {
  display: inline-block;
  font-variant-numeric: tabular-nums;
  font-feature-settings: "tnum" 1;
  white-space: nowrap;
}
</style>
