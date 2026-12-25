//! Local MySQL + Tomcat service supervision written in Rust.
//!
//! Reuses the verified deployment/Start-Local.ps1 and Stop-Local.ps1 scripts
//! (which handle DPAPI secrets, schema initialization, Ollama auto-wiring and
//! PID/start-time safe shutdown), while Rust owns process spawning without
//! console windows, real-time log streaming, health probing and state machine.

use serde::Serialize;
use std::collections::VecDeque;
use std::env;
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::os::windows::process::CommandExt;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter, Manager};

use crate::native::CREATE_NO_WINDOW;

pub const APP_URL: &str = "http://127.0.0.1:8082/";
const HEALTH_URL: &str = "http://127.0.0.1:8082/api/health";
const START_TIMEOUT_SECS: u64 = 240;

pub struct ServiceState {
    pub phase: String,
    pub message: String,
    pub progress: u8,
    pub started_by_us: bool,
    pub project_root: Option<PathBuf>,
    pub initial_url: String,
    pub logs: VecDeque<String>,
    pub last_error: Option<String>,
}

pub struct AppState {
    pub inner: Mutex<ServiceState>,
    pub start_in_flight: AtomicBool,
    pub stop_in_flight: AtomicBool,
}

impl AppState {
    pub fn new() -> Self {
        Self {
            inner: Mutex::new(ServiceState {
                phase: "idle".into(),
                message: "准备启动本地服务…".into(),
                progress: 0,
                started_by_us: false,
                project_root: find_project_root(),
                initial_url: String::new(),
                logs: VecDeque::new(),
                last_error: None,
            }),
            start_in_flight: AtomicBool::new(false),
            stop_in_flight: AtomicBool::new(false),
        }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct StatusSnapshot {
    pub phase: String,
    pub message: String,
    pub progress: u8,
    pub started_by_us: bool,
    pub project_root: String,
    pub logs: Vec<String>,
    pub last_error: Option<String>,
    pub backend_ready: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct LogLineEvent {
    pub line: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct StatusChangedEvent {
    pub phase: String,
    pub message: String,
    pub progress: u8,
    pub last_error: Option<String>,
}

fn has_start_script(dir: &Path) -> bool {
    dir.join("deployment").join("Start-Local.ps1").is_file()
        && dir.join("deployment").join("Stop-Local.ps1").is_file()
}

/// Locate the repository root containing deployment/Start-Local.ps1.
pub fn find_project_root() -> Option<PathBuf> {
    // 1. Explicit override from environment.
    if let Ok(custom) = env::var("TASKFLOW_PROJECT_ROOT") {
        let p = PathBuf::from(custom.trim());
        if has_start_script(&p) {
            return Some(p);
        }
    }

    // 2. Optional JSON sidecar next to the executable (useful for green/portable copies).
    if let Ok(exe) = env::current_exe() {
        if let Some(dir) = exe.parent() {
            let sidecar = dir.join("taskflow-desktop.json");
            if let Ok(raw) = fs::read_to_string(sidecar) {
                if let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw) {
                    if let Some(root) = v.get("projectRoot").and_then(|r| r.as_str()) {
                        let p = PathBuf::from(root);
                        if has_start_script(&p) {
                            return Some(p);
                        }
                    }
                }
            }

            // 3. Walk upwards from the executable directory (covers target/release,
            //    desktop/src-tauri/target/release, or placing the EXE in project root).
            let mut cursor = Some(dir);
            for _ in 0..7 {
                if let Some(d) = cursor {
                    if has_start_script(d) {
                        return Some(d.to_path_buf());
                    }
                    cursor = d.parent();
                } else {
                    break;
                }
            }
        }
    }

    // 4. Compile-time workspace root fallback (covers NSIS-installed location).
    let compile_root = PathBuf::from(env!("TASKFLOW_COMPILE_ROOT"));
    if has_start_script(&compile_root) {
        return Some(compile_root);
    }

    // 5. Current working directory walk-up.
    if let Ok(cwd) = env::current_dir() {
        let mut cursor = Some(cwd.as_path());
        for _ in 0..5 {
            if let Some(d) = cursor {
                if has_start_script(d) {
                    return Some(d.to_path_buf());
                }
                cursor = d.parent();
            } else {
                break;
            }
        }
    }

    None
}

/// Locate PowerShell 7+ (pwsh) first, then fall back to Windows PowerShell 5.1
/// (Start-Local.ps1 carries a UTF-8 BOM so 5.1 also decodes Chinese paths correctly).
pub fn find_powershell() -> PathBuf {
    if let Ok(custom) = env::var("TASKFLOW_PWSH") {
        let p = PathBuf::from(custom.trim());
        if p.is_file() {
            return p;
        }
    }

    let program_files_pwsh = PathBuf::from(r"C:\Program Files\PowerShell\7\pwsh.exe");
    if program_files_pwsh.is_file() {
        return program_files_pwsh;
    }

    // Search PATH directories for pwsh.exe.
    if let Ok(path_var) = env::var("PATH") {
        for dir in env::split_paths(&path_var) {
            let candidate = dir.join("pwsh.exe");
            if candidate.is_file() {
                return candidate;
            }
        }
    }

    // Search Doubao sandbox runtime bases for bundled pwsh.exe (newest first).
    if let Some(local_app_data) = env::var_os("LOCALAPPDATA") {
        let bases = PathBuf::from(local_app_data)
            .join("Doubao")
            .join("User Data")
            .join("sandbox_runtime")
            .join("bases");
        if let Ok(entries) = fs::read_dir(&bases) {
            let mut candidates: Vec<(std::time::SystemTime, PathBuf)> = entries
                .filter_map(|e| e.ok())
                .map(|e| e.path().join("pwsh").join("pwsh.exe"))
                .filter(|p| p.is_file())
                .filter_map(|p| {
                    let mtime = fs::metadata(&p)
                        .and_then(|m| m.modified())
                        .unwrap_or(std::time::UNIX_EPOCH);
                    Some((mtime, p))
                })
                .collect();
            candidates.sort_by(|a, b| b.0.cmp(&a.0));
            if let Some((_, path)) = candidates.into_iter().next() {
                return path;
            }
        }
    }

    PathBuf::from(r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe")
}

pub fn is_backend_ready() -> bool {
    // Never route loopback health checks through system proxy (e.g. v2rayN).
    let agent = ureq::AgentBuilder::new()
        .try_proxy_from_env(false)
        .timeout(Duration::from_millis(1800))
        .build();
    match agent.get(HEALTH_URL).call() {
        Ok(resp) => {
            let mut buf = Vec::new();
            let mut reader = resp.into_reader();
            if reader.read_to_end(&mut buf).is_err() {
                return false;
            }
            let body = String::from_utf8_lossy(&buf);
            if let Ok(v) = serde_json::from_str::<serde_json::Value>(&body) {
                let in_data = v
                    .get("data")
                    .and_then(|d| d.get("database"))
                    .and_then(|s| s.as_str())
                    == Some("UP");
                let at_root = v.get("database").and_then(|s| s.as_str()) == Some("UP");
                return in_data || at_root;
            }
            body.contains("\"database\":\"UP\"")
        }
        Err(_) => false,
    }
}

fn push_log(app: &AppHandle, line: &str) {
    let trimmed = line.trim_end_matches(['\r', '\n']);
    if trimmed.is_empty() {
        return;
    }
    let mut milestone: Option<(String, u8)> = None;
    {
        let state = app.state::<AppState>();
        let mut guard = state.inner.lock().unwrap();
        guard.logs.push_back(trimmed.to_string());
        if guard.logs.len() > 300 {
            guard.logs.pop_front();
        }
        if guard.phase == "starting" {
            if trimmed.contains("Local AI enabled: Ollama model") {
                let model = trimmed.split("model ").nth(1).unwrap_or("本地模型").trim();
                guard.message = format!("已接入本地 Ollama 模型 {}，正在启动 Tomcat…", model);
                if guard.progress < 45 {
                    guard.progress = 45;
                }
                milestone = Some((guard.message.clone(), guard.progress));
            } else if trimmed.contains("is warmed up.") {
                guard.message = "本地 AI 模型预热完成，即将进入系统…".to_string();
                guard.progress = 96;
                milestone = Some((guard.message.clone(), guard.progress));
            }
        }
    }
    if let Some((msg, progress)) = milestone {
        let state = app.state::<AppState>();
        let _ = app.emit(
            "service-status",
            StatusChangedEvent {
                phase: "starting".to_string(),
                message: msg,
                progress,
                last_error: state.inner.lock().unwrap().last_error.clone(),
            },
        );
    }
    let _ = app.emit("service-log", LogLineEvent { line: trimmed.to_string() });
}

pub fn open_external_browser() {
    let mut cmd = Command::new("explorer.exe");
    cmd.arg(APP_URL);
    cmd.creation_flags(CREATE_NO_WINDOW);
    let _ = cmd.spawn();
}

fn set_status(app: &AppHandle, phase: &str, message: &str, progress: u8, last_error: Option<String>) {
    let state = app.state::<AppState>();
    {
        let mut guard = state.inner.lock().unwrap();
        guard.phase = phase.to_string();
        guard.message = message.to_string();
        guard.progress = progress;
        if last_error.is_some() {
            guard.last_error = last_error.clone();
        }
    }
    let _ = app.emit(
        "service-status",
        StatusChangedEvent {
            phase: phase.to_string(),
            message: message.to_string(),
            progress,
            last_error,
        },
    );
}

fn navigate_main_to(app: &AppHandle, url_str: &str) {
    if let Some(win) = app.get_webview_window("main") {
        if let Ok(url) = tauri::Url::parse(url_str) {
            if win.navigate(url).is_err() {
                let _ = win.eval(&format!("window.location.replace({:?});", url_str));
            }
        }
    }
}

fn read_stream_lossy<R: Read>(mut reader: R, tx: mpsc::Sender<String>) {
    let mut buf = [0u8; 4096];
    let mut pending: Vec<u8> = Vec::new();
    loop {
        match reader.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => {
                pending.extend_from_slice(&buf[..n]);
                while let Some(pos) = pending.iter().position(|b| *b == b'\n') {
                    let line_bytes: Vec<u8> = pending.drain(..=pos).collect();
                    let line = String::from_utf8_lossy(&line_bytes).to_string();
                    if tx.send(line).is_err() {
                        return;
                    }
                }
            }
            Err(_) => break,
        }
    }
    if !pending.is_empty() {
        let _ = tx.send(String::from_utf8_lossy(&pending).to_string());
    }
}

struct ScriptRunResult {
    exit_code: i32,
    last_lines: Vec<String>,
}

/// Run a PowerShell deployment script without a console window, streaming
/// stdout/stderr lines into the Tauri event channel in real time.
fn run_deploy_script(
    app: &AppHandle,
    script_name: &str,
    timeout: Duration,
) -> Result<ScriptRunResult, String> {
    let project_root = {
        let state = app.state::<AppState>();
        let root = state.inner.lock().unwrap().project_root.clone();
        root
    }
    .ok_or_else(|| {
        "未找到 TaskFlow 项目目录（缺少 deployment/Start-Local.ps1）。请设置环境变量 TASKFLOW_PROJECT_ROOT 指向项目根目录。".to_string()
    })?;

    let script_path = project_root.join("deployment").join(script_name);
    if !script_path.is_file() {
        return Err(format!("脚本不存在：{}", script_path.display()));
    }

    let shell = find_powershell();
    push_log(
        app,
        &format!(
            "[rust] shell: {} | script: {}",
            shell.display(),
            script_path.display()
        ),
    );

    // Force UTF-8 console output so Chinese paths never turn into mojibake.
    let ps_command = format!(
        "[Console]::OutputEncoding=[System.Text.UTF8Encoding]::new(); & '{}' ",
        script_path.to_string_lossy().replace('\'', "''")
    );

    let mut cmd = Command::new(&shell);
    cmd.arg("-NoProfile")
        .arg("-NonInteractive")
        .arg("-ExecutionPolicy")
        .arg("Bypass")
        .arg("-Command")
        .arg(ps_command)
        .current_dir(&project_root)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    cmd.creation_flags(CREATE_NO_WINDOW);

    let mut child = cmd
        .spawn()
        .map_err(|e| format!("无法启动 PowerShell（{}）：{}", shell.display(), e))?;

    let (tx, rx) = mpsc::channel::<String>();
    let tx_err = tx.clone();
    let stdout = child.stdout.take();
    let stderr = child.stderr.take();

    let out_handle = thread::spawn(move || {
        if let Some(out) = stdout {
            read_stream_lossy(&mut { out }, tx);
        }
    });
    let err_handle = thread::spawn(move || {
        if let Some(err) = stderr {
            read_stream_lossy(&mut { err }, tx_err);
        }
    });

    let started = Instant::now();
    let mut recent_lines: VecDeque<String> = VecDeque::new();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break Ok(status),
            Ok(None) => {
                if started.elapsed() > timeout {
                    let _ = child.kill();
                    let _ = child.wait();
                    break Err(format!(
                        "执行 {} 超时（{} 秒）",
                        script_name,
                        timeout.as_secs()
                    ));
                }
                thread::sleep(Duration::from_millis(200));
            }
            Err(e) => break Err(format!("等待脚本退出失败：{}", e)),
        }
    };

    // Drain remaining buffered output briefly, WITHOUT joining the reader threads:
    // grandchild daemons spawned via Start-Process (e.g. Ollama / Tomcat) can inherit
    // pipe handles and keep them open long after the PowerShell script exits.
    let drain_deadline = Instant::now() + Duration::from_millis(600);
    loop {
        match rx.recv_timeout(Duration::from_millis(60)) {
            Ok(line) => {
                push_log(app, &line);
                recent_lines.push_back(line);
                if recent_lines.len() > 30 {
                    recent_lines.pop_front();
                }
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {
                if Instant::now() >= drain_deadline {
                    break;
                }
            }
            Err(mpsc::RecvTimeoutError::Disconnected) => break,
        }
    }
    drop(out_handle);
    drop(err_handle);

    let status = status?;
    Ok(ScriptRunResult {
        exit_code: status.code().unwrap_or(-1),
        last_lines: recent_lines.into_iter().collect(),
    })
}

pub fn start_services_blocking(app: AppHandle) {
    let state = app.state::<AppState>();
    if state
        .start_in_flight
        .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
        .is_err()
    {
        push_log(&app, "[rust] 启动任务已在进行中，忽略重复触发。");
        return;
    }

    let result = run_start_flow(&app);
    state.start_in_flight.store(false, Ordering::SeqCst);

    match result {
        Ok(already_running) => {
            {
                let st = app.state::<AppState>();
                let mut guard = st.inner.lock().unwrap();
                guard.started_by_us = !already_running;
            }
            set_status(&app, "ready", "本地服务已就绪，正在进入 TaskFlow…", 100, None);
            push_log(&app, &format!("[rust] 导航到 {}", APP_URL));
            thread::sleep(Duration::from_millis(350));
            navigate_main_to(&app, APP_URL);
        }
        Err(err) => {
            push_log(&app, &format!("[rust] 启动失败：{}", err));
            let err_msg = err.clone();
            set_status(&app, "error", &err_msg, 0, Some(err));
        }
    }
}

fn run_start_flow(app: &AppHandle) -> Result<bool, String> {
    set_status(app, "checking", "正在检查本地服务状态…", 5, None);
    push_log(app, "[rust] Probing http://127.0.0.1:8082/api/health ...");
    if is_backend_ready() {
        push_log(app, "[rust] 检测到本地服务已在运行且数据库 UP，直接复用。");
        return Ok(true);
    }

    let script_check = {
        let state = app.state::<AppState>();
        let root = state.inner.lock().unwrap().project_root.clone();
        root.map(|r| r.join("deployment").join("Start-Local.ps1").is_file())
            .unwrap_or(false)
    };
    if !script_check {
        return Err("找不到项目启动脚本 deployment/Start-Local.ps1，请确认项目路径后重试。".to_string());
    }

    // Clear stale process records only when all recorded PIDs are no longer alive;
    // Start-Local.ps1 itself also verifies PID start timestamps.
    set_status(
        app,
        "starting",
        "正在启动本地 MySQL 与 Tomcat 服务…",
        15,
        None,
    );
    push_log(app, "[rust] Running deployment/Start-Local.ps1 ...");

    // Spawn the script asynchronously so we can watch health and stream logs.
    let app_for_script = app.clone();
    let handle = thread::spawn(move || {
        run_deploy_script(&app_for_script, "Start-Local.ps1", Duration::from_secs(START_TIMEOUT_SECS))
    });

    // Poll progress/log-driven milestones while the script runs.
    let mut last_progress = 15u8;
    let result = loop {
        if handle.is_finished() {
            break match handle.join() {
                Ok(r) => r,
                Err(_) => Err("启动线程异常终止".to_string()),
            };
        }
        let state = app.state::<AppState>();
        let (current_msg, current_progress) = {
            let g = state.inner.lock().unwrap();
            (g.message.clone(), g.progress)
        };
        if current_progress >= 96 {
            // AI warm-up already finished; leave milestone status untouched.
        } else if current_msg.contains("Ollama") || current_msg.contains("AI 模型") || current_msg.contains("预热") {
            last_progress = (last_progress.max(current_progress) + 1).min(93);
            set_status(app, "starting", &current_msg, last_progress, None);
        } else {
            last_progress = (last_progress + 2).min(72);
            set_status(app, "starting", &current_msg, last_progress, None);
        }
        thread::sleep(Duration::from_millis(1200));
    };

    match result {
        Ok(res) if res.exit_code == 0 => {
            if is_backend_ready() {
                return Ok(false);
            }
            // Give Tomcat one last short grace window.
            for _ in 0..15 {
                if is_backend_ready() {
                    return Ok(false);
                }
                thread::sleep(Duration::from_millis(1000));
            }
            Err("启动脚本已完成，但 /api/health 数据库状态未达到 UP，请查看日志。".to_string())
        }
        Ok(res) => {
            let tail = if res.last_lines.is_empty() {
                "无详细输出".to_string()
            } else {
                res.last_lines.join("\n")
            };
            Err(format!(
                "本地服务启动失败（退出码 {}）。\n{}\n\n可在下方日志中查看完整原因。",
                res.exit_code, tail
            ))
        }
        Err(e) => Err(e),
    }
}

pub fn stop_services_blocking(app: AppHandle) -> Result<(), String> {
    let state = app.state::<AppState>();
    if state
        .stop_in_flight
        .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
        .is_err()
    {
        return Ok(());
    }
    let res = (|| {
        if !is_backend_ready() {
            // Still run Stop-Local.ps1 once to clean any stale recorded processes.
            push_log(&app, "[rust] 后端未响应，尝试清理已记录的本地进程…");
        }
        set_status(&app, "stopping", "正在停止本地 MySQL 与 Tomcat 服务…", 50, None);
        let out = run_deploy_script(&app, "Stop-Local.ps1", Duration::from_secs(60))?;
        if out.exit_code != 0 {
            return Err(format!("停止服务脚本返回非零退出码 {}", out.exit_code));
        }
        set_status(&app, "idle", "本地服务已停止。", 0, None);
        Ok(())
    })();
    state.stop_in_flight.store(false, Ordering::SeqCst);
    res
}

pub fn restart_services(app: AppHandle) {
    let state = app.state::<AppState>();
    if state.start_in_flight.load(Ordering::SeqCst) || state.stop_in_flight.load(Ordering::SeqCst) {
        crate::native::show_info("TaskFlow", "服务正在启动或停止中，请稍候再试。");
        return;
    }

    // Bring the window back to the splash page so the user sees live progress.
    let initial_url = {
        let st = app.state::<AppState>();
        let url = st.inner.lock().unwrap().initial_url.clone();
        url
    };
    if let Some(win) = app.get_webview_window("main") {
        let _ = win.show();
        let _ = win.unminimize();
        let _ = win.set_focus();
    }
    if !initial_url.is_empty() {
        navigate_main_to(&app, &initial_url);
    }
    {
        let st = app.state::<AppState>();
        st.inner.lock().unwrap().last_error = None;
    }

    thread::spawn(move || {
        push_log(&app, "[rust] 托盘触发：重启本地服务…");
        if let Err(e) = stop_services_blocking(app.clone()) {
            push_log(&app, &format!("[rust] 停止旧服务时出现警告（继续尝试启动）：{}", e));
        }
        start_services_blocking(app);
    });
}

pub fn get_snapshot(app: &AppHandle) -> StatusSnapshot {
    let state = app.state::<AppState>();
    let guard = state.inner.lock().unwrap();
    StatusSnapshot {
        phase: guard.phase.clone(),
        message: guard.message.clone(),
        progress: guard.progress,
        started_by_us: guard.started_by_us,
        project_root: guard
            .project_root
            .as_ref()
            .map(|p| p.display().to_string())
            .unwrap_or_else(|| "未找到（请设置 TASKFLOW_PROJECT_ROOT）".to_string()),
        logs: guard.logs.iter().cloned().collect(),
        last_error: guard.last_error.clone(),
        backend_ready: is_backend_ready(),
    }
}

pub fn open_logs_directory(app: &AppHandle) {
    let dir = std::env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
        .join("TaskFlowDemo");
    let _ = fs::create_dir_all(&dir);
    let mut cmd = Command::new("explorer.exe");
    cmd.arg(&dir);
    cmd.creation_flags(CREATE_NO_WINDOW);
    if let Err(e) = cmd.spawn() {
        push_log(app, &format!("[rust] 打开日志目录失败：{}", e));
    }
}
