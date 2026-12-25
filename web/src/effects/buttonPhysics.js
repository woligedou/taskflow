// 液态玻璃果冻按压 + 可选磁吸（统一在一个 rAF 循环里写同一个 transform，互不覆盖）
// 物理参数同源 FeelCurve liquid-glass-button 与 magnetic-button：
// - 果冻按压：按下刚度 640 / 阻尼 34 / 质量 0.7，松手刚度 460 / 阻尼 22.8（bounce 0.6），最大压下 0.85
//   派生：scaleX = (1 + 0.05*p) * (1 + 0.015*h)，scaleY = (1 - 0.14*p) * (1 + 0.015*h)，translateY = -1.5*h
// - 磁吸：半径 140px、位移上限（默认 12px，角标按钮不宜吸太远）、刚度 260 阻尼 20、文字视差 35%，触屏不吸附

import { prefersReducedMotion } from "./motion-core.js";

const SELECTOR = [
  ".el-button:not(.is-text):not(.el-button--text)",
  ".fc-btn",
].join(",");

const MAGNETIC_SELECTOR = "[data-fc-magnetic]";

const items = new Map();
let rafId = 0;
let lastTime = 0;
let initialized = false;

function findManaged(target) {
  if (!(target instanceof Element)) return null;
  const el = target.closest(SELECTOR);
  if (!el || el.closest("[data-fc-no-physics]")) return null;
  return el;
}

function getState(el) {
  let state = items.get(el);
  if (!state) {
    const magneticHost = el.closest(MAGNETIC_SELECTOR);
    state = {
      el,
      p: 0, pv: 0,
      h: 0, hv: 0,
      mx: 0, mxv: 0,
      my: 0, myv: 0,
      mxTarget: 0,
      myTarget: 0,
      pressing: false,
      hovering: false,
      magneticEl: magneticHost === el ? el : null,
      downX: 0,
      downY: 0,
      textEl: null,
    };
    items.set(el, state);
    el.classList.add("fc-phys-btn");
  }
  return state;
}

function integrate(value, velocity, target, stiffness, damping, mass, dt) {
  const sub = 4;
  const h = dt / sub;
  let v = value, vel = velocity;
  for (let i = 0; i < sub; i += 1) {
    vel += ((-stiffness * (v - target) - damping * vel) / mass) * h;
    v += vel * h;
  }
  return [v, vel];
}

function step(now) {
  const dt = Math.min(Math.max((now - (lastTime || now)) / 1000, 0.001), 1 / 30);
  lastTime = now;
  let active = false;

  for (const [el, s] of items) {
    if (!el.isConnected) {
      items.delete(el);
      continue;
    }
    const pressing = s.pressing && !isTargetDisabled(el);
    const hovering = s.hovering && !s.magneticEl?.matches(":disabled");

    const [np, npv] = integrate(s.p, s.pv, pressing ? 0.85 : 0, pressing ? 640 : 460, pressing ? 34 : 22.8, 0.7, dt);
    const [nh, nhv] = integrate(s.h, s.hv, hovering ? 1 : 0, 340, 28, 0.7, dt);
    const [nmx, nmxv] = integrate(s.mx, s.mxv, s.mxTarget, 260, 20, 1, dt);
    const [nmy, nmyv] = integrate(s.my, s.myv, s.myTarget, 260, 20, 1, dt);

    s.p = np; s.pv = npv;
    s.h = nh; s.hv = nhv;
    s.mx = nmx; s.mxv = nmxv;
    s.my = nmy; s.myv = nmyv;

    const pClamped = Math.max(0, Math.min(1.2, s.p));
    const hClamped = Math.max(0, Math.min(1.2, s.h));
    const sx = (1 + 0.05 * pClamped) * (1 + 0.015 * hClamped);
    const sy = (1 - 0.14 * pClamped) * (1 + 0.015 * hClamped);
    const ty = -1.5 * hClamped;

    const moving =
      pressing || s.pressing || hovering ||
      Math.abs(s.p) > 0.0004 || Math.abs(s.pv) > 0.0008 ||
      Math.abs(s.h) > 0.0004 || Math.abs(s.hv) > 0.0008 ||
      Math.abs(s.mx - s.mxTarget) > 0.02 || Math.abs(s.mxv) > 0.05 ||
      Math.abs(s.my - s.myTarget) > 0.02 || Math.abs(s.myv) > 0.05;

    if (moving) {
      active = true;
      el.style.transformOrigin = "50% 70%";
      el.style.transform = `translate3d(${s.mx.toFixed(3)}px, ${(s.my + ty).toFixed(3)}px, 0) scale(${sx.toFixed(4)}, ${sy.toFixed(4)})`;
      if (s.magneticEl) {
        const label = findMagnetLabel(el);
        if (label && label !== el) {
          label.style.display = "inline-block";
          label.style.transform = `translate3d(${(s.mx * 0.35).toFixed(3)}px, ${(s.my * 0.35).toFixed(3)}px, 0)`;
          label.style.transition = "none";
        }
      }
    } else {
      // 完全静止后交还原有 CSS（避免覆盖 el-button hover 等原生样式），并清除文字内联位移
      el.style.transform = "";
      el.style.transformOrigin = "";
      if (s.magneticEl) {
        const label = findMagnetLabel(el);
        if (label) {
          label.style.transform = "";
          label.style.transition = "";
        }
        s.magneticEl = null;
      }
      s.p = 0; s.pv = 0; s.h = 0; s.hv = 0; s.mx = 0; s.my = 0; s.mxv = 0; s.myv = 0;
      items.delete(el);
    }
  }

  if (active || items.size > 0) {
    rafId = requestAnimationFrame(step);
  } else {
    rafId = 0;
    lastTime = 0;
  }
}

function findMagnetLabel(el) {
  return el.querySelector(
    ".fc-sb-label, [data-fc-label], span:not(.fc-pill-glider):not(.fc-sb-bg):not(.fc-sb-indicator):not(.fc-sb-sr)",
  );
}

function isTargetDisabled(el) {
  return Boolean(el.disabled || el.classList.contains("is-disabled") || el.getAttribute("aria-disabled") === "true");
}

function ensureLoop() {
  if (!rafId) {
    lastTime = 0;
    rafId = requestAnimationFrame(step);
  }
}

function resetMagnetTargets() {
  for (const s of items.values()) {
    if (s.magneticEl) { s.mxTarget = 0; s.myTarget = 0; }
  }
}

export function initButtonPhysics() {
  if (initialized || typeof document === "undefined") return () => {};
  initialized = true;

  const onPointerDown = (event) => {
    if (event.button !== 0 && event.pointerType === "mouse") return;
    const el = findManaged(event.target);
    if (!el || isTargetDisabled(el)) return;
    if (prefersReducedMotion()) return;
    const s = getState(el);
    s.pressing = true;
    ensureLoop();
  };

  const releaseAll = () => {
    let changed = false;
    for (const s of items.values()) {
      if (s.pressing) { s.pressing = false; changed = true; }
    }
    if (changed) ensureLoop();
  };

  const onPointerUp = () => releaseAll();

  const onPointerOver = (event) => {
    if (event.pointerType === "touch") return;
    const el = findManaged(event.target);
    if (!el) return;
    const s = getState(el);
    if (!s.hovering) {
      s.hovering = true;
      ensureLoop();
    }
  };

  const onPointerOut = (event) => {
    const el = findManaged(event.target);
    if (!el) return;
    if (event.relatedTarget && el.contains(event.relatedTarget)) return;
    const s = items.get(el);
    if (s) {
      s.hovering = false;
      if (!s.pressing) {
        s.mxTarget = 0;
        s.myTarget = 0;
      }
      ensureLoop();
    }
  };

  // 指针在文档内移动时更新磁吸（只遍历标记了 data-fc-magnetic 的少量主按钮）
  let lastHighlightEl = null;

  const onPointerMove = (event) => {
    // 指针跟随高光 CSS 变量（仅写当前命中的按钮，直接改 style，不走响应式）
    const hoverBtn = event.target instanceof Element
      ? event.target.closest(SELECTOR)
      : null;
    if (lastHighlightEl && lastHighlightEl !== hoverBtn && lastHighlightEl.isConnected) {
      lastHighlightEl.style.removeProperty("--fc-bx");
      lastHighlightEl.style.removeProperty("--fc-by");
    }
    lastHighlightEl = hoverBtn;
    if (hoverBtn) {
      const r = hoverBtn.getBoundingClientRect();
      hoverBtn.style.setProperty("--fc-bx", `${(event.clientX - r.left).toFixed(1)}px`);
      hoverBtn.style.setProperty("--fc-by", `${(event.clientY - r.top).toFixed(1)}px`);
    }

    if (event.pointerType === "touch") return;
    const magnets = document.querySelectorAll(MAGNETIC_SELECTOR);
    if (!magnets.length) return;
    const reduced = prefersReducedMotion();

    magnets.forEach((magnet) => {
      // 如果 data-fc-magnetic 标在包裹容器上，则找内部按钮；否则作用于自身
      const btn = magnet.matches(".el-button, .fc-btn, button")
        ? magnet
        : magnet.querySelector(".el-button, button");
      if (!btn || isTargetDisabled(btn)) return;
      const rect = btn.getBoundingClientRect();
      if (!rect.width || !rect.height) return;
      const cx = rect.left + rect.width / 2;
      const cy = rect.top + rect.height / 2;
      const dx = event.clientX - cx;
      const dy = event.clientY - cy;
      const radius = 140;
      const strength = Math.max(2, Math.min(rect.width * 0.12, 8));
      const near = !reduced && Math.hypot(dx, dy) < radius + Math.max(rect.width, rect.height) * 0.35;

      // 仅当指针靠近或该按钮尚在回弹途中时才激活积分状态，远离时零 DOM 写入
      if (!near && !items.has(btn)) return;

      const s = getState(btn);
      s.magneticEl = btn;
      if (near) {
        const localX = Math.max(-rect.width / 2, Math.min(rect.width / 2, event.clientX - rect.left - rect.width / 2));
        const localY = Math.max(-rect.height / 2, Math.min(rect.height / 2, event.clientY - rect.top - rect.height / 2));
        const len = Math.hypot(localX, localY) || 1;
        const clampedLen = Math.min(len, strength);
        s.mxTarget = (localX / len) * clampedLen;
        s.myTarget = (localY / len) * clampedLen;
      } else {
        s.mxTarget = 0;
        s.myTarget = 0;
      }
      ensureLoop();
    });
  };

  const onKeyDown = (event) => {
    if (event.repeat) return;
    if (event.key !== " " && event.key !== "Enter") return;
    const el = event.target?.closest?.(SELECTOR);
    if (!el || isTargetDisabled(el) || prefersReducedMotion()) return;
    const s = getState(el);
    s.pressing = true;
    ensureLoop();
  };

  const onKeyUp = (event) => {
    if (event.key !== " " && event.key !== "Enter") return;
    releaseAll();
  };

  const onVisibilityChange = () => {
    if (document.hidden) {
      releaseAll();
      resetMagnetTargets();
    }
  };

  const onPointerLeaveDoc = () => {
    releaseAll();
    resetMagnetTargets();
    for (const s of items.values()) s.hovering = false;
    ensureLoop();
  };

  document.addEventListener("pointerdown", onPointerDown, { passive: true });
  window.addEventListener("pointerup", onPointerUp, { passive: true });
  window.addEventListener("pointercancel", onPointerUp, { passive: true });
  document.addEventListener("pointerover", onPointerOver, { passive: true });
  document.addEventListener("pointerout", onPointerOut, { passive: true });
  window.addEventListener("pointermove", onPointerMove, { passive: true });
  document.addEventListener("keydown", onKeyDown);
  document.addEventListener("keyup", onKeyUp);
  document.addEventListener("visibilitychange", onVisibilityChange);
  document.documentElement.addEventListener("mouseleave", onPointerLeaveDoc);

  return () => {
    document.removeEventListener("pointerdown", onPointerDown);
    window.removeEventListener("pointerup", onPointerUp);
    window.removeEventListener("pointercancel", onPointerUp);
    document.removeEventListener("pointerover", onPointerOver);
    document.removeEventListener("pointerout", onPointerOut);
    window.removeEventListener("pointermove", onPointerMove);
    document.removeEventListener("keydown", onKeyDown);
    document.removeEventListener("keyup", onKeyUp);
    document.removeEventListener("visibilitychange", onVisibilityChange);
    document.documentElement.removeEventListener("mouseleave", onPointerLeaveDoc);
    if (rafId) cancelAnimationFrame(rafId);
    rafId = 0;
    items.clear();
    lastHighlightEl = null;
    initialized = false;
  };
}
