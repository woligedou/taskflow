mod native;
mod service;
mod window_state;

use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use tauri::menu::{MenuBuilder, MenuItemBuilder, PredefinedMenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{AppHandle, Manager, WindowEvent};

use service::{AppState, StatusSnapshot};

static CLOSE_DIALOG_OPEN: AtomicBool = AtomicBool::new(false);

pub fn append_startup_log(msg: &str) {
    let dir = std::env::var_os("LOCALAPPDATA")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| std::path::PathBuf::from("."))
        .join("TaskFlowDesktop");
    let _ = std::fs::create_dir_all(&dir);
    if let Ok(mut f) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(dir.join("startup.log"))
    {
        use std::io::Write;
        let ts = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| format!("{}.{:03}", d.as_secs(), d.subsec_millis()))
            .unwrap_or_default();
        let _ = writeln!(f, "[{} pid={}] {}", ts, std::process::id(), msg);
    }
}

fn show_main_window(app: &AppHandle) {
    if let Some(win) = app.get_webview_window("main") {
        let _ = win.show();
        let _ = win.unminimize();
        let _ = win.set_focus();
    }
}

fn save_geometry(win: &tauri::WebviewWindow) {
    let maximized = win.is_maximized().unwrap_or(false);
    let (Ok(pos), Ok(size)) = (win.outer_position(), win.inner_size()) else {
        return;
    };
    let prev = window_state::load();
    let (w, h) = if maximized {
        prev.map(|p| (p.width, p.height)).unwrap_or((1280, 820))
    } else {
        (size.width, size.height)
    };
    if pos.x < -20000 || pos.y < -20000 {
        return;
    }
    window_state::save(&window_state::WindowGeometry {
        x: pos.x,
        y: pos.y,
        width: w,
        height: h,
        maximized,
    });
}

#[tauri::command]
fn get_status(app: AppHandle) -> StatusSnapshot {
    service::get_snapshot(&app)
}

#[tauri::command]
fn retry_start(app: AppHandle) {
    thread::spawn(move || {
        service::start_services_blocking(app);
    });
}

#[tauri::command]
fn open_logs_dir(app: AppHandle) {
    service::open_logs_directory(&app);
}

#[tauri::command]
fn open_in_browser() {
    service::open_external_browser();
}

fn handle_close_request(app: AppHandle) {
    if CLOSE_DIALOG_OPEN
        .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
        .is_err()
    {
        return;
    }
    thread::spawn(move || {
        let started_by_us = {
            let st = app.state::<AppState>();
            let v = st.inner.lock().unwrap().started_by_us;
            v
        };
        let choice = native::ask_on_close(started_by_us);
        CLOSE_DIALOG_OPEN.store(false, Ordering::SeqCst);
        match choice {
            native::CloseChoice::MinimizeToTray => {
                if let Some(win) = app.get_webview_window("main") {
                    save_geometry(&win);
                    let _ = win.hide();
                }
            }
            native::CloseChoice::ExitKeepServices => {
                if let Some(win) = app.get_webview_window("main") {
                    save_geometry(&win);
                }
                app.exit(0);
            }
            native::CloseChoice::StopServicesAndExit => {
                if let Some(win) = app.get_webview_window("main") {
                    save_geometry(&win);
                    let _ = win.hide();
                }
                let _ = service::stop_services_blocking(app.clone());
                app.exit(0);
            }
        }
    });
}

fn build_tray(app: &AppHandle) -> tauri::Result<()> {
    let show_item = MenuItemBuilder::with_id("show", "打开 TaskFlow").build(app)?;
    let browser_item = MenuItemBuilder::with_id("browser", "在浏览器中打开").build(app)?;
    let restart_item = MenuItemBuilder::with_id("restart", "重启本地服务").build(app)?;
    let logs_item = MenuItemBuilder::with_id("logs", "查看运行日志").build(app)?;
    let sep = PredefinedMenuItem::separator(app)?;
    let quit_keep_item =
        MenuItemBuilder::with_id("quit_keep", "退出客户端（保留本地服务）").build(app)?;
    let quit_stop_item =
        MenuItemBuilder::with_id("quit_stop", "停止本地服务并退出").build(app)?;

    let menu = MenuBuilder::new(app)
        .items(&[
            &show_item,
            &browser_item,
            &sep,
            &restart_item,
            &logs_item,
            &sep,
            &quit_keep_item,
            &quit_stop_item,
        ])
        .build()?;

    let mut tray = TrayIconBuilder::with_id("taskflow-tray")
        .tooltip("TaskFlow 团队任务协作系统")
        .menu(&menu)
        .on_menu_event(|app, event| match event.id.as_ref() {
            "show" => show_main_window(app),
            "browser" => service::open_external_browser(),
            "restart" => service::restart_services(app.clone()),
            "logs" => service::open_logs_directory(app),
            "quit_keep" => {
                if let Some(win) = app.get_webview_window("main") {
                    save_geometry(&win);
                }
                app.exit(0);
            }
            "quit_stop" => {
                if let Some(win) = app.get_webview_window("main") {
                    save_geometry(&win);
                    let _ = win.hide();
                }
                let handle = app.clone();
                thread::spawn(move || {
                    let _ = service::stop_services_blocking(handle.clone());
                    handle.exit(0);
                });
            }
            _ => {}
        })
        .on_tray_icon_event(|tray, event| {
            if let TrayIconEvent::Click {
                button: MouseButton::Left,
                button_state: MouseButtonState::Up,
                ..
            } = event
            {
                show_main_window(tray.app_handle());
            }
        });

    if let Some(icon) = app.default_window_icon() {
        tray = tray.icon(icon.clone());
    }
    tray.build(app)?;
    Ok(())
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    std::panic::set_hook(Box::new(|info| {
        append_startup_log(&format!("PANIC: {}", info));
    }));
    append_startup_log("building tauri app...");

    let built = tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            append_startup_log("single-instance callback: focusing existing window");
            show_main_window(app);
        }))
        .manage(AppState::new())
        .invoke_handler(tauri::generate_handler![
            get_status,
            retry_start,
            open_logs_dir,
            open_in_browser
        ])
        .setup(|app| {
            append_startup_log("setup hook entered");
            let handle = app.handle().clone();

            if let Some(win) = app.get_webview_window("main") {
                append_startup_log("main webview window found");
                // Record the splash page URL so "restart service" can navigate back.
                if let Ok(initial_url) = win.url() {
                    let st = handle.state::<AppState>();
                    st.inner.lock().unwrap().initial_url = initial_url.to_string();
                }

                if let Some(geo) = window_state::load() {
                    let _ = win.set_size(tauri::PhysicalSize::new(geo.width, geo.height));
                    let _ = win.set_position(tauri::PhysicalPosition::new(geo.x, geo.y));
                    if geo.maximized {
                        let _ = win.maximize();
                    }
                }

                let win_for_event = win.clone();
                let handle_for_event = handle.clone();
                win.on_window_event(move |event| match event {
                    WindowEvent::CloseRequested { api, .. } => {
                        api.prevent_close();
                        handle_close_request(handle_for_event.clone());
                    }
                    WindowEvent::Moved(_) | WindowEvent::Resized(_) => {
                        save_geometry(&win_for_event);
                    }
                    _ => {}
                });
            }

            match build_tray(&handle) {
                Ok(()) => append_startup_log("tray icon built successfully"),
                Err(e) => {
                    append_startup_log(&format!("build_tray FAILED: {:?}", e));
                    return Err(e.into());
                }
            }

            thread::spawn(move || {
                append_startup_log("background start_services_blocking thread spawned");
                service::start_services_blocking(handle);
                append_startup_log("background start_services_blocking finished");
            });

            Ok(())
        })
        .build(tauri::generate_context!());

    let app = match built {
        Ok(a) => a,
        Err(e) => {
            append_startup_log(&format!("tauri build FAILED: {:?}", e));
            std::process::exit(98);
        }
    };

    append_startup_log("entering app.run event loop");
    app.run(|_app_handle, event| match event {
        tauri::RunEvent::ExitRequested { code, .. } => {
            append_startup_log(&format!("RunEvent::ExitRequested code={:?}", code));
        }
        tauri::RunEvent::Exit => {
            append_startup_log("RunEvent::Exit");
        }
        tauri::RunEvent::WindowEvent { label, event, .. } => {
            if matches!(event, WindowEvent::CloseRequested { .. } | WindowEvent::Destroyed) {
                append_startup_log(&format!("RunEvent::WindowEvent label={} event={:?}", label, event));
            }
        }
        _ => {}
    });
}
