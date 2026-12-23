package cn.taskflow.dao;

import cn.taskflow.model.TaskModels.Assignee;
import cn.taskflow.model.TaskModels.ProjectAccess;
import cn.taskflow.model.TaskModels.Summary;
import cn.taskflow.model.TaskModels.TaskRow;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.sql.Timestamp;
import java.sql.Types;
import java.time.LocalDateTime;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

public final class TaskDao {
    private static final String TASK_COLUMNS = """
            t.id, t.project_id, t.title, t.description, t.task_status, t.sort_order, t.priority, t.due_at,
            t.due_has_time, t.version, t.creator_id, t.created_at, t.updated_at, t.deleted_at
            """;

    public ProjectAccess findProjectAccess(Connection connection, long userId, long projectId) throws SQLException {
        return projectAccess(connection, userId, projectId, false);
    }

    public ProjectAccess lockProjectAccess(Connection connection, long userId, long projectId) throws SQLException {
        return projectAccess(connection, userId, projectId, true);
    }

    private ProjectAccess projectAccess(Connection connection, long userId, long projectId, boolean lock)
            throws SQLException {
        String sql = """
                SELECT p.project_status, pm.project_role
                FROM project p
                JOIN project_member pm ON pm.project_id = p.id AND pm.user_id = ?
                WHERE p.id = ? AND p.project_status <> 'DELETED'
                """ + (lock ? " FOR UPDATE" : "");
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            statement.setLong(2, projectId);
            try (ResultSet result = statement.executeQuery()) {
                if (!result.next()) return null;
                return new ProjectAccess(result.getString("project_status"), result.getString("project_role"));
            }
        }
    }

    public Long findTaskProjectIdForMember(Connection connection, long userId, long taskId) throws SQLException {
        String sql = """
                SELECT t.project_id
                FROM task t
                JOIN project p ON p.id = t.project_id AND p.project_status <> 'DELETED'
                JOIN project_member pm ON pm.project_id = t.project_id AND pm.user_id = ?
                WHERE t.id = ? AND t.deleted_at IS NULL
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            statement.setLong(2, taskId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next() ? result.getLong("project_id") : null;
            }
        }
    }

    public long countProjectTasks(Connection connection, long projectId) throws SQLException {
        String sql = """
                SELECT COUNT(*)
                FROM task
                WHERE project_id = ? AND deleted_at IS NULL
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            try (ResultSet result = statement.executeQuery()) {
                result.next();
                return result.getLong(1);
            }
        }
    }

    public List<Summary> listProjectTasks(
            Connection connection,
            long projectId,
            int size,
            long offset
    ) throws SQLException {
        String sql = """
                SELECT %s
                FROM task t
                WHERE t.project_id = ? AND t.deleted_at IS NULL
                ORDER BY t.updated_at DESC, t.id DESC
                LIMIT ? OFFSET ?
                """.formatted(TASK_COLUMNS);
        List<TaskRow> rows = new ArrayList<>();
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            statement.setInt(2, size);
            statement.setLong(3, offset);
            try (ResultSet result = statement.executeQuery()) {
                while (result.next()) rows.add(readTask(result));
            }
        }
        return summarize(connection, rows);
    }

    public List<Summary> listBoardTasks(
            Connection connection,
            long projectId,
            Long assigneeId,
            boolean unassignedOnly,
            String priority,
            List<Long> labelIds
    ) throws SQLException {
        StringBuilder sql = new StringBuilder("""
                SELECT %s
                FROM task t
                WHERE t.project_id = ? AND t.deleted_at IS NULL
                """.formatted(TASK_COLUMNS));
        if (priority != null) sql.append(" AND t.priority = ?");
        if (assigneeId != null) {
            sql.append("""
                     AND EXISTS (
                         SELECT 1 FROM task_assignee ta
                         WHERE ta.task_id = t.id AND ta.project_id = t.project_id AND ta.user_id = ?
                     )
                    """);
        } else if (unassignedOnly) {
            sql.append("""
                     AND NOT EXISTS (
                         SELECT 1 FROM task_assignee ta
                         WHERE ta.task_id = t.id AND ta.project_id = t.project_id
                     )
                    """);
        }
        if (!labelIds.isEmpty()) {
            String placeholders = String.join(",", java.util.Collections.nCopies(labelIds.size(), "?"));
            sql.append("""
                     AND EXISTS (
                         SELECT 1 FROM task_label tl
                         WHERE tl.task_id = t.id AND tl.project_id = t.project_id AND tl.label_id IN (%s)
                     )
                    """.formatted(placeholders));
        }
        sql.append("""
                ORDER BY CASE t.task_status WHEN 'TODO' THEN 0 WHEN 'DOING' THEN 1 ELSE 2 END,
                         t.sort_order ASC, t.id ASC
                """);

        List<TaskRow> rows = new ArrayList<>();
        try (PreparedStatement statement = connection.prepareStatement(sql.toString())) {
            int parameter = 1;
            statement.setLong(parameter++, projectId);
            if (priority != null) statement.setString(parameter++, priority);
            if (assigneeId != null) statement.setLong(parameter++, assigneeId);
            for (long labelId : labelIds) statement.setLong(parameter++, labelId);
            try (ResultSet result = statement.executeQuery()) {
                while (result.next()) rows.add(readTask(result));
            }
        }
        return summarize(connection, rows);
    }

    public TaskRow findTask(Connection connection, long projectId, long taskId) throws SQLException {
        return selectTask(connection, projectId, taskId, false);
    }

    public TaskRow lockTask(Connection connection, long projectId, long taskId) throws SQLException {
        return selectTask(connection, projectId, taskId, true);
    }

    private TaskRow selectTask(Connection connection, long projectId, long taskId, boolean lock) throws SQLException {
        String sql = """
                SELECT %s
                FROM task t
                WHERE t.project_id = ? AND t.id = ? AND t.deleted_at IS NULL
                """.formatted(TASK_COLUMNS) + (lock ? " FOR UPDATE" : "");
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            statement.setLong(2, taskId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next() ? readTask(result) : null;
            }
        }
    }

    public Summary summarize(Connection connection, TaskRow row) throws SQLException {
        return summarize(connection, List.of(row)).get(0);
    }

    private List<Summary> summarize(Connection connection, List<TaskRow> rows) throws SQLException {
        if (rows.isEmpty()) return List.of();
        Map<Long, List<Assignee>> assignees = assigneesByTask(connection, rows);
        List<Summary> summaries = new ArrayList<>(rows.size());
        for (TaskRow row : rows) {
            summaries.add(new Summary(
                    row.id(),
                    row.projectId(),
                    row.title(),
                    row.description(),
                    row.status(),
                    row.sortOrder(),
                    row.priority(),
                    dueAtText(row.dueAt(), row.dueHasTime()),
                    row.dueHasTime(),
                    row.version(),
                    row.creatorId(),
                    row.createdAt(),
                    row.updatedAt(),
                    assignees.getOrDefault(row.id(), List.of())
            ));
        }
        return summaries;
    }

    public long createTask(
            Connection connection,
            long projectId,
            long creatorId,
            String title,
            String description,
            String priority,
            LocalDateTime dueAt,
            boolean dueHasTime
    ) throws SQLException {
        String sql = """
                INSERT INTO task (project_id, title, description, priority, due_at, due_has_time, creator_id)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql, Statement.RETURN_GENERATED_KEYS)) {
            statement.setLong(1, projectId);
            statement.setString(2, title);
            statement.setString(3, description);
            statement.setString(4, priority);
            setDueAt(statement, 5, dueAt);
            statement.setInt(6, dueHasTime ? 1 : 0);
            statement.setLong(7, creatorId);
            statement.executeUpdate();
            try (ResultSet keys = statement.getGeneratedKeys()) {
                if (!keys.next()) throw new SQLException("Task insert did not return an ID.");
                return keys.getLong(1);
            }
        }
    }

    public boolean areProjectMembers(Connection connection, long projectId, List<Long> userIds) throws SQLException {
        if (userIds.isEmpty()) return true;
        String placeholders = String.join(",", java.util.Collections.nCopies(userIds.size(), "?"));
        String sql = "SELECT COUNT(DISTINCT user_id) FROM project_member WHERE project_id = ? AND user_id IN ("
                + placeholders + ")";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            for (int index = 0; index < userIds.size(); index++) statement.setLong(index + 2, userIds.get(index));
            try (ResultSet result = statement.executeQuery()) {
                result.next();
                return result.getLong(1) == userIds.size();
            }
        }
    }

    public boolean areProjectLabels(Connection connection, long projectId, List<Long> labelIds)
            throws SQLException {
        if (labelIds.isEmpty()) return true;
        String placeholders = String.join(",", java.util.Collections.nCopies(labelIds.size(), "?"));
        String sql = "SELECT COUNT(DISTINCT id) FROM project_label WHERE project_id = ? AND id IN ("
                + placeholders + ")";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            for (int index = 0; index < labelIds.size(); index++) statement.setLong(index + 2, labelIds.get(index));
            try (ResultSet result = statement.executeQuery()) {
                result.next();
                return result.getLong(1) == labelIds.size();
            }
        }
    }

    public void insertAssignees(Connection connection, long projectId, long taskId, List<Long> userIds)
            throws SQLException {
        if (userIds.isEmpty()) return;
        String sql = """
                INSERT INTO task_assignee (task_id, project_id, user_id)
                VALUES (?, ?, ?)
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            for (long userId : userIds) {
                statement.setLong(1, taskId);
                statement.setLong(2, projectId);
                statement.setLong(3, userId);
                statement.addBatch();
            }
            statement.executeBatch();
        }
    }

    public void updateTaskFields(
            Connection connection,
            long projectId,
            long taskId,
            long expectedVersion,
            String title,
            String description,
            String priority,
            LocalDateTime dueAt,
            boolean dueHasTime
    ) throws SQLException {
        String sql = """
                UPDATE task
                SET title = ?, description = ?, priority = ?, due_at = ?, due_has_time = ?, version = version + 1
                WHERE project_id = ? AND id = ? AND version = ? AND deleted_at IS NULL
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, title);
            statement.setString(2, description);
            statement.setString(3, priority);
            setDueAt(statement, 4, dueAt);
            statement.setInt(5, dueHasTime ? 1 : 0);
            statement.setLong(6, projectId);
            statement.setLong(7, taskId);
            statement.setLong(8, expectedVersion);
            if (statement.executeUpdate() != 1) throw new SQLException("Task update did not match its version.");
        }
    }

    public void advanceTaskVersion(Connection connection, long projectId, long taskId, long expectedVersion)
            throws SQLException {
        String sql = """
                UPDATE task
                SET version = version + 1
                WHERE project_id = ? AND id = ? AND version = ? AND deleted_at IS NULL
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            statement.setLong(2, taskId);
            statement.setLong(3, expectedVersion);
            if (statement.executeUpdate() != 1) throw new SQLException("Task version was not advanced.");
        }
    }

    public void updateTaskStatus(
            Connection connection,
            long projectId,
            long taskId,
            long expectedVersion,
            String status,
            long sortOrder
    ) throws SQLException {
        String sql = """
                UPDATE task
                SET task_status = ?,
                    sort_order = ?,
                    completed_at = CASE
                        WHEN ? = 'DONE' THEN COALESCE(completed_at, CURRENT_TIMESTAMP(3))
                        ELSE NULL
                    END,
                    version = version + 1
                WHERE project_id = ? AND id = ? AND version = ? AND deleted_at IS NULL
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, status);
            statement.setLong(2, sortOrder);
            statement.setString(3, status);
            statement.setLong(4, projectId);
            statement.setLong(5, taskId);
            statement.setLong(6, expectedVersion);
            if (statement.executeUpdate() != 1) throw new SQLException("Task status did not match its version.");
        }
    }

    public void deleteAssignees(Connection connection, long projectId, long taskId) throws SQLException {
        String sql = "DELETE FROM task_assignee WHERE project_id = ? AND task_id = ?";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            statement.setLong(2, taskId);
            statement.executeUpdate();
        }
    }

    public void softDeleteTask(Connection connection, long projectId, long taskId, long expectedVersion)
            throws SQLException {
        String sql = """
                UPDATE task
                SET deleted_at = CURRENT_TIMESTAMP(3), version = version + 1
                WHERE project_id = ? AND id = ? AND version = ? AND deleted_at IS NULL
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            statement.setLong(2, taskId);
            statement.setLong(3, expectedVersion);
            if (statement.executeUpdate() != 1) throw new SQLException("Task soft delete did not match its version.");
        }
    }

    public String findDeletedAt(Connection connection, long projectId, long taskId) throws SQLException {
        String sql = "SELECT deleted_at FROM task WHERE project_id = ? AND id = ?";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            statement.setLong(2, taskId);
            try (ResultSet result = statement.executeQuery()) {
                if (!result.next()) throw new SQLException("Soft-deleted task was not found.");
                return timestamp(result, "deleted_at");
            }
        }
    }

    public List<Assignee> findAssignees(Connection connection, long projectId, long taskId) throws SQLException {
        return assigneesByTaskIds(connection, projectId, List.of(taskId)).getOrDefault(taskId, List.of());
    }

    private Map<Long, List<Assignee>> assigneesByTask(Connection connection, List<TaskRow> rows) throws SQLException {
        Map<Long, List<Assignee>> assignees = new HashMap<>();
        for (TaskRow row : rows) assignees.put(row.id(), new ArrayList<>());
        if (rows.isEmpty()) return assignees;
        List<Long> ids = rows.stream().map(TaskRow::id).toList();
        return assigneesByTaskIds(connection, rows.get(0).projectId(), ids);
    }

    private Map<Long, List<Assignee>> assigneesByTaskIds(
            Connection connection,
            long projectId,
            List<Long> taskIds
    ) throws SQLException {
        Map<Long, List<Assignee>> assignees = new HashMap<>();
        if (taskIds.isEmpty()) return assignees;
        String placeholders = String.join(",", java.util.Collections.nCopies(taskIds.size(), "?"));
        String sql = """
                SELECT ta.task_id, u.id AS user_id, u.username, u.nickname
                FROM task_assignee ta
                JOIN app_user u ON u.id = ta.user_id
                WHERE ta.project_id = ? AND ta.task_id IN (%s)
                ORDER BY u.username ASC, u.id ASC
                """.formatted(placeholders);
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            for (int index = 0; index < taskIds.size(); index++) statement.setLong(index + 2, taskIds.get(index));
            try (ResultSet result = statement.executeQuery()) {
                while (result.next()) {
                    assignees.computeIfAbsent(result.getLong("task_id"), ignored -> new ArrayList<>())
                            .add(new Assignee(
                                    result.getLong("user_id"),
                                    result.getString("username"),
                                    result.getString("nickname")
                            ));
                }
            }
        }
        return assignees;
    }

    private TaskRow readTask(ResultSet result) throws SQLException {
        return new TaskRow(
                result.getLong("id"),
                result.getLong("project_id"),
                result.getString("title"),
                result.getString("description"),
                result.getString("task_status"),
                result.getLong("sort_order"),
                result.getString("priority"),
                localDateTime(result, "due_at"),
                result.getBoolean("due_has_time"),
                result.getLong("version"),
                result.getLong("creator_id"),
                timestamp(result, "created_at"),
                timestamp(result, "updated_at"),
                timestamp(result, "deleted_at")
        );
    }

    private LocalDateTime localDateTime(ResultSet result, String column) throws SQLException {
        return result.getObject(column, LocalDateTime.class);
    }

    private String dueAtText(LocalDateTime dueAt, boolean dueHasTime) {
        if (dueAt == null) return null;
        return dueHasTime
                ? dueAt.format(DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mm"))
                : dueAt.toLocalDate().toString();
    }

    private void setDueAt(PreparedStatement statement, int index, LocalDateTime dueAt) throws SQLException {
        if (dueAt == null) statement.setNull(index, Types.TIMESTAMP);
        else statement.setTimestamp(index, Timestamp.valueOf(dueAt));
    }

    private String timestamp(ResultSet result, String column) throws SQLException {
        Timestamp value = result.getTimestamp(column);
        return value == null ? null : value.toInstant().toString();
    }
}
