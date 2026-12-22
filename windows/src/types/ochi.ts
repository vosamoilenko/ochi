export type ClipKind =
  | "text"
  | "link"
  | "color"
  | "gradient"
  | "code"
  | "image"
  | "file"
  | "secret";

export interface ClipRecord {
  id: string;
  kind: ClipKind;
  text: string;
  ocrText?: string | null;
  sourceApp?: string | null;
  blobPath?: string | null;
  imageWidth?: number | null;
  imageHeight?: number | null;
  language?: string | null;
  colorHex?: string | null;
  pinned: boolean;
  createdAt: number;
  updatedAt: number;
  expiresAt?: number | null;
  contentHash: string;
}

export type InputOverlayMode = "off" | "recording" | "always";
export type InputOverlayPosition =
  | "topLeft"
  | "topRight"
  | "bottomLeft"
  | "bottomCenter"
  | "bottomRight";

export interface InputOverlaySettings {
  mode: InputOverlayMode;
  showsKeys: boolean;
  showsClicks: boolean;
  position: InputOverlayPosition;
}

export type CapturePreset = "small" | "medium" | "large";

export interface HotkeySettings {
  toggleShelf: string;
  pastePlain: string;
  screenshot: string;
  recordRegion: string;
  copyTextOcr: string;
  repeatScreenshot: string;
  doubleCtrlDictate: boolean;
  doubleShiftDraw: boolean;
  doubleCtrlShiftRecord: boolean;
}

export interface AppSettings {
  launchAtLogin: boolean;
  autoPaste: boolean;
  ocrImages: boolean;
  capturePaused: boolean;
  gesturesMuted: boolean;
  retentionPerKind: number;
  vaultExpiryHours: number;
  ignoredApps: string[];
  inputOverlay: InputOverlaySettings;
  hotkeys: HotkeySettings;
  capturePreset: CapturePreset;
  recordSystemAudio: boolean;
  recordMic: boolean;
  recordMicDevice: string;
  captureFolder: string;
  dictationMicDevice: string;
  dictationLivePreview: boolean;
  eyesEnabled: boolean;
  eyesSize: number;
  eyesFollowsPointer: boolean;
  eyesSleepEnabled: boolean;
  shelfCardScale: number;
  shelfFrameStyle: "none" | "even" | "print";
  shelfImageFit: "crop" | "fit" | "aspect";
  shelfCodeTheme: "muted" | "vivid" | "mono";
  glassMaterial: "clear" | "regular" | "off";
  glassTint: "none" | "white" | "amber";
  glassCornerRadius: number;
  hasSeenWelcome?: boolean;
}

export type EyeMood = "neutral" | "focused" | "recording" | "transcribing" | "sleepy" | "happy";

export interface EyesRenderState {
  visible: boolean;
  gazeX: number;
  gazeY: number;
  blink: number;
  mood: EyeMood;
  sleeping: boolean;
  headYaw: number;
}

export interface KeyBadge {
  id: number;
  label: string;
  count: number;
  createdAt: number;
  expiresAt: number;
}

export interface ClickRipple {
  id: number;
  x: number;
  y: number;
  button: "left" | "right" | "middle";
  createdAt: number;
  expiresAt: number;
}

export interface InputOverlaySnapshot {
  active: boolean;
  badges: KeyBadge[];
  ripples: ClickRipple[];
}

export type DictationPhase = "idle" | "downloadingModel" | "recording" | "transcribing" | "error";

export interface DictationStatus {
  phase: DictationPhase;
  rmsLevel: number;
  liveText: string;
  modelReady: boolean;
  modelName: string;
  downloadProgress?: number | null;
  error?: string | null;
}

export type RecordingPhase = "idle" | "picking" | "live" | "paused" | "finalizing";

export interface RecordingStatus {
  phase: RecordingPhase;
  elapsedSecs: number;
  outputHeight: number;
  ffmpegAvailable: boolean;
  lastOutputPath?: string | null;
  error?: string | null;
}

export interface CaptureRect {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface StorageUsage {
  totalBytes: number;
  dbBytes: number;
  blobBytes: number;
  captureBytes: number;
  clipCount: number;
  secretCount: number;
}

export type PickerIntent = "screenshot" | "ocr" | "record";
