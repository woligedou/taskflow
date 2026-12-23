package cn.taskflow.websocket;

import cn.taskflow.security.JwtTokenService.TokenClaims;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;

final class ProjectEventDao {
    public boolean isCurrentSessionValid(Connection connection, TokenClaims claims) throws SQLException {
        return exists(connection, claims, null);
    }

    public boolean isCurrentProjectMember(
            Connection connection,
            TokenClaims claims,
            long projectId
    ) throws SQLException {
        return exists(connection, claims, projectId);
    }

    private boolean exists(Connection connection, TokenClaims claims, Long projectId) throws SQLException {
        String projectClause = projectId == null ? "" : """
                AND EXISTS (
                    SELECT 1
                    FROM project p
                    JOIN project_member pm ON pm.project_id = p.id AND pm.user_id = u.id
                    WHERE p.id = ? AND p.project_status <> 'DELETED'
                )
                """;
        String sql = """
                SELECT 1
                FROM app_user u
                JOIN auth_session s ON s.user_id = u.id
                WHERE u.id = ?
                  AND u.credential_version = ?
                  AND u.account_status = 'ACTIVE'
                  AND u.must_change_password = 0
                  AND s.session_id = ?
                  AND s.credential_version = ?
                  AND s.revoked_at IS NULL
                  AND s.expires_at > CURRENT_TIMESTAMP(3)
                """ + projectClause + " LIMIT 1";
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, claims.userId());
            statement.setLong(2, claims.credentialVersion());
            statement.setString(3, claims.sessionId().toString());
            statement.setLong(4, claims.credentialVersion());
            if (projectId != null) statement.setLong(5, projectId);
            try (ResultSet result = statement.executeQuery()) {
                return result.next();
            }
        }
    }
}
