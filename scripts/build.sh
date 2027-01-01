#!/usr/bin/env bash
# Build Ochi, assemble Ochi.app, sign it, and optionally install/launch it.
#
#   ./scripts/build.sh                        build debug -> build/Ochi.app, relaunch
#   ./scripts/build.sh --release              build release -> build/Ochi.app, relaunch
#   ./scripts/build.sh --no-run               build and bundle only
#   ./scripts/build.sh --version 0.1.0        stamp CFBundleShortVersionString on the built copy
#   ./scripts/build.sh --require-identity     fail if no real signing certificate is available
#   ./scripts/build.sh --install              build release -> /Applications/Ochi.app + Quick Action, launch
#   ./scripts/build.sh --stop                 gracefully stop a running instance
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="debug"
RUN=1
INSTALL=0
REQUIRE_IDENTITY=0
VERSION_OVERRIDE=""

stop_gracefully() {
  if ! pgrep -x Ochi >/dev/null 2>&1; then
    return 0
  fi
  pkill -TERM -x Ochi 2>/dev/null || true
  for _ in $(seq 1 40); do
    if ! pgrep -x Ochi >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.2
  done
  echo "!!  Ochi is still running (finish any active recording or shrink job first)." >&2
  return 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --release)          CONFIG="release" ;;
    --debug)            CONFIG="debug" ;;
    --no-run)           RUN=0 ;;
    --install)          CONFIG="release"; INSTALL=1 ;;
    --require-identity) REQUIRE_IDENTITY=1 ;;
    --version)
      shift
      VERSION_OVERRIDE="${1:-}"
      if [ -z "${VERSION_OVERRIDE}" ]; then
        echo "!!  --version requires a value (e.g. 0.1.0)" >&2
        exit 1
      fi
      ;;
    --stop)             stop_gracefully && echo "stopped"; exit $? ;;
    *)                  echo "unknown flag: $1" >&2; exit 1 ;;
  esac
  shift
done

APP_NAME="Ochi"
CLI_TARGET="OchiCLI"
CLI_NAME="ochi"
SPEECH_WORKER_TARGET="OchiSpeechWorker"
SPEECH_WORKER_NAME="ochi-speech-worker"
BUNDLE_ID="com.ochi.app"
BUILD_DIR=".build/${CONFIG}"
APP_DIR="build/${APP_NAME}.app"

echo "==> swift build -c ${CONFIG}"
swift build -c "${CONFIG}"

echo "==> assembling ${APP_DIR}"
rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Helpers" "${APP_DIR}/Contents/Resources"
cp "${BUILD_DIR}/${APP_NAME}" "${APP_DIR}/Contents/MacOS/${APP_NAME}"
# Keep helpers in Contents/Helpers so case-insensitive APFS never collides Ochi with ochi.
cp "${BUILD_DIR}/${CLI_TARGET}" "${APP_DIR}/Contents/Helpers/${CLI_NAME}"
cp "${BUILD_DIR}/${SPEECH_WORKER_TARGET}" "${APP_DIR}/Contents/Helpers/${SPEECH_WORKER_NAME}"
cp "Resources/Info.plist" "${APP_DIR}/Contents/Info.plist"

plutil -lint "Resources/Info.plist" "Resources/quick-action/Info.plist" "Resources/quick-action/document.wflow" >/dev/null

if [ -n "${VERSION_OVERRIDE}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION_OVERRIDE}" "${APP_DIR}/Contents/Info.plist"
fi
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER}" "${APP_DIR}/Contents/Info.plist"

if [ "${CONFIG}" = "release" ]; then
  if [ -d "${BUILD_DIR}/${APP_NAME}.dSYM" ]; then
    mkdir -p "build/dSYMs"
    rm -rf "build/dSYMs/${APP_NAME}-${BUILD_NUMBER}.dSYM"
    cp -R "${BUILD_DIR}/${APP_NAME}.dSYM" "build/dSYMs/${APP_NAME}-${BUILD_NUMBER}.dSYM"
  fi
  strip -x "${APP_DIR}/Contents/MacOS/${APP_NAME}" "${APP_DIR}/Contents/Helpers/${CLI_NAME}" "${APP_DIR}/Contents/Helpers/${SPEECH_WORKER_NAME}"
  # Remove any build-machine LC_RPATH entries pointing under /Users/ before signing.
  for bin in "${APP_DIR}/Contents/MacOS/${APP_NAME}" "${APP_DIR}/Contents/Helpers/${CLI_NAME}" "${APP_DIR}/Contents/Helpers/${SPEECH_WORKER_NAME}"; do
    while IFS= read -r rpath; do
      [ -n "${rpath}" ] && install_name_tool -delete_rpath "${rpath}" "${bin}" 2>/dev/null || true
    done < <(otool -l "${bin}" | awk '/cmd LC_RPATH/{f=1} f && /path \/Users\//{print $2; f=0}')
  done
fi

RESOURCE_BUNDLE="${BUILD_DIR}/${APP_NAME}_${APP_NAME}.bundle"
if [ -d "${RESOURCE_BUNDLE}" ]; then
  cp -R "${RESOURCE_BUNDLE}" "${APP_DIR}/Contents/Resources/"
else
  echo "!!  ${RESOURCE_BUNDLE} not found — syntax highlighting will be disabled" >&2
  exit 1
fi

SIGN_IDENTITY="${SIGN_IDENTITY:-$(
  security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application/ {print $2; exit}'
)}"
if [ -z "${SIGN_IDENTITY}" ]; then
  SIGN_IDENTITY="$(
    security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ {print $2; exit}'
  )"
fi

sign_bundle() {
  local target="$1"
  local helper="${target}/Contents/Helpers/${CLI_NAME}"
  local speech_worker="${target}/Contents/Helpers/${SPEECH_WORKER_NAME}"
  if [ -z "${SIGN_IDENTITY}" ]; then
    if [ "${REQUIRE_IDENTITY}" -eq 1 ]; then
      echo "!!  No signing identity found and --require-identity was set." >&2
      exit 1
    fi
    echo "    !!  no signing identity found — falling back to ad-hoc." >&2
    codesign --force --sign - --identifier "${BUNDLE_ID}.cli" "${helper}" || true
    codesign --force --sign - --identifier "${BUNDLE_ID}.speech-worker" "${speech_worker}" || true
    codesign --force --sign - --identifier "${BUNDLE_ID}" "${target}" || true
    return
  fi
  local runtime_flags=()
  if [[ "${SIGN_IDENTITY}" == *"Developer ID"* ]] || security find-identity -v -p codesigning 2>/dev/null | grep -F "${SIGN_IDENTITY}" | grep -q "Developer ID Application"; then
    runtime_flags=(--options runtime --timestamp)
  fi
  local app_entitlements=()
  if [ -f "Resources/Ochi.entitlements" ] && [ "${#runtime_flags[@]}" -gt 0 ]; then
    app_entitlements=(--entitlements "Resources/Ochi.entitlements")
  fi
  if codesign --force ${runtime_flags[@]+"${runtime_flags[@]}"} --sign "${SIGN_IDENTITY}" --identifier "${BUNDLE_ID}.cli" "${helper}" \
    && codesign --force ${runtime_flags[@]+"${runtime_flags[@]}"} --sign "${SIGN_IDENTITY}" --identifier "${BUNDLE_ID}.speech-worker" "${speech_worker}" \
    && codesign --force ${runtime_flags[@]+"${runtime_flags[@]}"} ${app_entitlements[@]+"${app_entitlements[@]}"} --sign "${SIGN_IDENTITY}" --identifier "${BUNDLE_ID}" "${target}"; then
    echo "    signed with ${SIGN_IDENTITY} (${runtime_flags[*]:-development}) — permissions persist across updates"
  else
    if [ "${REQUIRE_IDENTITY}" -eq 1 ]; then
      echo "!!  Signing with ${SIGN_IDENTITY} failed." >&2
      exit 1
    fi
    echo "    !!  signing with ${SIGN_IDENTITY} failed — falling back to ad-hoc." >&2
    codesign --force --sign - --identifier "${BUNDLE_ID}.cli" "${helper}" || true
    codesign --force --sign - --identifier "${BUNDLE_ID}.speech-worker" "${speech_worker}" || true
    codesign --force --sign - --identifier "${BUNDLE_ID}" "${target}" || true
  fi
}

sign_bundle "${APP_DIR}"
codesign --verify --deep --strict "${APP_DIR}"

if [ "${INSTALL}" -eq 1 ]; then
  DEST="/Applications/${APP_NAME}.app"
  echo "==> installing to ${DEST}"
  stop_gracefully
  rm -rf "${DEST}"
  ditto "${APP_DIR}" "${DEST}"
  sign_bundle "${DEST}"
  APP_DIR="${DEST}"

  WORKFLOW="${HOME}/Library/Services/Shrink with Ochi.workflow"
  echo "==> installing ${WORKFLOW}"
  rm -rf "${WORKFLOW}"
  mkdir -p "${WORKFLOW}/Contents"
  cp Resources/quick-action/Info.plist Resources/quick-action/document.wflow "${WORKFLOW}/Contents/"

  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "${DEST}" >/dev/null 2>&1 || true
  /System/Library/CoreServices/pbs -flush >/dev/null 2>&1 || true
  /System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
fi

if [ "${RUN}" -eq 1 ]; then
  echo "==> relaunching"
  stop_gracefully
  open "${APP_DIR}"
  echo "    running — hover the notch or click the eye icon in the menu bar"
else
  echo "==> built at ${APP_DIR}"
fi
