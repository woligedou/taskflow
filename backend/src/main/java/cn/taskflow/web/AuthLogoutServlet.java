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
import java.util.UUID;

@WebServlet("/api/auth/logout")
public final class AuthLogoutServlet extends HttpServlet {
    private final AuthService authService = new AuthService();

    @Override
    protected void doPost(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Object currentUser = request.getAttribute(AuthenticationFilter.CURRENT_USER_ATTRIBUTE);
        Object sessionId = request.getAttribute(AuthenticationFilter.CURRENT_SESSION_ID_ATTRIBUTE);
        if (!(currentUser instanceof PublicUser user) || !(sessionId instanceof UUID currentSessionId)) {
            ApiResponseWriter.write(
                    response,
                    HttpServletResponse.SC_UNAUTHORIZED,
                    ApiResponse.failure("UNAUTHENTICATED", "A valid session is required.", null)
            );
            return;
        }

        try {
            authService.logout(user.id(), currentSessionId);
            ApiResponseWriter.write(
                    response,
                    HttpServletResponse.SC_OK,
                    ApiResponse.success(new LogoutData(true))
            );
        } catch (AuthFailure failure) {
            ApiResponseWriter.write(
                    response,
                    failure.status(),
                    ApiResponse.failure(failure.code(), failure.publicMessage(), null)
            );
        }
    }

    public record LogoutData(boolean loggedOut) {
    }
}
