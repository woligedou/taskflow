import assert from "node:assert/strict";
import { test } from "node:test";
import {
  fetchAssignedTasks,
  createTaskChecklistItem,
  createTaskComment,
  deleteTaskComment,
  deleteTaskChecklistItem,
  fetchTaskComments,
  fetchTaskChecklist,
  fetchProjects,
  fetchReadableProjects,
  fetchTaskDetail,
  fetchNotificationUnreadCount,
  fetchNotifications,
  normalizeBackendUrl,
  normalizeChecklistContent,
  normalizeTaskCommentContent,
  parseTaskId,
  readSessionContext,
  requestJson,
  markAllNotificationsRead,
  markNotificationRead,
  searchProjectMembers,
  signIn,
  updateTaskComment,
  updateTaskAssignees,
  updateTaskChecklistItem,
  updateTaskFields,
  updateTaskStatus,
} from "../common/api.js";

function withUni(handler) {
  const original = globalThis.uni;
  globalThis.uni = { request: handler };
  return () => {
    if (original === undefined) delete globalThis.uni;
    else globalThis.uni = original;
  };
}

function success(data, statusCode = 200, code = "OK") {
  return { statusCode, data: { code, data, message: "" } };
}

test("stored credentials are restored only for the saved backend origin", () => {
  const original = globalThis.uni;
  const backendUrl = "http://10.0.2.2:8081";
  const storage = {
    taskflowBackendUrl: `${backendUrl}/`,
    taskflowMobileSession: { token: "test-token", backendUrl },
  };
  globalThis.uni = { getStorageSync: (key) => storage[key] };
  try {
    assert.deepEqual(readSessionContext(), { backendUrl, token: "test-token" });
    for (const other of ["http://10.0.2.3:8081", "https://10.0.2.2:8081", "http://10.0.2.2", "bad"]) {
      storage.taskflowBackendUrl = other;
      assert.equal(readSessionContext(), null);
    }
    storage.taskflowBackendUrl = backendUrl;
    storage.taskflowMobileSession = { token: "old-unbound-token" };
    assert.equal(readSessionContext(), null);
    storage.taskflowMobileSession = null;
    assert.equal(readSessionContext(), null);
  } finally {
    if (original === undefined) delete globalThis.uni;
    else globalThis.uni = original;
  }
});

function checklistItem(overrides = {}) {
  return {
    id: 31,
    taskId: 17,
    content: "Prepare the test data",
    isDone: false,
    sortOrder: 10,
    createdAt: "2026-12-20T10:00:00",
    updatedAt: "2026-12-20T10:00:00",
    ...overrides,
  };
}

function taskComment(overrides = {}) {
  return {
    id: 52,
    taskId: 17,
    userId: 42,
    username: "member",
    nickname: "Member",
    content: "Review the release",
    editedAt: null,
    createdAt: "2026-12-20T10:00:00",
    updatedAt: "2026-12-20T10:00:00",
    ...overrides,
  };
}

function taskSummary(overrides = {}) {
  return {
    id: 17,
    projectId: 4,
    title: "Updated title",
    description: "Updated description",
    status: "DOING",
    sortOrder: 20,
    priority: "HIGH",
    dueAt: "2026-12-25T14:30",
    dueHasTime: true,
    version: 4,
    creatorId: 42,
    createdAt: "2026-12-20T10:00:00",
    updatedAt: "2026-12-21T10:00:00",
    assignees: [{ userId: 42, username: "member", nickname: "Member" }],
    ...overrides,
  };
}

function notification(overrides = {}) {
  return {
    id: 71,
    actorId: 42,
    actorNickname: "Member",
    type: "COMMENT_ADDED",
    content: "Member 评论了任务",
    targetType: "TASK",
    projectId: 4,
    taskId: 17,
    isRead: false,
    createdAt: "2026-12-20T10:00:00",
    readAt: null,
    ...overrides,
  };
}

test("backend URL accepts private IPv4 roots and rejects loopback, public, and URL extras", () => {
  assert.equal(normalizeBackendUrl(" http://192.168.1.40:8080/ "), "http://192.168.1.40:8080");
  assert.equal(normalizeBackendUrl("https://172.20.0.1"), "https://172.20.0.1");
  for (const value of [
    "",
    "http://localhost:8080",
    "http://127.0.0.1:8080",
    "http://8.8.8.8",
    "http://192.168.1.4/api",
    "http://192.168.1.4?token=x",
    "http://user:password@192.168.1.4",
  ]) {
    assert.throws(() => normalizeBackendUrl(value), { code: "INVALID_BACKEND_URL" });
  }
});

test("login posts only the API v1 credentials and uses the response envelope", async () => {
  let request;
  const restore = withUni((options) => {
    request = options;
    options.success(success({ token: "test-token", user: { id: 7 } }));
  });
  try {
    const result = await signIn("http://192.168.1.40:8080", "tester", "local-test-password");
    assert.equal(result.token, "test-token");
    assert.equal(request.url, "http://192.168.1.40:8080/api/auth/login");
    assert.equal(request.method, "POST");
    assert.deepEqual(request.data, {
      username: "tester",
      password: "local-test-password",
      rememberMe: false,
    });
    assert.equal(request.timeout, 10000);
  } finally {
    restore();
  }
});

test("project pages use bearer auth and continue through the reported page count", async () => {
  const requests = [];
  const restore = withUni((options) => {
    requests.push(options);
    const page = Number(new URL(options.url).searchParams.get("page"));
    options.success(success({
      total: 101,
      items: [{ id: page, name: `Project ${page}` }],
    }));
  });
  try {
    const projects = await fetchProjects("http://192.168.1.40:8080", "test-token");
    assert.equal(projects.length, 2);
    assert.equal(new URL(requests[0].url).searchParams.get("status"), "ACTIVE");
    assert.equal(requests[1].header.Authorization, "Bearer test-token");
  } finally {
    restore();
  }
});

test("readable project loading includes active and archived projects in separate API calls", async () => {
  const requests = [];
  const restore = withUni((options) => {
    requests.push(options);
    const url = new URL(options.url);
    const status = url.searchParams.get("status");
    options.success(success({
      total: 1,
      items: [{ id: status === "ACTIVE" ? 1 : 2, name: `${status} project` }],
    }));
  });
  try {
    const projects = await fetchReadableProjects("http://192.168.1.40:8080", "test-token");
    assert.deepEqual(projects.map((project) => project.name), [
      "ACTIVE project",
      "ARCHIVED project",
    ]);
    assert.deepEqual(requests.map((request) =>
      new URL(request.url).searchParams.get("status")), ["ACTIVE", "ARCHIVED"]);
  } finally {
    restore();
  }
});

test("task detail uses an authenticated read-only request and validates the summary", async () => {
  let request;
  const detail = {
    id: 17,
    projectId: 4,
    title: "Check the API contract",
    description: "Read-only detail",
    status: "DOING",
    sortOrder: 20,
    priority: "HIGH",
    dueAt: "2026-12-25T14:30",
    dueHasTime: true,
    version: 3,
    creatorId: 8,
    createdAt: "2026-12-20T10:00:00",
    updatedAt: "2026-12-21T10:00:00",
    assignees: [{ userId: 42, username: "member", nickname: "Member" }],
  };
  const restore = withUni((options) => {
    request = options;
    options.success(success(detail));
  });
  try {
    const result = await fetchTaskDetail(
      "http://192.168.1.40:8080",
      "test-token",
      "17",
    );
    assert.equal(result.title, detail.title);
    assert.equal(request.url, "http://192.168.1.40:8080/api/tasks/17");
    assert.equal(request.method, "GET");
    assert.equal(request.header.Authorization, "Bearer test-token");
    assert.equal(request.data, undefined);
  } finally {
    restore();
  }
});

test("task detail rejects invalid ids and malformed task summaries", async () => {
  let calls = 0;
  let restore = withUni((options) => {
    calls += 1;
    options.success(success({}));
  });
  try {
    for (const taskId of ["0", "-1", "1.5", "01", "9007199254740992", undefined]) {
      assert.equal(parseTaskId(taskId), null);
      await assert.rejects(
        fetchTaskDetail("http://192.168.1.40:8080", "test-token", taskId),
        { code: "INVALID_TASK_ID" },
      );
    }
    assert.equal(calls, 0);
    assert.equal(parseTaskId("17"), 17);
    assert.equal(parseTaskId(17), 17);
  } finally {
    restore();
  }

  restore = withUni((options) => {
    options.success(success({
      id: 17,
      projectId: 4,
      title: "Incomplete task",
      description: "",
      status: "PENDING",
      priority: "MEDIUM",
      dueAt: null,
      dueHasTime: false,
      version: 1,
      assignees: [],
    }));
  });
  try {
    await assert.rejects(
      fetchTaskDetail("http://192.168.1.40:8080", "test-token", 17),
      { code: "INVALID_RESPONSE" },
    );
  } finally {
    restore();
  }
});

test("task detail preserves not-found and unauthorized API failures", async () => {
  for (const [statusCode, code] of [[404, "NOT_FOUND"], [401, "UNAUTHENTICATED"]]) {
    const restore = withUni((options) => {
      options.success({
        statusCode,
        data: { code, message: "Request failed", data: null },
      });
    });
    try {
      await assert.rejects(
        fetchTaskDetail("http://192.168.1.40:8080", "test-token", 17),
        (failure) => failure.status === statusCode && failure.code === code,
      );
    } finally {
      restore();
    }
  }
});

test("task status updates send the current version and preserve sort order", async () => {
  let request;
  const updated = {
    id: 17,
    projectId: 4,
    title: "Check the API contract",
    description: "Read-only detail",
    status: "DOING",
    sortOrder: 20,
    priority: "HIGH",
    dueAt: "2026-12-25T14:30",
    dueHasTime: true,
    version: 3,
    assignees: [{ userId: 42, username: "member", nickname: "Member" }],
  };
  const restore = withUni((options) => {
    request = options;
    options.success(success(updated));
  });
  try {
    const result = await updateTaskStatus(
      "http://192.168.1.40:8080",
      "test-token",
      17,
      "DOING",
      20,
      2,
    );
    assert.equal(result.status, "DOING");
    assert.equal(result.version, 3);
    assert.equal(request.url, "http://192.168.1.40:8080/api/tasks/17/status");
    assert.equal(request.method, "PUT");
    assert.equal(request.header.Authorization, "Bearer test-token");
    assert.deepEqual(request.data, { status: "DOING", sortOrder: 20, version: 2 });
  } finally {
    restore();
  }
});

test("task status updates reject invalid input without sending a request", async () => {
  let calls = 0;
  const restore = withUni(() => {
    calls += 1;
  });
  try {
    const cases = [
      [0, "TODO", 0, 1, "INVALID_TASK_ID"],
      [17, "BLOCKED", 0, 1, "INVALID_TASK_UPDATE"],
      [17, "TODO", -1, 1, "INVALID_TASK_UPDATE"],
      [17, "TODO", 0, 0, "INVALID_TASK_UPDATE"],
      [17, "TODO", 0, "2", "INVALID_TASK_UPDATE"],
    ];
    for (const [taskId, status, sortOrder, version, code] of cases) {
      await assert.rejects(
        updateTaskStatus(
          "http://192.168.1.40:8080",
          "test-token",
          taskId,
          status,
          sortOrder,
          version,
        ),
        { code },
      );
    }
    assert.equal(calls, 0);
  } finally {
    restore();
  }
});

test("task status version conflicts preserve the current server summary", async () => {
  let calls = 0;
  const current = {
    id: 17,
    projectId: 4,
    title: "Check the API contract",
    description: "Latest detail",
    status: "DONE",
    sortOrder: 20,
    priority: "HIGH",
    dueAt: null,
    dueHasTime: false,
    version: 4,
    assignees: [{ userId: 42, username: "member", nickname: null }],
  };
  const restore = withUni((options) => {
    calls += 1;
    options.success({
      statusCode: 409,
      data: {
        code: "VERSION_CONFLICT",
        message: "Task changed.",
        data: { current },
      },
    });
  });
  try {
    await assert.rejects(
      updateTaskStatus("http://192.168.1.40:8080", "test-token", 17, "DOING", 20, 3),
      (failure) => failure.code === "VERSION_CONFLICT"
        && failure.data.current.status === "DONE"
        && failure.data.current.version === 4,
    );
    assert.equal(calls, 1);
  } finally {
    restore();
  }
});

test("task status updates reject a successful but inconsistent response", async () => {
  const restore = withUni((options) => {
    options.success(success({
      id: 17,
      projectId: 4,
      title: "Check the API contract",
      description: "",
      status: "DOING",
      sortOrder: 20,
      priority: "MEDIUM",
      dueAt: null,
      dueHasTime: false,
      version: 2,
      assignees: [],
    }));
  });
  try {
    await assert.rejects(
      updateTaskStatus("http://192.168.1.40:8080", "test-token", 17, "DOING", 20, 2),
      { code: "INVALID_RESPONSE" },
    );
  } finally {
    restore();
  }
});

test("task status updates preserve authorization and archived-project failures", async () => {
  for (const [statusCode, code] of [
    [401, "UNAUTHENTICATED"],
    [403, "FORBIDDEN"],
    [404, "NOT_FOUND"],
    [409, "PROJECT_READ_ONLY"],
  ]) {
    const restore = withUni((options) => {
      options.success({
        statusCode,
        data: { code, message: "Request failed.", data: null },
      });
    });
    try {
      await assert.rejects(
        updateTaskStatus(
          "http://192.168.1.40:8080",
          "test-token",
          17,
          "DONE",
          20,
          2,
        ),
        (failure) => failure.status === statusCode && failure.code === code,
      );
    } finally {
      restore();
    }
  }
});

test("checklist read/create/update/delete use the accepted authenticated API contracts", async () => {
  const requests = [];
  let version = 3;
  const restore = withUni((options) => {
    requests.push(options);
    if (options.method === "GET") {
      options.success(success({
        taskId: 17,
        taskVersion: version,
        items: [checklistItem(), checklistItem({ id: 32, sortOrder: 20 })],
      }));
      return;
    }
    if (options.method === "POST") {
      version += 1;
      options.success(success({
        taskId: 17,
        taskVersion: version,
        item: checklistItem({ content: "é item", sortOrder: 30 }),
      }, 201));
      return;
    }
    if (options.method === "PUT") {
      version += 1;
      options.success(success({
        taskId: 17,
        taskVersion: version,
        item: checklistItem({ content: "Updated item", isDone: true }),
      }));
      return;
    }
    version += 1;
    options.success(success({ taskId: 17, itemId: 31, taskVersion: version }));
  });
  try {
    const list = await fetchTaskChecklist("http://192.168.1.40:8080", "test-token", 17);
    assert.equal(list.taskVersion, 3);
    assert.deepEqual(list.items.map((item) => item.sortOrder), [10, 20]);
    const created = await createTaskChecklistItem(
      "http://192.168.1.40:8080",
      "test-token",
      17,
      "  e\u0301 item  ",
      3,
    );
    assert.equal(created.taskVersion, 4);
    const updated = await updateTaskChecklistItem(
      "http://192.168.1.40:8080",
      "test-token",
      17,
      31,
      { content: "Updated item", isDone: true, sortOrder: 10, version: 4 },
    );
    assert.equal(updated.taskVersion, 5);
    const removed = await deleteTaskChecklistItem(
      "http://192.168.1.40:8080",
      "test-token",
      17,
      31,
      5,
    );
    assert.equal(removed.taskVersion, 6);

    assert.deepEqual(requests.map((request) => [
      request.method,
      new URL(request.url).pathname,
      request.data,
      request.header.Authorization,
    ]), [
      ["GET", "/api/tasks/17/checklist", undefined, "Bearer test-token"],
      ["POST", "/api/tasks/17/checklist", { content: "é item", version: 3 }, "Bearer test-token"],
      [
        "PUT",
        "/api/checklist/31",
        { content: "Updated item", isDone: true, sortOrder: 10, version: 4 },
        "Bearer test-token",
      ],
      ["DELETE", "/api/checklist/31", { version: 5 }, "Bearer test-token"],
    ]);
  } finally {
    restore();
  }
});

test("checklist content validation counts Unicode code points and rejects controls", () => {
  assert.equal(normalizeChecklistContent("  e\u0301  "), "é");
  assert.equal(normalizeChecklistContent("\u2000 item \u3000"), "item");
  assert.equal(normalizeChecklistContent("\u00a0item\u00a0"), "\u00a0item\u00a0");
  assert.equal(normalizeChecklistContent("😀".repeat(100)), "😀".repeat(100));
  for (const content of ["   ", "😀".repeat(101), "valid\u0085text"]) {
    assert.throws(
      () => normalizeChecklistContent(content),
      { code: "INVALID_CHECKLIST_CONTENT" },
    );
  }
});

test("checklist validation rejects malformed list and version responses", async () => {
  let restore = withUni((options) => {
    options.success(success({
      taskId: 18,
      taskVersion: 2,
      items: [],
    }));
  });
  try {
    await assert.rejects(
      fetchTaskChecklist("http://192.168.1.40:8080", "test-token", 17),
      { code: "INVALID_RESPONSE" },
    );
  } finally {
    restore();
  }

  restore = withUni((options) => {
    options.success(success({
      taskId: 17,
      taskVersion: 2,
      items: Array.from({ length: 21 }, (_, index) =>
        checklistItem({ id: index + 1, sortOrder: index * 10 })),
    }));
  });
  try {
    await assert.rejects(
      fetchTaskChecklist("http://192.168.1.40:8080", "test-token", 17),
      { code: "INVALID_RESPONSE" },
    );
  } finally {
    restore();
  }

  restore = withUni((options) => {
    options.success(success({
      taskId: 17,
      taskVersion: 5,
      item: checklistItem(),
    }, 201));
  });
  try {
    await assert.rejects(
      createTaskChecklistItem(
        "http://192.168.1.40:8080",
        "test-token",
        17,
        "Valid item",
        3,
      ),
      { code: "INVALID_RESPONSE" },
    );
  } finally {
    restore();
  }
});

test("checklist mutations preserve authorization, visibility, archive, and database failures", async () => {
  for (const [statusCode, code] of [
    [401, "UNAUTHENTICATED"],
    [403, "FORBIDDEN"],
    [404, "NOT_FOUND"],
    [409, "PROJECT_READ_ONLY"],
    [503, "DATABASE_UNAVAILABLE"],
  ]) {
    let calls = 0;
    const restore = withUni((options) => {
      calls += 1;
      options.success({
        statusCode,
        data: { code, message: "Request failed.", data: null },
      });
    });
    try {
      await assert.rejects(
        createTaskChecklistItem(
          "http://192.168.1.40:8080",
          "test-token",
          17,
          "One item",
          3,
        ),
        (failure) => failure.status === statusCode && failure.code === code,
      );
      assert.equal(calls, 1);
    } finally {
      restore();
    }
  }
});

test("checklist conflict is surfaced without replaying the mutation", async () => {
  let calls = 0;
  const restore = withUni((options) => {
    calls += 1;
    options.success({
      statusCode: 409,
      data: {
        code: "VERSION_CONFLICT",
        message: "Task changed.",
        data: { current: { id: 17, version: 4 } },
      },
    });
  });
  try {
    await assert.rejects(
      createTaskChecklistItem(
        "http://192.168.1.40:8080",
        "test-token",
        17,
        "One item",
        3,
      ),
      (failure) => failure.code === "VERSION_CONFLICT"
        && failure.data.current.version === 4,
    );
    assert.equal(calls, 1);
  } finally {
    restore();
  }
});

test("comment pages and CRUD requests match API v1 with bearer authentication", async () => {
  const requests = [];
  const restore = withUni((options) => {
    requests.push(options);
    if (options.method === "GET") {
      options.success(success({
        page: 2,
        size: 10,
        total: 11,
        items: [taskComment()],
      }));
      return;
    }
    if (options.method === "POST") {
      options.success(success(taskComment({
        content: "Hello @member\nPlease review",
      }), 201));
      return;
    }
    if (options.method === "PUT") {
      options.success(success(taskComment({
        content: "Updated comment",
        editedAt: "2026-12-20T10:02:00",
        updatedAt: "2026-12-20T10:02:00",
      })));
      return;
    }
    options.success(success({ commentId: 52, taskId: 17, deleted: true }));
  });
  try {
    const page = await fetchTaskComments(
      "http://192.168.1.40:8080",
      "test-token",
      17,
      2,
      10,
    );
    assert.equal(page.total, 11);
    const created = await createTaskComment(
      "http://192.168.1.40:8080",
      "test-token",
      17,
      "  Hello @member\nPlease review  ",
    );
    assert.equal(created.content, "Hello @member\nPlease review");
    const updated = await updateTaskComment(
      "http://192.168.1.40:8080",
      "test-token",
      17,
      52,
      "Updated comment",
    );
    assert.equal(updated.editedAt, "2026-12-20T10:02:00");
    const removed = await deleteTaskComment(
      "http://192.168.1.40:8080",
      "test-token",
      17,
      52,
    );
    assert.equal(removed.deleted, true);
    assert.deepEqual(requests.map((request) => [
      request.method,
      new URL(request.url).pathname + new URL(request.url).search,
      request.header.Authorization,
      request.data,
    ]), [
      ["GET", "/api/tasks/17/comments?page=2&size=10", "Bearer test-token", undefined],
      [
        "POST",
        "/api/tasks/17/comments",
        "Bearer test-token",
        { content: "Hello @member\nPlease review" },
      ],
      [
        "PUT",
        "/api/comments/52",
        "Bearer test-token",
        { content: "Updated comment" },
      ],
      ["DELETE", "/api/comments/52", "Bearer test-token", undefined],
    ]);
    assert.equal(requests[3].header["Content-Type"], undefined);
  } finally {
    restore();
  }
});

test("comment input follows Unicode limits and permits only the documented controls", () => {
  assert.equal(normalizeTaskCommentContent("  e\u0301  "), "é");
  assert.equal(normalizeTaskCommentContent("line one\nline two\t"), "line one\nline two");
  assert.equal(normalizeTaskCommentContent("\u00a0text\u00a0"), "\u00a0text\u00a0");
  assert.equal(normalizeTaskCommentContent("😀".repeat(500)), "😀".repeat(500));
  for (const content of [" ", "😀".repeat(501), "bad\u0000text", "bad\u0085text"]) {
    assert.throws(
      () => normalizeTaskCommentContent(content),
      { code: "INVALID_COMMENT_CONTENT" },
    );
  }
});

test("comment pagination and mutation responses reject mismatched data", async () => {
  let restore = withUni((options) => {
    options.success(success({
      page: 1,
      size: 20,
      total: 1,
      items: [taskComment({ taskId: 18 })],
    }));
  });
  try {
    await assert.rejects(
      fetchTaskComments("http://192.168.1.40:8080", "test-token", 17),
      { code: "INVALID_RESPONSE" },
    );
  } finally {
    restore();
  }

  restore = withUni((options) => {
    options.success(success(taskComment({ id: 53, content: "Other content" })));
  });
  try {
    await assert.rejects(
      updateTaskComment(
        "http://192.168.1.40:8080",
        "test-token",
        17,
        52,
        "Expected content",
      ),
      { code: "INVALID_RESPONSE" },
    );
  } finally {
    restore();
  }
});

test("comment API preserves edit-window and authorization failures without retrying", async () => {
  for (const [statusCode, code] of [
    [401, "UNAUTHENTICATED"],
    [403, "FORBIDDEN"],
    [404, "NOT_FOUND"],
    [409, "COMMENT_EDIT_EXPIRED"],
    [409, "PROJECT_READ_ONLY"],
    [503, "DATABASE_UNAVAILABLE"],
  ]) {
    let calls = 0;
    const restore = withUni((options) => {
      calls += 1;
      options.success({
        statusCode,
        data: { code, message: "Request failed.", data: null },
      });
    });
    try {
      await assert.rejects(
        updateTaskComment(
          "http://192.168.1.40:8080",
          "test-token",
          17,
          52,
          "Changed comment",
        ),
        (failure) => failure.status === statusCode && failure.code === code,
      );
      assert.equal(calls, 1);
    } finally {
      restore();
    }
  }
});

test("task field and assignee updates plus member search match accepted contracts", async () => {
  const requests = [];
  let responseVersion = 3;
  const restore = withUni((options) => {
    requests.push(options);
    const path = new URL(options.url).pathname;
    if (path.endsWith("/members/search")) {
      options.success(success({
        items: [{ id: 42, username: "member", nickname: "Member" }],
      }));
      return;
    }
    responseVersion += 1;
    if (path.endsWith("/assignees")) {
      options.success(success(taskSummary({
        version: responseVersion,
        assignees: [{ userId: 42, username: "member", nickname: "Member" }],
      })));
      return;
    }
    options.success(success(taskSummary({
      version: responseVersion,
      title: "Updated title",
      description: "Updated description",
      priority: "HIGH",
      dueAt: "2026-12-25T14:30",
      dueHasTime: true,
    })));
  });
  try {
    const members = await searchProjectMembers(
      "http://192.168.1.40:8080",
      "test-token",
      4,
      " mem ",
    );
    assert.equal(members[0].id, 42);
    const updated = await updateTaskFields(
      "http://192.168.1.40:8080",
      "test-token",
      17,
      {
        title: " Updated title ",
        description: "Updated description",
        priority: "high",
        dueAt: "2026-12-25T14:30",
        dueHasTime: true,
        version: 3,
      },
    );
    assert.equal(updated.version, 4);
    const reassigned = await updateTaskAssignees(
      "http://192.168.1.40:8080",
      "test-token",
      17,
      [42],
      4,
    );
    assert.deepEqual(reassigned.assignees.map((item) => item.userId), [42]);
    assert.deepEqual(requests.map((request) => [
      request.method,
      new URL(request.url).pathname + new URL(request.url).search,
      request.header.Authorization,
      request.data,
    ]), [
      ["GET", "/api/projects/4/members/search?q=mem", "Bearer test-token", undefined],
      [
        "PUT",
        "/api/tasks/17",
        "Bearer test-token",
        {
          title: "Updated title",
          description: "Updated description",
          priority: "HIGH",
          dueAt: "2026-12-25T14:30",
          dueHasTime: true,
          version: 3,
        },
      ],
      [
        "PUT",
        "/api/tasks/17/assignees",
        "Bearer test-token",
        { userIds: [42], version: 4 },
      ],
    ]);
  } finally {
    restore();
  }
});

test("task field and assignee input validation follows server boundaries", async () => {
  for (const fields of [
    { title: " ", description: "", priority: "MEDIUM", dueAt: null, dueHasTime: false, version: 1 },
    { title: "Title", description: "x".repeat(2001), priority: "MEDIUM", dueAt: null, dueHasTime: false, version: 1 },
    { title: "Title", description: "", priority: "BAD", dueAt: null, dueHasTime: false, version: 1 },
    { title: "Title", description: "", priority: "MEDIUM", dueAt: "2026-02-30", dueHasTime: false, version: 1 },
  ]) {
    await assert.rejects(
      updateTaskFields("http://192.168.1.40:8080", "test-token", 17, fields),
      { code: "INVALID_TASK_FIELDS" },
    );
  }
  await assert.rejects(
    updateTaskAssignees("http://192.168.1.40:8080", "test-token", 17, [1, 1], 1),
    { code: "INVALID_ASSIGNEES" },
  );
  await assert.rejects(
    searchProjectMembers("http://192.168.1.40:8080", "test-token", 4, ""),
    { code: "INVALID_MEMBER_QUERY" },
  );
});

test("task field mutations preserve conflicts and authorization failures without replay", async () => {
  for (const [statusCode, code] of [
    [401, "UNAUTHENTICATED"],
    [403, "FORBIDDEN"],
    [404, "NOT_FOUND"],
    [409, "VERSION_CONFLICT"],
    [409, "PROJECT_READ_ONLY"],
    [400, "VALIDATION_ERROR"],
    [503, "DATABASE_UNAVAILABLE"],
  ]) {
    let calls = 0;
    const restore = withUni((options) => {
      calls += 1;
      options.success({
        statusCode,
        data: { code, message: "Request failed.", data: null },
      });
    });
    try {
      await assert.rejects(
        updateTaskFields(
          "http://192.168.1.40:8080",
          "test-token",
          17,
          {
            title: "Title",
            description: "",
            priority: "MEDIUM",
            dueAt: null,
            dueHasTime: false,
            version: 1,
          },
        ),
        (failure) => failure.status === statusCode && failure.code === code,
      );
      assert.equal(calls, 1);
    } finally {
      restore();
    }
  }
});

test("notification list/count/read APIs use bearer auth and no DELETE-style bodies", async () => {
  const requests = [];
  const restore = withUni((options) => {
    requests.push(options);
    const path = new URL(options.url).pathname;
    if (path === "/api/notifications") {
      options.success(success({
        page: 1,
        size: 20,
        total: 1,
        items: [notification()],
      }));
    } else if (path.endsWith("/unread-count")) {
      options.success(success({ count: 2 }));
    } else if (path.endsWith("/read-all")) {
      options.success(success({ updatedCount: 2 }));
    } else {
      options.success(success({ id: 71, isRead: true, readAt: "2026-12-20T10:02:00" }));
    }
  });
  try {
    const page = await fetchNotifications("http://192.168.1.40:8080", "test-token", 1, 20, "unread");
    assert.equal(page.items[0].id, 71);
    assert.equal(await fetchNotificationUnreadCount("http://192.168.1.40:8080", "test-token"), 2);
    assert.equal((await markNotificationRead("http://192.168.1.40:8080", "test-token", 71)).isRead, true);
    assert.equal((await markAllNotificationsRead("http://192.168.1.40:8080", "test-token")).updatedCount, 2);
    assert.deepEqual(requests.map((request) => [
      request.method,
      new URL(request.url).pathname + new URL(request.url).search,
      request.header.Authorization,
      request.data,
    ]), [
      ["GET", "/api/notifications?page=1&size=20&read=unread", "Bearer test-token", undefined],
      ["GET", "/api/notifications/unread-count", "Bearer test-token", undefined],
      ["PUT", "/api/notifications/71/read", "Bearer test-token", undefined],
      ["PUT", "/api/notifications/read-all", "Bearer test-token", undefined],
    ]);
  } finally {
    restore();
  }
});

test("notification validation rejects unsupported filters, malformed targets, and bad counts", async () => {
  await assert.rejects(
    fetchNotifications("http://192.168.1.40:8080", "test-token", 1, 20, "other"),
    { code: "INVALID_NOTIFICATION_QUERY" },
  );
  let restore = withUni((options) => {
    options.success(success({
      page: 1,
      size: 20,
      total: 1,
      items: [notification({ targetType: "OTHER" })],
    }));
  });
  try {
    await assert.rejects(
      fetchNotifications("http://192.168.1.40:8080", "test-token"),
      { code: "INVALID_RESPONSE" },
    );
  } finally {
    restore();
  }
  restore = withUni((options) => options.success(success({ count: -1 })));
  try {
    await assert.rejects(
      fetchNotificationUnreadCount("http://192.168.1.40:8080", "test-token"),
      { code: "INVALID_RESPONSE" },
    );
  } finally {
    restore();
  }
});

test("notification APIs preserve authorization, not-found, and database failures without retry", async () => {
  for (const [statusCode, code] of [
    [401, "UNAUTHENTICATED"],
    [404, "NOT_FOUND"],
    [503, "DATABASE_UNAVAILABLE"],
  ]) {
    let calls = 0;
    const restore = withUni((options) => {
      calls += 1;
      options.success({
        statusCode,
        data: { code, message: "Request failed.", data: null },
      });
    });
    try {
      await assert.rejects(
        markNotificationRead("http://192.168.1.40:8080", "test-token", 71),
        (failure) => failure.status === statusCode && failure.code === code,
      );
      assert.equal(calls, 1);
    } finally {
      restore();
    }
  }
});

test("my tasks use existing board assignee filters and limit concurrent board requests", async () => {
  const projects = Array.from({ length: 6 }, (_, index) => ({
    id: index + 1,
    name: `Project ${index + 1}`,
  }));
  let active = 0;
  let maxActive = 0;
  const requests = [];
  const restore = withUni((options) => {
    requests.push(options);
    active += 1;
    maxActive = Math.max(maxActive, active);
    const projectId = Number(options.url.match(/projects\/(\d+)\/board/)[1]);
    queueMicrotask(() => {
      active -= 1;
      options.success(success({
        projectId,
        columns: [
          {
            status: "TODO",
            tasks: [
              {
                id: projectId,
                title: `Assigned ${projectId}`,
                status: "TODO",
                sortOrder: 10,
                dueAt: null,
                assignees: [{ userId: 42 }],
              },
              {
                id: projectId + 100,
                title: "Other user's task",
                status: "TODO",
                sortOrder: 20,
                assignees: [{ userId: 99 }],
              },
              {
                id: projectId + 200,
                title: "Completed task",
                status: "DONE",
                sortOrder: 30,
                dueAt: null,
                assignees: [{ userId: 42 }],
              },
            ],
          },
          { status: "DOING", tasks: [] },
          { status: "DONE", tasks: [] },
        ],
      }));
    });
  });
  try {
    const tasks = await fetchAssignedTasks(
      "http://192.168.1.40:8080",
      "test-token",
      42,
      projects,
    );
    assert.equal(tasks.length, 6);
    assert.ok(tasks.every((task) => task.status !== "DONE"));
    assert.equal(maxActive, 4);
    assert.ok(requests.every((request) =>
      new URL(request.url).searchParams.get("assigneeId") === "42"));
    assert.ok(tasks.every((task) => task.projectName.startsWith("Project ")));
  } finally {
    restore();
  }
});

test("failed API envelopes retain the stable code and network errors do not expose URLs", async () => {
  let restore = withUni((options) => {
    options.success({
      statusCode: 409,
      data: { code: "VERSION_CONFLICT", message: "Conflict", data: { current: { version: 2 } } },
    });
  });
  try {
    await assert.rejects(
      requestJson("http://192.168.1.40:8080", "/api/test"),
      (error) => error.code === "VERSION_CONFLICT" && error.data.current.version === 2,
    );
  } finally {
    restore();
  }

  restore = withUni((options) => options.fail({ errMsg: "failed" }));
  try {
    await assert.rejects(
      requestJson("http://192.168.1.40:8080", "/api/test"),
      (error) => error.code === "NETWORK_ERROR"
        && !error.message.includes("192.168.1.40"),
    );
  } finally {
    restore();
  }
});
