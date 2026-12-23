package cn.taskflow.model;

import java.util.List;

public final class CommentModels {
    private CommentModels() {
    }

    public record Comment(
            long id,
            long taskId,
            long userId,
            String username,
            String nickname,
            String content,
            String editedAt,
            String createdAt,
            String updatedAt
    ) {
    }

    public record Page(int page, int size, long total, List<Comment> items) {
    }

    public record DeleteResult(long commentId, long taskId, boolean deleted) {
    }
}
