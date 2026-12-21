# TaskFlow Agent Guide

## Project Purpose

TaskFlow is a lightweight team task collaboration system for small teams of varying sizes. It is not designed for a fixed four-person product team. The four-person allocation in the course documents describes only the current student implementation team.

The core workflow is:

`Create project -> invite members -> create and assign tasks -> move tasks on the board -> discuss and receive notifications -> review progress`

## Product Boundary

### P0: Required for the course demonstration

- Account registration, login, profile editing, and password change.
- Personal task overview.
- Project creation, settings, archiving, and member management.
- Task creation and editing, with multiple assignees, due date, priority, and project labels.
- Fixed three-column board: TODO, DOING, DONE; status changes, ordering, filtering, and undo.
- Checklist items and task comments, including @mentions.
- Project-level real-time updates and online presence.
- In-app notifications and unread counts.
- Basic administrator pages for account status and project overview.
- A minimal AI feature that calls a third-party AI API and displays the result in the system. Keep its purpose narrow and relevant to task collaboration; do not make AI the main product workflow.
- A runnable mobile client built with uni-app.

### P1: Only after P0 acceptance

- Project statistics.
- Scheduled due and overdue reminders.
- Invitation links or QR codes.
- Notification grouping, activity logs, and keyboard shortcuts.

### P2: Out of scope for this course version

- Custom board columns, Gantt charts, task dependencies, offline editing, attachments, rich-text descriptions, subtasks with separate assignees, and third-party login.
- Redis, microservices, message queues, Elasticsearch, and distributed locks.

## Product Rules

- Project membership is determined by project needs; do not impose a four-member cap.
- Enforce permissions on the backend. Frontend visibility is not a security boundary.
- Use HTTP APIs for writes. Use the course-template-compatible Java WebSocket endpoint with JSON events for downstream real-time updates unless the instructor explicitly approves a Spring/STOMP stack.
- Persist successful writes before broadcasting events.
- Use task versions for optimistic concurrency control and reject stale updates.
- Keep P0 scope small enough to finish and demonstrate. Do not start P1 work before P0 acceptance.
- Do not claim a feature is implemented or tested based only on this design guide.

## Course-Aligned Technology Baseline

Choose technologies that visibly exercise the course requirements and fit the supplied starter template:

| Layer | Baseline | Notes |
|---|---|---|
| Web frontend | Vue 3, HTML, CSS, JavaScript, Element Plus, Vite | Use Vue Router, Pinia, and Axios where needed; keep the UI close to the accepted prototype |
| Backend | Java, Servlet, JDBC, MVC, Maven, Tomcat | Follow the supplied template's Java, Servlet API, and Tomcat versions. Use JDBC prepared statements and a connection pool if the template already provides one |
| Database | MySQL 8.0 | Keep versioned schema/seed SQL in the repository and document the data dictionary |
| Mobile | uni-app with Vue 3, built and demonstrated as a mobile app | Mobile is a required course item; H5 alone should not be treated as proof of mobile delivery unless the instructor approves |
| AI integration | JDK `HttpClient` from the backend to a third-party AI API | Keep API credentials in environment configuration, never in source control; return a narrow task-related response to the UI |
| API collaboration | Apifox or Postman collections and an API contract | Use this instead of relying on Spring-only tooling |
| Testing | JUnit 5 where compatible with the template, plus API and UI acceptance cases | Record environment, inputs, expected results, actual results, and defects |
| Source control | Git with a public course repository and a recorded repository URL | Each member should contribute through the shared repository |

Do not select Spring Boot, MyBatis-Plus, STOMP, or Knife4j as the default course stack unless the instructor confirms that the supplied Servlet/JDBC learning objective can be replaced. Use the standard Java WebSocket API supported by the selected Tomcat template and a small JSON event contract. The prior proposal's Spring Boot/STOMP stack therefore needs synchronization before implementation.

## Current Course-Team Allocation

| Owner | Responsibility |
|---|---|
| Member A, team lead | Backend foundation, authentication and authorization, project/member/task APIs, task state machine, optimistic locking, backend integration |
| Member B | Java WebSocket endpoint, JSON real-time events, comments and @mention parsing, notifications, administrator APIs, minimal third-party AI API integration, API documentation, deployment |
| Member C | Web frontend, board and task detail, project/admin pages, WebSocket client, minimal AI interaction page, P1 statistics if P0 is accepted |
| Member D | uni-app mobile client, mobile integration, test cases and defect tracking, demo materials, report coordination |

Owners coordinate across boundaries where a feature needs more than one layer. The named owner is accountable for integration and acceptance, not the sole contributor.

## Working Method

1. Read `status.md` before beginning work.
2. Work on one acceptance task at a time.
3. Preserve the accepted product boundary and report any scope conflict before changing it.
4. For implementation work, inspect the existing source and identify the actual runtime before editing.
5. Record evidence separately for design, implementation, tests, and demonstration.
6. Update `status.md` with the stopping point, current task, acceptance criteria, and evidence.

## Source-of-Truth Order

1. User's latest explicit decisions.
2. `status.md` for current stage and accepted decisions.
3. This file for product boundaries and collaboration rules.
4. `TaskFlow-需求分析与方案设计.md` for course requirement traceability and the current architecture baseline.
5. `TaskFlow-功能设计.md` for detailed interaction and business rules.
6. `TaskFlow-开题方案-修订版.md` for course plan and milestones until its architecture sections are synchronized.

If TaskFlow documents conflict, use the newest user decision, then `status.md`, then this guide and `TaskFlow-需求分析与方案设计.md`. For detailed interaction rules, use `TaskFlow-功能设计.md` unless the user has made a newer explicit decision.
