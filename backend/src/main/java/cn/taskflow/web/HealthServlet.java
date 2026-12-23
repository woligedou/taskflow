package cn.taskflow.web;

import cn.taskflow.config.DatabaseProbe;
import cn.taskflow.config.DatabaseProbe.State;
import jakarta.servlet.annotation.WebServlet;
import jakarta.servlet.http.HttpServlet;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;

@WebServlet("/api/health")
public final class HealthServlet extends HttpServlet {
    @Override
    protected void doGet(HttpServletRequest request, HttpServletResponse response) throws IOException {
        State database = DatabaseProbe.check();
        boolean healthy = database == State.UP;
        HealthData data = new HealthData("UP", database.name());

        ApiResponse<HealthData> body = healthy
                ? ApiResponse.success(data)
                : ApiResponse.failure(
                        database == State.NOT_CONFIGURED
                                ? "DATABASE_NOT_CONFIGURED"
                                : "DATABASE_UNAVAILABLE",
                        database == State.NOT_CONFIGURED
                                ? "Database connection is not configured."
                                : "Database is unavailable.",
                        data
                );
        ApiResponseWriter.write(
                response,
                healthy ? HttpServletResponse.SC_OK : HttpServletResponse.SC_SERVICE_UNAVAILABLE,
                body
        );
    }

    private record HealthData(String application, String database) {
    }
}
