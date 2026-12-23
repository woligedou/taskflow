package cn.taskflow.dao;

import cn.taskflow.model.CommentModels.Comment;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.sql.Timestamp;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

public final class CommentDao {
    private static final String COMMENT_COLUMNS = """
            c.id, c.task_id, c.user_id, u.username, u.nickname, c.content,
            c.edited_at, c.created_at, c.updated_at
            """;

    public TaskReference findTaskReferenceForMember(Connection connection, long userId, long commentId)
            throws SQLException {
        String sql = """
                SELECT c.task_id, t.project_id
                FROM task_comment c
                JOIN task t ON t.id = c.task_id AND t.deleted_at IS NULL
                JOIN project p ON p.id = t.project_id AND p.project_status <> 'DELETED'
                JOIN project_member pm ON pm.project_id = p.id AND pm.user_id = ?
                WHERE c.id = ?
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            statement.setLong(2, commentId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next()
                        ? new TaskReference(result.getLong("task_id"), result.getLong("project_id"))
                        : null;
            }
        }
    }

    public long countComments(Connection connection, long taskId) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement(
                "SELECT COUNT(*) FROM task_comment WHERE task_id = ?")) {
            statement.setLong(1, taskId);
            try (ResultSet result = statement.executeQuery()) {
                result.next();
                return result.getLong(1);
            }
        }
    }

    public List<Comment> listComments(Connection connection, long taskId, int size, long offset)
            throws SQLException {
        String sql = """
                SELECT %s
                FROM task_comment c
                JOIN app_user u ON u.id = c.user_id
                WHERE c.task_id = ?
                ORDER BY c.created_at ASC, c.id ASC
                LIMIT ? OFFSET ?
                """.formatted(COMMENT_COLUMNS);
        List<Comment> comments = new ArrayList<>();
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, taskId);
            statement.setInt(2, size);
            statement.setLong(3, offset);
            try (ResultSet result = statement.executeQuery()) {
                while (result.next()) comments.add(readComment(result));
            }
        }
        return comments;
    }

    public Comment findCommentForMemberForUpdate(Connection connection, long userId, long commentId)
            throws SQLException {
        String sql = """
                SELECT %s
                FROM task_comment c
                JOIN app_user u ON u.id = c.user_id
                JOIN task t ON t.id = c.task_id AND t.deleted_at IS NULL
                JOIN project p ON p.id = t.project_id AND p.project_status <> 'DELETED'
                JOIN project_member pm ON pm.project_id = p.id AND pm.user_id = ?
                WHERE c.id = ?
                FOR UPDATE
                """.formatted(COMMENT_COLUMNS);
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            statement.setLong(2, commentId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next() ? readComment(result) : null;
            }
        }
    }

    public long insertComment(Connection connection, long taskId, long userId, String content) throws SQLException {
        String sql = "INSERT INTO task_comment (task_id, user_id, content) VALUES (?, ?, ?)";
        try (PreparedStatement statement = connection.prepareStatement(sql, Statement.RETURN_GENERATED_KEYS)) {
            statement.setLong(1, taskId);
            statement.setLong(2, userId);
            statement.setString(3, content);
            statement.executeUpdate();
            try (ResultSet keys = statement.getGeneratedKeys()) {
                if (!keys.next()) throw new SQLException("Comment insert did not return an ID.");
                return keys.getLong(1);
            }
        }
    }

    public boolean isWithinEditWindow(Connection connection, long commentId) throws SQLException {
        String sql = """
                SELECT created_at >= CURRENT_TIMESTAMP(3) - INTERVAL 5 MINUTE
                       AND created_at <= CURRENT_TIMESTAMP(3)
                FROM task_comment
                WHERE id = ?
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, commentId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next() && result.getBoolean(1);
            }
        }
    }

    public Comment findComment(Connection connection, long commentId) throws SQLException {
        String sql = """
                SELECT %s
                FROM task_comment c
                JOIN app_user u ON u.id = c.user_id
                WHERE c.id = ?
                """.formatted(COMMENT_COLUMNS);
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, commentId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next() ? readComment(result) : null;
            }
        }
    }

    public void updateComment(Connection connection, long commentId, String content) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement("""
                UPDATE task_comment
                SET content = ?, edited_at = CURRENT_TIMESTAMP(3)
                WHERE id = ?
                """)) {
            statement.setString(1, content);
            statement.setLong(2, commentId);
            if (statement.executeUpdate() != 1) throw new SQLException("Comment was not updated.");
        }
    }

    public void deleteComment(Connection connection, long commentId) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement(
                "DELETE FROM task_comment WHERE id = ?")) {
            statement.setLong(1, commentId);
            if (statement.executeUpdate() != 1) throw new SQLException("Comment was not deleted.");
        }
    }

    public String findNickname(Connection connection, long userId) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement(
                "SELECT nickname FROM app_user WHERE id = ?")) {
            statement.setLong(1, userId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next() ? result.getString(1) : null;
            }
        }
    }

    public Set<Long> resolveProjectMembers(Connection connection, long projectId, Set<String> usernames)
            throws SQLException {
        if (usernames.isEmpty()) return Set.of();
        String placeholders = String.join(",", java.util.Collections.nCopies(usernames.size(), "?"));
        String sql = """
                SELECT pm.user_id, u.username
                FROM project_member pm
                JOIN app_user u ON u.id = pm.user_id
                WHERE pm.project_id = ? AND u.username IN (%s)
                """.formatted(placeholders);
        Set<Long> userIds = new LinkedHashSet<>();
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            int parameter = 2;
            for (String username : usernames) statement.setString(parameter++, username);
            try (ResultSet result = statement.executeQuery()) {
                while (result.next()) {
                    if (usernames.contains(result.getString("username"))) {
                        userIds.add(result.getLong("user_id"));
                    }
                }
            }
        }
        return userIds;
    }

    public void insertNotifications(Connection connection, List<NotificationInsert> notifications)
            throws SQLException {
        if (notifications.isEmpty()) return;
        String sql = """
                INSERT INTO notification (
                    user_id, actor_id, notification_type, content,
                    target_type, target_project_id, target_task_id
                )
                VALUES (?, ?, ?, ?, 'TASK', ?, ?)
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            for (NotificationInsert notification : notifications) {
                statement.setLong(1, notification.userId());
                statement.setLong(2, notification.actorId());
                statement.setString(3, notification.type());
                statement.setString(4, notification.content());
                statement.setLong(5, notification.projectId());
                statement.setLong(6, notification.taskId());
                statement.addBatch();
            }
            statement.executeBatch();
        }
    }

    private Comment readComment(ResultSet result) throws SQLException {
        return new Comment(
                result.getLong("id"),
                result.getLong("task_id"),
                result.getLong("user_id"),
                result.getString("username"),
                result.getString("nickname"),
                result.getString("content"),
                timestamp(result, "edited_at"),
                timestamp(result, "created_at"),
                timestamp(result, "updated_at")
        );
    }

    private String timestamp(ResultSet result, String column) throws SQLException {
        Timestamp value = result.getTimestamp(column);
        return value == null ? null : value.toInstant().toString();
    }

    public record TaskReference(long taskId, long projectId) {
    }

    public record NotificationInsert(
            long userId,
            long actorId,
            String type,
            String content,
            long projectId,
            long taskId
    ) {
    }
}
