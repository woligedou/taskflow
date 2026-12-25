// TaskFlow 移动端 FeelCurve 同源手感核心（纯 JS，零第三方依赖）
// 约束：顶层不访问 window/document；所有副作用方法内置环境守卫，确保 Node 测试与 App/H5 双端安全。

export const FEEL_CURVE_PARAMS = Object.freeze({
  springCurve: "cubic-bezier(0.22, 1.32, 0.36, 1)",
  smoothCurve: "cubic-bezier(0.2, 0.8, 0.2, 1)",
  pressCurve: "cubic-bezier(0.2, 0.8, 0.2, 1)",
  tabEnterMs: 220,
  listStaggerMs: 26,
  skeletonShimmerMs: 1400,
  holdDeleteMs: 1300,
  toastDurationMs: 2400,
});

// uni-app 震动安全封装：H5 不支持或 Node 测试无 uni.vibrateShort 时静默跳过。
export function safeVibrate() {
  try {
    if (typeof uni !== "undefined" && typeof uni.vibrateShort === "function") {
      uni.vibrateShort();
    }
  } catch {
    // 忽略低端机型或权限导致的震动异常
  }
}

/**
 * 果冻按压弹簧（全局 touch 事件委托）：
 * 按下时横向微撑纵向压扁（液态果冻形变），松手时用带过冲的弹簧曲线回弹。
 * 自动跳过：disabled、分段器按钮（由共享滑块主导）、看板滑动卡（保留横滑手势）、长按删除按钮。
 */
export function installTouchJelly(options = {}) {
  if (typeof document === "undefined" || typeof document.addEventListener !== "function") {
    return () => {};
  }
  const {
    selector = "button:not([disabled]), uni-button:not([disabled]), .jelly-btn",
    excludeSelector = ".seg button, .seg uni-button, .board-seg button, .board-seg uni-button, .hold-btn, .kcard, .tabbar-item, [disabled]",
    pressMs = 160,
    releaseMs = 460,
    releaseCurve = "cubic-bezier(0.22, 1.42, 0.36, 1)",
    pressCurve = "cubic-bezier(0.2, 0.8, 0.2, 1)",
  } = options;

  let currentEl = null;
  let safetyTimer = null;

  function resetCurrent() {
    if (safetyTimer) {
      clearTimeout(safetyTimer);
      safetyTimer = null;
    }
    const el = currentEl;
    currentEl = null;
    if (!el) return;
    try {
      el.style.transition = `transform ${releaseMs}ms ${releaseCurve}`;
      el.style.transform = "";
      const clearInline = () => {
        if (el.style.transition.includes(`${releaseMs}ms`)) {
          el.style.transition = "";
        }
      };
      setTimeout(clearInline, releaseMs + 40);
    } catch {
      // 节点已卸载时忽略
    }
  }

  function findTarget(target) {
    if (!target || typeof target.closest !== "function") return null;
    const el = target.closest(selector);
    if (!el) return null;
    if (typeof el.closest === "function" && el.closest(excludeSelector)) return null;
    if (el.getAttribute?.("disabled") !== null && el.getAttribute?.("disabled") !== undefined) return null;
    if (el.getAttribute?.("aria-disabled") === "true") return null;
    return el;
  }

  function onTouchStart(event) {
    const el = findTarget(event.target);
    if (!el) return;
    if (currentEl && currentEl !== el) resetCurrent();
    currentEl = el;
    try {
      const rect = el.getBoundingClientRect ? el.getBoundingClientRect() : { width: 120 };
      const isRound = rect.width > 0 && rect.width < 72;
      el.style.transition = `transform ${pressMs}ms ${pressCurve}`;
      el.style.transform = isRound
        ? "scale3d(0.88, 0.88, 1)"
        : "scale3d(1.03, 0.91, 1)";
    } catch {
      // 忽略测量异常
    }
    // 兜底防 WebView 偶发丢失 touchend 导致按钮卡在压缩态
    if (safetyTimer) clearTimeout(safetyTimer);
    safetyTimer = setTimeout(resetCurrent, 1800);
  }

  function onTouchEnd() {
    if (currentEl) resetCurrent();
  }

  document.addEventListener("touchstart", onTouchStart, { passive: true, capture: true });
  document.addEventListener("touchend", onTouchEnd, { passive: true, capture: true });
  document.addEventListener("touchcancel", onTouchEnd, { passive: true, capture: true });

  return () => {
    resetCurrent();
    document.removeEventListener("touchstart", onTouchStart, { capture: true });
    document.removeEventListener("touchend", onTouchEnd, { capture: true });
    document.removeEventListener("touchcancel", onTouchEnd, { capture: true });
  };
}

/**
 * 长按确认计时器（蓄力进度 0 -> 1）：
 * 达到 holdMs 时触发 onComplete(key)，提前取消触发 onCancel(key, ratio)。
 * 纯 JS 定时器，Node 测试可控，不依赖 rAF。
 */
export function createHoldTimer(options = {}) {
  const {
    holdMs = FEEL_CURVE_PARAMS.holdDeleteMs,
    stepMs = 16,
    now = () => Date.now(),
    onProgress = () => {},
    onStart = () => {},
    onComplete = () => {},
    onCancel = () => {},
  } = options;

  let timer = null;
  let activeKey = null;
  let startedAt = 0;

  function clearTimer() {
    if (timer) {
      clearTimeout(timer);
      timer = null;
    }
  }

  function tick() {
    timer = null;
    if (activeKey == null) return;
    const elapsed = now() - startedAt;
    const ratio = Math.max(0, Math.min(1, elapsed / holdMs));
    onProgress(activeKey, ratio);
    if (ratio >= 1) {
      const finishedKey = activeKey;
      activeKey = null;
      onComplete(finishedKey);
      return;
    }
    timer = setTimeout(tick, stepMs);
  }

  function start(key) {
    if (activeKey != null) return false;
    activeKey = key;
    startedAt = now();
    clearTimer();
    onStart(key);
    onProgress(key, 0);
    timer = setTimeout(tick, stepMs);
    return true;
  }

  function cancel(emitCancel = true) {
    if (activeKey == null) return;
    const key = activeKey;
    const ratio = Math.max(0, Math.min(1, (now() - startedAt) / holdMs));
    activeKey = null;
    clearTimer();
    onProgress(key, 0);
    if (emitCancel) onCancel(key, ratio);
  }

  return {
    start,
    cancel,
    isActive: () => activeKey != null,
    activeKey: () => activeKey,
    dispose: () => cancel(false),
  };
}
