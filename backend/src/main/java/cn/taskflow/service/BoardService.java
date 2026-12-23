package cn.taskflow.service;

import cn.taskflow.config.DatabaseConnection;
import cn.taskflow.dao.TaskDao;
import cn.taskflow.model.TaskModels.Board;
import cn.taskflow.model.TaskModels.Column;
import cn.taskflow.model.TaskModels.ProjectAccess;
import cn.taskflow.model.TaskModels.Summary;
import cn.taskflow.model.TaskModels.TaskRow;

import java.sql.Connection;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;

public final class BoardService {
    private static final int MAX_LABEL_FILTERS = 20;
    private final TaskDao taskDao;

    public BoardService() {
        this(new TaskDao());
    }

    BoardService(TaskDao taskDao) {
        this.taskDao = taskDao;
    }

    public Board getBoard(
            long userId,
            long projectId,
            String rawAssigneeId,
            String rawLabelIds,
            String rawPriority
    ) throws TaskFailure {
        if (userId <= 0 || projectId <= 0) throw TaskFailure.invalidRequest();
        AssigneeFilter assigneeFilter = normalizeAssigneeFilter(rawAssigneeId);
        List<Long> labelIds = normalizeLabelIds(rawLabelIds);
        String priority = normalizePriority(rawPriority);

        try (Connection connection = DatabaseConnection.open()) {
            ProjectAccess access = taskDao.findProjectAccess(connection, userId, projectId);
            if (access == null) throw TaskFailure.notFound();
            if (assigneeFilter.userId() != null
                    && !taskDao.areProjectMembers(connection, projectId, List.of(assigneeFilter.userId()))) {
                throw TaskFailure.invalidRequest();
            }
            if (!taskDao.areProjectLabels(connection, projectId, labelIds)) throw TaskFailure.invalidRequest();

            List<Summary> tasks = taskDao.listBoardTasks(
                    connection,
                    projectId,
                    assigneeFilter.userId(),
                    assigneeFilter.unassigned(),
                    priority,
                    labelIds
            );
            List<Summary> todo = new ArrayList<>();
            List<Summary> doing = new ArrayList<>();
            List<Summary> done = new ArrayList<>();
            for (Summary task : tasks) {
                switch (task.status()) {
                    case "TODO" -> todo.add(task);
                    case "DOING" -> doing.add(task);
                    case "DONE" -> done.add(task);
                    default -> throw new SQLException("Task has an unsupported board status.");
                }
            }
            return new Board(projectId, List.of(
                    new Column("TODO", todo.size(), todo),
                    new Column("DOING", doing.size(), doing),
                    new Column("DONE", done.size(), done)
            ));
        } catch (TaskFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw TaskFailure.unavailable();
        }
    }

    public Summary updateStatus(
            long userId,
            long taskId,
            String rawStatus,
            Long sortOrder,
            Long version
    ) throws TaskFailure {
        if (userId <= 0 || taskId <= 0 || sortOrder == null || sortOrder < 0 || version == null || version < 1) {
            throw TaskFailure.invalidRequest();
        }
        String status = rawStatus == null ? null : rawStatus.strip().toUpperCase(Locale.ROOT);
        if (!"TODO".equals(status) && !"DOING".equals(status) && !"DONE".equals(status)) {
            throw TaskFailure.invalidRequest();
        }

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                Long projectId = taskDao.findTaskProjectIdForMember(connection, userId, taskId);
                if (projectId == null) throw TaskFailure.notFound();
                ProjectAccess access = taskDao.lockProjectAccess(connection, userId, projectId);
                if (access == null) throw TaskFailure.notFound();
                if ("ARCHIVED".equals(access.status())) throw TaskFailure.readOnly();
                if (!"ACTIVE".equals(access.status())) throw TaskFailure.notFound();

                TaskRow task = taskDao.lockTask(connection, projectId, taskId);
                if (task == null) throw TaskFailure.notFound();
                Summary current = taskDao.summarize(connection, task);
                if (task.version() != version) throw TaskFailure.versionConflict(current);
                boolean assigned = current.assignees().stream().anyMatch(assignee -> assignee.userId() == userId);
                if (!"OWNER".equals(access.projectRole()) && !assigned) throw TaskFailure.forbidden();

                taskDao.updateTaskStatus(connection, projectId, taskId, version, status, sortOrder);
                TaskRow updatedRow = taskDao.findTask(connection, projectId, taskId);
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

    private AssigneeFilter normalizeAssigneeFilter(String rawValue) throws TaskFailure {
        if (rawValue == null || rawValue.isBlank()) return new AssigneeFilter(null, false);
        String value = rawValue.strip();
        if ("unassigned".equalsIgnoreCase(value)) return new AssigneeFilter(null, true);
        try {
            long userId = Long.parseLong(value);
            if (userId <= 0) throw TaskFailure.invalidRequest();
            return new AssigneeFilter(userId, false);
        } catch (NumberFormatException exception) {
            throw TaskFailure.invalidRequest();
        }
    }

    private List<Long> normalizeLabelIds(String rawValue) throws TaskFailure {
        if (rawValue == null || rawValue.isBlank()) return List.of();
        String[] pieces = rawValue.split(",", -1);
        if (pieces.length > MAX_LABEL_FILTERS) throw TaskFailure.invalidRequest();
        List<Long> labelIds = new ArrayList<>(pieces.length);
        for (String piece : pieces) {
            try {
                long labelId = Long.parseLong(piece.strip());
                if (labelId <= 0) throw TaskFailure.invalidRequest();
                labelIds.add(labelId);
            } catch (NumberFormatException exception) {
                throw TaskFailure.invalidRequest();
            }
        }
        if (new HashSet<>(labelIds).size() != labelIds.size()) throw TaskFailure.invalidRequest();
        return labelIds;
    }

    private String normalizePriority(String rawPriority) throws TaskFailure {
        if (rawPriority == null || rawPriority.isBlank()) return null;
        String priority = rawPriority.strip().toUpperCase(Locale.ROOT);
        if (!"LOW".equals(priority) && !"MEDIUM".equals(priority) && !"HIGH".equals(priority)) {
            throw TaskFailure.invalidRequest();
        }
        return priority;
    }

    private void rollback(Connection connection, Exception original) {
        try {
            connection.rollback();
        } catch (SQLException rollbackFailure) {
            original.addSuppressed(rollbackFailure);
        }
    }

    private record AssigneeFilter(Long userId, boolean unassigned) {
    }
}
