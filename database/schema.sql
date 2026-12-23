-- TaskFlow initial schema for MySQL Community Server 9.7.4.1 LTS.
-- Run once against an empty, dedicated database. See database/README.md.

SET NAMES utf8mb4;

CREATE TABLE schema_migration (
  version INT UNSIGNED NOT NULL,
  description VARCHAR(200) NOT NULL,
  applied_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (version)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE app_user (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  username VARCHAR(64) NOT NULL,
  password_hash VARCHAR(255) NOT NULL,
  nickname VARCHAR(80) NOT NULL,
  system_role ENUM('ADMIN', 'USER') NOT NULL DEFAULT 'USER',
  account_status ENUM('ACTIVE', 'DISABLED') NOT NULL DEFAULT 'ACTIVE',
  credential_version BIGINT UNSIGNED NOT NULL DEFAULT 1,
  must_change_password TINYINT UNSIGNED NOT NULL DEFAULT 0,
  last_login_at DATETIME(3) NULL,
  created_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  updated_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  UNIQUE KEY uk_app_user_username (username),
  KEY idx_app_user_status (account_status),
  CONSTRAINT ck_app_user_credential_version CHECK (credential_version >= 1),
  CONSTRAINT ck_app_user_must_change_password CHECK (must_change_password IN (0, 1))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE auth_session (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  session_id CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  user_id BIGINT UNSIGNED NOT NULL,
  credential_version BIGINT UNSIGNED NOT NULL,
  issued_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  expires_at DATETIME(3) NOT NULL,
  revoked_at DATETIME(3) NULL,
  revoke_reason ENUM('LOGOUT', 'PASSWORD_CHANGED', 'ADMIN_RESET', 'ACCOUNT_DISABLED') NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uk_auth_session_id (session_id),
  KEY idx_auth_session_user_active (user_id, revoked_at, expires_at),
  CONSTRAINT ck_auth_session_expiry CHECK (expires_at > issued_at),
  CONSTRAINT ck_auth_session_revocation CHECK (
    (revoked_at IS NULL AND revoke_reason IS NULL)
    OR (revoked_at IS NOT NULL AND revoke_reason IS NOT NULL)
  ),
  CONSTRAINT fk_auth_session_user FOREIGN KEY (user_id) REFERENCES app_user (id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE project (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  name VARCHAR(120) NOT NULL,
  description VARCHAR(2000) NOT NULL DEFAULT '',
  color VARCHAR(16) NOT NULL DEFAULT '#4F7CAC',
  owner_id BIGINT UNSIGNED NOT NULL,
  project_status ENUM('ACTIVE', 'ARCHIVED', 'DELETED') NOT NULL DEFAULT 'ACTIVE',
  created_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  updated_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  deleted_at DATETIME(3) NULL,
  PRIMARY KEY (id),
  KEY idx_project_owner_status (owner_id, project_status),
  CONSTRAINT ck_project_deleted_state CHECK (
    (project_status = 'DELETED' AND deleted_at IS NOT NULL)
    OR (project_status <> 'DELETED' AND deleted_at IS NULL)
  ),
  CONSTRAINT fk_project_owner FOREIGN KEY (owner_id) REFERENCES app_user (id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE project_member (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  project_id BIGINT UNSIGNED NOT NULL,
  user_id BIGINT UNSIGNED NOT NULL,
  project_role ENUM('OWNER', 'MEMBER') NOT NULL DEFAULT 'MEMBER',
  joined_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  UNIQUE KEY uk_project_member (project_id, user_id),
  KEY idx_project_member_user (user_id, project_id),
  CONSTRAINT fk_project_member_project FOREIGN KEY (project_id) REFERENCES project (id),
  CONSTRAINT fk_project_member_user FOREIGN KEY (user_id) REFERENCES app_user (id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE task (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  project_id BIGINT UNSIGNED NOT NULL,
  title VARCHAR(200) NOT NULL,
  description TEXT NOT NULL,
  task_status ENUM('TODO', 'DOING', 'DONE') NOT NULL DEFAULT 'TODO',
  priority ENUM('LOW', 'MEDIUM', 'HIGH') NOT NULL DEFAULT 'MEDIUM',
  due_at DATETIME(3) NULL,
  due_has_time TINYINT UNSIGNED NOT NULL DEFAULT 0,
  version BIGINT UNSIGNED NOT NULL DEFAULT 1,
  sort_order BIGINT NOT NULL DEFAULT 0,
  creator_id BIGINT UNSIGNED NOT NULL,
  completed_at DATETIME(3) NULL,
  created_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  updated_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  deleted_at DATETIME(3) NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uk_task_id_project (id, project_id),
  KEY idx_task_board (project_id, task_status, sort_order, deleted_at),
  KEY idx_task_due (due_at, task_status, deleted_at),
  KEY idx_task_creator (creator_id, created_at),
  CONSTRAINT ck_task_version CHECK (version >= 1),
  CONSTRAINT ck_task_due_has_time CHECK (due_has_time IN (0, 1)),
  CONSTRAINT fk_task_project FOREIGN KEY (project_id) REFERENCES project (id),
  CONSTRAINT fk_task_creator FOREIGN KEY (creator_id) REFERENCES app_user (id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE task_assignee (
  task_id BIGINT UNSIGNED NOT NULL,
  project_id BIGINT UNSIGNED NOT NULL,
  user_id BIGINT UNSIGNED NOT NULL,
  assigned_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (task_id, user_id),
  KEY idx_task_assignee_task_project (task_id, project_id),
  KEY idx_task_assignee_project_user (project_id, user_id),
  CONSTRAINT fk_task_assignee_task_project
    FOREIGN KEY (task_id, project_id) REFERENCES task (id, project_id) ON DELETE CASCADE,
  CONSTRAINT fk_task_assignee_project_member
    FOREIGN KEY (project_id, user_id) REFERENCES project_member (project_id, user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE project_label (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  project_id BIGINT UNSIGNED NOT NULL,
  name VARCHAR(48) NOT NULL,
  color VARCHAR(16) NOT NULL DEFAULT '#6B7280',
  created_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  updated_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  UNIQUE KEY uk_project_label_id_project (id, project_id),
  UNIQUE KEY uk_project_label_name (project_id, name),
  CONSTRAINT fk_project_label_project FOREIGN KEY (project_id) REFERENCES project (id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE task_label (
  task_id BIGINT UNSIGNED NOT NULL,
  project_id BIGINT UNSIGNED NOT NULL,
  label_id BIGINT UNSIGNED NOT NULL,
  PRIMARY KEY (task_id, label_id),
  KEY idx_task_label_task_project (task_id, project_id),
  KEY idx_task_label_label_project (label_id, project_id),
  CONSTRAINT fk_task_label_task_project
    FOREIGN KEY (task_id, project_id) REFERENCES task (id, project_id) ON DELETE CASCADE,
  CONSTRAINT fk_task_label_label_project
    FOREIGN KEY (label_id, project_id) REFERENCES project_label (id, project_id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE task_checklist_item (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  task_id BIGINT UNSIGNED NOT NULL,
  content VARCHAR(300) NOT NULL,
  is_done TINYINT UNSIGNED NOT NULL DEFAULT 0,
  sort_order BIGINT NOT NULL DEFAULT 0,
  created_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  updated_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  KEY idx_checklist_task_order (task_id, sort_order),
  CONSTRAINT ck_checklist_done CHECK (is_done IN (0, 1)),
  CONSTRAINT fk_checklist_task FOREIGN KEY (task_id) REFERENCES task (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE task_comment (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  task_id BIGINT UNSIGNED NOT NULL,
  user_id BIGINT UNSIGNED NOT NULL,
  content VARCHAR(4000) NOT NULL,
  edited_at DATETIME(3) NULL,
  created_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  updated_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  KEY idx_comment_task_created (task_id, created_at),
  KEY idx_comment_user_created (user_id, created_at),
  CONSTRAINT fk_comment_task FOREIGN KEY (task_id) REFERENCES task (id) ON DELETE CASCADE,
  CONSTRAINT fk_comment_user FOREIGN KEY (user_id) REFERENCES app_user (id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE notification (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  user_id BIGINT UNSIGNED NOT NULL,
  actor_id BIGINT UNSIGNED NULL,
  notification_type VARCHAR(40) NOT NULL,
  content VARCHAR(500) NOT NULL,
  target_type ENUM('PROJECT', 'TASK') NOT NULL,
  target_project_id BIGINT UNSIGNED NOT NULL,
  target_task_id BIGINT UNSIGNED NULL,
  is_read TINYINT UNSIGNED NOT NULL DEFAULT 0,
  created_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  read_at DATETIME(3) NULL,
  PRIMARY KEY (id),
  KEY idx_notification_user_read_created (user_id, is_read, created_at),
  KEY idx_notification_target (target_project_id, target_task_id),
  CONSTRAINT ck_notification_read_state CHECK (
    (is_read = 0 AND read_at IS NULL)
    OR (is_read = 1 AND read_at IS NOT NULL)
  ),
  CONSTRAINT ck_notification_is_read CHECK (is_read IN (0, 1)),
  CONSTRAINT ck_notification_target CHECK (
    (target_type = 'PROJECT' AND target_task_id IS NULL)
    OR (target_type = 'TASK' AND target_task_id IS NOT NULL)
  ),
  CONSTRAINT fk_notification_user FOREIGN KEY (user_id) REFERENCES app_user (id),
  CONSTRAINT fk_notification_actor FOREIGN KEY (actor_id) REFERENCES app_user (id),
  CONSTRAINT fk_notification_project FOREIGN KEY (target_project_id) REFERENCES project (id),
  CONSTRAINT fk_notification_task_project
    FOREIGN KEY (target_task_id, target_project_id) REFERENCES task (id, project_id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

INSERT INTO schema_migration (version, description)
VALUES (1, 'Initial TaskFlow schema');
