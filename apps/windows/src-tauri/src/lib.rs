pub mod burner;
pub mod iso_encoder;
pub mod mmc;
pub mod project;
pub mod spti;

use std::collections::HashMap;
use std::fs::{self, File, OpenOptions};
use std::io::{BufWriter, Write};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use tauri::{Emitter, State};

use burner::{BurnProgress, BurnSession, DiscProbe};
use iso_encoder::{HologramIsoReader, HologramStreamSpec};
use mmc::BurnSpeed;
use project::{load_project, save_project, HoloDiscProject};
use spti::{list_available_drives, open_transport, OpticalDrive};

static TEMP_ISO_SEQ: AtomicU64 = AtomicU64::new(1);

struct AppState {
    cancel_burn: Arc<AtomicBool>,
    open_iso_files: Mutex<HashMap<String, File>>,
}

#[tauri::command]
fn list_drives() -> Vec<OpticalDrive> {
    list_available_drives()
}

#[tauri::command]
fn probe_drive(drive_id: String) -> Result<DiscProbe, String> {
    let mut transport = open_transport(&drive_id)?;
    BurnSession::new(transport.as_mut()).probe()
}

#[tauri::command]
fn eject_drive(drive_id: String) -> Result<(), String> {
    let mut transport = open_transport(&drive_id)?;
    BurnSession::new(transport.as_mut()).eject()
}

#[tauri::command]
fn cancel_burn(state: State<'_, AppState>) {
    state.cancel_burn.store(true, Ordering::Relaxed);
}

#[tauri::command]
async fn burn_iso_file(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    drive_id: String,
    iso_path: String,
    speed: BurnSpeed,
    eject_after: bool,
    delete_iso_after: Option<bool>,
) -> Result<BurnProgress, String> {
    state.cancel_burn.store(false, Ordering::Relaxed);
    let cancel_flag = state.cancel_burn.clone();
    let path = PathBuf::from(&iso_path);
    let cleanup = delete_iso_after.unwrap_or(false);

    let result = tauri::async_runtime::spawn_blocking(move || {
        let mut transport = open_transport(&drive_id)?;
        let mut session = BurnSession::new(transport.as_mut());
        let outcome = session.burn_iso_path(&path, speed, eject_after, Some(&cancel_flag), |progress| {
            let _ = app.emit("burn-progress", &progress);
        });
        if cleanup {
            let _ = fs::remove_file(&path);
        }
        outcome
    })
    .await
    .map_err(|e| format!("Burn worker panicked: {e}"))?;

    result
}

#[tauri::command]
async fn burn_hologram_stream(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    drive_id: String,
    spec: HologramStreamSpec,
    speed: BurnSpeed,
    eject_after: bool,
) -> Result<BurnProgress, String> {
    state.cancel_burn.store(false, Ordering::Relaxed);
    let cancel_flag = state.cancel_burn.clone();

    tauri::async_runtime::spawn_blocking(move || {
        let mut reader = HologramIsoReader::new(spec)?;
        let total_bytes = reader.total_bytes();
        let mut transport = open_transport(&drive_id)?;
        let mut session = BurnSession::new(transport.as_mut());
        session.burn_iso_reader(
            &mut reader,
            total_bytes,
            speed,
            eject_after,
            Some(&cancel_flag),
            |progress| {
                let _ = app.emit("burn-progress", &progress);
            },
        )
    })
    .await
    .map_err(|e| format!("Burn worker panicked: {e}"))?
}

#[tauri::command]
async fn export_hologram_iso(path: String, spec: HologramStreamSpec) -> Result<String, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let mut reader = HologramIsoReader::new(spec)?;
        let file = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(true)
            .open(&path)
            .map_err(|e| format!("Failed to create '{path}': {e}"))?;
        let mut writer = BufWriter::with_capacity(1024 * 1024, file);
        std::io::copy(&mut reader, &mut writer)
            .map_err(|e| format!("Failed writing ISO '{path}': {e}"))?;
        writer
            .flush()
            .map_err(|e| format!("Failed flushing ISO '{path}': {e}"))?;
        Ok(path)
    })
    .await
    .map_err(|e| format!("ISO export worker panicked: {e}"))?
}

#[tauri::command]
fn create_iso_stream(state: State<'_, AppState>, path: String) -> Result<String, String> {
    let target = if path.is_empty() {
        let seq = TEMP_ISO_SEQ.fetch_add(1, Ordering::Relaxed);
        std::env::temp_dir()
            .join(format!("holodisc-burn-{}-{seq}.iso", std::process::id()))
            .display()
            .to_string()
    } else {
        path
    };
    let file = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(true)
        .open(&target)
        .map_err(|e| format!("Could not create ISO file '{target}': {e}"))?;
    state
        .open_iso_files
        .lock()
        .map_err(|_| "ISO handle lock poisoned".to_string())?
        .insert(target.clone(), file);
    Ok(target)
}

#[tauri::command]
fn write_iso_chunk(
    state: State<'_, AppState>,
    path: String,
    bytes: Vec<u8>,
) -> Result<(), String> {
    let mut guard = state
        .open_iso_files
        .lock()
        .map_err(|_| "ISO handle lock poisoned".to_string())?;
    let file = guard
        .get_mut(&path)
        .ok_or_else(|| format!("ISO stream not open for '{path}'"))?;
    file.write_all(&bytes)
        .map_err(|e| format!("Failed writing ISO chunk: {e}"))
}

fn decode_header_path(raw: &str) -> String {
    let bytes = raw.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(hex) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                if let Ok(val) = u8::from_str_radix(hex, 16) {
                    out.push(val);
                    i += 3;
                    continue;
                }
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Fast zero-copy binary IPC chunk writer (`ArrayBuffer`/`Uint8Array` body via `tauri::ipc::Request`).
#[tauri::command]
fn write_iso_chunk_raw(
    state: State<'_, AppState>,
    request: tauri::ipc::Request<'_>,
) -> Result<(), String> {
    let raw_path = request
        .headers()
        .get("x-iso-path")
        .and_then(|v| v.to_str().ok())
        .ok_or_else(|| "Missing x-iso-path header".to_string())?;
    let path = decode_header_path(raw_path);
    let bytes = match request.body() {
        tauri::ipc::InvokeBody::Raw(raw) => raw.as_slice(),
        tauri::ipc::InvokeBody::Json(_) => {
            return Err("Expected raw binary body for write_iso_chunk_raw".to_string())
        }
    };
    let mut guard = state
        .open_iso_files
        .lock()
        .map_err(|_| "ISO handle lock poisoned".to_string())?;
    let file = guard
        .get_mut(&path)
        .ok_or_else(|| format!("ISO stream not open for '{path}'"))?;
    file.write_all(bytes)
        .map_err(|e| format!("Failed writing raw ISO chunk: {e}"))
}

#[tauri::command]
fn close_iso_stream(state: State<'_, AppState>, path: String) -> Result<(), String> {
    let mut guard = state
        .open_iso_files
        .lock()
        .map_err(|_| "ISO handle lock poisoned".to_string())?;
    if let Some(mut file) = guard.remove(&path) {
        file.flush()
            .map_err(|e| format!("Failed flushing ISO stream: {e}"))?;
    }
    Ok(())
}

#[tauri::command]
fn load_holodisc_project(path: String) -> Result<HoloDiscProject, String> {
    load_project(&PathBuf::from(path))
}

#[tauri::command]
fn save_holodisc_project(path: String, project: HoloDiscProject) -> Result<String, String> {
    save_project(&PathBuf::from(path), &project)
}

#[tauri::command]
fn open_external_url(url: String) -> Result<(), String> {
    let trimmed = url.trim();
    if !trimmed.starts_with("https://")
        || trimmed.contains(['\r', '\n', '"', '`', '$', ';', '|', '&'])
    {
        return Err("Only clean https:// URLs can be opened.".to_string());
    }
    #[cfg(windows)]
    {
        std::process::Command::new("rundll32")
            .args(["url.dll,FileProtocolHandler", trimmed])
            .spawn()
            .map_err(|e| format!("Failed to open browser: {e}"))?;
        return Ok(());
    }
    #[cfg(target_os = "macos")]
    {
        std::process::Command::new("open")
            .arg(trimmed)
            .spawn()
            .map_err(|e| format!("Failed to open browser: {e}"))?;
        return Ok(());
    }
    #[cfg(all(not(windows), not(target_os = "macos")))]
    {
        std::process::Command::new("xdg-open")
            .arg(trimmed)
            .spawn()
            .map_err(|e| format!("Failed to open browser: {e}"))?;
        Ok(())
    }
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .manage(AppState {
            cancel_burn: Arc::new(AtomicBool::new(false)),
            open_iso_files: Mutex::new(HashMap::new()),
        })
        .invoke_handler(tauri::generate_handler![
            list_drives,
            probe_drive,
            eject_drive,
            cancel_burn,
            burn_iso_file,
            burn_hologram_stream,
            export_hologram_iso,
            create_iso_stream,
            write_iso_chunk,
            write_iso_chunk_raw,
            close_iso_stream,
            load_holodisc_project,
            save_holodisc_project,
            open_external_url,
        ])
        .run(tauri::generate_context!())
        .expect("error while running HoloDisc Windows Studio");
}
