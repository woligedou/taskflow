# TaskFlow

TaskFlow is a course project using Servlet/JDBC MVC, Vue 3, MySQL, and uni-app. The current application includes account and administrator workflows, project membership, task boards and editing, comments, notifications, and Web/mobile client workflows. Android APK creation and real-device LAN acceptance are still pending.

## Local Build

On this configured PC, double-click `TaskFlow.exe` in the project root to start the local services when needed and open the packaged Web application on port 8082. Keep it alongside `deployment` and `backend`; it is not a portable standalone installer. Rebuild the launcher with `pwsh.exe -NoProfile -File deployment/Build-Launcher.ps1`. Rebuild Web and WAR after frontend edits to update the packaged page.

Double-click `TaskFlow.exe` in the project root to start the local demo and open `http://127.0.0.1:8082/`. Keep the EXE beside the `deployment` directory; it is a launcher for this configured computer, not a standalone installer. It uses Windows PowerShell with process-only execution policy and does not change machine policy. Repeated launches reuse a healthy backend. To stop services, run `TaskFlow.exe --stop`. Build the launcher from its source with `deployment/Build-Launcher.ps1` (Windows .NET Framework compiler).

For the configured Windows demo environment, run `pwsh.exe -NoProfile -File .\deployment\Start-Local.ps1` from the project root. Open `http://127.0.0.1:8082/` and register an account. This starts a dedicated loopback MySQL on 33308 and Tomcat on 8082 using the existing WAR. Demo data and Windows-user-encrypted secrets persist under `%LOCALAPPDATA%\TaskFlowDemo`; this is not the disposable smoke-test database. Stop only these recorded processes with `pwsh.exe -NoProfile -File .\deployment\Stop-Local.ps1`. PowerShell 7 is required for these scripts' UTF-8 installation paths. The Vite development proxy defaults to 8082; override `TASKFLOW_BACKEND_URL` before starting Vite for another backend.

Use Java 17 or newer, Maven 3.9.16, Node.js 22.23.3, and npm 10.9.9.

```powershell
Push-Location web
npm.cmd ci
npm.cmd run build
Pop-Location
mvn -f backend\pom.xml package
```

The Vue build is written to the ignored `web/dist` directory and Maven packages it into `backend/target/ROOT.war`; deploy it as `ROOT.war` in Tomcat so the desktop page and `/api/health` are served from the host root, matching the mobile client's editable base URL. During development, run the local backend on port 8082 and then start Vite on port 5173; Vite proxies `/api` and `/ws` to Tomcat. Check that a port is free before starting a service; do not stop an unrelated process to make a port available.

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

## AI Proxy

The P0 AI endpoint is `POST /api/ai/ask` with `{ "question": "..." }`. The backend uses an OpenAI-compatible chat-completions request, but does not select a concrete vendor or model in source control. Set `TASKFLOW_AI_ENDPOINT`, `TASKFLOW_AI_MODEL`, `TASKFLOW_AI_API_KEY`, and optionally `TASKFLOW_AI_TIMEOUT_MS`, `TASKFLOW_AI_MAX_TOKENS`, and `TASKFLOW_AI_REASONING_EFFORT` in the same Tomcat process environment.

- Endpoint normalization: a bare origin (`http://127.0.0.1:11434`) or `/v1` base URL is automatically completed to `/v1/chat/completions`.
- Timeout and tokens: `TASKFLOW_AI_TIMEOUT_MS` defaults to `60000` and accepts `250`–`180000` ms (the previous hard cap of 30s is removed). `TASKFLOW_AI_MAX_TOKENS` defaults to `1024` (`32`–`4096`).
- Reasoning models: `TASKFLOW_AI_REASONING_EFFORT` (`none`/`minimal`/`low`/`medium`/`high`) is sent only when set. For Ollama thinking models served on `/v1/chat/completions` (e.g. Qwen3/Qwen3.5), Ollama 0.40.x ignores `think: false`; set `reasoning_effort` to `none` (or `TASKFLOW_AI_REASONING_EFFORT=none`) so tokens go to `message.content` instead of `message.reasoning`. Leading `<think>...</think>` blocks are stripped; empty `content` never falls back to internal `reasoning` text and returns `502/AI_UPSTREAM_ERROR`.
- API key: non-loopback endpoints require `TASKFLOW_AI_API_KEY` and always send `Authorization: Bearer ...`. Loopback endpoints (`127.*`, `localhost`, `::1`) may omit the key (no `Authorization` header is sent).
- Local Ollama auto-setup: `deployment/Start-Local.ps1` automatically wires a local Ollama model when Ollama is installed and `TASKFLOW_AI_ENDPOINT` is not already set by the caller (or in DPAPI `secrets.dpapi.json` via `aiEndpoint`/`aiModel`/`aiKey`). It starts `ollama serve` on `127.0.0.1:11434` with `OLLAMA_KEEP_ALIVE=60m` (resolving model storage from `-OllamaModelsDir`, `$env:OLLAMA_MODELS`, an existing `E:\Ollama\models`, or the default user store), injects `TASKFLOW_AI_*` defaults (`reasoning_effort=none`, timeout 90s), and pre-warms the model so the first click is fast. Pass `-DisableLocalAi` (or pre-set `TASKFLOW_AI_ENDPOINT` to a mock endpoint) for `unconfigured`/mock smoke runs. `deployment/Stop-Local.ps1` stops all recorded processes (Tomcat, Ollama, MySQL).
- Failures: missing or invalid configuration returns `AI_UNAVAILABLE`; timeout and upstream failures are normalized without exposing the key, raw response, `reasoning`, or stack trace. `deployment/Test-AI.ps1` accepts optional `-Token` to reuse an existing session token instead of registering a smoke account.

The detailed local and real-device checklist is in `deployment/README.md`. A loopback smoke test or H5 preview is not evidence of APK installation or phone-to-PC connectivity.
