// 光斑卡片指令 vSpotlight：同源 FeelCurve spotlight-card
// 指针径向光斑 + 1px 边框渐变高光（mask-composite: exclude）+ 可选 3D 倾斜（弹簧刚度 200 阻尼 24、透视 900px）
// 光斑坐标直接写 CSS 变量 --fc-sx / --fc-sy（不走 Vue 响应式），倾斜只写 transform，reduced-motion 下只留静态光斑不倾斜。

import { prefersReducedMotion } from "./motion-core.js";

const bindings = new WeakMap();

function createSpotlight(el, binding) {
  const opts = typeof binding.value === "object" && binding.value !== null ? binding.value : {};
  const tilt = Number.isFinite(Number(opts.tilt)) ? Number(opts.tilt) : 0;
  const intensity = Number.isFinite(Number(opts.intensity)) ? Number(opts.intensity) : 1;
  const size = Number.isFinite(Number(opts.size)) ? Number(opts.size) : 220;
  const scaleOnHover = Number.isFinite(Number(opts.scale)) ? Number(opts.scale) : 1.01;

  el.classList.add("fc-spotlight");
  el.style.position = el.style.position || "relative";
  el.style.setProperty("--fc-spot-size", `${size}px`);
  el.style.setProperty("--fc-spot-intensity", String(intensity));
  el.style.setProperty("--fc-spot-active", "0");

  let rx = 0, ry = 0, rvx = 0, rvy = 0;
  let targetRx = 0, targetRy = 0, targetScale = 1, sc = 1, scv = 0;
  let inside = false;
  let rafId = 0;
  let last = 0;
  let disposed = false;

  function tick(now) {
    if (disposed) return;
    const dt = Math.min(Math.max((now - (last || now)) / 1000, 0.001), 1 / 30);
    last = now;
    const k = 200, c = 24, m = 1;
    const sub = 4, h = dt / sub;
    for (let i = 0; i < sub; i += 1) {
      rvx += (-k * (rx - targetRx) - c * rvx) / m * h;
      rvy += (-k * (ry - targetRy) - c * rvy) / m * h;
      rx += rvx * h;
      ry += rvy * h;
      scv += (-260 * (sc - targetScale) - 26 * scv) * h;
      sc += scv * h;
    }
    el.style.transform = `perspective(900px) rotateX(${rx.toFixed(3)}deg) rotateY(${ry.toFixed(3)}deg) scale3d(${sc.toFixed(4)}, ${sc.toFixed(4)}, 1)`;
    const settled = !inside
      && Math.abs(rx) < 0.01 && Math.abs(ry) < 0.01 && Math.abs(sc - 1) < 0.0005
      && Math.abs(rvx) < 0.02 && Math.abs(rvy) < 0.02 && Math.abs(scv) < 0.002;
    if (settled) {
      el.style.transform = "";
      rx = 0; ry = 0; sc = 1;
      rafId = 0;
      last = 0;
      return;
    }
    rafId = requestAnimationFrame(tick);
  }

  function startLoop() {
    if (!rafId && !disposed) {
      last = 0;
      rafId = requestAnimationFrame(tick);
    }
  }

  function onMove(event) {
    if (event.pointerType === "touch") return;
    const rect = el.getBoundingClientRect();
    if (!rect.width || !rect.height) return;
    const px = event.clientX - rect.left;
    const py = event.clientY - rect.top;
    el.style.setProperty("--fc-sx", `${px.toFixed(1)}px`);
    el.style.setProperty("--fc-sy", `${py.toFixed(1)}px`);
    el.style.setProperty("--fc-spot-active", "1");
    inside = true;

    if (tilt > 0 && !prefersReducedMotion()) {
      const nx = (px / rect.width - 0.5) * 2;   // -1 ~ 1
      const ny = (py / rect.height - 0.5) * 2;
      targetRy = nx * tilt;
      targetRx = -ny * tilt;
      targetScale = scaleOnHover;
      startLoop();
    }
  }

  function onLeave() {
    inside = false;
    el.style.setProperty("--fc-spot-active", "0");
    targetRx = 0;
    targetRy = 0;
    targetScale = 1;
    if (rafId === 0 && (rx !== 0 || ry !== 0)) startLoop();
  }

  el.addEventListener("pointermove", onMove, { passive: true });
  el.addEventListener("pointerleave", onLeave, { passive: true });
  el.addEventListener("pointercancel", onLeave, { passive: true });
  el.addEventListener("blur", onLeave, true);

  return {
    update(next) {
      if (next && typeof next === "object") {
        const nextIntensity = Number.isFinite(Number(next.intensity)) ? Number(next.intensity) : intensity;
        el.style.setProperty("--fc-spot-intensity", String(nextIntensity));
      }
    },
    destroy() {
      disposed = true;
      if (rafId) cancelAnimationFrame(rafId);
      el.removeEventListener("pointermove", onMove);
      el.removeEventListener("pointerleave", onLeave);
      el.removeEventListener("pointercancel", onLeave);
      el.removeEventListener("blur", onLeave, true);
      el.classList.remove("fc-spotlight");
      el.style.transform = "";
    },
  };
}

export const vSpotlight = {
  mounted(el, binding) {
    bindings.set(el, createSpotlight(el, binding));
  },
  updated(el, binding) {
    if (binding.value !== binding.oldValue) bindings.get(el)?.update(binding.value);
  },
  unmounted(el) {
    bindings.get(el)?.destroy();
    bindings.delete(el);
  },
};
