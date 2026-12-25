// FeelCurve 同源物理核心：半隐式欧拉弹簧积分 + Newton 迭代三次贝塞尔 + reduced-motion 监听
// 零第三方依赖；供指令与组件共用。

export function prefersReducedMotion() {
  try {
    return Boolean(window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches);
  } catch {
    return false;
  }
}

export function onReducedMotionChange(callback) {
  if (!window.matchMedia) return () => {};
  const mq = window.matchMedia("(prefers-reduced-motion: reduce)");
  const handler = (event) => callback(Boolean(event.matches));
  if (mq.addEventListener) {
    mq.addEventListener("change", handler);
    return () => mq.removeEventListener("change", handler);
  }
  mq.addListener(handler);
  return () => mq.removeListener(handler);
}

// 解三次贝塞尔 x(t) = progress（Newton-Raphson 迭代，最多次数与容差可配，与 FeelCurve 同源）
export function cubicBezierSolver(x1, y1, x2, y2, { maxIterations = 8, epsilon = 1e-6 } = {}) {
  const cx = 3 * x1;
  const bx = 3 * (x2 - x1) - cx;
  const ax = 1 - cx - bx;
  const cy = 3 * y1;
  const by = 3 * (y2 - y1) - cy;
  const ay = 1 - cy - by;

  const sampleX = (t) => ((ax * t + bx) * t + cx) * t;
  const sampleY = (t) => ((ay * t + by) * t + cy) * t;
  const sampleDerivX = (t) => (3 * ax * t + 2 * bx) * t + cx;

  function solveT(x) {
    if (x <= 0) return 0;
    if (x >= 1) return 1;
    let t = x;
    for (let i = 0; i < maxIterations; i += 1) {
      const err = sampleX(t) - x;
      if (Math.abs(err) < epsilon) return t;
      const deriv = sampleDerivX(t);
      if (Math.abs(deriv) < 1e-7) break;
      t -= err / deriv;
      if (t < 0) { t = 0; break; }
      if (t > 1) { t = 1; break; }
    }
    // 二分兜底，保证任何退化参数下都收敛
    let lo = 0, hi = 1;
    t = x;
    for (let i = 0; i < 24; i += 1) {
      const val = sampleX(t);
      if (Math.abs(val - x) < epsilon) return t;
      if (val < x) lo = t; else hi = t;
      t = (lo + hi) / 2;
    }
    return t;
  }

  return (progress) => {
    if (progress <= 0) return 0;
    if (progress >= 1) return 1;
    return sampleY(solveT(progress));
  };
}

// 通用单值半隐式欧拉弹簧循环：只通过 onFrame 输出数值，由调用方直接写 DOM/CSS 变量，不走响应式每帧 setState。
export function createSpringLoop({ stiffness = 260, damping = 20, mass = 1, precision = 0.0008, onFrame, onRest }) {
  let value = 0;
  let target = 0;
  let velocity = 0;
  let rafId = 0;
  let lastTime = 0;
  let disposed = false;
  let config = { stiffness, damping, mass };

  function step(now) {
    if (disposed) return;
    if (!lastTime) lastTime = now;
    const dt = Math.min(Math.max((now - lastTime) / 1000, 0.001), 1 / 30);
    lastTime = now;
    const { stiffness: k, damping: c, mass: m } = config;
    // 子步细分，避免高刚度（如 640）在 60Hz 下数值发散
    const subSteps = 4;
    const h = dt / subSteps;
    for (let i = 0; i < subSteps; i += 1) {
      const force = -k * (value - target) - c * velocity;
      velocity += (force / m) * h;
      value += velocity * h;
    }
    onFrame?.(value, velocity);
    if (Math.abs(value - target) < precision && Math.abs(velocity) < precision * 20) {
      value = target;
      velocity = 0;
      rafId = 0;
      lastTime = 0;
      onFrame?.(value, velocity);
      onRest?.(value);
      return;
    }
    rafId = requestAnimationFrame(step);
  }

  function ensureRunning() {
    if (!rafId && !disposed) {
      lastTime = 0;
      rafId = requestAnimationFrame(step);
    }
  }

  return {
    get value() { return value; },
    get velocity() { return velocity; },
    get target() { return target; },
    get running() { return Boolean(rafId); },
    set(valueNow, velocityNow = 0) {
      value = valueNow;
      target = valueNow;
      velocity = velocityNow;
      if (rafId) cancelAnimationFrame(rafId);
      rafId = 0;
      lastTime = 0;
      onFrame?.(value, velocity);
    },
    setTarget(next, nextConfig = {}) {
      target = next;
      if (nextConfig.stiffness !== undefined) config.stiffness = nextConfig.stiffness;
      if (nextConfig.damping !== undefined) config.damping = nextConfig.damping;
      if (nextConfig.mass !== undefined) config.mass = nextConfig.mass;
      if (prefersReducedMotion()) {
        this.set(next, 0);
        onRest?.(next);
        return;
      }
      ensureRunning();
    },
    kick(velocityBoost) {
      velocity += velocityBoost;
      ensureRunning();
    },
    configure(nextConfig) {
      config = { ...config, ...nextConfig };
    },
    dispose() {
      disposed = true;
      if (rafId) cancelAnimationFrame(rafId);
      rafId = 0;
    },
  };
}
