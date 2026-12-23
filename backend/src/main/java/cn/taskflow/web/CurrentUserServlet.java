package cn.taskflow.web;

import cn.taskflow.model.PublicUser;
import cn.taskflow.security.AuthenticationFilter;
import jakarta.servlet.annotation.WebServlet;
import jakarta.servlet.http.HttpServlet;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;

@WebServlet("/api/users/me")
public final class CurrentUserServlet extends HttpServlet {
    @Override
    protected void doGet(HttpServletRequest request, HttpServletResponse response) throws IOException {
        Object currentUser = request.getAttribute(AuthenticationFilter.CURRENT_USER_ATTRIBUTE);
        if (!(currentUser instanceof PublicUser user)) {
            ApiResponseWriter.write(
                    response,
                    HttpServletResponse.SC_UNAUTHORIZED,
                    ApiResponse.failure("UNAUTHENTICATED", "A valid session is required.", null)
            );
            return;
        }
        ApiResponseWriter.write(
                response,
                HttpServletResponse.SC_OK,
                ApiResponse.success(new CurrentUserData(user))
        );
    }

    public record CurrentUserData(PublicUser user) {
    }
}
