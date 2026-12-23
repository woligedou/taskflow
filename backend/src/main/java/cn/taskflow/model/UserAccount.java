package cn.taskflow.model;

public record UserAccount(
        long id,
        String username,
        String passwordHash,
        String nickname,
        String role,
        String status,
        long credentialVersion,
        boolean mustChangePassword
) {
    public PublicUser toPublicUser() {
        return new PublicUser(id, username, nickname, role, mustChangePassword);
    }
}
