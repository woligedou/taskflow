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

   The disposable Tomcat defaults to the exact browser origin `http://127.0.0.1:<Tomcat-port>`. If an Android runtime sends another Origin, pass the exact comma-separated origins before Tomcat starts, for example `-WebSocketAllowedOrigins "http://127.0.0.1:8081,http://localhost"`. This test-only setting replaces the default list for that disposable process; never use a wildcard.

4. In HBuilderX, import `mobile`, run on Android with the **standard base** and select the emulator, not another ADB device. Validate the base actually installs and launches. In the app enter `http://10.0.2.2:8081`, not `localhost` or the PC's Wi-Fi address. [Google documents this alias](https://developer.android.com/studio/run/emulator-networking-address) for the developer PC's loopback. If the Tomcat port changes, update both client addresses.
5. Check health, sign-in, task details, notifications, and that a Web task move reaches the selected project via `ws://10.0.2.2:8081/ws`. Native clients without Origin are allowed; if the runtime sends an Origin, record it and include only that exact value in the harness parameter before starting Tomcat. Return to the hold prompt and press Enter to clean up the disposable services. Check that their ports have closed.

For client-only regression, run `npm.cmd test --prefix mobile` and `npm.cmd run test:page --prefix mobile` (the second command uses Vue from the installed `web` dependencies). For a resource-only check use `cli.exe launch app-android --project <absolute-mobile-directory> --compile true` from the HBuilderX installation. Check the actual success message and `mobile/unpackage/dist/dev/app-plus` artifacts, not just the process exit code.

## AI Proxy Smoke

The AI proxy uses an OpenAI-compatible endpoint configured in the same Tomcat process with `TASKFLOW_AI_ENDPOINT` and `TASKFLOW_AI_MODEL` plus `TASKFLOW_AI_API_KEY` (required for non-loopback hosts; optional for `127.*`/`localhost`/`::1`), and optional `TASKFLOW_AI_TIMEOUT_MS` (default 60000, clamped to 250–180000 ms), `TASKFLOW_AI_MAX_TOKENS` (default 1024, 32–4096), and `TASKFLOW_AI_REASONING_EFFORT` (`none`/`minimal`/`low`/`medium`/`high`, sent only when set). Bare endpoints or `/v1` base URLs are normalized to `/v1/chat/completions`.

When `Start-Local.ps1` runs without caller-supplied `TASKFLOW_AI_ENDPOINT` and without `-DisableLocalAi`, it auto-configures a local Ollama model (`127.0.0.1:11434/v1/chat/completions`, `reasoning_effort=none`, timeout 90s) if Ollama is installed, starts `ollama serve` with `OLLAMA_KEEP_ALIVE=60m` and the resolved model directory (`-OllamaModelsDir` → `$env:OLLAMA_MODELS` → `E:\Ollama\models` when present → default store), and pre-warms the model after Tomcat health turns UP. On Ollama 0.40.x `/v1/chat/completions`, `think:false` is ignored by thinking models while `reasoning_effort:"none"` disables thinking; responses that contain only `message.reasoning` and blank `content` fail safely with `502 AI_UPSTREAM_ERROR` rather than leaking chain-of-thought.

Use `deployment/Test-AI.ps1` against a disposable local mock to check `unconfigured`, `success`, `upstream`, and `timeout` modes (pass `-BaseUrl`, and either `-Username`/`-Password` or an existing `-Token` to skip registering a new user). Do not put a real key in a command line, file, log, or test fixture; for cloud keys on a local demo machine, store DPAPI-encrypted `aiKey` (plus plain `aiEndpoint`/`aiModel`) inside `%LOCALAPPDATA%\TaskFlowDemo\secrets.dpapi.json` so `Start-Local.ps1` decrypts it into the Tomcat process environment without touching Git or command lines.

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

### Local Packaging Environment Check (2026-12-23)

This was a read-only environment audit, not a local APK build. It covered the project, `E:\开发工具`, `E:\hbuliderx`, common per-user Android/Gradle locations, and relevant PATH/environment settings. Unrelated drives were not exhaustively searched.

| Item | Observed state | Local build implication |
|---|---|---|
| HBuilderX | 5.39; the local-packaging submenu exposes Generate local App resources and Android/iOS guides | The menu does not itself provide a complete native APK build environment |
| App resources | `mobile/unpackage/dist/build/app-plus/manifest.json` reports TaskFlow, AppID `__UNI__0CBEE0F`, Vue 3, compiler 5.39 | Resource generation and native APK assembly remain separate steps |
| Android Studio | Installed at `E:\开发工具\安卓开发工具\android-studio` | IDE available; its embedded JBR is Java 25, not proof of Gradle compatibility |
| Java | PATH/JAVA_HOME use Java 26; HBuilderX includes Corretto 17.0.12 at `plugins/amazon-corretto` | A JDK 17 candidate is already available; choose the build JDK after checking the offline template's AGP/Gradle requirements, without changing the Studio runtime |
| Android SDK | `E:\开发工具\安卓开发工具\Sdk` has command-line tools, platform-tools, emulator and API 30/35 system images; `platforms` and `build-tools` are absent | Emulator images do not supply the compile platform or APK build tools |
| Gradle/AGP | No Gradle command on PATH, default user `.gradle` directory, project wrapper or native Gradle project found in the inspected locations | Obtain the offline template first, then use its compatible wrapper/AGP versions; global Gradle is not inherently required |
| DCloud offline SDK | No offline SDK/template/AAR set found in the inspected tool and project directories | Obtain an official offline SDK compatible with compiler/runtime 5.39 before configuring a native project |
| AppKey/native config | No AppKey metadata or `dcloud_control.xml` found in the inspected source/native resources; `nativeResources` has no files | AppID is present but does not establish offline AppKey/native configuration readiness |
| Signing | No project signing arrangement verified; private keys/passwords were not searched or read | Confirm the offline template's supported demo signing and AppKey binding before signing; do not infer these from the cloud job |

Conclusion: local APK generation is possible in principle but is not ready in the inspected environment. Next, select the matching official offline SDK/template, confirm its JDK/Gradle/AGP/compile SDK/build-tools requirements, then obtain approval before installing missing components or creating/configuring signing material. Do not run arbitrary upgrade or SDK license-acceptance commands as part of this audit. No components, SDK packages, licenses, certificates, network settings or cloud jobs were changed.

### Local Build Tool Installation (2026-12-24)

Following the user's installation request, the compile platform and build tools were installed into the existing E-drive SDK, and the official Gradle distribution was downloaded and extracted. The earlier read-only audit above describes the state before this installation.

| Component | Installed path / version |
|---|---|
| Build JDK | Existing HBuilderX `E:\开发工具\uni-app安卓开发\HBuilderX\plugins\amazon-corretto`, Corretto 17.0.12 |
| Compile platform | `E:\开发工具\安卓开发工具\Sdk\platforms\android-36`, API 36 revision 2 |
| Build tools | `E:\开发工具\安卓开发工具\Sdk\build-tools\36.0.0` |
| Gradle | `E:\开发工具\安卓本地打包\gradle-8.14.3` |
| Gradle cache | `E:\开发工具\安卓本地打包\Gradle缓存` (initialized during the version check) |

Gradle's archive SHA-256 matched the official checksum: `bd71102213493060956ec229d946beee57158dbd89d0e62b91bca0fa2c5f3531`. No global/user environment variable, Studio runtime, SDK license, signing key or cloud job was changed.

From the repository root, check the tool files without changing the environment:

```powershell
.\deployment\Enter-Android-Build.ps1 -CheckOnly
```

Enable the build tools for the current PowerShell window only:

```powershell
.\deployment\Enter-Android-Build.ps1
java -version
gradle --offline --no-daemon --version
```

Close that window to discard the environment selection. The script supports `-JavaHome`, `-AndroidSdk`, `-GradleHome` and `-GradleUserHome` overrides for other machines. It checks JDK 17 and the required files but does not install packages, accept licenses or assert that a native APK is ready. Do not change Android Studio's embedded runtime to this JDK.

If Windows PowerShell refuses to load the reviewed local script, start a dedicated build window from the repository root with a process-only execution policy. This does not change the user's or machine's permanent policy:

```powershell
powershell.exe -NoProfile -NoExit -ExecutionPolicy Bypass -File .\deployment\Enter-Android-Build.ps1
```

Verified after installation: Gradle `--offline --no-daemon --version` started successfully as 8.14.3 on Corretto 17.0.12; `aapt2 version` reported 2.20-13193326; `apksigner version` reported 0.9. `zipalign` aligned and checked a temporary ZIP successfully (the temporary files were removed). Its `-h` invocation printed usage but returned nonzero, so the actual ZIP operation, not that exit code, is the runtime evidence. PowerShell parsing, check-only environment preservation, repeatable PATH selection, incompatible JDK/missing-SDK rejection before environment mutation, and Windows PowerShell 5.1 check-only compatibility passed. Windows PowerShell's default and process `RemoteSigned` policies refused script execution; the explicitly approved process-only `Bypass` check succeeded. No permanent execution policy was changed. These are tool smoke checks, not a native Gradle project build or APK signing/alignment acceptance.

The current [DCloud native integration guide](https://nativesupport.dcloud.net.cn/AppDocs/usesdk/android.html) explicitly specifies compile SDK 36, build-tools 36.0.0, Gradle 8.14.3 and Android Gradle Plugin 8.12.0 for the updated 16 KB-aligned toolchain. The actual matching SDK template must still be inspected before freezing native project settings; some older examples on the same page use older versions. AGP and its Maven dependencies have not yet been downloaded or build-tested.

The [official DCloud Android SDK download page](https://nativesupport.dcloud.net.cn/AppDocs/download/android.html) lists SDK **5.39.2026120809**, matching the installed HBuilderX version. Its published download is [the Baidu share](https://pan.baidu.com/s/1AFjLggD7g6ue0iKgZ8yVyA?pwd=jrrb), extraction code `jrrb`. Download that archive manually and place it in `E:\开发工具\安卓本地打包`; no Baidu sign-in, third-party mirror or guessed direct URL was used. After obtaining it, inspect the included native project/AARs, configure TaskFlow resources and the DCloud AppKey bound to the actual package/signing identity, then resolve AGP dependencies and verify a local APK. AppKey/account and signing decisions remain user-controlled. No private signing key has been created.

Installing the APK build tools does not deploy the Java/MySQL backend or remove the phone's need to reach the computer over the demo LAN.

An existing cloud-release APK is now present at `mobile/unpackage/release/apk/__UNI__0CBEE0F__20261223221936.apk` (14,866,287 bytes). Its existence is not local-build evidence; package/signature/hash/install and physical-device LAN acceptance are separate checks.

The user signed in to DCloud and obtained AppID `__UNI__0CBEE0F`, saved in `mobile/manifest.json`. Check that packaging uses `cn.taskflow.mobile`: the observed HBuilderX default was `uni.app.UNI0CBEE0F` despite the manifest package setting. The user approved Android APK, the public test certificate, quick packaging and no charges, then subsequently submitted packaging themselves. At 2026-12-23 22:21:34 local, HBuilderX showed the 22:19:36 job queued at position 134, with an estimated 26 minutes until build entry. The job type displayed `Android云端证书`; actual artifact signing remains unverified. Do not duplicate/cancel the existing job or choose paid acceleration. Queue acceptance is not APK creation. The UI describes quick packaging as not uploading code/certificates, but that statement is not independently verified transport evidence. A public-test-certificate APK is not a production release and must not be used with real sensitive data. Stop for the user before accepting a charge, uploading code/certificates, or creating/supplying a signing key. Record the produced APK path, package identifier, version, file hash, installation result, and real-device LAN result separately. H5/static checks do not replace these gates.

## Persistent Demo Connection Check

Run `pwsh -NoProfile -File deployment/Test-LocalConnection.ps1` from the repository root to check both frontend HTTP 200 and application/database health. It bypasses system proxies. If the PC hotspot address `192.168.137.1` is active, that endpoint is checked separately from loopback. An inactive hotspot is reported, not treated as phone acceptance. Enable the hotspot before restarting the local demo service; connecting both devices to another Wi-Fi does not automatically expose that network.

The phone endpoint is `http://192.168.137.1:8082` only while the PC hotspot is active and TaskFlow is listening there. MySQL stays loopback-only. The scoped firewall helper is `deployment/Enable-HotspotFirewall.ps1` and requires administrator permission; it allows TCP 8082 only to local address `192.168.137.1` from `192.168.137.0/24`. PC-side success does not prove physical-phone HTTP, login, or WebSocket behavior. Record those separately before closing DEPLOY-01.
