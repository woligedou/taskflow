# TaskFlow 桌面客户端（Tauri 2 + Rust）

本目录是 TaskFlow 的 Windows 原生桌面客户端工程。它不再像旧的 `TaskFlow.exe`（C# 壳）那样只负责拉起服务后打开外部浏览器，而是使用 **Tauri 2（WebView2）原生窗口**承载现有 Vue 3 Web 应用，并用 **Rust** 接管本地服务的生命周期守护与桌面原生能力。

## 架构设计

```text
┌────────────────────────────────────────────────────────────┐
│  TaskFlow 桌面窗口（Tauri 2 / WebView2）                     │
│                                                            │
│  启动阶段：内置液态玻璃启动页（desktop/frontend/index.html）  │
│    ├─ 进度条、阶段指示（检测服务 → 启动数据库与后端 → 进入系统）│
│    └─ 实时滚动展示 Rust 推送的 PowerShell 启动日志            │
│                                                            │
│  就绪后：自动导航到 http://127.0.0.1:8082/                   │
│    ├─ 页面、/api、/ws 全部由 Tomcat ROOT.war 同源提供         │
│    ├─ 与浏览器版完全一致，前端业务代码零改动、无跨域问题        │
│    └─ 关闭按钮原生三选一对话框 / 系统托盘驻留                 │
└────────────────────────────────────────────────────────────┘
                           ▲
                           │ Tauri Events / Commands (IPC)
┌────────────────────────────────────────────────────────────┐
│  Rust 原生内核（src-tauri/src）                              │
│  • main / lib.rs：单实例守卫、系统托盘菜单、关闭确认拦截、窗口几何记忆 │
│  • service.rs：进程编排、健康探测、实时日志流、重试与重启       │
│  • native.rs：Win32 原生对话框、无黑窗进程创建（CREATE_NO_WINDOW）│
│  • window_state.rs：窗口位置/尺寸/最大化状态持久化            │
└────────────────────────────────────────────────────────────┘
                           │ 调用（隐藏窗口运行）
        deployment/Start-Local.ps1（启动） / Stop-Local.ps1（停止）
                           │
        MySQL (127.0.0.1:33308) + Tomcat (127.0.0.1:8082) + Ollama 自动接入与预热
```

### 为什么直接加载 `http://127.0.0.1:8082/` 而不是本地 `dist`？
现有 `ROOT.war` 已经把 `web/dist` 打包在根路径下，Tomcat 同时提供页面、`/api` 与 `/ws`。让 WebView 直接加载 `8082`：
1. 页面、`fetch('/api/...')`、`WebSocket` 全部同源，不触发 CORS 与 WS Origin 校验问题；
2. 永远与浏览器版行为一致，修复 Web 端后重新打 WAR 即可同步到桌面端；
3. `localStorage` 登录态存在 `http://127.0.0.1:8082` 源下，与浏览器互不干扰（WebView2 使用独立用户数据目录）。

### Rust 具体做了什么
- **多路径定位项目根目录**：环境变量 `TASKFLOW_PROJECT_ROOT` → exe 同级 `taskflow-desktop.json`（`{"projectRoot": "..."}`）→ 从 exe 位置向上回溯 7 级查找 `deployment/Start-Local.ps1` → 编译时工作区根目录兜底 → 当前工作目录回溯。因此 exe 放在项目根目录、放在 `target/release` 下，或通过 NSIS 安装到 `%LOCALAPPDATA%\Programs\TaskFlow`，本机都能正确定位。
- **多路径定位 PowerShell**：优先 PowerShell 7（`C:\Program Files\PowerShell\7\pwsh.exe` → `PATH` 中的 `pwsh.exe` → 豆包沙箱运行时的 `pwsh.exe`），找不到时回退 Windows PowerShell 5.1（`Start-Local.ps1` 带 UTF-8 BOM，5.1 同样能正确读取中文路径）。支持 `TASKFLOW_PWSH` 环境变量指定。
- **复用既有服务、不重复启动**：启动前先探测 `http://127.0.0.1:8082/api/health`（禁用系统代理直连回环地址），若数据库已 `UP` 则直接复用进入系统；否则调用 `Start-Local.ps1` 拉起 MySQL（33308）、Tomcat（8082）并自动接入/预热本地 Ollama 模型。
- **无黑窗与实时日志**：使用 `CREATE_NO_WINDOW` 隐藏 PowerShell 黑窗口，强制 UTF-8 输出，双线程消费 stdout/stderr 管道（避免 64KB 管道缓冲区写满死锁），逐行通过 `service-log` 事件推送给启动页；脚本主进程退出后采用非阻塞排空并分离读线程，避免后台孙进程（如常驻的 Ollama）继承管道写句柄不退出而导致客户端卡在「即将进入系统」。
- **本机快速编译缓存**：本机重编时用了纯英文目标目录 `CARGO_TARGET_DIR=E:\taskflow-tauri-target`（配合 VS 2022 `vcvars64.bat`），重编 release 约 35 秒即可增量完成。若直接用 `npm run build:exe` 默认输出在 `src-tauri/target/release/` 下也可以。
- **单实例与系统托盘**：`tauri-plugin-single-instance` 保证重复双击只唤起已有窗口；托盘左键打开主窗口，右键支持「打开 TaskFlow / 在浏览器打开 / 重启本地服务 / 查看运行日志 / 退出（保留服务） / 停止服务并退出」。
- **关闭拦截与退出策略**：点窗口右上角 X 弹出原生确认框：
  - 「是」：调用 `Stop-Local.ps1` 停止本地服务并退出；
  - 「否」：仅退出桌面客户端，保留 MySQL/Tomcat 后台运行（方便手机 App 继续连电脑）；
  - 「取消」：隐藏窗口最小化到系统托盘继续驻留。

## 日常怎么打开桌面客户端

本机已部署为「绿色版 EXE + 桌面快捷方式」形式：

- **桌面快捷方式**：`桌面\TaskFlow 桌面客户端.lnk`（项目根目录下也放了一个同名快捷方式）
- **EXE 本体位置**：`%LOCALAPPDATA%\Programs\TaskFlow\TaskFlowDesktop.exe`
- **NSIS 安装包（已打好）**：`desktop/TaskFlow_0.2.0_x64-setup.exe`（1.66 MB，双击可安装/卸载；默认装到当前用户目录，本机可自动通过编译时路径兜底定位到本项目 `deployment` 脚本）
- **定位配置**：EXE 同目录的 `taskflow-desktop.json` 指向项目根目录（已配好指向 `...\mxw团队作业`），所以 EXE 放在纯英文安装目录下也能找到中文路径里的 `deployment\Start-Local.ps1`。
- **为什么要放在安装目录而不是直接双击项目根目录新编译的 EXE**：本机装有火绒等主动防御软件，对刚写入到中文目录的新未签名 EXE 会做约 7 秒的启发式沙箱扫描并可能终止进程；放到 `%LOCALAPPDATA%\Programs\TaskFlow\` 后实测稳定运行。原来的 C# `TaskFlow.exe` 仍原样保留在项目根目录，没有覆盖或删除。

## 常用命令

在本目录（`desktop/`）执行（需要 Rust stable-msvc、VS 2022 Build Tools C++ 工作负载、Node 22+）：

```powershell
# 安装 Tauri CLI（推荐国内镜像）
npm install --registry=https://registry.npmmirror.com

# 开发模式（带调试信息、控制台日志）
npm run dev

# 仅编译 release 绿色版 EXE（不生成安装包，最快）
npm run build:exe
# 产物：src-tauri/target/release/taskflow-desktop.exe

# 完整打包（生成 release EXE + NSIS 中文安装包）
npm run build
# 安装包产物：src-tauri/target/release/bundle/nsis/TaskFlow_0.2.0_x64-setup.exe
```

## 前端代码更新后如何同步到桌面端

桌面端复用的是后端 WAR 内的前端资源。修改 `web/` 后重新打 WAR 即可：

```powershell
Push-Location web
npm.cmd run build
Pop-Location
mvn -f backend\pom.xml package
```

下次启动桌面客户端时会自动把最新的 `ROOT.war` 部署到本地 Tomcat。
