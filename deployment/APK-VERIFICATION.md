# Existing Android APK Verification

Read-only verification on 2026-12-24 with Android Build Tools 36.0.0.

| Field | Observed value |
|---|---|
| Artifact | `mobile/unpackage/release/apk/__UNI__0CBEE0F__20261223221936.apk` |
| Size | 14,866,287 bytes |
| SHA-256 | `DEB644DD685B23E5C0460AD82192B2CD25FA552463E3E75D4F5924C5EB9D8469` |
| Package | `cn.taskflow.mobile` |
| Label | TaskFlow |
| Version | 0.1.0 / 100 |
| Minimum / target SDK | 21 / 28 |
| Compile SDK | 36 |
| Native architecture | arm64-v8a only |
| Signature verification | Passed; v1, v2 and v3 verified; one signer |
| Certificate SHA-256 | `e6c4e5b882ce5d2518f0d55b3634b065ec1a6f06b54e7ba03c68bf048e2a713c` |

Commands: `aapt2 dump badging <apk>`, `apksigner verify --verbose --print-certs <apk>`, and `Get-FileHash <apk> -Algorithm SHA256`.

The verifier emitted warnings about META-INF entries not protected by the JAR signature. Overall verification passed with v2/v3; this does not establish certificate ownership, production signing suitability, or artifact provenance. No entries were removed and no package was resigned. The observed signer is not proof that the earlier proposed public test certificate was used.

This is an existing cloud artifact, not evidence of successful local packaging. Its source revision and correspondence to current mobile edits are not established. The low target SDK and ARM64-only native libraries must be considered for the actual demonstration device; this check is not app-store acceptance. Physical-phone install identity, startup, HTTP/login, WebSocket synchronization, and current UI acceptance remain separate gates. Do not overwrite the existing phone installation or start another cloud build based solely on this report.

---

# Local Offline APK Build 0.2.0 (Liquid Glass + Brand Logo, 2026-12-24)

Built locally on this machine at 2026-12-24 18:46 (HBuilderX 5.39 CLI AppResource export + DCloud 5.39 offline SDK `Android-SDK@5.39.82703` + Gradle 8.14.3 / AGP 8.12.0 + JDK Corretto 17). No DCloud cloud packaging API was called. The previous local artifact `TaskFlow-local-offline-0.1.0.apk` (32,891,275 bytes) is preserved unchanged.

| Field | Verified value |
|---|---|
| Artifact | `TaskFlow-local-offline-0.2.0.apk` (repository root) |
| Size | 33,149,004 bytes |
| SHA-256 | `4C37547B18810245443498B795CFE1D584FF827433FFC26C3BCBCBEE251B26F4` |
| Package (`applicationId`) | `cn.taskflow.mobile` |
| Label | TaskFlow |
| Version | `0.2.0` / versionCode `101` (matches `mobile/manifest.json` and exported `www/manifest.json`) |
| AppID / offline AppKey | `__UNI__0CBEE0F` / `769514563aeaa98be772f9db7d974e51` (verified in binary AndroidManifest) |
| Minimum / target / compile SDK | 21 / 33 / 36 |
| Native architectures | `arm64-v8a`, `armeabi-v7a`, `x86`, `x86_64` |
| Cleartext HTTP | `android:usesCleartextTraffic="true"` (required for private-IP LAN backend) |
| Signature verification | Passed (`apksigner` exit 0): v1 = true, v2 = true, 1 signer (signing config enables v1+v2 only) |
| Certificate SHA-256 | `e6c4e5b882ce5d2518f0d55b3634b065ec1a6f06b54e7ba03c68bf048e2a713c` — **identical to the old 0.1.0 offline APK and the cloud APK above**, so Android allows in-place update over them without uninstalling |
| Launcher icon & splash | Replaced default DCloud 1,603-byte `drawable/icon.png` and `splash.png` with rounded brand dinosaur icons (`mdpi` 48 … `xxxhdpi` 192) and `#F5F5F7` brand splash; extracted from the built APK (`res/yj.png`, `res/2c.png`, `res/-u.png` via resource table `drawable/icon` `0x7f0600c2`, `drawable/splash` `0x7f0600e9`) and visually confirmed |

Contents checked inside the final APK zip (`assets/apps/__UNI__0CBEE0F/www/`):
- `pages/index/index.css` and `pages/task/detail.css` contain `aurora-bg` and `backdrop-filter` (Liquid Glass UI); `app-service.js` contains current page logic markers (`我的任务`, `电脑端地址`, `task-detail-open-context`).
- `static/taskflow-logo.jpg` SHA-256 matches `assets/taskflow-logo.jpg` byte-for-byte; all 13 linear SVG tab/status icons in `static/icons/` are present.
- `assets/data/dcloud_control.xml` has `appid="__UNI__0CBEE0F"` and `appver="0.2.0"`.

Reproduction notes (never commit keystore passwords into Git):
- `mobile/manifest.json` was bumped to `versionName 0.2.0` / `versionCode 101`; mobile tests `npm test` (56/56) and `npm run test:page` (14/14) pass on this version.
- The script's default `-WorkRoot` (`E:\TaskFlowOfflineBuild`) is wiped by design. To avoid deleting non-build files stored there (such as `mobile-h5-proxy.cjs` and preview screenshots), use a dedicated directory:
  ```powershell
  pwsh -File deployment/Build-Local-Offline-Apk.ps1 -AppKey 769514563aeaa98be772f9db7d974e51 `
    -StorePassword '<from secure store>' -Alias __uni__0cbee0f `
    -KeystoreFile mobile/unpackage/cache/cloudcertificate/package.keystore `
    -WorkRoot E:\TaskFlowOfflineApkBuild -VersionName 0.2.0 -VersionCode 101 `
    -OutputApk TaskFlow-local-offline-0.2.0.apk -SkipGradleBuild
  ```
  After replacing `app/src/main/res/drawable*/icon.png` and `drawable/splash.png` in that native project, run `gradle.bat --no-daemon --console=plain assembleRelease` with `JAVA_HOME`, `ANDROID_HOME`, `ANDROID_SDK_ROOT`, `GRADLE_USER_HOME` pointing to the Corretto 17 JDK, Android SDK, and `E:\TaskFlowGradleHome` cache, then copy `app/build/outputs/apk/release/app-release.apk` to `OutputApk`.

Phone backend reachability note (2026-12-24 state): local Tomcat on port 8082 is currently bound to `127.0.0.1` only (WLAN IPv4 `10.121.194.80:8082` is not reachable from a phone yet). On a physical phone, enter a reachable private IPv4 backend in `电脑端地址` — either PC hotspot `http://192.168.137.1:8082` (with hotspot enabled, `Enable-HotspotFirewall.ps1`, Tomcat listening on `192.168.137.1`, and `http://localhost` added to `TASKFLOW_WS_ALLOWED_ORIGINS` for App WebSocket Origin) or LAN `http://10.121.194.80:8082` (requires LAN connector binding, firewall rule, and no AP client isolation). Android emulator on the same PC can use `http://10.0.2.2:8082` which NATs to host `127.0.0.1:8082` and also passes the `10.*` private-IPv4 whitelist.
