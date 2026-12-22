mod capture;
mod clipboard;
mod dictation;
mod hotkeys;
mod ocr;
mod win32_window;

use ochi_core::eyes::{EyesEngine, SurfaceState};
use ochi_core::gestures::ModifierGestureRouter;
use ochi_core::input_overlay::InputOverlayReducer;
use ochi_core::models::{
    AppSettings, CaptureRect, ClipKind, ClipRecord, DictationPhase, DictationStatus,
    InputOverlayMode, RecordingPhase, RecordingStatus, StorageUsage,
};
use ochi_core::store::ClipStore;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tauri::menu::{Menu, MenuItem, PredefinedMenuItem, Submenu};
use tauri::tray::TrayIconBuilder;
use tauri::{AppHandle, Emitter, Manager, State};

pub struct AppState {
    pub data_dir: PathBuf,
    pub store: Mutex<ClipStore>,
    pub settings: Mutex<AppSettings>,
    pub gestures: Mutex<ModifierGestureRouter>,
    pub eyes: Mutex<EyesEngine>,
    pub input_overlay: Mutex<InputOverlayReducer>,
    pub dictation_status: Mutex<DictationStatus>,
    pub recording_status: Mutex<RecordingStatus>,
    pub active_recorder: Mutex<Option<capture::ActiveRecorder>>,
    pub active_dictation: Mutex<Option<dictation::ActiveDictation>>,
    pub last_capture_rect: Mutex<Option<CaptureRect>>,
    pub previous_hwnd: Mutex<isize>,
    pub own_write_until: Mutex<Option<Instant>>,
    pub shelf_open: AtomicBool,
    pub draw_open: AtomicBool,
    pub hook_active: AtomicBool,
    pub hotkeys_registered: AtomicUsize,
    pub hotkey_conflict: Mutex<Option<String>>,
}

impl AppState {
    fn settings_path(&self) -> PathBuf {
        self.data_dir.join("settings.json")
    }

    fn persist_settings(&self, settings: &AppSettings) {
        if let Ok(json) = serde_json::to_string_pretty(settings) {
            let _ = std::fs::write(self.settings_path(), json);
        }
    }
}

fn load_settings(data_dir: &PathBuf) -> AppSettings {
    let path = data_dir.join("settings.json");
    std::fs::read_to_string(path)
        .ok()
        .and_then(|raw| serde_json::from_str::<AppSettings>(&raw).ok())
        .unwrap_or_default()
}

pub fn sync_surface_state(app: &AppHandle, state: &Arc<AppState>) {
    let shelf_open = state.shelf_open.load(Ordering::Relaxed);
    let rec_phase = state.recording_status.lock().unwrap().phase;
    let dict_phase = state.dictation_status.lock().unwrap().phase;
    let recording = rec_phase == RecordingPhase::Live || rec_phase == RecordingPhase::Paused;
    let transcribing = dict_phase == DictationPhase::Transcribing;
    let pill_open = recording
        || dict_phase == DictationPhase::Recording
        || dict_phase == DictationPhase::Transcribing
        || dict_phase == DictationPhase::DownloadingModel;

    state.eyes.lock().unwrap().set_surface(SurfaceState {
        shelf_open,
        pill_open,
        recording,
        transcribing,
    });

    if let Some(pill) = app.get_webview_window("pill") {
        if pill_open {
            win32_window::position_top_center(&pill, 440, 48);
            let _ = pill.show();
        } else {
            let _ = pill.hide();
        }
    }

    if let Some(overlay) = app.get_webview_window("overlay") {
        let active = state.input_overlay.lock().unwrap().is_active();
        if active {
            win32_window::configure_overlay_window(&overlay, true, true);
            let _ = overlay.show();
        } else {
            let _ = overlay.hide();
        }
    }
}

pub fn toggle_shelf_window(app: &AppHandle, state: &Arc<AppState>) {
    let open = !state.shelf_open.load(Ordering::Relaxed);
    set_shelf_open_inner(app, state, open);
}

pub fn set_shelf_open_inner(app: &AppHandle, state: &Arc<AppState>, open: bool) {
    state.shelf_open.store(open, Ordering::Relaxed);
    if let Some(shelf) = app.get_webview_window("shelf") {
        if open {
            *state.previous_hwnd.lock().unwrap() = win32_window::foreground_window_handle();
            win32_window::position_top_center(&shelf, 920, 290);
            let _ = shelf.show();
            let _ = shelf.set_focus();
        } else {
            let _ = shelf.hide();
        }
    }
    sync_surface_state(app, state);
}

pub fn toggle_draw_window(app: &AppHandle, state: &Arc<AppState>) {
    let open = !state.draw_open.load(Ordering::Relaxed);
    state.draw_open.store(open, Ordering::Relaxed);
    if let Some(win) = app.get_webview_window("draw") {
        if open {
            let _ = win.show();
            let _ = win.set_focus();
        } else {
            let _ = win.hide();
        }
    }
}

pub fn open_region_picker(app: &AppHandle, state: &Arc<AppState>, intent: &str) {
    set_shelf_open_inner(app, state, false);
    if let Some(picker) = app.get_webview_window("picker") {
        let _ = app.emit("ochi://picker-intent", intent);
        let _ = picker.show();
        let _ = picker.set_focus();
    }
}

// MARK: Tauri IPC commands

#[tauri::command]
fn list_clips(
    state: State<'_, Arc<AppState>>,
    query: Option<String>,
    kind: Option<ClipKind>,
    pinned_only: bool,
    limit: usize,
) -> Result<Vec<ClipRecord>, String> {
    state
        .store
        .lock()
        .unwrap()
        .list(query.as_deref(), kind, pinned_only, limit.clamp(1, 200))
        .map_err(|e| e.to_string())
}

#[tauri::command]
fn paste_clip(
    app: AppHandle,
    state: State<'_, Arc<AppState>>,
    id: String,
    plain_only: bool,
) -> Result<(), String> {
    let prev_hwnd = *state.previous_hwnd.lock().unwrap();
    let auto_paste = state.settings.lock().unwrap().auto_paste;
    clipboard::write_clip_to_clipboard(&state, &id, plain_only)?;
    set_shelf_open_inner(&app, &state, false);
    if auto_paste {
        std::thread::spawn(move || {
            win32_window::restore_foreground_window(prev_hwnd);
            std::thread::sleep(Duration::from_millis(55));
            win32_window::send_ctrl_v();
        });
    }
    Ok(())
}

#[tauri::command]
fn set_clip_pinned(
    app: AppHandle,
    state: State<'_, Arc<AppState>>,
    id: String,
    pinned: bool,
) -> Result<(), String> {
    state
        .store
        .lock()
        .unwrap()
        .set_pinned(&id, pinned)
        .map_err(|e| e.to_string())?;
    let _ = app.emit("ochi://clips-changed", ());
    Ok(())
}

#[tauri::command]
fn update_clip_text(
    app: AppHandle,
    state: State<'_, Arc<AppState>>,
    id: String,
    text: String,
) -> Result<Option<ClipRecord>, String> {
    let updated = state
        .store
        .lock()
        .unwrap()
        .update_text(&id, &text)
        .map_err(|e| e.to_string())?;
    let _ = app.emit("ochi://clips-changed", ());
    Ok(updated)
}

#[tauri::command]
fn delete_clip(app: AppHandle, state: State<'_, Arc<AppState>>, id: String) -> Result<(), String> {
    state
        .store
        .lock()
        .unwrap()
        .delete(&id)
        .map_err(|e| e.to_string())?;
    let _ = app.emit("ochi://clips-changed", ());
    Ok(())
}

#[tauri::command]
fn get_settings(state: State<'_, Arc<AppState>>) -> AppSettings {
    state.settings.lock().unwrap().clone()
}

#[tauri::command]
fn save_settings(
    app: AppHandle,
    state: State<'_, Arc<AppState>>,
    settings: AppSettings,
) -> Result<AppSettings, String> {
    let prev_login = state.settings.lock().unwrap().launch_at_login;
    if prev_login != settings.launch_at_login {
        let _ = win32_window::set_launch_at_login(settings.launch_at_login);
    }
    {
        let mut store = state.store.lock().unwrap();
        let _ = store.set_image_budget(settings.image_storage_gb * 1_000_000_000);
        let _ = store.set_vault_expiry_hours(settings.vault_expiry_hours);
    }
    state
        .input_overlay
        .lock()
        .unwrap()
        .update_settings(settings.input_overlay.clone());
    state
        .eyes
        .lock()
        .unwrap()
        .set_behavior(settings.eyes_follows_pointer, settings.eyes_sleep_enabled);

    if let Some(eyes_win) = app.get_webview_window("eyes") {
        if settings.eyes_enabled {
            let _ = eyes_win.show();
        } else {
            let _ = eyes_win.hide();
        }
    }

    *state.settings.lock().unwrap() = settings.clone();
    state.persist_settings(&settings);
    let _ = app.emit("ochi://settings-changed", settings.clone());
    sync_surface_state(&app, &state);
    Ok(settings)
}

#[tauri::command]
fn get_storage_usage(state: State<'_, Arc<AppState>>) -> StorageUsage {
    let cap_dir = capture::capture_output_dir(&state);
    state.store.lock().unwrap().storage_usage(Some(&cap_dir))
}

#[tauri::command]
fn wipe_storage(app: AppHandle, state: State<'_, Arc<AppState>>) -> Result<(), String> {
    state.store.lock().unwrap().wipe_all().map_err(|e| e.to_string())?;
    let _ = app.emit("ochi://clips-changed", ());
    Ok(())
}

#[tauri::command]
fn erase_vault(app: AppHandle, state: State<'_, Arc<AppState>>) -> Result<usize, String> {
    let count = state
        .store
        .lock()
        .unwrap()
        .erase_vault()
        .map_err(|e| e.to_string())?;
    let _ = app.emit("ochi://clips-changed", ());
    Ok(count)
}

#[tauri::command]
fn list_audio_input_devices() -> Vec<String> {
    dictation::list_input_devices()
}

#[tauri::command]
fn set_shelf_open(app: AppHandle, state: State<'_, Arc<AppState>>, open: bool) {
    set_shelf_open_inner(&app, &state, open);
}

#[tauri::command]
fn open_settings_window(app: AppHandle, tab: Option<String>) {
    if let Some(win) = app.get_webview_window("settings") {
        let _ = tab;
        let _ = win.show();
        let _ = win.unminimize();
        let _ = win.set_focus();
    }
}

#[tauri::command]
fn close_draw_overlay(app: AppHandle, state: State<'_, Arc<AppState>>) {
    state.draw_open.store(false, Ordering::Relaxed);
    if let Some(win) = app.get_webview_window("draw") {
        let _ = win.hide();
    }
}

#[tauri::command]
fn start_region_picker(app: AppHandle, state: State<'_, Arc<AppState>>, intent: String) {
    open_region_picker(&app, &state, &intent);
}

#[tauri::command]
fn complete_region_pick(
    app: AppHandle,
    state: State<'_, Arc<AppState>>,
    intent: String,
    rect: Option<CaptureRect>,
) -> Result<(), String> {
    if let Some(picker) = app.get_webview_window("picker") {
        let _ = picker.hide();
    }
    let Some(rect) = rect else {
        return Ok(());
    };
    let app_clone = app.clone();
    let state_clone = Arc::clone(&state);
    std::thread::spawn(move || {
        // Wait briefly for the translucent picker overlay to hide cleanly before BitBlt/gdigrab
        std::thread::sleep(Duration::from_millis(80));
        match intent.as_str() {
            "record" => {
                let _ = capture::start_recording(&app_clone, &state_clone, rect);
            }
            "ocr" => {
                let _ = capture::capture_screenshot(&app_clone, &state_clone, rect, true);
            }
            _ => {
                let _ = capture::capture_screenshot(&app_clone, &state_clone, rect, false);
            }
        }
    });
    Ok(())
}

#[tauri::command]
fn get_recording_status(state: State<'_, Arc<AppState>>) -> RecordingStatus {
    state.recording_status.lock().unwrap().clone()
}

#[tauri::command]
fn stop_recording(app: AppHandle, state: State<'_, Arc<AppState>>) -> Result<(), String> {
    capture::stop_recording(&app, &state, false)
}

#[tauri::command]
fn discard_recording(app: AppHandle, state: State<'_, Arc<AppState>>) -> Result<(), String> {
    capture::stop_recording(&app, &state, true)
}

#[tauri::command]
fn get_dictation_status(state: State<'_, Arc<AppState>>) -> DictationStatus {
    state.dictation_status.lock().unwrap().clone()
}

#[tauri::command]
fn toggle_dictation(app: AppHandle, state: State<'_, Arc<AppState>>) {
    dictation::toggle_dictation_async(app, Arc::clone(&state));
}

#[tauri::command]
fn cancel_dictation(app: AppHandle, state: State<'_, Arc<AppState>>) -> Result<(), String> {
    dictation::finish_dictation(&app, &state, true)
}

#[tauri::command]
async fn download_dictation_model(
    app: AppHandle,
    state: State<'_, Arc<AppState>>,
) -> Result<(), String> {
    dictation::download_parakeet_model(app, Arc::clone(&state)).await
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct HookStatusResponse {
    active: bool,
    hotkeys_registered: usize,
    conflict: Option<String>,
}

#[tauri::command]
fn get_hook_status(state: State<'_, Arc<AppState>>) -> HookStatusResponse {
    HookStatusResponse {
        active: state.hook_active.load(Ordering::Relaxed),
        hotkeys_registered: state.hotkeys_registered.load(Ordering::Relaxed),
        conflict: state.hotkey_conflict.lock().unwrap().clone(),
    }
}

#[tauri::command]
fn open_welcome_window(app: AppHandle) {
    if let Some(win) = app.get_webview_window("welcome") {
        let _ = win.emit("ochi://welcome-replay", ());
        let _ = win.show();
        let _ = win.set_focus();
    }
}

#[tauri::command]
fn close_welcome_window(app: AppHandle, state: State<'_, Arc<AppState>>) {
    let cloned = {
        let mut s = state.settings.lock().unwrap();
        s.has_seen_welcome = true;
        s.clone()
    };
    state.persist_settings(&cloned);
    let _ = app.emit("ochi://settings-changed", cloned);
    if let Some(win) = app.get_webview_window("welcome") {
        let _ = win.hide();
    }
}

fn setup_tray(app: &tauri::App, state: Arc<AppState>) -> tauri::Result<()> {
    let toggle_shelf = MenuItem::with_id(app, "toggle_shelf", "Toggle Clipboard Shelf", true, None::<&str>)?;
    let pause_capture = MenuItem::with_id(app, "pause_capture", "Pause Capturing", true, None::<&str>)?;

    let shot_item = MenuItem::with_id(app, "capture_shot", "Screenshot Region (Ctrl+Alt+Shift+4)", true, None::<&str>)?;
    let rec_item = MenuItem::with_id(app, "capture_record", "Record Screen (Ctrl+Alt+Shift+5)", true, None::<&str>)?;
    let ocr_item = MenuItem::with_id(app, "capture_ocr", "Copy Text / OCR (Ctrl+Alt+Shift+7)", true, None::<&str>)?;
    let draw_item = MenuItem::with_id(app, "toggle_draw", "Draw on Screen (Shift×2)", true, None::<&str>)?;
    let capture_sub = Submenu::with_items(
        app,
        "Screen Capture",
        true,
        &[&shot_item, &rec_item, &ocr_item, &draw_item],
    )?;

    let ov_off = MenuItem::with_id(app, "overlay_off", "Off", true, None::<&str>)?;
    let ov_rec = MenuItem::with_id(app, "overlay_rec", "During Recording", true, None::<&str>)?;
    let ov_all = MenuItem::with_id(app, "overlay_always", "Always", true, None::<&str>)?;
    let overlay_sub = Submenu::with_items(app, "Input Overlay", true, &[&ov_off, &ov_rec, &ov_all])?;

    let dictate_item = MenuItem::with_id(app, "dictate", "Start/Stop Dictation (Ctrl×2)", true, None::<&str>)?;
    let welcome_item = MenuItem::with_id(app, "welcome", "Quick Tour…", true, None::<&str>)?;
    let settings_item = MenuItem::with_id(app, "settings", "Settings…", true, None::<&str>)?;
    let quit_item = MenuItem::with_id(app, "quit", "Quit Ochi", true, None::<&str>)?;

    let menu = Menu::with_items(
        app,
        &[
            &toggle_shelf,
            &pause_capture,
            &PredefinedMenuItem::separator(app)?,
            &capture_sub,
            &overlay_sub,
            &dictate_item,
            &PredefinedMenuItem::separator(app)?,
            &welcome_item,
            &settings_item,
            &PredefinedMenuItem::separator(app)?,
            &quit_item,
        ],
    )?;

    let mut builder = TrayIconBuilder::new().menu(&menu).tooltip("Ochi");
    if let Some(icon) = app.default_window_icon().cloned() {
        builder = builder.icon(icon);
    }

    builder
        .on_menu_event(move |app, event| match event.id().as_ref() {
            "toggle_shelf" => toggle_shelf_window(app, &state),
            "pause_capture" => {
                let mut s = state.settings.lock().unwrap();
                s.capture_paused = !s.capture_paused;
                let cloned = s.clone();
                drop(s);
                state.persist_settings(&cloned);
                let _ = app.emit("ochi://settings-changed", cloned);
            }
            "capture_shot" => open_region_picker(app, &state, "screenshot"),
            "capture_record" => capture::toggle_or_pick_recording(app, &state),
            "capture_ocr" => open_region_picker(app, &state, "ocr"),
            "toggle_draw" => toggle_draw_window(app, &state),
            "dictate" => dictation::toggle_dictation_async(app.clone(), Arc::clone(&state)),
            "overlay_off" | "overlay_rec" | "overlay_always" => {
                let mode = match event.id().as_ref() {
                    "overlay_rec" => InputOverlayMode::Recording,
                    "overlay_always" => InputOverlayMode::Always,
                    _ => InputOverlayMode::Off,
                };
                let cloned = {
                    let mut s = state.settings.lock().unwrap();
                    s.input_overlay.mode = mode;
                    s.clone()
                };
                state
                    .input_overlay
                    .lock()
                    .unwrap()
                    .update_settings(cloned.input_overlay.clone());
                state.persist_settings(&cloned);
                let _ = app.emit("ochi://settings-changed", cloned);
                sync_surface_state(app, &state);
            }
            "welcome" => {
                if let Some(win) = app.get_webview_window("welcome") {
                    let _ = win.emit("ochi://welcome-replay", ());
                    let _ = win.show();
                    let _ = win.set_focus();
                }
            }
            "settings" => {
                if let Some(win) = app.get_webview_window("settings") {
                    let _ = win.show();
                    let _ = win.set_focus();
                }
            }
            "quit" => app.exit(0),
            _ => {}
        })
        .build(app)?;

    Ok(())
}

fn start_eyes_and_overlay_ticker(app: AppHandle, state: Arc<AppState>) {
    std::thread::Builder::new()
        .name("ochi-eyes-ticker".into())
        .spawn(move || {
            let mut last = Instant::now();
            let start = Instant::now();
            loop {
                std::thread::sleep(Duration::from_millis(33)); // ~30 fps smooth gaze + low CPU
                let dt = last.elapsed().as_secs_f32();
                last = Instant::now();

                if let Some((cx, cy)) = win32_window::cursor_position() {
                    let screen = win32_window::primary_screen_geometry();
                    let nx = ((cx as f32 / screen.width as f32) - 0.5) * 2.0;
                    let ny = ((cy as f32 / screen.height as f32) - 0.15) * 1.4;
                    state.eyes.lock().unwrap().set_pointer_normalized(nx, ny);
                }

                let frame = state.eyes.lock().unwrap().tick(dt);
                let _ = app.emit("ochi://eyes-frame", frame);

                let now = start.elapsed().as_secs_f64();
                let mut ov = state.input_overlay.lock().unwrap();
                if ov.prune(now) {
                    let snap = ov.snapshot();
                    drop(ov);
                    let _ = app.emit("ochi://input-overlay", snap);
                }
            }
        })
        .ok();
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .setup(|app| {
            let data_dir = app
                .path()
                .app_local_data_dir()
                .unwrap_or_else(|_| std::env::temp_dir().join("Ochi"));
            let _ = std::fs::create_dir_all(&data_dir);

            let settings = load_settings(&data_dir);
            let mut store = ClipStore::open(&data_dir)
                .or_else(|_| ClipStore::in_memory(&data_dir))
                .expect("unable to open clip store");
            let _ = store.set_image_budget(settings.image_storage_gb * 1_000_000_000);
            let _ = store.set_vault_expiry_hours(settings.vault_expiry_hours);

            let mut overlay_reducer = InputOverlayReducer::default();
            overlay_reducer.update_settings(settings.input_overlay.clone());

            let dictation_status = DictationStatus {
                model_ready: dictation::is_model_ready(&data_dir),
                ..Default::default()
            };
            let recording_status = RecordingStatus {
                ffmpeg_available: capture::find_ffmpeg().is_some(),
                ..Default::default()
            };

            let mut eyes_engine = EyesEngine::default();
            eyes_engine.set_behavior(settings.eyes_follows_pointer, settings.eyes_sleep_enabled);

            let state = Arc::new(AppState {
                data_dir,
                store: Mutex::new(store),
                settings: Mutex::new(settings.clone()),
                gestures: Mutex::new(ModifierGestureRouter::default()),
                eyes: Mutex::new(eyes_engine),
                input_overlay: Mutex::new(overlay_reducer),
                dictation_status: Mutex::new(dictation_status),
                recording_status: Mutex::new(recording_status),
                active_recorder: Mutex::new(None),
                active_dictation: Mutex::new(None),
                last_capture_rect: Mutex::new(None),
                previous_hwnd: Mutex::new(0),
                own_write_until: Mutex::new(None),
                shelf_open: AtomicBool::new(false),
                draw_open: AtomicBool::new(false),
                hook_active: AtomicBool::new(false),
                hotkeys_registered: AtomicUsize::new(0),
                hotkey_conflict: Mutex::new(None),
            });

            app.manage(Arc::clone(&state));
            setup_tray(app, Arc::clone(&state))?;

            if let Some(eyes) = app.get_webview_window("eyes") {
                win32_window::configure_overlay_window(&eyes, false, true);
                win32_window::position_top_center(&eyes, 200, 40);
                if settings.eyes_enabled {
                    let _ = eyes.show();
                } else {
                    let _ = eyes.hide();
                }
            }

            if let Some(pill) = app.get_webview_window("pill") {
                win32_window::configure_overlay_window(&pill, false, true);
                win32_window::position_top_center(&pill, 440, 48);
            }

            if let Some(overlay) = app.get_webview_window("overlay") {
                win32_window::configure_overlay_window(&overlay, true, true);
            }

            // Keep Settings window hidden on close so Ochi stays alive in the tray
            if let Some(settings_win) = app.get_webview_window("settings") {
                let win_clone = settings_win.clone();
                settings_win.on_window_event(move |event| {
                    if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                        api.prevent_close();
                        let _ = win_clone.hide();
                    }
                });
            }

            if let Some(welcome_win) = app.get_webview_window("welcome") {
                let win_clone = welcome_win.clone();
                let state_clone = Arc::clone(&state);
                welcome_win.on_window_event(move |event| {
                    if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                        api.prevent_close();
                        let cloned = {
                            let mut s = state_clone.settings.lock().unwrap();
                            s.has_seen_welcome = true;
                            s.clone()
                        };
                        state_clone.persist_settings(&cloned);
                        let _ = win_clone.hide();
                    }
                });
                if !settings.has_seen_welcome {
                    let _ = welcome_win.show();
                    let _ = welcome_win.set_focus();
                }
            }

            clipboard::start_clipboard_watcher(app.handle().clone(), Arc::clone(&state));
            hotkeys::start_global_input_thread(app.handle().clone(), Arc::clone(&state));
            start_eyes_and_overlay_ticker(app.handle().clone(), Arc::clone(&state));

            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            list_clips,
            paste_clip,
            set_clip_pinned,
            update_clip_text,
            delete_clip,
            get_settings,
            save_settings,
            get_storage_usage,
            wipe_storage,
            erase_vault,
            list_audio_input_devices,
            set_shelf_open,
            open_settings_window,
            open_welcome_window,
            close_welcome_window,
            close_draw_overlay,
            start_region_picker,
            complete_region_pick,
            get_recording_status,
            stop_recording,
            discard_recording,
            get_dictation_status,
            toggle_dictation,
            cancel_dictation,
            download_dictation_model,
            get_hook_status,
        ])
        .run(tauri::generate_context!())
        .expect("error while running Ochi for Windows");
}
