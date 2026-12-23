package cn.taskflow.dao;

import cn.taskflow.model.PublicUser;
import cn.taskflow.model.UserAccount;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.UUID;

public final class AuthDao {
    public UserAccount findByUsernameForUpdate(Connection connection, String username) throws SQLException {
        String sql = """
                SELECT id, username, password_hash, nickname, system_role, account_status,
                       credential_version, must_change_password
                FROM app_user
                WHERE username = ?
                FOR UPDATE
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, username);
            try (ResultSet result = statement.executeQuery()) {
                return result.next() ? readAccount(result) : null;
            }
        }
    }

    public UserAccount findByIdForUpdate(Connection connection, long userId) throws SQLException {
        String sql = """
                SELECT id, username, password_hash, nickname, system_role, account_status,
                       credential_version, must_change_password
                FROM app_user
                WHERE id = ?
                FOR UPDATE
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next() ? readAccount(result) : null;
            }
        }
    }

    public long createUser(Connection connection, String username, String passwordHash, String nickname)
            throws SQLException {
        String sql = "INSERT INTO app_user (username, password_hash, nickname) VALUES (?, ?, ?)";
        try (PreparedStatement statement = connection.prepareStatement(sql, Statement.RETURN_GENERATED_KEYS)) {
            statement.setString(1, username);
            statement.setString(2, passwordHash);
            statement.setString(3, nickname);
            statement.executeUpdate();
            try (ResultSet keys = statement.getGeneratedKeys()) {
                if (!keys.next()) {
                    throw new SQLException("User insert did not return an ID.");
                }
                return keys.getLong(1);
            }
        }
    }

    public long createAdmin(Connection connection, String username, String passwordHash, String nickname)
            throws SQLException {
        String sql = """
                INSERT INTO app_user (username, password_hash, nickname, system_role, must_change_password)
                VALUES (?, ?, ?, 'ADMIN', 1)
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql, Statement.RETURN_GENERATED_KEYS)) {
            statement.setString(1, username);
            statement.setString(2, passwordHash);
            statement.setString(3, nickname);
            statement.executeUpdate();
            try (ResultSet keys = statement.getGeneratedKeys()) {
                if (!keys.next()) {
                    throw new SQLException("Administrator insert did not return an ID.");
                }
                return keys.getLong(1);
            }
        }
    }

    public boolean administratorExists(Connection connection) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement(
                "SELECT 1 FROM app_user WHERE system_role = 'ADMIN' LIMIT 1");
             ResultSet result = statement.executeQuery()) {
            return result.next();
        }
    }

    public boolean acquireAdminBootstrapLock(Connection connection) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement("SELECT GET_LOCK(?, 0)")) {
            statement.setString(1, "taskflow.admin.bootstrap");
            try (ResultSet result = statement.executeQuery()) {
                return result.next() && result.getInt(1) == 1 && !result.wasNull();
            }
        }
    }

    public void releaseAdminBootstrapLock(Connection connection) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement("SELECT RELEASE_LOCK(?)")) {
            statement.setString(1, "taskflow.admin.bootstrap");
            try (ResultSet result = statement.executeQuery()) {
                if (result.next()) {
                    result.getObject(1);
                }
            }
        }
    }

    public void revokeSession(Connection connection, long userId, UUID sessionId) throws SQLException {
        String sql = """
                UPDATE auth_session
                SET revoked_at = CURRENT_TIMESTAMP(3), revoke_reason = 'LOGOUT'
                WHERE user_id = ? AND session_id = ? AND revoked_at IS NULL
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            statement.setString(2, sessionId.toString());
            statement.executeUpdate();
        }
    }

    public void updatePasswordAndRevokeSessions(
            Connection connection,
            long userId,
            String passwordHash
    ) throws SQLException {
        String updateUser = """
                UPDATE app_user
                SET password_hash = ?, credential_version = credential_version + 1,
                    must_change_password = 0
                WHERE id = ? AND account_status = 'ACTIVE'
                """;
        try (PreparedStatement statement = connection.prepareStatement(updateUser)) {
            statement.setString(1, passwordHash);
            statement.setLong(2, userId);
            if (statement.executeUpdate() != 1) {
                throw new SQLException("Active user was not updated.");
            }
        }

        String revokeSessions = """
                UPDATE auth_session
                SET revoked_at = CURRENT_TIMESTAMP(3), revoke_reason = 'PASSWORD_CHANGED'
                WHERE user_id = ? AND revoked_at IS NULL
                """;
        try (PreparedStatement statement = connection.prepareStatement(revokeSessions)) {
            statement.setLong(1, userId);
            statement.executeUpdate();
        }
    }

    public void updateLastLogin(Connection connection, long userId) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement(
                "UPDATE app_user SET last_login_at = CURRENT_TIMESTAMP(3) WHERE id = ?")) {
            statement.setLong(1, userId);
            statement.executeUpdate();
        }
    }

    public void createSession(
            Connection connection,
            UUID sessionId,
            long userId,
            long credentialVersion,
            Instant expiresAt
    ) throws SQLException {
        String sql = """
                INSERT INTO auth_session (session_id, user_id, credential_version, expires_at)
                VALUES (?, ?, ?, ?)
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, sessionId.toString());
            statement.setLong(2, userId);
            statement.setLong(3, credentialVersion);
            statement.setTimestamp(4, Timestamp.from(expiresAt));
            statement.executeUpdate();
        }
    }

    public PublicUser findAuthenticatedUser(
            Connection connection,
            long userId,
            UUID sessionId,
            long credentialVersion
    ) throws SQLException {
        String sql = """
                SELECT u.id, u.username, u.nickname, u.system_role, u.must_change_password
                FROM app_user u
                JOIN auth_session s ON s.user_id = u.id
                WHERE u.id = ?
                  AND s.session_id = ?
                  AND s.credential_version = ?
                  AND u.credential_version = ?
                  AND u.account_status = 'ACTIVE'
                  AND s.revoked_at IS NULL
                  AND s.expires_at > CURRENT_TIMESTAMP(3)
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            statement.setString(2, sessionId.toString());
            statement.setLong(3, credentialVersion);
            statement.setLong(4, credentialVersion);
            try (ResultSet result = statement.executeQuery()) {
                if (!result.next()) {
                    return null;
                }
                return new PublicUser(
                        result.getLong("id"),
                        result.getString("username"),
                        result.getString("nickname"),
                        result.getString("system_role"),
                        result.getBoolean("must_change_password")
                );
            }
        }
    }

    private UserAccount readAccount(ResultSet result) throws SQLException {
        return new UserAccount(
                result.getLong("id"),
                result.getString("username"),
                result.getString("password_hash"),
                result.getString("nickname"),
                result.getString("system_role"),
                result.getString("account_status"),
                result.getLong("credential_version"),
                result.getBoolean("must_change_password")
        );
    }
}
