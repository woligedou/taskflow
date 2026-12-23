package cn.taskflow.model;

import java.time.LocalDateTime;
import java.util.List;

public final class TaskModels {
    private TaskModels() {
    }

    public record Assignee(long userId, String username, String nickname) {
    }

    public record Summary(
            long id,
            long projectId,
            String title,
            String description,
            String status,
            long sortOrder,
            String priority,
            String dueAt,
            boolean dueHasTime,
            long version,
            long creatorId,
            String createdAt,
            String updatedAt,
            List<Assignee> assignees
    ) {
    }

    public record Page(int page, int size, long total, List<Summary> items) {
    }

    public record Board(long projectId, List<Column> columns) {
    }

    public record Column(String status, long count, List<Summary> tasks) {
    }

    public record DeleteResult(long taskId, long version, String deletedAt) {
    }

    public record ProjectAccess(String status, String projectRole) {
    }

    public record TaskRow(
            long id,
            long projectId,
            String title,
            String description,
            String status,
            long sortOrder,
            String priority,
            LocalDateTime dueAt,
            boolean dueHasTime,
            long version,
            long creatorId,
            String createdAt,
            String updatedAt,
            String deletedAt
    ) {
    }
}
