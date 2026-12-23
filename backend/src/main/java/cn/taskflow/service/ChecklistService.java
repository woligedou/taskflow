package cn.taskflow.service;

import cn.taskflow.config.DatabaseConnection;
import cn.taskflow.dao.ChecklistDao;
import cn.taskflow.dao.ChecklistDao.TaskReference;
import cn.taskflow.dao.TaskDao;
import cn.taskflow.model.ChecklistModels.DeleteResult;
import cn.taskflow.model.ChecklistModels.Item;
import cn.taskflow.model.ChecklistModels.ListResult;
import cn.taskflow.model.ChecklistModels.MutationResult;
import cn.taskflow.model.TaskModels.ProjectAccess;
import cn.taskflow.model.TaskModels.Summary;
import cn.taskflow.model.TaskModels.TaskRow;

import java.sql.Connection;
import java.sql.SQLException;
import java.text.Normalizer;
import java.util.List;

public final class ChecklistService {
    private static final int MAX_ITEMS = 20;
    private static final int MAX_CONTENT_CODE_POINTS = 100;
    private final ChecklistDao checklistDao;
    private final TaskDao taskDao;

    public ChecklistService() {
        this(new ChecklistDao(), new TaskDao());
    }

    ChecklistService(ChecklistDao checklistDao, TaskDao taskDao) {
        this.checklistDao = checklistDao;
        this.taskDao = taskDao;
    }

    public ListResult list(long userId, long taskId) throws TaskFailure {
        if (userId <= 0 || taskId <= 0) throw TaskFailure.invalidRequest();
        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                TaskRow task = findVisibleTask(connection, userId, taskId);
                ListResult result = new ListResult(taskId, task.version(), checklistDao.listItems(connection, taskId));
                connection.commit();
                return result;
            } catch (TaskFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (TaskFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw TaskFailure.unavailable();
        }
    }

    public MutationResult create(long userId, long taskId, String rawContent, Long version) throws TaskFailure {
        if (userId <= 0 || taskId <= 0 || version == null || version < 1) throw TaskFailure.invalidRequest();
        String content = normalizeContent(rawContent);

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                LockedTask locked = lockTask(connection, userId, taskId);
                Summary current = taskDao.summarize(connection, locked.task());
                requireVersion(locked.task(), version, current);
                requireWriter(userId, locked.projectAccess(), current);
                if (checklistDao.countItems(connection, taskId) >= MAX_ITEMS) {
                    throw TaskFailure.invalidRequest();
                }

                long sortOrder = checklistDao.nextSortOrder(connection, taskId);
                taskDao.advanceTaskVersion(connection, locked.task().projectId(), taskId, version);
                long itemId = checklistDao.insertItem(connection, taskId, content, sortOrder);
                Item item = checklistDao.findItem(connection, taskId, itemId);
                if (item == null) throw new SQLException("Created checklist item was not available.");
                MutationResult result = new MutationResult(taskId, version + 1, item);
                connection.commit();
                return result;
            } catch (TaskFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (TaskFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw TaskFailure.unavailable();
        }
    }

    public MutationResult update(
            long userId,
            long itemId,
            String rawContent,
            Boolean isDone,
            Long sortOrder,
            Long version
    ) throws TaskFailure {
        if (userId <= 0 || itemId <= 0 || isDone == null || sortOrder == null || sortOrder < 0
                || version == null || version < 1) {
            throw TaskFailure.invalidRequest();
        }
        String content = normalizeContent(rawContent);

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                TaskReference reference = checklistDao.findTaskReferenceForMember(connection, userId, itemId);
                if (reference == null) throw TaskFailure.notFound();
                LockedTask locked = lockTask(connection, userId, reference.taskId());
                Item item = checklistDao.findItem(connection, reference.taskId(), itemId);
                if (item == null) throw TaskFailure.notFound();
                Summary current = taskDao.summarize(connection, locked.task());
                requireVersion(locked.task(), version, current);
                requireWriter(userId, locked.projectAccess(), current);

                taskDao.advanceTaskVersion(connection, reference.projectId(), reference.taskId(), version);
                checklistDao.updateItem(
                        connection,
                        reference.taskId(),
                        itemId,
                        content,
                        isDone,
                        sortOrder
                );
                Item updated = checklistDao.findItem(connection, reference.taskId(), itemId);
                if (updated == null) throw new SQLException("Updated checklist item was not available.");
                MutationResult result = new MutationResult(reference.taskId(), version + 1, updated);
                connection.commit();
                return result;
            } catch (TaskFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (TaskFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw TaskFailure.unavailable();
        }
    }

    public DeleteResult delete(long userId, long itemId, Long version) throws TaskFailure {
        if (userId <= 0 || itemId <= 0 || version == null || version < 1) throw TaskFailure.invalidRequest();

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                TaskReference reference = checklistDao.findTaskReferenceForMember(connection, userId, itemId);
                if (reference == null) throw TaskFailure.notFound();
                LockedTask locked = lockTask(connection, userId, reference.taskId());
                Item item = checklistDao.findItem(connection, reference.taskId(), itemId);
                if (item == null) throw TaskFailure.notFound();
                Summary current = taskDao.summarize(connection, locked.task());
                requireVersion(locked.task(), version, current);
                requireWriter(userId, locked.projectAccess(), current);

                taskDao.advanceTaskVersion(connection, reference.projectId(), reference.taskId(), version);
                checklistDao.deleteItem(connection, reference.taskId(), itemId);
                DeleteResult result = new DeleteResult(reference.taskId(), itemId, version + 1);
                connection.commit();
                return result;
            } catch (TaskFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (TaskFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw TaskFailure.unavailable();
        }
    }

    private LockedTask lockTask(Connection connection, long userId, long taskId)
            throws SQLException, TaskFailure {
        Long projectId = taskDao.findTaskProjectIdForMember(connection, userId, taskId);
        if (projectId == null) throw TaskFailure.notFound();
        ProjectAccess access = taskDao.lockProjectAccess(connection, userId, projectId);
        if (access == null) throw TaskFailure.notFound();
        if ("ARCHIVED".equals(access.status())) throw TaskFailure.readOnly();
        if (!"ACTIVE".equals(access.status())) throw TaskFailure.notFound();
        TaskRow task = taskDao.lockTask(connection, projectId, taskId);
        if (task == null) throw TaskFailure.notFound();
        return new LockedTask(task, access);
    }

    private TaskRow findVisibleTask(Connection connection, long userId, long taskId)
            throws SQLException, TaskFailure {
        Long projectId = taskDao.findTaskProjectIdForMember(connection, userId, taskId);
        if (projectId == null) throw TaskFailure.notFound();
        ProjectAccess access = taskDao.findProjectAccess(connection, userId, projectId);
        if (access == null) throw TaskFailure.notFound();
        TaskRow task = taskDao.findTask(connection, projectId, taskId);
        if (task == null) throw TaskFailure.notFound();
        return task;
    }

    private void requireVersion(TaskRow task, long version, Summary current) throws TaskFailure {
        if (task.version() != version) throw TaskFailure.versionConflict(current);
    }

    private void requireWriter(long userId, ProjectAccess access, Summary task) throws TaskFailure {
        if ("OWNER".equals(access.projectRole())
                || task.assignees().stream().anyMatch(assignee -> assignee.userId() == userId)) {
            return;
        }
        throw TaskFailure.forbidden();
    }

    private String normalizeContent(String rawContent) throws TaskFailure {
        if (rawContent == null) throw TaskFailure.invalidRequest();
        String content = Normalizer.normalize(rawContent.strip(), Normalizer.Form.NFC);
        if (content.isEmpty()
                || content.codePointCount(0, content.length()) > MAX_CONTENT_CODE_POINTS
                || content.codePoints().anyMatch(Character::isISOControl)) {
            throw TaskFailure.invalidRequest();
        }
        return content;
    }

    private void rollback(Connection connection, Exception original) {
        try {
            connection.rollback();
        } catch (SQLException rollbackFailure) {
            original.addSuppressed(rollbackFailure);
        }
    }

    private record LockedTask(TaskRow task, ProjectAccess projectAccess) {
    }
}
