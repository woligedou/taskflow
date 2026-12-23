package cn.taskflow.web;

import cn.taskflow.model.NotificationModels.Page;
import cn.taskflow.model.NotificationModels.ReadAllResult;
import cn.taskflow.model.NotificationModels.ReadResult;
import cn.taskflow.model.NotificationModels.UnreadCount;
import cn.taskflow.model.PublicUser;
import cn.taskflow.security.AuthenticationFilter;
import cn.taskflow.service.NotificationFailure;
import cn.taskflow.service.NotificationService;
import jakarta.servlet.annotation.WebServlet;
import jakarta.servlet.http.HttpServlet;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;

@WebServlet("/api/notifications/*")
public final class NotificationServlet extends HttpServlet {
    private final NotificationService notificationService = new NotificationService();

    @Override
    protected void doGet(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long userId = currentUserId(request, response);
        if (userId == null) return;
        try {
            String path = request.getPathInfo();
            if ("/unread-count".equals(path)) {
                UnreadCount result = notificationService.unreadCount(userId);
                ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(result));
                return;
            }
            if (path != null && !path.isEmpty()) throw NotificationFailure.invalidRequest();
            int page = queryInteger(request, "page", 1);
            int size = queryInteger(request, "size", 20);
            Boolean readState = readState(request.getParameter("read"));
            Page result = notificationService.list(userId, page, size, readState);
            ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(result));
        } catch (NotificationFailure failure) {
            writeFailure(response, failure);
        }
    }

    @Override
    protected void doPut(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long userId = currentUserId(request, response);
        if (userId == null) return;
        try {
            String path = request.getPathInfo();
            if ("/read-all".equals(path)) {
                ReadAllResult result = notificationService.markAllRead(userId);
                ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(result));
                return;
            }
            if (path == null || !path.matches("/[0-9]+/read")) {
                throw NotificationFailure.invalidRequest();
            }
            long notificationId = positiveLong(path.substring(1, path.length() - "/read".length()));
            ReadResult result = notificationService.markRead(userId, notificationId);
            ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(result));
        } catch (NotificationFailure failure) {
            writeFailure(response, failure);
        }
    }

    private Long currentUserId(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Object currentUser = request.getAttribute(AuthenticationFilter.CURRENT_USER_ATTRIBUTE);
        if (currentUser instanceof PublicUser user) return user.id();
        ApiResponseWriter.write(
                response,
                HttpServletResponse.SC_UNAUTHORIZED,
                ApiResponse.failure("UNAUTHENTICATED", "A valid session is required.", null)
        );
        return null;
    }

    private int queryInteger(HttpServletRequest request, String name, int defaultValue)
            throws NotificationFailure {
        String value = request.getParameter(name);
        if (value == null) return defaultValue;
        if (!value.matches("[0-9]+")) throw NotificationFailure.invalidRequest();
        try {
            return Integer.parseInt(value);
        } catch (NumberFormatException exception) {
            throw NotificationFailure.invalidRequest();
        }
    }

    private Boolean readState(String value) throws NotificationFailure {
        if (value == null || "all".equals(value)) return null;
        if ("read".equals(value)) return true;
        if ("unread".equals(value)) return false;
        throw NotificationFailure.invalidRequest();
    }

    private long positiveLong(String value) throws NotificationFailure {
        try {
            long id = Long.parseLong(value);
            if (id <= 0) throw NotificationFailure.invalidRequest();
            return id;
        } catch (NumberFormatException exception) {
            throw NotificationFailure.invalidRequest();
        }
    }

    private void writeFailure(HttpServletResponse response, NotificationFailure failure) throws IOException {
        ApiResponseWriter.write(
                response,
                failure.status(),
                ApiResponse.failure(failure.code(), failure.publicMessage(), null)
        );
    }
}
