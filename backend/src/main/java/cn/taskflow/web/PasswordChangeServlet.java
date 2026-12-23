package cn.taskflow.web;

import cn.taskflow.model.PublicUser;
import cn.taskflow.security.AuthenticationFilter;
import cn.taskflow.service.AuthFailure;
import cn.taskflow.service.AuthService;
import jakarta.servlet.annotation.WebServlet;
import jakarta.servlet.http.HttpServlet;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;

@WebServlet("/api/users/me/password")
public final class PasswordChangeServlet extends HttpServlet {
    private final AuthService authService = new AuthService();

    @Override
    protected void doPut(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Object currentUser = request.getAttribute(AuthenticationFilter.CURRENT_USER_ATTRIBUTE);
        if (!(currentUser instanceof PublicUser user)) {
            writeUnauthenticated(response);
            return;
        }

        try {
            PasswordChangeRequest body = JsonRequestReader.read(request, PasswordChangeRequest.class);
            if (body == null) {
                writeInvalidRequest(response);
                return;
            }
            PublicUser updatedUser = authService.changePassword(
                    user.id(),
                    body.currentPassword(),
                    body.newPassword()
            );
            ApiResponseWriter.write(
                    response,
                    HttpServletResponse.SC_OK,
                    ApiResponse.success(new PasswordChangeData(updatedUser))
            );
        } catch (JsonRequestReader.InvalidJsonRequestException exception) {
            writeInvalidRequest(response);
        } catch (AuthFailure failure) {
            ApiResponseWriter.write(
                    response,
                    failure.status(),
                    ApiResponse.failure(failure.code(), failure.publicMessage(), null)
            );
        }
    }

    private void writeUnauthenticated(HttpServletResponse response) throws IOException {
        ApiResponseWriter.write(
                response,
                HttpServletResponse.SC_UNAUTHORIZED,
                ApiResponse.failure("UNAUTHENTICATED", "A valid session is required.", null)
        );
    }

    private void writeInvalidRequest(HttpServletResponse response) throws IOException {
        ApiResponseWriter.write(
                response,
                HttpServletResponse.SC_BAD_REQUEST,
                ApiResponse.failure("VALIDATION_ERROR", "Please submit a valid JSON request.", null)
        );
    }

    public record PasswordChangeRequest(String currentPassword, String newPassword) {
    }

    public record PasswordChangeData(PublicUser user) {
    }
}
