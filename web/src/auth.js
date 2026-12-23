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

async function request(path, { method = "GET", token, body } = {}) {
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
  return envelope.data;
}

export function signIn(username, password, rememberMe) {
  return request("/api/auth/login", {
    method: "POST",
    body: { username, password, rememberMe },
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
