package cn.taskflow.model;

public final class AiModels {
    private AiModels() {
    }

    public record AskRequest(String question) {
    }

    public record AskResult(String answer, String model) {
    }
}
