import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import {
  canDeleteTaskComment,
  canEditTaskFields,
  canEditTaskChecklist,
  canEditTaskComment,
  canReplaceTaskAssignees,
  canUpdateTaskStatus,
  canWriteTaskComment,
  checklistErrorMessage,
  commentErrorMessage,
  createTaskDetailRequestGuard,
  createTaskWriteGate,
  taskDetailErrorMessage,
} from "../common/task-detail.js";

test("task detail page includes horizontal padding within its viewport width", () => {
  const source = readFileSync(new URL("../pages/task/detail.vue", import.meta.url), "utf8");
  const rootStyles = source.match(/\.detail-page\s*\{([^}]*)\}/)?.[1];
  assert.ok(rootStyles);
  assert.match(rootStyles, /box-sizing:\s*border-box\s*;/);
  assert.match(rootStyles, /width:\s*min\(100%,\s*760px\)\s*;/);
});

test("task detail request guard rejects superseded, unloaded, and changed-session results", () => {
  const guard = createTaskDetailRequestGuard();
  const context = {
    backendUrl: "http://192.168.1.40:8080",
    token: "test-token",
  };
  const first = guard.begin(context);
  assert.equal(guard.isCurrent(first, context), true);

  const second = guard.begin(context);
  assert.equal(guard.isCurrent(first, context), false);
  assert.equal(guard.isCurrent(second, context), true);
  assert.equal(guard.isCurrent(second, { ...context, token: "new-token" }), false);
  assert.equal(guard.isCurrent(second, { ...context, backendUrl: "http://192.168.1.41:8080" }), false);

  guard.invalidate();
  assert.equal(guard.isCurrent(second, context), false);
  assert.equal(guard.isLatest(second), false);
});

test("task detail errors show actionable Chinese messages for service failures", () => {
  assert.equal(
    taskDetailErrorMessage({ code: "DATABASE_UNAVAILABLE", message: "Database unavailable." }),
    "电脑端数据库暂时不可用，请稍后重试。",
  );
  assert.equal(
    taskDetailErrorMessage({ code: "AUTH_UNAVAILABLE", message: "Auth unavailable." }),
    "电脑端认证服务暂时不可用，请稍后重试。",
  );
  assert.equal(
    taskDetailErrorMessage({ code: "NOT_FOUND", message: "Not found." }),
    "任务已删除或当前账号无权查看。",
  );
  assert.equal(
    taskDetailErrorMessage(new Error("Unexpected failure.")),
    "Unexpected failure.",
  );
});

test("status updates are available only to active project owners or task assignees", () => {
  const task = {
    assignees: [{ userId: 42 }, { userId: 43 }],
  };
  const activeProject = {
    status: "ACTIVE",
    owner: { id: 7 },
  };
  assert.equal(canUpdateTaskStatus(activeProject, task, 7), true);
  assert.equal(canUpdateTaskStatus(activeProject, task, 42), true);
  assert.equal(canUpdateTaskStatus(activeProject, task, 8), false);
  assert.equal(
    canUpdateTaskStatus({ ...activeProject, status: "ARCHIVED" }, task, 42),
    false,
  );
  assert.equal(canUpdateTaskStatus(activeProject, { assignees: null }, 8), false);
  assert.equal(canUpdateTaskStatus(activeProject, task, null), false);
});

test("task status and checklist writes share an exclusive single-write gate", () => {
  const gate = createTaskWriteGate();
  assert.equal(gate.tryStart(), true);
  assert.equal(gate.tryStart(), false);
  gate.finish();
  assert.equal(gate.tryStart(), true);
  gate.finish();
});

test("checklist edits use the same active owner/assignee boundary as task status", () => {
  const task = { assignees: [{ userId: 42 }] };
  const activeProject = { status: "ACTIVE", owner: { id: 7 } };
  assert.equal(canEditTaskChecklist(activeProject, task, 7), true);
  assert.equal(canEditTaskChecklist(activeProject, task, 42), true);
  assert.equal(canEditTaskChecklist(activeProject, task, 8), false);
  assert.equal(
    canEditTaskChecklist({ ...activeProject, status: "ARCHIVED" }, task, 42),
    false,
  );
});

test("checklist failures have explicit conflict, archive, permission, and network messages", () => {
  assert.equal(
    checklistErrorMessage({ code: "VERSION_CONFLICT" }),
    "任务刚被其他成员更新，数据已刷新，请重新确认操作。",
  );
  assert.equal(
    checklistErrorMessage({ code: "PROJECT_READ_ONLY" }),
    "项目已归档，清单只能查看。",
  );
  assert.equal(
    checklistErrorMessage({ code: "FORBIDDEN" }),
    "仅项目负责人或任务负责人可以修改清单。",
  );
  assert.equal(
    checklistErrorMessage({ code: "NETWORK_ERROR" }),
    "无法连接电脑端服务，请检查网络后重试。",
  );
});

test("comments follow active member, author-edit, and author-or-owner-delete rules", () => {
  const comment = { userId: 42 };
  assert.equal(canWriteTaskComment("ACTIVE"), true);
  assert.equal(canWriteTaskComment("ARCHIVED"), false);
  assert.equal(canEditTaskComment(comment, 42, "ACTIVE"), true);
  assert.equal(canEditTaskComment(comment, 7, "ACTIVE"), false);
  assert.equal(canEditTaskComment(comment, 42, "ARCHIVED"), false);
  assert.equal(canDeleteTaskComment(comment, 42, 7, "ACTIVE"), true);
  assert.equal(canDeleteTaskComment(comment, 7, 7, "ACTIVE"), true);
  assert.equal(canDeleteTaskComment(comment, 8, 7, "ACTIVE"), false);
  assert.equal(canDeleteTaskComment(comment, 42, null, "ACTIVE"), true);
  assert.equal(canDeleteTaskComment(comment, 42, 7, "ARCHIVED"), false);
});

test("task field and assignee editing follow creator/owner/assignee boundaries", () => {
  const task = {
    creatorId: 42,
    assignees: [{ userId: 43 }],
  };
  const activeOwner = { status: "ACTIVE", owner: { id: 7 } };
  assert.equal(canEditTaskFields(activeOwner, task, 7), true);
  assert.equal(canEditTaskFields(activeOwner, task, 42), true);
  assert.equal(canEditTaskFields(activeOwner, task, 43), true);
  assert.equal(canEditTaskFields(activeOwner, task, 8), false);
  assert.equal(canReplaceTaskAssignees(activeOwner, task, 7), true);
  assert.equal(canReplaceTaskAssignees(activeOwner, task, 42), true);
  assert.equal(canReplaceTaskAssignees(activeOwner, task, 43), false);
  assert.equal(canEditTaskFields({ ...activeOwner, status: "ARCHIVED" }, task, 42), false);
});

test("comment failures explain edit expiry, archive, permission, and network errors", () => {
  assert.equal(
    commentErrorMessage({ code: "COMMENT_EDIT_EXPIRED" }),
    "评论创建已超过 5 分钟，不能再编辑。",
  );
  assert.equal(
    commentErrorMessage({ code: "PROJECT_READ_ONLY" }),
    "项目已归档，评论只能查看。",
  );
  assert.equal(
    commentErrorMessage({ code: "FORBIDDEN" }),
    "当前账号无权修改或删除这条评论。",
  );
  assert.equal(
    commentErrorMessage({ code: "NETWORK_ERROR" }),
    "无法连接电脑端服务，请检查网络后重试。",
  );
});

test("status update failures have explicit conflict, archive, and permission messages", () => {
  assert.equal(
    taskDetailErrorMessage({ code: "VERSION_CONFLICT" }),
    "任务刚被其他成员更新，详情已刷新，请重新确认状态。",
  );
  assert.equal(
    taskDetailErrorMessage({ code: "PROJECT_READ_ONLY" }),
    "归档项目为只读，无法更新任务状态。",
  );
  assert.equal(
    taskDetailErrorMessage({ code: "FORBIDDEN" }),
    "仅项目负责人或任务负责人可以更新任务状态。",
  );
});
