use crate::ocr;
use crate::win32_window;
use crate::AppState;
use arboard::{Clipboard, ImageData};
use image::{ImageBuffer, Rgba};
use ochi_core::models::{ClipKind, NewClip};
use std::borrow::Cow;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter};
use uuid::Uuid;

pub fn start_clipboard_watcher(app: AppHandle, state: Arc<AppState>) {
    #[cfg(windows)]
    {
        std::thread::Builder::new()
            .name("ochi-clipboard-watcher".into())
            .spawn(move || run_win32_clipboard_loop(app, state))
            .ok();
    }
    #[cfg(not(windows))]
    {
        let _ = (app, state);
    }
}

#[cfg(windows)]
fn run_win32_clipboard_loop(app: AppHandle, state: Arc<AppState>) {
    use std::sync::OnceLock;
    use windows::core::PCWSTR;
    use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
    use windows::Win32::System::DataExchange::{
        AddClipboardFormatListener, RemoveClipboardFormatListener,
    };
    use windows::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows::Win32::UI::WindowsAndMessaging::{
        CreateWindowExW, DefWindowProcW, DispatchMessageW, GetMessageW, RegisterClassW,
        TranslateMessage, HWND_MESSAGE, MSG, WM_CLIPBOARDUPDATE, WNDCLASSW,
    };

    static WATCHER_CTX: OnceLock<(AppHandle, Arc<AppState>)> = OnceLock::new();
    let _ = WATCHER_CTX.set((app, state));

    unsafe extern "system" fn wnd_proc(
        hwnd: HWND,
        msg: u32,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> LRESULT {
        if msg == WM_CLIPBOARDUPDATE {
            if let Some((app, state)) = WATCHER_CTX.get() {
                handle_clipboard_change(app, state);
            }
            return LRESULT(0);
        }
        DefWindowProcW(hwnd, msg, wparam, lparam)
    }

    unsafe {
        let class_name: Vec<u16> = "OchiClipboardListener\0".encode_utf16().collect();
        let hinstance = GetModuleHandleW(None).unwrap_or_default();
        let wc = WNDCLASSW {
            lpfnWndProc: Some(wnd_proc),
            hInstance: hinstance.into(),
            lpszClassName: PCWSTR(class_name.as_ptr()),
            ..Default::default()
        };
        RegisterClassW(&wc);

        let Ok(hwnd) = CreateWindowExW(
            Default::default(),
            PCWSTR(class_name.as_ptr()),
            PCWSTR(class_name.as_ptr()),
            Default::default(),
            0,
            0,
            0,
            0,
            HWND_MESSAGE,
            None,
            hinstance,
            None,
        ) else {
            return;
        };

        let _ = AddClipboardFormatListener(hwnd);
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, HWND::default(), 0, 0).as_bool() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        let _ = RemoveClipboardFormatListener(hwnd);
    }
}

pub fn handle_clipboard_change(app: &AppHandle, state: &Arc<AppState>) {
    {
        let settings = state.settings.lock().unwrap();
        if settings.capture_paused {
            return;
        }
        if let Some(until) = *state.own_write_until.lock().unwrap() {
            if Instant::now() < until {
                return;
            }
        }
        if let Some(app_name) = win32_window::foreground_process_name() {
            if settings
                .ignored_apps
                .iter()
                .any(|ex| ex.eq_ignore_ascii_case(&app_name))
            {
                return;
            }
        }
    }

    let source_app = win32_window::foreground_process_name();
    let Ok(mut cb) = Clipboard::new() else {
        return;
    };

    if let Ok(text) = cb.get_text() {
        if !text.trim().is_empty() {
            let mut store = state.store.lock().unwrap();
            if store
                .upsert(NewClip {
                    kind: None,
                    text,
                    ocr_text: None,
                    source_app,
                    blob_path: None,
                    image_width: None,
                    image_height: None,
                })
                .is_ok()
            {
                drop(store);
                let _ = app.emit("ochi://clips-changed", ());
            }
            return;
        }
    }

    if let Ok(img) = cb.get_image() {
        let blobs_dir = state.store.lock().unwrap().blobs_dir();
        let file_path = blobs_dir.join(format!("{}.png", Uuid::new_v4()));
        if save_arboard_png(&img, &file_path).is_ok() {
            let ocr_enabled = state.settings.lock().unwrap().ocr_images;
            let saved = state.store.lock().unwrap().upsert(NewClip {
                kind: Some(ClipKind::Image),
                text: String::new(),
                ocr_text: None,
                source_app,
                blob_path: Some(file_path.to_string_lossy().into_owned()),
                image_width: Some(img.width as u32),
                image_height: Some(img.height as u32),
            });
            if let Ok(record) = saved {
                let _ = app.emit("ochi://clips-changed", ());
                if ocr_enabled {
                    let app_clone = app.clone();
                    let state_clone = Arc::clone(state);
                    let id = record.id.clone();
                    std::thread::spawn(move || {
                        if let Ok(text) = ocr::recognize_image_file(&file_path) {
                            if !text.trim().is_empty() {
                                let _ = state_clone.store.lock().unwrap().set_ocr_text(&id, &text);
                                let _ = app_clone.emit("ochi://clips-changed", ());
                            }
                        }
                    });
                }
            }
        }
    }
}

fn save_arboard_png(img: &ImageData<'_>, path: &PathBuf) -> Result<(), String> {
    let buf: ImageBuffer<Rgba<u8>, Vec<u8>> =
        ImageBuffer::from_raw(img.width as u32, img.height as u32, img.bytes.to_vec())
            .ok_or_else(|| "invalid RGBA buffer dimensions".to_string())?;
    buf.save(path).map_err(|e| e.to_string())
}

pub fn write_clip_to_clipboard(
    state: &Arc<AppState>,
    id: &str,
    plain_only: bool,
) -> Result<(), String> {
    let clip = state
        .store
        .lock()
        .unwrap()
        .get(id)
        .map_err(|e| e.to_string())?
        .ok_or_else(|| "clip not found".to_string())?;

    *state.own_write_until.lock().unwrap() = Some(Instant::now() + Duration::from_millis(650));

    let mut cb = Clipboard::new().map_err(|e| e.to_string())?;
    if clip.kind == ClipKind::Image && !plain_only {
        if let Some(path) = clip.blob_path.as_deref() {
            let dyn_img = image::open(path).map_err(|e| e.to_string())?;
            let rgba = dyn_img.to_rgba8();
            let (w, h) = rgba.dimensions();
            cb.set_image(ImageData {
                width: w as usize,
                height: h as usize,
                bytes: Cow::Owned(rgba.into_raw()),
            })
            .map_err(|e| e.to_string())?;
            return Ok(());
        }
    }

    let text = if clip.kind == ClipKind::Image {
        clip.ocr_text
            .filter(|s| !s.trim().is_empty())
            .or(clip.blob_path)
            .unwrap_or_default()
    } else {
        clip.text
    };
    cb.set_text(text).map_err(|e| e.to_string())?;
    Ok(())
}

pub fn write_text_only(state: &Arc<AppState>, text: &str) -> Result<(), String> {
    *state.own_write_until.lock().unwrap() = Some(Instant::now() + Duration::from_millis(650));
    let mut cb = Clipboard::new().map_err(|e| e.to_string())?;
    cb.set_text(text.to_string()).map_err(|e| e.to_string())?;
    Ok(())
}

pub fn write_text_and_paste(state: &Arc<AppState>, text: &str, target_hwnd: isize) -> Result<(), String> {
    write_text_only(state, text)?;
    let auto_paste = state.settings.lock().unwrap().auto_paste;
    if auto_paste {
        win32_window::restore_foreground_window(target_hwnd);
        std::thread::sleep(Duration::from_millis(45));
        win32_window::send_ctrl_v();
    }
    Ok(())
}
