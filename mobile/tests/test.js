import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { normalizeBackendUrl } from "../common/api.js";
import { toWebSocketUrl } from "../common/realtime.js";
import "./api.test.js";
import "./realtime.test.js";
import "./task-detail.test.js";

test("Android uses Vue 3 and accepts the emulator host for HTTP and WebSocket", () => {
  const manifest = JSON.parse(readFileSync(new URL("../manifest.json", import.meta.url), "utf8"));
  assert.equal(manifest.vueVersion, "3");
  assert.equal(manifest["app-plus"].distribute.android.packagename, "cn.taskflow.mobile");
  const origin = normalizeBackendUrl("http://10.0.2.2:8081/");
  assert.equal(origin, "http://10.0.2.2:8081");
  assert.equal(toWebSocketUrl(origin), "ws://10.0.2.2:8081/ws");
});
