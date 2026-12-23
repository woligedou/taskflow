package cn.taskflow.web;

import cn.taskflow.model.PublicUser;
import cn.taskflow.service.AuthFailure;
import cn.taskflow.service.AuthService;
import jakarta.servlet.annotation.WebServlet;
import jakarta.servlet.http.HttpServlet;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;

@WebServlet("/api/auth/register")
public final class AuthRegisterServlet extends HttpServlet {
    private final AuthService authService = new AuthService();

    @Override
    protected void doPost(HttpServletRequest request, HttpServletResponse response) throws IOException {
        try {
            RegisterRequest body = JsonRequestReader.read(request, RegisterRequest.class);
            if (body == null) {
                writeInvalidRequest(response);
                return;
            }
            PublicUser user = authService.register(body.username(), body.password(), body.nickname());
            ApiResponseWriter.write(
                    response,
                    HttpServletResponse.SC_CREATED,
                    ApiResponse.success(new RegisterData(user))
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

    public record RegisterRequest(String username, String password, String nickname) {
    }

    public record RegisterData(PublicUser user) {
    }
}
