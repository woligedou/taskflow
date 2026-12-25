package cn.taskflow.service;

public final class AiFailure extends Exception {
    private final int status;
    private final String code;
    private final String publicMessage;

    public AiFailure(int status, String code, String publicMessage) {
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

    public static AiFailure invalidRequest() {
        return new AiFailure(400, "VALIDATION_ERROR", "Please submit a valid AI question.");
    }

    public static AiFailure unavailable() {
        return new AiFailure(503, "AI_UNAVAILABLE", "AI service is not configured.");
    }

    public static AiFailure timeout() {
        return new AiFailure(504, "AI_TIMEOUT", "AI service timed out.");
    }

    public static AiFailure upstream() {
        return new AiFailure(502, "AI_UPSTREAM_ERROR", "AI service returned an unusable response.");
    }
}
