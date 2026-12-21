# Ochi for Windows

Native Windows 10/11 build of **Ochi** built with **Tauri v2** (Rust + Win32/WinRT + React/TypeScript).

## Modules & Windows Parity

| Feature | Implementation |
| --- | --- |
| Always-on top-edge eyes | Borderless transparent top-center island (`WS_EX_TOOLWINDOW \| WS_EX_NOACTIVATE`) with 30fps `GetCursorPos` gaze, blinks, idle sleep, and hover-to-open shelf |
| Clipboard shelf | Native `AddClipboardFormatListener` watcher, SQLite store (`ochi-core`), rich cards (text, links, hex/rgb colors, CSS gradients, code, images with OCR, vaulted secrets with expiry), `SendInput` Ctrl+V auto-paste |
| Global hotkeys & gestures | `RegisterHotKey` + `WH_KEYBOARD_LL`/`WH_MOUSE_LL` hooks with `WM_POWERBROADCAST` & `WM_WTSSESSION_CHANGE` wake/unlock recovery (`Ctrl×2` dictate, `Shift×2` draw, `(Ctrl+Shift)×2` record) |
| Screenshots & OCR | Native Win32 GDI `BitBlt` region/full-screen capture + `Windows.Media.Ocr.OcrEngine` (100% on-device, zero downloads) |
| Screen recording & shrinking | `gdigrab` + microphone audio via FFmpeg (`winget install Gyan.FFmpeg`) + native Rust image shrinking (`image` crate) |
| On-screen drawing | Fullscreen transparent vector annotation canvas (pen, arrow, rectangle, ellipse, undo/redo, `Esc` to close) |
| Input overlay | Click-through HUD (`WS_EX_TRANSPARENT`) showing animated click ripples and coalesced keystroke badges (`Off` / `Recording` / `Always`) |
| On-device voice dictation | `cpal` 16 kHz mic capture with live RMS trace pill + on-demand Parakeet v3 (`sherpa-onnx`) / `whisper-cli` local transcription |

## Default Windows Shortcuts

| Shortcut | Action |
| --- | --- |
| Hover top-center eyes / `Alt+Shift+K` | Toggle clipboard shelf |
| `Alt+Shift+V` | Paste newest clip as plain text (OCR text for screenshots) |
| `Ctrl×2` | Start or stop voice dictation |
| `(Ctrl+Shift)×2` | Start or stop screen recording |
| `Shift×2` | Draw over any window (`Esc` to close) |
| `Ctrl+Alt+Shift+4` | Screenshot region or full screen |
| `Ctrl+Alt+Shift+5` | Record screen region or stop |
| `Ctrl+Alt+Shift+7` | Copy text from screen (Windows OCR) |
| `Ctrl+Alt+Shift+8` | Repeat last screenshot region |

## Build from source (Windows 10/11)

Requires Rust stable, Node 22+, `pnpm`, and Visual Studio C++ Build Tools (MSVC).

```powershell
cd windows
pnpm install
pnpm test
cargo test -p ochi-core
pnpm tauri build --bundles nsis,msi
```

Installers are written to `windows/target/release/bundle/nsis/` (`.exe`) and `windows/target/release/bundle/msi/` (`.msi`).

Prebuilt Windows installers are also built automatically by `.github/workflows/windows-build.yml` on `windows-latest`.
