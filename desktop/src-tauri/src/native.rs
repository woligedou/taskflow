//! Small Win32 helpers (native message box and no-window process creation).

use std::ffi::OsStr;
use std::os::windows::ffi::OsStrExt;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    MessageBoxW, MB_ICONQUESTION, MB_ICONWARNING, MB_OK, MB_SETFOREGROUND, MB_TOPMOST,
    MB_YESNOCANCEL, IDCANCEL, IDNO, IDYES,
};

pub const CREATE_NO_WINDOW: u32 = 0x0800_0000;

fn to_wide(s: &str) -> Vec<u16> {
    OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect()
}

/// Close choice returned by the native confirmation dialog.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CloseChoice {
    StopServicesAndExit,
    ExitKeepServices,
    MinimizeToTray,
}

pub fn ask_on_close(started_by_us: bool) -> CloseChoice {
    let body = if started_by_us {
        "本地 MySQL 与 Tomcat 服务由本次客户端启动。\n\n\
         「是」：停止本地服务并退出客户端（数据已保存到本地数据库）\n\
         「否」：仅退出客户端窗口，保留后台服务运行（方便手机端继续访问）\n\
         「取消」：隐藏窗口并最小化到系统托盘"
    } else {
        "检测到本地服务原本已在运行。\n\n\
         「是」：停止本地服务并退出客户端\n\
         「否」：仅退出客户端窗口，保留后台服务运行\n\
         「取消」：隐藏窗口并最小化到系统托盘"
    };
    let text = to_wide(&format!(
        "退出 TaskFlow 桌面客户端？\n\n{}",
        body
    ));
    let caption = to_wide("TaskFlow 桌面客户端");
    let result = unsafe {
        MessageBoxW(
            0 as _,
            text.as_ptr(),
            caption.as_ptr(),
            MB_YESNOCANCEL | MB_ICONQUESTION | MB_TOPMOST | MB_SETFOREGROUND,
        )
    };
    match result {
        IDYES => CloseChoice::StopServicesAndExit,
        IDNO => CloseChoice::ExitKeepServices,
        _ => {
            let _ = IDCANCEL;
            CloseChoice::MinimizeToTray
        }
    }
}

pub fn show_info(title: &str, message: &str) {
    let text = to_wide(message);
    let caption = to_wide(title);
    unsafe {
        MessageBoxW(
            0 as _,
            text.as_ptr(),
            caption.as_ptr(),
            MB_OK | MB_ICONWARNING | MB_TOPMOST | MB_SETFOREGROUND,
        );
    }
}
