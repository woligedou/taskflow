package cn.taskflow.web;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.ObjectMapper;
import jakarta.servlet.http.HttpServletRequest;

import java.io.IOException;
import java.nio.charset.StandardCharsets;

public final class JsonRequestReader {
    private static final int MAX_BODY_BYTES = 8192;
    private static final ObjectMapper JSON = new ObjectMapper();

    private JsonRequestReader() {
    }

    public static <T> T read(HttpServletRequest request, Class<T> type)
            throws IOException, InvalidJsonRequestException {
        String contentType = request.getContentType();
        if (contentType == null || !contentType.split(";", 2)[0].trim().equalsIgnoreCase("application/json")
                || request.getContentLengthLong() > MAX_BODY_BYTES) {
            throw new InvalidJsonRequestException();
        }

        byte[] body = request.getInputStream().readNBytes(MAX_BODY_BYTES + 1);
        if (body.length == 0 || body.length > MAX_BODY_BYTES) {
            throw new InvalidJsonRequestException();
        }
        try {
            return JSON.readValue(new String(body, StandardCharsets.UTF_8), type);
        } catch (JsonProcessingException exception) {
            throw new InvalidJsonRequestException();
        }
    }

    public static final class InvalidJsonRequestException extends Exception {
        public InvalidJsonRequestException() {
            super("Invalid JSON request.");
        }
    }
}
