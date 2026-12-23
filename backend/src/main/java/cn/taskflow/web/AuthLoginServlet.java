package cn.taskflow.web;

import cn.taskflow.model.PublicUser;
import cn.taskflow.service.AuthFailure;
import cn.taskflow.service.AuthService;
import jakarta.servlet.annotation.WebServlet;
import jakarta.servlet.http.HttpServlet;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;

@WebServlet("/api/auth/login")
public final class AuthLoginServlet extends HttpServlet {
    private final AuthService authService = new AuthService();

    @Override
    protected void doPost(HttpServletRequest request, HttpServletResponse response) throws IOException {
        try {
            LoginRequest body = JsonRequestReader.read(request, LoginRequest.class);
            if (body == null) {
                writeInvalidRequest(response);
                return;
            }
            if (body.rememberMe() == null) {
                body = new LoginRequest(body.username(), body.password(), false);
            }
            AuthService.LoginResult result = authService.login(
                    body.username(),
                    body.password(),
                    body.rememberMe()
            );
            ApiResponseWriter.write(
                    response,
                    HttpServletResponse.SC_OK,
                    ApiResponse.success(new LoginData(
                            result.token(),
                            "Bearer",
                            result.expiresAt(),
                            result.expiresInSeconds(),
                            result.user()
                    ))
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

    private void writeInvalidRequest(HttpServletResponse response) throws IOException {
        ApiResponseWriter.write(
                response,
                HttpServletResponse.SC_BAD_REQUEST,
                ApiResponse.failure("VALIDATION_ERROR", "Please submit a valid JSON request.", null)
        );
    }

    public record LoginRequest(String username, String password, Boolean rememberMe) {
    }

    public record LoginData(
            String token,
            String tokenType,
            String expiresAt,
            long expiresInSeconds,
            PublicUser user
    ) {
    }
}
