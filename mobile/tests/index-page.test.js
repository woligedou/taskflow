import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { test } from "node:test";
import { setImmediate } from "node:timers/promises";
import { fileURLToPath, pathToFileURL } from "node:url";
import { clearProjectRealtime } from "../common/realtime.js";
import { FakeSocketTask } from "./fake-socket.js";

const requireWeb = createRequire(new URL("../../web/package.json", import.meta.url));
const { createRenderer, proxyRefs } = requireWeb("vue");
const { parse, compileScript } = requireWeb("vue/compiler-sfc");
const source = new URL("../pages/index/index.vue", import.meta.url);
const { descriptor, errors } = parse(readFileSync(source, "utf8"), { filename: fileURLToPath(source) });
assert.deepEqual(errors, []);
const script = compileScript(descriptor, { id: "taskflow-index" });

// A data URL has no base directory. Resolve the SFC's imports without writing a build to disk.
let code = script.content;
for (const specifier of new Set(Object.values(script.imports).map((entry) => entry.source))) {
  const url = specifier.startsWith(".")
    ? new URL(specifier, source)
    : pathToFileURL(requireWeb.resolve(specifier));
  for (const quote of ["'", '"']) {
    code = code.replace(`from ${quote}${specifier}${quote}`, `from ${JSON.stringify(url.href)}`);
  }
}
const { default: Index } = await import(`data:text/javascript;base64,${Buffer.from(code).toString("base64")}`);
const renderer = createRenderer({ createComment: () => ({}), insert() {}, remove() {} });
const original = "http://10.0.2.2:8081";
const next = "http://192.168.1.15:8081";
const logout = ["POST", `${original}/api/auth/logout`, "Bearer test-session"];
const listPath = "/api/notifications";
const countPath = `${listPath}/unread-count`;
const notification = {
  id: 10, type: "PROJECT_JOINED", content: "Invitation", actorId: null, actorNickname: null,
  targetType: "PROJECT", projectId: 4, taskId: null, createdAt: "2026-12-22T12:00:00",
  isRead: false, readAt: null,
};
const firstPage = { page: 1, size: 20, total: 1, items: [notification] };

function hold(deferred, path) {
  let pending;
  deferred.set(path, (request) => { pending = request; });
  return (data, statusCode = 200) => pending.success({ statusCode, data: { code: "OK", data } });
}

async function signedInPage(t, { offlineLogout = false } = {}) {
  const previous = globalThis.uni;
  const storage = new Map([["taskflowBackendUrl", original]]);
  const requests = [];
  const deferred = new Map();
  const responses = {
    "/api/auth/login": { token: "test-session", user: { id: 1, username: "tester" } },
    "/api/projects": { items: [], total: 0 },
    "/api/notifications/unread-count": { count: 3 },
    [listPath]: firstPage,
    "/api/auth/logout": {},
    "/api/health": { database: "UP" },
  };
  globalThis.uni = {
    getStorageSync: (key) => storage.get(key),
    setStorageSync: (key, value) => storage.set(key, value),
    removeStorageSync: (key) => storage.delete(key),
    request({ method, url, header, success, fail }) {
      requests.push([method, url, header.Authorization]);
      const path = new URL(url).pathname;
      const pending = deferred.get(path);
      if (pending) {
        deferred.delete(path);
        return pending({ success, fail });
      }
      if (offlineLogout && path === "/api/auth/logout") return fail({});
      success({ statusCode: 200, data: { code: "OK", data: responses[path] } });
    },
  };
  let page;
  const app = renderer.createApp({
    setup(props, context) {
      page = proxyRefs(Index.setup(props, context));
      return () => null;
    },
  });
  t.after(() => {
    clearProjectRealtime();
    app.unmount();
    if (previous === undefined) delete globalThis.uni;
    else globalThis.uni = previous;
  });
  app.mount({});
  page.username = "tester";
  page.password = "test-password";
  await page.submitLogin();
  await setImmediate(); // Login starts the unread-count refresh without awaiting it.
  assert.equal(page.backendDraft, original);
  assert.equal(page.isAuthenticated, true);
  assert.equal(page.notificationUnreadCount, 3);
  requests.length = 0;
  return { page, storage, requests, responses, deferred };
}

test("logout ignores an unsaved server draft", async (t) => {
  const { page, storage, requests } = await signedInPage(t);
  page.backendDraft = next;
  await page.submitLogout();
  assert.deepEqual(requests, [logout]);
  assert.equal(storage.get("taskflowBackendUrl"), original);
  assert.equal(storage.has("taskflowMobileSession"), false);
});

test("saving an invalid address leaves the original session intact", async (t) => {
  const { page, storage, requests } = await signedInPage(t);
  page.backendDraft = "https://example.com";
  await page.saveAndCheckBackend();
  assert.deepEqual(requests, []);
  assert.ok(page.errorMessage);
  assert.equal(page.backendUrl, original);
  assert.equal(page.isAuthenticated, true);
  assert.equal(storage.get("taskflowMobileSession").token, "test-session");
  assert.equal(storage.get("taskflowMobileSession").backendUrl, original);
  assert.equal(storage.get("taskflowBackendUrl"), original);
});

test("a previous server's late project error cannot expire the next session", async (t) => {
  const { page, responses, requests, deferred } = await signedInPage(t);
  const finishProjects = hold(deferred, "/api/projects");
  const load = page.loadProjectsAndWork();
  page.backendDraft = next;
  await page.saveAndCheckBackend();
  responses["/api/auth/login"] = { token: "next-session", user: { id: 2, username: "new" } };
  await page.submitLogin();
  finishProjects(null, 401);
  await load;
  assert.equal(page.token, "next-session");
  assert.equal(page.user.id, 2);
  assert.equal(requests.some(([, url, auth]) => url.startsWith(next) && auth === logout[2]), false);
});

for (const offlineLogout of [false, true]) {
  test(`server switch isolates the old token when logout ${offlineLogout ? "fails" : "succeeds"}`, async (t) => {
    const { page, storage, requests } = await signedInPage(t, { offlineLogout });
    page.backendDraft = `${next}/`;
    await page.saveAndCheckBackend();
    assert.deepEqual(requests, [logout, ["GET", `${next}/api/health`, undefined]]);
    assert.equal(page.backendUrl, next);
    assert.equal(storage.get("taskflowBackendUrl"), next);
    assert.equal(storage.has("taskflowMobileSession"), false);
    assert.equal(page.token, "");
    assert.equal(page.user, null);
    assert.equal(page.notificationUnreadCount, 0);
  });
}

for (const first of ["count", "list"]) {
  test(`notification center loads both responses when ${first} arrives first`, async (t) => {
    const { page, deferred } = await signedInPage(t);
    const list = hold(deferred, listPath);
    const count = hold(deferred, countPath);
    const loading = page.openNotifications();
    if (first === "count") count({ count: 1 });
    else list(firstPage);
    await setImmediate();
    assert.equal(page.notificationLoading, first === "count");
    if (first === "count") list(firstPage);
    else count({ count: 1 });
    await loading;
    assert.equal(page.notificationLoading, false);
    assert.equal(page.notifications[0].id, notification.id);
    assert.equal(page.notificationUnreadCount, 1);
  });
}

test("notification failures are isolated and stale filters cannot replace newer results", async (t) => {
  const { page, deferred } = await signedInPage(t);
  deferred.set(countPath, (request) => request.fail({}));
  await page.openNotifications();
  assert.equal(page.notifications.length, 1);
  assert.equal(page.notificationUnreadCount, 3);
  const finishOld = hold(deferred, listPath);
  const old = page.changeNotificationFilter("read");
  await page.changeNotificationFilter("unread");
  finishOld({ ...firstPage, items: [], total: 0 });
  await old;
  assert.equal(page.notifications.length, 1);
  deferred.set(listPath, (request) => request.fail({}));
  await page.openNotifications();
  assert.ok(page.notificationError);
  assert.equal(page.notificationLoading, false);
});

test("closing and reopening notifications discards stale results and 401s", async (t) => {
  const { page, deferred } = await signedInPage(t);
  const finishList = hold(deferred, listPath);
  const finishCount = hold(deferred, countPath);
  const loading = page.openNotifications();
  page.closeNotifications();
  assert.equal(page.notificationLoading, false);
  await page.openNotifications();
  finishList(null, 401);
  finishCount({ count: 99 });
  await loading;
  assert.equal(page.isAuthenticated, true);
  assert.equal(page.notifications.length, 1);
  assert.equal(page.notificationUnreadCount, 3);
  const finishMark = hold(deferred, `${listPath}/10/read`);
  const mark = page.markOneNotification(notification);
  page.closeNotifications();
  finishMark(null, 401);
  await mark;
  assert.equal(page.isAuthenticated, true);
});

test("four-tab navigation opens and closes the full notification destination", async (t) => {
  const { page, requests } = await signedInPage(t);
  await page.selectTab("notifications");
  assert.equal(page.activeTab, "notifications");
  assert.equal(page.notificationVisible, true);
  assert.deepEqual(requests.map(([, url]) => new URL(url).pathname).sort(), [
    "/api/notifications",
    "/api/notifications/unread-count",
  ]);
  await page.selectTab("profile");
  assert.equal(page.activeTab, "profile");
  assert.equal(page.notificationVisible, false);
  assert.deepEqual(page.notifications, []);
});

test("the projects tab pushes a selected board and back returns to the project list", async (t) => {
  const { page, responses } = await signedInPage(t);
  const project = { id: 4, name: "Course work", memberCount: 2, status: "ACTIVE" };
  page.projects = [project];
  responses["/api/projects/4/board"] = {
    projectId: 4,
    columns: ["TODO", "DOING", "DONE"].map((status) => ({ status, tasks: [] })),
  };
  await page.selectTab("projects");
  assert.equal(page.boardPushed, false);
  await page.openProjectBoard(project);
  assert.equal(page.activeTab, "projects");
  assert.equal(page.boardPushed, true);
  assert.equal(page.board.projectId, 4);
  page.popProjectBoard();
  assert.equal(page.boardPushed, false);
  assert.equal(page.board, null);
});

test("leaving a pushed project board closes its realtime subscription", async (t) => {
  const { page, responses } = await signedInPage(t);
  const sockets = [];
  globalThis.uni.connectSocket = ({ url }) => {
    const socket = new FakeSocketTask(url);
    sockets.push(socket);
    return socket;
  };
  const project = { id: 4, name: "Course work", memberCount: 2, status: "ACTIVE" };
  page.projects = [project];
  responses["/api/projects/4/board"] = {
    projectId: 4,
    columns: ["TODO", "DOING", "DONE"].map((status) => ({ status, tasks: [] })),
  };
  await page.openProjectBoard(project);
  assert.equal(sockets.length, 1);
  await page.selectTab("profile");
  assert.equal(sockets[0].closeCalls.length, 1);
});

test("an old unread count cannot overwrite a successful mark-read operation", async (t) => {
  const { page, deferred, responses } = await signedInPage(t);
  const finishCount = hold(deferred, countPath);
  const loading = page.openNotifications();
  await setImmediate();
  responses[`${listPath}/10/read`] = { id: 10, isRead: true, readAt: "2026-12-22T15:00:00" };
  await page.markOneNotification(page.notifications[0]);
  finishCount({ count: 3 });
  await loading;
  assert.equal(page.notifications[0].isRead, true);
  assert.equal(page.notificationUnreadCount, 2);
});

test("opening a notification replaces the previous project subscription exactly once", async (t) => {
  const { page, responses, requests } = await signedInPage(t);
  const sockets = [];
  globalThis.uni.connectSocket = ({ url }) => {
    const socket = new FakeSocketTask(url);
    sockets.push(socket);
    return socket;
  };
  page.projects = [{ id: 3, name: "Before" }, { id: 4, name: "After" }];
  for (const { id } of page.projects) {
    responses[`/api/projects/${id}/board`] = {
      projectId: id,
      columns: ["TODO", "DOING", "DONE"].map((status) => ({
        status,
        tasks: status === "TODO" ? [{ id: 42, projectId: id, status, version: 1 }] : [],
      })),
    };
  }
  await page.selectProject({ detail: { value: 0 } });
  const previous = sockets[0];
  previous.open();
  previous.receive({ type: "AUTH_OK" });
  assert.equal(previous.sent[1].projectId, 3);
  await page.openNotifications();
  await page.openNotificationTarget({ ...notification, isRead: true });
  assert.equal(page.board.projectId, 4);
  assert.equal(previous.closeCalls.length, 1);
  assert.equal(sockets.length, 2);
  const current = sockets[1];
  current.open();
  current.receive({ type: "AUTH_OK" });
  assert.equal(current.sent[1].projectId, 4);
  current.receive({ type: "SUBSCRIBED", projectId: 4 });
  await setImmediate();
  assert.equal(page.realtimeState, "connected");
  const count = requests.length;
  const data = { taskId: 42, status: "DOING", sortOrder: 2, version: 2 };
  previous.receive({ type: "TASK_MOVED", projectId: 3, data });
  assert.equal(requests.length, count);
  current.receive({ type: "TASK_MOVED", projectId: 4, data });
  await setImmediate();
  assert.equal(page.board.columns[1].tasks[0].version, 2);
  await page.openNotifications();
  await page.openNotificationTarget({ ...notification, isRead: true });
  assert.equal(sockets.length, 2);
});

test("scanning a hotspot QR auto-saves and checks the computer backend", async (t) => {
  const { page, storage, requests } = await signedInPage(t);
  globalThis.uni.scanCode = ({ success }) => success({ result: "http://192.168.137.1:8082/" });
  await page.scanBackendQr();
  assert.deepEqual(requests, [logout, ["GET", "http://192.168.137.1:8082/api/health", undefined]]);
  assert.equal(page.backendUrl, "http://192.168.137.1:8082");
  assert.equal(storage.get("taskflowBackendUrl"), "http://192.168.137.1:8082");
  assert.equal(storage.has("taskflowMobileSession"), false);
  assert.equal(page.errorMessage, "");
  assert.equal(page.healthMessage, "电脑端和数据库已连接");
  assert.match(page.notice, /已自动获取并连接电脑端地址：http:\/\/192\.168\.137\.1:8082/);
});

test("scanning a LAN QR with path and uppercase scheme normalizes to clean origin", async (t) => {
  const { page, storage } = await signedInPage(t);
  globalThis.uni.scanCode = ({ success }) => success({ result: "HTTP://10.121.194.80:8082/personal?from=qr" });
  await page.scanBackendQr();
  assert.equal(page.backendUrl, "http://10.121.194.80:8082");
  assert.equal(storage.get("taskflowBackendUrl"), "http://10.121.194.80:8082");
  assert.equal(page.healthMessage, "电脑端和数据库已连接");
});

test("scanning a loopback QR rejects without changing backend or sending requests", async (t) => {
  const { page, storage, requests } = await signedInPage(t);
  globalThis.uni.scanCode = ({ success }) => success({ result: "http://127.0.0.1:8082" });
  await page.scanBackendQr();
  assert.deepEqual(requests, []);
  assert.equal(page.backendUrl, original);
  assert.equal(storage.get("taskflowBackendUrl"), original);
  assert.match(page.errorMessage, /不是有效的电脑局域网地址/);
});

test("cancelling scan resolves cleanly and silently", async (t) => {
  const { page, requests } = await signedInPage(t);
  globalThis.uni.scanCode = ({ fail }) => fail({ errMsg: "scanCode:fail cancel" });
  await page.scanBackendQr();
  assert.equal(page.errorMessage, "");
  assert.deepEqual(requests, []);
});
