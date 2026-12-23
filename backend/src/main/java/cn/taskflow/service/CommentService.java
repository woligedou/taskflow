package cn.taskflow.service;

import cn.taskflow.config.DatabaseConnection;
import cn.taskflow.dao.CommentDao;
import cn.taskflow.dao.CommentDao.NotificationInsert;
import cn.taskflow.dao.TaskDao;
import cn.taskflow.model.CommentModels.Comment;
import cn.taskflow.model.CommentModels.DeleteResult;
import cn.taskflow.model.CommentModels.Page;
import cn.taskflow.model.TaskModels.ProjectAccess;
import cn.taskflow.model.TaskModels.Summary;
import cn.taskflow.model.TaskModels.TaskRow;

import java.sql.Connection;
import java.sql.SQLException;
import java.text.Normalizer;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public final class CommentService {
    private static final int MAX_CONTENT_CODE_POINTS = 500;
    private static final Pattern MENTION_PATTERN =
            Pattern.compile("(?<!\\S)@([^\\s]+)(?=$|\\s)");
    private final CommentDao commentDao;
    private final TaskDao taskDao;

    public CommentService() {
        this(new CommentDao(), new TaskDao());
    }

    CommentService(CommentDao commentDao, TaskDao taskDao) {
        this.commentDao = commentDao;
        this.taskDao = taskDao;
    }

    public Page list(long userId, long taskId, int page, int size) throws TaskFailure {
        if (userId <= 0 || taskId <= 0 || page < 1 || size < 1 || size > 100) {
            throw TaskFailure.invalidRequest();
        }
        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                TaskRow task = findVisibleTask(connection, userId, taskId);
                long total = commentDao.countComments(connection, taskId);
                long offset = (long) (page - 1) * size;
                Page result = new Page(
                        page,
                        size,
                        total,
                        commentDao.listComments(connection, taskId, size, offset)
                );
                connection.commit();
                return result;
            } catch (TaskFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (TaskFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw TaskFailure.unavailable();
        }
    }

    public Comment create(long userId, long taskId, String rawContent) throws TaskFailure {
        if (userId <= 0 || taskId <= 0) throw TaskFailure.invalidRequest();
        String content = normalizeContent(rawContent);

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                LockedTask locked = lockTask(connection, userId, taskId);
                Summary task = taskDao.summarize(connection, locked.task());
                long commentId = commentDao.insertComment(connection, taskId, userId, content);
                Comment created = commentDao.findComment(connection, commentId);
                if (created == null) throw new SQLException("Created comment was not available.");

                Set<Long> mentionedUserIds = resolveMentions(connection, locked.task().projectId(), content);
                List<NotificationInsert> notifications = buildNotifications(
                        connection,
                        userId,
                        locked.task().projectId(),
                        task,
                        mentionedUserIds
                );
                commentDao.insertNotifications(connection, notifications);
                connection.commit();
                return created;
            } catch (TaskFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (TaskFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw TaskFailure.unavailable();
        }
    }

    public Comment update(long userId, long commentId, String rawContent) throws TaskFailure {
        if (userId <= 0 || commentId <= 0) throw TaskFailure.invalidRequest();
        String content = normalizeContent(rawContent);

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                LockedComment locked = lockComment(connection, userId, commentId);
                if (locked.comment().userId() != userId) throw TaskFailure.forbidden();
                if (!commentDao.isWithinEditWindow(connection, commentId)) {
                    throw TaskFailure.commentEditExpired();
                }
                commentDao.updateComment(connection, commentId, content);
                Comment updated = commentDao.findComment(connection, commentId);
                if (updated == null) throw new SQLException("Updated comment was not available.");
                connection.commit();
                return updated;
            } catch (TaskFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (TaskFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw TaskFailure.unavailable();
        }
    }

    public DeleteResult delete(long userId, long commentId) throws TaskFailure {
        if (userId <= 0 || commentId <= 0) throw TaskFailure.invalidRequest();

        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                LockedComment locked = lockComment(connection, userId, commentId);
                if (locked.comment().userId() != userId && !"OWNER".equals(locked.projectRole())) {
                    throw TaskFailure.forbidden();
                }
                commentDao.deleteComment(connection, commentId);
                DeleteResult result = new DeleteResult(commentId, locked.comment().taskId(), true);
                connection.commit();
                return result;
            } catch (TaskFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (TaskFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw TaskFailure.unavailable();
        }
    }

    private LockedTask lockTask(Connection connection, long userId, long taskId)
            throws SQLException, TaskFailure {
        Long projectId = taskDao.findTaskProjectIdForMember(connection, userId, taskId);
        if (projectId == null) throw TaskFailure.notFound();
        ProjectAccess access = taskDao.lockProjectAccess(connection, userId, projectId);
        if (access == null) throw TaskFailure.notFound();
        requireActiveProject(access);
        TaskRow task = taskDao.lockTask(connection, projectId, taskId);
        if (task == null) throw TaskFailure.notFound();
        return new LockedTask(task, access);
    }

    private LockedComment lockComment(Connection connection, long userId, long commentId)
            throws SQLException, TaskFailure {
        CommentDao.TaskReference reference = commentDao.findTaskReferenceForMember(connection, userId, commentId);
        if (reference == null) throw TaskFailure.notFound();
        ProjectAccess access = taskDao.lockProjectAccess(connection, userId, reference.projectId());
        if (access == null) throw TaskFailure.notFound();
        requireActiveProject(access);
        if (taskDao.lockTask(connection, reference.projectId(), reference.taskId()) == null) {
            throw TaskFailure.notFound();
        }
        Comment comment = commentDao.findCommentForMemberForUpdate(connection, userId, commentId);
        if (comment == null) throw TaskFailure.notFound();
        return new LockedComment(comment, access.projectRole());
    }

    private TaskRow findVisibleTask(Connection connection, long userId, long taskId)
            throws SQLException, TaskFailure {
        Long projectId = taskDao.findTaskProjectIdForMember(connection, userId, taskId);
        if (projectId == null) throw TaskFailure.notFound();
        if (taskDao.findProjectAccess(connection, userId, projectId) == null) throw TaskFailure.notFound();
        TaskRow task = taskDao.findTask(connection, projectId, taskId);
        if (task == null) throw TaskFailure.notFound();
        return task;
    }

    private Set<Long> resolveMentions(Connection connection, long projectId, String content) throws SQLException {
        Matcher matcher = MENTION_PATTERN.matcher(content);
        Set<String> usernames = new LinkedHashSet<>();
        while (matcher.find()) usernames.add(matcher.group(1));
        return commentDao.resolveProjectMembers(connection, projectId, usernames);
    }

    private List<NotificationInsert> buildNotifications(
            Connection connection,
            long actorId,
            long projectId,
            Summary task,
            Set<Long> mentionedUserIds
    ) throws SQLException {
        LinkedHashSet<Long> recipients = new LinkedHashSet<>();
        recipients.add(task.creatorId());
        for (var assignee : task.assignees()) recipients.add(assignee.userId());
        recipients.addAll(mentionedUserIds);
        recipients.remove(actorId);
        if (recipients.isEmpty()) return List.of();

        String actorNickname = commentDao.findNickname(connection, actorId);
        if (actorNickname == null) throw new SQLException("Comment author was not available.");
        List<NotificationInsert> notifications = new ArrayList<>(recipients.size());
        for (long recipientId : recipients) {
            boolean mentioned = mentionedUserIds.contains(recipientId);
            String type = mentioned ? "COMMENT_MENTIONED" : "COMMENT_ADDED";
            String text = mentioned
                    ? actorNickname + " 在任务“" + task.title() + "”中提到了你"
                    : actorNickname + " 评论了任务“" + task.title() + "”";
            notifications.add(new NotificationInsert(
                    recipientId,
                    actorId,
                    type,
                    text,
                    projectId,
                    task.id()
            ));
        }
        return notifications;
    }

    private String normalizeContent(String rawContent) throws TaskFailure {
        if (rawContent == null) throw TaskFailure.invalidRequest();
        String content = Normalizer.normalize(rawContent.strip(), Normalizer.Form.NFC);
        if (content.isEmpty()
                || content.codePointCount(0, content.length()) > MAX_CONTENT_CODE_POINTS
                || content.codePoints().anyMatch(codePoint ->
                Character.isISOControl(codePoint) && codePoint != '\n' && codePoint != '\r' && codePoint != '\t')) {
            throw TaskFailure.invalidRequest();
        }
        return content;
    }

    private void requireActiveProject(ProjectAccess access) throws TaskFailure {
        if (access == null) throw TaskFailure.notFound();
        if ("ARCHIVED".equals(access.status())) throw TaskFailure.readOnly();
        if (!"ACTIVE".equals(access.status())) throw TaskFailure.notFound();
    }

    private void rollback(Connection connection, Exception original) {
        try {
            connection.rollback();
        } catch (SQLException rollbackFailure) {
            original.addSuppressed(rollbackFailure);
        }
    }

    private record LockedTask(TaskRow task, ProjectAccess projectAccess) {
    }

    private record LockedComment(Comment comment, String projectRole) {
    }
}
