package cn.taskflow.service;

import cn.taskflow.config.DatabaseConnection;
import cn.taskflow.dao.AuthDao;
import cn.taskflow.model.PublicUser;
import cn.taskflow.model.UserAccount;
import cn.taskflow.security.JwtTokenService;
import cn.taskflow.security.PasswordHasher;

import java.nio.charset.StandardCharsets;
import java.sql.Connection;
import java.sql.SQLException;
import java.text.Normalizer;
import java.time.Duration;
import java.util.UUID;

public final class AuthService {
    private static final Duration DEFAULT_LIFETIME = Duration.ofDays(1);
    private static final Duration REMEMBERED_LIFETIME = Duration.ofDays(7);
    private final AuthDao authDao;

    public AuthService() {
        this(new AuthDao());
    }

    AuthService(AuthDao authDao) {
        this.authDao = authDao;
    }

    public PublicUser register(String username, String password, String nickname) throws AuthFailure {
        RegistrationFields fields = validateRegistration(username, password, nickname);
        String passwordHash = PasswordHasher.hash(fields.password());
        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                long userId = authDao.createUser(
                        connection,
                        fields.username(),
                        passwordHash,
                        fields.nickname()
                );
                connection.commit();
                return new PublicUser(userId, fields.username(), fields.nickname(), "USER", false);
            } catch (SQLException exception) {
                connection.rollback();
                if (isConstraintViolation(exception)) {
                    throw AuthFailure.duplicateUsername();
                }
                throw exception;
            }
        } catch (AuthFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw AuthFailure.unavailable();
        }
    }

    public LoginResult login(String username, String password, boolean rememberMe) throws AuthFailure {
        String normalizedUsername = normalizeUsername(username);
        if (normalizedUsername == null || password == null || password.isEmpty()
                || password.getBytes(StandardCharsets.UTF_8).length > 72) {
            throw AuthFailure.invalidRequest();
        }

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                UserAccount account = authDao.findByUsernameForUpdate(connection, normalizedUsername);
                if (account == null) {
                    PasswordHasher.verifyUnknownAccount(password);
                    connection.rollback();
                    throw AuthFailure.invalidCredentials();
                }

                boolean passwordMatches = PasswordHasher.verify(password, account.passwordHash());
                if (!passwordMatches || !"ACTIVE".equals(account.status())) {
                    connection.rollback();
                    throw AuthFailure.invalidCredentials();
                }

                JwtTokenService tokenService;
                JwtTokenService.IssuedToken token;
                try {
                    tokenService = JwtTokenService.fromEnvironment();
                    token = tokenService.issue(account.id(), account.credentialVersion(), rememberMe);
                } catch (IllegalStateException | JwtTokenService.TokenException exception) {
                    connection.rollback();
                    throw AuthFailure.unavailable();
                }

                authDao.updateLastLogin(connection, account.id());
                authDao.createSession(
                        connection,
                        token.sessionId(),
                        account.id(),
                        account.credentialVersion(),
                        token.expiresAt()
                );
                connection.commit();
                Duration lifetime = rememberMe ? REMEMBERED_LIFETIME : DEFAULT_LIFETIME;
                return new LoginResult(
                        token.value(),
                        token.expiresAt().toString(),
                        lifetime.toSeconds(),
                        account.toPublicUser()
                );
            } catch (AuthFailure failure) {
                throw failure;
            } catch (SQLException exception) {
                connection.rollback();
                throw exception;
            }
        } catch (AuthFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw AuthFailure.unavailable();
        }
    }

    public void logout(long userId, UUID sessionId) throws AuthFailure {
        try (Connection connection = DatabaseConnection.open()) {
            authDao.revokeSession(connection, userId, sessionId);
        } catch (SQLException exception) {
            throw AuthFailure.unavailable();
        }
    }

    public PublicUser changePassword(long userId, String currentPassword, String newPassword)
            throws AuthFailure {
        if (currentPassword == null || currentPassword.isEmpty()
                || currentPassword.getBytes(StandardCharsets.UTF_8).length > 72
                || !isValidPassword(newPassword)) {
            throw AuthFailure.invalidRequest();
        }
        String newPasswordHash = PasswordHasher.hash(newPassword);

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                UserAccount account = authDao.findByIdForUpdate(connection, userId);
                if (account == null || !"ACTIVE".equals(account.status())
                        || !PasswordHasher.verify(currentPassword, account.passwordHash())) {
                    connection.rollback();
                    throw AuthFailure.invalidCredentials();
                }
                if (PasswordHasher.verify(newPassword, account.passwordHash())) {
                    connection.rollback();
                    throw AuthFailure.invalidRequest();
                }

                authDao.updatePasswordAndRevokeSessions(connection, userId, newPasswordHash);
                connection.commit();
                return new PublicUser(
                        account.id(),
                        account.username(),
                        account.nickname(),
                        account.role(),
                        false
                );
            } catch (AuthFailure failure) {
                throw failure;
            } catch (SQLException exception) {
                connection.rollback();
                throw exception;
            }
        } catch (AuthFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw AuthFailure.unavailable();
        }
    }

    private RegistrationFields validateRegistration(String username, String password, String nickname)
            throws AuthFailure {
        String normalizedUsername = normalizeUsername(username);
        String normalizedNickname = normalizeNickname(nickname);
        if (normalizedUsername == null || normalizedNickname == null || password == null
                || !isValidPassword(password)) {
            throw AuthFailure.invalidRequest();
        }
        return new RegistrationFields(normalizedUsername, password, normalizedNickname);
    }

    private boolean isValidPassword(String password) {
        return password != null
                && password.codePointCount(0, password.length()) >= 8
                && password.getBytes(StandardCharsets.UTF_8).length <= 72
                && !password.isBlank();
    }

    private String normalizeUsername(String value) {
        if (value == null) {
            return null;
        }
        String normalized = Normalizer.normalize(value.strip(), Normalizer.Form.NFC);
        int length = normalized.codePointCount(0, normalized.length());
        if (length < 1 || length > 64 || containsWhitespaceOrControl(normalized)) {
            return null;
        }
        return normalized;
    }

    private String normalizeNickname(String value) {
        if (value == null) {
            return null;
        }
        String normalized = Normalizer.normalize(value.strip(), Normalizer.Form.NFC);
        int length = normalized.codePointCount(0, normalized.length());
        if (length < 1 || length > 80 || containsControl(normalized)) {
            return null;
        }
        return normalized;
    }

    private boolean containsWhitespaceOrControl(String value) {
        return value.codePoints().anyMatch(codePoint ->
                Character.isWhitespace(codePoint) || Character.isISOControl(codePoint));
    }

    private boolean containsControl(String value) {
        return value.codePoints().anyMatch(Character::isISOControl);
    }

    private boolean isConstraintViolation(SQLException exception) {
        for (SQLException current = exception; current != null; current = current.getNextException()) {
            if (current.getSQLState() != null && current.getSQLState().startsWith("23")) {
                return true;
            }
        }
        return false;
    }

    private record RegistrationFields(String username, String password, String nickname) {
    }

    public record LoginResult(String token, String expiresAt, long expiresInSeconds, PublicUser user) {
    }
}
