import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { extractBackendOrigin, normalizeBackendUrl } from "../common/api.js";
import { toWebSocketUrl } from "../common/realtime.js";
import "./api.test.js";
import "./realtime.test.js";
import "./task-detail.test.js";
import "./motion.test.js";
import "./scan-permission.test.js";

test("PC hotspot address keeps the demo port for HTTP and WebSocket", () => {
  const origin = normalizeBackendUrl(" http://192.168.137.1:8082/ ");
  assert.equal(origin, "http://192.168.137.1:8082");
  assert.equal(toWebSocketUrl(origin), "ws://192.168.137.1:8082/ws");
});

test("Android uses Vue 3 and accepts the emulator host for HTTP and WebSocket", () => {
  const manifest = JSON.parse(readFileSync(new URL("../manifest.json", import.meta.url), "utf8"));
  assert.equal(manifest.vueVersion, "3");
  assert.equal(manifest["app-plus"].distribute.android.packagename, "cn.taskflow.mobile");
  const origin = normalizeBackendUrl("http://10.0.2.2:8081/");
  assert.equal(origin, "http://10.0.2.2:8081");
  assert.equal(toWebSocketUrl(origin), "ws://10.0.2.2:8081/ws");
});

test("mobile origins work without a browser URL constructor and normalize default ports", () => {
  const original = globalThis.URL;
  try {
    globalThis.URL = undefined;
    for (const [input, origin, socket] of [
      ["http://10.0.2.2:8081/", "http://10.0.2.2:8081", "ws://10.0.2.2:8081/ws"],
      [" HTTP://172.16.0.1:80/ ", "http://172.16.0.1", "ws://172.16.0.1/ws"],
      ["HTTPS://172.31.0.1:443", "https://172.31.0.1", "wss://172.31.0.1/ws"],
      ["https://192.168.0.1:65535", "https://192.168.0.1:65535", "wss://192.168.0.1:65535/ws"],
    ]) {
      assert.equal(normalizeBackendUrl(input), origin);
      assert.equal(toWebSocketUrl(input), socket);
    }
  } finally {
    globalThis.URL = original;
  }
});

test("HTTP and WebSocket reject ambiguous, out-of-range and non-root origins", () => {
  for (const value of [
    "http://012.0.2.2", "http://10.0.02.2", "http://10.0.2.256", "http://10.2",
    "http://172.15.0.1", "http://172.32.0.1", "http://0x0a000202", "ws://10.0.2.2",
    "http://10.0.2.2:", "http://10.0.2.2:0", "http://10.0.2.2:65536", "http://10.0.2.2:080",
    "http://10.0.2.2//", "http://10.0.2.2/..", "http://10.0.2.2?", "http://10.0.2.2#",
  ]) {
    for (const parse of [normalizeBackendUrl, toWebSocketUrl]) {
      assert.throws(() => parse(value), { code: "INVALID_BACKEND_URL" }, value);
    }
  }
});

test("extractBackendOrigin pulls a clean private IPv4 origin without browser URL", () => {
  const originalURL = globalThis.URL;
  try {
    globalThis.URL = undefined;
    assert.equal(extractBackendOrigin(" http://10.121.194.80:8082/ "), "http://10.121.194.80:8082");
    assert.equal(extractBackendOrigin("HTTP://192.168.137.1:8082/profile?x=1"), "http://192.168.137.1:8082");
    assert.equal(extractBackendOrigin("https://172.20.0.5"), "https://172.20.0.5");
    for (const bad of [
      "", null, "javascript:alert(1)", "http://127.0.0.1:8082", "http://localhost:8082",
      "http://169.254.1.1:8082", "https://example.com:8082", "http://10.0.02.2:8082",
      "http://192.168.1.1:0", "http://192.168.1.1:99999",
    ]) {
      assert.equal(extractBackendOrigin(bad), null, String(bad));
    }
  } finally {
    globalThis.URL = originalURL;
  }
});
