// 胶囊滑块指令 vPillGlider：保留 TaskFlow 胶囊形态，采用 FeelCurve nav-indicator 的生命周期状态机：
// - 首帧（未就绪前）直接落位不播动画，下一帧放行过渡
// - 平滑移动 260ms cubic-bezier(0.2, 0.8, 0.2, 1)
// - ResizeObserver / window resize 触发重测时直接跳位，不播动画
// - 选中项换行（offsetTop 变化）时直接跳位，不横穿两行
// - 支持 aria-disabled / disabled 项选择仍可用；reduced-motion 直接跳位
// - 卸载时完整断开观察器与监听

import { prefersReducedMotion } from "./motion-core.js";

const GLIDER_CLASS = "fc-pill-glider";

function findActiveInner(host) {
  // el-radio-group：优先找 .is-active 的 inner，兜底找 input:checked 相邻 inner
  const activeRb = host.querySelector(".el-radio-button.is-active");
  if (activeRb) {
    const inner = activeRb.querySelector(".el-radio-button__inner");
    if (inner) return inner;
  }
  const checked = host.querySelector(".el-radio-button__original-radio:checked");
  if (checked) {
    const inner = checked.parentElement?.querySelector(".el-radio-button__inner");
    if (inner) return inner;
  }
  // 自定义按钮组（如 .auth-mode-switch）：找 .active
  const activeBtn = host.querySelector(":scope > .active, button.active");
  return activeBtn || null;
}

function measure(host, target) {
  if (!target || !host.isConnected) return null;
  const hr = host.getBoundingClientRect();
  const tr = target.getBoundingClientRect();
  if (tr.width <= 0 || tr.height <= 0) return null;
  return {
    x: tr.left - hr.left - host.clientLeft,
    y: tr.top - hr.top - host.clientTop,
    width: tr.width,
    height: tr.height,
  };
}

function createController(host) {
  const glider = document.createElement("span");
  glider.className = GLIDER_CLASS;
  glider.setAttribute("aria-hidden", "true");
  host.classList.add("fc-pill-host");
  host.appendChild(glider);

  let ready = false;
  let lastRect = null;
  let rafId = 0;
  let disposed = false;

  function apply(rect, animate) {
    if (disposed || !rect) return;
    const canAnimate = animate && ready && !prefersReducedMotion();
    glider.style.transition = canAnimate
      ? "transform 260ms cubic-bezier(0.2, 0.8, 0.2, 1), width 260ms cubic-bezier(0.2, 0.8, 0.2, 1), height 260ms cubic-bezier(0.2, 0.8, 0.2, 1), opacity 160ms ease"
      : "none";
    glider.style.opacity = "1";
    glider.style.width = `${rect.width}px`;
    glider.style.height = `${rect.height}px`;
    glider.style.transform = `translate3d(${rect.x.toFixed(2)}px, ${rect.y.toFixed(2)}px, 0)`;
    if (!canAnimate) {
      // 强制回流后再放行下一帧过渡
      void glider.offsetWidth;
      requestAnimationFrame(() => {
        if (!disposed) glider.style.transition = "";
      });
    }
    lastRect = rect;
  }

  function update(forceSnap = false) {
    if (disposed) return;
    const target = findActiveInner(host);
    const rect = measure(host, target);
    if (!rect) {
      glider.style.opacity = "0";
      return;
    }
    const jumpedLine = lastRect && Math.abs(rect.y - lastRect.y) > Math.max(4, lastRect.height * 0.45);
    apply(rect, !forceSnap && !jumpedLine);
  }

  const scheduleUpdate = (forceSnap = false) => {
    if (disposed) return;
    if (rafId) cancelAnimationFrame(rafId);
    rafId = requestAnimationFrame(() => {
      rafId = 0;
      update(forceSnap);
    });
  };

  // 首帧直接落位，不播动画
  requestAnimationFrame(() => {
    if (disposed) return;
    update(true);
    requestAnimationFrame(() => {
      if (!disposed) ready = true;
    });
  });

  const resizeObserver = new ResizeObserver(() => scheduleUpdate(true));
  resizeObserver.observe(host);

  const mutationObserver = new MutationObserver((records) => {
    const onlyGlider = records.every((r) => r.target === glider);
    if (!onlyGlider) scheduleUpdate(false);
  });
  mutationObserver.observe(host, {
    attributes: true,
    childList: true,
    subtree: true,
    attributeFilter: ["class", "aria-checked", "style"],
  });

  const onWindowResize = () => scheduleUpdate(true);
  window.addEventListener("resize", onWindowResize, { passive: true });
  // 字体加载完成后按钮宽度会变，跳位校正
  document.fonts?.ready?.then(() => scheduleUpdate(true));

  return {
    update: () => scheduleUpdate(false),
    destroy() {
      disposed = true;
      if (rafId) cancelAnimationFrame(rafId);
      resizeObserver.disconnect();
      mutationObserver.disconnect();
      window.removeEventListener("resize", onWindowResize);
      glider.remove();
      host.classList.remove("fc-pill-host");
    },
  };
}

const controllers = new WeakMap();

export const vPillGlider = {
  mounted(el) {
    controllers.set(el, createController(el));
  },
  updated(el) {
    controllers.get(el)?.update();
  },
  beforeUnmount(el) {
    controllers.get(el)?.destroy();
    controllers.delete(el);
  },
};
