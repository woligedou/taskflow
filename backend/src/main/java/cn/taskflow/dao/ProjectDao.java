package cn.taskflow.dao;

import cn.taskflow.model.ProjectModels.Detail;
import cn.taskflow.model.ProjectModels.Member;
import cn.taskflow.model.ProjectModels.OwnerAccess;
import cn.taskflow.model.ProjectModels.Owner;
import cn.taskflow.model.ProjectModels.Summary;
import cn.taskflow.model.ProjectModels.UserSummary;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.sql.Timestamp;
import java.util.ArrayList;
import java.util.List;

public final class ProjectDao {
    private static final String PROJECT_SUMMARY_SELECT = """
            SELECT p.id, p.name, p.description, p.color, p.project_status,
                   owner.id AS owner_id, owner.username AS owner_username, owner.nickname AS owner_nickname,
                   (SELECT COUNT(*) FROM project_member count_member WHERE count_member.project_id = p.id)
                       AS member_count,
                   p.created_at, p.updated_at
            FROM project p
            JOIN project_member viewer
              ON viewer.project_id = p.id AND viewer.user_id = ?
            JOIN app_user owner ON owner.id = p.owner_id
            """;

    public long countVisibleProjects(Connection connection, long userId, String status) throws SQLException {
        String sql = """
                SELECT COUNT(*)
                FROM project p
                JOIN project_member viewer
                  ON viewer.project_id = p.id AND viewer.user_id = ?
                WHERE p.project_status = ?
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            statement.setString(2, status);
            try (ResultSet result = statement.executeQuery()) {
                result.next();
                return result.getLong(1);
            }
        }
    }

    public List<Summary> listVisibleProjects(
            Connection connection,
            long userId,
            String status,
            int size,
            long offset
    ) throws SQLException {
        String sql = PROJECT_SUMMARY_SELECT + """
                WHERE p.project_status = ?
                ORDER BY p.updated_at DESC, p.id DESC
                LIMIT ? OFFSET ?
                """;
        List<Summary> projects = new ArrayList<>();
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            statement.setString(2, status);
            statement.setInt(3, size);
            statement.setLong(4, offset);
            try (ResultSet result = statement.executeQuery()) {
                while (result.next()) projects.add(readSummary(result));
            }
        }
        return projects;
    }

    public Detail findVisibleProject(Connection connection, long userId, long projectId) throws SQLException {
        String sql = PROJECT_SUMMARY_SELECT + """
                WHERE p.id = ? AND p.project_status <> 'DELETED'
                LIMIT 1
                """;
        Summary project;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            statement.setLong(2, projectId);
            try (ResultSet result = statement.executeQuery()) {
                if (!result.next()) return null;
                project = readSummary(result);
            }
        }
        return new Detail(project, listMembers(connection, projectId));
    }

    public long createProject(
            Connection connection,
            String name,
            String description,
            String color,
            long ownerId
    ) throws SQLException {
        String sql = """
                INSERT INTO project (name, description, color, owner_id)
                VALUES (?, ?, ?, ?)
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql, Statement.RETURN_GENERATED_KEYS)) {
            statement.setString(1, name);
            statement.setString(2, description);
            statement.setString(3, color);
            statement.setLong(4, ownerId);
            statement.executeUpdate();
            try (ResultSet keys = statement.getGeneratedKeys()) {
                if (!keys.next()) throw new SQLException("Project insert did not return an ID.");
                return keys.getLong(1);
            }
        }
    }

    public void addOwnerMembership(Connection connection, long projectId, long ownerId) throws SQLException {
        String sql = """
                INSERT INTO project_member (project_id, user_id, project_role)
                VALUES (?, ?, 'OWNER')
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            statement.setLong(2, ownerId);
            statement.executeUpdate();
        }
    }

    public OwnerAccess lockProjectAccess(Connection connection, long userId, long projectId) throws SQLException {
        String sql = """
                SELECT p.id, p.name, p.project_status, pm.project_role
                FROM project p
                JOIN project_member pm ON pm.project_id = p.id AND pm.user_id = ?
                WHERE p.id = ? AND p.project_status <> 'DELETED'
                FOR UPDATE
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, userId);
            statement.setLong(2, projectId);
            try (ResultSet result = statement.executeQuery()) {
                if (!result.next()) return null;
                return new OwnerAccess(
                        result.getLong("id"),
                        result.getString("name"),
                        result.getString("project_status"),
                        result.getString("project_role")
                );
            }
        }
    }

    public void updateProject(
            Connection connection,
            long projectId,
            String name,
            String description,
            String color
    ) throws SQLException {
        String sql = """
                UPDATE project
                SET name = ?, description = ?, color = ?
                WHERE id = ? AND project_status = 'ACTIVE'
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, name);
            statement.setString(2, description);
            statement.setString(3, color);
            statement.setLong(4, projectId);
            if (statement.executeUpdate() != 1) {
                throw new SQLException("Active project was not updated.");
            }
        }
    }

    public void setProjectStatus(Connection connection, long projectId, String status) throws SQLException {
        String sql = """
                UPDATE project
                SET project_status = ?
                WHERE id = ? AND project_status <> 'DELETED'
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, status);
            statement.setLong(2, projectId);
            if (statement.executeUpdate() != 1) {
                throw new SQLException("Project status was not updated.");
            }
        }
    }

    public void softDeleteProject(Connection connection, long projectId) throws SQLException {
        String sql = """
                UPDATE project
                SET project_status = 'DELETED', deleted_at = CURRENT_TIMESTAMP(3)
                WHERE id = ? AND project_status <> 'DELETED'
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            if (statement.executeUpdate() != 1) {
                throw new SQLException("Project was not soft-deleted.");
            }
        }
    }

    public List<UserSummary> searchProjectUsers(
            Connection connection,
            long userId,
            long projectId,
            String query
    )
            throws SQLException {
        String sql = """
                SELECT u.id, u.username, u.nickname
                FROM app_user u
                WHERE u.account_status = 'ACTIVE'
                  AND (
                      INSTR(LOWER(u.username), LOWER(?)) > 0
                      OR INSTR(LOWER(u.nickname), LOWER(?)) > 0
                  )
                  AND EXISTS (
                      SELECT 1
                      FROM project p
                      JOIN project_member viewer ON viewer.project_id = p.id
                      WHERE p.id = ? AND p.project_status = 'ACTIVE' AND viewer.user_id = ?
                  )
                ORDER BY u.username ASC, u.id ASC
                LIMIT 20
                """;
        List<UserSummary> users = new ArrayList<>();
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, query);
            statement.setString(2, query);
            statement.setLong(3, projectId);
            statement.setLong(4, userId);
            try (ResultSet result = statement.executeQuery()) {
                while (result.next()) {
                    users.add(new UserSummary(
                            result.getLong("id"),
                            result.getString("username"),
                            result.getString("nickname")
                    ));
                }
            }
        }
        return users;
    }

    public UserSummary findActiveUserForUpdate(Connection connection, String username) throws SQLException {
        String sql = """
                SELECT id, username, nickname
                FROM app_user
                WHERE username = ? AND account_status = 'ACTIVE'
                FOR UPDATE
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, username);
            try (ResultSet result = statement.executeQuery()) {
                if (!result.next()) return null;
                return new UserSummary(
                        result.getLong("id"),
                        result.getString("username"),
                        result.getString("nickname")
                );
            }
        }
    }

    public void addProjectMember(Connection connection, long projectId, long userId) throws SQLException {
        String sql = """
                INSERT INTO project_member (project_id, user_id, project_role)
                VALUES (?, ?, 'MEMBER')
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            statement.setLong(2, userId);
            statement.executeUpdate();
        }
    }

    public Member findMember(Connection connection, long projectId, long userId) throws SQLException {
        String sql = """
                SELECT pm.user_id, u.username, u.nickname, pm.project_role, pm.joined_at
                FROM project_member pm
                JOIN app_user u ON u.id = pm.user_id
                WHERE pm.project_id = ? AND pm.user_id = ?
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            statement.setLong(2, userId);
            try (ResultSet result = statement.executeQuery()) {
                if (!result.next()) return null;
                return new Member(
                        result.getLong("user_id"),
                        result.getString("username"),
                        result.getString("nickname"),
                        result.getString("project_role"),
                        timestamp(result, "joined_at")
                );
            }
        }
    }

    public String lockProjectMemberRole(Connection connection, long projectId, long userId) throws SQLException {
        String sql = """
                SELECT project_role
                FROM project_member
                WHERE project_id = ? AND user_id = ?
                FOR UPDATE
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            statement.setLong(2, userId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next() ? result.getString("project_role") : null;
            }
        }
    }

    public String lockActiveProjectMemberRole(Connection connection, long projectId, long userId)
            throws SQLException {
        String sql = """
                SELECT pm.project_role
                FROM project_member pm
                JOIN app_user u ON u.id = pm.user_id
                WHERE pm.project_id = ? AND pm.user_id = ? AND u.account_status = 'ACTIVE'
                FOR UPDATE
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            statement.setLong(2, userId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next() ? result.getString("project_role") : null;
            }
        }
    }

    public void removeMemberAssignees(Connection connection, long projectId, long userId) throws SQLException {
        String updateTasks = """
                UPDATE task t
                SET t.version = t.version + 1
                WHERE t.project_id = ? AND t.deleted_at IS NULL
                  AND EXISTS (
                      SELECT 1
                      FROM task_assignee ta
                      WHERE ta.task_id = t.id AND ta.project_id = t.project_id AND ta.user_id = ?
                  )
                """;
        try (PreparedStatement statement = connection.prepareStatement(updateTasks)) {
            statement.setLong(1, projectId);
            statement.setLong(2, userId);
            statement.executeUpdate();
        }

        String deleteAssignees = """
                DELETE FROM task_assignee
                WHERE project_id = ? AND user_id = ?
                """;
        try (PreparedStatement statement = connection.prepareStatement(deleteAssignees)) {
            statement.setLong(1, projectId);
            statement.setLong(2, userId);
            statement.executeUpdate();
        }
    }

    public void deleteProjectMember(Connection connection, long projectId, long userId) throws SQLException {
        String sql = """
                DELETE FROM project_member
                WHERE project_id = ? AND user_id = ? AND project_role = 'MEMBER'
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            statement.setLong(2, userId);
            if (statement.executeUpdate() != 1) {
                throw new SQLException("Project member was not removed.");
            }
        }
    }

    public void transferProjectOwner(
            Connection connection,
            long projectId,
            long currentOwnerId,
            long nextOwnerId
    ) throws SQLException {
        String updateProject = """
                UPDATE project
                SET owner_id = ?
                WHERE id = ? AND owner_id = ? AND project_status = 'ACTIVE'
                """;
        try (PreparedStatement statement = connection.prepareStatement(updateProject)) {
            statement.setLong(1, nextOwnerId);
            statement.setLong(2, projectId);
            statement.setLong(3, currentOwnerId);
            if (statement.executeUpdate() != 1) {
                throw new SQLException("Project owner was not transferred.");
            }
        }

        String updateRoles = """
                UPDATE project_member
                SET project_role = CASE
                    WHEN user_id = ? THEN 'MEMBER'
                    WHEN user_id = ? THEN 'OWNER'
                END
                WHERE project_id = ? AND user_id IN (?, ?)
                """;
        try (PreparedStatement statement = connection.prepareStatement(updateRoles)) {
            statement.setLong(1, currentOwnerId);
            statement.setLong(2, nextOwnerId);
            statement.setLong(3, projectId);
            statement.setLong(4, currentOwnerId);
            statement.setLong(5, nextOwnerId);
            if (statement.executeUpdate() != 2) {
                throw new SQLException("Project owner memberships were not transferred.");
            }
        }
    }

    private List<Member> listMembers(Connection connection, long projectId) throws SQLException {
        String sql = """
                SELECT pm.user_id, u.username, u.nickname, pm.project_role, pm.joined_at
                FROM project_member pm
                JOIN app_user u ON u.id = pm.user_id
                WHERE pm.project_id = ?
                ORDER BY CASE pm.project_role WHEN 'OWNER' THEN 0 ELSE 1 END,
                         pm.joined_at ASC, pm.user_id ASC
                """;
        List<Member> members = new ArrayList<>();
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, projectId);
            try (ResultSet result = statement.executeQuery()) {
                while (result.next()) {
                    members.add(new Member(
                            result.getLong("user_id"),
                            result.getString("username"),
                            result.getString("nickname"),
                            result.getString("project_role"),
                            timestamp(result, "joined_at")
                    ));
                }
            }
        }
        return members;
    }

    private Summary readSummary(ResultSet result) throws SQLException {
        return new Summary(
                result.getLong("id"),
                result.getString("name"),
                result.getString("description"),
                result.getString("color"),
                result.getString("project_status"),
                new Owner(
                        result.getLong("owner_id"),
                        result.getString("owner_username"),
                        result.getString("owner_nickname")
                ),
                result.getLong("member_count"),
                timestamp(result, "created_at"),
                timestamp(result, "updated_at")
        );
    }

    private String timestamp(ResultSet result, String column) throws SQLException {
        Timestamp value = result.getTimestamp(column);
        return value == null ? null : value.toInstant().toString();
    }
}
