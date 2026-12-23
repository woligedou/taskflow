package cn.taskflow.dao;

import cn.taskflow.model.ChecklistModels.Item;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.sql.Timestamp;
import java.util.ArrayList;
import java.util.List;

public final class ChecklistDao {
    public TaskReference findTaskReferenceForMember(Connection connection, long userId, long itemId)
            throws SQLException {
        String sql = """
                SELECT ci.task_id, t.project_id
                FROM task_checklist_item ci
                JOIN task t ON t.id = ci.task_id AND t.deleted_at IS NULL
                JOIN project p ON p.id = t.project_id AND p.project_status <> 'DELETED'
                JOIN project_member pm ON pm.project_id = p.id AND pm.user_id = ?
                WHERE ci.id = ?
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            statement.setLong(2, itemId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next()
                        ? new TaskReference(result.getLong("task_id"), result.getLong("project_id"))
                        : null;
            }
        }
    }

    public List<Item> listItems(Connection connection, long taskId) throws SQLException {
        String sql = """
                SELECT id, task_id, content, is_done, sort_order, created_at, updated_at
                FROM task_checklist_item
                WHERE task_id = ?
                ORDER BY sort_order ASC, id ASC
                """;
        List<Item> items = new ArrayList<>();
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, taskId);
            try (ResultSet result = statement.executeQuery()) {
                while (result.next()) items.add(readItem(result));
            }
        }
        return items;
    }

    public long countItems(Connection connection, long taskId) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement(
                "SELECT COUNT(*) FROM task_checklist_item WHERE task_id = ?")) {
            statement.setLong(1, taskId);
            try (ResultSet result = statement.executeQuery()) {
                result.next();
                return result.getLong(1);
            }
        }
    }

    public long nextSortOrder(Connection connection, long taskId) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement(
                "SELECT MAX(sort_order) FROM task_checklist_item WHERE task_id = ?")) {
            statement.setLong(1, taskId);
            try (ResultSet result = statement.executeQuery()) {
                result.next();
                long max = result.getLong(1);
                if (result.wasNull()) return 0;
                if (max == Long.MAX_VALUE) throw new SQLException("Checklist sort order is exhausted.");
                return max + 1;
            }
        }
    }

    public long insertItem(Connection connection, long taskId, String content, long sortOrder) throws SQLException {
        String sql = """
                INSERT INTO task_checklist_item (task_id, content, sort_order)
                VALUES (?, ?, ?)
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql, Statement.RETURN_GENERATED_KEYS)) {
            statement.setLong(1, taskId);
            statement.setString(2, content);
            statement.setLong(3, sortOrder);
            statement.executeUpdate();
            try (ResultSet keys = statement.getGeneratedKeys()) {
                if (!keys.next()) throw new SQLException("Checklist insert did not return an ID.");
                return keys.getLong(1);
            }
        }
    }

    public Item findItem(Connection connection, long taskId, long itemId) throws SQLException {
        String sql = """
                SELECT id, task_id, content, is_done, sort_order, created_at, updated_at
                FROM task_checklist_item
                WHERE task_id = ? AND id = ?
                FOR UPDATE
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, taskId);
            statement.setLong(2, itemId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next() ? readItem(result) : null;
            }
        }
    }

    public void updateItem(
            Connection connection,
            long taskId,
            long itemId,
            String content,
            boolean isDone,
            long sortOrder
    ) throws SQLException {
        String sql = """
                UPDATE task_checklist_item
                SET content = ?, is_done = ?, sort_order = ?
                WHERE task_id = ? AND id = ?
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, content);
            statement.setInt(2, isDone ? 1 : 0);
            statement.setLong(3, sortOrder);
            statement.setLong(4, taskId);
            statement.setLong(5, itemId);
            if (statement.executeUpdate() != 1) throw new SQLException("Checklist item was not updated.");
        }
    }

    public void deleteItem(Connection connection, long taskId, long itemId) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement(
                "DELETE FROM task_checklist_item WHERE task_id = ? AND id = ?")) {
            statement.setLong(1, taskId);
            statement.setLong(2, itemId);
            if (statement.executeUpdate() != 1) throw new SQLException("Checklist item was not deleted.");
        }
    }

    private Item readItem(ResultSet result) throws SQLException {
        return new Item(
                result.getLong("id"),
                result.getLong("task_id"),
                result.getString("content"),
                result.getBoolean("is_done"),
                result.getLong("sort_order"),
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
}
