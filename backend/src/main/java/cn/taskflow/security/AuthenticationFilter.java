package cn.taskflow.security;

import cn.taskflow.config.DatabaseConnection;
import cn.taskflow.dao.AuthDao;
import cn.taskflow.model.PublicUser;
import cn.taskflow.web.ApiResponse;
import cn.taskflow.web.ApiResponseWriter;
import jakarta.servlet.Filter;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.ServletRequest;
import jakarta.servlet.ServletResponse;
import jakarta.servlet.annotation.WebFilter;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

import java.io.IOException;
import java.sql.Connection;
import java.sql.SQLException;

@WebFilter(urlPatterns = "/api/*")
public final class AuthenticationFilter implements Filter {
    public static final String CURRENT_USER_ATTRIBUTE = AuthenticationFilter.class.getName() + ".currentUser";
    public static final String CURRENT_SESSION_ID_ATTRIBUTE =
            AuthenticationFilter.class.getName() + ".currentSessionId";
    private final AuthDao authDao = new AuthDao();

    @Override
    public void doFilter(
            ServletRequest request,
            ServletResponse response,
            FilterChain chain
    ) throws IOException, ServletException {
        HttpServletRequest httpRequest = (HttpServletRequest) request;
        HttpServletResponse httpResponse = (HttpServletResponse) response;
        String path = httpRequest.getServletPath();
        if ("/api/health".equals(path)
                || "/api/auth/register".equals(path)
                || "/api/auth/login".equals(path)) {
            chain.doFilter(request, response);
            return;
        }

        String authorization = httpRequest.getHeader("Authorization");
        if (authorization == null || !authorization.startsWith("Bearer ")) {
            writeUnauthorized(httpResponse);
            return;
        }

        String tokenValue = authorization.substring("Bearer ".length()).trim();
        if (tokenValue.isEmpty() || tokenValue.contains(" ")) {
            writeUnauthorized(httpResponse);
            return;
        }

        JwtTokenService.TokenClaims claims;
        try {
            claims = JwtTokenService.fromEnvironment().verify(tokenValue);
        } catch (JwtTokenService.TokenException exception) {
            writeUnauthorized(httpResponse);
            return;
        } catch (IllegalStateException exception) {
            writeUnavailable(httpResponse);
            return;
        }

        try (Connection connection = DatabaseConnection.open()) {
            PublicUser user = authDao.findAuthenticatedUser(
                    connection,
                    claims.userId(),
                    claims.sessionId(),
                    claims.credentialVersion()
            );
            if (user == null) {
                writeUnauthorized(httpResponse);
                return;
            }
            httpRequest.setAttribute(CURRENT_USER_ATTRIBUTE, user);
            httpRequest.setAttribute(CURRENT_SESSION_ID_ATTRIBUTE, claims.sessionId());
            if (user.mustChangePassword() && !isAllowedDuringForcedPasswordChange(httpRequest)) {
                writeMustChangePassword(httpResponse);
                return;
            }
        } catch (SQLException exception) {
            writeUnavailable(httpResponse);
            return;
        }

        chain.doFilter(request, response);
    }

    private boolean isAllowedDuringForcedPasswordChange(HttpServletRequest request) {
        return ("GET".equals(request.getMethod()) && "/api/users/me".equals(request.getServletPath()))
                || ("PUT".equals(request.getMethod())
                && "/api/users/me/password".equals(request.getServletPath()));
    }

    private void writeUnauthorized(HttpServletResponse response) throws IOException {
        ApiResponseWriter.write(
                response,
                HttpServletResponse.SC_UNAUTHORIZED,
                ApiResponse.failure("UNAUTHENTICATED", "A valid session is required.", null)
        );
    }

    private void writeUnavailable(HttpServletResponse response) throws IOException {
        ApiResponseWriter.write(
                response,
                HttpServletResponse.SC_SERVICE_UNAVAILABLE,
                ApiResponse.failure("AUTH_UNAVAILABLE", "Authentication is temporarily unavailable.", null)
        );
    }

    private void writeMustChangePassword(HttpServletResponse response) throws IOException {
        ApiResponseWriter.write(
                response,
                HttpServletResponse.SC_FORBIDDEN,
                ApiResponse.failure("MUST_CHANGE_PASSWORD", "Change the initial password to continue.", null)
        );
    }
}
