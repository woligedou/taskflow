package cn.taskflow.websocket;

import cn.taskflow.config.DatabaseConnection;
import cn.taskflow.dao.AuthDao;
import cn.taskflow.model.PublicUser;
import cn.taskflow.security.JwtTokenService;
import cn.taskflow.security.JwtTokenService.TokenClaims;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import jakarta.websocket.CloseReason;
import jakarta.websocket.OnClose;
import jakarta.websocket.OnError;
import jakarta.websocket.OnMessage;
import jakarta.websocket.OnOpen;
import jakarta.websocket.Session;
import jakarta.websocket.server.ServerEndpoint;

import java.nio.charset.StandardCharsets;
import java.sql.Connection;
import java.sql.SQLException;
import java.util.LinkedHashMap;
import java.util.Map;

@ServerEndpoint(value = "/ws", configurator = TaskFlowWebSocketConfigurator.class)
public final class TaskFlowWebSocketEndpoint {
    private static final long AUTHENTICATION_TIMEOUT_MILLIS = 5_000;
    private static final long AUTHENTICATED_IDLE_TIMEOUT_MILLIS = 15 * 60 * 1_000;
    private static final int MAX_MESSAGE_BYTES = 8_192;
    private static final ObjectMapper JSON = new ObjectMapper();
    private final AuthDao authDao = new AuthDao();

    @OnOpen
    public void onOpen(Session session) {
        session.setMaxTextMessageBufferSize(MAX_MESSAGE_BYTES);
        session.setMaxIdleTimeout(AUTHENTICATION_TIMEOUT_MILLIS);
        ProjectEventHub.register(session);
        if (session.getRequestParameterMap().containsKey("token")) {
            ProjectEventHub.close(
                    session,
                    CloseReason.CloseCodes.VIOLATED_POLICY,
                    "Token must be sent as the first message"
            );
        }
    }

    @OnMessage
    public void onMessage(String message, Session session) {
        ProjectEventHub.ClientState state = ProjectEventHub.state(session);
        if (state == null) return;
        if (!state.acceptMessage()) {
            sendError(session, null, "RATE_LIMITED", true);
            return;
        }
        if (message == null || message.getBytes(StandardCharsets.UTF_8).length > MAX_MESSAGE_BYTES) {
            sendError(session, null, "VALIDATION_ERROR", true);
            return;
        }

        JsonNode request;
        try {
            request = JSON.readTree(message);
        } catch (Exception exception) {
            sendError(session, null, "VALIDATION_ERROR", state.claims() == null);
            return;
        }
        if (request == null || !request.isObject() || !request.path("type").isTextual()) {
            sendError(session, requestId(request), "VALIDATION_ERROR", state.claims() == null);
            return;
        }
        String requestId = requestId(request);
        String type = request.path("type").textValue();
        if (state.claims() == null) {
            if ("AUTH".equals(type)) {
                authenticate(session, state, request);
            } else {
                sendError(session, requestId, "AUTH_REQUIRED", true);
            }
            return;
        }
        if ("AUTH".equals(type)) {
            sendError(session, requestId, "VALIDATION_ERROR", true);
            return;
        }
        if (!ProjectEventHub.isCurrentSession(state.claims())) {
            sendError(session, requestId, "UNAUTHENTICATED", true);
            return;
        }

        switch (type) {
            case "SUBSCRIBE" -> subscribe(session, state, request, requestId);
            case "UNSUBSCRIBE" -> unsubscribe(session, request, requestId);
            case "PING" -> ProjectEventHub.send(session, ProjectEventHub.message("PONG", requestId, null));
            default -> sendError(session, requestId, "VALIDATION_ERROR", false);
        }
    }

    @OnClose
    public void onClose(Session session, CloseReason closeReason) {
        ProjectEventHub.remove(session);
    }

    @OnError
    public void onError(Session session, Throwable error) {
        if (session != null) ProjectEventHub.remove(session);
    }

    private void authenticate(Session session, ProjectEventHub.ClientState state, JsonNode request) {
        JsonNode tokenNode = request.get("token");
        if (tokenNode == null || !tokenNode.isTextual() || tokenNode.textValue().length() > 4_096) {
            sendError(session, requestId(request), "UNAUTHENTICATED", true);
            return;
        }
        try {
            TokenClaims claims = JwtTokenService.fromEnvironment().verify(tokenNode.textValue());
            PublicUser user;
            try (Connection connection = DatabaseConnection.open()) {
                user = authDao.findAuthenticatedUser(
                        connection,
                        claims.userId(),
                        claims.sessionId(),
                        claims.credentialVersion()
                );
            }
            if (user == null || user.mustChangePassword()) {
                sendError(session, requestId(request), "UNAUTHENTICATED", true);
                return;
            }
            state.authenticate(claims);
            session.setMaxIdleTimeout(AUTHENTICATED_IDLE_TIMEOUT_MILLIS);
            Map<String, Object> response = new LinkedHashMap<>();
            response.put("type", "AUTH_OK");
            response.put("userId", user.id());
            response.put("requestId", requestId(request));
            ProjectEventHub.send(session, response);
        } catch (JwtTokenService.TokenException exception) {
            sendError(session, requestId(request), "UNAUTHENTICATED", true);
        } catch (IllegalStateException | SQLException exception) {
            sendError(session, requestId(request), "SERVICE_UNAVAILABLE", true);
        }
    }

    private void subscribe(
            Session session,
            ProjectEventHub.ClientState state,
            JsonNode request,
            String requestId
    ) {
        Long projectId = projectId(request);
        if (projectId == null) {
            sendError(session, requestId, "VALIDATION_ERROR", false);
            return;
        }
        if (!ProjectEventHub.isCurrentMember(state.claims(), projectId)) {
            sendError(session, requestId, "NOT_AUTHORIZED", false);
            return;
        }
        ProjectEventHub.subscribe(session, projectId);
        Map<String, Object> response = ProjectEventHub.message("SUBSCRIBED", requestId, null);
        response.put("projectId", projectId);
        ProjectEventHub.send(session, response);
    }

    private void unsubscribe(Session session, JsonNode request, String requestId) {
        Long projectId = projectId(request);
        if (projectId == null) {
            sendError(session, requestId, "VALIDATION_ERROR", false);
            return;
        }
        ProjectEventHub.unsubscribe(session, projectId);
        Map<String, Object> response = ProjectEventHub.message("UNSUBSCRIBED", requestId, null);
        response.put("projectId", projectId);
        ProjectEventHub.send(session, response);
    }

    private Long projectId(JsonNode request) {
        JsonNode value = request.get("projectId");
        if (value == null || !value.isIntegralNumber() || !value.canConvertToLong()) return null;
        long projectId = value.longValue();
        return projectId > 0 ? projectId : null;
    }

    private String requestId(JsonNode request) {
        if (request == null) return null;
        JsonNode value = request.get("requestId");
        if (value == null || value.isNull()) return null;
        if (!value.isTextual() || value.textValue().length() > 64) return null;
        return value.textValue();
    }

    private void sendError(Session session, String requestId, String code, boolean close) {
        ProjectEventHub.send(session, ProjectEventHub.error(requestId, code));
        if (close) {
            ProjectEventHub.close(session, CloseReason.CloseCodes.VIOLATED_POLICY, "WebSocket policy violation");
        }
    }
}
