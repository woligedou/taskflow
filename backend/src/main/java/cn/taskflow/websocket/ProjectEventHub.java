package cn.taskflow.websocket;

import cn.taskflow.config.DatabaseConnection;
import cn.taskflow.model.TaskModels.Summary;
import cn.taskflow.security.JwtTokenService.TokenClaims;
import com.fasterxml.jackson.databind.ObjectMapper;
import jakarta.websocket.CloseReason;
import jakarta.websocket.Session;

import java.io.IOException;
import java.sql.Connection;
import java.sql.SQLException;
import java.time.Instant;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;

public final class ProjectEventHub {
    private static final ObjectMapper JSON = new ObjectMapper();
    private static final ProjectEventDao PROJECT_EVENT_DAO = new ProjectEventDao();
    private static final ConcurrentHashMap<Session, ClientState> CONNECTIONS = new ConcurrentHashMap<>();
    private static final ConcurrentHashMap<Long, Set<Session>> PROJECT_SUBSCRIBERS = new ConcurrentHashMap<>();

    private ProjectEventHub() {
    }

    static ClientState register(Session session) {
        ClientState state = new ClientState();
        CONNECTIONS.put(session, state);
        return state;
    }

    static ClientState state(Session session) {
        return CONNECTIONS.get(session);
    }

    static void subscribe(Session session, long projectId) {
        ClientState state = CONNECTIONS.get(session);
        if (state == null) return;
        state.subscriptions().add(projectId);
        PROJECT_SUBSCRIBERS.computeIfAbsent(projectId, ignored -> ConcurrentHashMap.newKeySet()).add(session);
    }

    static void unsubscribe(Session session, long projectId) {
        ClientState state = CONNECTIONS.get(session);
        if (state != null) state.subscriptions().remove(projectId);
        removeSubscriber(projectId, session);
    }

    static void remove(Session session) {
        ClientState state = CONNECTIONS.remove(session);
        if (state == null) return;
        for (long projectId : state.subscriptions()) removeSubscriber(projectId, session);
        state.subscriptions().clear();
    }

    public static void publishTaskMoved(long projectId, long operatorId, Summary task) {
        Set<Session> subscribers = PROJECT_SUBSCRIBERS.get(projectId);
        if (subscribers == null || subscribers.isEmpty()) return;
        TaskMovedEvent event = new TaskMovedEvent(
                "TASK_MOVED",
                UUID.randomUUID().toString(),
                projectId,
                Instant.now().toString(),
                new TaskMovedData(task.id(), task.status(), task.sortOrder(), task.version(), operatorId)
        );
        for (Session session : Set.copyOf(subscribers)) {
            ClientState state = CONNECTIONS.get(session);
            if (state == null || state.claims() == null || !isCurrentMember(state.claims(), projectId)) {
                close(session, CloseReason.CloseCodes.VIOLATED_POLICY, "Authorization expired");
                continue;
            }
            send(session, event);
        }
    }

    static boolean isCurrentSession(TokenClaims claims) {
        try (Connection connection = DatabaseConnection.open()) {
            return PROJECT_EVENT_DAO.isCurrentSessionValid(connection, claims);
        } catch (SQLException exception) {
            return false;
        }
    }

    static boolean isCurrentMember(TokenClaims claims, long projectId) {
        try (Connection connection = DatabaseConnection.open()) {
            return PROJECT_EVENT_DAO.isCurrentProjectMember(connection, claims, projectId);
        } catch (SQLException exception) {
            return false;
        }
    }

    static boolean send(Session session, Object message) {
        ClientState state = CONNECTIONS.get(session);
        if (state == null || !session.isOpen()) return false;
        try {
            String payload = JSON.writeValueAsString(message);
            synchronized (state.sendLock()) {
                if (!session.isOpen()) return false;
                session.getBasicRemote().sendText(payload);
            }
            return true;
        } catch (IOException | RuntimeException exception) {
            close(session, CloseReason.CloseCodes.UNEXPECTED_CONDITION, "Delivery failed");
            return false;
        }
    }

    static void close(Session session, CloseReason.CloseCode code, String reason) {
        remove(session);
        if (!session.isOpen()) return;
        try {
            session.close(new CloseReason(code, reason));
        } catch (IOException ignored) {
        }
    }

    private static void removeSubscriber(long projectId, Session session) {
        PROJECT_SUBSCRIBERS.computeIfPresent(projectId, (ignored, subscribers) -> {
            subscribers.remove(session);
            return subscribers.isEmpty() ? null : subscribers;
        });
    }

    static Map<String, Object> message(String type, String requestId, String code) {
        Map<String, Object> result = new java.util.LinkedHashMap<>();
        result.put("type", type);
        if (requestId != null) result.put("requestId", requestId);
        if (code != null) result.put("code", code);
        return result;
    }

    static Map<String, Object> error(String requestId, String code) {
        Map<String, Object> result = message("ERROR", requestId, code);
        result.put("message", switch (code) {
            case "AUTH_REQUIRED" -> "Authenticate before sending project messages.";
            case "NOT_AUTHORIZED" -> "Project subscription is not authorized.";
            case "UNAUTHENTICATED" -> "The WebSocket session is no longer valid.";
            case "RATE_LIMITED" -> "Too many messages were sent.";
            case "SERVICE_UNAVAILABLE" -> "The service is temporarily unavailable.";
            default -> "The WebSocket message is invalid.";
        });
        return result;
    }

    record TaskMovedEvent(
            String type,
            String eventId,
            long projectId,
            String occurredAt,
            TaskMovedData data
    ) {
    }

    record TaskMovedData(long taskId, String status, long sortOrder, long version, long operatorId) {
    }

    static final class ClientState {
        private final long rateWindowStartedAt = System.nanoTime();
        private final Set<Long> subscriptions = ConcurrentHashMap.newKeySet();
        private final Object sendLock = new Object();
        private volatile TokenClaims claims;
        private long activeRateWindowStartedAt = rateWindowStartedAt;
        private int messagesInRateWindow;

        TokenClaims claims() {
            return claims;
        }

        void authenticate(TokenClaims value) {
            claims = value;
        }

        Set<Long> subscriptions() {
            return subscriptions;
        }

        Object sendLock() {
            return sendLock;
        }

        synchronized boolean acceptMessage() {
            long now = System.nanoTime();
            if (now - activeRateWindowStartedAt >= java.util.concurrent.TimeUnit.SECONDS.toNanos(10)) {
                activeRateWindowStartedAt = now;
                messagesInRateWindow = 0;
            }
            messagesInRateWindow++;
            return messagesInRateWindow <= 30;
        }
    }
}
