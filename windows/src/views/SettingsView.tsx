import { useEffect, useState } from "react";
import { Camera, Command, Contrast, Download, Mic, RefreshCw, Settings as SettingsIcon } from "lucide-react";
import {
  downloadDictationModel,
  eraseVault,
  getDictationStatus,
  getHookStatus,
  getRecordingStatus,
  getSettings,
  getStorageUsage,
  listAudioInputDevices,
  saveSettings,
  wipeStorage,
} from "../lib/tauri";
import { formatBytes } from "../lib/format";
import type {
  AppSettings,
  CapturePreset,
  DictationStatus,
  InputOverlayMode,
  InputOverlayPosition,
  RecordingStatus,
  StorageUsage,
} from "../types/ochi";

type TabId = "general" | "appearance" | "shortcuts" | "capture" | "dictation";
type AppearanceSurface = "eyes" | "shelf" | "glass";
type AppearancePresetId = "original" | "quiet" | "sunset";

const APPEARANCE_SURFACES: { id: AppearanceSurface; label: string; hint: string }[] = [
  {
    id: "eyes",
    label: "Eyes Island",
    hint: "Move your pointer across the preview to test gaze tracking.",
  },
  {
    id: "shelf",
    label: "Shelf & Cards",
    hint: "Compare photo, code, note and file samples in the preview.",
  },
  {
    id: "glass",
    label: "Shell Glass",
    hint: "Changes the translucency and corner radius behind the clipboard shelf.",
  },
];

const APPEARANCE_PRESETS: Record<
  AppearancePresetId,
  Partial<
    Pick<
      AppSettings,
      | "eyesEnabled"
      | "eyesSize"
      | "eyesFollowsPointer"
      | "eyesSleepEnabled"
      | "shelfCardScale"
      | "shelfFrameStyle"
      | "shelfImageFit"
      | "shelfCodeTheme"
      | "glassMaterial"
      | "glassTint"
      | "glassCornerRadius"
    >
  >
> = {
  original: {},
  quiet: {
    eyesSize: 0.34,
    eyesFollowsPointer: false,
    shelfCardScale: 0.6,
    shelfFrameStyle: "none",
    glassMaterial: "regular",
    glassTint: "none",
  },
  sunset: {
    eyesSize: 0.72,
    shelfCardScale: 0.88,
    shelfCodeTheme: "vivid",
    glassMaterial: "clear",
    glassTint: "amber",
  },
};

const TABS: { id: TabId; label: string; icon: typeof SettingsIcon }[] = [
  { id: "general", label: "General", icon: SettingsIcon },
  { id: "appearance", label: "Appearance", icon: Contrast },
  { id: "shortcuts", label: "Shortcuts", icon: Command },
  { id: "capture", label: "Capture", icon: Camera },
  { id: "dictation", label: "Dictation", icon: Mic },
];

const FALLBACK_SETTINGS: AppSettings = {
  launchAtLogin: false,
  autoPaste: true,
  ocrImages: true,
  capturePaused: false,
  gesturesMuted: false,
  retentionPerKind: 120,
  vaultExpiryHours: 12,
  ignoredApps: ["1Password.exe", "Bitwarden.exe", "KeePassXC.exe"],
  inputOverlay: {
    mode: "off",
    showsKeys: true,
    showsClicks: true,
    position: "bottomCenter",
  },
  hotkeys: {
    toggleShelf: "Alt+Shift+K",
    pastePlain: "Alt+Shift+V",
    screenshot: "Ctrl+Alt+Shift+4",
    recordRegion: "Ctrl+Alt+Shift+5",
    copyTextOcr: "Ctrl+Alt+Shift+7",
    repeatScreenshot: "Ctrl+Alt+Shift+8",
    doubleCtrlDictate: true,
    doubleShiftDraw: true,
    doubleCtrlShiftRecord: true,
  },
  capturePreset: "medium",
  recordSystemAudio: true,
  recordMic: true,
  recordMicDevice: "",
  captureFolder: "",
  dictationMicDevice: "",
  dictationLivePreview: true,
  eyesEnabled: true,
  eyesSize: 0.52,
  eyesFollowsPointer: true,
  eyesSleepEnabled: true,
  shelfCardScale: 0.72,
  shelfFrameStyle: "print",
  shelfImageFit: "crop",
  shelfCodeTheme: "muted",
  glassMaterial: "clear",
  glassTint: "none",
  glassCornerRadius: 22,
};

function appearancePresetValues(preset: AppearancePresetId) {
  return {
    eyesEnabled: FALLBACK_SETTINGS.eyesEnabled,
    eyesSize: FALLBACK_SETTINGS.eyesSize,
    eyesFollowsPointer: FALLBACK_SETTINGS.eyesFollowsPointer,
    eyesSleepEnabled: FALLBACK_SETTINGS.eyesSleepEnabled,
    shelfCardScale: FALLBACK_SETTINGS.shelfCardScale,
    shelfFrameStyle: FALLBACK_SETTINGS.shelfFrameStyle,
    shelfImageFit: FALLBACK_SETTINGS.shelfImageFit,
    shelfCodeTheme: FALLBACK_SETTINGS.shelfCodeTheme,
    glassMaterial: FALLBACK_SETTINGS.glassMaterial,
    glassTint: FALLBACK_SETTINGS.glassTint,
    glassCornerRadius: FALLBACK_SETTINGS.glassCornerRadius,
    ...APPEARANCE_PRESETS[preset],
  };
}

function detectAppearancePreset(settings: AppSettings): AppearancePresetId | "custom" {
  for (const id of ["original", "quiet", "sunset"] as const) {
    const target = appearancePresetValues(id);
    const matches =
      settings.eyesEnabled === target.eyesEnabled &&
      Math.abs(settings.eyesSize - target.eyesSize) < 0.005 &&
      settings.eyesFollowsPointer === target.eyesFollowsPointer &&
      settings.eyesSleepEnabled === target.eyesSleepEnabled &&
      Math.abs(settings.shelfCardScale - target.shelfCardScale) < 0.005 &&
      settings.shelfFrameStyle === target.shelfFrameStyle &&
      settings.shelfImageFit === target.shelfImageFit &&
      settings.shelfCodeTheme === target.shelfCodeTheme &&
      settings.glassMaterial === target.glassMaterial &&
      settings.glassTint === target.glassTint &&
      Math.abs((settings.glassCornerRadius ?? 22) - target.glassCornerRadius) < 0.5;
    if (matches) return id;
  }
  return "custom";
}

export function SettingsView({ initialTab = "general" }: { initialTab?: string }) {
  const [tab, setTab] = useState<TabId>(
    TABS.some((t) => t.id === initialTab) ? (initialTab as TabId) : "general",
  );
  const [appearanceSurface, setAppearanceSurface] = useState<AppearanceSurface>("eyes");
  const [gaze, setGaze] = useState<{ x: number; y: number }>({ x: 0, y: 0 });
  const [settings, setSettings] = useState<AppSettings>(FALLBACK_SETTINGS);
  const [usage, setUsage] = useState<StorageUsage | null>(null);
  const [mics, setMics] = useState<string[]>([]);
  const [dictation, setDictation] = useState<DictationStatus | null>(null);
  const [recording, setRecording] = useState<RecordingStatus | null>(null);
  const [hookStatus, setHookStatus] = useState<{
    active: boolean;
    hotkeysRegistered: number;
    conflict: string | null;
  } | null>(null);

  const refresh = async () => {
    try {
      const [s, u, d, r, devices, hooks] = await Promise.all([
        getSettings(),
        getStorageUsage(),
        getDictationStatus(),
        getRecordingStatus(),
        listAudioInputDevices(),
        getHookStatus(),
      ]);
      setSettings(s);
      setUsage(u);
      setDictation(d);
      setRecording(r);
      setMics(devices);
      setHookStatus(hooks);
    } catch {
      // Running in plain browser preview
    }
  };

  useEffect(() => {
    void refresh();
  }, []);

  const patch = async (updater: (prev: AppSettings) => AppSettings) => {
    const next = updater(settings);
    setSettings(next);
    try {
      const saved = await saveSettings(next);
      setSettings(saved);
    } catch {
      // Browser preview
    }
  };

  return (
    <div
      style={{
        display: "flex",
        width: "100%",
        height: "100%",
        background: "var(--slate-sink)",
        color: "var(--bone-white)",
      }}
    >
      {/* Sidebar */}
      <aside
        style={{
          width: 196,
          padding: 16,
          borderRight: "1px solid var(--hairline)",
          display: "flex",
          flexDirection: "column",
          gap: 4,
          background: "rgba(255,255,255,0.02)",
        }}
      >
        <div style={{ display: "flex", alignItems: "center", gap: 10, padding: "4px 8px 14px" }}>
          <div
            style={{
              width: 28,
              height: 20,
              borderRadius: 6,
              background: "#000",
              border: "1px solid var(--hairline-hover)",
              display: "flex",
              alignItems: "center",
              justifyContent: "center",
              gap: 4,
            }}
          >
            <span style={{ width: 5, height: 6, borderRadius: 2, background: "#fff" }} />
            <span style={{ width: 6, height: 6, borderRadius: 2, background: "#fff" }} />
          </div>
          <div>
            <div style={{ fontSize: 14, fontWeight: 600 }}>Ochi</div>
            <div style={{ fontSize: 11, color: "var(--fog-low)" }}>Windows Edition</div>
          </div>
        </div>

        {TABS.map(({ id, label, icon: Icon }) => {
          const active = tab === id;
          return (
            <button
              key={id}
              onClick={() => setTab(id)}
              style={{
                display: "flex",
                alignItems: "center",
                gap: 9,
                padding: "8px 10px",
                borderRadius: 8,
                border: "none",
                background: active ? "rgba(255,255,255,0.11)" : "transparent",
                color: active ? "var(--bone-white)" : "var(--ash-mid)",
                fontSize: 13,
                fontWeight: active ? 600 : 500,
                cursor: "pointer",
                textAlign: "left",
              }}
            >
              <Icon size={15} />
              {label}
            </button>
          );
        })}
      </aside>

      {/* Main settings scroll area */}
      <main
        style={{
          flex: 1,
          overflowY: "auto",
          padding: "24px 28px",
          display: "flex",
          flexDirection: "column",
          gap: 24,
        }}
      >
        {tab === "general" && (
          <>
            <Section title="Behavior">
              <ToggleRow
                label="Always-on top-edge eyes"
                detail="Draws Ochi's eyes island at the top center of your primary display."
                checked={settings.eyesEnabled}
                onChange={(v) => void patch((s) => ({ ...s, eyesEnabled: v }))}
              />
              <Divider />
              <ToggleRow
                label="Open at Windows startup"
                detail="Registers Ochi in HKCU Run so it starts automatically when you sign in."
                checked={settings.launchAtLogin}
                onChange={(v) => void patch((s) => ({ ...s, launchAtLogin: v }))}
              />
              <Divider />
              <ToggleRow
                label="Paste into the app you were in"
                detail="Off copies picked clips to the clipboard without sending Ctrl+V."
                checked={settings.autoPaste}
                onChange={(v) => void patch((s) => ({ ...s, autoPaste: v }))}
              />
              <Divider />
              <ToggleRow
                label="Read text in images (Windows OCR)"
                detail="Runs Windows.Media.Ocr locally on copied screenshots for plain paste and search."
                checked={settings.ocrImages}
                onChange={(v) => void patch((s) => ({ ...s, ocrImages: v }))}
              />
              <Divider />
              <ToggleRow
                label="Pause clipboard capture"
                detail="Temporarily skips recording new clipboard entries."
                checked={settings.capturePaused}
                onChange={(v) => void patch((s) => ({ ...s, capturePaused: v }))}
              />
            </Section>

            <Section title="Input Overlay">
              <Row
                label="Show on screen"
                detail="Displays live click ripples and key presses during demos or recordings."
              >
                <Segmented<InputOverlayMode>
                  value={settings.inputOverlay.mode}
                  options={[
                    { value: "off", label: "Off" },
                    { value: "recording", label: "Recording" },
                    { value: "always", label: "Always" },
                  ]}
                  onChange={(mode) =>
                    void patch((s) => ({ ...s, inputOverlay: { ...s.inputOverlay, mode } }))
                  }
                />
              </Row>
              {settings.inputOverlay.mode !== "off" && (
                <>
                  <Divider />
                  <ToggleRow
                    label="Keyboard presses"
                    detail="Shows shortcuts and double-tap gestures like Ctrl×2."
                    checked={settings.inputOverlay.showsKeys}
                    onChange={(showsKeys) =>
                      void patch((s) => ({ ...s, inputOverlay: { ...s.inputOverlay, showsKeys } }))
                    }
                  />
                  <Divider />
                  <ToggleRow
                    label="Mouse click ripples"
                    detail="Highlights left, right, and middle clicks with animated rings."
                    checked={settings.inputOverlay.showsClicks}
                    onChange={(showsClicks) =>
                      void patch((s) => ({
                        ...s,
                        inputOverlay: { ...s.inputOverlay, showsClicks },
                      }))
                    }
                  />
                  <Divider />
                  <Row label="Key HUD position" detail="Anchor corner on the primary monitor.">
                    <select
                      value={settings.inputOverlay.position}
                      onChange={(e) =>
                        void patch((s) => ({
                          ...s,
                          inputOverlay: {
                            ...s.inputOverlay,
                            position: e.target.value as InputOverlayPosition,
                          },
                        }))
                      }
                      style={{
                        background: "var(--graphite-rise)",
                        border: "1px solid var(--hairline-hover)",
                        borderRadius: 8,
                        padding: "5px 10px",
                        fontSize: 12,
                      }}
                    >
                      <option value="topLeft">Top Left</option>
                      <option value="topRight">Top Right</option>
                      <option value="bottomLeft">Bottom Left</option>
                      <option value="bottomCenter">Bottom Center</option>
                      <option value="bottomRight">Bottom Right</option>
                    </select>
                  </Row>
                </>
              )}
            </Section>

            <Section title="Storage & Secrets">
              <Row
                label="Local clipboard database"
                detail={
                  usage
                    ? `${usage.clipCount} clips · ${formatBytes(usage.totalBytes)} (${usage.secretCount} vaulted secrets)`
                    : "Stored locally in %LOCALAPPDATA%\\Ochi"
                }
              >
                <div style={{ display: "flex", gap: 8 }}>
                  <button
                    className="ochi-chip"
                    onClick={() => void eraseVault().then(refresh)}
                  >
                    Erase Vault
                  </button>
                  <button
                    className="ochi-chip destructive"
                    onClick={() => void wipeStorage().then(refresh)}
                  >
                    Wipe All
                  </button>
                </div>
              </Row>
            </Section>
          </>
        )}

        {tab === "appearance" && (
          <div style={{ display: "flex", flexDirection: "column", gap: 16 }}>
            {/* Focus Header + Scene Presets */}
            <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 12 }}>
              <h2 style={{ margin: 0, fontSize: 18, fontWeight: 600, letterSpacing: "-0.02em" }}>
                Appearance
              </h2>
              <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
                <span style={{ fontSize: 12, color: "var(--fog-low)" }}>Scene</span>
                <select
                  aria-label="Appearance scene preset"
                  value={detectAppearancePreset(settings)}
                  onChange={(e) => {
                    const id = e.target.value as AppearancePresetId | "custom";
                    if (id !== "custom") {
                      void patch((s) => ({ ...s, ...appearancePresetValues(id) }));
                    }
                  }}
                  style={{
                    background: "var(--graphite-rise)",
                    border: "1px solid var(--hairline-hover)",
                    borderRadius: 8,
                    padding: "4px 10px",
                    fontSize: 12,
                    color: "var(--bone-white)",
                  }}
                >
                  <option value="original">Original</option>
                  <option value="quiet">Quiet</option>
                  <option value="sunset">Sunset</option>
                  <option value="custom" disabled>
                    Custom
                  </option>
                </select>
                <button
                  className="ochi-chip"
                  onClick={() => void patch((s) => ({ ...s, ...appearancePresetValues("original") }))}
                >
                  Reset
                </button>
              </div>
            </div>

            {/* Pinned Live Preview Stage */}
            <div
              onPointerMove={(e) => {
                if (!settings.eyesFollowsPointer) return;
                const rect = e.currentTarget.getBoundingClientRect();
                const nx = ((e.clientX - rect.left) / Math.max(1, rect.width) - 0.5) * 7;
                const ny = ((e.clientY - rect.top) / Math.max(1, rect.height) - 0.5) * 4;
                setGaze({ x: nx, y: ny });
              }}
              onPointerLeave={() => setGaze({ x: 0, y: 0 })}
              style={{
                position: "relative",
                height: 176,
                borderRadius: 12,
                overflow: "hidden",
                border: "1px solid var(--hairline-hover)",
                background:
                  "radial-gradient(ellipse at 85% 120%, rgba(253,220,162,0.7), transparent 48%), radial-gradient(ellipse at 14% 92%, rgba(214,118,90,0.65), transparent 55%), linear-gradient(133deg, #372d64, #986495 52%, #ffa378)",
                display: "flex",
                flexDirection: "column",
                alignItems: "center",
                justifyContent: "space-between",
                paddingBottom: 14,
              }}
            >
              {/* Top-center Windows Eyes Island */}
              <button
                type="button"
                aria-label="Preview Eyes Island"
                onClick={() => setAppearanceSurface("eyes")}
                style={{
                  background: "#000",
                  borderRadius: "0 0 12px 12px",
                  border:
                    appearanceSurface === "eyes"
                      ? "1.5px solid #E0A32E"
                      : "1px solid rgba(255,255,255,0.16)",
                  borderTop: "none",
                  height: 28,
                  minWidth: 88,
                  padding: "0 16px",
                  display: "flex",
                  alignItems: "center",
                  justifyContent: "center",
                  gap: 6,
                  cursor: "pointer",
                }}
              >
                {settings.eyesEnabled ? (
                  <>
                    {[0, 1].map((idx) => {
                      const h = Math.max(6, Math.round(settings.eyesSize * 20));
                      const w = Math.max(4, Math.round(h * 0.54));
                      return (
                        <span
                          key={idx}
                          style={{
                            width: w,
                            height: h,
                            borderRadius: 99,
                            background: "#fff",
                            transform: settings.eyesFollowsPointer
                              ? `translate(${gaze.x.toFixed(1)}px, ${gaze.y.toFixed(1)}px)`
                              : "none",
                            transition: "transform 110ms ease-out",
                          }}
                        />
                      );
                    })}
                  </>
                ) : (
                  <span style={{ fontSize: 10, color: "rgba(255,255,255,0.35)" }}>Eyes off</span>
                )}
              </button>

              {/* Glass Shelf + 4 Sample Cards */}
              {(() => {
                const w = Math.max(54, Math.round(settings.shelfCardScale * 88));
                const h = Math.round(w * 0.74);
                const radius = Math.round((settings.glassCornerRadius ?? 22) * 0.65);
                const tint =
                  settings.glassMaterial === "off"
                    ? "transparent"
                    : settings.glassTint === "amber"
                      ? "rgba(224,163,46,0.28)"
                      : settings.glassTint === "white"
                        ? "rgba(255,255,255,0.2)"
                        : "transparent";
                const glassBg =
                  settings.glassMaterial === "off"
                    ? "rgba(20,20,24,0.96)"
                    : `linear-gradient(${tint}, ${tint}), ${
                        settings.glassMaterial === "regular"
                          ? "rgba(21,21,28,0.82)"
                          : "rgba(18,18,28,0.46)"
                      }`;
                const frameBorder =
                  settings.shelfFrameStyle === "none" ? "none" : "2.5px solid #faf8f3";
                const frameBottom =
                  settings.shelfFrameStyle === "print"
                    ? "8px solid #faf8f3"
                    : settings.shelfFrameStyle === "even"
                      ? "2.5px solid #faf8f3"
                      : "none";
                const codeColor =
                  settings.shelfCodeTheme === "vivid"
                    ? "#ff97de"
                    : settings.shelfCodeTheme === "mono"
                      ? "#ffffff"
                      : "#a6bad1";
                return (
                  <div
                    role="button"
                    tabIndex={0}
                    aria-label="Preview Shell Glass"
                    onClick={() => setAppearanceSurface("glass")}
                    onKeyDown={(e) => {
                      if (e.key === "Enter" || e.key === " ") setAppearanceSurface("glass");
                    }}
                    style={{
                      display: "flex",
                      alignItems: "center",
                      gap: 8,
                      padding: "9px 12px",
                      borderRadius: radius,
                      background: glassBg,
                      backdropFilter:
                        settings.glassMaterial === "off"
                          ? "none"
                          : settings.glassMaterial === "regular"
                            ? "blur(20px)"
                            : "blur(8px)",
                      border:
                        appearanceSurface === "glass"
                          ? "1.5px solid #E0A32E"
                          : "1px solid rgba(255,255,255,0.28)",
                      boxShadow: "0 10px 24px rgba(0,0,0,0.3)",
                      cursor: "pointer",
                    }}
                  >
                    {(
                      [
                        {
                          key: "photo",
                          width: settings.shelfImageFit === "aspect" ? Math.round(w * 1.14) : w,
                          style: {
                            background:
                              "radial-gradient(circle at 68% 32%,#ffeda1 0 8%,transparent 9%),linear-gradient(150deg,transparent 51%,#245663 52% 64%,#123444 65%),linear-gradient(30deg,#438b8e 43%,transparent 44%),linear-gradient(#76bad7,#ffeeaf)",
                            backgroundSize: settings.shelfImageFit === "fit" ? "100% 68%" : "cover",
                            backgroundRepeat: "no-repeat",
                            backgroundPosition: "center",
                            backgroundColor: "#202024",
                          },
                          content: null,
                        },
                        {
                          key: "code",
                          width: w,
                          style: {
                            background: "#1c1d26",
                            fontFamily: "var(--font-mono)",
                            fontSize: 9,
                            lineHeight: 1.45,
                            color: codeColor,
                            padding: 5,
                            textAlign: "left" as const,
                          },
                          content: (
                            <>
                              let sky
                              <br />= .dawn
                            </>
                          ),
                        },
                        {
                          key: "note",
                          width: w,
                          style: {
                            background: "#fff1cf",
                            color: "#43382f",
                            fontSize: 9,
                            lineHeight: 1.35,
                            padding: 5,
                            textAlign: "left" as const,
                            fontWeight: 600,
                          },
                          content: (
                            <>
                              Field notes
                              <br />
                              <span style={{ fontWeight: 400, opacity: 0.75 }}>8:30 AM</span>
                            </>
                          ),
                        },
                        {
                          key: "file",
                          width: w,
                          style: {
                            background: "linear-gradient(125deg,#2e609a,#153463)",
                            color: "#fff",
                            fontSize: 10,
                            fontWeight: 700,
                            display: "grid",
                            placeItems: "center",
                          },
                          content: "PDF",
                        },
                      ] as const
                    ).map((tile) => (
                      <button
                        key={tile.key}
                        type="button"
                        aria-label={`Preview ${tile.key} card`}
                        onClick={(e) => {
                          e.stopPropagation();
                          setAppearanceSurface("shelf");
                        }}
                        style={{
                          width: tile.width,
                          height: h,
                          borderRadius: 6,
                          overflow: "hidden",
                          border: frameBorder,
                          borderBottom: frameBottom,
                          outline:
                            appearanceSurface === "shelf"
                              ? "1.5px solid rgba(224,163,46,0.85)"
                              : "none",
                          cursor: "pointer",
                          ...tile.style,
                        }}
                      >
                        {tile.content}
                      </button>
                    ))}
                  </div>
                );
              })()}
            </div>

            {/* Surface Switcher */}
            <div style={{ display: "flex", justifyContent: "center" }}>
              <Segmented<AppearanceSurface>
                value={appearanceSurface}
                options={APPEARANCE_SURFACES.map((s) => ({ value: s.id, label: s.label }))}
                onChange={setAppearanceSurface}
              />
            </div>

            {/* Focused Controls for Selected Surface */}
            {appearanceSurface === "eyes" && (
              <Section title="Eyes Island">
                <ToggleRow
                  label="Show eyes island"
                  detail="Draws Ochi's animated face at the top center of your display."
                  checked={settings.eyesEnabled}
                  onChange={(v) => void patch((s) => ({ ...s, eyesEnabled: v }))}
                />
                <Divider />
                <Row
                  label={`Eye size (${Math.round(settings.eyesSize * 100)}%)`}
                  detail="Height of the eyes inside the top-center island."
                >
                  <input
                    type="range"
                    min={0.2}
                    max={0.9}
                    step={0.02}
                    disabled={!settings.eyesEnabled}
                    value={settings.eyesSize}
                    onChange={(e) =>
                      void patch((s) => ({ ...s, eyesSize: Number(e.target.value) }))
                    }
                    style={{ width: 150, accentColor: "#E0A32E" }}
                  />
                </Row>
                <Divider />
                <ToggleRow
                  label="Follow pointer"
                  detail="Eyes track the cursor across your display."
                  checked={settings.eyesFollowsPointer}
                  onChange={(v) => void patch((s) => ({ ...s, eyesFollowsPointer: v }))}
                />
                <Divider />
                <ToggleRow
                  label="Sleep when idle"
                  detail="Closes and dims the eyes when the PC sits quiet."
                  checked={settings.eyesSleepEnabled}
                  onChange={(v) => void patch((s) => ({ ...s, eyesSleepEnabled: v }))}
                />
              </Section>
            )}

            {appearanceSurface === "shelf" && (
              <Section title="Shelf & Cards">
                <Row
                  label={`Card size (${Math.round(settings.shelfCardScale * 100)}%)`}
                  detail="Scales clipboard cards and shelf width."
                >
                  <input
                    type="range"
                    min={0.5}
                    max={1.0}
                    step={0.02}
                    value={settings.shelfCardScale}
                    onChange={(e) =>
                      void patch((s) => ({ ...s, shelfCardScale: Number(e.target.value) }))
                    }
                    style={{ width: 150, accentColor: "#E0A32E" }}
                  />
                </Row>
                <Divider />
                <Row
                  label="Frame style"
                  detail="Print places a bright mat under each card."
                >
                  <Segmented<"none" | "even" | "print">
                    value={settings.shelfFrameStyle}
                    options={[
                      { value: "none", label: "None" },
                      { value: "even", label: "Even" },
                      { value: "print", label: "Print" },
                    ]}
                    onChange={(shelfFrameStyle) => void patch((s) => ({ ...s, shelfFrameStyle }))}
                  />
                </Row>
                <Divider />
                <Row label="Image fit" detail="How screenshots and copied images fill their card.">
                  <Segmented<"crop" | "fit" | "aspect">
                    value={settings.shelfImageFit}
                    options={[
                      { value: "crop", label: "Crop" },
                      { value: "fit", label: "Fit" },
                      { value: "aspect", label: "Aspect" },
                    ]}
                    onChange={(shelfImageFit) => void patch((s) => ({ ...s, shelfImageFit }))}
                  />
                </Row>
                <Divider />
                <Row label="Code theme" detail="Syntax highlight palette for detected code clips.">
                  <Segmented<"muted" | "vivid" | "mono">
                    value={settings.shelfCodeTheme}
                    options={[
                      { value: "muted", label: "Muted" },
                      { value: "vivid", label: "Vivid" },
                      { value: "mono", label: "Mono" },
                    ]}
                    onChange={(shelfCodeTheme) => void patch((s) => ({ ...s, shelfCodeTheme }))}
                  />
                </Row>
              </Section>
            )}

            {appearanceSurface === "glass" && (
              <Section title="Shell Glass">
                <Row label="Material" detail="Surface translucency behind the clipboard shelf.">
                  <Segmented<"clear" | "regular" | "off">
                    value={settings.glassMaterial}
                    options={[
                      { value: "clear", label: "Clear" },
                      { value: "regular", label: "Regular" },
                      { value: "off", label: "Off" },
                    ]}
                    onChange={(glassMaterial) => void patch((s) => ({ ...s, glassMaterial }))}
                  />
                </Row>
                <Divider />
                <Row label="Tint" detail="Subtle color wash applied over the glass material.">
                  <Segmented<"none" | "white" | "amber">
                    value={settings.glassTint}
                    options={[
                      { value: "none", label: "None" },
                      { value: "white", label: "White" },
                      { value: "amber", label: "Amber" },
                    ]}
                    onChange={(glassTint) => void patch((s) => ({ ...s, glassTint }))}
                  />
                </Row>
                <Divider />
                <details style={{ padding: "4px 0" }}>
                  <summary
                    style={{
                      cursor: "pointer",
                      fontSize: 12.5,
                      color: "var(--ash-mid)",
                      fontWeight: 500,
                      userSelect: "none",
                    }}
                  >
                    Fine controls
                  </summary>
                  <div style={{ marginTop: 8 }}>
                    <Row
                      label={`Corner radius (${Math.round(settings.glassCornerRadius ?? 22)} px)`}
                      detail="Roundness of the expanded clipboard shelf."
                    >
                      <input
                        type="range"
                        min={0}
                        max={40}
                        step={1}
                        value={settings.glassCornerRadius ?? 22}
                        onChange={(e) =>
                          void patch((s) => ({
                            ...s,
                            glassCornerRadius: Number(e.target.value),
                          }))
                        }
                        style={{ width: 150, accentColor: "#E0A32E" }}
                      />
                    </Row>
                  </div>
                </details>
              </Section>
            )}

            <div style={{ fontSize: 11.5, color: "var(--fog-low)", paddingLeft: 12 }}>
              {APPEARANCE_SURFACES.find((s) => s.id === appearanceSurface)?.hint}
            </div>
          </div>
        )}

        {tab === "shortcuts" && (
          <>
            {hookStatus && (!hookStatus.active || hookStatus.conflict) && (
              <Section title="Shortcut Status">
                <Row
                  label={hookStatus.conflict ? "Hotkey conflict detected" : "Global input hook inactive"}
                  detail={
                    hookStatus.conflict ??
                    "Windows low-level keyboard hook is not active; double-tap gestures are paused."
                  }
                >
                  <button className="ochi-chip" onClick={() => void refresh()}>
                    <RefreshCw size={12} /> Recheck
                  </button>
                </Row>
              </Section>
            )}

            <Section title="Clipboard & Capture Hotkeys">
              <ShortcutDisplayRow
                label="Open or close clipboard shelf"
                detail="Also opens when hovering the top-center Ochi eyes island."
                keys={settings.hotkeys.toggleShelf}
              />
              <Divider />
              <ShortcutDisplayRow
                label="Paste newest clip as plain text"
                detail="Pastes OCR text for screenshots, paths for files, or URLs for links."
                keys={settings.hotkeys.pastePlain}
              />
              <Divider />
              <ShortcutDisplayRow
                label="Screenshot region or full display"
                detail="Drag a box or single-click for the entire screen."
                keys={settings.hotkeys.screenshot}
              />
              <Divider />
              <ShortcutDisplayRow
                label="Record screen region or stop"
                detail="Captures video with Windows loopback audio and microphone."
                keys={settings.hotkeys.recordRegion}
              />
              <Divider />
              <ShortcutDisplayRow
                label="Copy text from screen (OCR)"
                detail="Recognizes text locally via Windows.Media.Ocr."
                keys={settings.hotkeys.copyTextOcr}
              />
              <Divider />
              <ShortcutDisplayRow
                label="Repeat last screenshot region"
                detail="Captures the exact same rectangle again."
                keys={settings.hotkeys.repeatScreenshot}
              />
            </Section>

            <Section title="Modifier Double-Tap Gestures">
              <ToggleRow
                label="Double-tap Ctrl to dictate"
                detail="Tap Ctrl twice to start or stop on-device voice dictation and paste."
                checked={settings.hotkeys.doubleCtrlDictate}
                onChange={(v) =>
                  void patch((s) => ({ ...s, hotkeys: { ...s.hotkeys, doubleCtrlDictate: v } }))
                }
              />
              <Divider />
              <ToggleRow
                label="Double-tap Shift to draw on screen"
                detail="Tap Shift twice to annotate over any window; press Esc to close."
                checked={settings.hotkeys.doubleShiftDraw}
                onChange={(v) =>
                  void patch((s) => ({ ...s, hotkeys: { ...s.hotkeys, doubleShiftDraw: v } }))
                }
              />
              <Divider />
              <ToggleRow
                label="Double-tap Ctrl+Shift to record video"
                detail="Tap Ctrl+Shift twice to pick a recording area or stop an active recording."
                checked={settings.hotkeys.doubleCtrlShiftRecord}
                onChange={(v) =>
                  void patch((s) => ({
                    ...s,
                    hotkeys: { ...s.hotkeys, doubleCtrlShiftRecord: v },
                  }))
                }
              />
            </Section>
          </>
        )}

        {tab === "capture" && (
          <>
            <Section title="Recording Audio">
              <ToggleRow
                label="Record Windows system audio (WASAPI loopback)"
                detail="Captures desktop and game audio alongside your screen recording."
                checked={settings.recordSystemAudio}
                onChange={(v) => void patch((s) => ({ ...s, recordSystemAudio: v }))}
              />
              <Divider />
              <ToggleRow
                label="Record microphone"
                detail="Mixes your microphone into the saved MP4 recording."
                checked={settings.recordMic}
                onChange={(v) => void patch((s) => ({ ...s, recordMic: v }))}
              />
              {settings.recordMic && (
                <>
                  <Divider />
                  <Row label="Microphone device" detail="Input device for screen recordings.">
                    <select
                      value={settings.recordMicDevice}
                      onChange={(e) =>
                        void patch((s) => ({ ...s, recordMicDevice: e.target.value }))
                      }
                      style={{
                        background: "var(--graphite-rise)",
                        border: "1px solid var(--hairline-hover)",
                        borderRadius: 8,
                        padding: "5px 10px",
                        fontSize: 12,
                        maxWidth: 220,
                      }}
                    >
                      <option value="">System default</option>
                      {mics.map((m) => (
                        <option key={m} value={m}>
                          {m}
                        </option>
                      ))}
                    </select>
                  </Row>
                </>
              )}
            </Section>

            <Section title="Output & Shrinking">
              <Row
                label="Output size preset"
                detail="Controls max resolution and framerate for screen recordings and shrinking."
              >
                <Segmented<CapturePreset>
                  value={settings.capturePreset}
                  options={[
                    { value: "small", label: "Small (1280p)" },
                    { value: "medium", label: "Medium (1920p)" },
                    { value: "large", label: "Large (2560p)" },
                  ]}
                  onChange={(capturePreset) => void patch((s) => ({ ...s, capturePreset }))}
                />
              </Row>
              <Divider />
              <Row
                label="FFmpeg encoder status"
                detail={
                  recording?.ffmpegAvailable
                    ? "FFmpeg detected — MP4 screen recording and video shrinking are ready."
                    : "Install FFmpeg (winget install Gyan.FFmpeg) to enable MP4 recording and video shrinking. Screenshots and image shrinking work natively."
                }
              >
                <span
                  style={{
                    fontSize: 12,
                    fontWeight: 600,
                    color: recording?.ffmpegAvailable ? "var(--success)" : "var(--warning)",
                  }}
                >
                  {recording?.ffmpegAvailable ? "Ready" : "Missing"}
                </span>
              </Row>
            </Section>
          </>
        )}

        {tab === "dictation" && (
          <Section title="On-Device Voice Dictation">
            <Row
              label="Microphone device"
              detail="Used when double-tapping Ctrl to dictate into the active app."
            >
              <select
                value={settings.dictationMicDevice}
                onChange={(e) =>
                  void patch((s) => ({ ...s, dictationMicDevice: e.target.value }))
                }
                style={{
                  background: "var(--graphite-rise)",
                  border: "1px solid var(--hairline-hover)",
                  borderRadius: 8,
                  padding: "5px 10px",
                  fontSize: 12,
                  maxWidth: 220,
                }}
              >
                <option value="">System default</option>
                {mics.map((m) => (
                  <option key={m} value={m}>
                    {m}
                  </option>
                ))}
              </select>
            </Row>
            <Divider />
            <ToggleRow
              label="Show live dictation pill"
              detail="Displays the animated voice trace at the top edge while recording."
              checked={settings.dictationLivePreview}
              onChange={(v) => void patch((s) => ({ ...s, dictationLivePreview: v }))}
            />
            <Divider />
            <Row
              label="Parakeet v3 local speech model"
              detail={
                dictation?.modelReady
                  ? `${dictation.modelName} is cached locally. All speech stays on this PC.`
                  : "Downloads sherpa-onnx + Parakeet v3 int8 (~640 MB) once into %LOCALAPPDATA%\\Ochi\\models."
              }
            >
              {dictation?.modelReady ? (
                <span style={{ fontSize: 12, fontWeight: 600, color: "var(--success)" }}>
                  Installed
                </span>
              ) : (
                <button
                  className="ochi-chip primary"
                  onClick={() => void downloadDictationModel().then(refresh)}
                >
                  <Download size={13} />
                  {dictation?.phase === "downloadingModel" ? "Downloading…" : "Download Model"}
                </button>
              )}
            </Row>
          </Section>
        )}
      </main>
    </div>
  );
}

function Section({ title, children }: { title: string; children: React.ReactNode }) {
  return (
    <section style={{ display: "flex", flexDirection: "column", gap: 6 }}>
      <div
        style={{
          fontSize: 11,
          fontWeight: 600,
          letterSpacing: "0.06em",
          textTransform: "uppercase",
          color: "var(--fog-low)",
          paddingLeft: 12,
        }}
      >
        {title}
      </div>
      <div
        style={{
          background: "var(--slate-lift)",
          border: "1px solid var(--hairline)",
          borderRadius: "var(--radius-group)",
          padding: "8px 14px",
        }}
      >
        {children}
      </div>
    </section>
  );
}

function Divider() {
  return <div style={{ height: 1, background: "var(--hairline)", margin: "6px 0" }} />;
}

function Row({
  label,
  detail,
  children,
}: {
  label: string;
  detail?: string;
  children: React.ReactNode;
}) {
  return (
    <div
      style={{
        display: "flex",
        alignItems: "center",
        justifyContent: "space-between",
        gap: 16,
        minHeight: 34,
        padding: "4px 0",
      }}
    >
      <div style={{ display: "flex", flexDirection: "column", gap: 2 }}>
        <div style={{ fontSize: 13, fontWeight: 500 }}>{label}</div>
        {detail && <div style={{ fontSize: 11.5, color: "var(--fog-low)" }}>{detail}</div>}
      </div>
      <div style={{ flexShrink: 0 }}>{children}</div>
    </div>
  );
}

function ToggleRow({
  label,
  detail,
  checked,
  onChange,
}: {
  label: string;
  detail: string;
  checked: boolean;
  onChange: (value: boolean) => void;
}) {
  return (
    <Row label={label} detail={detail}>
      <button
        role="switch"
        aria-checked={checked}
        data-checked={checked}
        className="ochi-switch"
        onClick={() => onChange(!checked)}
      >
        <span className="ochi-switch-thumb" />
      </button>
    </Row>
  );
}

function ShortcutDisplayRow({
  label,
  detail,
  keys,
}: {
  label: string;
  detail: string;
  keys: string;
}) {
  return (
    <Row label={label} detail={detail}>
      <kbd
        style={{
          padding: "4px 10px",
          borderRadius: 7,
          background: "rgba(255,255,255,0.07)",
          border: "1px solid var(--hairline-hover)",
          fontFamily: "var(--font-mono)",
          fontSize: 11.5,
          color: "var(--bone-white)",
        }}
      >
        {keys}
      </kbd>
    </Row>
  );
}

function Segmented<T extends string>({
  value,
  options,
  onChange,
}: {
  value: T;
  options: { value: T; label: string }[];
  onChange: (v: T) => void;
}) {
  return (
    <div
      style={{
        display: "inline-flex",
        padding: 2,
        borderRadius: 9,
        background: "rgba(0,0,0,0.35)",
        border: "1px solid var(--hairline)",
        gap: 2,
      }}
    >
      {options.map((opt) => {
        const active = opt.value === value;
        return (
          <button
            key={opt.value}
            onClick={() => onChange(opt.value)}
            style={{
              padding: "4px 10px",
              borderRadius: 7,
              border: "none",
              background: active ? "rgba(255,255,255,0.16)" : "transparent",
              color: active ? "var(--bone-white)" : "var(--ash-mid)",
              fontSize: 12,
              fontWeight: active ? 600 : 500,
              cursor: "pointer",
            }}
          >
            {opt.label}
          </button>
        );
      })}
    </div>
  );
}
