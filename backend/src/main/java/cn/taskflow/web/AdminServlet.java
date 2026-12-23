package cn.taskflow.web;

import cn.taskflow.model.AdminModels.PasswordReset;
import cn.taskflow.model.AdminModels.StatusChange;
import cn.taskflow.model.PublicUser;
import cn.taskflow.security.AuthenticationFilter;
import cn.taskflow.service.AdminFailure;
import cn.taskflow.service.AdminService;
import jakarta.servlet.annotation.WebServlet;
import jakarta.servlet.http.HttpServlet;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;

@WebServlet("/api/admin/*")
public final class AdminServlet extends HttpServlet {
    private final AdminService adminService = new AdminService();

    @Override
    protected void doGet(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long actorUserId = administratorId(request, response);
        if (actorUserId == null) return;
        String pathInfo = request.getPathInfo();
        try {
            if ("/users".equals(pathInfo)) {
                ApiResponseWriter.write(
                        response,
                        HttpServletResponse.SC_OK,
                        ApiResponse.success(adminService.listUsers(
                                actorUserId,
                                request.getParameter("q"),
                                request.getParameter("status"),
                                integerParameter(request, "page", 1),
                                integerParameter(request, "size", 20)
                        ))
                );
                return;
            }
            if ("/projects/overview".equals(pathInfo)) {
                ApiResponseWriter.write(
                        response,
                        HttpServletResponse.SC_OK,
                        ApiResponse.success(adminService.projectOverview(actorUserId))
                );
                return;
            }
            writeFailure(response, AdminFailure.notFound());
        } catch (AdminFailure failure) {
            writeFailure(response, failure);
        }
    }

    @Override
    protected void doPut(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long actorUserId = administratorId(request, response);
        if (actorUserId == null) return;
        String pathInfo = request.getPathInfo();
        if (pathInfo == null || !pathInfo.matches("/users/[0-9]+/status")) {
            writeFailure(response, AdminFailure.notFound());
            return;
        }
        try {
            String idText = pathInfo.substring("/users/".length(), pathInfo.length() - "/status".length());
            long userId = positiveId(idText);
            StatusRequest body = JsonRequestReader.read(request, StatusRequest.class);
            StatusChange result = adminService.setAccountStatus(
                    actorUserId,
                    userId,
                    body == null ? null : body.status()
            );
            ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(result));
        } catch (JsonRequestReader.InvalidJsonRequestException exception) {
            writeFailure(response, AdminFailure.invalidRequest());
        } catch (AdminFailure failure) {
            writeFailure(response, failure);
        }
    }

    @Override
    protected void doPost(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Long actorUserId = administratorId(request, response);
        if (actorUserId == null) return;
        String pathInfo = request.getPathInfo();
        if (pathInfo == null || !pathInfo.matches("/users/[0-9]+/reset-password")) {
            writeFailure(response, AdminFailure.notFound());
            return;
        }
        try {
            String idText = pathInfo.substring("/users/".length(), pathInfo.length() - "/reset-password".length());
            long userId = positiveId(idText);
            PasswordReset result = adminService.resetPassword(actorUserId, userId);
            ApiResponseWriter.write(response, HttpServletResponse.SC_OK, ApiResponse.success(result));
        } catch (AdminFailure failure) {
            writeFailure(response, failure);
        }
    }

    private Long administratorId(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Object currentUser = request.getAttribute(AuthenticationFilter.CURRENT_USER_ATTRIBUTE);
        if (currentUser instanceof PublicUser user && "ADMIN".equals(user.role())) return user.id();
        writeFailure(response, AdminFailure.forbidden());
        return null;
    }

    private int integerParameter(HttpServletRequest request, String name, int defaultValue) throws AdminFailure {
        String value = request.getParameter(name);
        if (value == null || value.isBlank()) return defaultValue;
        try {
            return Integer.parseInt(value);
        } catch (NumberFormatException exception) {
            throw AdminFailure.invalidRequest();
        }
    }

    private long positiveId(String value) throws AdminFailure {
        try {
            long id = Long.parseLong(value);
            if (id <= 0) throw AdminFailure.invalidRequest();
            return id;
        } catch (NumberFormatException exception) {
            throw AdminFailure.invalidRequest();
        }
    }

    private void writeFailure(HttpServletResponse response, AdminFailure failure) throws IOException {
        ApiResponseWriter.write(
                response,
                failure.status(),
                ApiResponse.failure(failure.code(), failure.publicMessage(), null)
        );
    }

    public record StatusRequest(String status) {
    }
}
