//! Persist and restore the main window geometry under %LOCALAPPDATA%.

use serde::{Deserialize, Serialize};
use std::fs;
use std::path::PathBuf;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WindowGeometry {
    pub x: i32,
    pub y: i32,
    pub width: u32,
    pub height: u32,
    pub maximized: bool,
}

fn state_dir() -> PathBuf {
    let base = std::env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."));
    base.join("TaskFlowDesktop")
}

fn state_file() -> PathBuf {
    state_dir().join("window-state.json")
}

pub fn load() -> Option<WindowGeometry> {
    let raw = fs::read_to_string(state_file()).ok()?;
    let geo: WindowGeometry = serde_json::from_str(&raw).ok()?;
    // Reject obviously off-screen or degenerate geometry so a disconnected
    // external monitor never traps the window out of reach.
    if !(-2000..12000).contains(&geo.x)
        || !(-2000..8000).contains(&geo.y)
        || !(800..=7680).contains(&geo.width)
        || !(560..=4320).contains(&geo.height)
    {
        return None;
    }
    Some(geo)
}

pub fn save(geo: &WindowGeometry) {
    let dir = state_dir();
    if fs::create_dir_all(&dir).is_err() {
        return;
    }
    if let Ok(json) = serde_json::to_string_pretty(geo) {
        let _ = fs::write(state_file(), json);
    }
}
