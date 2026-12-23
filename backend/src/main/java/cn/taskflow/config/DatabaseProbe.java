package cn.taskflow.config;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.logging.Logger;

public final class DatabaseProbe {
    private static final Logger LOGGER = Logger.getLogger(DatabaseProbe.class.getName());

    public enum State {
        UP,
        NOT_CONFIGURED,
        DOWN
    }

    private DatabaseProbe() {
    }

    public static State check() {
        String url = System.getenv("TASKFLOW_DB_URL");
        String user = System.getenv("TASKFLOW_DB_USER");
        String password = System.getenv("TASKFLOW_DB_PASSWORD");
        if (url == null || url.isBlank() || user == null || user.isBlank()) {
            return State.NOT_CONFIGURED;
        }

        try {
            Class.forName("com.mysql.cj.jdbc.Driver");
            try (Connection connection = DriverManager.getConnection(url, user, password == null ? "" : password);
                 Statement statement = connection.createStatement();
                 ResultSet result = statement.executeQuery("SELECT 1")) {
                return result.next() && result.getInt(1) == 1 ? State.UP : State.DOWN;
            }
        } catch (ClassNotFoundException exception) {
            LOGGER.warning("Database probe failed because the JDBC driver is unavailable.");
            return State.DOWN;
        } catch (SQLException exception) {
            LOGGER.warning(
                    "Database probe failed (SQLState=" + exception.getSQLState()
                            + ", vendorCode=" + exception.getErrorCode() + ")."
            );
            return State.DOWN;
        }
    }
}
