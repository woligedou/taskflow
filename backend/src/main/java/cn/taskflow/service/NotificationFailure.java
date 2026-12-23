package cn.taskflow.service;

public final class NotificationFailure extends Exception {
    private final int status;
    private final String code;
    private final String publicMessage;

    private NotificationFailure(int status, String code, String publicMessage) {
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

    public static NotificationFailure invalidRequest() {
        return new NotificationFailure(
                400,
                "VALIDATION_ERROR",
                "Please check the notification query or identifier."
        );
    }

    public static NotificationFailure notFound() {
        return new NotificationFailure(404, "NOT_FOUND", "Notification was not found.");
    }

    public static NotificationFailure unavailable() {
        return new NotificationFailure(
                503,
                "DATABASE_UNAVAILABLE",
                "Notification data is temporarily unavailable."
        );
    }
}
