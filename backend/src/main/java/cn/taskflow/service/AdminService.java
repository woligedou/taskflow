package cn.taskflow.service;

import cn.taskflow.config.DatabaseConnection;
import cn.taskflow.dao.AdminDao;
import cn.taskflow.dao.AdminDao.AccountState;
import cn.taskflow.model.AdminModels.PasswordReset;
import cn.taskflow.model.AdminModels.ProjectOverview;
import cn.taskflow.model.AdminModels.StatusChange;
import cn.taskflow.model.AdminModels.UserPage;
import cn.taskflow.model.AdminModels.User;
import cn.taskflow.security.PasswordHasher;

import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.sql.Connection;
import java.sql.SQLException;
import java.text.Normalizer;
import java.util.Base64;
import java.util.List;
import java.util.Locale;

public final class AdminService {
    private static final SecureRandom RANDOM = new SecureRandom();
    private final AdminDao adminDao;

    public AdminService() {
        this(new AdminDao());
    }

    AdminService(AdminDao adminDao) {
        this.adminDao = adminDao;
    }

    public UserPage listUsers(long actorUserId, String query, String status, int page, int size)
            throws AdminFailure {
        if (actorUserId <= 0 || page < 1 || size < 1 || size > 100) throw AdminFailure.invalidRequest();
        String normalizedQuery = normalizeQuery(query);
        String normalizedStatus = normalizeStatus(status);
        long offset = (long) (page - 1) * size;
        try (Connection connection = DatabaseConnection.open()) {
            requireActiveAdministrator(connection, actorUserId);
            long total = adminDao.countUsers(connection, normalizedQuery, normalizedStatus);
            List<User> users = adminDao.listUsers(connection, normalizedQuery, normalizedStatus, size, offset);
            return new UserPage(page, size, total, users);
        } catch (SQLException exception) {
            throw AdminFailure.unavailable();
        }
    }

    public StatusChange setAccountStatus(long actorUserId, long userId, String requestedStatus)
            throws AdminFailure {
        if (actorUserId <= 0 || userId <= 0) throw AdminFailure.invalidRequest();
        String status = normalizeTargetStatus(requestedStatus);
        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                List<Long> activeAdministrators = adminDao.lockActiveAdministratorIds(connection);
                if (!activeAdministrators.contains(actorUserId)) throw AdminFailure.forbidden();
                AccountState account = adminDao.lockAccount(connection, userId);
                if (account == null) throw AdminFailure.notFound();

                if (account.status().equals(status)) {
                    connection.commit();
                    return new StatusChange(userId, status);
                }
                if ("DISABLED".equals(status) && "ADMIN".equals(account.role())
                        && activeAdministrators.size() <= 1) {
                    throw AdminFailure.lastActiveAdministrator();
                }

                if ("DISABLED".equals(status)) {
                    adminDao.disableAccountAndRevokeSessions(connection, userId);
                } else {
                    adminDao.enableAccount(connection, userId);
                }
                connection.commit();
                return new StatusChange(userId, status);
            } catch (AdminFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (AdminFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw AdminFailure.unavailable();
        }
    }

    public PasswordReset resetPassword(long actorUserId, long userId) throws AdminFailure {
        if (actorUserId <= 0 || userId <= 0) throw AdminFailure.invalidRequest();
        String temporaryPassword = createTemporaryPassword();
        String passwordHash = PasswordHasher.hash(temporaryPassword);
        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                List<Long> activeAdministrators = adminDao.lockActiveAdministratorIds(connection);
                if (!activeAdministrators.contains(actorUserId)) throw AdminFailure.forbidden();
                AccountState account = adminDao.lockAccount(connection, userId);
                if (account == null) throw AdminFailure.notFound();
                if (!"ACTIVE".equals(account.status())) throw AdminFailure.disabledAccount();

                adminDao.resetPasswordAndRevokeSessions(connection, userId, passwordHash);
                connection.commit();
                return new PasswordReset(userId, temporaryPassword, true);
            } catch (AdminFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (AdminFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw AdminFailure.unavailable();
        }
    }

    public ProjectOverview projectOverview(long actorUserId) throws AdminFailure {
        if (actorUserId <= 0) throw AdminFailure.invalidRequest();
        try (Connection connection = DatabaseConnection.open()) {
            requireActiveAdministrator(connection, actorUserId);
            return adminDao.projectOverview(connection);
        } catch (SQLException exception) {
            throw AdminFailure.unavailable();
        }
    }

    private void requireActiveAdministrator(Connection connection, long actorUserId)
            throws SQLException, AdminFailure {
        if (!adminDao.isActiveAdministrator(connection, actorUserId)) throw AdminFailure.forbidden();
    }

    private String normalizeQuery(String query) throws AdminFailure {
        if (query == null || query.isBlank()) return null;
        String normalized = Normalizer.normalize(query.strip(), Normalizer.Form.NFC);
        if (normalized.codePointCount(0, normalized.length()) > 64
                || normalized.codePoints().anyMatch(Character::isISOControl)) {
            throw AdminFailure.invalidRequest();
        }
        return normalized;
    }

    private String normalizeStatus(String status) throws AdminFailure {
        String normalized = status == null || status.isBlank()
                ? "ALL"
                : status.strip().toUpperCase(Locale.ROOT);
        if (!"ALL".equals(normalized) && !"ACTIVE".equals(normalized) && !"DISABLED".equals(normalized)) {
            throw AdminFailure.invalidRequest();
        }
        return normalized;
    }

    private String normalizeTargetStatus(String status) throws AdminFailure {
        if (status == null) throw AdminFailure.invalidRequest();
        String normalized = status.strip().toUpperCase(Locale.ROOT);
        if (!"ACTIVE".equals(normalized) && !"DISABLED".equals(normalized)) {
            throw AdminFailure.invalidRequest();
        }
        return normalized;
    }

    private String createTemporaryPassword() {
        byte[] randomBytes = new byte[24];
        RANDOM.nextBytes(randomBytes);
        return Base64.getUrlEncoder().withoutPadding().encodeToString(randomBytes);
    }

    private void rollback(Connection connection, Exception original) {
        try {
            connection.rollback();
        } catch (SQLException rollbackFailure) {
            original.addSuppressed(rollbackFailure);
        }
    }
}
