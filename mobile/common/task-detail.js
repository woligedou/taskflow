export function createTaskDetailRequestGuard() {
  let sequence = 0;

  return {
    begin(context) {
      sequence += 1;
      return {
        sequence,
        backendUrl: context.backendUrl,
        token: context.token,
      };
    },
    isLatest(request) {
      return request?.sequence === sequence;
    },
    isCurrent(request, context) {
      return request?.sequence === sequence
        && request.backendUrl === context?.backendUrl
        && request.token === context?.token;
    },
    invalidate() {
      sequence += 1;
    },
  };
}

export function createTaskWriteGate() {
  let busy = false;
  return {
    tryStart() {
      if (busy) return false;
      busy = true;
      return true;
    },
    finish() {
      busy = false;
    },
  };
}

function canWriteTask(project, task, userId) {
  const normalizedUserId = Number(userId);
  if (project?.status !== "ACTIVE"
      || !Number.isSafeInteger(normalizedUserId)
      || normalizedUserId <= 0) {
    return false;
  }
  const isOwner = Number(project.owner?.id) === normalizedUserId;
  const isAssignee = Array.isArray(task?.assignees) && task.assignees.some((assignee) =>
    Number(assignee?.userId) === normalizedUserId);
  return isOwner || isAssignee;
}

export function canUpdateTaskStatus(project, task, userId) {
  return canWriteTask(project, task, userId);
}

export function canEditTaskChecklist(project, task, userId) {
  return canWriteTask(project, task, userId);
}

export function canEditTaskFields(project, task, userId) {
  const normalizedUserId = Number(userId);
  if (project?.status !== "ACTIVE"
      || !Number.isSafeInteger(normalizedUserId)
      || normalizedUserId <= 0) {
    return false;
  }
  return Number(project.owner?.id) === normalizedUserId
    || Number(task?.creatorId) === normalizedUserId
    || (Array.isArray(task?.assignees)
      && task.assignees.some((assignee) => Number(assignee?.userId) === normalizedUserId));
}

export function canReplaceTaskAssignees(project, task, userId) {
  const normalizedUserId = Number(userId);
  if (project?.status !== "ACTIVE"
      || !Number.isSafeInteger(normalizedUserId)
      || normalizedUserId <= 0) {
    return false;
  }
  return Number(project.owner?.id) === normalizedUserId
    || Number(task?.creatorId) === normalizedUserId;
}

export function canWriteTaskComment(projectStatus) {
  return projectStatus === "ACTIVE";
}

export function canEditTaskComment(comment, userId, projectStatus) {
  const normalizedUserId = Number(userId);
  return canWriteTaskComment(projectStatus)
    && Number.isSafeInteger(normalizedUserId)
    && normalizedUserId > 0
    && Number(comment?.userId) === normalizedUserId;
}

export function canDeleteTaskComment(comment, userId, projectOwnerId, projectStatus) {
  const normalizedUserId = Number(userId);
  const normalizedOwnerId = Number(projectOwnerId);
  const isAuthor = Number(comment?.userId) === normalizedUserId;
  const isOwner = Number.isSafeInteger(normalizedOwnerId)
    && normalizedOwnerId > 0
    && normalizedOwnerId === normalizedUserId;
  return canWriteTaskComment(projectStatus)
    && Number.isSafeInteger(normalizedUserId)
    && normalizedUserId > 0
    && (isAuthor || isOwner);
}

export function taskDetailErrorMessage(failure) {
  switch (failure?.code) {
    case "NETWORK_ERROR":
      return "无法连接电脑端服务，请检查网络后重试。";
    case "NOT_FOUND":
      return "任务已删除或当前账号无权查看。";
    case "INVALID_RESPONSE":
      return "电脑端返回的任务详情格式异常。";
    case "INVALID_BACKEND_URL":
      return "电脑端地址无效，请返回连接设置检查。";
    case "DATABASE_UNAVAILABLE":
      return "电脑端数据库暂时不可用，请稍后重试。";
    case "AUTH_UNAVAILABLE":
      return "电脑端认证服务暂时不可用，请稍后重试。";
    case "VERSION_CONFLICT":
      return "任务刚被其他成员更新，详情已刷新，请重新确认状态。";
    case "PROJECT_READ_ONLY":
      return "归档项目为只读，无法更新任务状态。";
    case "FORBIDDEN":
      return "仅项目负责人或任务负责人可以更新任务状态。";
    default:
      return failure?.message || "任务详情加载失败，请稍后重试。";
  }
}

export function checklistErrorMessage(failure) {
  switch (failure?.code) {
    case "INVALID_CHECKLIST_CONTENT":
      return "清单内容需为 1-100 个字符，且不能包含控制字符。";
    case "INVALID_RESPONSE":
      return "电脑端返回的清单数据格式异常。";
    case "VERSION_CONFLICT":
      return "任务刚被其他成员更新，数据已刷新，请重新确认操作。";
    case "PROJECT_READ_ONLY":
      return "项目已归档，清单只能查看。";
    case "FORBIDDEN":
      return "仅项目负责人或任务负责人可以修改清单。";
    case "NOT_FOUND":
      return "任务或清单项目已删除，或当前账号无权查看。";
    case "DATABASE_UNAVAILABLE":
      return "电脑端数据库暂时不可用，请稍后重试。";
    case "AUTH_UNAVAILABLE":
      return "电脑端认证服务暂时不可用，请稍后重试。";
    case "NETWORK_ERROR":
      return "无法连接电脑端服务，请检查网络后重试。";
    case "INVALID_BACKEND_URL":
      return "电脑端地址无效，请返回连接设置检查。";
    default:
      return failure?.message || "任务清单操作失败，请稍后重试。";
  }
}

export function commentErrorMessage(failure) {
  switch (failure?.code) {
    case "INVALID_COMMENT_CONTENT":
      return "评论内容需为 1-500 个字符，可包含换行和制表符。";
    case "COMMENT_EDIT_EXPIRED":
      return "评论创建已超过 5 分钟，不能再编辑。";
    case "PROJECT_READ_ONLY":
      return "项目已归档，评论只能查看。";
    case "FORBIDDEN":
      return "当前账号无权修改或删除这条评论。";
    case "NOT_FOUND":
      return "任务或评论已删除，或当前账号无权查看。";
    case "DATABASE_UNAVAILABLE":
      return "电脑端数据库暂时不可用，请稍后重试。";
    case "AUTH_UNAVAILABLE":
      return "电脑端认证服务暂时不可用，请稍后重试。";
    case "NETWORK_ERROR":
      return "无法连接电脑端服务，请检查网络后重试。";
    case "INVALID_BACKEND_URL":
      return "电脑端地址无效，请返回连接设置检查。";
    case "INVALID_RESPONSE":
      return "电脑端返回的评论数据格式异常。";
    default:
      return failure?.message || "评论操作失败，请稍后重试。";
  }
}
