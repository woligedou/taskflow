<script setup>
// FeelCurve staggered-text 同源文字逐字浮现
// CJK 按单字、拉丁/数字按单词、空格转 \u00A0（不占延迟序号）、\n 换行；
// 容器 aria-label 读完整原文，动画字符全部 aria-hidden；
// fill-mode: backwards —— 播完不残留 filter: blur()，保证文字锐利不发虚；
// reduced-motion 强制静态呈现。
import { computed } from "vue";

const props = defineProps({
  text: { type: String, default: "" },
  stagger: { type: Number, default: 45 },
  duration: { type: Number, default: 520 },
  rise: { type: Number, default: 22 },
  blur: { type: Number, default: 6 },
});

const tokens = computed(() => {
  const raw = String(props.text ?? "");
  const re = /[\u2e80-\u9fff\uf900-\ufaff\uff00-\uffef]|[a-zA-Z0-9]+(?:['’_-][a-zA-Z0-9]+)*|[^\S\n]+|\n|[^\s]/g;
  const matches = raw.match(re) || [];
  const out = [];
  let order = 0;
  for (const part of matches) {
    if (part === "\n") {
      out.push({ type: "br", key: `${out.length}-br` });
    } else if (/^[^\S\n]+$/.test(part)) {
      out.push({ type: "space", text: "\u00A0".repeat(part.length), key: `${out.length}-sp` });
    } else {
      out.push({ type: "char", text: part, order: order++, key: `${out.length}-${part}` });
    }
  }
  return out;
});

const containerStyle = computed(() => ({
  "--st-stagger": `${Math.max(0, props.stagger)}ms`,
  "--st-duration": `${Math.max(80, props.duration)}ms`,
  "--st-rise": `${Math.max(0, props.rise)}px`,
  "--st-blur": `${Math.max(0, props.blur)}px`,
}));
</script>

<template>
  <span class="fc-st-text" :style="containerStyle" :aria-label="text" role="text">
    <template v-for="t in tokens" :key="t.key">
      <br v-if="t.type === 'br'" aria-hidden="true" />
      <span
        v-else-if="t.type === 'space'"
        class="fc-st-space"
        aria-hidden="true"
      >{{ t.text }}</span>
      <span
        v-else
        class="fc-st-token"
        :style="{ '--i': t.order }"
        aria-hidden="true"
      >{{ t.text }}</span>
    </template>
  </span>
</template>

<style scoped>
.fc-st-text {
  display: inline;
}

.fc-st-space {
  display: inline-block;
  white-space: pre;
}

.fc-st-token {
  display: inline-block;
  white-space: pre;
  transform-origin: 0 50%;
  animation: fc-st-in var(--st-duration, 520ms) cubic-bezier(0.2, 0.8, 0.2, 1) backwards;
  animation-delay: calc(var(--i, 0) * var(--st-stagger, 45ms));
}

@keyframes fc-st-in {
  from {
    opacity: 0;
    transform: translate3d(0, var(--st-rise, 22px), 0);
    filter: blur(var(--st-blur, 6px));
  }
  to {
    opacity: 1;
    transform: translate3d(0, 0, 0);
    filter: blur(0);
  }
}

@media (prefers-reduced-motion: reduce) {
  .fc-st-token {
    animation: none !important;
    opacity: 1 !important;
    transform: none !important;
    filter: none !important;
  }
}
</style>
