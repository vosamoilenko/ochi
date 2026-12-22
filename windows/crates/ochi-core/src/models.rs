use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ClipKind {
    Text,
    Link,
    Color,
    Gradient,
    Code,
    Image,
    File,
    Secret,
}

impl ClipKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Text => "text",
            Self::Link => "link",
            Self::Color => "color",
            Self::Gradient => "gradient",
            Self::Code => "code",
            Self::Image => "image",
            Self::File => "file",
            Self::Secret => "secret",
        }
    }

    pub fn parse(raw: &str) -> Self {
        match raw {
            "link" => Self::Link,
            "color" => Self::Color,
            "gradient" => Self::Gradient,
            "code" => Self::Code,
            "image" => Self::Image,
            "file" => Self::File,
            "secret" => Self::Secret,
            _ => Self::Text,
        }
    }

    pub fn all() -> &'static [ClipKind] {
        &[
            Self::Text,
            Self::Link,
            Self::Color,
            Self::Gradient,
            Self::Code,
            Self::Image,
            Self::File,
            Self::Secret,
        ]
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClipRecord {
    pub id: String,
    pub kind: ClipKind,
    pub text: String,
    pub ocr_text: Option<String>,
    pub source_app: Option<String>,
    pub blob_path: Option<String>,
    pub image_width: Option<u32>,
    pub image_height: Option<u32>,
    pub language: Option<String>,
    pub color_hex: Option<String>,
    pub pinned: bool,
    pub created_at: i64,
    pub updated_at: i64,
    pub expires_at: Option<i64>,
    pub content_hash: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NewClip {
    pub kind: Option<ClipKind>,
    pub text: String,
    pub ocr_text: Option<String>,
    pub source_app: Option<String>,
    pub blob_path: Option<String>,
    pub image_width: Option<u32>,
    pub image_height: Option<u32>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum InputOverlayMode {
    Off,
    Recording,
    Always,
}

impl Default for InputOverlayMode {
    fn default() -> Self {
        Self::Off
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum InputOverlayPosition {
    TopLeft,
    TopRight,
    BottomLeft,
    BottomCenter,
    BottomRight,
}

impl Default for InputOverlayPosition {
    fn default() -> Self {
        Self::BottomCenter
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InputOverlaySettings {
    pub mode: InputOverlayMode,
    pub shows_keys: bool,
    pub shows_clicks: bool,
    pub position: InputOverlayPosition,
}

impl Default for InputOverlaySettings {
    fn default() -> Self {
        Self {
            mode: InputOverlayMode::Off,
            shows_keys: true,
            shows_clicks: true,
            position: InputOverlayPosition::BottomCenter,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CapturePreset {
    Small,
    Medium,
    Large,
}

impl Default for CapturePreset {
    fn default() -> Self {
        Self::Medium
    }
}

impl CapturePreset {
    pub fn max_long_side(&self) -> u32 {
        match self {
            Self::Small => 1280,
            Self::Medium => 1920,
            Self::Large => 2560,
        }
    }

    pub fn fps(&self) -> u32 {
        match self {
            Self::Small => 24,
            Self::Medium => 30,
            Self::Large => 60,
        }
    }

    pub fn crf(&self) -> u8 {
        match self {
            Self::Small => 28,
            Self::Medium => 23,
            Self::Large => 19,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HotkeySettings {
    pub toggle_shelf: String,
    pub paste_plain: String,
    pub screenshot: String,
    pub record_region: String,
    pub copy_text_ocr: String,
    pub repeat_screenshot: String,
    pub double_ctrl_dictate: bool,
    pub double_shift_draw: bool,
    pub double_ctrl_shift_record: bool,
}

impl Default for HotkeySettings {
    fn default() -> Self {
        Self {
            toggle_shelf: "Alt+Shift+K".to_string(),
            paste_plain: "Alt+Shift+V".to_string(),
            screenshot: "Ctrl+Alt+Shift+4".to_string(),
            record_region: "Ctrl+Alt+Shift+5".to_string(),
            copy_text_ocr: "Ctrl+Alt+Shift+7".to_string(),
            repeat_screenshot: "Ctrl+Alt+Shift+8".to_string(),
            double_ctrl_dictate: true,
            double_shift_draw: true,
            double_ctrl_shift_record: true,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AppSettings {
    pub launch_at_login: bool,
    pub auto_paste: bool,
    pub ocr_images: bool,
    pub capture_paused: bool,
    pub gestures_muted: bool,
    #[serde(default = "default_image_storage_gb")]
    pub image_storage_gb: u64,
    pub vault_expiry_hours: u64,
    pub ignored_apps: Vec<String>,
    pub input_overlay: InputOverlaySettings,
    pub hotkeys: HotkeySettings,
    pub capture_preset: CapturePreset,
    pub record_system_audio: bool,
    pub record_mic: bool,
    pub record_mic_device: String,
    pub capture_folder: String,
    pub dictation_mic_device: String,
    pub dictation_live_preview: bool,
    pub eyes_enabled: bool,
    pub eyes_size: f32,
    #[serde(default = "default_true")]
    pub eyes_follows_pointer: bool,
    #[serde(default = "default_true")]
    pub eyes_sleep_enabled: bool,
    #[serde(default = "default_card_scale")]
    pub shelf_card_scale: f32,
    #[serde(default = "default_frame_style")]
    pub shelf_frame_style: String,
    #[serde(default = "default_image_fit")]
    pub shelf_image_fit: String,
    #[serde(default = "default_code_theme")]
    pub shelf_code_theme: String,
    #[serde(default = "default_glass_material")]
    pub glass_material: String,
    #[serde(default = "default_glass_tint")]
    pub glass_tint: String,
    #[serde(default = "default_glass_corner_radius")]
    pub glass_corner_radius: f32,
    #[serde(default)]
    pub has_seen_welcome: bool,
}

fn default_image_storage_gb() -> u64 {
    2
}
fn default_true() -> bool {
    true
}
fn default_card_scale() -> f32 {
    0.72
}
fn default_frame_style() -> String {
    "print".to_string()
}
fn default_image_fit() -> String {
    "crop".to_string()
}
fn default_code_theme() -> String {
    "muted".to_string()
}
fn default_glass_material() -> String {
    "clear".to_string()
}
fn default_glass_tint() -> String {
    "none".to_string()
}
fn default_glass_corner_radius() -> f32 {
    22.0
}

impl Default for AppSettings {
    fn default() -> Self {
        Self {
            launch_at_login: false,
            auto_paste: true,
            ocr_images: true,
            capture_paused: false,
            gestures_muted: false,
            image_storage_gb: default_image_storage_gb(),
            vault_expiry_hours: 12,
            ignored_apps: vec!["1Password.exe".into(), "Bitwarden.exe".into(), "KeePassXC.exe".into()],
            input_overlay: InputOverlaySettings::default(),
            hotkeys: HotkeySettings::default(),
            capture_preset: CapturePreset::Medium,
            record_system_audio: true,
            record_mic: true,
            record_mic_device: String::new(),
            capture_folder: String::new(),
            dictation_mic_device: String::new(),
            dictation_live_preview: true,
            eyes_enabled: true,
            eyes_size: 0.52,
            eyes_follows_pointer: true,
            eyes_sleep_enabled: true,
            shelf_card_scale: 0.72,
            shelf_frame_style: "print".to_string(),
            shelf_image_fit: "crop".to_string(),
            shelf_code_theme: "muted".to_string(),
            glass_material: "clear".to_string(),
            glass_tint: "none".to_string(),
            glass_corner_radius: 22.0,
            has_seen_welcome: false,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DictationPhase {
    Idle,
    DownloadingModel,
    Recording,
    Transcribing,
    Error,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DictationStatus {
    pub phase: DictationPhase,
    pub rms_level: f32,
    pub live_text: String,
    pub model_ready: bool,
    pub model_name: String,
    pub download_progress: Option<f32>,
    pub error: Option<String>,
}

impl Default for DictationStatus {
    fn default() -> Self {
        Self {
            phase: DictationPhase::Idle,
            rms_level: 0.0,
            live_text: String::new(),
            model_ready: false,
            model_name: "parakeet-tdt-0.6b-v3-int8".to_string(),
            download_progress: None,
            error: None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum RecordingPhase {
    Idle,
    Picking,
    Live,
    Paused,
    Finalizing,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RecordingStatus {
    pub phase: RecordingPhase,
    pub elapsed_secs: u64,
    pub output_height: u32,
    pub ffmpeg_available: bool,
    pub last_output_path: Option<String>,
    pub error: Option<String>,
}

impl Default for RecordingStatus {
    fn default() -> Self {
        Self {
            phase: RecordingPhase::Idle,
            elapsed_secs: 0,
            output_height: 1080,
            ffmpeg_available: false,
            last_output_path: None,
            error: None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CaptureRect {
    pub x: i32,
    pub y: i32,
    pub width: u32,
    pub height: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StorageUsage {
    pub total_bytes: u64,
    pub db_bytes: u64,
    pub blob_bytes: u64,
    pub capture_bytes: u64,
    pub clip_count: usize,
    pub secret_count: usize,
}
