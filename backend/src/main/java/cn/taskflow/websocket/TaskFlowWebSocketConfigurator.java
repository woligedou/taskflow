package cn.taskflow.websocket;

import jakarta.websocket.server.ServerEndpointConfig;

import java.net.URI;
import java.net.URISyntaxException;
import java.util.Arrays;
import java.util.Set;
import java.util.stream.Collectors;

public final class TaskFlowWebSocketConfigurator extends ServerEndpointConfig.Configurator {
    private static final Set<String> DEFAULT_ALLOWED_ORIGINS = Set.of(
            "http://localhost:5173",
            "http://127.0.0.1:5173",
            "http://localhost:8080",
            "http://127.0.0.1:8080"
    );

    @Override
    public boolean checkOrigin(String originHeaderValue) {
        if (originHeaderValue == null || originHeaderValue.isBlank()) return true;
        String origin = normalize(originHeaderValue);
        if (origin == null) return false;
        String configured = System.getenv("TASKFLOW_WS_ALLOWED_ORIGINS");
        Set<String> allowed = configured == null || configured.isBlank()
                ? DEFAULT_ALLOWED_ORIGINS
                : Arrays.stream(configured.split(","))
                .map(String::strip)
                .map(TaskFlowWebSocketConfigurator::normalize)
                .filter(value -> value != null)
                .collect(Collectors.toUnmodifiableSet());
        return allowed.contains(origin);
    }

    private static String normalize(String value) {
        try {
            URI uri = new URI(value.strip());
            String scheme = uri.getScheme();
            String host = uri.getHost();
            if (scheme == null || host == null || uri.getRawUserInfo() != null
                    || uri.getRawPath() != null && !uri.getRawPath().isEmpty()
                    || uri.getRawQuery() != null || uri.getRawFragment() != null) {
                return null;
            }
            scheme = scheme.toLowerCase(java.util.Locale.ROOT);
            if (!"http".equals(scheme) && !"https".equals(scheme)) return null;
            host = host.toLowerCase(java.util.Locale.ROOT);
            int port = uri.getPort();
            if (port == ("http".equals(scheme) ? 80 : 443)) port = -1;
            String hostPart = host.contains(":") ? "[" + host + "]" : host;
            return scheme + "://" + hostPart + (port < 0 ? "" : ":" + port);
        } catch (URISyntaxException exception) {
            return null;
        }
    }
}
