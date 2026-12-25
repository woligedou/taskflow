const STORAGE_KEY = "taskflow.auth.v1";

function availableStorageAreas() {
  if (typeof window === "undefined") return [];
  const areas = [];
  for (const name of ["localStorage", "sessionStorage"]) {
    try {
      areas.push(window[name]);
    } catch {
      // A browser can disable a storage area independently.
    }
  }
  return areas;
}

export class ApiError extends Error {
  constructor(status, code, message) {
    super(message);
    this.name = "ApiError";
    this.status = status;
    this.code = code;
  }
}

async function request(path, { method = "GET", token, body, expectedStatus } = {}) {
  const headers = { Accept: "application/json" };
  if (token) headers.Authorization = `Bearer ${token}`;
  if (body !== undefined) headers["Content-Type"] = "application/json";

  let response;
  try {
    response = await fetch(path, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
      cache: "no-store",
    });
  } catch {
    throw new ApiError(0, "NETWORK_ERROR", "无法连接认证服务，请检查网络后重试。");
  }

  let envelope;
  try {
    envelope = await response.json();
  } catch {
    const unavailable = response.status >= 500;
    throw new ApiError(
      response.status,
      unavailable ? "AUTH_UNAVAILABLE" : "INVALID_RESPONSE",
      unavailable
        ? "认证服务暂时不可用，请检查电脑端服务后重试。"
        : "认证服务返回格式异常，请稍后重试。",
    );
  }

  if (!response.ok || envelope?.code !== "OK") {
    throw new ApiError(
      response.status,
      envelope?.code ?? "INVALID_RESPONSE",
      envelope?.message || "请求未能完成，请稍后重试。",
    );
  }
  if (expectedStatus && response.status !== expectedStatus) {
    throw new ApiError(response.status, "INVALID_RESPONSE", "认证服务返回状态异常。");
  }
  return envelope.data;
}

// Match Java String.strip / Character.isWhitespace, including their non-breaking space exclusions.
const javaWhitespace = /[\u0009-\u000d\u001c-\u0020\u1680\u2000-\u2006\u2008-\u200a\u2028\u2029\u205f\u3000]/u;
const control = /[\u0000-\u001f\u007f-\u009f]/u;

function normalizeName(value) {
  if (typeof value !== "string") return "";
  let start = 0;
  let end = value.length;
  while (start < end && javaWhitespace.test(value[start])) start++;
  while (end > start && javaWhitespace.test(value[end - 1])) end--;
  return value.slice(start, end).normalize("NFC");
}

export async function registerAccount(form) {
  const username = normalizeName(form.username);
  const nickname = normalizeName(form.nickname);
  const { password, confirmPassword } = form;
  if (!username || Array.from(username).length > 64 || javaWhitespace.test(username) || control.test(username)) {
    throw new ApiError(0, "INVALID_REGISTRATION", "用户名需为 1 至 64 个字符，不能包含空白或控制字符。");
  }
  if (!nickname || Array.from(nickname).length > 80 || control.test(nickname)) {
    throw new ApiError(0, "INVALID_REGISTRATION", "昵称需为 1 至 80 个字符，不能包含控制字符。");
  }
  if (typeof password !== "string" || Array.from(password).length < 8
      || new TextEncoder().encode(password).length > 72 || !normalizeName(password)) {
    throw new ApiError(0, "INVALID_REGISTRATION", "密码至少 8 个字符，不能全为空白，且不能超过 72 个 UTF-8 字节。");
  }
  if (password !== confirmPassword) {
    throw new ApiError(0, "INVALID_REGISTRATION", "两次输入的密码不一致。");
  }
  const data = await request("/api/auth/register", {
    method: "POST",
    expectedStatus: 201,
    body: { username, password, nickname },
  });
  const user = data?.user;
  if (!Number.isSafeInteger(user?.id) || user.id < 1 || user.username !== username
      || user.nickname !== nickname || user.role !== "USER" || user.mustChangePassword !== false) {
    throw new ApiError(201, "INVALID_RESPONSE", "注册结果格式异常，请检查账号后重试。");
  }
  return user;
}

export function signIn(username, password, rememberMe) {
  return request("/api/auth/login", {
    method: "POST",
    body: { username: normalizeName(username), password, rememberMe },
  });
}

export async function fetchCurrentUser(token) {
  const data = await request("/api/users/me", { token });
  return data.user;
}

export function signOut(token) {
  return request("/api/auth/logout", { method: "POST", token });
}

export async function updatePassword(token, currentPassword, newPassword) {
  const data = await request("/api/users/me/password", {
    method: "PUT",
    token,
    body: { currentPassword, newPassword },
  });
  return data.user;
}

export function readStoredSession() {
  for (const storage of availableStorageAreas()) {
    let raw;
    try {
      raw = storage.getItem(STORAGE_KEY);
    } catch {
      continue;
    }
    if (!raw) continue;

    try {
      const session = JSON.parse(raw);
      if (typeof session?.token === "string" && session.token.length > 0) return session;
    } catch {
      // Discard malformed persisted state so it does not recur on every reload.
    }
    try {
      storage.removeItem(STORAGE_KEY);
    } catch {
      // Ignore storage cleanup failures; the session is still treated as absent.
    }
  }
  return null;
}

export function storeSession(loginData, rememberMe) {
  try {
    window.localStorage.removeItem(STORAGE_KEY);
    window.sessionStorage.removeItem(STORAGE_KEY);
    const storage = rememberMe ? window.localStorage : window.sessionStorage;
    storage.setItem(STORAGE_KEY, JSON.stringify({
      token: loginData.token,
      tokenType: loginData.tokenType,
      expiresAt: loginData.expiresAt,
      user: loginData.user,
    }));
    return true;
  } catch {
    return false;
  }
}

export function clearStoredSession() {
  for (const storage of availableStorageAreas()) {
    try {
      storage.removeItem(STORAGE_KEY);
    } catch {
      // The in-memory auth state is still cleared by the caller.
    }
  }
}
