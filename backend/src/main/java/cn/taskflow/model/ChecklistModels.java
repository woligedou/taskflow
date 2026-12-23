package cn.taskflow.model;

import java.util.List;

public final class ChecklistModels {
    private ChecklistModels() {
    }

    public record Item(
            long id,
            long taskId,
            String content,
            boolean isDone,
            long sortOrder,
            String createdAt,
            String updatedAt
    ) {
    }

    public record ListResult(long taskId, long taskVersion, List<Item> items) {
    }

    public record MutationResult(long taskId, long taskVersion, Item item) {
    }

    public record DeleteResult(long taskId, long itemId, long taskVersion) {
    }
}
