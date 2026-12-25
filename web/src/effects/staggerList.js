// 列表错落入场：同源 FeelCurve stagger-list 默认参数
// duration 320ms · rise 12px · stagger 30ms · cap 8 项（最大延迟 240ms）· cubic-bezier(0.2, 0.8, 0.2, 1)
// fill: 'backwards'（播完自动回自然样式，不残留 transform 截胡 hover 过渡），reduced-motion 直接静态呈现。

import { prefersReducedMotion } from "./motion-core.js";

export const STAGGER_DEFAULTS = {
  duration: 320,
  stagger: 30,
  rise: 12,
  cap: 8,
  easing: "cubic-bezier(0.2, 0.8, 0.2, 1)",
};

const DEFAULT_SELECTOR = [
  ".page-section-heading",
  ".my-task-group h2",
  ".my-task-row",
  ".project-index-row",
  ".board-heading",
  ".column-heading",
  ".task-card",
  ".profile-panel",
  ".ai-assistant",
  ".notification-toolbar",
  ".notification-item",
  ".overview-metric",
  ".admin-table-wrap",
].join(",");

export function playStaggerList(container, selector = DEFAULT_SELECTOR, options = {}) {
  if (!container || prefersReducedMotion()) return [];
  const opts = { ...STAGGER_DEFAULTS, ...options };
  const nodes = Array.from(container.querySelectorAll(selector)).filter((el) => el.getClientRects().length > 0);
  const animations = [];
  nodes.forEach((el, index) => {
    const delay = Math.min(index, opts.cap) * opts.stagger;
    try {
      const anim = el.animate(
        [
          { opacity: 0, transform: `translate3d(0, ${opts.rise}px, 0)` },
          { opacity: 1, transform: "translate3d(0, 0, 0)" },
        ],
        { duration: opts.duration, delay, easing: opts.easing, fill: "backwards" },
      );
      animations.push(anim);
    } catch {
      // 忽略不支持 WAAPI 的极端环境
    }
  });
  return animations;
}
