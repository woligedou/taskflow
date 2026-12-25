fn main() {
    // Record the workspace root at compile time as a fallback so that the
    // packaged EXE can locate deployment/Start-Local.ps1 even when launched
    // from an installed directory outside the repository.
    let manifest_dir = std::env::var("CARGO_MANIFEST_DIR").unwrap_or_default();
    let workspace_root = std::path::Path::new(&manifest_dir)
        .parent()
        .and_then(|p| p.parent())
        .map(|p| p.to_string_lossy().to_string())
        .unwrap_or_default();
    println!("cargo:rustc-env=TASKFLOW_COMPILE_ROOT={}", workspace_root);
    tauri_build::build()
}
