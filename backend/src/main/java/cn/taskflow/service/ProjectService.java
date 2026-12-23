package cn.taskflow.service;

import cn.taskflow.config.DatabaseConnection;
import cn.taskflow.dao.ProjectDao;
import cn.taskflow.model.ProjectModels.Detail;
import cn.taskflow.model.ProjectModels.MembershipChange;
import cn.taskflow.model.ProjectModels.Member;
import cn.taskflow.model.ProjectModels.Page;
import cn.taskflow.model.ProjectModels.Summary;
import cn.taskflow.model.ProjectModels.OwnerAccess;
import cn.taskflow.model.ProjectModels.UserSummary;

import java.sql.Connection;
import java.sql.SQLException;
import java.text.Normalizer;
import java.util.List;
import java.util.Locale;

public final class ProjectService {
    private static final String DEFAULT_COLOR = "#4F7CAC";
    private static final int MAX_PROJECT_NAME_CODE_POINTS = 30;
    private static final int MAX_DESCRIPTION_CODE_POINTS = 2000;
    private final ProjectDao projectDao;

    public ProjectService() {
        this(new ProjectDao());
    }

    ProjectService(ProjectDao projectDao) {
        this.projectDao = projectDao;
    }

    public Page listProjects(long userId, String status, int page, int size) throws ProjectFailure {
        if (userId <= 0 || page < 1 || size < 1 || size > 100) throw ProjectFailure.invalidRequest();
        String normalizedStatus = normalizeStatus(status);
        long offset = (long) (page - 1) * size;
        try (Connection connection = DatabaseConnection.open()) {
            long total = projectDao.countVisibleProjects(connection, userId, normalizedStatus);
            List<Summary> items = projectDao.listVisibleProjects(
                    connection,
                    userId,
                    normalizedStatus,
                    size,
                    offset
            );
            return new Page(page, size, total, items);
        } catch (SQLException exception) {
            throw ProjectFailure.unavailable();
        }
    }

    public Detail getProject(long userId, long projectId) throws ProjectFailure {
        if (userId <= 0 || projectId <= 0) throw ProjectFailure.invalidRequest();
        try (Connection connection = DatabaseConnection.open()) {
            Detail project = projectDao.findVisibleProject(connection, userId, projectId);
            if (project == null) throw ProjectFailure.notFound();
            return project;
        } catch (ProjectFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw ProjectFailure.unavailable();
        }
    }

    public Detail createProject(long ownerId, CreateRequest request) throws ProjectFailure {
        if (ownerId <= 0 || request == null) throw ProjectFailure.invalidRequest();
        ProjectFields fields = normalizeFields(request);

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                long projectId = projectDao.createProject(
                        connection,
                        fields.name(),
                        fields.description(),
                        fields.color(),
                        ownerId
                );
                projectDao.addOwnerMembership(connection, projectId, ownerId);
                Detail created = projectDao.findVisibleProject(connection, ownerId, projectId);
                if (created == null) throw new SQLException("New project was not visible to its owner.");
                connection.commit();
                return created;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (SQLException exception) {
            throw ProjectFailure.unavailable();
        }
    }

    public Detail updateProject(long userId, long projectId, CreateRequest request) throws ProjectFailure {
        if (userId <= 0 || projectId <= 0 || request == null) throw ProjectFailure.invalidRequest();
        ProjectFields fields = normalizeFields(request);

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                OwnerAccess access = requireOwner(connection, userId, projectId);
                if (!"ACTIVE".equals(access.status())) throw ProjectFailure.readOnly();
                projectDao.updateProject(
                        connection,
                        projectId,
                        fields.name(),
                        fields.description(),
                        fields.color()
                );
                Detail updated = projectDao.findVisibleProject(connection, userId, projectId);
                if (updated == null) throw new SQLException("Updated project was not visible to its owner.");
                connection.commit();
                return updated;
            } catch (ProjectFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (ProjectFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw ProjectFailure.unavailable();
        }
    }

    public Detail setProjectStatus(long userId, long projectId, String status) throws ProjectFailure {
        if (userId <= 0 || projectId <= 0) throw ProjectFailure.invalidRequest();
        if (!"ACTIVE".equals(status) && !"ARCHIVED".equals(status)) throw ProjectFailure.invalidRequest();

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                OwnerAccess access = requireOwner(connection, userId, projectId);
                if (!"ACTIVE".equals(access.status()) && !"ARCHIVED".equals(access.status())) {
                    throw ProjectFailure.notFound();
                }
                if (!access.status().equals(status)) {
                    projectDao.setProjectStatus(connection, projectId, status);
                }
                Detail updated = projectDao.findVisibleProject(connection, userId, projectId);
                if (updated == null) throw new SQLException("Changed project was not visible to its owner.");
                connection.commit();
                return updated;
            } catch (ProjectFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (ProjectFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw ProjectFailure.unavailable();
        }
    }

    public void deleteProject(long userId, long projectId, String confirmationName) throws ProjectFailure {
        if (userId <= 0 || projectId <= 0) throw ProjectFailure.invalidRequest();
        String confirmation = normalize(confirmationName);
        if (confirmation == null || confirmation.isEmpty()) throw ProjectFailure.invalidRequest();

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                OwnerAccess access = requireOwner(connection, userId, projectId);
                if (!access.name().equals(confirmation)) throw ProjectFailure.invalidRequest();
                projectDao.softDeleteProject(connection, projectId);
                connection.commit();
            } catch (ProjectFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (ProjectFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw ProjectFailure.unavailable();
        }
    }

    public List<UserSummary> searchMembers(long userId, long projectId, String query) throws ProjectFailure {
        if (userId <= 0 || projectId <= 0) throw ProjectFailure.invalidRequest();
        String normalizedQuery = normalize(query);
        if (normalizedQuery == null || normalizedQuery.isEmpty()
                || normalizedQuery.codePointCount(0, normalizedQuery.length()) > 64
                || containsControlCharacters(normalizedQuery, false)) {
            throw ProjectFailure.invalidRequest();
        }

        try (Connection connection = DatabaseConnection.open()) {
            OwnerAccess access = projectDao.lockProjectAccess(connection, userId, projectId);
            if (access == null || !"ACTIVE".equals(access.status())) throw ProjectFailure.notFound();
            return projectDao.searchProjectUsers(connection, userId, projectId, normalizedQuery);
        } catch (ProjectFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw ProjectFailure.unavailable();
        }
    }

    public Member addMember(long userId, long projectId, String username) throws ProjectFailure {
        if (userId <= 0 || projectId <= 0) throw ProjectFailure.invalidRequest();
        String normalizedUsername = normalize(username);
        if (normalizedUsername == null || normalizedUsername.isEmpty()
                || normalizedUsername.codePointCount(0, normalizedUsername.length()) > 64
                || containsControlCharacters(normalizedUsername, false)
                || normalizedUsername.codePoints().anyMatch(Character::isWhitespace)) {
            throw ProjectFailure.invalidRequest();
        }

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                OwnerAccess access = requireOwner(connection, userId, projectId);
                if (!"ACTIVE".equals(access.status())) throw ProjectFailure.notFound();
                UserSummary account = projectDao.findActiveUserForUpdate(connection, normalizedUsername);
                if (account == null) throw ProjectFailure.notFound();
                try {
                    projectDao.addProjectMember(connection, projectId, account.id());
                } catch (SQLException exception) {
                    if (isConstraintViolation(exception)) throw ProjectFailure.duplicateMember();
                    throw exception;
                }
                Member member = projectDao.findMember(connection, projectId, account.id());
                if (member == null) throw new SQLException("Added member was not available to the project owner.");
                connection.commit();
                return member;
            } catch (ProjectFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (ProjectFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw ProjectFailure.unavailable();
        }
    }

    public MembershipChange removeMember(long userId, long projectId, long targetUserId) throws ProjectFailure {
        if (userId <= 0 || projectId <= 0 || targetUserId <= 0) throw ProjectFailure.invalidRequest();

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                OwnerAccess access = requireOwner(connection, userId, projectId);
                if ("ARCHIVED".equals(access.status())) throw ProjectFailure.readOnly();
                if (!"ACTIVE".equals(access.status())) throw ProjectFailure.notFound();

                String targetRole = projectDao.lockProjectMemberRole(connection, projectId, targetUserId);
                if (targetRole == null) throw ProjectFailure.notFound();
                if ("OWNER".equals(targetRole)) throw ProjectFailure.ownerTransferRequired();
                if (!"MEMBER".equals(targetRole)) throw ProjectFailure.notFound();

                projectDao.removeMemberAssignees(connection, projectId, targetUserId);
                projectDao.deleteProjectMember(connection, projectId, targetUserId);
                connection.commit();
                return new MembershipChange(projectId, targetUserId);
            } catch (ProjectFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (ProjectFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw ProjectFailure.unavailable();
        }
    }

    public MembershipChange leaveProject(long userId, long projectId) throws ProjectFailure {
        if (userId <= 0 || projectId <= 0) throw ProjectFailure.invalidRequest();

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                OwnerAccess access = projectDao.lockProjectAccess(connection, userId, projectId);
                if (access == null) throw ProjectFailure.notFound();
                if ("ARCHIVED".equals(access.status())) throw ProjectFailure.readOnly();
                if (!"ACTIVE".equals(access.status())) throw ProjectFailure.notFound();
                if ("OWNER".equals(access.projectRole())) throw ProjectFailure.ownerTransferRequired();
                if (!"MEMBER".equals(access.projectRole())) throw ProjectFailure.notFound();

                projectDao.removeMemberAssignees(connection, projectId, userId);
                projectDao.deleteProjectMember(connection, projectId, userId);
                connection.commit();
                return new MembershipChange(projectId, userId);
            } catch (ProjectFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (ProjectFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw ProjectFailure.unavailable();
        }
    }

    public Detail transferOwnership(long userId, long projectId, long targetUserId) throws ProjectFailure {
        if (userId <= 0 || projectId <= 0 || targetUserId <= 0) throw ProjectFailure.invalidRequest();

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                OwnerAccess access = requireOwner(connection, userId, projectId);
                if ("ARCHIVED".equals(access.status())) throw ProjectFailure.readOnly();
                if (!"ACTIVE".equals(access.status())) throw ProjectFailure.notFound();

                String targetRole = projectDao.lockActiveProjectMemberRole(connection, projectId, targetUserId);
                if (!"MEMBER".equals(targetRole)) throw ProjectFailure.notFound();

                projectDao.transferProjectOwner(connection, projectId, userId, targetUserId);
                Detail transferred = projectDao.findVisibleProject(connection, targetUserId, projectId);
                if (transferred == null) throw new SQLException("Transferred project was not visible to its new owner.");
                connection.commit();
                return transferred;
            } catch (ProjectFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (ProjectFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw ProjectFailure.unavailable();
        }
    }

    private OwnerAccess requireOwner(Connection connection, long userId, long projectId)
            throws SQLException, ProjectFailure {
        OwnerAccess access = projectDao.lockProjectAccess(connection, userId, projectId);
        if (access == null || !"OWNER".equals(access.projectRole())) throw ProjectFailure.notFound();
        return access;
    }

    private ProjectFields normalizeFields(CreateRequest request) throws ProjectFailure {
        String name = normalize(request.name());
        if (name == null || name.isEmpty()
                || name.codePointCount(0, name.length()) > MAX_PROJECT_NAME_CODE_POINTS
                || containsControlCharacters(name, false)) {
            throw ProjectFailure.invalidRequest();
        }

        String description = normalize(request.description());
        if (description == null) description = "";
        if (description.codePointCount(0, description.length()) > MAX_DESCRIPTION_CODE_POINTS
                || containsControlCharacters(description, true)) {
            throw ProjectFailure.invalidRequest();
        }

        String color = request.color() == null || request.color().isBlank()
                ? DEFAULT_COLOR
                : request.color().strip().toUpperCase(Locale.ROOT);
        if (!color.matches("#[0-9A-F]{6}")) throw ProjectFailure.invalidRequest();
        return new ProjectFields(name, description, color);
    }

    private String normalize(String value) {
        return value == null ? null : Normalizer.normalize(value.strip(), Normalizer.Form.NFC);
    }

    private boolean containsControlCharacters(String value, boolean allowLineBreaks) {
        return value.codePoints().anyMatch(codePoint ->
                Character.isISOControl(codePoint)
                        && !(allowLineBreaks && (codePoint == '\n' || codePoint == '\r' || codePoint == '\t')));
    }

    private String normalizeStatus(String status) throws ProjectFailure {
        String normalized = status == null || status.isBlank()
                ? "ACTIVE"
                : status.strip().toUpperCase(Locale.ROOT);
        if (!"ACTIVE".equals(normalized) && !"ARCHIVED".equals(normalized)) {
            throw ProjectFailure.invalidRequest();
        }
        return normalized;
    }

    private void rollback(Connection connection, Exception original) {
        try {
            connection.rollback();
        } catch (SQLException rollbackFailure) {
            original.addSuppressed(rollbackFailure);
        }
    }

    private boolean isConstraintViolation(SQLException exception) {
        for (SQLException current = exception; current != null; current = current.getNextException()) {
            String state = current.getSQLState();
            if (state != null && state.startsWith("23")) return true;
        }
        return false;
    }

    public record CreateRequest(String name, String description, String color) {
    }

    private record ProjectFields(String name, String description, String color) {
    }
}
