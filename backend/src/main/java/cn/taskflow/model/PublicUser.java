package cn.taskflow.model;

public record PublicUser(
        long id,
        String username,
        String nickname,
        String role,
        boolean mustChangePassword
) {
}
