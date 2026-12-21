# TaskFlow Status

## Current Stage

**Step 4: Development sequencing and implementation preflight**

The requirements and solution baseline are sufficient to sequence implementation. The 20-workday phase plan is recorded in `TaskFlow-开发周期与任务排序.md`. This remains planning work: no application source code, runnable build, or test evidence has been reviewed or accepted in this workspace.

## Stopping Point

- The product is defined as a lightweight task collaboration system for teams of varying sizes.
- Four-person roles describe the current course implementation team only; they do not limit the number of members in a TaskFlow project.
- Web and uni-app mobile clients share one backend and database.
- No rented server is required for the course demo: a team PC hosts Tomcat and MySQL; the phone connects over the same Wi-Fi or the PC's hotspot using the PC's LAN IP.
- P0 includes a minimal third-party AI API feature because the course task book marks AI integration as required.
- Current documents are design proposals, not proof of completed implementation.

## Technology Stack Baseline

| Layer | Selected baseline | Requirement fit |
|---|---|---|
| Web frontend | Vue 3, HTML, CSS, JavaScript, Element Plus, Vite; Vue Router, Pinia, Axios as needed | Uses the named course frontend technologies and supports prototype-driven UI |
| Backend | Java, Servlet, JDBC, MVC, Maven, Tomcat | Makes the Servlet/JDBC course learning objective visible; match Java, Servlet API, and Tomcat versions to the supplied starter template |
| Database | MySQL 8.0 | Supports required relational schema, ER design, data dictionary, and SQL deliverables |
| Mobile | uni-app with Vue 3; demonstrate a mobile app build | Mobile is explicitly required; H5-only delivery needs instructor approval |
| AI | Backend Java `HttpClient` calling a third-party AI API | Keeps credentials off the frontend and satisfies the required API integration |
| API/testing tools | Apifox or Postman; JUnit 5 for Java logic | Supports API collaboration and recorded functional test cases |
| Source control | Git and a public course repository | Required by the task book; include the repository URL in the report |

This is a course-compliance baseline, not an implementation claim. Do not use Spring Boot, MyBatis-Plus, or Knife4j as defaults until the instructor confirms they are acceptable substitutes for the course's Servlet/JDBC objective. The current proposal still lists those technologies and must be synchronized before implementation.

## Product Definition

TaskFlow supports project membership, task assignment, board-based progress tracking, discussion, notifications, and cross-device updates. The primary user workflow is:

`Create project -> invite members -> create and assign tasks -> update board status -> discuss and receive notifications -> review progress`

### Product Roles

- System administrator: manages user availability and views project summaries.
- Project owner: manages a project, its members, labels, and settings.
- Project member: views project work and participates according to task permissions.
- Task assignee: one or more project members responsible for a task.

Project size is not fixed to four people. A task may have up to five assignees under the current design.

## Feature Allocation

| Feature area | Priority | Owner | Supporting roles | Acceptance evidence |
|---|---|---|---|---|
| Authentication, profile, password, backend authorization | P0 | Member A | C: web UI; D: mobile UI and tests | Register/login/password flows work; protected APIs reject unauthorized access |
| Project, membership, labels, task CRUD, assignees, checklist | P0 | Member A | C: web UI; D: mobile UI and tests | Core records persist; permission and validation cases pass |
| Board status, ordering, optimistic locking | P0 | Member A | B: update events; C: web board; D: mobile board/tests | Concurrent stale update is rejected; successful change is reflected on clients |
| Java WebSocket JSON events, presence, real-time updates | P0 | Member B | A: backend events; C: web client; D: mobile integration | Two clients observe a saved change; reconnect refreshes a full snapshot |
| Comments, @mentions, notifications, unread count | P0 | Member B | A: persistence/auth; C: web UI; D: mobile UI/tests | Comment and mention create the expected notifications without self-notification |
| Minimal third-party AI API feature | P0 | Member B | C: web interaction UI; D: test and demo | User submits a task-related question and sees a response from the configured API; missing/failed configuration is handled clearly |
| Administrator user controls and project overview | P0 | Member B | A: authorization; C: web pages; D: tests | Admin-only actions work; non-admin access is denied |
| uni-app mobile client | P0 | Member D | A/B: APIs and real-time support; C: shared behavior review | Android App or the agreed mobile build runs login, task, board, and notification flows |
| Integration tests, defect tracking, demo and report coordination | P0 | Member D | All members provide module evidence | Test cases and outcomes are recorded; demo path is reproducible; report reflects implemented behavior |
| Project statistics | P1 | Member C | A: query API; D: verification | Start only after all P0 acceptance criteria pass |
| Due reminders, invites, activity log, shortcuts | P1 | Member B / C by feature | A/D as needed | Schedule and capacity permit after P0 acceptance |

## Requirements and Solution Design

The detailed requirements traceability, 9-module workload breakdown, Servlet/JDBC MVC architecture, LAN-only deployment, data model, API boundaries, real-time protocol, team allocation, and acceptance scenarios are recorded in `TaskFlow-需求分析与方案设计.md`.

## Step 3 Acceptance Criteria

- Course constraints and TaskFlow product requirements are separated and traceable.
- The 4-person implementation plan contains at least 8 functional modules with at least 4 ordinary functions per module.
- Mandatory Git, AI API, and mobile deliverables are in P0.
- Architecture matches the Servlet/JDBC course-aligned stack; real-time communication has a non-Spring design.
- Each requirement has a test or demonstration path, and no unverified result is marked passed.

## Step 4 Acceptance Criteria

- Implementation dependencies and phase exit criteria are recorded.
- The four-person work allocation includes integration responsibilities.
- Course-required Git, AI API, and mobile delivery remain in P0.
- Open preflight decisions are listed separately from completed planning work.
- No implementation or test result is claimed without evidence.

## Open Decisions / Risks

- Confirm which third-party AI platform and API credential arrangement will be used. Keep credentials out of source control.
- Confirm the required mobile delivery target with the instructor; the current plan targets uni-app and should demonstrate a runnable mobile build, not only desktop web.
- The task book names a Servlet/JDBC starter in the course objectives and marks the standalone Servlet/JDBC framework option as optional later. The conservative baseline is Servlet + JDBC; confirm exact versions against the supplied starter template.
- Confirm whether the current P0 scope is achievable within the actual course schedule before beginning implementation.

## Next Task

Obtain and inspect the course starter template, synchronize conflicting technology sections in `TaskFlow-开题方案-修订版.md` and `TaskFlow-功能设计.md`, then approve the API v1/SQL baseline and record the AI/mobile delivery decisions. Only after this preflight should application code production begin.

## Evidence

- Planning inputs: `TaskFlow-开题方案-修订版.md`, `TaskFlow-功能设计.md`, and the supplied course task book/report template.
- Development sequencing: `TaskFlow-开发周期与任务排序.md` (20-workday estimate; calendar dates not yet assigned).
- Implementation evidence: none recorded.
- Test evidence: none recorded.
