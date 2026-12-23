# TaskFlow

TaskFlow is a course project using Servlet/JDBC MVC, Vue 3, MySQL, and uni-app. The current application includes account and administrator workflows, project membership, task boards and editing, comments, notifications, and Web/mobile client workflows. Android APK creation and real-device LAN acceptance are still pending.

## Local Build

Use Java 17 or newer, Maven 3.9.16, Node.js 22.23.3, and npm 10.9.9.

```powershell
Push-Location web
npm.cmd ci
npm.cmd run build
Pop-Location
mvn -f backend\pom.xml package
```

The Vue build is written to the ignored `web/dist` directory and Maven packages it into `backend/target/ROOT.war`; deploy it as `ROOT.war` in Tomcat so the desktop page and `/api/health` are served from the host root, matching the mobile client's editable base URL. During development, run Tomcat on port 8080 and then start Vite on port 5173; Vite proxies `/api` and `/ws` to Tomcat. Check that a port is free before starting a service; do not stop an unrelated process to make a port available.

## Database Configuration

The backend reads `TASKFLOW_DB_URL`, `TASKFLOW_DB_USER`, `TASKFLOW_DB_PASSWORD`, and `TASKFLOW_JWT_SECRET` from its process environment. The JWT key must contain at least 32 UTF-8 bytes. No connection details or keys are stored in source control. The health endpoint runs only `SELECT 1` and returns `UP`, `NOT_CONFIGURED`, or `DOWN` without returning the JDBC exception or credentials.

With Tomcat running, verify the response contract using `.\deployment\Test-Health.ps1 -ExpectedDatabase UP`. Use `NOT_CONFIGURED` with the database environment variables absent, or `DOWN` while MySQL is unavailable.

Create a project-owned empty database and initialize it with `database/schema.sql` by following `database/README.md`. Never use the pre-existing `D:\mysql` data directory for a smoke test.

For AUTH-01/02 integration verification, use only an isolated disposable database. `.\deployment\Run-Auth-Smoke.ps1 -TomcatHome <Tomcat-10.1.63-path>` creates and removes a temporary MySQL datadir/Tomcat base, binds only to loopback, and runs the health and authentication HTTP checks. It must not be pointed at a course or personal database.

The first administrator is created once with `.\deployment\Bootstrap-Admin.ps1` after the WAR is built and a new project-owned database is initialized. It reads `TASKFLOW_ADMIN_USERNAME` and `TASKFLOW_ADMIN_PASSWORD` from the current process environment, rejects an existing administrator, and requires a password change at first login. Never store those values in the repository or pass the password on a command line.

## Android Client

Open the `mobile` directory in HBuilderX. The client accepts an editable backend URL and checks `/api/health`. APK creation, installation, and phone-to-PC LAN connectivity are separate acceptance gates. The AppID is currently empty; do not claim an APK exists until HBuilderX produces and verifies one.

## Trusted LAN Demo

For a demo, use the same trusted, isolated Wi-Fi or PC hotspot for the PC and phone. Identify the active Wi-Fi adapter's IPv4 address with `ipconfig`; do not use a VMware adapter address. Deploy the packaged `ROOT.war` at Tomcat's root context. Configure the mobile backend URL as `http://<PC-LAN-IPv4>:<Tomcat-port>` with no extra context path. Use a dedicated Tomcat base and a port confirmed to be free.

Expose only the Tomcat HTTP port to the trusted demo network. Any Windows Defender Firewall inbound rule must be limited to the Private profile and, where possible, the demo subnet. Do not change firewall rules for this project without reviewing the active network profile and port first. Keep MySQL bound to `127.0.0.1`; never open 3306 to the phone or LAN. Keep Vite on loopback for development; phone demos use the Web assets packaged into `ROOT.war`.

WebSocket browser handshakes validate `Origin`. When `TASKFLOW_WS_ALLOWED_ORIGINS` is set, it replaces the default list; supply exact comma-separated origins such as the deployed `http://<PC-LAN-IPv4>:<Tomcat-port>`. Verify the actual browser and APK handshakes instead of assuming both platforms send the same Origin header. Use only test accounts and data on the isolated network; do not use a public or untrusted Wi-Fi network or expose a port to the internet.

The detailed local and real-device checklist is in `deployment/README.md`. A loopback smoke test or H5 preview is not evidence of APK installation or phone-to-PC connectivity.
