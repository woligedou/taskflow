package cn.taskflow.cli;

import cn.taskflow.config.DatabaseConnection;
import cn.taskflow.dao.AuthDao;
import cn.taskflow.security.PasswordHasher;

import java.nio.charset.StandardCharsets;
import java.sql.Connection;
import java.sql.SQLException;
import java.text.Normalizer;

public final class AdminBootstrap {
    private static final int CREATED = 0;
    private static final int INVALID_CONFIGURATION = 2;
    private static final int LOCK_UNAVAILABLE = 3;
    private static final int ADMIN_EXISTS = 4;
    private static final int FAILED = 5;
    private final AuthDao authDao = new AuthDao();

    private AdminBootstrap() {
    }

    public static void main(String[] args) {
        int exitCode = new AdminBootstrap().run();
        if (exitCode == CREATED) {
            System.out.println("Administrator initialized; first login must change the password.");
            return;
        }
        System.err.println("Administrator bootstrap was not completed.");
        System.exit(exitCode);
    }

    private int run() {
        String username = normalizeUsername(System.getenv("TASKFLOW_ADMIN_USERNAME"));
        String password = System.getenv("TASKFLOW_ADMIN_PASSWORD");
        if (username == null || !isValidPassword(password)) {
            return INVALID_CONFIGURATION;
        }

        String passwordHash;
        try {
            passwordHash = PasswordHasher.hash(password);
        } catch (RuntimeException exception) {
            return FAILED;
        }

        try (Connection connection = DatabaseConnection.open()) {
            if (!authDao.acquireAdminBootstrapLock(connection)) {
                return LOCK_UNAVAILABLE;
            }
            try {
                connection.setAutoCommit(false);
                if (authDao.administratorExists(connection)) {
                    connection.rollback();
                    return ADMIN_EXISTS;
                }
                authDao.createAdmin(connection, username, passwordHash, username);
                connection.commit();
                return CREATED;
            } catch (SQLException exception) {
                rollbackQuietly(connection);
                return FAILED;
            } finally {
                try {
                    authDao.releaseAdminBootstrapLock(connection);
                } catch (SQLException exception) {
                    // Closing the connection releases a MySQL named lock.
                }
            }
        } catch (SQLException exception) {
            return FAILED;
        }
    }

    private void rollbackQuietly(Connection connection) {
        try {
            connection.rollback();
        } catch (SQLException exception) {
            // The connection close remains the final rollback boundary.
        }
    }

    private String normalizeUsername(String value) {
        if (value == null) {
            return null;
        }
        String normalized = Normalizer.normalize(value.strip(), Normalizer.Form.NFC);
        int length = normalized.codePointCount(0, normalized.length());
        if (length < 1 || length > 64 || normalized.codePoints().anyMatch(
                codePoint -> Character.isWhitespace(codePoint) || Character.isISOControl(codePoint))) {
            return null;
        }
        return normalized;
    }

    private boolean isValidPassword(String value) {
        return value != null
                && value.codePointCount(0, value.length()) >= 8
                && value.getBytes(StandardCharsets.UTF_8).length <= 72
                && !value.isBlank();
    }
}
