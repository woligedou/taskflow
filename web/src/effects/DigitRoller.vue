<script setup>
// FeelCurve digit-roller 同源数字滚轴（老虎机滚轮）
// - 每位 0-9 轨道 5 组（50 行），窗口高 1.16em、上下渐隐 mask；
// - 时长默认 900ms（角标处传 480~550ms），stagger 默认 45ms（上限 min(stagger, duration*0.45)）；
// - 缓动 cubic-bezier(0.16, 1, 0.3, 1)；
// - 目标行 to = digit + 10 * ceil((cur + 10*cycles - digit)/10)；播完归一到 offset=digit 行（零跳变）；
// - 用 Map + 函数式 ref 按唯一 key 绑定 DOM（不受 v-for 顺序影响）；
// - 位数对齐按“距末尾位数”做 key（9 -> 10 个位 9 滚 1 格进位到 0，十位新增 1 滚到 1，如机械计数器）；
// - 中途改值读取当前矩阵 y 位移精确换算行位置，从滚到一半的位置无缝续滚；
// - 逗号与负号静态；非有限值静态显示；reduced-motion 直接跳终值；卸载清理全部 WAAPI 动画。
import { computed, onBeforeUnmount, onMounted, ref, watch } from "vue";
import { onReducedMotionChange, prefersReducedMotion } from "./motion-core.js";

const props = defineProps({
  value: { type: Number, default: 0 },
  duration: { type: Number, default: 900 },
  stagger: { type: Number, default: 45 },
  cycles: { type: Number, default: 0 }, // 0=就近向前滚到目标位（适合频繁变动的角标）；1=每位至少滚满一整圈
});

const EASING_CSS = "cubic-bezier(0.16, 1, 0.3, 1)";
const ROW_EM = 1.16;
const digitsTrack = Array.from({ length: 50 }, (_, i) => i % 10);

const reduceMotion = ref(prefersReducedMotion());
const mounted = ref(false);
const reelElements = new Map();

const isFiniteValue = computed(() => Number.isFinite(Number(props.value)));

const items = computed(() => {
  const raw = isFiniteValue.value
    ? Math.round(Number(props.value)).toLocaleString("en-US").split("")
    : [String(props.value)];
  return raw.map((ch, idx) => {
    const n = Number(ch);
    const digit = Number.isInteger(n) && n >= 0 && n <= 9 && ch.trim() !== "" ? n : null;
    return {
      key: `${raw.length - idx}`, // 距末尾的位数（个位恒为 "1"）
      ch,
      digit,
    };
  });
});

function setReelRef(el, key) {
  if (el) reelElements.set(key, el);
  else reelElements.delete(key);
}

function fontSizePx(el) {
  return parseFloat(getComputedStyle(el).fontSize || "14") || 14;
}

function setBaseline(el, row) {
  el.style.transform = `translate3d(0, ${-row * ROW_EM}em, 0)`;
}

function currentRowFromDom(el, fallback) {
  if (!el) return fallback;
  try {
    const tf = getComputedStyle(el).transform;
    if (!tf || tf === "none") return fallback;
    const m = new DOMMatrixReadOnly(tf);
    const row = -m.m42 / (fontSizePx(el) * ROW_EM);
    return Number.isFinite(row) ? row : fallback;
  } catch {
    return fallback;
  }
}

// 已落定的逻辑行位置（动画中记录 toRow，播完或取消时归一）
const settledRow = new Map();
const activeAnims = new Map(); // key -> Animation

function cancelAnim(key) {
  const anim = activeAnims.get(key);
  if (anim) {
    anim.onfinish = null;
    anim.oncancel = null;
    anim.cancel();
    activeAnims.delete(key);
  }
}

function rollOne(el, key, digit, duration, delay, cycles) {
  cancelAnim(key);
  if (digit === null) return;

  if (reduceMotion.value || duration <= 0) {
    setBaseline(el, digit);
    settledRow.set(key, digit);
    return;
  }

  const currentRow = currentRowFromDom(el, settledRow.get(key) ?? digit);
  let toRow = digit + 10 * Math.ceil((currentRow + 10 * cycles - digit) / 10);
  if (toRow <= currentRow + 0.05) toRow += 10;

  // baseline 预先放到干净的等价行（相差 10 的整数倍，视觉完全相同），backwards 在 delay 期应用第 0 帧 currentRow
  const cleanRow = ((digit % 10) + 10) % 10;
  setBaseline(el, cleanRow);
  settledRow.set(key, toRow);

  try {
    const anim = el.animate(
      [
        { transform: `translate3d(0, ${-currentRow * ROW_EM}em, 0)` },
        { transform: `translate3d(0, ${-toRow * ROW_EM}em, 0)` },
      ],
      { duration, delay, easing: EASING_CSS, fill: "backwards" },
    );
    activeAnims.set(key, anim);
    anim.onfinish = () => {
      if (activeAnims.get(key) !== anim) return;
      activeAnims.delete(key);
      setBaseline(el, cleanRow);
      settledRow.set(key, cleanRow);
      anim.cancel();
    };
    anim.oncancel = () => {
      if (activeAnims.get(key) === anim) activeAnims.delete(key);
    };
  } catch {
    setBaseline(el, cleanRow);
    settledRow.set(key, cleanRow);
  }
}

function syncAll() {
  const staggerBase = Math.max(0, Math.min(props.stagger, props.duration * 0.45));
  const validKeys = new Set(items.value.filter((i) => i.digit !== null).map((i) => i.key));

  // 清理已移除的位
  for (const [key, anim] of Array.from(activeAnims.entries())) {
    if (!validKeys.has(key)) {
      cancelAnim(key);
      settledRow.delete(key);
    }
  }
  for (const key of Array.from(settledRow.keys())) {
    if (!validKeys.has(key)) settledRow.delete(key);
  }

  // 数字位最多 6 级错峰延迟，角标位少时几乎无延迟
  items.value.forEach((item, index) => {
    if (item.digit === null) return;
    const el = reelElements.get(item.key);
    if (!el) return;
    const hasAnim = activeAnims.has(item.key);
    const prevSettled = settledRow.get(item.key);
    // 目标没变且没在滚动，不需要重播
    if (!hasAnim && prevSettled !== undefined) {
      const cleanPrev = ((prevSettled % 10) + 10) % 10;
      if (cleanPrev === item.digit) return;
    }
    rollOne(el, item.key, item.digit, props.duration, Math.min(index, 5) * staggerBase, Math.max(0, props.cycles));
  });
}

let watchStopScheduled = 0;
watch(() => [props.value, props.duration, props.cycles], () => {
  if (!mounted.value) return;
  cancelAnimationFrame(watchStopScheduled);
  watchStopScheduled = requestAnimationFrame(() => {
    watchStopScheduled = 0;
    syncAll();
  });
});

let disposeMq = () => {};
onMounted(() => {
  mounted.value = true;
  // 首帧同步定位，绝不让用户看到初始 0 闪跳
  items.value.forEach((item) => {
    if (item.digit === null) return;
    const el = reelElements.get(item.key);
    if (!el) return;
    setBaseline(el, item.digit);
    settledRow.set(item.key, item.digit);
  });
  disposeMq = onReducedMotionChange((matches) => {
    reduceMotion.value = matches;
    if (matches) {
      for (const key of Array.from(activeAnims.keys())) cancelAnim(key);
      items.value.forEach((item) => {
        if (item.digit === null) return;
        const el = reelElements.get(item.key);
        if (el) setBaseline(el, item.digit);
        settledRow.set(item.key, item.digit);
      });
    }
  });
});

onBeforeUnmount(() => {
  cancelAnimationFrame(watchStopScheduled);
  for (const key of Array.from(activeAnims.keys())) cancelAnim(key);
  activeAnims.clear();
  disposeMq();
});
</script>

<template>
  <span class="fc-digit-roller" :aria-label="String(value)">
    <template v-for="item in items" :key="item.key">
      <span v-if="item.digit === null" class="fc-dr-static" aria-hidden="true">{{ item.ch }}</span>
      <span v-else class="fc-dr-window" aria-hidden="true">
        <span :ref="(el) => setReelRef(el, item.key)" class="fc-dr-reel">
          <span v-for="(d, ri) in digitsTrack" :key="ri" class="fc-dr-digit">{{ d }}</span>
        </span>
      </span>
    </template>
  </span>
</template>

<style scoped>
.fc-digit-roller {
  display: inline-flex;
  align-items: baseline;
  justify-content: center;
  vertical-align: baseline;
  font-variant-numeric: tabular-nums;
  font-feature-settings: "tnum" 1;
  line-height: 1.16;
  white-space: nowrap;
}

.fc-dr-window {
  display: inline-block;
  position: relative;
  width: 1.05ch;
  height: 1.16em;
  overflow: hidden;
  vertical-align: baseline;
  -webkit-mask-image: linear-gradient(to bottom, transparent 0%, #000 18%, #000 82%, transparent 100%);
  mask-image: linear-gradient(to bottom, transparent 0%, #000 18%, #000 82%, transparent 100%);
}

.fc-dr-reel {
  display: flex;
  flex-direction: column;
  align-items: center;
  will-change: transform;
}

.fc-dr-digit {
  display: block;
  height: 1.16em;
  line-height: 1.16em;
  text-align: center;
}

.fc-dr-static {
  display: inline-block;
  height: 1.16em;
  line-height: 1.16em;
  text-align: center;
}
</style>
