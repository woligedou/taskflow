package cn.taskflow.service;

import cn.taskflow.config.DatabaseConnection;
import cn.taskflow.dao.NotificationDao;
import cn.taskflow.model.NotificationModels.Page;
import cn.taskflow.model.NotificationModels.ReadAllResult;
import cn.taskflow.model.NotificationModels.ReadResult;
import cn.taskflow.model.NotificationModels.UnreadCount;

import java.sql.Connection;
import java.sql.SQLException;

public final class NotificationService {
    private final NotificationDao notificationDao;

    public NotificationService() {
        this(new NotificationDao());
    }

    NotificationService(NotificationDao notificationDao) {
        this.notificationDao = notificationDao;
    }

    public Page list(long userId, int page, int size, Boolean readState) throws NotificationFailure {
        if (userId <= 0 || page < 1 || size < 1 || size > 100) {
            throw NotificationFailure.invalidRequest();
        }
        long offset = (long) (page - 1) * size;
        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                long total = notificationDao.count(connection, userId, readState);
                Page result = new Page(
                        page,
                        size,
                        total,
                        notificationDao.list(connection, userId, readState, size, offset)
                );
                connection.commit();
                return result;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (SQLException exception) {
            throw NotificationFailure.unavailable();
        }
    }

    public ReadResult markRead(long userId, long notificationId) throws NotificationFailure {
        if (userId <= 0 || notificationId <= 0) throw NotificationFailure.invalidRequest();
        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                ReadResult result = notificationDao.markRead(connection, userId, notificationId);
                if (result == null) throw NotificationFailure.notFound();
                connection.commit();
                return result;
            } catch (NotificationFailure failure) {
                rollback(connection, failure);
                throw failure;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (NotificationFailure failure) {
            throw failure;
        } catch (SQLException exception) {
            throw NotificationFailure.unavailable();
        }
    }

    public ReadAllResult markAllRead(long userId) throws NotificationFailure {
        if (userId <= 0) throw NotificationFailure.invalidRequest();
        try (Connection connection = DatabaseConnection.open()) {
            connection.setAutoCommit(false);
            try {
                ReadAllResult result = new ReadAllResult(notificationDao.markAllRead(connection, userId));
                connection.commit();
                return result;
            } catch (SQLException exception) {
                rollback(connection, exception);
                throw exception;
            }
        } catch (SQLException exception) {
            throw NotificationFailure.unavailable();
        }
    }

    public UnreadCount unreadCount(long userId) throws NotificationFailure {
        if (userId <= 0) throw NotificationFailure.invalidRequest();
        try (Connection connection = DatabaseConnection.open()) {
            return new UnreadCount(notificationDao.countUnread(connection, userId));
        } catch (SQLException exception) {
            throw NotificationFailure.unavailable();
        }
    }

    private void rollback(Connection connection, Exception original) {
        try {
            connection.rollback();
        } catch (SQLException rollbackFailure) {
            original.addSuppressed(rollbackFailure);
        }
    }
}
