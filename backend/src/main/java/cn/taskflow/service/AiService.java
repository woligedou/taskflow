package cn.taskflow.service;

import cn.taskflow.model.AiModels.AskResult;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import java.io.IOException;
import java.net.URI;
import java.net.URISyntaxException;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;

public final class AiService {
    private static final ObjectMapper JSON = new ObjectMapper();
    private static final int DEFAULT_TIMEOUT_MS = 60_000;
    private static final int MIN_TIMEOUT_MS = 250;
    private static final int MAX_TIMEOUT_MS = 180_000;
    private static final int DEFAULT_MAX_TOKENS = 1_024;
    private static final int MIN_MAX_TOKENS = 32;
    private static final int MAX_MAX_TOKENS = 4_096;
    private static final int MAX_QUESTION_CODE_POINTS = 2_000;
    private static final Set<String> REASONING_EFFORTS = Set.of("none", "minimal", "low", "medium", "high");
    private static final Pattern THINK_BLOCK = Pattern.compile("(?s)<think>.*?</think>");
    private static final String SYSTEM_PROMPT =
            "You are the TaskFlow team collaboration assistant. Answer the user's task collaboration question "
                    + "clearly and concisely in the same language as the user's question (use Chinese for Chinese questions). "
                    + "Output only the final answer, without internal reasoning or <think> tags.";

    private final HttpClient client;

    public AiService() {
        this(HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(5)).build());
    }

    AiService(HttpClient client) {
        this.client = client;
    }

    public AskResult ask(String question) throws AiFailure {
        String normalizedQuestion = normalizeQuestion(question);
        Configuration configuration = Configuration.fromEnvironment();
        if (configuration == null) throw AiFailure.unavailable();

        Map<String, Object> payload = new LinkedHashMap<>();
        payload.put("model", configuration.model());
        payload.put("messages", List.of(
                Map.of("role", "system", "content", SYSTEM_PROMPT),
                Map.of("role", "user", "content", normalizedQuestion)
        ));
        payload.put("temperature", 0.2);
        payload.put("max_tokens", configuration.maxTokens());
        if (configuration.reasoningEffort() != null) {
            payload.put("reasoning_effort", configuration.reasoningEffort());
        }

        String requestJson;
        try {
            requestJson = JSON.writeValueAsString(payload);
        } catch (IOException exception) {
            throw AiFailure.upstream();
        }

        HttpRequest.Builder builder = HttpRequest.newBuilder(configuration.endpoint())
                .timeout(Duration.ofMillis(configuration.timeoutMs()))
                .header("Accept", "application/json")
                .header("Content-Type", "application/json")
                .POST(HttpRequest.BodyPublishers.ofString(requestJson));
        if (configuration.apiKey() != null && !configuration.apiKey().isBlank()) {
            builder.header("Authorization", "Bearer " + configuration.apiKey());
        }

        HttpResponse<String> response;
        try {
            response = client.send(builder.build(), HttpResponse.BodyHandlers.ofString());
        } catch (java.net.http.HttpTimeoutException | java.net.SocketTimeoutException exception) {
            throw AiFailure.timeout();
        } catch (InterruptedException exception) {
            Thread.currentThread().interrupt();
            throw AiFailure.timeout();
        } catch (IOException | RuntimeException exception) {
            throw AiFailure.upstream();
        }
        if (response.statusCode() < 200 || response.statusCode() >= 300) {
            throw AiFailure.upstream();
        }
        try {
            JsonNode root = JSON.readTree(response.body());
            JsonNode content = root.path("choices").path(0).path("message").path("content");
            if (!content.isTextual()) throw AiFailure.upstream();
            String answer = cleanAnswer(content.textValue());
            if (answer.isEmpty()) throw AiFailure.upstream();
            String model = root.path("model").isTextual() && !root.path("model").textValue().isBlank()
                    ? root.path("model").textValue()
                    : configuration.model();
            return new AskResult(answer, model);
        } catch (IOException | AiFailure exception) {
            if (exception instanceof AiFailure failure) throw failure;
            throw AiFailure.upstream();
        }
    }

    private static String cleanAnswer(String value) {
        String cleaned = THINK_BLOCK.matcher(value).replaceAll("");
        if (cleaned.contains("<think>")) return "";
        int orphanClose = cleaned.lastIndexOf("</think>");
        if (orphanClose >= 0) {
            cleaned = cleaned.substring(orphanClose + "</think>".length());
        }
        return cleaned.strip();
    }

    private String normalizeQuestion(String question) throws AiFailure {
        if (question == null) throw AiFailure.invalidRequest();
        String normalized = java.text.Normalizer.normalize(question, java.text.Normalizer.Form.NFC).strip();
        if (normalized.isEmpty()
                || normalized.codePoints().count() > MAX_QUESTION_CODE_POINTS
                || normalized.codePoints().anyMatch(Character::isISOControl)) {
            throw AiFailure.invalidRequest();
        }
        return normalized;
    }

    private record Configuration(
            URI endpoint,
            String model,
            String apiKey,
            int timeoutMs,
            int maxTokens,
            String reasoningEffort
    ) {
        private static Configuration fromEnvironment() {
            String endpointValue = System.getenv("TASKFLOW_AI_ENDPOINT");
            String model = System.getenv("TASKFLOW_AI_MODEL");
            String apiKey = System.getenv("TASKFLOW_AI_API_KEY");
            if (isBlank(endpointValue) || isBlank(model)) return null;
            try {
                URI endpoint = normalizeEndpoint(endpointValue.strip());
                if (endpoint == null) return null;
                String key = apiKey == null ? "" : apiKey.strip();
                if (key.isEmpty() && !isLoopbackHost(endpoint.getHost())) return null;
                int timeout = parseBoundedInt(
                        System.getenv("TASKFLOW_AI_TIMEOUT_MS"), DEFAULT_TIMEOUT_MS, MIN_TIMEOUT_MS, MAX_TIMEOUT_MS);
                int maxTokens = parseBoundedInt(
                        System.getenv("TASKFLOW_AI_MAX_TOKENS"), DEFAULT_MAX_TOKENS, MIN_MAX_TOKENS, MAX_MAX_TOKENS);
                String reasoningEffort = normalizeReasoningEffort(System.getenv("TASKFLOW_AI_REASONING_EFFORT"));
                return new Configuration(endpoint, model.strip(), key, timeout, maxTokens, reasoningEffort);
            } catch (IllegalArgumentException exception) {
                return null;
            }
        }

        private static URI normalizeEndpoint(String value) {
            try {
                URI raw = new URI(value);
                String scheme = raw.getScheme() == null
                        ? ""
                        : raw.getScheme().toLowerCase(Locale.ROOT);
                if (!("http".equals(scheme) || "https".equals(scheme))
                        || raw.getHost() == null
                        || raw.getRawUserInfo() != null
                        || raw.getRawQuery() != null
                        || raw.getRawFragment() != null) {
                    return null;
                }
                String path = raw.getPath() == null ? "" : raw.getPath().strip();
                if (path.isEmpty() || "/".equals(path)) {
                    path = "/v1/chat/completions";
                } else if ("/v1".equals(path) || "/v1/".equals(path)) {
                    path = "/v1/chat/completions";
                } else if (path.endsWith("/")) {
                    path = path.substring(0, path.length() - 1);
                }
                return new URI(scheme, raw.getAuthority(), path, null, null);
            } catch (URISyntaxException exception) {
                return null;
            }
        }

        private static boolean isLoopbackHost(String host) {
            if (host == null) return false;
            String normalized = host.toLowerCase(Locale.ROOT);
            return "localhost".equals(normalized)
                    || normalized.startsWith("127.")
                    || "::1".equals(normalized)
                    || "[::1]".equals(normalized);
        }

        private static String normalizeReasoningEffort(String value) {
            if (isBlank(value)) return null;
            String normalized = value.strip().toLowerCase(Locale.ROOT);
            return REASONING_EFFORTS.contains(normalized) ? normalized : null;
        }

        private static int parseBoundedInt(String value, int fallback, int min, int max) {
            if (isBlank(value)) return fallback;
            try {
                int parsed = Integer.parseInt(value.strip());
                return Math.max(min, Math.min(max, parsed));
            } catch (NumberFormatException exception) {
                return fallback;
            }
        }

        private static boolean isBlank(String value) {
            return value == null || value.isBlank();
        }
    }
}
