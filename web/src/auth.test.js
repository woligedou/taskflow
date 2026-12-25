import assert from "node:assert/strict";
import { test } from "node:test";
import {
  ApiError,
  clearStoredSession,
  fetchCurrentUser,
  readStoredSession,
  registerAccount,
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

const registration = {
  username: "tester",
  nickname: "测试成员",
  password: "test-password",
  confirmPassword: "test-password",
};

function registeredUser({ username, nickname } = registration) {
  return { id: 7, username, nickname, role: "USER", mustChangePassword: false };
}

test("registration sends normalized public fields and never sends confirmation or login preferences", async (t) => {
  const calls = [];
  const user = registeredUser({ username: "Caf\u00e9", nickname: "新 成员" });
  t.after(mockFetch(async (path, options) => {
    calls.push({ path, options });
    return response({ code: "OK", data: { user } }, 201);
  }));
  const password = " 123456 ";
  assert.deepEqual(await registerAccount({
    username: "\u3000Cafe\u0301 \t",
    nickname: "\t新 成员\u3000",
    password,
    confirmPassword: password,
    rememberMe: true,
  }), user);
  assert.equal(calls.length, 1);
  const [{ path, options }] = calls;
  assert.equal(path, "/api/auth/register");
  assert.equal(options.method, "POST");
  assert.equal(options.headers.Authorization, undefined);
  assert.equal(options.headers["Content-Type"], "application/json");
  assert.equal(options.cache, "no-store");
  assert.deepEqual(JSON.parse(options.body), {
    username: user.username, nickname: user.nickname, password,
  });
});

test("registration validates Unicode lengths, UTF-8 password bytes and confirmation before sending", async (t) => {
  let requests = 0;
  t.after(mockFetch(async (_path, options) => {
    requests++;
    const user = registeredUser(JSON.parse(options.body));
    return response({ code: "OK", data: { user } }, 201);
  }));
  for (const invalid of [
    { username: " \t " }, { username: "a\u2002b" }, { username: "a\u007fb" },
    { username: "x".repeat(65) }, { nickname: "\u3000" }, { nickname: "a\u001bb" },
    { nickname: "x".repeat(81) }, { confirmPassword: "different" },
    ...["1234567", " ".repeat(8), "字".repeat(25)].map((password) => ({
      password, confirmPassword: password,
    })),
  ]) {
    await assert.rejects(registerAccount({ ...registration, ...invalid }), { code: "INVALID_REGISTRATION" });
  }
  assert.equal(requests, 0);
  const password = "字".repeat(24);
  const username = "\u{20000}".repeat(64);
  const nickname = "\u{20000}".repeat(80);
  const user = await registerAccount({ username, nickname, password, confirmPassword: password });
  assert.deepEqual(user, registeredUser({ username, nickname }));
  assert.equal(requests, 1);
});

test("registration keeps duplicate, service, network and malformed response failures distinct", async (t) => {
  const replies = [
    response({ code: "DUPLICATE" }, 409),
    response({ code: "AUTH_UNAVAILABLE" }, 503),
    response({ code: "OK", data: {} }, 201),
    response({ code: "OK", data: { user: registeredUser({ ...registration, username: "other" }) } }, 201),
  ];
  t.after(mockFetch(async () => {
    if (!replies.length) throw new TypeError("connection refused");
    return replies.shift();
  }));
  for (const code of ["DUPLICATE", "AUTH_UNAVAILABLE", "INVALID_RESPONSE", "INVALID_RESPONSE", "NETWORK_ERROR"]) {
    await assert.rejects(registerAccount(registration), { code });
  }
});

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
