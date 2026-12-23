package cn.taskflow.model;

import java.util.List;

public final class ProjectModels {
    private ProjectModels() {
    }

    public record Owner(long id, String username, String nickname) {
    }

    public record Summary(
            long id,
            String name,
            String description,
            String color,
            String status,
            Owner owner,
            long memberCount,
            String createdAt,
            String updatedAt
    ) {
    }

    public record Member(
            long userId,
            String username,
            String nickname,
            String projectRole,
            String joinedAt
    ) {
    }

    public record Detail(Summary project, List<Member> members) {
    }

    public record MembershipChange(long projectId, long userId) {
    }

    public record Page(int page, int size, long total, List<Summary> items) {
    }

    public record OwnerAccess(long projectId, String name, String status, String projectRole) {
    }

    public record UserSummary(long id, String username, String nickname) {
    }
}
