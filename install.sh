#!/usr/bin/env bash
# Install or update Ochi on Apple Silicon Macs (macOS 26+).
#
#   curl -fsSL https://raw.githubusercontent.com/vosamoilenko/ochi/main/install.sh | bash
set -euo pipefail

main() {
  local REPO="${OCHI_REPO:-vosamoilenko/ochi}"
  local BASE_URL="https://github.com/${REPO}/releases/latest/download"
  local ARCHIVE_URL="${BASE_URL}/Ochi.zip"
  local SUMS_URL="${BASE_URL}/SHA256SUMS"
  local APP_DST="/Applications/Ochi.app"
  local WORKFLOW_DST="${HOME}/Library/Services/Shrink with Ochi.workflow"

  echo "==> Checking system requirements"
  local ARCH
  ARCH="$(uname -m)"
  if [ "${ARCH}" != "arm64" ]; then
    echo "!!  Ochi requires Apple Silicon (arm64); detected ${ARCH}." >&2
    exit 1
  fi
  local MACOS_MAJOR
  MACOS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
  if [ "${MACOS_MAJOR}" -lt 26 ]; then
    echo "!!  Ochi requires macOS 26.0 or newer; detected $(sw_vers -productVersion)." >&2
    exit 1
  fi

  local TMP_DIR
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "${TMP_DIR}"' EXIT

  echo "==> Downloading latest Ochi release"
  curl -fL --progress-bar "${ARCHIVE_URL}" -o "${TMP_DIR}/Ochi.zip"
  curl -fsSL "${SUMS_URL}" -o "${TMP_DIR}/SHA256SUMS"

  echo "==> Verifying archive checksum"
  (cd "${TMP_DIR}" && shasum -a 256 -c SHA256SUMS)

  echo "==> Extracting and verifying app signature"
  ditto -x -k "${TMP_DIR}/Ochi.zip" "${TMP_DIR}/unpacked"
  local APP_SRC="${TMP_DIR}/unpacked/Ochi/Ochi.app"
  local WORKFLOW_SRC="${TMP_DIR}/unpacked/Ochi/Shrink with Ochi.workflow"

  if [ ! -d "${APP_SRC}" ]; then
    echo "!!  Ochi.app not found in downloaded archive." >&2
    exit 1
  fi
  # Verify signature BEFORE touching an existing installation in /Applications.
  codesign --verify --deep --strict -R='identifier "com.ochi.app" and anchor apple generic and certificate leaf[subject.OU] = "VTQBT5X95H"' "${APP_SRC}"

  if pgrep -x Ochi >/dev/null 2>&1; then
    echo "==> Asking running Ochi to quit cleanly"
    pkill -TERM -x Ochi 2>/dev/null || true
    local stopped=0
    for _ in $(seq 1 40); do
      if ! pgrep -x Ochi >/dev/null 2>&1; then
        stopped=1
        break
      fi
      sleep 0.2
    done
    if [ "${stopped}" -ne 1 ]; then
      echo "!!  Ochi is still running (finish any active recording or shrink job, then retry)." >&2
      exit 1
    fi
  fi

  echo "==> Installing to ${APP_DST}"
  local NEED_SUDO=0
  if [ ! -w "/Applications" ]; then
    NEED_SUDO=1
  elif [ -e "${APP_DST}" ] && [ ! -w "${APP_DST}" ]; then
    NEED_SUDO=1
  fi

  if [ "${NEED_SUDO}" -eq 0 ]; then
    rm -rf "${APP_DST}"
    ditto "${APP_SRC}" "${APP_DST}"
    xattr -dr com.apple.quarantine "${APP_DST}" 2>/dev/null || true
  else
    sudo rm -rf "${APP_DST}"
    sudo ditto "${APP_SRC}" "${APP_DST}"
    sudo xattr -dr com.apple.quarantine "${APP_DST}" 2>/dev/null || true
  fi

  if [ -d "${WORKFLOW_SRC}" ]; then
    echo "==> Installing Finder Quick Action (Shrink with Ochi)"
    mkdir -p "${HOME}/Library/Services"
    rm -rf "${WORKFLOW_DST}"
    ditto "${WORKFLOW_SRC}" "${WORKFLOW_DST}"
    xattr -dr com.apple.quarantine "${WORKFLOW_DST}" 2>/dev/null || true
  fi

  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "${APP_DST}" >/dev/null 2>&1 || true
  /System/Library/CoreServices/pbs -flush >/dev/null 2>&1 || true
  /System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true

  if ! command -v ffmpeg >/dev/null 2>&1 && [ ! -x /opt/homebrew/bin/ffmpeg ] && [ ! -x /usr/local/bin/ffmpeg ]; then
    echo ""
    echo "Optional: ffmpeg is not installed (only needed for video shrinking)."
    echo "          Install anytime with: brew install ffmpeg"
  fi

  echo "==> Launching Ochi"
  open "${APP_DST}"

  cat <<'DONE'

Ochi is installed! First-launch setup (eye icon in menu bar -> Settings...):
  1. General -> Permissions: grant Accessibility, Screen recording, and Microphone.
  2. General -> Behavior: switch on "Open at login".
  3. Translation: add your language pairs (macOS downloads packs on-device).

Shortcuts:
  Option-Cmd-K          Open / close clipboard shelf (or hover the notch)
  Option-Cmd-V          Paste newest clip as plain text (or OCR text from screenshots)
  Double-tap Control    Start / stop on-device voice dictation
  Double-tap Ctrl+Shift Start / stop screen recording with area or full-screen selection
  Double-tap Shift      Draw on screen (Esc to close)
  Ctrl-Opt-Shift-4..8   Screenshot, record region, window/app picker, copy text, repeat
DONE
}

main "$@"
