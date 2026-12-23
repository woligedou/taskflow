# Database Setup

## Baseline

- MySQL Community Server 9.7.4.1 LTS.
- MySQL Connector/J 26.10.0, locked by Maven during BASE-01.
- InnoDB, `utf8mb4`, `utf8mb4_0900_ai_ci`.
- The application connects to MySQL through loopback on the host PC. Do not expose port 3306 to the LAN.

The Windows executable's `mysqld --version` reports `9.7.4`; its startup log reports the full update version `9.7.4.1`.

## Initial Database

`schema.sql` is a one-time bootstrap for a new, empty, project-owned database. It does not create the database itself and must not be run against the pre-existing `D:\mysql` data directory.

1. Create a new empty database named `taskflow` with character set `utf8mb4` and collation `utf8mb4_0900_ai_ci`.
2. Configure a local MySQL login path with `mysql_config_editor`; enter the password only at its prompt. Keep the login-path file outside the repository:

   ```powershell
   & '<path-to-mysql_config_editor.exe>' set --login-path=taskflow `
     --host=127.0.0.1 --port=3306 --user=<database-user> --password
   ```

3. From PowerShell, pipe the UTF-8 schema file to the CLI so a non-ASCII workspace path does not need to be opened by the MySQL client's `SOURCE` command:

   ```powershell
   Get-Content -Raw -Encoding UTF8 -LiteralPath '<absolute-workspace-path>\database\schema.sql' |
     & '<path-to-mysql.exe>' --login-path=taskflow --default-character-set=utf8mb4 `
       --protocol=TCP --host=127.0.0.1 --port=3306 --database=taskflow
   ```

4. Confirm `SELECT VERSION();`, `SELECT version, description, applied_at FROM schema_migration;`, and `SHOW TABLES;`.
5. The expected initial migration row is version `1`, `Initial TaskFlow schema`.

The script intentionally has no `IF NOT EXISTS`. A second run reports existing-table errors and a duplicate migration-version error instead of appearing to upgrade a schema it cannot repair; the tested table count and version row remained unchanged. The interactive MySQL client may continue reading later statements after a SQL error, so retain the complete output and do not treat a partial first run as recoverable by rerunning the file. If a first run fails partway, stop. For a disposable test database, create a new empty database after investigating the failure. For a database containing user data, take a verified backup and use a separately reviewed migration; never drop or reset the database as a shortcut.

## Schema Changes

After version 1, do not edit and replay `schema.sql` on an existing database. Add an ordered migration such as `V002__add_task_field.sql`, review it against the current schema, back up the project database, and record its version in `schema_migration` only after the migration succeeds. MySQL DDL can implicitly commit, so a failed migration may need a corrective migration or a restore from backup; do not assume the whole file rolled back.

## First Administrator

The schema contains no seeded administrator and no default password. The executable one-time local bootstrap is `deployment/Bootstrap-Admin.ps1`. Set `TASKFLOW_ADMIN_USERNAME` and `TASKFLOW_ADMIN_PASSWORD` only in the current PowerShell process using a private local credential-entry method, then run the script after building the WAR. It reads credentials only from that process environment, acquires the MySQL named lock `taskflow.admin.bootstrap`, and refuses to run when an `ADMIN` already exists. It creates a BCrypt password hash, sets `must_change_password=1`, commits, and releases the lock. It never prints the password or persists it in this repository. The first login is restricted to `GET /api/users/me` and `PUT /api/users/me/password` until the password is changed.

## Integrity Boundaries

Composite foreign keys prevent assigning a task to a non-member and prevent linking a task to a label from another project. Notification task targets must match their project ID. Service code must still enforce authorization, active membership/account state, project archive/deletion behavior, task soft deletion, and optimistic-version checks. Foreign keys do not replace those rules.

Project deletion is represented by `project_status='DELETED'` plus `deleted_at`; task deletion is represented by `task.deleted_at`. Normal application reads must exclude deleted projects and tasks. These are soft deletes and do not cascade. Before removing a project member, one service transaction must remove that member's task-assignee rows and then the membership row.

## PRE-03 Verification

On 2026-12-22, the Windows package identified as MySQL 9.7.4.1 started in an isolated temporary datadir and reported update version `9.7.4.1`; the SQL `VERSION()` value is `9.7.4`. The test instance listened only on `127.0.0.1:33306`; it was stopped after testing, no Windows service was registered, the disposable datadir was removed, and `D:\mysql` was not used.

- `schema.sql` initialized a new empty database, created 12 tables and one version-1 migration row with no DDL warnings.
- Valid same-project task assignment, label association, project/task notification targets, and a valid session insert succeeded.
- Cross-project/non-member assignment, cross-project label, mismatched notification task/project, invalid notification target shape, inconsistent deleted-project state, expired session, and incomplete session-revocation state were rejected by foreign keys or CHECK constraints.
- A task update with the current version matched one row and advanced version 1 to 2; retrying with stale version 1 matched zero rows.
- Re-running the initial schema produced expected duplicate-object/version errors; the table count remained 12 and the migration row remained version 1.

This verifies SQL behavior in an isolated MySQL test instance only. It does not verify the Java JDBC driver, servlet authorization/session implementation, first-admin command, group review, or the instructor's runtime.
