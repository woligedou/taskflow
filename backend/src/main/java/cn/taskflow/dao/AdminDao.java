package cn.taskflow.dao;

import cn.taskflow.model.AdminModels.Owner;
import cn.taskflow.model.AdminModels.Project;
import cn.taskflow.model.AdminModels.ProjectCounts;
import cn.taskflow.model.AdminModels.ProjectOverview;
import cn.taskflow.model.AdminModels.User;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.util.ArrayList;
import java.util.List;

public final class AdminDao {
    public long countUsers(Connection connection, String query, String status) throws SQLException {
        StringBuilder sql = new StringBuilder("SELECT COUNT(*) FROM app_user WHERE 1 = 1");
        if (query != null) {
            sql.append(" AND (INSTR(LOWER(username), LOWER(?)) > 0 OR INSTR(LOWER(nickname), LOWER(?)) > 0)");
        }
        if (!"ALL".equals(status)) {
            sql.append(" AND account_status = ?");
        }
        try (PreparedStatement statement = connection.prepareStatement(sql.toString())) {
            bindUserFilters(statement, query, status);
            try (ResultSet result = statement.executeQuery()) {
                result.next();
                return result.getLong(1);
            }
        }
    }

    public boolean isActiveAdministrator(Connection connection, long userId) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement("""
                SELECT 1
                FROM app_user
                WHERE id = ? AND system_role = 'ADMIN' AND account_status = 'ACTIVE'
                LIMIT 1
                """)) {
            statement.setLong(1, userId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next();
            }
        }
    }

    public List<User> listUsers(
            Connection connection,
            String query,
            String status,
            int size,
            long offset
    ) throws SQLException {
        StringBuilder sql = new StringBuilder("""
                SELECT id, username, nickname, system_role, account_status, must_change_password,
                       created_at, last_login_at
                FROM app_user
                WHERE 1 = 1
                """);
        if (query != null) {
            sql.append(" AND (INSTR(LOWER(username), LOWER(?)) > 0 OR INSTR(LOWER(nickname), LOWER(?)) > 0)");
        }
        if (!"ALL".equals(status)) {
            sql.append(" AND account_status = ?");
        }
        sql.append(" ORDER BY username ASC, id ASC LIMIT ? OFFSET ?");

        List<User> users = new ArrayList<>();
        try (PreparedStatement statement = connection.prepareStatement(sql.toString())) {
            int index = bindUserFilters(statement, query, status);
            statement.setInt(index++, size);
            statement.setLong(index, offset);
            try (ResultSet result = statement.executeQuery()) {
                while (result.next()) {
                    users.add(new User(
                            result.getLong("id"),
                            result.getString("username"),
                            result.getString("nickname"),
                            result.getString("system_role"),
                            result.getString("account_status"),
                            result.getBoolean("must_change_password"),
                            timestamp(result, "created_at"),
                            timestamp(result, "last_login_at")
                    ));
                }
            }
        }
        return users;
    }

    public List<Long> lockActiveAdministratorIds(Connection connection) throws SQLException {
        String sql = """
                SELECT id
                FROM app_user
                WHERE system_role = 'ADMIN' AND account_status = 'ACTIVE'
                ORDER BY id
                FOR UPDATE
                """;
        List<Long> ids = new ArrayList<>();
        try (PreparedStatement statement = connection.prepareStatement(sql);
             ResultSet result = statement.executeQuery()) {
            while (result.next()) ids.add(result.getLong(1));
        }
        return ids;
    }

    public AccountState lockAccount(Connection connection, long userId) throws SQLException {
        String sql = """
                SELECT id, system_role, account_status
                FROM app_user
                WHERE id = ?
                FOR UPDATE
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            try (ResultSet result = statement.executeQuery()) {
                if (!result.next()) return null;
                return new AccountState(
                        result.getLong("id"),
                        result.getString("system_role"),
                        result.getString("account_status")
                );
            }
        }
    }

    public void disableAccountAndRevokeSessions(Connection connection, long userId) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement("""
                UPDATE app_user
                SET account_status = 'DISABLED', credential_version = credential_version + 1
                WHERE id = ? AND account_status = 'ACTIVE'
                """)) {
            statement.setLong(1, userId);
            if (statement.executeUpdate() != 1) throw new SQLException("Active account was not disabled.");
        }
        revokeSessions(connection, userId, "ACCOUNT_DISABLED");
    }

    public void enableAccount(Connection connection, long userId) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement("""
                UPDATE app_user
                SET account_status = 'ACTIVE'
                WHERE id = ? AND account_status = 'DISABLED'
                """)) {
            statement.setLong(1, userId);
            if (statement.executeUpdate() != 1) throw new SQLException("Disabled account was not enabled.");
        }
    }

    public void resetPasswordAndRevokeSessions(Connection connection, long userId, String passwordHash)
            throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement("""
                UPDATE app_user
                SET password_hash = ?, credential_version = credential_version + 1,
                    must_change_password = 1
                WHERE id = ? AND account_status = 'ACTIVE'
                """)) {
            statement.setString(1, passwordHash);
            statement.setLong(2, userId);
            if (statement.executeUpdate() != 1) throw new SQLException("Active account was not reset.");
        }
        revokeSessions(connection, userId, "ADMIN_RESET");
    }

    public ProjectOverview projectOverview(Connection connection) throws SQLException {
        ProjectCounts counts;
        try (PreparedStatement statement = connection.prepareStatement("""
                SELECT COUNT(*) AS total,
                       COALESCE(SUM(project_status = 'ACTIVE'), 0) AS active_count,
                       COALESCE(SUM(project_status = 'ARCHIVED'), 0) AS archived_count,
                       COALESCE(SUM(project_status = 'DELETED'), 0) AS deleted_count
                FROM project
                """);
             ResultSet result = statement.executeQuery()) {
            result.next();
            counts = new ProjectCounts(
                    result.getLong("total"),
                    result.getLong("active_count"),
                    result.getLong("archived_count"),
                    result.getLong("deleted_count")
            );
        }

        List<Project> projects = new ArrayList<>();
        String sql = """
                SELECT p.id, p.name, p.project_status,
                       owner.id AS owner_id, owner.username AS owner_username, owner.nickname AS owner_nickname,
                       (SELECT COUNT(*) FROM project_member pm WHERE pm.project_id = p.id) AS member_count,
                       (SELECT COUNT(*) FROM task t
                        WHERE t.project_id = p.id AND t.deleted_at IS NULL) AS task_count,
                       p.created_at, p.updated_at
                FROM project p
                JOIN app_user owner ON owner.id = p.owner_id
                ORDER BY p.updated_at DESC, p.id DESC
                LIMIT 20
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql);
             ResultSet result = statement.executeQuery()) {
            while (result.next()) {
                projects.add(new Project(
                        result.getLong("id"),
                        result.getString("name"),
                        result.getString("project_status"),
                        new Owner(
                                result.getLong("owner_id"),
                                result.getString("owner_username"),
                                result.getString("owner_nickname")
                        ),
                        result.getLong("member_count"),
                        result.getLong("task_count"),
                        timestamp(result, "created_at"),
                        timestamp(result, "updated_at")
                ));
            }
        }
        return new ProjectOverview(counts, projects);
    }

    private int bindUserFilters(PreparedStatement statement, String query, String status) throws SQLException {
        int index = 1;
        if (query != null) {
            statement.setString(index++, query);
            statement.setString(index++, query);
        }
        if (!"ALL".equals(status)) statement.setString(index++, status);
        return index;
    }

    private void revokeSessions(Connection connection, long userId, String reason) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement("""
                UPDATE auth_session
                SET revoked_at = CURRENT_TIMESTAMP(3), revoke_reason = ?
                WHERE user_id = ? AND revoked_at IS NULL
                """)) {
            statement.setString(1, reason);
            statement.setLong(2, userId);
            statement.executeUpdate();
        }
    }

    private String timestamp(ResultSet result, String column) throws SQLException {
        Timestamp value = result.getTimestamp(column);
        return value == null ? null : value.toInstant().toString();
    }

    public record AccountState(long id, String role, String status) {
    }
}
