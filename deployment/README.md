# Local Runtime Configuration

The backend reads its JDBC settings from environment variables and does not load secrets from source files:

- `TASKFLOW_DB_URL`
- `TASKFLOW_DB_USER`
- `TASKFLOW_DB_PASSWORD`
- `TASKFLOW_JWT_SECRET` (at least 32 UTF-8 bytes; use a randomly generated local value)

Set them in the same PowerShell process that starts Tomcat. For example, use a project-owned local MySQL database on loopback and set the password from a local prompt or password manager. Do not save the real value in this repository or pass it as a command-line argument.

The health endpoint performs a `SELECT 1`. A missing URL/user returns `NOT_CONFIGURED`; a failed connection returns `DOWN`. Neither state includes the JDBC URL, user, password, exception message, or stack trace in the HTTP response. Server logs record only the SQLState and vendor code for a failed health probe.

AUTH-01/02 implement registration, login, current-user read, logout, password change, and one-time first-admin bootstrap. Protected requests check active account status, credential version, and the database-backed session. Logout revokes the current session; password change verifies the old password, increments the credential version, and revokes all existing sessions. A bootstrapped administrator can only read `/api/users/me` and update `/api/users/me/password` until the initial password is changed. Login is unavailable if `TASKFLOW_JWT_SECRET` is missing or shorter than 32 UTF-8 bytes.

After building the WAR and initializing a new project-owned database, the one-time administrator command is `.\deployment\Bootstrap-Admin.ps1`. It reads `TASKFLOW_ADMIN_USERNAME` and `TASKFLOW_ADMIN_PASSWORD` only from the current process environment, refuses a database that already has an `ADMIN`, and never echoes the password. Enter/store the initial password using a private local credential method; do not put it in a command line, source file, or repository. Clear both process variables after a successful run. The admin must change that initial password at first login.

Deploy the generated `ROOT.war` at Tomcat's root context so both clients can use `/api/health` without a context-path suffix. Keep the Tomcat HTTP connector and MySQL bound to `127.0.0.1` for local development; never expose MySQL port 3306 to the LAN. BASE-01 used a separate Tomcat base with a loopback-only connector and did not modify the installed Tomcat configuration. Later phone testing may expose only Tomcat to an isolated trusted Wi-Fi/hotspot.

`Test-Auth.ps1` changes its generated account to `DISABLED`; run it only against a disposable local database. `Run-Auth-Smoke.ps1` is the preferred isolated harness: it creates a fresh datadir under the current user's Temp directory, uses generated account/admin credentials and signing key, starts only loopback listeners, runs the AUTH-01 and AUTH-02 HTTP cases, and removes only its own random test directory after the processes exit. It does not use `D:\mysql`.

## Android Emulator (Local Only)

Use the Google Android Emulator for repeatable debugging without a connected phone. This path does not require access to the PC from a public network. It does not verify an independent TaskFlow APK or real Wi-Fi transport.

1. The Windows tool bundle on the demo PC is under `E:\开发工具\安卓开发工具`. Studio is `android-studio\bin\studio64.exe`; select the existing `Sdk` directory, not the parent folder. The Google APIs x86_64 image is under `Sdk\system-images\android-35\google_apis\x86_64`. Have the user review and accept the [Android SDK terms](https://developer.android.google.cn/studio/terms) before SDK use. Do not auto-accept license prompts or optional telemetry.
2. After consent, check `Sdk\emulator\emulator.exe -accel-check` and use Device Manager to create a phone AVD named `TaskFlow_API35` from that image. Confirm the SDK recognizes the image and that `Sdk\platform-tools\adb.exe devices -l` shows the intended emulator as `device`. Check Android has finished booting before launching TaskFlow. Do not change Windows virtualization settings automatically.
3. After building `backend/target/ROOT.war`, run the following from the repository root in PowerShell. This harness starts a disposable MySQL instance on loopback port 33307 and a dedicated Tomcat on loopback port 8081 (shutdown port 18081). Use only free ports and disposable accounts. Wait for its hold prompt, then use the PC browser at `http://127.0.0.1:8081` to register a test account and prepare a project and task.

   ```powershell
   .\deployment\Run-Auth-Smoke.ps1 -TomcatHome 'E:\开发工具\JavaWeb服务器\apache-tomcat-10.1.63' -HoldForWebCheck
   ```

4. In HBuilderX, import `mobile`, run on Android with the **standard base** and select the emulator, not another ADB device. Validate the base actually installs and launches. In the app enter `http://10.0.2.2:8081`, not `localhost` or the PC's Wi-Fi address. [Google documents this alias](https://developer.android.com/studio/run/emulator-networking-address) for the developer PC's loopback. If the Tomcat port changes, update both client addresses.
5. Check health, sign-in, task details, notifications, and that a Web task move reaches the selected project via `ws://10.0.2.2:8081/ws`. The harness fixes the browser Origin to `http://127.0.0.1:8081`; native clients without Origin are allowed. If the client sends another Origin, record it and review the dedicated test configuration instead of allowing a wildcard. Return to the hold prompt and press Enter to clean up the disposable services. Check that their ports have closed.

For client-only regression, run `npm.cmd test --prefix mobile` and `npm.cmd run test:page --prefix mobile` (the second command uses Vue from the installed `web` dependencies). For a resource-only check use `cli.exe launch app-android --project <absolute-mobile-directory> --compile true` from the HBuilderX installation. Check the actual success message and `mobile/unpackage/dist/dev/app-plus` artifacts, not just the process exit code.

## Trusted LAN Demo

The LAN demo is a separate runtime from the loopback-only smoke-test harness. Do not reuse or reconfigure an unrelated service or database.

1. Confirm that the PC and Android phone are connected to a trusted, isolated Wi-Fi network or the PC's hotspot. Confirm that client isolation is disabled for this demo. Do not use a public/untrusted network, real credentials, or real project data.
2. Run `ipconfig` and select the IPv4 address from the active Wi-Fi/hotspot adapter. Ignore disconnected adapters, VMware adapters, and loopback. Recheck the address after changing networks because DHCP may assign a different address.
3. Check the intended Tomcat port before starting Tomcat. Keep MySQL on `127.0.0.1` and do not add a MySQL LAN firewall rule. Configure a dedicated Tomcat `CATALINA_BASE` with the packaged `ROOT.war` and a connector for the selected LAN IPv4 and port. Keep the Tomcat installation directory and unrelated services unchanged.
4. If Windows Defender Firewall blocks the demo, create or enable only an inbound TCP rule for the selected Tomcat port on the **Private** profile. Restrict the remote address to the demo subnet when available. Do not enable the rule on Public/Domain profiles or expose the port through router port forwarding. Remove the temporary rule after the demo.
5. Set `TASKFLOW_WS_ALLOWED_ORIGINS` in the same process environment used to start Tomcat when a browser Origin must be allowed. The value is a comma-separated list of exact HTTP origins (scheme, host, and port, without a path). A nonblank value replaces, rather than extends, the localhost defaults. Include only origins actually used in the demo, then verify the browser and Android WebSocket handshake separately; a native Android request may omit Origin while a browser sends one.
6. In the Android app, enter `http://<PC-LAN-IPv4>:<Tomcat-port>` and confirm `/api/health` reports the expected application/database states. Then verify login and one normal task workflow. Verify WebSocket connect, subscription, and a task-move update if the APK build supports the current socket path. Record the device, network type, IP, port, outcome, and timestamp without recording tokens or passwords.
7. From the PC, verify the deployed root page and health endpoint. Verify the listening address is limited to the selected demo interface where supported and that MySQL remains loopback-only. Do not infer firewall state from a successful local request.

If the port is occupied, do not stop the existing process. Select another free Tomcat port and update the Android URL, firewall rule, and exact WebSocket Origin together. The desktop Vite server on `127.0.0.1:5173` is for development and is not the phone demo endpoint.

## Android Packaging Gate

`mobile/manifest.json` currently has an empty DCloud AppID. An installed/launched HBuilderX does not prove APK creation. APK packaging may require the user's DCloud account and may present a fee or credential/signing prompt. Stop for the user before signing in, accepting a charge, uploading code/certificates, or handling a signing key. Record the produced APK path, package identifier, version, file hash, installation result, and real-device LAN result separately. H5/static checks do not replace these gates.
