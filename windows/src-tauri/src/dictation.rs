use crate::{clipboard, win32_window, AppState};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use ochi_core::models::{DictationPhase, NewClip};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use tauri::{AppHandle, Emitter};

const PARAKEET_MODEL_DIR: &str = "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8";
const PARAKEET_MODEL_URL: &str = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2";

pub struct ActiveDictation {
    pub stop_flag: Arc<AtomicBool>,
    pub samples: Arc<Mutex<Vec<f32>>>,
    pub sample_rate: u32,
    pub target_hwnd: isize,
}

pub fn list_input_devices() -> Vec<String> {
    let host = cpal::default_host();
    let Ok(devices) = host.input_devices() else {
        return Vec::new();
    };
    devices.filter_map(|d| d.name().ok()).collect()
}

pub fn models_dir(data_dir: &Path) -> PathBuf {
    data_dir.join("models")
}

pub fn parakeet_dir(data_dir: &Path) -> PathBuf {
    models_dir(data_dir).join(PARAKEET_MODEL_DIR)
}

pub fn is_model_ready(data_dir: &Path) -> bool {
    let dir = parakeet_dir(data_dir);
    dir.join("tokens.txt").exists()
        && (dir.join("encoder.int8.onnx").exists() || dir.join("encoder.onnx").exists())
}

pub fn toggle_dictation_async(app: AppHandle, state: Arc<AppState>) {
    let phase = state.dictation_status.lock().unwrap().phase;
    match phase {
        DictationPhase::Recording => {
            std::thread::spawn(move || {
                let _ = finish_dictation(&app, &state, false);
            });
        }
        DictationPhase::Idle | DictationPhase::Error => {
            std::thread::spawn(move || {
                if let Err(err) = start_dictation(&app, &state) {
                    let mut st = state.dictation_status.lock().unwrap();
                    st.phase = DictationPhase::Error;
                    st.error = Some(err);
                    let _ = app.emit("ochi://dictation-status", st.clone());
                }
            });
        }
        _ => {}
    }
}

pub fn start_dictation(app: &AppHandle, state: &Arc<AppState>) -> Result<(), String> {
    let target_hwnd = win32_window::foreground_window_handle();
    let preferred_mic = state.settings.lock().unwrap().dictation_mic_device.clone();

    let host = cpal::default_host();
    let device = if !preferred_mic.is_empty() {
        host.input_devices()
            .ok()
            .and_then(|mut ds| ds.find(|d| d.name().ok().as_deref() == Some(preferred_mic.as_str())))
            .or_else(|| host.default_input_device())
    } else {
        host.default_input_device()
    }
    .ok_or_else(|| "No microphone input device available".to_string())?;

    let config = device
        .default_input_config()
        .map_err(|e| format!("Mic config error: {e}"))?;
    let sample_rate = config.sample_rate().0;
    let channels = config.channels() as usize;

    let stop_flag = Arc::new(AtomicBool::new(false));
    let samples = Arc::new(Mutex::new(Vec::<f32>::with_capacity(sample_rate as usize * 15)));

    *state.active_dictation.lock().unwrap() = Some(ActiveDictation {
        stop_flag: Arc::clone(&stop_flag),
        samples: Arc::clone(&samples),
        sample_rate,
        target_hwnd,
    });

    {
        let mut st = state.dictation_status.lock().unwrap();
        st.phase = DictationPhase::Recording;
        st.rms_level = 0.0;
        st.live_text = String::new();
        st.model_ready = is_model_ready(&state.data_dir);
        st.error = None;
        let _ = app.emit("ochi://dictation-status", st.clone());
    }
    crate::sync_surface_state(app, state);

    let app_emit = app.clone();
    let st_emit = Arc::clone(state);
    let stop_clone = Arc::clone(&stop_flag);
    let samples_clone = Arc::clone(&samples);

    std::thread::spawn(move || {
        let stream_res = match config.sample_format() {
            cpal::SampleFormat::F32 => device.build_input_stream(
                &config.into(),
                move |data: &[f32], _| {
                    push_mono_f32(&samples_clone, data, channels, &st_emit, &app_emit);
                },
                |_| {},
                None,
            ),
            cpal::SampleFormat::I16 => device.build_input_stream(
                &config.into(),
                move |data: &[i16], _| {
                    let converted: Vec<f32> = data.iter().map(|&s| s as f32 / 32768.0).collect();
                    push_mono_f32(&samples_clone, &converted, channels, &st_emit, &app_emit);
                },
                |_| {},
                None,
            ),
            _ => return,
        };

        let Ok(stream) = stream_res else { return };
        if stream.play().is_err() {
            return;
        }
        while !stop_clone.load(Ordering::Relaxed) {
            std::thread::sleep(std::time::Duration::from_millis(25));
        }
        drop(stream);
    });

    Ok(())
}

fn push_mono_f32(
    buf: &Arc<Mutex<Vec<f32>>>,
    interleaved: &[f32],
    channels: usize,
    state: &Arc<AppState>,
    app: &AppHandle,
) {
    let ch = channels.max(1);
    let mut sum_sq = 0.0f32;
    let mut count = 0usize;
    {
        let mut out = buf.lock().unwrap();
        for frame in interleaved.chunks(ch) {
            let mono = frame.iter().sum::<f32>() / ch as f32;
            out.push(mono);
            sum_sq += mono * mono;
            count += 1;
        }
    }
    if count > 0 {
        let rms = (sum_sq / count as f32).sqrt().min(1.0);
        let mut st = state.dictation_status.lock().unwrap();
        st.rms_level = rms;
        let _ = app.emit("ochi://dictation-status", st.clone());
    }
}

pub fn finish_dictation(app: &AppHandle, state: &Arc<AppState>, cancel: bool) -> Result<(), String> {
    let active = state.active_dictation.lock().unwrap().take();
    let Some(active) = active else {
        return Ok(());
    };
    active.stop_flag.store(true, Ordering::Relaxed);
    std::thread::sleep(std::time::Duration::from_millis(60));

    if cancel {
        let mut st = state.dictation_status.lock().unwrap();
        st.phase = DictationPhase::Idle;
        st.rms_level = 0.0;
        let _ = app.emit("ochi://dictation-status", st.clone());
        crate::sync_surface_state(app, state);
        return Ok(());
    }

    {
        let mut st = state.dictation_status.lock().unwrap();
        st.phase = DictationPhase::Transcribing;
        st.rms_level = 0.0;
        let _ = app.emit("ochi://dictation-status", st.clone());
    }
    crate::sync_surface_state(app, state);

    let raw = active.samples.lock().unwrap().clone();
    let resampled = resample_linear(&raw, active.sample_rate, 16_000);
    let wav_path = state.data_dir.join("last_dictation.wav");
    write_wav_16k(&wav_path, &resampled)?;

    let transcript = run_local_transcriber(&state.data_dir, &wav_path);

    match transcript {
        Ok(text) if !text.trim().is_empty() => {
            let clean = text.trim().to_string();
            let _ = clipboard::write_text_and_paste(state, &clean, active.target_hwnd);
            let _ = state.store.lock().unwrap().upsert(NewClip {
                kind: None,
                text: clean.clone(),
                ocr_text: None,
                source_app: Some("Ochi Dictation".into()),
                blob_path: None,
                image_width: None,
                image_height: None,
            });
            let _ = app.emit("ochi://clips-changed", ());
            let mut st = state.dictation_status.lock().unwrap();
            st.phase = DictationPhase::Idle;
            st.live_text = clean;
            st.error = None;
            let _ = app.emit("ochi://dictation-status", st.clone());
        }
        Ok(_) => {
            let mut st = state.dictation_status.lock().unwrap();
            st.phase = DictationPhase::Idle;
            let _ = app.emit("ochi://dictation-status", st.clone());
        }
        Err(err) => {
            let mut st = state.dictation_status.lock().unwrap();
            st.phase = DictationPhase::Error;
            st.error = Some(err);
            let _ = app.emit("ochi://dictation-status", st.clone());
        }
    }

    crate::sync_surface_state(app, state);
    Ok(())
}

pub async fn download_parakeet_model(app: AppHandle, state: Arc<AppState>) -> Result<(), String> {
    {
        let mut st = state.dictation_status.lock().unwrap();
        st.phase = DictationPhase::DownloadingModel;
        st.download_progress = Some(0.0);
        st.error = None;
        let _ = app.emit("ochi://dictation-status", st.clone());
    }
    crate::sync_surface_state(&app, &state);

    let dest_root = models_dir(&state.data_dir);
    std::fs::create_dir_all(&dest_root).map_err(|e| e.to_string())?;
    let archive_path = dest_root.join("parakeet-v3.tar.bz2");

    let resp = reqwest::get(PARAKEET_MODEL_URL)
        .await
        .map_err(|e| format!("Download failed: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!("Model download returned HTTP {}", resp.status()));
    }
    let bytes = resp.bytes().await.map_err(|e| e.to_string())?;
    std::fs::write(&archive_path, &bytes).map_err(|e| e.to_string())?;

    let unpack_root = dest_root.clone();
    let archive_clone = archive_path.clone();
    tokio::task::spawn_blocking(move || -> Result<(), String> {
        let file = std::fs::File::open(&archive_clone).map_err(|e| e.to_string())?;
        let decoder = bzip2::read::BzDecoder::new(file);
        let mut archive = tar::Archive::new(decoder);
        archive.unpack(&unpack_root).map_err(|e| e.to_string())?;
        let _ = std::fs::remove_file(&archive_clone);
        Ok(())
    })
    .await
    .map_err(|e| e.to_string())??;

    {
        let mut st = state.dictation_status.lock().unwrap();
        st.phase = DictationPhase::Idle;
        st.model_ready = is_model_ready(&state.data_dir);
        st.download_progress = None;
        let _ = app.emit("ochi://dictation-status", st.clone());
    }
    crate::sync_surface_state(&app, &state);
    Ok(())
}

fn run_local_transcriber(data_dir: &Path, wav_path: &Path) -> Result<String, String> {
    let model = parakeet_dir(data_dir);
    let sherpa_bin = find_binary(&["sherpa-onnx-offline", "sherpa-onnx-offline.exe"], data_dir);

    if let Some(bin) = sherpa_bin {
        if is_model_ready(data_dir) {
            let encoder = if model.join("encoder.int8.onnx").exists() {
                model.join("encoder.int8.onnx")
            } else {
                model.join("encoder.onnx")
            };
            let decoder = if model.join("decoder.int8.onnx").exists() {
                model.join("decoder.int8.onnx")
            } else {
                model.join("decoder.onnx")
            };
            let joiner = if model.join("joiner.int8.onnx").exists() {
                model.join("joiner.int8.onnx")
            } else {
                model.join("joiner.onnx")
            };
            let out = Command::new(bin)
                .args([
                    "--model-type=nemo_transducer",
                    &format!("--tokens={}", model.join("tokens.txt").display()),
                    &format!("--encoder={}", encoder.display()),
                    &format!("--decoder={}", decoder.display()),
                    &format!("--joiner={}", joiner.display()),
                ])
                .arg(wav_path)
                .output()
                .map_err(|e| format!("sherpa-onnx failed: {e}"))?;

            let combined = format!(
                "{}\n{}",
                String::from_utf8_lossy(&out.stdout),
                String::from_utf8_lossy(&out.stderr)
            );
            if let Some(line) = combined.lines().rev().find(|l| !l.trim().is_empty()) {
                return Ok(line.trim().to_string());
            }
        }
    }

    if let Some(whisper) = find_binary(&["whisper-cli", "whisper-cli.exe"], data_dir) {
        let model_bin = models_dir(data_dir).join("ggml-base.en.bin");
        if model_bin.exists() {
            let out = Command::new(whisper)
                .args(["-m", &model_bin.to_string_lossy(), "-nt", "-f"])
                .arg(wav_path)
                .output()
                .map_err(|e| format!("whisper-cli failed: {e}"))?;
            return Ok(String::from_utf8_lossy(&out.stdout).trim().to_string());
        }
    }

    Err("Local speech engine not installed yet. Open Settings → Dictation to download Parakeet v3 and install sherpa-onnx-offline.".into())
}

fn find_binary(names: &[&str], data_dir: &Path) -> Option<PathBuf> {
    for name in names {
        let local = data_dir.join("bin").join(name);
        if local.exists() {
            return Some(local);
        }
        if let Ok(out) = Command::new("where").arg(name).output() {
            if out.status.success() {
                if let Some(first) = String::from_utf8_lossy(&out.stdout).lines().next() {
                    let p = PathBuf::from(first.trim());
                    if p.exists() {
                        return Some(p);
                    }
                }
            }
        }
    }
    None
}

fn resample_linear(input: &[f32], from_rate: u32, to_rate: u32) -> Vec<f32> {
    if input.is_empty() || from_rate == to_rate {
        return input.to_vec();
    }
    let ratio = from_rate as f64 / to_rate as f64;
    let out_len = ((input.len() as f64) / ratio).round() as usize;
    let mut out = Vec::with_capacity(out_len);
    for i in 0..out_len {
        let src = i as f64 * ratio;
        let idx = src.floor() as usize;
        let frac = (src - idx as f64) as f32;
        let a = input.get(idx).copied().unwrap_or(0.0);
        let b = input.get(idx + 1).copied().unwrap_or(a);
        out.push(a + (b - a) * frac);
    }
    out
}

fn write_wav_16k(path: &Path, samples: &[f32]) -> Result<(), String> {
    let spec = hound::WavSpec {
        channels: 1,
        sample_rate: 16_000,
        bits_per_sample: 16,
        sample_format: hound::SampleFormat::Int,
    };
    let mut writer = hound::WavWriter::create(path, spec).map_err(|e| e.to_string())?;
    for &s in samples {
        let i16_sample = (s.clamp(-1.0, 1.0) * 32767.0) as i16;
        writer.write_sample(i16_sample).map_err(|e| e.to_string())?;
    }
    writer.finalize().map_err(|e| e.to_string())?;
    Ok(())
}
