# Ochi

A modular macOS notch companion: always-on notch eyes, clipboard shelf, screen recording with Mac/app sound and microphone, on-screen drawing, on-device voice dictation, and on-device translation — in one native Swift app.

<p align="center">
  <img src="assets/ochi-hero.gif" alt="Ochi showcase: always-on notch eyes, clipboard shelf, dual-audio screen recording, on-screen drawing, and on-device dictation" width="100%" />
</p>

<p align="center">
  <sub><a href="assets/ochi-hero.mp4">Watch 1080p MP4</a></sub>
</p>

## Screenshots

### Always-on notch eyes
Extends the MacBook Pro notch with two subtle eyes that follow the pointer, blink naturally, and tuck away whenever the shelf, recording pill, or dictation pill opens.

![Ochi always-on notch eyes](assets/screenshot-eyes.png)

### Clipboard shelf
Hover the notch or press `⌥⌘K` to open recent clips — notes, links, colors, gradients, OCR'd screenshots, syntax-highlighted code, and files.

![Ochi clipboard shelf](assets/screenshot-shelf.png)

### Core settings
Five focused tabs for permissions, interactive shortcuts map, dual-audio capture defaults, on-device dictation, and translation.

![Ochi settings](assets/screenshot-settings.png)

## Install

Requires **Apple Silicon** and **macOS 26.0+**.

```sh
curl -fsSL https://raw.githubusercontent.com/vosamoilenko/ochi/main/install.sh | bash
```

Optional: `brew install ffmpeg` enables video shrinking (recordings and image shrinking work without it).

### First-launch setup
Open **Settings…** from the eye icon in the menu bar:
1. **General → Permissions** — grant Accessibility, Screen recording, and Microphone.
2. **General → Behavior** — switch on **Open at login**.
3. **Translation** — add your language pairs (Apple's on-device packs download on first use).

## Features & Shortcuts

| Shortcut | Action |
| --- | --- |
| Hover notch / `⌥⌘K` | Open or close the clipboard shelf |
| `⌥⌘V` | Paste newest clip as plain text (OCR text for screenshots, path for files, URL for links) |
| `⌃⌃` (double-tap Control) | Start or stop on-device voice dictation (downloads ~640 MB local model once) |
| `(⌃⇧) × 2` (double-tap Ctrl+Shift) | Start or stop screen recording with region or full-screen selection |
| `⇧⇧` (double-tap Shift) | Draw directly over any window (`Esc` to close) |
| `⌃⌥⇧4` | Screenshot (drag region, click full screen, Space for window) |
| `⌃⌥⇧5` | Record region or full screen (Mac/app sound + microphone on by default) |
| `⌃⌥⇧6` | Record a specific window, app, or display |
| `⌃⌥⇧7` | Copy text from a screen region (OCR) |
| `⌃⌥⇧8` | Repeat last screenshot region |

All speech transcription, OCR, and translation run **100% on-device**.

## Modules

```text
Packages/AnnotationTools   # vector drawing, shapes, and markup editor
Sources/OchiEyes           # always-on notch eyes (pointer gaze, blink, recording reactions)
Sources/CaptureCore        # shrink, watcher, OCR, movie export
Sources/CaptureStudio      # ScreenCaptureKit recording, region picker, draw overlay, Director
Sources/OchiWire           # local IPC wire protocol
Sources/Ochi               # host app: shelf, dictation, translation, settings
Sources/ochi-cli           # bundled command-line client (`ochi`)
```

## Build from source

Requires macOS 26 and Swift 6.2.

```sh
./scripts/build.sh             # debug build -> build/Ochi.app, launch
./scripts/build.sh --install   # release build -> /Applications/Ochi.app + Finder Quick Action
swift test                     # run unit tests
./scripts/release.sh v0.1.0    # build signed release zip and publish GitHub Release
```
