package cn.taskflow.model;

import java.util.List;

public final class AdminModels {
    private AdminModels() {
    }

    public record User(
            long id,
            String username,
            String nickname,
            String role,
            String accountStatus,
            boolean mustChangePassword,
            String createdAt,
            String lastLoginAt
    ) {
    }

    public record UserPage(int page, int size, long total, List<User> items) {
    }

    public record StatusChange(long userId, String accountStatus) {
    }

    public record PasswordReset(long userId, String temporaryPassword, boolean mustChangePassword) {
    }

    public record Owner(long id, String username, String nickname) {
    }

    public record Project(
            long id,
            String name,
            String status,
            Owner owner,
            long memberCount,
            long taskCount,
            String createdAt,
            String updatedAt
    ) {
    }

    public record ProjectCounts(long total, long active, long archived, long deleted) {
    }

    public record ProjectOverview(ProjectCounts counts, List<Project> projects) {
    }
}
