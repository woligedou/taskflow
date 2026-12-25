import assert from "node:assert/strict";
import { test } from "node:test";
import { ApiError } from "./auth.js";
import {
  addProjectMember,
  askAi,
  applyTaskMovedEvent,
  applyTaskUpdate,
  createProject,
  createTask,
  createTaskComment,
  deleteTaskComment,
  fetchAdminProjectOverview,
  fetchAdminUsers,
  fetchProjectMembers,
  fetchTaskComments,
  fetchBoard,
  fetchNotificationUnreadCount,
  fetchNotifications,
  fetchProjects,
  markAllNotificationsRead,
  markNotificationRead,
  mergeBoardSnapshot,
  nextSortOrder,
  resetAdminUserPassword,
  updateAdminUserStatus,
  updateTaskComment,
  updateTaskStatus,
} from "./workspace.js";

function response(data, status = 200, code = "OK") {
  return {
    ok: status >= 200 && status < 300,
    status,
    json: async () => ({ code, data }),
  };
}

function mockFetch(handler) {
  const original = globalThis.fetch;
  globalThis.fetch = handler;
  return () => {
    globalThis.fetch = original;
  };
}

test("project list and board requests use the authenticated API v1 routes", async () => {
  const calls = [];
  const restore = mockFetch(async (path, options) => {
    calls.push({ path, options });
    if (path.startsWith("/api/projects?")) {
      return response({ items: [{ id: 12, name: "Design" }] });
    }
    return response({
      projectId: 12,
      columns: [
        { status: "TODO", count: 0, tasks: [] },
        { status: "DOING", count: 0, tasks: [] },
        { status: "DONE", count: 0, tasks: [] },
      ],
    });
  });
  try {
    assert.equal((await fetchProjects("token", "ARCHIVED"))[0].id, 12);
    assert.equal((await fetchBoard("token", 12)).columns.length, 3);
    assert.equal(calls[0].path, "/api/projects?status=ARCHIVED&page=1&size=100");
    assert.equal(calls[1].path, "/api/projects/12/board");
    assert.ok(calls.every(({ options }) => options.headers.Authorization === "Bearer token"));
    assert.ok(calls.every(({ options }) => options.cache === "no-store"));
  } finally {
    restore();
  }
});

test("project creation sends normalized fields and validates the created summary", async () => {
  let request;
  const created = {
    id: 91,
    name: "Design",
    description: "Plan",
    color: "#4F7CAC",
    status: "ACTIVE",
    owner: { id: 7, username: "owner", nickname: "Owner" },
    memberCount: 1,
  };
  const restore = mockFetch(async (path, options) => {
    request = { path, options };
    return response({ project: created, members: [] }, 201);
  });
  try {
    assert.deepEqual(await createProject("owner-token", {
      name: "  Desi\u0301gn  ",
      description: "\tPlan\n",
      color: "#4f7cac",
    }), created);
    assert.equal(request.path, "/api/projects");
    assert.equal(request.options.method, "POST");
    assert.equal(request.options.headers.Authorization, "Bearer owner-token");
    assert.equal(request.options.headers["Content-Type"], "application/json");
    assert.deepEqual(JSON.parse(request.options.body), {
      name: "Des\u00edgn",
      description: "Plan",
      color: "#4F7CAC",
    });
  } finally {
    restore();
  }
});

test("project creation accepts the default color and rejects invalid Java field boundaries before posting", async () => {
  let calls = 0;
  let restore = mockFetch(async () => {
    calls += 1;
    return response({
      project: {
        id: 92,
        name: "Project",
        status: "ACTIVE",
        owner: { id: 7 },
        memberCount: 1,
      },
    }, 201);
  });
  try {
    const project = await createProject("owner-token", { name: "Project" });
    assert.equal(project.id, 92);
    assert.equal(calls, 1);
  } finally {
    restore();
  }

  calls = 0;
  restore = mockFetch(async () => {
    calls += 1;
    return response({});
  });
  try {
    const invalid = [
      { name: " ".repeat(1) },
      { name: "x".repeat(31) },
      { name: "\u2003\u0007invalid" },
      { name: "Valid", description: "x".repeat(2001) },
      { name: "Valid", description: "bad\u0000text" },
      { name: "Valid", color: "green" },
    ];
    for (const fields of invalid) {
      await assert.rejects(
        createProject("owner-token", fields),
        (error) => error instanceof ApiError && error.code === "VALIDATION_ERROR",
      );
    }
    await assert.rejects(
      createProject("", { name: "Project" }),
      (error) => error instanceof ApiError && error.code === "VALIDATION_ERROR",
    );
    await assert.rejects(
      createProject("owner-token", { name: "😀".repeat(31) }),
      (error) => error instanceof ApiError && error.code === "VALIDATION_ERROR",
    );
    assert.equal(calls, 0);
  } finally {
    restore();
  }
});

test("project creation preserves backend errors and rejects non-201 or malformed success responses", async () => {
  let restore = mockFetch(async () => response({}, 400, "VALIDATION_ERROR"));
  try {
    await assert.rejects(
      createProject("owner-token", { name: "Project" }),
      (error) => error instanceof ApiError
        && error.status === 400
        && error.code === "VALIDATION_ERROR",
    );
  } finally {
    restore();
  }

  restore = mockFetch(async () => response({
    project: {
      id: 93,
      name: "Project",
      status: "ACTIVE",
      owner: { id: 7 },
      memberCount: 1,
    },
  }));
  try {
    await assert.rejects(
      createProject("owner-token", { name: "Project" }),
      (error) => error instanceof ApiError
        && error.status === 200
        && error.code === "INVALID_RESPONSE",
    );
  } finally {
    restore();
  }

  restore = mockFetch(async () => response({
    project: { id: 93, status: "ARCHIVED", owner: { id: 7 }, memberCount: 1 },
  }, 201));
  try {
    await assert.rejects(
      createProject("owner-token", { name: "Project" }),
      (error) => error instanceof ApiError && error.code === "INVALID_RESPONSE",
    );
  } finally {
    restore();
  }
});

test("project member addition normalizes usernames and sends the authenticated API v1 request", async () => {
  let request;
  const member = {
    userId: 18,
    username: "member",
    nickname: "Second member",
    projectRole: "MEMBER",
  };
  const restore = mockFetch(async (path, options) => {
    request = { path, options };
    return response(member, 201);
  });
  try {
    assert.deepEqual(await addProjectMember("owner-token", 91, "\tmember\n"), member);
    assert.equal(request.path, "/api/projects/91/members");
    assert.equal(request.options.method, "POST");
    assert.equal(request.options.headers.Authorization, "Bearer owner-token");
    assert.equal(request.options.headers["Content-Type"], "application/json");
    assert.deepEqual(JSON.parse(request.options.body), { username: "member" });
  } finally {
    restore();
  }
});

test("project member addition rejects invalid identities before sending", async () => {
  let calls = 0;
  const restore = mockFetch(async () => {
    calls += 1;
    return response({});
  });
  try {
    const invalid = [
      ["", 91, "member"],
      ["token", 0, "member"],
      ["token", 91, ""],
      ["token", 91, "member name"],
      ["token", 91, "x".repeat(65)],
      ["token", 91, "bad\u0000name"],
      ["token", 91, "😀".repeat(65)],
    ];
    for (const [token, projectId, username] of invalid) {
      await assert.rejects(
        addProjectMember(token, projectId, username),
        (error) => error instanceof ApiError && error.code === "VALIDATION_ERROR",
      );
    }
    assert.equal(calls, 0);
  } finally {
    restore();
  }
});

test("project member addition preserves duplicate and permission failures and validates success", async () => {
  let restore = mockFetch(async () => response({}, 409, "DUPLICATE"));
  try {
    await assert.rejects(
      addProjectMember("owner-token", 91, "member"),
      (error) => error instanceof ApiError
        && error.status === 409
        && error.code === "DUPLICATE",
    );
  } finally {
    restore();
  }

  restore = mockFetch(async () => response({}, 404, "NOT_FOUND"));
  try {
    await assert.rejects(
      addProjectMember("member-token", 91, "other"),
      (error) => error instanceof ApiError
        && error.status === 404
        && error.code === "NOT_FOUND",
    );
  } finally {
    restore();
  }

  restore = mockFetch(async () => response({
    userId: 18,
    username: "member",
    nickname: "Second member",
    projectRole: "OWNER",
  }, 201));
  try {
    await assert.rejects(
      addProjectMember("owner-token", 91, "member"),
      (error) => error instanceof ApiError && error.code === "INVALID_RESPONSE",
    );
  } finally {
    restore();
  }
});

test("project detail returns the authenticated member list used by task assignment", async () => {
  let request;
  const members = [
    { userId: 7, username: "owner", nickname: "Owner", projectRole: "OWNER" },
    { userId: 18, username: "member", nickname: "Second member", projectRole: "MEMBER" },
  ];
  const restore = mockFetch(async (path, options) => {
    request = { path, options };
    return response({ project: { id: 91 }, members });
  });
  try {
    assert.deepEqual(await fetchProjectMembers("owner-token", 91), members);
    assert.equal(request.path, "/api/projects/91");
    assert.equal(request.options.method, "GET");
    assert.equal(request.options.headers.Authorization, "Bearer owner-token");
  } finally {
    restore();
  }

  const malformed = mockFetch(async () => response({
    project: { id: 91 },
    members: [{ userId: 18, username: "member", nickname: "Member", projectRole: "ADMIN" }],
  }));
  try {
    await assert.rejects(
      fetchProjectMembers("owner-token", 91),
      (error) => error instanceof ApiError && error.code === "INVALID_RESPONSE",
    );
  } finally {
    malformed();
  }
});

test("task creation sends a normalized authenticated API request with selected project members", async () => {
  let request;
  const created = {
    id: 301,
    projectId: 91,
    title: "Review board",
    description: "Check the first workflow.",
    status: "TODO",
    sortOrder: 0,
    priority: "HIGH",
    dueAt: null,
    dueHasTime: false,
    version: 1,
    creatorId: 7,
    createdAt: "2026-12-23T10:00:00",
    updatedAt: "2026-12-23T10:00:00",
    assignees: [
      { userId: 18, username: "member", nickname: "Second member" },
    ],
  };
  const restore = mockFetch(async (path, options) => {
    request = { path, options };
    return response(created, 201);
  });
  try {
    assert.deepEqual(await createTask("owner-token", 91, {
      title: "\tReview board\n",
      description: "Check the first workflow.",
      priority: "high",
      assigneeUserIds: [18],
    }), created);
    assert.equal(request.path, "/api/projects/91/tasks");
    assert.equal(request.options.method, "POST");
    assert.equal(request.options.headers.Authorization, "Bearer owner-token");
    assert.deepEqual(JSON.parse(request.options.body), {
      title: "Review board",
      description: "Check the first workflow.",
      priority: "HIGH",
      dueAt: null,
      dueHasTime: false,
      assigneeUserIds: [18],
    });
    assert.equal(JSON.parse(request.options.body).status, undefined);
  } finally {
    restore();
  }
});

test("task creation validates fields, due date, and unique project-member assignees before posting", async () => {
  let calls = 0;
  const restore = mockFetch(async () => {
    calls += 1;
    return response({});
  });
  try {
    const invalid = [
      ["", 91, { title: "" }],
      ["token", 0, { title: "Task" }],
      ["token", 91, null],
      ["token", 91, { title: "x".repeat(101) }],
      ["token", 91, { title: "bad\u0000title" }],
      ["token", 91, { title: "Task", description: "x".repeat(2001) }],
      ["token", 91, { title: "Task", description: "bad\u0000text" }],
      ["token", 91, { title: "Task", priority: "URGENT" }],
      ["token", 91, { title: "Task", dueAt: "2026-12-23T10:00" }],
      ["token", 91, { title: "Task", dueAt: "2026-12-23", dueHasTime: true }],
      ["token", 91, { title: "Task", dueHasTime: "false" }],
      ["token", 91, { title: "Task", assigneeUserIds: [18, 18] }],
      ["token", 91, { title: "Task", assigneeUserIds: [0] }],
      ["token", 91, { title: "Task", assigneeUserIds: [1, 2, 3, 4, 5, 6] }],
    ];
    for (const [token, projectId, fields] of invalid) {
      await assert.rejects(
        createTask(token, projectId, fields),
        (error) => error instanceof ApiError && error.code === "VALIDATION_ERROR",
      );
    }
    assert.equal(calls, 0);
  } finally {
    restore();
  }
});

test("task creation rejects duplicate or missing assignees in a successful response", async () => {
  const restore = mockFetch(async () => response({
    id: 301,
    projectId: 91,
    title: "Task",
    description: "",
    status: "TODO",
    sortOrder: 0,
    priority: "MEDIUM",
    dueAt: null,
    dueHasTime: false,
    version: 1,
    assignees: [
      { userId: 18, username: "first", nickname: "First" },
      { userId: 18, username: "first", nickname: "First" },
    ],
  }, 201));
  try {
    await assert.rejects(
      createTask("owner-token", 91, { title: "Task", assigneeUserIds: [18, 19] }),
      (error) => error instanceof ApiError && error.code === "INVALID_RESPONSE",
    );
  } finally {
    restore();
  }
});

test("task creation preserves permission failures and rejects malformed success responses", async () => {
  let restore = mockFetch(async () => response({}, 404, "NOT_FOUND"));
  try {
    await assert.rejects(
      createTask("member-token", 91, { title: "Task" }),
      (error) => error instanceof ApiError && error.status === 404 && error.code === "NOT_FOUND",
    );
  } finally {
    restore();
  }

  restore = mockFetch(async () => response({
    id: 301,
    projectId: 91,
    title: "Task",
    description: "",
    priority: "MEDIUM",
    status: "DOING",
    version: 1,
    assignees: [],
  }, 201));
  try {
    await assert.rejects(
      createTask("owner-token", 91, { title: "Task" }),
      (error) => error instanceof ApiError && error.code === "INVALID_RESPONSE",
    );
  } finally {
    restore();
  }
});

test("status updates send the task version and append ordering", async () => {
  let request;
  const restore = mockFetch(async (path, options) => {
    request = { path, options };
    return response({ id: 44, projectId: 12, status: "DOING", sortOrder: 20, version: 3 });
  });
  try {
    await updateTaskStatus("token", 44, "DOING", 20, 2);
    assert.equal(request.path, "/api/tasks/44/status");
    assert.equal(request.options.method, "PUT");
    assert.deepEqual(JSON.parse(request.options.body), {
      status: "DOING",
      sortOrder: 20,
      version: 2,
    });
  } finally {
    restore();
  }
});

test("comment pages use authenticated API v1 pagination", async () => {
  let request;
  const restore = mockFetch(async (path, options) => {
    request = { path, options };
    return response({
      page: 2,
      size: 10,
      total: 11,
      items: [{ id: 7, taskId: 44, userId: 3, content: "Review" }],
    });
  });
  try {
    const page = await fetchTaskComments("token", 44, 2, 10);
    assert.equal(request.path, "/api/tasks/44/comments?page=2&size=10");
    assert.equal(request.options.method, "GET");
    assert.equal(request.options.headers.Authorization, "Bearer token");
    assert.equal(request.options.cache, "no-store");
    assert.equal(page.items[0].taskId, 44);
    assert.equal(page.total, 11);
  } finally {
    restore();
  }
});

test("comment create, update, and delete requests match the accepted API", async () => {
  const calls = [];
  const restore = mockFetch(async (path, options) => {
    calls.push({ path, options });
    return response({ id: 7, taskId: 44, content: "Ready" });
  });
  try {
    await createTaskComment("token", 44, "Ready");
    await updateTaskComment("token", 7, "Updated");
    await deleteTaskComment("token", 7);
    assert.deepEqual(calls.map(({ path, options }) => [
      path,
      options.method,
      options.headers.Authorization,
      options.body === undefined ? undefined : JSON.parse(options.body),
    ]), [
      ["/api/tasks/44/comments", "POST", "Bearer token", { content: "Ready" }],
      ["/api/comments/7", "PUT", "Bearer token", { content: "Updated" }],
      ["/api/comments/7", "DELETE", "Bearer token", undefined],
    ]);
    assert.equal(calls[0].options.headers["Content-Type"], "application/json");
    assert.equal(calls[2].options.headers["Content-Type"], undefined);
  } finally {
    restore();
  }
});

test("comment API preserves edit-expired errors and rejects malformed pages", async () => {
  let restore = mockFetch(async () => response({}, 409, "COMMENT_EDIT_EXPIRED"));
  try {
    await assert.rejects(
      updateTaskComment("token", 7, "Too late"),
      (error) => error instanceof ApiError
        && error.status === 409
        && error.code === "COMMENT_EDIT_EXPIRED",
    );
  } finally {
    restore();
  }

  restore = mockFetch(async () => response({ page: 1, size: 20, total: 0, items: null }));
  try {
    await assert.rejects(
      fetchTaskComments("token", 44),
      (error) => error instanceof ApiError && error.code === "INVALID_RESPONSE",
    );
  } finally {
    restore();
  }
});

test("notification pages carry the selected read filter and pagination", async () => {
  let request;
  const restore = mockFetch(async (path, options) => {
    request = { path, options };
    return response({
      page: 3,
      size: 5,
      total: 11,
      items: [{
        id: 8,
        type: "COMMENT_MENTIONED",
        targetType: "TASK",
        projectId: 12,
        taskId: 44,
        isRead: false,
      }],
    });
  });
  try {
    const page = await fetchNotifications("token", 3, 5, "unread");
    assert.equal(request.path, "/api/notifications?page=3&size=5&read=unread");
    assert.equal(request.options.headers.Authorization, "Bearer token");
    assert.equal(page.items[0].targetType, "TASK");
    assert.equal(page.items[0].taskId, 44);
  } finally {
    restore();
  }
});

test("notification count and read actions match NOTIFY-01", async () => {
  const calls = [];
  const restore = mockFetch(async (path, options) => {
    calls.push({ path, options });
    if (path.endsWith("/unread-count")) return response({ count: 4 });
    if (path.endsWith("/read-all")) return response({ updatedCount: 4 });
    return response({ id: 9, isRead: true, readAt: "2026-12-22T18:00:00Z" });
  });
  try {
    assert.equal(await fetchNotificationUnreadCount("token"), 4);
    await markNotificationRead("token", 9);
    await markAllNotificationsRead("token");
    assert.deepEqual(calls.map(({ path, options }) => [
      path,
      options.method,
      options.headers.Authorization,
      options.body,
    ]), [
      ["/api/notifications/unread-count", "GET", "Bearer token", undefined],
      ["/api/notifications/9/read", "PUT", "Bearer token", undefined],
      ["/api/notifications/read-all", "PUT", "Bearer token", undefined],
    ]);
  } finally {
    restore();
  }
});

test("notification API rejects malformed data and preserves missing-target errors", async () => {
  let restore = mockFetch(async () => response({ count: -1 }));
  try {
    await assert.rejects(
      fetchNotificationUnreadCount("token"),
      (error) => error instanceof ApiError && error.code === "INVALID_RESPONSE",
    );
  } finally {
    restore();
  }

  restore = mockFetch(async () => response({}, 404, "NOT_FOUND"));
  try {
    await assert.rejects(
      markNotificationRead("token", 9),
      (error) => error instanceof ApiError && error.code === "NOT_FOUND",
    );
  } finally {
    restore();
  }
});

test("AI assistant requests normalize the question and validate the answer shape", async () => {
  let request;
  const restore = mockFetch(async (path, options) => {
    request = { path, options };
    return response({ answer: "  Split the work into three tasks.  ", model: "mock-model" });
  });
  try {
    assert.deepEqual(await askAi("token", "\tSplit the work\n"), {
      answer: "  Split the work into three tasks.  ",
      model: "mock-model",
    });
    assert.equal(request.path, "/api/ai/ask");
    assert.equal(request.options.method, "POST");
    assert.equal(request.options.headers.Authorization, "Bearer token");
    assert.deepEqual(JSON.parse(request.options.body), { question: "Split the work" });
  } finally {
    restore();
  }
});

test("AI assistant rejects invalid questions and preserves provider failures", async () => {
  let calls = 0;
  const restore = mockFetch(async () => {
    calls += 1;
    return response({});
  });
  try {
    for (const question of [
      "",
      " ".repeat(1),
      "x".repeat(2_001),
      "bad\u0000question",
    ]) {
      await assert.rejects(
        askAi("token", question),
        (error) => error instanceof ApiError && error.code === "VALIDATION_ERROR",
      );
    }
    await assert.rejects(
      askAi("", "Question"),
      (error) => error instanceof ApiError && error.code === "VALIDATION_ERROR",
    );
    assert.equal(calls, 0);
  } finally {
    restore();
  }

  for (const [status, code] of [
    [503, "AI_UNAVAILABLE"],
    [504, "AI_TIMEOUT"],
    [502, "AI_UPSTREAM_ERROR"],
  ]) {
    const failureRestore = mockFetch(async () => response({}, status, code));
    try {
      await assert.rejects(
        askAi("token", "Question"),
        (error) => error instanceof ApiError && error.status === status && error.code === code,
      );
    } finally {
      failureRestore();
    }
  }
});

test("AI assistant rejects malformed success responses", async () => {
  for (const data of [
    { answer: "", model: "mock-model" },
    { answer: "Ready", model: "" },
    { answer: "Ready", model: null },
  ]) {
    const restore = mockFetch(async () => response(data));
    try {
      await assert.rejects(
        askAi("token", "Question"),
        (error) => error instanceof ApiError && error.code === "INVALID_RESPONSE",
      );
    } finally {
      restore();
    }
  }
});

test("administrator requests use authenticated paths and safe response shapes", async () => {
  const calls = [];
  const restore = mockFetch(async (path, options) => {
    calls.push({ path, options });
    if (path.startsWith("/api/admin/users?")) {
      return response({ page: 2, size: 10, total: 12, items: [{ id: 4, accountStatus: "ACTIVE" }] });
    }
    if (path.endsWith("/status")) return response({ userId: 4, accountStatus: "DISABLED" });
    if (path.endsWith("/reset-password")) {
      return response({ userId: 4, temporaryPassword: "once-only-test-value", mustChangePassword: true });
    }
    return response({
      counts: { total: 3, active: 1, archived: 1, deleted: 1 },
      projects: [{ id: 12, status: "ACTIVE", taskCount: 2 }],
    });
  });
  try {
    const users = await fetchAdminUsers("admin-token", {
      q: "mei li",
      status: "ACTIVE",
      page: 2,
      size: 10,
    });
    await updateAdminUserStatus("admin-token", 4, "DISABLED");
    const reset = await resetAdminUserPassword("admin-token", 4);
    const overview = await fetchAdminProjectOverview("admin-token");
    assert.equal(users.total, 12);
    assert.equal(reset.mustChangePassword, true);
    assert.equal(overview.counts.deleted, 1);
    assert.deepEqual(calls.map(({ path, options }) => [
      path,
      options.method,
      options.headers.Authorization,
      options.body === undefined ? undefined : JSON.parse(options.body),
    ]), [
      [
        "/api/admin/users?q=mei%20li&status=ACTIVE&page=2&size=10",
        "GET",
        "Bearer admin-token",
        undefined,
      ],
      [
        "/api/admin/users/4/status",
        "PUT",
        "Bearer admin-token",
        { status: "DISABLED" },
      ],
      [
        "/api/admin/users/4/reset-password",
        "POST",
        "Bearer admin-token",
        undefined,
      ],
      [
        "/api/admin/projects/overview",
        "GET",
        "Bearer admin-token",
        undefined,
      ],
    ]);
  } finally {
    restore();
  }
});

test("administrator API rejects malformed password reset and overview responses", async () => {
  let restore = mockFetch(async () => response({
    userId: 4,
    temporaryPassword: "",
    mustChangePassword: true,
  }));
  try {
    await assert.rejects(
      resetAdminUserPassword("admin-token", 4),
      (error) => error instanceof ApiError && error.code === "INVALID_RESPONSE",
    );
  } finally {
    restore();
  }

  restore = mockFetch(async () => response({ counts: { total: 1 }, projects: [] }));
  try {
    await assert.rejects(
      fetchAdminProjectOverview("admin-token"),
      (error) => error instanceof ApiError && error.code === "INVALID_RESPONSE",
    );
  } finally {
    restore();
  }
});

test("a successful task update moves the card and recalculates column counts", () => {
  const board = {
    projectId: 12,
    columns: [
      { status: "TODO", count: 1, tasks: [{ id: 1, status: "TODO", sortOrder: 10 }] },
      { status: "DOING", count: 1, tasks: [{ id: 2, status: "DOING", sortOrder: 20 }] },
      { status: "DONE", count: 0, tasks: [] },
    ],
  };
  const updated = applyTaskUpdate(board, {
    id: 1,
    status: "DOING",
    sortOrder: 30,
    version: 2,
  });
  assert.deepEqual(updated.columns.map((column) => [column.status, column.count]), [
    ["TODO", 0],
    ["DOING", 2],
    ["DONE", 0],
  ]);
  assert.deepEqual(updated.columns[1].tasks.map((task) => task.id), [2, 1]);
  assert.equal(board.columns[0].count, 1);
});

test("task movement events apply only to the selected project and next task version", () => {
  const board = {
    projectId: 12,
    columns: [
      { status: "TODO", count: 1, tasks: [{ id: 44, status: "TODO", sortOrder: 10, version: 4 }] },
      { status: "DOING", count: 0, tasks: [] },
      { status: "DONE", count: 0, tasks: [] },
    ],
  };
  const event = {
    type: "TASK_MOVED",
    projectId: 12,
    data: { taskId: 44, status: "DOING", sortOrder: 20, version: 5 },
  };

  const applied = applyTaskMovedEvent(board, event);
  assert.equal(applied.outcome, "applied");
  assert.equal(applied.board.columns[0].count, 0);
  assert.equal(applied.board.columns[1].tasks[0].version, 5);
  assert.equal(applyTaskMovedEvent(applied.board, event).outcome, "ignored");
  assert.equal(applyTaskMovedEvent(board, { ...event, projectId: 99 }).outcome, "ignored");
  assert.equal(
    applyTaskMovedEvent(board, { ...event, data: { ...event.data, version: 7 } }).outcome,
    "snapshot-required",
  );
  assert.equal(
    applyTaskMovedEvent(board, { ...event, data: { ...event.data, taskId: 999 } }).outcome,
    "snapshot-required",
  );
});

test("a slow board snapshot cannot roll back a task event already applied", () => {
  const current = {
    projectId: 12,
    columns: [
      { status: "TODO", count: 0, tasks: [] },
      { status: "DOING", count: 1, tasks: [{ id: 44, status: "DOING", sortOrder: 30, version: 6 }] },
      { status: "DONE", count: 0, tasks: [] },
    ],
  };
  const staleSnapshot = {
    projectId: 12,
    columns: [
      { status: "TODO", count: 1, tasks: [{ id: 44, status: "TODO", sortOrder: 10, version: 5 }] },
      { status: "DOING", count: 0, tasks: [] },
      { status: "DONE", count: 0, tasks: [] },
    ],
  };
  const merged = mergeBoardSnapshot(current, staleSnapshot);
  assert.equal(merged.columns[0].count, 0);
  assert.equal(merged.columns[1].tasks[0].status, "DOING");
  assert.equal(merged.columns[1].tasks[0].version, 6);
});

test("next ordering follows the greatest destination card order", () => {
  assert.equal(nextSortOrder({ tasks: [{ sortOrder: 10 }, { sortOrder: 30 }] }), 40);
  assert.equal(nextSortOrder({ tasks: [] }), 10);
});

test("API errors preserve conflict codes and network failures remain actionable", async () => {
  let restore = mockFetch(async () => response(
    {},
    409,
    "VERSION_CONFLICT",
  ));
  try {
    await assert.rejects(
      updateTaskStatus("token", 44, "DONE", 10, 1),
      (error) => error instanceof ApiError
        && error.status === 409
        && error.code === "VERSION_CONFLICT",
    );
  } finally {
    restore();
  }

  restore = mockFetch(async () => {
    throw new TypeError("offline");
  });
  try {
    await assert.rejects(
      fetchProjects("token"),
      (error) => error instanceof ApiError && error.code === "NETWORK_ERROR",
    );
  } finally {
    restore();
  }
});
