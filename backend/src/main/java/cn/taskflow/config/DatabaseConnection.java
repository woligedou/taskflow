package cn.taskflow.config;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;

public final class DatabaseConnection {
    private DatabaseConnection() {
    }

    public static Connection open() throws SQLException {
        String url = System.getenv("TASKFLOW_DB_URL");
        String user = System.getenv("TASKFLOW_DB_USER");
        String password = System.getenv("TASKFLOW_DB_PASSWORD");
        if (url == null || url.isBlank() || user == null || user.isBlank()) {
            throw new SQLException("Database connection is not configured.");
        }

        try {
            Class.forName("com.mysql.cj.jdbc.Driver");
        } catch (ClassNotFoundException exception) {
            throw new SQLException("Database driver is unavailable.", exception);
        }

        return DriverManager.getConnection(url, user, password == null ? "" : password);
    }
}
