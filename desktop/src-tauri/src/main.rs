// Prevent an extra console window from opening when double-clicking the release EXE.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    taskflow_desktop_lib::run()
}
