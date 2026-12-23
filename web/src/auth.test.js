import assert from "node:assert/strict";
import { test } from "node:test";
import {
  ApiError,
  clearStoredSession,
  fetchCurrentUser,
  readStoredSession,
  signIn,
  signOut,
  storeSession,
  updatePassword,
} from "./auth.js";

const storageKey = "taskflow.auth.v1";

function response(envelope, status = 200) {
  return {
    ok: status >= 200 && status < 300,
    status,
    json: async () => envelope,
  };
}

function mockFetch(handler) {
  const original = globalThis.fetch;
  globalThis.fetch = handler;
  return () => {
    globalThis.fetch = original;
  };
}

function memoryStorage() {
  const values = new Map();
  return {
    getItem: (key) => values.get(key) ?? null,
    setItem: (key, value) => values.set(key, String(value)),
    removeItem: (key) => values.delete(key),
  };
}

test("login sends the API v1 body and accepts the shared envelope", async () => {
  let request;
  const restore = mockFetch(async (path, options) => {
    request = { path, options };
    return response({
      code: "OK",
      data: { token: "test-token", tokenType: "Bearer", user: { username: "tester" } },
    });
  });
  try {
    const result = await signIn("tester", "temporary-test-password", true);
    assert.equal(request.path, "/api/auth/login");
    assert.equal(request.options.method, "POST");
    assert.deepEqual(JSON.parse(request.options.body), {
      username: "tester",
      password: "temporary-test-password",
      rememberMe: true,
    });
    assert.equal(request.options.cache, "no-store");
    assert.equal(result.user.username, "tester");
  } finally {
    restore();
  }
});

test("current-user, logout, and password-change requests use the bearer contract", async () => {
  const calls = [];
  const restore = mockFetch(async (path, options) => {
    calls.push({ path, options });
    return response({ code: "OK", data: { user: { username: "tester" } } });
  });
  try {
    assert.equal((await fetchCurrentUser("test-token")).username, "tester");
    await signOut("test-token");
    await updatePassword("test-token", "old-password", "new-password");
    assert.deepEqual(calls.map(({ path, options }) => [path, options.method, options.headers.Authorization]), [
      ["/api/users/me", "GET", "Bearer test-token"],
      ["/api/auth/logout", "POST", "Bearer test-token"],
      ["/api/users/me/password", "PUT", "Bearer test-token"],
    ]);
    assert.deepEqual(JSON.parse(calls[2].options.body), {
      currentPassword: "old-password",
      newPassword: "new-password",
    });
  } finally {
    restore();
  }
});

test("remembered and tab-only sessions use the selected storage and clear both areas", () => {
  const originalWindow = globalThis.window;
  const localStorage = memoryStorage();
  const sessionStorage = memoryStorage();
  globalThis.window = { localStorage, sessionStorage };
  const loginData = {
    token: "test-token",
    tokenType: "Bearer",
    expiresAt: "2099-01-01T00:00:00Z",
    user: { username: "tester" },
  };
  try {
    assert.equal(storeSession(loginData, false), true);
    assert.equal(localStorage.getItem(storageKey), null);
    assert.equal(JSON.parse(sessionStorage.getItem(storageKey)).token, "test-token");
    assert.equal(storeSession(loginData, true), true);
    assert.equal(sessionStorage.getItem(storageKey), null);
    assert.equal(JSON.parse(localStorage.getItem(storageKey)).user.username, "tester");
    clearStoredSession();
    assert.equal(localStorage.getItem(storageKey), null);
    assert.equal(sessionStorage.getItem(storageKey), null);
  } finally {
    if (originalWindow === undefined) delete globalThis.window;
    else globalThis.window = originalWindow;
  }
});

test("malformed persisted sessions are removed", () => {
  const originalWindow = globalThis.window;
  const localStorage = memoryStorage();
  const sessionStorage = memoryStorage();
  localStorage.setItem(storageKey, "{bad json");
  globalThis.window = { localStorage, sessionStorage };
  try {
    assert.equal(readStoredSession(), null);
    assert.equal(localStorage.getItem(storageKey), null);
  } finally {
    if (originalWindow === undefined) delete globalThis.window;
    else globalThis.window = originalWindow;
  }
});

test("non-JSON proxy failures are reported as an unavailable auth service", async () => {
  const restore = mockFetch(async () => ({
    ok: false,
    status: 502,
    json: async () => {
      throw new SyntaxError("not JSON");
    },
  }));
  try {
    await assert.rejects(
      signIn("tester", "temporary-test-password", false),
      (error) => error instanceof ApiError
        && error.code === "AUTH_UNAVAILABLE"
        && error.status === 502,
    );
  } finally {
    restore();
  }
});

test("network failures have a user-facing network error", async () => {
  const restore = mockFetch(async () => {
    throw new TypeError("connection refused");
  });
  try {
    await assert.rejects(
      signIn("tester", "temporary-test-password", false),
      (error) => error instanceof ApiError && error.code === "NETWORK_ERROR",
    );
  } finally {
    restore();
  }
});
