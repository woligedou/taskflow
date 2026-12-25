<script setup>
// FeelCurve skeleton-shimmer 同源流光骨架（浅色苹果玻璃适配）
// 1400ms linear 扫光 · 逐块延迟 90ms · 块宽 200% 高光扫过 · 数据到达整棵卸载
// 骨架外形按 TaskFlow 真实容器尺寸绘制，消灭通用 el-skeleton 换真内容时的高度跳变。
import { computed } from "vue";

const props = defineProps({
  variant: { type: String, default: "rows" }, // rows | task-rows | cards | board | inline | comments
  rows: { type: Number, default: 4 },
});

const rowIndices = computed(() => Array.from({ length: Math.max(1, props.rows) }, (_, i) => i));
</script>

<template>
  <div
    class="fc-skeleton"
    :class="`fc-skeleton--${variant}`"
    role="status"
    aria-busy="true"
    aria-live="polite"
  >
    <span class="fc-sr-only">正在加载内容，请稍候</span>

    <!-- 我的任务：与 .my-task-row 62~68px 卡片等高 -->
    <div v-if="variant === 'task-rows'" class="fc-sk-stack" aria-hidden="true">
      <div v-for="i in rowIndices" :key="i" class="fc-sk-card fc-sk-task-row">
        <span class="fc-sk-block fc-sk-pill-dot" :style="{ '--i': (i - 1) * 3 }"></span>
        <div class="fc-sk-lines">
          <span class="fc-sk-block" style="width: 46%; height: 14px" :style="{ '--i': (i - 1) * 3 + 1 }"></span>
          <span class="fc-sk-block" style="width: 26%; height: 11px" :style="{ '--i': (i - 1) * 3 + 2 }"></span>
        </div>
        <span class="fc-sk-block" style="width: 66px; height: 24px; border-radius: 999px" :style="{ '--i': (i - 1) * 3 }"></span>
      </div>
    </div>

    <!-- 项目卡网格：与 .project-index-row 卡片等高 -->
    <div v-else-if="variant === 'cards'" class="fc-sk-grid" aria-hidden="true">
      <div v-for="i in Math.min(Math.max(rows, 4), 8)" :key="i" class="fc-sk-card fc-sk-project-card">
        <div class="fc-sk-row-between">
          <span class="fc-sk-block" style="width: 36px; height: 36px; border-radius: 11px" :style="{ '--i': (i - 1) * 4 }"></span>
          <span class="fc-sk-block" style="width: 44px; height: 18px; border-radius: 999px" :style="{ '--i': (i - 1) * 4 + 1 }"></span>
        </div>
        <span class="fc-sk-block" style="width: 62%; height: 17px" :style="{ '--i': (i - 1) * 4 + 2 }"></span>
        <span class="fc-sk-block" style="width: 88%; height: 12px" :style="{ '--i': (i - 1) * 4 + 3 }"></span>
      </div>
    </div>

    <!-- 看板三列：与 .board-columns 三列结构一致，不再上下叠三根条 -->
    <div v-else-if="variant === 'board'" class="fc-sk-board" aria-hidden="true">
      <div v-for="col in 3" :key="col" class="fc-sk-board-col">
        <div class="fc-sk-row-between" style="padding: 4px 4px 12px">
          <span class="fc-sk-block" style="width: 64px; height: 16px" :style="{ '--i': (col - 1) * 5 }"></span>
          <span class="fc-sk-block" style="width: 24px; height: 20px; border-radius: 999px" :style="{ '--i': (col - 1) * 5 + 1 }"></span>
        </div>
        <div v-for="card in 3" :key="card" class="fc-sk-card fc-sk-task-card">
          <span class="fc-sk-block" style="width: 72%; height: 15px" :style="{ '--i': (col - 1) * 4 + card }"></span>
          <span class="fc-sk-block" style="width: 94%; height: 12px" :style="{ '--i': (col - 1) * 4 + card + 1 }"></span>
          <div class="fc-sk-row-between" style="margin-top: 8px">
            <span class="fc-sk-block" style="width: 52px; height: 20px; border-radius: 999px" :style="{ '--i': card + 2 }"></span>
            <span class="fc-sk-block" style="width: 88px; height: 26px; border-radius: 999px" :style="{ '--i': card + 3 }"></span>
          </div>
        </div>
      </div>
    </div>

    <!-- 评论骨架 -->
    <div v-else-if="variant === 'comments'" class="fc-sk-stack" aria-hidden="true">
      <div v-for="i in rowIndices" :key="i" class="fc-sk-comment">
        <span class="fc-sk-block" style="width: 120px; height: 13px" :style="{ '--i': i * 2 }"></span>
        <span class="fc-sk-block" style="width: 96%; height: 13px" :style="{ '--i': i * 2 + 1 }"></span>
      </div>
    </div>

    <!-- 默认通用行骨架 -->
    <div v-else class="fc-sk-plain" aria-hidden="true">
      <span
        v-for="i in rowIndices"
        :key="i"
        class="fc-sk-block"
        :style="{ width: i === rowIndices.length && rows > 1 ? '62%' : '100%', '--i': i - 1 }"
      ></span>
    </div>
  </div>
</template>

<style scoped>
.fc-skeleton {
  width: 100%;
  box-sizing: border-box;
}

.fc-sr-only {
  position: absolute;
  width: 1px;
  height: 1px;
  overflow: hidden;
  clip: rect(0 0 0 0);
  white-space: nowrap;
}

.fc-sk-plain {
  display: flex;
  flex-direction: column;
  gap: 12px;
  padding: 10px 2px;
}

.fc-sk-plain .fc-sk-block {
  height: 14px;
  border-radius: 7px;
}

.fc-sk-stack {
  display: flex;
  flex-direction: column;
  gap: 10px;
  margin-top: 10px;
}

.fc-sk-card {
  background: rgba(255, 255, 255, 0.62);
  border: 1px solid rgba(255, 255, 255, 0.75);
  box-shadow: 0 2px 10px rgba(29, 29, 31, 0.035);
  border-radius: 18px;
  box-sizing: border-box;
}

.fc-sk-task-row {
  display: flex;
  align-items: center;
  gap: 14px;
  padding: 14px 20px;
  min-height: 66px;
}

.fc-sk-pill-dot {
  width: 10px !important;
  height: 10px !important;
  border-radius: 50% !important;
  flex: 0 0 auto;
}

.fc-sk-lines {
  flex: 1;
  display: flex;
  flex-direction: column;
  gap: 8px;
}

.fc-sk-grid {
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(230px, 1fr));
  gap: 16px;
  margin-top: 14px;
}

.fc-sk-project-card {
  min-height: 156px;
  padding: 20px;
  border-radius: 24px;
  display: flex;
  flex-direction: column;
  gap: 13px;
}

.fc-sk-board {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 16px;
  margin-top: 14px;
}

.fc-sk-board-col {
  background: rgba(120, 120, 128, 0.05);
  border-radius: 22px;
  padding: 12px;
  display: flex;
  flex-direction: column;
  gap: 12px;
}

.fc-sk-task-card {
  padding: 16px;
  border-radius: 14px;
  display: flex;
  flex-direction: column;
  gap: 10px;
}

.fc-sk-row-between {
  display: flex;
  align-items: center;
  justify-content: space-between;
}

.fc-sk-comment {
  display: flex;
  flex-direction: column;
  gap: 10px;
  padding: 12px 4px 14px;
  border-bottom: 1px solid rgba(0, 0, 0, 0.05);
}

/* 流光核心：200% 宽渐变层用 transform 横扫，GPU 合成，逐块延迟 90ms */
.fc-sk-block {
  position: relative;
  display: block;
  overflow: hidden;
  border-radius: 6px;
  background-color: rgba(120, 120, 128, 0.13);
}

.fc-sk-block::after {
  content: "";
  position: absolute;
  top: 0;
  bottom: 0;
  left: 0;
  width: 200%;
  background: linear-gradient(
    90deg,
    rgba(255, 255, 255, 0) 25%,
    rgba(255, 255, 255, 0.78) 50%,
    rgba(255, 255, 255, 0) 75%
  );
  transform: translate3d(-100%, 0, 0);
  animation: fc-sk-shimmer 1400ms linear infinite;
  animation-delay: calc(var(--i, 0) * 90ms);
  will-change: transform;
}

@keyframes fc-sk-shimmer {
  from {
    transform: translate3d(-100%, 0, 0);
  }
  to {
    transform: translate3d(50%, 0, 0);
  }
}

@media (prefers-reduced-motion: reduce) {
  .fc-sk-block::after {
    animation: none !important;
    display: none;
  }
}
</style>
