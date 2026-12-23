package cn.taskflow.model;

import java.util.List;

public final class NotificationModels {
    private NotificationModels() {
    }

    public record Notification(
            long id,
            Long actorId,
            String actorNickname,
            String type,
            String content,
            String targetType,
            long projectId,
            Long taskId,
            boolean isRead,
            String createdAt,
            String readAt
    ) {
    }

    public record Page(int page, int size, long total, List<Notification> items) {
    }

    public record ReadResult(long id, boolean isRead, String readAt) {
    }

    public record ReadAllResult(long updatedCount) {
    }

    public record UnreadCount(long count) {
    }
}
