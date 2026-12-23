package cn.taskflow.service;

public final class AdminFailure extends Exception {
    private final int status;
    private final String code;
    private final String publicMessage;

    public AdminFailure(int status, String code, String publicMessage) {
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

    public static AdminFailure invalidRequest() {
        return new AdminFailure(400, "VALIDATION_ERROR", "Please check the submitted administrator fields.");
    }

    public static AdminFailure forbidden() {
        return new AdminFailure(403, "ADMIN_REQUIRED", "Administrator access is required.");
    }

    public static AdminFailure notFound() {
        return new AdminFailure(404, "NOT_FOUND", "The requested user was not found.");
    }

    public static AdminFailure lastActiveAdministrator() {
        return new AdminFailure(409, "LAST_ACTIVE_ADMIN", "At least one active administrator must remain.");
    }

    public static AdminFailure disabledAccount() {
        return new AdminFailure(409, "ACCOUNT_DISABLED", "A disabled account cannot have its password reset.");
    }

    public static AdminFailure unavailable() {
        return new AdminFailure(503, "DATABASE_UNAVAILABLE", "Administrator data is temporarily unavailable.");
    }
}
