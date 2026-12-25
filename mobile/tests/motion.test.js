import assert from "node:assert/strict";
import { test } from "node:test";
import {
  FEEL_CURVE_PARAMS,
  createHoldTimer,
  installTouchJelly,
  safeVibrate,
} from "../common/motion.js";

test("motion params expose FeelCurve spring and hold timing", () => {
  assert.equal(FEEL_CURVE_PARAMS.holdDeleteMs, 1300);
  assert.match(FEEL_CURVE_PARAMS.springCurve, /cubic-bezier/);
  assert.ok(FEEL_CURVE_PARAMS.tabEnterMs <= 240);
});

test("hold timer completes only after the full hold duration and exactly once", () => {
  let clock = 1000;
  const completed = [];
  const cancelled = [];
  const ratios = [];
  const timer = createHoldTimer({
    holdMs: 1300,
    stepMs: 16,
    now: () => clock,
    onProgress: (key, ratio) => ratios.push([key, ratio]),
    onComplete: (key) => completed.push(key),
    onCancel: (key, ratio) => cancelled.push([key, ratio]),
  });

  assert.equal(timer.start("cl:1"), true);
  assert.equal(timer.start("cl:1"), false, "duplicate start while holding must be ignored");
  clock += 800;
  timer.cancel();
  assert.deepEqual(completed, []);
  assert.equal(cancelled.length, 1);
  assert.ok(Math.abs(cancelled[0][1] - 800 / 1300) < 0.001);
  assert.equal(ratios.at(-1)[1], 0, "progress resets after cancel");

  // 真正跑一遍异步 tick 到蓄满
  return new Promise((resolve) => {
    const done = [];
    const realTimer = createHoldTimer({
      holdMs: 60,
      stepMs: 16,
      onComplete: (key) => {
        done.push(key);
        assert.deepEqual(done, ["cm:9"]);
        setTimeout(() => {
          assert.equal(done.length, 1, "completion must fire once");
          resolve();
        }, 50);
      },
    });
    realTimer.start("cm:9");
  });
});

test("hold timer dispose cancels silently", () => {
  let cancelledCount = 0;
  let completedCount = 0;
  const timer = createHoldTimer({
    holdMs: 40,
    stepMs: 10,
    onCancel: () => { cancelledCount += 1; },
    onComplete: () => { completedCount += 1; },
  });
  timer.start("k");
  timer.dispose();
  return new Promise((resolve) => {
    setTimeout(() => {
      assert.equal(cancelledCount, 0);
      assert.equal(completedCount, 0);
      resolve();
    }, 60);
  });
});

test("motion guards are safe in Node and without vibrate APIs", () => {
  const previousUni = globalThis.uni;
  try {
    delete globalThis.uni;
    assert.doesNotThrow(() => safeVibrate());
    let vibrated = 0;
    globalThis.uni = { vibrateShort: () => { vibrated += 1; } };
    safeVibrate();
    assert.equal(vibrated, 1);

    globalThis.uni = { vibrateShort: () => { throw new Error("unsupported"); } };
    assert.doesNotThrow(() => safeVibrate());

    const cleanup = installTouchJelly();
    assert.equal(typeof cleanup, "function");
    assert.doesNotThrow(cleanup);
  } finally {
    if (previousUni === undefined) delete globalThis.uni;
    else globalThis.uni = previousUni;
  }
});
