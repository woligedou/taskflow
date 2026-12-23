package cn.taskflow.service;

public final class ProjectFailure extends Exception {
    private final int status;
    private final String code;
    private final String publicMessage;

    public ProjectFailure(int status, String code, String publicMessage) {
        super(publicMessage);
        this.status = status;
        this.code = code;
        this.publicMessage = publicMessage;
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

    public static ProjectFailure invalidRequest() {
        return new ProjectFailure(400, "VALIDATION_ERROR", "Please check the submitted project fields.");
    }

    public static ProjectFailure notFound() {
        return new ProjectFailure(404, "NOT_FOUND", "Project was not found.");
    }

    public static ProjectFailure readOnly() {
        return new ProjectFailure(409, "PROJECT_READ_ONLY", "Archived projects must be restored before editing.");
    }

    public static ProjectFailure duplicateMember() {
        return new ProjectFailure(409, "DUPLICATE", "This user is already a project member.");
    }

    public static ProjectFailure ownerTransferRequired() {
        return new ProjectFailure(
                409,
                "OWNER_TRANSFER_REQUIRED",
                "Transfer project ownership before removing or leaving."
        );
    }

    public static ProjectFailure unavailable() {
        return new ProjectFailure(503, "DATABASE_UNAVAILABLE", "Project data is temporarily unavailable.");
    }
}
