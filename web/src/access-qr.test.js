import assert from "node:assert/strict";
import { test } from "node:test";
import { fetchAccessInfo } from "./workspace.js";
import {
  ACCESS_QR_REFRESH_MS,
  accessCountdownSeconds,
  formatAccessCandidateLabel,
  formatAccessClock,
  pickAccessUrl,
} from "./access-qr.js";

test("access QR interval is exactly 30 seconds and countdown rounds up without going negative", () => {
  assert.equal(ACCESS_QR_REFRESH_MS, 30000);
  const start = 1_700_000_000_000;
  assert.equal(accessCountdownSeconds(start + 30000, start), 30);
  assert.equal(accessCountdownSeconds(start + 30000, start + 1200), 29);
  assert.equal(accessCountdownSeconds(start + 30000, start + 29500), 1);
  assert.equal(accessCountdownSeconds(start + 30000, start + 30000), 0);
  assert.equal(accessCountdownSeconds(start + 30000, start + 99000), 0);
});

test("pickAccessUrl uses the LAN primary address and never falls back to loopback", () => {
  const info = {
    url: "http://10.121.194.80:8082",
    candidates: [
      { ip: "10.121.194.80", url: "http://10.121.194.80:8082", label: "Wi-Fi" },
      { ip: "192.168.137.1", url: "http://192.168.137.1:8082", label: "移动热点" },
    ],
  };
  assert.deepEqual(pickAccessUrl(info), { url: "http://10.121.194.80:8082", ip: "10.121.194.80" });
  // Manually selected hotspot IP is preserved on subsequent 30s refreshes while still present.
  assert.deepEqual(pickAccessUrl(info, "192.168.137.1"), { url: "http://192.168.137.1:8082", ip: "192.168.137.1" });
  // Selected IP disappeared (e.g. hotspot turned off): falls back to new primary LAN IP.
  assert.deepEqual(pickAccessUrl(info, "192.168.50.9"), { url: "http://10.121.194.80:8082", ip: "10.121.194.80" });
  // No LAN network available: returns empty instead of 127.0.0.1.
  assert.deepEqual(pickAccessUrl({ url: null, candidates: [] }), { url: "", ip: "" });
  assert.deepEqual(pickAccessUrl(null), { url: "", ip: "" });
});

test("candidate label and clock formatting are readable", () => {
  assert.equal(formatAccessCandidateLabel({ label: "Wi-Fi", ip: "10.121.194.80" }), "Wi-Fi · 10.121.194.80");
  assert.equal(formatAccessCandidateLabel({ ip: "192.168.137.1" }), "局域网 · 192.168.137.1");
  assert.match(formatAccessClock(Date.now()), /^\d{2}:\d{2}:\d{2}$/);
  assert.equal(formatAccessClock("not-a-date"), "");
});

test("fetchAccessInfo calls /api/access-info with bearer token and normalizes candidates", async () => {
  const calls = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (path, options) => {
    calls.push({ path, options });
    return {
      ok: true,
      status: 200,
      json: async () => ({
        code: "OK",
        data: { url: "http://10.121.194.80:8082", port: 8082, candidates: [{ ip: "10.121.194.80", url: "http://10.121.194.80:8082", label: "Wi-Fi" }] },
      }),
    };
  };
  try {
    const data = await fetchAccessInfo("token-123");
    assert.equal(calls.length, 1);
    assert.equal(calls[0].path, "/api/access-info");
    assert.equal(calls[0].options.headers.Authorization, "Bearer token-123");
    assert.equal(calls[0].options.cache, "no-store");
    assert.equal(data.url, "http://10.121.194.80:8082");
    assert.equal(data.candidates.length, 1);
  } finally {
    globalThis.fetch = originalFetch;
  }
});
