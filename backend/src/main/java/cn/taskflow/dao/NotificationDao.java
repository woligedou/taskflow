package cn.taskflow.dao;

import cn.taskflow.model.NotificationModels.Notification;
import cn.taskflow.model.NotificationModels.ReadResult;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.util.ArrayList;
import java.util.List;

public final class NotificationDao {
    private static final String NOTIFICATION_COLUMNS = """
            n.id, n.actor_id, actor.nickname AS actor_nickname, n.notification_type,
            n.content, n.target_type, n.target_project_id, n.target_task_id,
            n.is_read, n.created_at, n.read_at
            """;

    public long count(Connection connection, long userId, Boolean readState) throws SQLException {
        String sql = "SELECT COUNT(*) FROM notification WHERE user_id = ?" + readClause(readState);
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            if (readState != null) statement.setBoolean(2, readState);
            try (ResultSet result = statement.executeQuery()) {
                result.next();
                return result.getLong(1);
            }
        }
    }

    public List<Notification> list(
            Connection connection,
            long userId,
            Boolean readState,
            int size,
            long offset
    ) throws SQLException {
        String sql = """
                SELECT %s
                FROM notification n
                LEFT JOIN app_user actor ON actor.id = n.actor_id
                WHERE n.user_id = ?%s
                ORDER BY n.created_at DESC, n.id DESC
                LIMIT ? OFFSET ?
                """.formatted(NOTIFICATION_COLUMNS, readClause(readState));
        List<Notification> notifications = new ArrayList<>();
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            int parameter = 2;
            if (readState != null) statement.setBoolean(parameter++, readState);
            statement.setInt(parameter++, size);
            statement.setLong(parameter, offset);
            try (ResultSet result = statement.executeQuery()) {
                while (result.next()) notifications.add(readNotification(result));
            }
        }
        return notifications;
    }

    public ReadResult markRead(Connection connection, long userId, long notificationId) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement("""
                UPDATE notification
                SET is_read = 1, read_at = CURRENT_TIMESTAMP(3)
                WHERE id = ? AND user_id = ? AND is_read = 0
                """)) {
            statement.setLong(1, notificationId);
            statement.setLong(2, userId);
            statement.executeUpdate();
        }

        try (PreparedStatement statement = connection.prepareStatement("""
                SELECT id, is_read, read_at
                FROM notification
                WHERE id = ? AND user_id = ?
                """)) {
            statement.setLong(1, notificationId);
            statement.setLong(2, userId);
            try (ResultSet result = statement.executeQuery()) {
                if (!result.next()) return null;
                return new ReadResult(
                        result.getLong("id"),
                        result.getBoolean("is_read"),
                        timestamp(result, "read_at")
                );
            }
        }
    }

    public long markAllRead(Connection connection, long userId) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement("""
                UPDATE notification
                SET is_read = 1, read_at = CURRENT_TIMESTAMP(3)
                WHERE user_id = ? AND is_read = 0
                """)) {
            statement.setLong(1, userId);
            return statement.executeUpdate();
        }
    }

    public long countUnread(Connection connection, long userId) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement("""
                SELECT COUNT(*)
                FROM notification
                WHERE user_id = ? AND is_read = 0
                """)) {
            statement.setLong(1, userId);
            try (ResultSet result = statement.executeQuery()) {
                result.next();
                return result.getLong(1);
            }
        }
    }

    private String readClause(Boolean readState) {
        return readState == null ? "" : " AND is_read = ?";
    }

    private Notification readNotification(ResultSet result) throws SQLException {
        long actorValue = result.getLong("actor_id");
        Long actorId = result.wasNull() ? null : actorValue;
        long taskValue = result.getLong("target_task_id");
        Long taskId = result.wasNull() ? null : taskValue;
        return new Notification(
                result.getLong("id"),
                actorId,
                result.getString("actor_nickname"),
                result.getString("notification_type"),
                result.getString("content"),
                result.getString("target_type"),
                result.getLong("target_project_id"),
                taskId,
                result.getBoolean("is_read"),
                timestamp(result, "created_at"),
                timestamp(result, "read_at")
        );
    }

    private String timestamp(ResultSet result, String column) throws SQLException {
        Timestamp value = result.getTimestamp(column);
        return value == null ? null : value.toInstant().toString();
    }
}
