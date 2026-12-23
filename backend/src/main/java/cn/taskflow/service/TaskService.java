package cn.taskflow.service;

import cn.taskflow.config.DatabaseConnection;
import cn.taskflow.dao.TaskDao;
import cn.taskflow.model.TaskModels.DeleteResult;
import cn.taskflow.model.TaskModels.Page;
import cn.taskflow.model.TaskModels.ProjectAccess;
import cn.taskflow.model.TaskModels.Summary;
import cn.taskflow.model.TaskModels.TaskRow;

import java.sql.Connection;
import java.sql.SQLException;
import java.text.Normalizer;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;
import java.time.format.ResolverStyle;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

public final class TaskService {
    private static final int MAX_TITLE_CODE_POINTS = 100;
    private static final int MAX_DESCRIPTION_CODE_POINTS = 2000;
    private static final int MAX_ASSIGNEES = 5;
    private static final DateTimeFormatter DATE_TIME_FORMAT =
            DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mm").withResolverStyle(ResolverStyle.STRICT);
    private final TaskDao taskDao;

    public TaskService() {
        this(new TaskDao());
    }

    TaskService(TaskDao taskDao) {
        this.taskDao = taskDao;
    }

    public Page listProjectTasks(long userId, long projectId, int page, int size) throws TaskFailure {
        if (userId <= 0 || projectId <= 0 || page < 1 || size < 1 || size > 100) {
            throw TaskFailure.invalidRequest();
        }
        try (Connection connection = DatabaseConnection.open()) {
            ProjectAccess access = taskDao.findProjectAccess(connection, userId, projectId);
            if (access == null) throw TaskFailure.notFound();
            long total = taskDao.countProjectTasks(connection, projectId);
            long offset = (long) (page - 1) * size;
            return new Page(page, size, total, taskDao.listProjectTasks(connection, projectId, size, offset));
        } catch (TaskFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw TaskFailure.unavailable();
        }
    }

    public Summary getTask(long userId, long taskId) throws TaskFailure {
        if (userId <= 0 || taskId <= 0) throw TaskFailure.invalidRequest();
        try (Connection connection = DatabaseConnection.open()) {
            Long projectId = taskDao.findTaskProjectIdForMember(connection, userId, taskId);
            if (projectId == null) throw TaskFailure.notFound();
            TaskRow task = taskDao.findTask(connection, projectId, taskId);
            if (task == null) throw TaskFailure.notFound();
            return taskDao.summarize(connection, task);
        } catch (TaskFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw TaskFailure.unavailable();
        }
    }

    public Summary createTask(long userId, long projectId, CreateRequest request) throws TaskFailure {
        if (userId <= 0 || projectId <= 0 || request == null) throw TaskFailure.invalidRequest();
        TaskFields fields = normalizeFields(
                request.title(),
                request.description(),
                request.priority(),
                request.dueAt(),
                request.dueHasTime()
        );
        List<Long> assigneeUserIds = normalizeAssigneeIds(request.assigneeUserIds(), true);

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                ProjectAccess access = taskDao.lockProjectAccess(connection, userId, projectId);
                requireActiveProject(access);
                requireProjectMembers(connection, projectId, assigneeUserIds);

                long taskId = taskDao.createTask(
                        connection,
                        projectId,
                        userId,
                        fields.title(),
                        fields.description(),
                        fields.priority(),
                        fields.dueAt(),
                        fields.dueHasTime()
                );
                taskDao.insertAssignees(connection, projectId, taskId, assigneeUserIds);
                TaskRow createdRow = taskDao.findTask(connection, projectId, taskId);
                if (createdRow == null) throw new SQLException("Created task was not available to its creator.");
                Summary created = taskDao.summarize(connection, createdRow);
                connection.commit();
                return created;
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

    public Summary updateTask(long userId, long taskId, UpdateRequest request) throws TaskFailure {
        if (userId <= 0 || taskId <= 0 || request == null || request.version() == null || request.version() < 1) {
            throw TaskFailure.invalidRequest();
        }
        TaskFields fields = normalizeFields(
                request.title(),
                request.description(),
                request.priority(),
                request.dueAt(),
                request.dueHasTime()
        );

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                LockedTask locked = lockVisibleTask(connection, userId, taskId);
                TaskRow task = locked.task();
                Summary current = taskDao.summarize(connection, task);
                if (task.version() != request.version()) throw TaskFailure.versionConflict(current);
                requireTaskEditor(userId, task, locked.projectAccess(), current);

                taskDao.updateTaskFields(
                        connection,
                        task.projectId(),
                        taskId,
                        request.version(),
                        fields.title(),
                        fields.description(),
                        fields.priority(),
                        fields.dueAt(),
                        fields.dueHasTime()
                );
                TaskRow updatedRow = taskDao.findTask(connection, task.projectId(), taskId);
                if (updatedRow == null) throw new SQLException("Updated task was not available to its member.");
                Summary updated = taskDao.summarize(connection, updatedRow);
                connection.commit();
                return updated;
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

    public Summary updateAssignees(long userId, long taskId, AssigneeRequest request) throws TaskFailure {
        if (userId <= 0 || taskId <= 0 || request == null || request.version() == null || request.version() < 1) {
            throw TaskFailure.invalidRequest();
        }
        List<Long> userIds = normalizeAssigneeIds(request.userIds(), false);

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                LockedTask locked = lockVisibleTask(connection, userId, taskId);
                TaskRow task = locked.task();
                Summary current = taskDao.summarize(connection, task);
                if (task.version() != request.version()) throw TaskFailure.versionConflict(current);
                requireTaskEditor(userId, task, locked.projectAccess(), current);
                requireAssigneePermission(userId, task, locked.projectAccess(), current, userIds);
                requireProjectMembers(connection, task.projectId(), userIds);

                taskDao.advanceTaskVersion(connection, task.projectId(), taskId, request.version());
                taskDao.deleteAssignees(connection, task.projectId(), taskId);
                taskDao.insertAssignees(connection, task.projectId(), taskId, userIds);
                TaskRow updatedRow = taskDao.findTask(connection, task.projectId(), taskId);
                if (updatedRow == null) throw new SQLException("Updated task was not available to its member.");
                Summary updated = taskDao.summarize(connection, updatedRow);
                connection.commit();
                return updated;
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

    public DeleteResult deleteTask(long userId, long taskId, Long version) throws TaskFailure {
        if (userId <= 0 || taskId <= 0 || version == null || version < 1) throw TaskFailure.invalidRequest();

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                LockedTask locked = lockVisibleTask(connection, userId, taskId);
                TaskRow task = locked.task();
                Summary current = taskDao.summarize(connection, task);
                if (task.version() != version) throw TaskFailure.versionConflict(current);
                requireTaskDeletionPermission(userId, task, locked.projectAccess(), current);

                taskDao.softDeleteTask(connection, task.projectId(), taskId, version);
                String deletedAt = taskDao.findDeletedAt(connection, task.projectId(), taskId);
                DeleteResult deleted = new DeleteResult(taskId, version + 1, deletedAt);
                connection.commit();
                return deleted;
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

    private LockedTask lockVisibleTask(Connection connection, long userId, long taskId)
            throws SQLException, TaskFailure {
        Long projectId = taskDao.findTaskProjectIdForMember(connection, userId, taskId);
        if (projectId == null) throw TaskFailure.notFound();
        ProjectAccess access = taskDao.lockProjectAccess(connection, userId, projectId);
        if (access == null) throw TaskFailure.notFound();
        requireActiveProject(access);
        TaskRow task = taskDao.lockTask(connection, projectId, taskId);
        if (task == null) throw TaskFailure.notFound();
        return new LockedTask(task, access);
    }

    private void requireTaskEditor(
            long userId,
            TaskRow task,
            ProjectAccess access,
            Summary current
    ) throws TaskFailure {
        if ("OWNER".equals(access.projectRole()) || task.creatorId() == userId
                || current.assignees().stream().anyMatch(assignee -> assignee.userId() == userId)) {
            return;
        }
        throw TaskFailure.forbidden();
    }

    private void requireAssigneePermission(
            long userId,
            TaskRow task,
            ProjectAccess access,
            Summary current,
            List<Long> nextUserIds
    ) throws TaskFailure {
        if ("OWNER".equals(access.projectRole()) || task.creatorId() == userId) return;
        boolean assigned = current.assignees().stream().anyMatch(assignee -> assignee.userId() == userId);
        if (!assigned) throw TaskFailure.forbidden();

        Set<Long> next = new HashSet<>(nextUserIds);
        for (var assignee : current.assignees()) {
            if (assignee.userId() != userId && !next.contains(assignee.userId())) {
                throw TaskFailure.forbidden();
            }
        }
    }

    private void requireTaskDeletionPermission(
            long userId,
            TaskRow task,
            ProjectAccess access,
            Summary current
    ) throws TaskFailure {
        if ("OWNER".equals(access.projectRole())) return;
        if (task.creatorId() != userId) throw TaskFailure.forbidden();
        boolean otherAssigneeExists = current.assignees().stream().anyMatch(assignee -> assignee.userId() != userId);
        if (otherAssigneeExists) throw TaskFailure.forbidden();
    }

    private void requireActiveProject(ProjectAccess access) throws TaskFailure {
        if (access == null) throw TaskFailure.notFound();
        if ("ARCHIVED".equals(access.status())) throw TaskFailure.readOnly();
        if (!"ACTIVE".equals(access.status())) throw TaskFailure.notFound();
    }

    private void requireProjectMembers(Connection connection, long projectId, List<Long> userIds)
            throws SQLException, TaskFailure {
        if (!taskDao.areProjectMembers(connection, projectId, userIds)) throw TaskFailure.invalidRequest();
    }

    private TaskFields normalizeFields(
            String rawTitle,
            String rawDescription,
            String rawPriority,
            String rawDueAt,
            Boolean rawDueHasTime
    ) throws TaskFailure {
        String title = rawTitle == null
                ? null
                : Normalizer.normalize(rawTitle.strip(), Normalizer.Form.NFC);
        if (title == null || title.isEmpty()
                || title.codePointCount(0, title.length()) > MAX_TITLE_CODE_POINTS
                || containsControlCharacters(title, false)) {
            throw TaskFailure.invalidRequest();
        }

        String description = rawDescription == null
                ? ""
                : Normalizer.normalize(rawDescription, Normalizer.Form.NFC);
        if (description.codePointCount(0, description.length()) > MAX_DESCRIPTION_CODE_POINTS
                || containsControlCharacters(description, true)) {
            throw TaskFailure.invalidRequest();
        }

        String priority = rawPriority == null || rawPriority.isBlank()
                ? "MEDIUM"
                : rawPriority.strip().toUpperCase(Locale.ROOT);
        if (!"LOW".equals(priority) && !"MEDIUM".equals(priority) && !"HIGH".equals(priority)) {
            throw TaskFailure.invalidRequest();
        }

        Due due = normalizeDue(rawDueAt, rawDueHasTime);
        return new TaskFields(title, description, priority, due.value(), due.hasTime());
    }

    private Due normalizeDue(String rawDueAt, Boolean rawDueHasTime) throws TaskFailure {
        boolean hasTime = Boolean.TRUE.equals(rawDueHasTime);
        String value = rawDueAt == null ? null : rawDueAt.strip();
        if (value == null || value.isEmpty()) {
            if (hasTime) throw TaskFailure.invalidRequest();
            return new Due(null, false);
        }

        try {
            if (hasTime) return new Due(LocalDateTime.parse(value, DATE_TIME_FORMAT), true);
            return new Due(LocalDate.parse(value, DateTimeFormatter.ISO_LOCAL_DATE).atTime(23, 59), false);
        } catch (DateTimeParseException exception) {
            throw TaskFailure.invalidRequest();
        }
    }

    private List<Long> normalizeAssigneeIds(List<Long> requestedIds, boolean optional) throws TaskFailure {
        if (requestedIds == null) {
            if (optional) return List.of();
            throw TaskFailure.invalidRequest();
        }
        if (requestedIds.size() > MAX_ASSIGNEES
                || requestedIds.stream().anyMatch(userId -> userId == null || userId <= 0)
                || new HashSet<>(requestedIds).size() != requestedIds.size()) {
            throw TaskFailure.invalidRequest();
        }
        return new ArrayList<>(requestedIds);
    }

    private boolean containsControlCharacters(String value, boolean allowLineBreaks) {
        return value.codePoints().anyMatch(codePoint ->
                Character.isISOControl(codePoint)
                        && !(allowLineBreaks && (codePoint == '\n' || codePoint == '\r' || codePoint == '\t')));
    }

    private void rollback(Connection connection, Exception original) {
        try {
            connection.rollback();
        } catch (SQLException rollbackFailure) {
            original.addSuppressed(rollbackFailure);
        }
    }

    public record CreateRequest(
            String title,
            String description,
            String priority,
            String dueAt,
            Boolean dueHasTime,
            List<Long> assigneeUserIds
    ) {
    }

    public record UpdateRequest(
            String title,
            String description,
            String priority,
            String dueAt,
            Boolean dueHasTime,
            Long version
    ) {
    }

    public record AssigneeRequest(List<Long> userIds, Long version) {
    }

    private record Due(LocalDateTime value, boolean hasTime) {
    }

    private record TaskFields(String title, String description, String priority, LocalDateTime dueAt, boolean dueHasTime) {
    }

    private record LockedTask(TaskRow task, ProjectAccess projectAccess) {
    }
}
