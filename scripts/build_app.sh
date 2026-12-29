#!/usr/bin/env bash
set -euo pipefail

# DeArtifact Studio — macOS .app & .dmg Builder
# Usage:
#   ./scripts/build_app.sh          # Builds dist/DeArtifactStudio.app
#   ./scripts/build_app.sh --dmg    # Builds dist/DeArtifactStudio.app and dist/DeArtifactStudio.dmg

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: build_app.sh must be run on macOS (Apple Silicon or Intel Mac)." >&2
  exit 1
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="DeArtifact Studio"
EXEC_NAME="DeArtifactStudio"
BUNDLE_ID="com.deartifact.studio"
VERSION="1.0.0"

DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

CREATE_DMG=false
if [[ "${1:-}" == "--dmg" ]]; then
  CREATE_DMG=true
fi

echo "==> [1/5] Building SwiftPM release binary..."
cd "${ROOT_DIR}"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
BINARY_PATH="${BIN_DIR}/${EXEC_NAME}"

if [[ ! -f "${BINARY_PATH}" ]]; then
  echo "Error: Release binary not found at ${BINARY_PATH}" >&2
  exit 1
fi

echo "==> [2/5] Assembling ${APP_NAME}.app bundle..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BINARY_PATH}" "${MACOS_DIR}/${EXEC_NAME}"
chmod +x "${MACOS_DIR}/${EXEC_NAME}"

# Copy SwiftPM resource bundle(s) if present
shopt -s nullglob
for bundle in "${BIN_DIR}"/*.bundle; do
  cp -R "${bundle}" "${RESOURCES_DIR}/"
done
shopt -u nullglob

# Also copy raw Metal source as runtime fallback
cp "${ROOT_DIR}/Sources/DeArtifactCore/Shaders/ArtifactKernels.metal" "${RESOURCES_DIR}/ArtifactKernels.metal"

echo "==> [3/5] Precompiling Metal shader library (default.metallib)..."
if xcrun -sdk macosx metal -v >/dev/null 2>&1; then
  TMP_AIR="${DIST_DIR}/ArtifactKernels.air"
  xcrun -sdk macosx metal -O2 -c "${ROOT_DIR}/Sources/DeArtifactCore/Shaders/ArtifactKernels.metal" -o "${TMP_AIR}"
  xcrun -sdk macosx metallib "${TMP_AIR}" -o "${RESOURCES_DIR}/default.metallib"
  rm -f "${TMP_AIR}"
  echo "    Precompiled default.metallib included."
else
  echo "    Metal CLI compiler not found (Xcode CLI optional); runtime Metal shader compilation will be used."
fi

echo "==> [4/5] Generating AppIcon.icns and Info.plist..."
if command -v python3 >/dev/null 2>&1 && python3 -c "import PIL" >/dev/null 2>&1 && command -v iconutil >/dev/null 2>&1; then
  ICONSET_DIR="${DIST_DIR}/AppIcon.iconset"
  rm -rf "${ICONSET_DIR}"
  python3 "${ROOT_DIR}/scripts/generate_icon.py" "${ICONSET_DIR}"
  iconutil -c icns "${ICONSET_DIR}" -o "${RESOURCES_DIR}/AppIcon.icns"
  rm -rf "${ICONSET_DIR}"
fi

cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ko</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${EXEC_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>AI Image</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.png</string>
                <string>public.jpeg</string>
                <string>public.heic</string>
                <string>public.tiff</string>
                <string>org.webmproject.webp</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

echo "==> [5/5] Ad-hoc signing ${APP_NAME}.app..."
codesign --force --deep --sign - "${APP_BUNDLE}"

echo "Done! App bundle ready at:"
echo "  ${APP_BUNDLE}"

if [[ "${CREATE_DMG}" == "true" ]]; then
  DMG_PATH="${DIST_DIR}/${EXEC_NAME}-${VERSION}.dmg"
  echo "==> Creating DMG installer at ${DMG_PATH}..."
  rm -f "${DMG_PATH}"
  hdiutil create -volname "${APP_NAME}" -srcfolder "${APP_BUNDLE}" -ov -format UDZO "${DMG_PATH}"
  echo "DMG ready: ${DMG_PATH}"
fi
