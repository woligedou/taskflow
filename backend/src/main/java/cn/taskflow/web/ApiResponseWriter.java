package cn.taskflow.web;

import com.fasterxml.jackson.databind.ObjectMapper;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;
import java.nio.charset.StandardCharsets;

public final class ApiResponseWriter {
    private static final ObjectMapper JSON = new ObjectMapper();

    private ApiResponseWriter() {
    }

    public static void write(
            HttpServletResponse response,
            int status,
            ApiResponse<?> body
    ) throws IOException {
        response.setStatus(status);
        response.setContentType("application/json");
        response.setCharacterEncoding(StandardCharsets.UTF_8.name());
        response.setHeader("Cache-Control", "no-store");
        JSON.writeValue(response.getOutputStream(), body);
    }
}
