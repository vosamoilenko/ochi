use crate::{clipboard, ocr, AppState};
use arboard::{Clipboard, ImageData};
use chrono::Local;
use image::{ImageBuffer, Rgba};
use ochi_core::models::{CaptureRect, ClipKind, NewClip, RecordingPhase};
use std::borrow::Cow;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter};
use uuid::Uuid;

pub fn find_ffmpeg() -> Option<PathBuf> {
    if let Ok(output) = Command::new("where").arg("ffmpeg").output() {
        if output.status.success() {
            let stdout = String::from_utf8_lossy(&output.stdout);
            if let Some(first) = stdout.lines().next() {
                let p = PathBuf::from(first.trim());
                if p.exists() {
                    return Some(p);
                }
            }
        }
    }
    if let Some(local) = std::env::var_os("LOCALAPPDATA") {
        let bundled = PathBuf::from(local).join("Ochi").join("bin").join("ffmpeg.exe");
        if bundled.exists() {
            return Some(bundled);
        }
    }
    None
}

pub fn capture_output_dir(state: &Arc<AppState>) -> PathBuf {
    let configured = state.settings.lock().unwrap().capture_folder.clone();
    if !configured.trim().is_empty() {
        let p = PathBuf::from(configured);
        let _ = std::fs::create_dir_all(&p);
        return p;
    }
    let dir = state.data_dir.join("captures");
    let _ = std::fs::create_dir_all(&dir);
    dir
}

/// Captures a desktop region using native Win32 GDI `BitBlt` (works with zero external dependencies),
/// saves PNG, copies to clipboard, optionally runs Windows.Media.Ocr, and adds it to the clip shelf.
#[cfg(windows)]
pub fn capture_screenshot(
    app: &AppHandle,
    state: &Arc<AppState>,
    rect: CaptureRect,
    ocr_only: bool,
) -> Result<PathBuf, String> {
    use windows::Win32::Graphics::Gdi::{
        BitBlt, CreateCompatibleBitmap, CreateCompatibleDC, DeleteDC, DeleteObject, GetDC,
        GetDIBits, ReleaseDC, SelectObject, BITMAPINFO, BITMAPINFOHEADER, BI_RGB, DIB_RGB_COLORS,
        SRCCOPY,
    };

    let width = rect.width.max(1);
    let height = rect.height.max(1);
    *state.last_capture_rect.lock().unwrap() = Some(rect);

    let mut rgba_bytes = vec![0u8; (width * height * 4) as usize];

    unsafe {
        let screen_dc = GetDC(None);
        if screen_dc.is_invalid() {
            return Err("GetDC failed".into());
        }
        let mem_dc = CreateCompatibleDC(screen_dc);
        let bitmap = CreateCompatibleBitmap(screen_dc, width as i32, height as i32);
        let old = SelectObject(mem_dc, bitmap);
        let blt = BitBlt(
            mem_dc,
            0,
            0,
            width as i32,
            height as i32,
            screen_dc,
            rect.x,
            rect.y,
            SRCCOPY,
        );

        let mut bmi = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: width as i32,
                biHeight: -(height as i32), // top-down
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB.0,
                ..Default::default()
            },
            ..Default::default()
        };

        if blt.is_ok() {
            GetDIBits(
                mem_dc,
                bitmap,
                0,
                height,
                Some(rgba_bytes.as_mut_ptr() as *mut _),
                &mut bmi,
                DIB_RGB_COLORS,
            );
        }

        SelectObject(mem_dc, old);
        let _ = DeleteObject(bitmap);
        let _ = DeleteDC(mem_dc);
        ReleaseDC(None, screen_dc);

        if blt.is_err() {
            return Err("BitBlt failed".into());
        }
    }

    // Swizzle BGRA -> RGBA and force opaque alpha
    for px in rgba_bytes.chunks_exact_mut(4) {
        px.swap(0, 2);
        px[3] = 255;
    }

    let ts = Local::now().format("%Y-%m-%d_%H-%M-%S");
    let out_dir = capture_output_dir(state);
    let out_path = out_dir.join(format!("Ochi_{ts}.png"));

    let img: ImageBuffer<Rgba<u8>, Vec<u8>> =
        ImageBuffer::from_raw(width, height, rgba_bytes.clone())
            .ok_or_else(|| "invalid screenshot dimensions".to_string())?;
    img.save(&out_path).map_err(|e| e.to_string())?;

    if ocr_only {
        let recognized = ocr::recognize_image_file(&out_path).unwrap_or_default();
        if !recognized.trim().is_empty() {
            *state.own_write_until.lock().unwrap() = Some(Instant::now() + Duration::from_millis(650));
            if let Ok(mut cb) = Clipboard::new() {
                let _ = cb.set_text(recognized.clone());
            }
            let _ = state.store.lock().unwrap().upsert(NewClip {
                kind: None,
                text: recognized,
                ocr_text: None,
                source_app: Some("Ochi OCR".into()),
                blob_path: None,
                image_width: None,
                image_height: None,
            });
            let _ = app.emit("ochi://clips-changed", ());
        }
        return Ok(out_path);
    }

    // Copy screenshot image to clipboard and record in shelf
    *state.own_write_until.lock().unwrap() = Some(Instant::now() + Duration::from_millis(650));
    if let Ok(mut cb) = Clipboard::new() {
        let _ = cb.set_image(ImageData {
            width: width as usize,
            height: height as usize,
            bytes: Cow::Owned(rgba_bytes),
        });
    }

    let ocr_text = if state.settings.lock().unwrap().ocr_images {
        ocr::recognize_image_file(&out_path).ok().filter(|s| !s.trim().is_empty())
    } else {
        None
    };

    let _ = state.store.lock().unwrap().upsert(NewClip {
        kind: Some(ClipKind::Image),
        text: String::new(),
        ocr_text,
        source_app: Some("Ochi Capture".into()),
        blob_path: Some(out_path.to_string_lossy().into_owned()),
        image_width: Some(width),
        image_height: Some(height),
    });
    let _ = app.emit("ochi://clips-changed", ());
    Ok(out_path)
}

#[cfg(not(windows))]
pub fn capture_screenshot(
    _app: &AppHandle,
    _state: &Arc<AppState>,
    _rect: CaptureRect,
    _ocr_only: bool,
) -> Result<PathBuf, String> {
    Err("Screenshot capture is only supported on Windows".into())
}

pub struct ActiveRecorder {
    pub child: Child,
    pub output_path: PathBuf,
    pub started_at: Instant,
}

pub fn toggle_or_pick_recording(app: &AppHandle, state: &Arc<AppState>) {
    let is_live = state.recording_status.lock().unwrap().phase == RecordingPhase::Live;
    if is_live {
        let _ = stop_recording(app, state, false);
    } else {
        crate::open_region_picker(app, state, "record");
    }
}

pub fn start_recording(app: &AppHandle, state: &Arc<AppState>, rect: CaptureRect) -> Result<(), String> {
    let Some(ffmpeg) = find_ffmpeg() else {
        let mut st = state.recording_status.lock().unwrap();
        st.ffmpeg_available = false;
        st.error = Some("FFmpeg not found. Install via `winget install Gyan.FFmpeg`.".into());
        let snapshot = st.clone();
        drop(st);
        let _ = app.emit("ochi://recording-status", snapshot);
        return Err("FFmpeg not found".into());
    };

    let settings = state.settings.lock().unwrap().clone();
    let preset = settings.capture_preset;
    let ts = Local::now().format("%Y-%m-%d_%H-%M-%S");
    let out_path = capture_output_dir(state).join(format!("Ochi_Recording_{ts}.mp4"));

    // Ensure even dimensions for yuv420p H.264 encoding
    let w = (rect.width & !1).max(2);
    let h = (rect.height & !1).max(2);

    let mut cmd = Command::new(&ffmpeg);
    cmd.args([
        "-y",
        "-f",
        "gdigrab",
        "-framerate",
        &preset.fps().to_string(),
        "-offset_x",
        &rect.x.to_string(),
        "-offset_y",
        &rect.y.to_string(),
        "-video_size",
        &format!("{w}x{h}"),
        "-i",
        "desktop",
    ]);

    if settings.record_mic && !settings.record_mic_device.is_empty() {
        cmd.args([
            "-f",
            "dshow",
            "-i",
            &format!("audio={}", settings.record_mic_device),
        ]);
    }

    cmd.args([
        "-c:v",
        "libx264",
        "-preset",
        "veryfast",
        "-crf",
        &preset.crf().to_string(),
        "-pix_fmt",
        "yuv420p",
        "-movflags",
        "+faststart",
    ]);
    cmd.arg(&out_path);
    cmd.stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null());

    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x08000000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    let child = cmd.spawn().map_err(|e| format!("Failed to start ffmpeg: {e}"))?;
    *state.active_recorder.lock().unwrap() = Some(ActiveRecorder {
        child,
        output_path: out_path.clone(),
        started_at: Instant::now(),
    });

    {
        let mut st = state.recording_status.lock().unwrap();
        st.phase = RecordingPhase::Live;
        st.elapsed_secs = 0;
        st.output_height = h.min(preset.max_long_side());
        st.ffmpeg_available = true;
        st.error = None;
        let _ = app.emit("ochi://recording-status", st.clone());
    }

    state.input_overlay.lock().unwrap().set_recording(true);
    crate::sync_surface_state(app, state);

    // Spawn 1s elapsed timer
    let app_timer = app.clone();
    let st_timer = Arc::clone(state);
    std::thread::spawn(move || loop {
        std::thread::sleep(Duration::from_secs(1));
        let mut guard = st_timer.active_recorder.lock().unwrap();
        let Some(rec) = guard.as_mut() else { break };
        if let Ok(Some(_)) = rec.child.try_wait() {
            break;
        }
        let elapsed = rec.started_at.elapsed().as_secs();
        drop(guard);
        let mut status = st_timer.recording_status.lock().unwrap();
        if status.phase != RecordingPhase::Live {
            break;
        }
        status.elapsed_secs = elapsed;
        let _ = app_timer.emit("ochi://recording-status", status.clone());
    });

    Ok(())
}

/// One small frame for the shelf card; the movie itself stays where it was saved.
fn recording_still(state: &Arc<AppState>, movie: &Path, length: Duration) -> Option<String> {
    let ffmpeg = find_ffmpeg()?;
    let still = state
        .store
        .lock()
        .unwrap()
        .blobs_dir()
        .join(format!("{}.jpg", Uuid::new_v4()));
    // A moment in, not the first frame: a recording often opens on the picker still closing.
    let moment = (length.as_secs_f64() / 4.0).min(1.0);
    let mut cmd = Command::new(ffmpeg);
    cmd.args(["-y", "-ss", &format!("{moment:.2}"), "-i"])
        .arg(movie)
        .args(["-frames:v", "1", "-vf", "scale=400:-2"])
        .arg(&still)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x08000000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }
    let _ = cmd.status().ok()?;
    still.exists().then(|| still.to_string_lossy().into_owned())
}

pub fn stop_recording(app: &AppHandle, state: &Arc<AppState>, discard: bool) -> Result<(), String> {
    let active = state.active_recorder.lock().unwrap().take();
    if let Some(mut rec) = active {
        if let Some(mut stdin) = rec.child.stdin.take() {
            let _ = stdin.write_all(b"q\n");
            let _ = stdin.flush();
        }
        let _ = rec.child.wait();
        if discard {
            let _ = std::fs::remove_file(&rec.output_path);
        } else if rec.output_path.exists() {
            let path_str = rec.output_path.to_string_lossy().into_owned();
            // Copy the saved recording path to the clipboard without firing Ctrl+V into the active window.
            let _ = clipboard::write_text_only(state, &path_str);
            let still = recording_still(state, &rec.output_path, rec.started_at.elapsed());
            let _ = state.store.lock().unwrap().upsert(NewClip {
                kind: Some(ClipKind::File),
                text: path_str.clone(),
                ocr_text: None,
                source_app: Some("Ochi Recording".into()),
                blob_path: still,
                image_width: None,
                image_height: None,
            });
            let _ = app.emit("ochi://clips-changed", ());
            state.recording_status.lock().unwrap().last_output_path = Some(path_str);
        }
    }

    {
        let mut st = state.recording_status.lock().unwrap();
        st.phase = RecordingPhase::Idle;
        st.elapsed_secs = 0;
        let _ = app.emit("ochi://recording-status", st.clone());
    }
    state.input_overlay.lock().unwrap().set_recording(false);
    crate::sync_surface_state(app, state);
    Ok(())
}
