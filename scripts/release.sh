#!/usr/bin/env bash
# Build a signed release of Ochi, package build/Ochi.zip + SHA256SUMS, tag, and publish a GitHub Release.
#
#   ./scripts/release.sh v0.1.0
#   ./scripts/release.sh v0.1.0 --package-only
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="${1:-}"
PACKAGE_ONLY=0
if [[ ! "${VERSION}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Usage: ./scripts/release.sh vX.Y.Z [--package-only]" >&2
  exit 1
fi
if [ "${2:-}" = "--package-only" ]; then
  PACKAGE_ONLY=1
fi

if [ "${PACKAGE_ONLY}" -eq 0 ]; then
  if ! git diff --quiet || ! git diff --cached --quiet; then
    echo "!!  Working tree has uncommitted changes. Commit or stash before releasing." >&2
    exit 1
  fi
fi

SEMVER="${VERSION#v}"

./scripts/build.sh --release --no-run --require-identity --version "${SEMVER}"

STAGE="build/release-stage"
PKG="${STAGE}/Ochi"
ZIP="build/Ochi.zip"
SUMS="build/SHA256SUMS"

rm -rf "${STAGE}" "${ZIP}" "${SUMS}"
mkdir -p "${PKG}/Shrink with Ochi.workflow/Contents"
ditto "build/Ochi.app" "${PKG}/Ochi.app"
cp Resources/quick-action/Info.plist Resources/quick-action/document.wflow "${PKG}/Shrink with Ochi.workflow/Contents/"

codesign --verify --deep --strict "${PKG}/Ochi.app"
ditto -c -k --sequesterRsrc --keepParent "${PKG}" "${ZIP}"

if [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "==> notarizing ${ZIP} with keychain profile ${NOTARY_PROFILE}"
  xcrun notarytool submit "${ZIP}" --keychain-profile "${NOTARY_PROFILE}" --wait
  xcrun stapler staple "${PKG}/Ochi.app"
  xcrun stapler validate "${PKG}/Ochi.app"
  rm -f "${ZIP}"
  ditto -c -k --sequesterRsrc --keepParent "${PKG}" "${ZIP}"
fi

# Round-trip verify the zip signature and confirm executable is Ochi (not CLI)
VERIFY="${STAGE}/verify"
mkdir -p "${VERIFY}"
ditto -x -k "${ZIP}" "${VERIFY}"
codesign --verify --deep --strict "${VERIFY}/Ochi/Ochi.app"
test -x "${VERIFY}/Ochi/Ochi.app/Contents/MacOS/Ochi"
test -x "${VERIFY}/Ochi/Ochi.app/Contents/Helpers/ochi"
rm -rf "${STAGE}"

(cd build && shasum -a 256 Ochi.zip > SHA256SUMS)

echo "==> packaged ${ZIP} ($(du -h "${ZIP}" | awk '{print $1}'))"
cat "${SUMS}"

if [ "${PACKAGE_ONLY}" -eq 1 ]; then
  exit 0
fi

if ! git rev-parse -q --verify "refs/tags/${VERSION}" >/dev/null; then
  git tag -a "${VERSION}" -m "Ochi ${VERSION}"
fi
git push origin HEAD
git push origin "${VERSION}"

echo "==> publishing GitHub Release ${VERSION}"
gh release create "${VERSION}" "${ZIP}" "${SUMS}" \
  --verify-tag \
  --title "Ochi ${VERSION}" \
  --notes "Install or update on Apple Silicon (macOS 26+):
\`\`\`sh
curl -fsSL https://raw.githubusercontent.com/vosamoilenko/ochi/main/install.sh | bash
\`\`\`"
