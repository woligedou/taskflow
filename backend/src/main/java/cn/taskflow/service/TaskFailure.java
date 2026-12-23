package cn.taskflow.service;

public final class TaskFailure extends Exception {
    private final int status;
    private final String code;
    private final String publicMessage;
    private final Object data;

    public TaskFailure(int status, String code, String publicMessage, Object data) {
        super(publicMessage);
        this.status = status;
        this.code = code;
        this.publicMessage = publicMessage;
        this.data = data;
    }

    public int status() {
        return status;
    }

    public String code() {
        return code;
    }

    public String publicMessage() {
        return publicMessage;
    }

    public Object data() {
        return data;
    }

    public static TaskFailure invalidRequest() {
        return new TaskFailure(400, "VALIDATION_ERROR", "Please check the submitted task fields.", null);
    }

    public static TaskFailure forbidden() {
        return new TaskFailure(403, "FORBIDDEN", "You cannot change this task.", null);
    }

    public static TaskFailure notFound() {
        return new TaskFailure(404, "NOT_FOUND", "Task was not found.", null);
    }

    public static TaskFailure readOnly() {
        return new TaskFailure(409, "PROJECT_READ_ONLY", "Archived projects must be restored before editing.", null);
    }

    public static TaskFailure versionConflict(Object current) {
        return new TaskFailure(
                409,
                "VERSION_CONFLICT",
                "The task changed. Reload the latest version before saving.",
                new VersionConflictData(current)
        );
    }

    public static TaskFailure unavailable() {
        return new TaskFailure(503, "DATABASE_UNAVAILABLE", "Task data is temporarily unavailable.", null);
    }

    public static TaskFailure commentEditExpired() {
        return new TaskFailure(
                409,
                "COMMENT_EDIT_EXPIRED",
                "Comments can only be edited within five minutes of posting.",
                null
        );
    }

    public record VersionConflictData(Object current) {
    }
}
