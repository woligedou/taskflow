package cn.taskflow.service;

public final class AuthFailure extends Exception {
    private final int status;
    private final String code;
    private final String publicMessage;

    public AuthFailure(int status, String code, String publicMessage) {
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

    public static AuthFailure invalidRequest() {
        return new AuthFailure(400, "VALIDATION_ERROR", "Please check the submitted fields.");
    }

    public static AuthFailure invalidCredentials() {
        return new AuthFailure(401, "UNAUTHENTICATED", "Username or password is incorrect.");
    }

    public static AuthFailure duplicateUsername() {
        return new AuthFailure(409, "DUPLICATE", "Username is already in use.");
    }

    public static AuthFailure unavailable() {
        return new AuthFailure(503, "AUTH_UNAVAILABLE", "Authentication is temporarily unavailable.");
    }
}
