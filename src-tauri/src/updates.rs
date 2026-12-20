use serde::Serialize;
use std::{
    sync::{
        atomic::{AtomicBool, Ordering},
        Mutex,
    },
    time::{Duration, Instant},
};
use tauri::{ipc::Channel, AppHandle, State};
use tauri_plugin_updater::{Update, UpdaterExt};

static STOPPING_FOR_UPDATE: AtomicBool = AtomicBool::new(false);

pub fn stopping_for_update() -> bool {
    STOPPING_FOR_UPDATE.load(Ordering::Relaxed)
}

#[derive(Default)]
pub struct Available(Mutex<Option<Update>>);

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    current: String,
    latest: Option<String>,
    needs_installation: bool,
}

#[derive(Clone, Serialize)]
#[serde(tag = "stage", rename_all = "camelCase")]
pub enum Progress {
    Downloading { received: u64, total: Option<u64> },
    Installing,
}

#[tauri::command]
pub async fn check_for_update(
    app: AppHandle,
    available: State<'_, Available>,
) -> Result<Status, String> {
    let builder = app.updater_builder().timeout(Duration::from_secs(12));
    #[cfg(windows)]
    let builder = {
        let app = app.clone();
        builder.on_before_exit(move || {
            STOPPING_FOR_UPDATE.store(true, Ordering::Relaxed);
            super::stop_connections(&app);
        })
    };
    let update = builder
        .build()
        .map_err(|e| e.to_string())?
        .check()
        .await
        .map_err(|e| e.to_string())?;
    let latest = update.as_ref().map(|update| update.version.clone());
    *available.0.lock().map_err(|e| e.to_string())? = update;

    #[cfg(windows)]
    let needs_installation = std::env::current_exe()
        .ok()
        .is_some_and(|exe| !exe.with_file_name("uninstall.exe").is_file());
    #[cfg(not(windows))]
    let needs_installation = false;

    Ok(Status {
        current: app.package_info().version.to_string(),
        latest,
        needs_installation,
    })
}

#[tauri::command]
pub async fn install_update(
    app: AppHandle,
    available: State<'_, Available>,
    progress: Channel<Progress>,
) -> Result<(), String> {
    let mut update = available
        .0
        .lock()
        .map_err(|e| e.to_string())?
        .take()
        .ok_or("请先检查是否有可用更新")?;
    let mut received = 0;
    let mut last_report = Instant::now();
    // Checking times out quickly on startup. Give larger downloads their own deadline.
    update.timeout = Some(Duration::from_secs(600));
    let result = update
        .download_and_install(
            |chunk, total| {
                received += chunk as u64;
                if last_report.elapsed() >= Duration::from_millis(150) {
                    let _ = progress.send(Progress::Downloading { received, total });
                    last_report = Instant::now();
                }
            },
            || {
                let _ = progress.send(Progress::Installing);
            },
        )
        .await;
    if let Err(err) = result {
        STOPPING_FOR_UPDATE.store(false, Ordering::Relaxed);
        *available.0.lock().map_err(|e| e.to_string())? = Some(update);
        return Err(err.to_string());
    }
    app.request_restart();
    Ok(())
}
